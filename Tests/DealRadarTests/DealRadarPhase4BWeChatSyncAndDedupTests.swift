import CloudKit
import DealRadarCore
import DealRadarSync
import Foundation
import GRDB
import SQLite3
import Testing

@Suite("DealRadar Phase 4B WeChat E2EE Sync, Cross-Source Dedup & Gap-Resilient Cursor Tests")
struct DealRadarPhase4BWeChatSyncAndDedupTests {

    private func makeTempRepo(label: String) throws -> (DealRepository, URL) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dealradar-4b-\(label)-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dbURL = dir.appendingPathComponent("dealradar.sqlite")
        let attURL = dir.appendingPathComponent("attachments", isDirectory: true)
        let repo = try DealRepository(databaseURL: dbURL, attachmentsDirectoryURL: attURL)
        return (repo, dir)
    }

    private func writeEncryptedWeChatDB(
        to url: URL,
        rawKey: Data,
        saltSeed: UInt8,
        setup: (Database) throws -> Void
    ) throws {
        let tmpPlain = url.deletingLastPathComponent().appendingPathComponent("plain-\(UUID().uuidString).db")
        defer { try? FileManager.default.removeItem(at: tmpPlain) }
        let q = try DatabaseQueue(path: tmpPlain.path)
        try q.writeWithoutTransaction { db in
            try db.execute(sql: "PRAGMA page_size = 4096; PRAGMA journal_mode = DELETE;")
            var reserve: Int32 = Int32(WeChatSQLCipherDecryptor.reserveSize)
            _ = sqlite3_file_control(db.sqliteConnection, "main", SQLITE_FCNTL_RESERVE_BYTES, &reserve)
            try db.execute(sql: "VACUUM;")
        }
        try q.write(setup)

        let plainData = try Data(contentsOf: tmpPlain)
        let salt = Data((0..<16).map { UInt8(($0 + Int(saltSeed)) & 0xFF) })
        let keys = try WeChatSQLCipherDecryptor.deriveKeys(rawKey: rawKey, salt: salt)
        var enc = Data(capacity: plainData.count)
        for p in 0..<(plainData.count / 4096) {
            let page = plainData.subdata(in: (p * 4096)..<((p + 1) * 4096))
            let iv = Data((0..<16).map { UInt8(($0 + p + Int(saltSeed)) & 0xFF) })
            enc.append(try WeChatSQLCipherDecryptor.encryptPage(page, pageIndex: p, salt: salt, keys: keys, iv: iv))
        }
        try enc.write(to: url)
    }

    @Test("GRDB v5 supports SourceKind.wechat across deals, associated_sources, scan_logs, and FTS5")
    func testV5SchemaSupportsWeChatSourceKind() async throws {
        let (repo, dir) = try makeTempRepo(label: "v5-schema")
        defer { try? FileManager.default.removeItem(at: dir) }

        let wxDeal = DealItem(
            offerKind: .campaign,
            campaign: CampaignDetails(recurrence: .monthly, progressUnit: .cny, currentValue: 0, targetValue: 20_000, rewardDescription: "88元刷卡金"),
            issuerName: "招商银行",
            domain: .bank,
            title: "招行12月十元风暴消费达标",
            benefitSummary: "满2万返88元刷卡金",
            lifecycle: .campaign(.inProgress),
            sourceKind: .wechat,
            sender: "信用卡羊毛群",
            sourceMessageID: "wx:12345@chatroom:777001",
            rawText: "【微信群：信用卡羊毛群】招行12月十元风暴消费满2万返88元",
            associatedSources: [
                AssociatedSource(sourceKind: .wechat, sender: "招行订阅号", sourceMessageID: "wx:gh_cmb:888001:item_0", rawText: "招行官微推送")
            ]
        )
        _ = try await repo.upsertLocalDeal(wxDeal)

        let log = ScanLogEntry(
            sourceKind: .wechat,
            sender: "信用卡羊毛群",
            sourceMessageID: "wx:12345@chatroom:777001",
            contentHash: "abc123",
            snippet: "招行十元风暴",
            rawText: "招行十元风暴",
            outcome: .archived,
            aiReason: "匹配银行达标活动",
            providerName: "Apple AI",
            linkedDealID: wxDeal.id
        )
        try await repo.upsertScanLog(log)

        let loaded = try #require(await repo.loadDeal(id: wxDeal.id))
        #expect(loaded.sourceKind == .wechat)
        #expect(loaded.associatedSources.first?.sourceKind == .wechat)

        let ftsHits = try await repo.queryDealSummaries(query: DealListQuery(destination: .activeCampaigns, searchQuery: "十元风暴"))
        #expect(ftsHits.count == 1)
        #expect(ftsHits.first?.id == wxDeal.id)
    }

    @Test("WeChatConfigRecordCodec encrypts keys exclusively inside encryptedValues and LWW merge preserves non-empty keys")
    func testWeChatConfigE2EECodecAndMerge() async throws {
        let (repoA, dirA) = try makeTempRepo(label: "wx-sync-a")
        let (repoB, dirB) = try makeTempRepo(label: "wx-sync-b")
        defer {
            try? FileManager.default.removeItem(at: dirA)
            try? FileManager.default.removeItem(at: dirB)
        }

        let dbKey = String(repeating: "f4", count: 32)
        let configA = WeChatSyncConfig(
            accountID: "wxid_demo_ab12",
            customDataDirectoryPath: "/Users/local-only/path",
            dbKeyHex: dbKey,
            imageV2Key: "0123456789abcdef",
            imageXorKeyHex: "5a",
            monitoringEnabled: true,
            monitoredTargets: [
                WeChatMonitoredTarget(username: "12345@chatroom", displayName: "羊毛群", category: .group),
                WeChatMonitoredTarget(username: "gh_cmb", displayName: "招商银行信用卡", category: .subscription)
            ]
        )
        let savedA = try await repoA.saveWeChatConfig(configA, useKeychain: false)
        #expect(await repoA.isWeChatConfigSyncDirty() == true)

        // Encode to CKRecord -> keys & group names MUST NOT appear in plaintext fields!
        let ckRecord = try WeChatConfigRecordCodec.encode(config: savedA, existingSystemFields: nil)
        #expect(ckRecord.encryptedValues["encryptedWeChatConfigJSON"] != nil)
        #expect(ckRecord["dbKeyHex"] == nil)
        #expect(ckRecord["imageV2Key"] == nil)

        let decoded = try WeChatConfigRecordCodec.decode(record: ckRecord)
        #expect(decoded.dbKeyHex == dbKey)
        #expect(decoded.imageV2Key == "0123456789abcdef")
        #expect(decoded.customDataDirectoryPath.isEmpty) // machine-local path stripped!
        #expect(decoded.monitoredTargets.count == 2)

        // Apply on Device B (which has a local-only custom path and nil HLC) -> preserves local path and converges cleanly.
        let uninitializedLocalB = WeChatSyncConfig(customDataDirectoryPath: "/Volumes/MacB/wx")
        let mergedWithUninitialized = WeChatConfigMergeService.merge(local: uninitializedLocalB, remote: decoded)
        #expect(mergedWithUninitialized.dbKeyHex == dbKey)
        #expect(mergedWithUninitialized.customDataDirectoryPath == "/Volumes/MacB/wx")
        #expect(mergedWithUninitialized.monitoredTargets.count == 2)

        // Newer HLC intentionally clearing optional image keys and monitored targets MUST NOT be resurrected by older peer!
        var clearedNewer = savedA
        clearedNewer.imageV2Key = ""
        clearedNewer.imageXorKeyHex = ""
        clearedNewer.monitoredTargets = []
        let savedCleared = try await repoA.saveWeChatConfig(clearedNewer, useKeychain: false)
        let afterClearMerge = WeChatConfigMergeService.merge(local: savedA, remote: savedCleared)
        #expect(afterClearMerge.imageV2Key.isEmpty)
        #expect(afterClearMerge.imageXorKeyHex.isEmpty)
        #expect(afterClearMerge.monitoredTargets.isEmpty)

        // Ensure applying remote config with `useKeychain: false` works identically in repoB.
        let (mergedB, _) = try await repoB.applyRemoteWeChatConfig(decoded, useKeychain: false)
        #expect(mergedB.dbKeyHex == dbKey)
        #expect(mergedB.monitoredTargets.count == 2)
    }

    @Test("Cross-source deduplication merges WeChat article forwards with different tracking params and matches WeChat vs SMS campaigns")
    func testCrossSourceWeChatSMSManualDeduplication() {
        let now = Date(timeIntervalSince1970: 1_786_000_000)
        let expire = now.addingTimeInterval(20 * 86_400)

        // 1. Canonical WeChat article URL dedup across two different group forwards with distinct `chksm`/`scene` params.
        let url1 = "https://mp.weixin.qq.com/s?__biz=MzA1OTg=&mid=265001&idx=1&chksm=aaaa1111&scene=126&from=groupmessage"
        let url2 = "https://mp.weixin.qq.com/s?__biz=MzA1OTg=&mid=265001&idx=1&chksm=bbbb2222&scene=0&mpshare=1"
        #expect(DeduplicationService.canonicalLinkToken(url1) == DeduplicationService.canonicalLinkToken(url2))

        let dealFromGroupA = DealItem(
            offerKind: .reward,
            issuerName: "中国银行",
            domain: .bank,
            title: "中行微信立减金20元限时领",
            benefitSummary: "20元微信立减金",
            expireTime: expire,
            actionEntries: [ActionEntry(kind: .link, label: "活动链接", value: url1)],
            sourceKind: .wechat,
            sender: "羊毛群A",
            sourceMessageID: "wx:groupA:1001",
            discoveredAt: now
        )
        let dealFromManualPaste = DealItem(
            offerKind: .reward,
            issuerName: "中国银行",
            domain: .bank,
            title: "中行立减金领取入口",
            benefitSummary: "领20元立减金",
            expireTime: expire,
            actionEntries: [ActionEntry(kind: .link, label: "活动链接", value: url2)],
            sourceKind: .manualPaste,
            sender: "手动录入",
            discoveredAt: now.addingTimeInterval(3600)
        )
        let match1 = DeduplicationService.findDuplicate(for: dealFromManualPaste, in: [dealFromGroupA], now: now)
        if case .similarDeal(let existing) = match1 {
            #expect(existing.id == dealFromGroupA.id)
        } else {
            Issue.record("Expected canonical WeChat article URL match across WeChat and manual paste")
        }

        // 2. Cross-source campaign dedup: Bank SMS vs differently phrased WeChat group card with identical issuer + target + benefit.
        let smsCampaign = DealItem(
            offerKind: .campaign,
            campaign: CampaignDetails(recurrence: .monthly, progressUnit: .cny, currentValue: 5000, targetValue: 20_000, rewardDescription: "88元刷卡金"),
            issuerName: "招商银行",
            domain: .bank,
            title: "本月信用卡累计消费达标领刷卡金",
            benefitSummary: "满20000元赠88元刷卡金",
            expireTime: expire,
            sourceKind: .messages,
            sender: "95555",
            sourceMessageID: "sms-cmb-9001",
            discoveredAt: now
        )
        let wechatPosterCampaign = DealItem(
            offerKind: .campaign,
            campaign: CampaignDetails(recurrence: .monthly, progressUnit: .cny, currentValue: 0, targetValue: 20_000, rewardDescription: "88元刷卡金"),
            issuerName: "招商银行信用卡",
            domain: .bank,
            title: "招行12月十元风暴满2万赠88元刷卡金",
            benefitSummary: "满20000元赠88元刷卡金",
            expireTime: expire,
            actionEntries: [ActionEntry(kind: .link, label: "活动链接", value: "https://mp.weixin.qq.com/s/cmb88")],
            sourceKind: .wechat,
            sender: "信用卡羊毛群",
            sourceMessageID: "wx:12345@chatroom:55501",
            imageFilePaths: ["/tmp/poster.jpg"],
            discoveredAt: now.addingTimeInterval(7200)
        )
        let match2 = DeduplicationService.findDuplicate(for: wechatPosterCampaign, in: [smsCampaign], now: now)
        if case .similarDeal(let existing) = match2 {
            #expect(existing.id == smsCampaign.id)
            let merged = DeduplicationService.merge(incoming: wechatPosterCampaign, into: existing)
            #expect(merged.campaign?.currentValue == 5000) // Preserves user's existing progress!
            #expect(merged.associatedSources.contains(where: { $0.sourceKind == .wechat }))
            #expect(merged.imageFilePaths.contains("/tmp/poster.jpg")) // Preserves WeChat poster!
            #expect(merged.actionEntries.contains(where: { $0.value == "https://mp.weixin.qq.com/s/cmb88" }))
        } else {
            Issue.record("Expected cross-source campaign structural dedup between SMS and WeChat")
        }
    }

    @Test("Gap-resilient WeChat sync recovers out-of-order offline bursts across newly rotated shards with zero duplicates")
    func testGapResilientSyncAcrossWeChatRestartAndShardRotation() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("wx-gap-\(UUID().uuidString)")
        let cacheDir = root.appendingPathComponent("cache", isDirectory: true)
        let accountDir = root.appendingPathComponent("xwechat_files/wxid_gap_ab12", isDirectory: true)
        let dbStorage = accountDir.appendingPathComponent("db_storage", isDirectory: true)
        try FileManager.default.createDirectory(at: dbStorage.appendingPathComponent("contact"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dbStorage.appendingPathComponent("session"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dbStorage.appendingPathComponent("message"), withIntermediateDirectories: true)
        let (repo, repoDir) = try makeTempRepo(label: "wx-gap-repo")
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: repoDir)
        }

        let rawKeyHex = String(repeating: "d5", count: 32)
        let rawKey = try WeChatSQLCipherDecryptor.parseRawKey(hex: rawKeyHex)
        let groupTalker = "88888@chatroom"
        let groupTable = "Msg_\(WeChatImageDecoder.md5Hex(groupTalker))"
        let baseUnix: Int64 = 1_786_000_000

        try writeEncryptedWeChatDB(to: dbStorage.appendingPathComponent("contact/contact.db"), rawKey: rawKey, saltSeed: 1) { db in
            try db.execute(sql: "CREATE TABLE contact (username TEXT PRIMARY KEY, remark TEXT, nick_name TEXT, alias TEXT, verify_flag INTEGER DEFAULT 0);")
            try db.execute(sql: "INSERT INTO contact VALUES ('\(groupTalker)', '常旅客群', '', '', 0);")
        }
        try writeEncryptedWeChatDB(to: dbStorage.appendingPathComponent("message/message_0.db"), rawKey: rawKey, saltSeed: 2) { db in
            try db.execute(sql: "CREATE TABLE Name2Id (rowid INTEGER PRIMARY KEY, user_name TEXT);")
            try db.execute(sql: "INSERT INTO Name2Id VALUES (1, 'wxid_u1');")
            try db.execute(sql: "CREATE TABLE [\(groupTable)] (sort_seq INTEGER, server_id INTEGER, local_type INTEGER, real_sender_id INTEGER, create_time INTEGER, message_content BLOB, compress_content BLOB, WCDB_CT_message_content INTEGER, packed_info_data BLOB);")
            // Old history message before user enabled monitoring
            try db.execute(sql: "INSERT INTO [\(groupTable)] VALUES (1000, 10001, 1, 1, \(baseUnix - 10_000), 'wxid_u1:\n很早之前的历史消息', NULL, 0, NULL);")
        }

        let config = WeChatSyncConfig(
            accountID: "wxid_gap_ab12",
            customDataDirectoryPath: root.appendingPathComponent("xwechat_files").path,
            dbKeyHex: rawKeyHex,
            monitoringEnabled: true,
            monitoredTargets: [WeChatMonitoredTarget(username: groupTalker, displayName: "常旅客群", category: .group)]
        )
        let reader = WeChatDatabaseReader(cacheRootURL: cacheDir)

        // Step 1: First sync initializes cursor at sort_seq=1000 without dumping old history!
        let initBatch = try await WeChatGapResilientSyncService.fetchIncrementalBatch(
            config: config,
            reader: reader,
            repository: repo,
            now: Date(timeIntervalSince1970: TimeInterval(baseUnix))
        )
        #expect(initBatch.initializedTalkers == [groupTalker])
        #expect(initBatch.newMessages.isEmpty)

        // Step 2: Simulate WeChat exiting & logging back in later:
        // - A pre-monitoring message (baseUnix - 1800, BEFORE baselineCreateTime!) MUST NOT be dumped by 72h lookback!
        // - A post-monitoring out-of-order offline message (baseUnix + 120, lower sort_seq=950) MUST be recovered!
        // - A brand-new rotated shard `message_1.db` appears with sort_seq=2000!
        try await Task.sleep(for: .milliseconds(50))
        try writeEncryptedWeChatDB(to: dbStorage.appendingPathComponent("message/message_0.db"), rawKey: rawKey, saltSeed: 4) { db in
            try db.execute(sql: "CREATE TABLE Name2Id (rowid INTEGER PRIMARY KEY, user_name TEXT);")
            try db.execute(sql: "INSERT INTO Name2Id VALUES (1, 'wxid_u1');")
            try db.execute(sql: "CREATE TABLE [\(groupTable)] (sort_seq INTEGER, server_id INTEGER, local_type INTEGER, real_sender_id INTEGER, create_time INTEGER, message_content BLOB, compress_content BLOB, WCDB_CT_message_content INTEGER, packed_info_data BLOB);")
            try db.execute(sql: "INSERT INTO [\(groupTable)] VALUES (1000, 10001, 1, 1, \(baseUnix - 10_000), 'wxid_u1:\n很早之前的历史消息', NULL, 0, NULL);")
            try db.execute(sql: "INSERT INTO [\(groupTable)] VALUES (900, 10099, 1, 1, \(baseUnix - 1800), 'wxid_u1:\n开启监听前的旧消息，不应被72h回看误抓', NULL, 0, NULL);")
            try db.execute(sql: "INSERT INTO [\(groupTable)] VALUES (950, 10002, 1, 1, \(baseUnix + 120), 'wxid_u1:\n微信重连补拉的离线消息：国航飞满4航段赠5000里程', NULL, 0, NULL);")
        }
        try writeEncryptedWeChatDB(to: dbStorage.appendingPathComponent("message/message_1.db"), rawKey: rawKey, saltSeed: 5) { db in
            try db.execute(sql: "CREATE TABLE Name2Id (rowid INTEGER PRIMARY KEY, user_name TEXT);")
            try db.execute(sql: "INSERT INTO Name2Id VALUES (1, 'wxid_u1');")
            try db.execute(sql: "CREATE TABLE [\(groupTable)] (sort_seq INTEGER, server_id INTEGER, local_type INTEGER, real_sender_id INTEGER, create_time INTEGER, message_content BLOB, compress_content BLOB, WCDB_CT_message_content INTEGER, packed_info_data BLOB);")
            try db.execute(sql: "INSERT INTO [\(groupTable)] VALUES (2000, 10003, 1, 1, \(baseUnix + 600), 'wxid_u1:\n新分片消息：东航积分加赠50%', NULL, 0, NULL);")
        }

        let gapBatch = try await WeChatGapResilientSyncService.fetchIncrementalBatch(
            config: config,
            reader: reader,
            repository: repo,
            forceGapLookback: true,
            now: Date(timeIntervalSince1970: TimeInterval(baseUnix + 1000))
        )
        #expect(gapBatch.ranGapLookback == true)
        #expect(Set(gapBatch.newMessages.map(\.serverID)) == Set([10002, 10003]))
        #expect(!gapBatch.newMessages.contains(where: { $0.serverID == 10099 }))

        // Wrong key on already-cached DB MUST fail `testConnection` (cache bound to key hash!).
        var wrongConfig = config
        wrongConfig.dbKeyHex = String(repeating: "ee", count: 32)
        var wrongKeyFailed = false
        do {
            _ = try await reader.testConnection(config: wrongConfig)
        } catch {
            wrongKeyFailed = true
        }
        #expect(wrongKeyFailed == true)

        // Multi-bank roundup article sharing the same `mp.weixin.qq.com` URL MUST NOT merge different banks!
        let roundupURL = "https://mp.weixin.qq.com/s?__biz=MzA5&mid=5000&idx=1"
        let nowDate = Date(timeIntervalSince1970: TimeInterval(baseUnix))
        let expDate = nowDate.addingTimeInterval(15 * 86_400)
        let cmbDeal = DealItem(
            offerKind: .reward, issuerName: "招商银行", domain: .bank,
            title: "招行周三5折券", benefitSummary: "5折美食券", expireTime: expDate,
            actionEntries: [ActionEntry(kind: .link, label: "链接", value: roundupURL)],
            sourceKind: .wechat, discoveredAt: nowDate
        )
        let ccbDeal = DealItem(
            offerKind: .reward, issuerName: "中国建设银行", domain: .bank,
            title: "建行龙卡立减20元", benefitSummary: "满100减20", expireTime: expDate,
            actionEntries: [ActionEntry(kind: .link, label: "链接", value: roundupURL)],
            sourceKind: .wechat, discoveredAt: nowDate
        )
        if case .unique = DeduplicationService.findDuplicate(for: ccbDeal, in: [cmbDeal], now: nowDate) {
            // Expected!
        } else {
            Issue.record("Distinct banks sharing a roundup WeChat article URL must not merge")
        }

        // Nested escaped `</content>` inside quote `<refermsg>` MUST NOT truncate before outer `</content>`.
        let nestedQuoteXML = "<msg><appmsg><title>回复</title><refermsg><displayname>Alice</displayname><type>1</type><content>前段 &lt;/content&gt; 后段保留</content></refermsg></appmsg></msg>"
        let qType = Int64(bitPattern: (UInt64(57) << 32) | UInt64(49))
        let decodedQuote = WeChatMessageDecoder.decodeRow(
            talker: "123@chatroom", talkerDisplayName: "群", talkerCategory: .group,
            sortSeq: 1, serverID: 1, localType: qType, senderFromName2Id: "wxid_a",
            createTimeUnix: baseUnix, messageContentData: Data(nestedQuoteXML.utf8),
            compressContentData: nil, wcdbCT: nil, packedInfoData: nil
        )
        #expect(decodedQuote.first?.quotedSummary?.contains("后段保留") == true)

        // Record those two as processed and advance cursors -> next sync MUST return 0 new messages!
        for msg in gapBatch.newMessages {
            try await repo.upsertScanLog(ScanLogEntry(
                sourceKind: .wechat,
                sender: msg.talkerDisplayName,
                sourceMessageID: msg.sourceMessageID,
                snippet: msg.textContent,
                rawText: msg.textContent,
                outcome: .notDeal
            ))
        }
        try await repo.advanceWeChatCursors(gapBatch.cursorsToAdvance)

        let repeatBatch = try await WeChatGapResilientSyncService.fetchIncrementalBatch(
            config: config,
            reader: reader,
            repository: repo,
            forceGapLookback: true,
            now: Date(timeIntervalSince1970: TimeInterval(baseUnix + 1500))
        )
        #expect(repeatBatch.newMessages.isEmpty)
        #expect(repeatBatch.skippedAlreadyProcessed >= 2)
    }
}
