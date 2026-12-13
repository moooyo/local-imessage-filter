import CloudKit
import DealRadarCore
import DealRadarMacIngestion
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

    @Test("Multi-Mac per-account keys coexist, image-download race holds cursor, and associated_sources/tombstones/canonicalHash prevent duplicate re-ingestion")
    func testMultiMacKeysImageGraceAndCrossSourceDedupHardening() async throws {
        // 1. Multi-Mac per-account key merge preserves BOTH Mac A and Mac B installation keys!
        let t1 = Date(timeIntervalSince1970: 1_786_000_000)
        let t2 = Date(timeIntervalSince1970: 1_786_000_120)
        let keyA = String(repeating: "1a", count: 32)
        let keyB = String(repeating: "2b", count: 32)
        let macA = WeChatSyncConfig(
            accountID: "wxid_user_1111",
            dbKeyHex: keyA,
            monitoringEnabled: true,
            monitoredTargets: [WeChatMonitoredTarget(username: "g1@chatroom", displayName: "群1", category: .group)],
            updatedAt: t1,
            hlcTimestamp: HybridLogicalClock(physicalMs: 1_786_000_000_000, logical: 0, nodeID: "MAC-A").encodedString
        )
        let macB = WeChatSyncConfig(
            accountID: "wxid_user_2222",
            dbKeyHex: keyB,
            monitoringEnabled: true,
            monitoredTargets: [
                WeChatMonitoredTarget(username: "g1@chatroom", displayName: "群1", category: .group),
                WeChatMonitoredTarget(username: "gh_cmb", displayName: "招行", category: .subscription)
            ],
            updatedAt: t2,
            hlcTimestamp: HybridLogicalClock(physicalMs: 1_786_000_120_000, logical: 0, nodeID: "MAC-B").encodedString
        )
        let mergedOnA = WeChatConfigMergeService.merge(local: macA, remote: macB)
        #expect(mergedOnA.accountID == "wxid_user_1111")
        #expect(mergedOnA.dbKeyHex == keyA)
        #expect(mergedOnA.credentials(for: "wxid_user_1111").dbKeyHex == keyA)
        #expect(mergedOnA.credentials(for: "wxid_user_2222").dbKeyHex == keyB)
        #expect(mergedOnA.monitoredTargets.count == 2)

        // 2. Talker-agnostic canonicalContentForHash produces identical hash for same promo forwarded to 2 groups!
        let msgG1 = WeChatDecodedMessage(
            sourceMessageID: "wx:g1@chatroom:101", talker: "g1@chatroom", talkerDisplayName: "羊毛群A",
            talkerCategory: .group, sortSeq: 1, serverID: 101, createTime: t1, msgType: 1,
            textContent: "招行满3000返50立减金 https://mp.weixin.qq.com/s?__biz=1&mid=2&idx=1"
        )
        let msgG2 = WeChatDecodedMessage(
            sourceMessageID: "wx:g2@chatroom:202", talker: "g2@chatroom", talkerDisplayName: "卡友群B",
            talkerCategory: .group, sortSeq: 5, serverID: 202, createTime: t2, msgType: 1,
            textContent: "招行满3000返50立减金 https://mp.weixin.qq.com/s?__biz=1&mid=2&idx=1"
        )
        #expect(
            DeduplicationService.contentHash(text: msgG1.canonicalContentForHash, imagePaths: [])
            == DeduplicationService.contentHash(text: msgG2.canonicalContentForHash, imagePaths: [])
        )

        // 3. Same-bank roundup article sharing a `mp.weixin.qq.com` URL with unrelated offers MUST NOT falsely merge!
        let roundupURL = "https://mp.weixin.qq.com/s?__biz=MzA1&mid=9001&idx=1"
        let exp = t1.addingTimeInterval(14 * 86_400)
        let offer1 = DealItem(
            offerKind: .reward, issuerName: "招商银行", domain: .bank,
            title: "招行周三五折美食券", benefitSummary: "满100减50餐饮代金券", expireTime: exp,
            actionEntries: [ActionEntry(kind: .link, label: "链接", value: roundupURL)],
            sourceKind: .wechat, discoveredAt: t1
        )
        let offer2 = DealItem(
            offerKind: .reward, issuerName: "招商银行", domain: .bank,
            title: "招行十元风暴行李箱兑换资格", benefitSummary: "集满100只喵兑换双肩包", expireTime: exp,
            actionEntries: [ActionEntry(kind: .link, label: "链接", value: roundupURL)],
            sourceKind: .wechat, discoveredAt: t1
        )
        if case .unique = DeduplicationService.findDuplicate(for: offer2, in: [offer1], now: t1) {
            // Expected!
        } else {
            Issue.record("Two unrelated offers from the same bank in one roundup article must not merge")
        }

        // 4. `associated_sources` and soft-deleted deal tombstones MUST both appear in `loadDealDeduplicationKeys()` & `hasDealMatching()`.
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("wx-hardening-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let repo = try DealRepository(container: DatabaseContainer(databaseURL: tmpDir.appendingPathComponent("test.sqlite")))

        let deal = DealItem(
            offerKind: .reward, issuerName: "招商银行", domain: .bank,
            title: "招行30元立减金", benefitSummary: "30元微信立减金",
            sourceKind: .messages, sourceMessageID: "sms:primary:1", contentHash: "hash_primary",
            associatedSources: [
                AssociatedSource(sourceKind: .wechat, sender: "羊毛群", sourceMessageID: "wx:g1@chatroom:555", rawText: "招行30元立减金")
            ]
        )
        try await repo.upsertLocalDeal(deal)
        #expect(await repo.hasDealMatching(sourceMessageID: "wx:g1@chatroom:555", contentHash: "") == true)
        #expect(await repo.loadDealDeduplicationKeys().messageIDs.contains("wx:g1@chatroom:555") == true)

        // Soft-delete deal -> tombstone MUST still block re-ingestion!
        try await repo.softDeleteDeals(ids: [deal.id])
        #expect(await repo.hasDealMatching(sourceMessageID: "sms:primary:1", contentHash: "") == true)
        #expect(await repo.hasDealMatching(sourceMessageID: "wx:g1@chatroom:555", contentHash: "") == true)

        // 5. Image-download race grace window holds cursor when recent (<90s) image `.dat` is missing, then advances once `.dat` lands!
        let accountDir = tmpDir.appendingPathComponent("xwechat_files/wxid_img_race_9999", isDirectory: true)
        let dbStorage = accountDir.appendingPathComponent("db_storage", isDirectory: true)
        try FileManager.default.createDirectory(at: dbStorage.appendingPathComponent("contact"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dbStorage.appendingPathComponent("message"), withIntermediateDirectories: true)
        let rawKeyHex = String(repeating: "3c", count: 32)
        let rawKey = try WeChatSQLCipherDecryptor.parseRawKey(hex: rawKeyHex)
        let groupID = "88888@chatroom"
        let groupTable = "Msg_\(WeChatImageDecoder.md5Hex(groupID))"
        let baseUnix: Int64 = 1_786_500_000
        let imgMD5 = "0123456789abcdef0123456789abcdef"

        // Build protobuf `packed_info_data` with Field 3 -> Field 4 = imgMD5.
        var field4 = Data([0x22, UInt8(imgMD5.utf8.count)])
        field4.append(contentsOf: imgMD5.utf8)
        var packed = Data([0x1A, UInt8(field4.count)])
        packed.append(field4)

        try writeEncryptedWeChatDB(to: dbStorage.appendingPathComponent("contact/contact.db"), rawKey: rawKey, saltSeed: 11) { db in
            try db.execute(sql: "CREATE TABLE contact (username TEXT PRIMARY KEY, remark TEXT, nick_name TEXT, alias TEXT, verify_flag INTEGER);")
            try db.execute(sql: "INSERT INTO contact VALUES ('\(groupID)', '海报群', '', '', 0);")
        }
        try writeEncryptedWeChatDB(to: dbStorage.appendingPathComponent("message/message_0.db"), rawKey: rawKey, saltSeed: 12) { db in
            try db.execute(sql: "CREATE TABLE Name2Id (rowid INTEGER PRIMARY KEY, user_name TEXT);")
            try db.execute(sql: "INSERT INTO Name2Id VALUES (1, 'wxid_u1');")
            try db.execute(sql: "CREATE TABLE [\(groupTable)] (sort_seq INTEGER, server_id INTEGER, local_type INTEGER, real_sender_id INTEGER, create_time INTEGER, message_content BLOB, compress_content BLOB, WCDB_CT_message_content INTEGER, packed_info_data BLOB);")
            try db.execute(sql: "INSERT INTO [\(groupTable)] VALUES (10, 1, 1, 1, \(baseUnix - 600), 'wxid_u1:\n旧消息', NULL, 0, NULL);")
        }

        let reader = WeChatDatabaseReader(cacheRootURL: tmpDir.appendingPathComponent("cache"))
        let cfg = WeChatSyncConfig(
            accountID: "wxid_img_race_9999",
            customDataDirectoryPath: tmpDir.appendingPathComponent("xwechat_files").path,
            dbKeyHex: rawKeyHex,
            monitoringEnabled: true,
            monitoredTargets: [WeChatMonitoredTarget(username: groupID, displayName: "海报群", category: .group)]
        )
        // Initialize baseline at sort_seq = 10.
        _ = try await WeChatGapResilientSyncService.fetchIncrementalBatch(
            config: cfg, reader: reader, repository: repo,
            now: Date(timeIntervalSince1970: TimeInterval(baseUnix))
        )

        // Now an image message (sort_seq = 20, msgType = 3) arrives 10s ago, BEFORE its `.dat` file is written to disk!
        try writeEncryptedWeChatDB(to: dbStorage.appendingPathComponent("message/message_0.db"), rawKey: rawKey, saltSeed: 13) { db in
            try db.execute(sql: "CREATE TABLE Name2Id (rowid INTEGER PRIMARY KEY, user_name TEXT);")
            try db.execute(sql: "INSERT INTO Name2Id VALUES (1, 'wxid_u1');")
            try db.execute(sql: "CREATE TABLE [\(groupTable)] (sort_seq INTEGER, server_id INTEGER, local_type INTEGER, real_sender_id INTEGER, create_time INTEGER, message_content BLOB, compress_content BLOB, WCDB_CT_message_content INTEGER, packed_info_data BLOB);")
            try db.execute(sql: "INSERT INTO [\(groupTable)] VALUES (10, 1, 1, 1, \(baseUnix - 600), 'wxid_u1:\n旧消息', NULL, 0, NULL);")
            try db.execute(sql: "INSERT INTO [\(groupTable)] VALUES (20, 2, 3, 1, \(baseUnix + 10), '', NULL, 0, ?);", arguments: [packed])
        }

        let pendingBatch = try await WeChatGapResilientSyncService.fetchIncrementalBatch(
            config: cfg, reader: reader, repository: repo,
            now: Date(timeIntervalSince1970: TimeInterval(baseUnix + 20))
        )
        #expect(pendingBatch.hasPendingImages == true)
        #expect(pendingBatch.newMessages.isEmpty)
        #expect(pendingBatch.cursorsToAdvance.first?.lastSortSeq == 10)

        // Now WeChat finishes downloading `<md5>.dat` -> next poll picks it up cleanly and advances cursor to 20!
        let imgDir = accountDir.appendingPathComponent("msg/attach/\(WeChatImageDecoder.md5Hex(groupID))/2026-12/Img", isDirectory: true)
        try FileManager.default.createDirectory(at: imgDir, withIntermediateDirectories: true)
        let fakeJpg = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0xFF, 0xD9])
        try fakeJpg.write(to: imgDir.appendingPathComponent("\(imgMD5).dat"))

        let readyBatch = try await WeChatGapResilientSyncService.fetchIncrementalBatch(
            config: cfg, reader: reader, repository: repo,
            now: Date(timeIntervalSince1970: TimeInterval(baseUnix + 25))
        )
        #expect(readyBatch.hasPendingImages == false)
        #expect(readyBatch.newMessages.count == 1)
        #expect(readyBatch.newMessages[0].serverID == 2)
        #expect(readyBatch.cursorsToAdvance.first?.lastSortSeq == 20)

        // 6. Per-shard incremental skip: with 2 shards (cold message_0 + hot message_1), updating ONLY message_1
        //    after committing clean checkpoints scans 1 shard and skips the unchanged cold shard, while gap lookback forces all!
        try await repo.advanceWeChatCursors(readyBatch.cursorsToAdvance)
        try writeEncryptedWeChatDB(to: dbStorage.appendingPathComponent("message/message_1.db"), rawKey: rawKey, saltSeed: 14) { db in
            try db.execute(sql: "CREATE TABLE Name2Id (rowid INTEGER PRIMARY KEY, user_name TEXT);")
            try db.execute(sql: "INSERT INTO Name2Id VALUES (1, 'wxid_u1');")
            try db.execute(sql: "CREATE TABLE [\(groupTable)] (sort_seq INTEGER, server_id INTEGER, local_type INTEGER, real_sender_id INTEGER, create_time INTEGER, message_content BLOB, compress_content BLOB, WCDB_CT_message_content INTEGER, packed_info_data BLOB);")
            try db.execute(sql: "INSERT INTO [\(groupTable)] VALUES (30, 3, 1, 1, \(baseUnix + 30), 'wxid_u1:\n第一条热分片消息', NULL, 0, NULL);")
        }

        let firstTwoShardBatch = try await WeChatGapResilientSyncService.fetchIncrementalBatch(
            config: cfg, reader: reader, repository: repo,
            now: Date(timeIntervalSince1970: TimeInterval(baseUnix + 35))
        )
        #expect(firstTwoShardBatch.scannedShardCount == 2)
        #expect(firstTwoShardBatch.skippedShardCount == 0)
        #expect(firstTwoShardBatch.newMessages.map(\.serverID) == [3])
        try await repo.advanceWeChatCursors(firstTwoShardBatch.cursorsToAdvance)
        await WeChatGapResilientSyncService.commitCleanSyncCheckpoints(for: firstTwoShardBatch, reader: reader)

        // Mutate ONLY `message_1.db` -> cold `message_0.db` MUST be skipped!
        try writeEncryptedWeChatDB(to: dbStorage.appendingPathComponent("message/message_1.db"), rawKey: rawKey, saltSeed: 15) { db in
            try db.execute(sql: "CREATE TABLE Name2Id (rowid INTEGER PRIMARY KEY, user_name TEXT);")
            try db.execute(sql: "INSERT INTO Name2Id VALUES (1, 'wxid_u1');")
            try db.execute(sql: "CREATE TABLE [\(groupTable)] (sort_seq INTEGER, server_id INTEGER, local_type INTEGER, real_sender_id INTEGER, create_time INTEGER, message_content BLOB, compress_content BLOB, WCDB_CT_message_content INTEGER, packed_info_data BLOB);")
            try db.execute(sql: "INSERT INTO [\(groupTable)] VALUES (30, 3, 1, 1, \(baseUnix + 30), 'wxid_u1:\n第一条热分片消息', NULL, 0, NULL);")
            try db.execute(sql: "INSERT INTO [\(groupTable)] VALUES (40, 4, 1, 1, \(baseUnix + 40), 'wxid_u1:\n第二条热分片消息', NULL, 0, NULL);")
        }

        let hotOnlyBatch = try await WeChatGapResilientSyncService.fetchIncrementalBatch(
            config: cfg, reader: reader, repository: repo,
            now: Date(timeIntervalSince1970: TimeInterval(baseUnix + 45))
        )
        #expect(hotOnlyBatch.scannedShardCount == 1)
        #expect(hotOnlyBatch.skippedShardCount == 1)
        #expect(hotOnlyBatch.newMessages.map(\.serverID) == [4])

        // Gap lookback MUST override per-shard skip and inspect all shards!
        let forcedAllBatch = try await WeChatGapResilientSyncService.fetchIncrementalBatch(
            config: cfg, reader: reader, repository: repo,
            forceGapLookback: true,
            now: Date(timeIntervalSince1970: TimeInterval(baseUnix + 50))
        )
        #expect(forcedAllBatch.scannedShardCount == 2)
        #expect(forcedAllBatch.skippedShardCount == 0)
    }

    @Test("WeChatMessageBundler stitches same-sender text + follow-up screenshot + path across interleaved group chatter while isolating distinct cards and subscription articles")
    func testGroupMessageBundler() {
        let base = Date(timeIntervalSince1970: 1_786_600_000)
        let m1 = WeChatDecodedMessage(
            sourceMessageID: "wx:g1@chatroom:1", talker: "g1@chatroom", talkerDisplayName: "港卡群",
            talkerCategory: .group, senderUsername: "wxid_alice", senderDisplayName: "Alice",
            sortSeq: 10, serverID: 1, createTime: base, msgType: 1,
            textContent: "汇丰Pulse刚出新活动，消费满5000返200港币"
        )
        // Interleaved chatter from Bob should NOT break Alice's text -> screenshot -> path sequence!
        let mBob = WeChatDecodedMessage(
            sourceMessageID: "wx:g1@chatroom:2", talker: "g1@chatroom", talkerDisplayName: "港卡群",
            talkerCategory: .group, senderUsername: "wxid_bob", senderDisplayName: "Bob",
            sortSeq: 11, serverID: 2, createTime: base.addingTimeInterval(8), msgType: 1,
            textContent: "收到蹲一个"
        )
        let m2 = WeChatDecodedMessage(
            sourceMessageID: "wx:g1@chatroom:3", talker: "g1@chatroom", talkerDisplayName: "港卡群",
            talkerCategory: .group, senderUsername: "wxid_alice", senderDisplayName: "Alice",
            sortSeq: 12, serverID: 3, createTime: base.addingTimeInterval(20), msgType: 3,
            imageMD5: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
        )
        let m3 = WeChatDecodedMessage(
            sourceMessageID: "wx:g1@chatroom:4", talker: "g1@chatroom", talkerDisplayName: "港卡群",
            talkerCategory: .group, senderUsername: "wxid_alice", senderDisplayName: "Alice",
            sortSeq: 13, serverID: 4, createTime: base.addingTimeInterval(45), msgType: 1,
            textContent: "路径：Reward+ App -> 登记活动"
        )
        // Two distinct subscription articles sent at the exact same second MUST stay separate!
        let sub1 = WeChatDecodedMessage(
            sourceMessageID: "wx:gh_cmb:10:item_0", talker: "gh_cmb", talkerDisplayName: "招行信用卡",
            talkerCategory: .subscription, senderUsername: "gh_cmb", senderDisplayName: "招行信用卡",
            sortSeq: 100, serverID: 10, createTime: base, msgType: 49, subType: 5,
            title: "周三五折券", cardURL: "https://mp.weixin.qq.com/s?__biz=1&mid=1&idx=1"
        )
        let sub2 = WeChatDecodedMessage(
            sourceMessageID: "wx:gh_cmb:10:item_1", talker: "gh_cmb", talkerDisplayName: "招行信用卡",
            talkerCategory: .subscription, senderUsername: "gh_cmb", senderDisplayName: "招行信用卡",
            sortSeq: 100, serverID: 10, createTime: base, msgType: 49, subType: 5,
            title: "十元风暴", cardURL: "https://mp.weixin.qq.com/s?__biz=1&mid=1&idx=2"
        )
        // Two distinct rich cards forwarded by Alice within 10s MUST stay separate!
        let cardA = WeChatDecodedMessage(
            sourceMessageID: "wx:g1@chatroom:5", talker: "g1@chatroom", talkerDisplayName: "港卡群",
            talkerCategory: .group, senderUsername: "wxid_alice", senderDisplayName: "Alice",
            sortSeq: 20, serverID: 5, createTime: base.addingTimeInterval(400), msgType: 49, subType: 5,
            title: "工行立减金", cardURL: "https://mp.weixin.qq.com/s?__biz=2&mid=1&idx=1"
        )
        let cardB = WeChatDecodedMessage(
            sourceMessageID: "wx:g1@chatroom:6", talker: "g1@chatroom", talkerDisplayName: "港卡群",
            talkerCategory: .group, senderUsername: "wxid_alice", senderDisplayName: "Alice",
            sortSeq: 21, serverID: 6, createTime: base.addingTimeInterval(410), msgType: 49, subType: 5,
            title: "建行消费券", cardURL: "https://mp.weixin.qq.com/s?__biz=3&mid=2&idx=1"
        )

        let bundles = WeChatMessageBundler.bundle([m1, mBob, m2, m3, sub1, sub2, cardA, cardB])
        // Expected: Alice's 3-msg bundle + Bob's 1-msg bundle + sub1 + sub2 + cardA + cardB = 6 bundles!
        #expect(bundles.count == 6)

        let aliceBurst = bundles.first { $0.primaryMessageID == "wx:g1@chatroom:1" }
        #expect(aliceBurst?.allSourceMessageIDs == ["wx:g1@chatroom:1", "wx:g1@chatroom:3", "wx:g1@chatroom:4"])
        #expect(aliceBurst?.hasImages == true)
        #expect(aliceBurst?.formattedForAI.contains("汇丰Pulse") == true)
        #expect(aliceBurst?.formattedForAI.contains("Reward+ App") == true)
        #expect(aliceBurst?.formattedForAI.contains("[附图片]") == true)

        // Verify deterministic 2-case image relevance filter (QR code, promo poster, vs receipt/meme noise).
        #expect(WeChatMessageBundler.classifyImageRelevance(ocrText: "", qrPayloads: ["https://wx.abchina.com/a"]) == .qrCode)
        #expect(WeChatMessageBundler.classifyImageRelevance(ocrText: "工银信用卡岁末感恩礼 每日抽取微信立减金 活动期至12月31日", qrPayloads: []) == .promoPoster)
        #expect(WeChatMessageBundler.classifyImageRelevance(ocrText: "银联交易详情 -¥21.00 交易单号 123456 支付成功", qrPayloads: []) == .noise)
        #expect(WeChatMessageBundler.classifyImageRelevance(ocrText: "哈哈哈笑死我了", qrPayloads: []) == .noise)

        // Verify local group image pre-filter activates for on-device Apple AI, hybrid local vision routing,
        // and local/LAN OpenAI-compatible servers (oMLX), while skipping official subscription accounts & public cloud VLMs.
        var appleSettings = AppSettings()
        appleSettings.aiEngineMode = .appleOnDevice
        #expect(WeChatMessageBundler.shouldRunLocalGroupImagePreFilter(talkerCategory: .group, settings: appleSettings) == true)
        #expect(WeChatMessageBundler.shouldRunLocalGroupImagePreFilter(talkerCategory: .subscription, settings: appleSettings) == false)

        var omlxSettings = AppSettings()
        omlxSettings.aiEngineMode = .cloudAPI
        omlxSettings.cloudProvider = .openAICompatible
        omlxSettings.cloudBaseURL = "http://127.0.0.1:8000/v1"
        omlxSettings.cloudVisionStrategy = .sendImagesAndOCR
        #expect(WeChatMessageBundler.shouldRunLocalGroupImagePreFilter(talkerCategory: .group, settings: omlxSettings) == true)
        #expect(WeChatMessageBundler.shouldRunLocalGroupImagePreFilter(talkerCategory: .subscription, settings: omlxSettings) == false)

        var publicCloudSettings = AppSettings()
        publicCloudSettings.aiEngineMode = .cloudAPI
        publicCloudSettings.cloudProvider = .openAICompatible
        publicCloudSettings.cloudBaseURL = "https://api.openai.com/v1"
        publicCloudSettings.cloudVisionStrategy = .sendImagesAndOCR
        #expect(WeChatMessageBundler.shouldRunLocalGroupImagePreFilter(talkerCategory: .group, settings: publicCloudSettings) == false)
        publicCloudSettings.cloudVisionStrategy = .routeImagesToLocalAI
        #expect(WeChatMessageBundler.shouldRunLocalGroupImagePreFilter(talkerCategory: .group, settings: publicCloudSettings) == true)

        // Verify `IssuerRegistry.findFirstKnownIssuer` & `matchOfficialURLHost` + alias normalization.
        #expect(IssuerRegistry.findFirstKnownIssuer(in: "【微信群：羊毛群】\n中行汽车卡消费满3000领30加油券")?.canonicalName == "中国银行")
        #expect(IssuerRegistry.findFirstKnownIssuer(in: "【微信群：羊毛群】\n华夏xyk 领2次 https://content.cup.com.cn/a")?.canonicalName == "华夏银行")
        #expect(IssuerRegistry.matchOfficialURLHost(in: "https://rmb.pingan.com.cn/t/5dyYl")?.canonicalName == "平安银行")
        #expect(IssuerRegistry.matchOfficialURLHost(in: "https://m.jiniutech.com/qs/huaxing/benefit")?.canonicalName == "华兴银行")
        #expect(IssuerRegistry.canonicalName(for: "中国平安") == "平安银行")
        #expect(IssuerRegistry.canonicalName(for: "Alipay HK") == "AlipayHK")

        // Verify upgraded Level-2 dedup: merges same-month cross-week reposts with paraphrased titles,
        // while keeping distinct spend tiers (`满2万返30` vs `满5万返100`) and distinct months (`11月` vs `12月`) separate!
        let dec1 = Date(timeIntervalSince1970: 1_796_083_200)
        let dec9 = dec1.addingTimeInterval(8 * 86_400)
        let dec31 = dec1.addingTimeInterval(30 * 86_400)
        let icbcA = DealItem(
            offerKind: .reward, issuerName: "中国工商银行", domain: .bank,
            title: "刷卡金天天抽 至高得8.8元刷卡金", benefitSummary: "每日参与刷卡金抽奖，最高可获得8.8元刷卡金",
            expireTime: dec31, sourceKind: .wechat, discoveredAt: dec1
        )
        let icbcB = DealItem(
            offerKind: .reward, issuerName: "中国工商银行", domain: .bank,
            title: "工行刷卡金天天抽 最高8.8元", benefitSummary: "参与每日抽奖，最高可获得8.8元刷卡金",
            expireTime: dec31, sourceKind: .wechat, discoveredAt: dec9
        )
        if case .similarDeal = DeduplicationService.findDuplicate(for: icbcB, in: [icbcA], now: dec9) {
            // Expected merge!
        } else {
            Issue.record("Cross-week same-issuer paraphrased deal with matching 8.8元 benefit should merge")
        }

        let abc2w = DealItem(
            offerKind: .campaign, issuerName: "中国农业银行", domain: .bank,
            title: "农行信用卡12月消费满2万返30元刷卡金", benefitSummary: "12月累计消费满2万元返30元刷卡金",
            expireTime: dec31, sourceKind: .wechat, discoveredAt: dec1
        )
        let abc5w = DealItem(
            offerKind: .campaign, issuerName: "中国农业银行", domain: .bank,
            title: "农行信用卡12月消费满5万返100元刷卡金", benefitSummary: "12月累计消费满5万元返100元刷卡金",
            expireTime: dec31, sourceKind: .wechat, discoveredAt: dec9
        )
        if case .unique = DeduplicationService.findDuplicate(for: abc5w, in: [abc2w], now: dec9) {
            // Expected distinct tiers!
        } else {
            Issue.record("Distinct spend tiers (满2万返30 vs 满5万返100) must NOT falsely merge")
        }

        let bocNov = DealItem(
            offerKind: .campaign, issuerName: "中国银行", domain: .bank,
            title: "中国银行尊享升金有礼（11月）", benefitSummary: "报名参与尊享升金有礼活动",
            sourceKind: .wechat, discoveredAt: dec1
        )
        let bocDec = DealItem(
            offerKind: .campaign, issuerName: "中国银行", domain: .bank,
            title: "中国银行尊享升金有礼（12月）", benefitSummary: "报名参与尊享升金有礼活动",
            sourceKind: .wechat, discoveredAt: dec9
        )
        if case .unique = DeduplicationService.findDuplicate(for: bocDec, in: [bocNov], now: dec9) {
            // Expected distinct monthly periods!
        } else {
            Issue.record("Distinct monthly period titles (11月 vs 12月) must NOT merge")
        }
    }
}
