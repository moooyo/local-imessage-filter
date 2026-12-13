import DealRadarCore
import DealRadarMacIngestion
import DealRadarSync
import Foundation
import GRDB
import SQLite3
import Testing
import WebKit

@Suite("DealRadar Security, Sync, Privacy & Reliability Hardening Tests")
struct DealRadarSecurityAndSyncHardeningTests {

    private func makeTempRepository(label: String) throws -> (DealRepository, URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("dealradar-sec-hardening-\(label)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dbURL = dir.appendingPathComponent("dealradar.sqlite")
        let repo = try DealRepository(databaseURL: dbURL)
        return (repo, dir)
    }

    // MARK: - 1. HybridLogicalClock UInt16.max Overflow & Strict Monotonicity

    @Test("HybridLogicalClock.tick and receive at UInt16.max never trap and preserve strict monotonicity")
    func testHLCTickAndReceiveAtUInt16Max() {
        let baseMs: Int64 = 1_785_000_000_000
        let baseDate = Date(timeIntervalSince1970: Double(baseMs) / 1_000.0)

        // 1) tick() at UInt16.max with same or older wall clock must roll physicalMs + 1, logical = 0.
        let saturatedLocal = HybridLogicalClock(physicalMs: baseMs, logical: UInt16.max, nodeID: "mac001")
        let ticked = HybridLogicalClock.tick(previous: saturatedLocal, now: baseDate, nodeID: "mac001")
        #expect(ticked.physicalMs == baseMs + 1)
        #expect(ticked.logical == 0)
        #expect(ticked > saturatedLocal)
        #expect(ticked.encodedString > saturatedLocal.encodedString)

        // 2) receive() when both local and remote are at UInt16.max must not overflow-trap and must stay strictly greater.
        let saturatedRemote = HybridLogicalClock(physicalMs: baseMs, logical: UInt16.max, nodeID: "ios001")
        let recvBoth = HybridLogicalClock.receive(local: saturatedLocal, remote: saturatedRemote, now: baseDate, nodeID: "mac001")
        #expect(recvBoth.physicalMs == baseMs + 1)
        #expect(recvBoth.logical == 0)
        #expect(recvBoth > saturatedLocal)
        #expect(recvBoth > saturatedRemote)

        // 3) receive() when only local is at UInt16.max and ahead of remote.
        let olderRemote = HybridLogicalClock(physicalMs: baseMs - 500, logical: 3, nodeID: "ios001")
        let recvLocalMax = HybridLogicalClock.receive(local: saturatedLocal, remote: olderRemote, now: baseDate, nodeID: "mac001")
        #expect(recvLocalMax.physicalMs == baseMs + 1)
        #expect(recvLocalMax.logical == 0)
        #expect(recvLocalMax > saturatedLocal)

        // 4) receive() when only remote is at UInt16.max and ahead of local.
        let olderLocal = HybridLogicalClock(physicalMs: baseMs - 500, logical: 2, nodeID: "mac001")
        let recvRemoteMax = HybridLogicalClock.receive(local: olderLocal, remote: saturatedRemote, now: baseDate, nodeID: "mac001")
        #expect(recvRemoteMax.physicalMs == baseMs + 1)
        #expect(recvRemoteMax.logical == 0)
        #expect(recvRemoteMax > saturatedRemote)

        // 5) HybridLogicalClock.compare handles parsed HLCs and nil/empty values deterministically.
        #expect(HybridLogicalClock.compare(saturatedLocal.encodedString, ticked.encodedString) == .orderedAscending)
        #expect(HybridLogicalClock.compare(ticked.encodedString, saturatedLocal.encodedString) == .orderedDescending)
        #expect(HybridLogicalClock.compare(ticked.encodedString, ticked.encodedString) == .orderedSame)
        #expect(HybridLogicalClock.compare(nil, ticked.encodedString) == .orderedAscending)
        #expect(HybridLogicalClock.compare(ticked.encodedString, "") == .orderedDescending)
    }

    // MARK: - 2. HLC-Guarded Compare-and-Clear Sync Dirty Bit (Deals, Mileage, WeChat Config)

    @Test("HLC-guarded markDealsSynced, markMileageAccountsSynced, and markWeChatConfigSynced preserve dirty bit on concurrent local edits")
    func testHLCGuardedMarkSyncedPreventsLostDirtyBit() async throws {
        let (repo, dir) = try makeTempRepository(label: "hlc-cas-sync")
        defer { try? FileManager.default.removeItem(at: dir) }

        // A. Deals HLC-guarded CAS
        let deal = DealItem(
            offerKind: .reward,
            issuerName: "招商银行",
            domain: .bank,
            title: "招行初始标题",
            lifecycle: .reward(.available)
        )
        let (savedV1, hlcV1) = try await repo.upsertLocalDeal(deal, origin: .localIngestion)
        #expect(try await repo.loadDirtyDealIDs().contains(savedV1.id))

        // Simulate concurrent local user edit landing while V1 upload is still in flight.
        var editedV2 = savedV1
        editedV2.title = "招行并发修改标题"
        editedV2.userEdited = true
        let (_, hlcV2) = try await repo.upsertLocalDeal(editedV2, origin: .localUser)
        #expect(hlcV2 > hlcV1)

        // V1 upload completes and reports its older HLC -> dirty bit MUST remain 1!
        let stillDirtyDeals = try await repo.markDealsSynced(syncedHLCByID: [savedV1.id: hlcV1.encodedString])
        #expect(stillDirtyDeals == [savedV1.id])
        #expect(try await repo.loadDirtyDealIDs().contains(savedV1.id))

        // V2 upload completes with current HLC -> dirty bit clears to 0!
        let remainingDirtyDeals = try await repo.markDealsSynced(syncedHLCByID: [savedV1.id: hlcV2.encodedString])
        #expect(remainingDirtyDeals.isEmpty)
        #expect(!(try await repo.loadDirtyDealIDs().contains(savedV1.id)))

        // B. Mileage accounts HLC-guarded CAS
        let seeded = try await repo.seedPresetMileageAccounts([AirlineMileageCatalog.featuredDomesticFour[0]])
        let account = try #require(seeded.first)
        let mileageHLCV1 = try #require(account.hlcTimestamp)
        #expect(try await repo.loadDirtyMileageAccountIDs().contains(account.id))

        // Concurrent checkpoint mutation advances HLC while V1 upload is in flight.
        let updatedAccount = try await repo.appendMileageCheckpoint(
            accountID: account.id,
            balance: 18_500,
            source: .manual,
            note: "concurrent balance update"
        )
        let mileageHLCV2 = try #require(updatedAccount.hlcTimestamp)
        #expect(HybridLogicalClock.compare(mileageHLCV2, mileageHLCV1) == .orderedDescending)

        // Older HLC must NOT clear dirty bit.
        let stillDirtyMileage = try await repo.markMileageAccountsSynced(syncedHLCByID: [account.id: mileageHLCV1])
        #expect(stillDirtyMileage == [account.id])
        #expect(try await repo.loadDirtyMileageAccountIDs().contains(account.id))

        // Current HLC clears dirty bit cleanly.
        let remainingDirtyMileage = try await repo.markMileageAccountsSynced(syncedHLCByID: [account.id: mileageHLCV2])
        #expect(remainingDirtyMileage.isEmpty)
        #expect(!(try await repo.loadDirtyMileageAccountIDs().contains(account.id)))

        // C. WeChatSyncConfig HLC-guarded CAS (using useKeychain: false to stay strictly isolated)
        let cfgV1 = try await repo.saveWeChatConfig(
            WeChatSyncConfig(accountID: "wx_test_1", monitoringEnabled: true),
            markSyncDirty: true,
            useKeychain: false
        )
        let wxHLCV1 = try #require(cfgV1.hlcTimestamp)
        #expect(await repo.isWeChatConfigSyncDirty())

        // Concurrent local edit advances WeChat config HLC.
        var cfgV2Input = cfgV1
        cfgV2Input.monitoredTargets = [WeChatMonitoredTarget(username: "gh_cmb", displayName: "招行", category: .subscription)]
        let cfgV2 = try await repo.saveWeChatConfig(cfgV2Input, markSyncDirty: true, useKeychain: false)
        let wxHLCV2 = try #require(cfgV2.hlcTimestamp)
        #expect(HybridLogicalClock.compare(wxHLCV2, wxHLCV1) == .orderedDescending)

        // Stale upload HLC must preserve dirty state.
        let clearedStale = try await repo.markWeChatConfigSynced(uploadedHLC: wxHLCV1)
        #expect(clearedStale == false)
        #expect(await repo.isWeChatConfigSyncDirty())

        // Current upload HLC clears dirty state.
        let clearedCurrent = try await repo.markWeChatConfigSynced(uploadedHLC: wxHLCV2)
        #expect(clearedCurrent == true)
        #expect(!(await repo.isWeChatConfigSyncDirty()))
    }

    @Test("CloudKitSyncCoordinator callback properties are lock-guarded under concurrent read/write access")
    func testCoordinatorCallbacksThreadSafe() async throws {
        let (repo, dir) = try makeTempRepository(label: "coord-lock")
        defer { try? FileManager.default.removeItem(at: dir) }

        let coordinator = CloudKitSyncCoordinator(repository: repo)
        await withTaskGroup(of: Void.self) { group in
            for i in 0..<16 {
                group.addTask {
                    coordinator.onStatusChanged = { _ in _ = i }
                    coordinator.onRemoteDealsApplied = { _ in _ = i }
                    coordinator.onRemoteInboxTasksFetched = { _ in _ = i }
                    coordinator.onRemoteWeChatConfigApplied = { _ in _ = i }
                    _ = coordinator.onStatusChanged
                    _ = coordinator.onRemoteDealsApplied
                    _ = coordinator.onRemoteInboxTasksFetched
                    _ = coordinator.onRemoteWeChatConfigApplied
                }
            }
        }
        #expect(coordinator.status == .idle)
    }

    // MARK: - 3. Transaction Privacy Boundary Invariant

    @Test("confirmTransactionMatch writes structured non-SMS metadata note and never leaks sanitizedSnippet")
    func testConfirmTransactionMatchNeverLeaksRawSMSSnippet() async throws {
        let (repo, dir) = try makeTempRepository(label: "txn-privacy")
        defer { try? FileManager.default.removeItem(at: dir) }

        let now = Date(timeIntervalSince1970: 1_785_100_000)
        let periodKey = CampaignCalendar.periodKey(for: .monthly, date: now)
        let campaignID = UUID()

        let campaign = DealItem(
            id: campaignID,
            offerKind: .campaign,
            campaign: CampaignDetails(
                recurrence: .monthly,
                progressUnit: .cny,
                currentValue: 0,
                targetValue: 3000,
                rewardDescription: "30 元立减金",
                periodKey: periodKey
            ),
            issuerName: "招商银行",
            domain: .bank,
            title: "招行消费达标",
            expireTime: now.addingTimeInterval(15 * 86_400),
            lifecycle: .campaign(.inProgress),
            discoveredAt: now
        )
        _ = try await repo.upsertLocalDeal(campaign, origin: .localIngestion)

        let rawSMSToken = "PRIVATE_SMS_BALANCE_98765_43_FULL_BODY"
        let txn = TransactionEvent(
            issuerName: "招商银行",
            cardLast4: "8899",
            cardKind: .credit,
            transactionTime: now,
            amount: 520,
            direction: .debit,
            channel: .wechatPay,
            merchantName: "星巴克",
            sourceMessageID: "sms-cmb-privacy-1",
            dedupHash: "dedup-cmb-privacy-1",
            sanitizedSnippet: "【招商银行】您尾号8899信用卡微信支付消费520元，可用余额 \(rawSMSToken)"
        )
        _ = try await repo.insertTransactionEventIfNew(txn)

        let match = TransactionMatchRecord(
            transactionID: txn.id,
            dealID: campaignID,
            periodKey: periodKey,
            deltaValue: 520,
            unit: .cny,
            status: .pendingConfirm,
            matchedAt: now,
            reason: "SMS_REASON_SECRET_SHOULD_NOT_LEAK"
        )
        try await repo.upsertTransactionMatch(match)

        let (updatedDeal, _) = try await repo.confirmTransactionMatch(matchID: match.id)
        let createdEvent = try #require(updatedDeal.campaign?.progressEvents.first)
        #expect(!createdEvent.note.contains(rawSMSToken))
        #expect(!createdEvent.note.contains("可用余额"))
        #expect(!createdEvent.note.contains("SMS_REASON_SECRET_SHOULD_NOT_LEAK"))
        #expect(createdEvent.note == "招商银行 · *8899 · 微信支付 · 星巴克")
    }

    // MARK: - 4. Cross-Device Dedup Reparenting of deal_links & transaction_matches

    @Test("applyCrossDeviceDedup reparents deal_links (both directions) and transaction_matches from loser onto winner")
    func testCrossDeviceDedupReparentsDealLinksAndTransactionMatches() async throws {
        let (repo, dir) = try makeTempRepository(label: "dedup-reparent")
        defer { try? FileManager.default.removeItem(at: dir) }

        let now = Date(timeIntervalSince1970: 1_785_200_000)
        let periodKey = CampaignCalendar.periodKey(for: .monthly, date: now)

        // Deterministic UUID ordering so winnerID < loserID lexicographically.
        let winnerCampaignID = try #require(UUID(uuidString: "00000000-0000-4000-8000-000000000011"))
        let loserCampaignID = try #require(UUID(uuidString: "00000000-0000-4000-8000-000000000012"))
        let linkedRewardID = try #require(UUID(uuidString: "00000000-0000-4000-8000-000000000099"))

        let rewardDeal = DealItem(
            id: linkedRewardID,
            offerKind: .reward,
            issuerName: "招商银行",
            domain: .bank,
            title: "50 元刷卡金券",
            expireTime: now.addingTimeInterval(30 * 86_400),
            lifecycle: .reward(.available),
            discoveredAt: now
        )
        _ = try await repo.upsertLocalDeal(rewardDeal, origin: .localIngestion)

        let winnerCampaign = DealItem(
            id: winnerCampaignID,
            offerKind: .campaign,
            campaign: CampaignDetails(
                recurrence: .monthly,
                progressUnit: .cny,
                currentValue: 0,
                targetValue: 5000,
                rewardDescription: "50 元刷卡金",
                periodKey: periodKey
            ),
            issuerName: "招商银行",
            domain: .bank,
            title: "招行月度满额礼",
            benefitSummary: "满 5000 返 50",
            expireTime: now.addingTimeInterval(15 * 86_400),
            lifecycle: .campaign(.inProgress),
            contentHash: "shared-hash-dedup-links",
            discoveredAt: now
        )
        let loserCampaign = DealItem(
            id: loserCampaignID,
            offerKind: .campaign,
            campaign: CampaignDetails(
                recurrence: .monthly,
                progressUnit: .cny,
                currentValue: 0,
                targetValue: 5000,
                rewardDescription: "50 元刷卡金",
                periodKey: periodKey,
                linkedRewardDealIDs: [linkedRewardID]
            ),
            issuerName: "招商银行",
            domain: .bank,
            title: "招行月度满额礼",
            benefitSummary: "满 5000 返 50",
            expireTime: now.addingTimeInterval(15 * 86_400),
            lifecycle: .campaign(.inProgress),
            contentHash: "shared-hash-dedup-links",
            discoveredAt: now.addingTimeInterval(10)
        )
        _ = try await repo.upsertLocalDeal(winnerCampaign, origin: .localIngestion)
        _ = try await repo.upsertLocalDeal(loserCampaign, origin: .localIngestion)

        // Insert two transactions:
        // - txnShared matches BOTH winner and loser (conflict case -> loser's duplicate must be dropped cleanly)
        // - txnLoserOnly matches ONLY loser (must be reparented onto winner!)
        let txnShared = TransactionEvent(
            issuerName: "招商银行",
            cardLast4: "1234",
            transactionTime: now.addingTimeInterval(60),
            amount: 300,
            channel: .alipay,
            sourceMessageID: "sms-dedup-shared",
            dedupHash: "hash-dedup-shared",
            sanitizedSnippet: "shared txn"
        )
        let txnLoserOnly = TransactionEvent(
            issuerName: "招商银行",
            cardLast4: "1234",
            transactionTime: now.addingTimeInterval(120),
            amount: 450,
            channel: .wechatPay,
            sourceMessageID: "sms-dedup-loser-only",
            dedupHash: "hash-dedup-loser-only",
            sanitizedSnippet: "loser only txn"
        )
        _ = try await repo.insertTransactionEventIfNew(txnShared)
        _ = try await repo.insertTransactionEventIfNew(txnLoserOnly)

        let winnerSharedMatch = TransactionMatchRecord(
            transactionID: txnShared.id,
            dealID: winnerCampaignID,
            periodKey: periodKey,
            deltaValue: 300,
            unit: .cny,
            status: .pendingConfirm,
            matchedAt: now.addingTimeInterval(60)
        )
        let loserDuplicateMatch = TransactionMatchRecord(
            transactionID: txnShared.id,
            dealID: loserCampaignID,
            periodKey: periodKey,
            deltaValue: 300,
            unit: .cny,
            status: .pendingConfirm,
            matchedAt: now.addingTimeInterval(60)
        )
        let loserUniqueMatch = TransactionMatchRecord(
            transactionID: txnLoserOnly.id,
            dealID: loserCampaignID,
            periodKey: periodKey,
            deltaValue: 450,
            unit: .cny,
            status: .pendingConfirm,
            matchedAt: now.addingTimeInterval(120)
        )
        try await repo.upsertTransactionMatch(winnerSharedMatch)
        try await repo.upsertTransactionMatch(loserDuplicateMatch)
        try await repo.upsertTransactionMatch(loserUniqueMatch)

        let directives = try await repo.applyCrossDeviceDedup(now: now.addingTimeInterval(300))
        #expect(directives.count == 1)
        #expect(directives[0].winner.id == winnerCampaignID)
        #expect(directives[0].loserTombstone.id == loserCampaignID)

        // Purge loser tombstone to prove reparented rows are NOT cascade-deleted!
        try await repo.markDealsSynced(ids: [loserCampaignID])
        let purged = try await repo.purgeSyncedTombstones(olderThan: now.addingTimeInterval(3600))
        #expect(purged == 1)

        // Winner MUST retain the reparented deal_link to `linkedRewardID`!
        let reloadedWinner = try #require(await repo.loadDeal(id: winnerCampaignID))
        #expect(reloadedWinner.campaign?.linkedRewardDealIDs.contains(linkedRewardID) == true)

        // Winner MUST own both `txnShared` and the reparented `txnLoserOnly` match, with zero rows left on loser!
        let winnerMatches = try await repo.loadTransactionMatches(forDealID: winnerCampaignID)
        let loserMatches = try await repo.loadTransactionMatches(forDealID: loserCampaignID)
        #expect(loserMatches.isEmpty)
        #expect(Set(winnerMatches.map(\.transactionID)) == Set([txnShared.id, txnLoserOnly.id]))
    }

    // MARK: - 5. URLMetadataService SSRF Ranges & WKContentRuleList Compilation

    @Test("URLMetadataService blocks newly added IPv4/IPv6 reserved SSRF ranges and compiles WKContentRuleList cleanly")
    @MainActor
    func testURLMetadataServiceSSRFRangesAndContentRuleListCompilation() async throws {
        let blockedURLs = [
            // Newly blocked IPv4 TEST-NET-2 & TEST-NET-3
            "http://198.51.100.1/admin",
            "https://203.0.113.1/metadata",
            // Newly blocked IPv6 NAT64 well-known (`64:ff9b::/96`), NAT64 local-use (`64:ff9b:1::/48`),
            // deprecated site-local (`fec0::/10`), and documentation (`2001:db8::/32`)
            "http://[64:ff9b::127.0.0.1]/",
            "http://[64:ff9b:1::1]/",
            "http://[fec0::1]/secret",
            "https://[2001:db8::1]/docs",
            // `.home.arpa` local domain
            "http://printer.home.arpa/"
        ]
        for raw in blockedURLs {
            let url = try #require(URL(string: raw))
            #expect(URLMetadataService.isSafeExternalURL(url) == false, "Expected \(raw) to be blocked")
        }

        // Public IPv4/IPv6 & public domains must remain allowed.
        let allowedURLs = [
            "https://mp.weixin.qq.com/s/test",
            "https://1.1.1.1/",
            "https://[2606:4700:4700::1111]/"
        ]
        for raw in allowedURLs {
            let url = try #require(URL(string: raw))
            #expect(URLMetadataService.isSafeExternalURL(url) == true, "Expected \(raw) to be allowed")
        }

        // Verify HeadlessWebLoader's WKContentRuleList JSON is valid JSON and compiles with WebKit without error.
        let jsonData = Data(URLMetadataService.ssrfContentRuleListJSON.utf8)
        let parsed = try JSONSerialization.jsonObject(with: jsonData) as? [[String: Any]]
        #expect((parsed?.count ?? 0) >= 20)

        let compiledRuleList = try await URLMetadataService.compileSSRFContentRuleList()
        #expect(compiledRuleList.identifier == "com.dealradar.urlmetadata.ssrf-guard.v1")
    }

    // MARK: - 6. WeChatSQLCipherVFS Fail-Closed WAL Header Checksum & Snapshot Isolation

    @Test("WeChatSQLCipherVFS fails closed on corrupted WAL header checksum and serves snapshotted WAL pages after disk truncation")
    func testWeChatVFSFailClosedWALChecksumAndSnapshotIsolation() throws {
        func appendBE(_ v: UInt32, to d: inout Data) {
            var be = v.bigEndian
            withUnsafeBytes(of: &be) { d.append(contentsOf: $0) }
        }

        // Part A: Build a synthetic WAL with a CORRUPTED header checksum and an unverified committed frame.
        // `indexWALFrames(data:)` MUST fail closed and return an empty page map (never bypass checksums!).
        var corruptWAL = Data()
        let walSalt1: UInt32 = 0x1122_3344
        let walSalt2: UInt32 = 0x5566_7788
        appendBE(0x377F_0683, to: &corruptWAL) // valid BE magic
        appendBE(3_007_000, to: &corruptWAL)   // format
        appendBE(4096, to: &corruptWAL)        // page size
        appendBE(1, to: &corruptWAL)           // checkpoint seq
        appendBE(walSalt1, to: &corruptWAL)
        appendBE(walSalt2, to: &corruptWAL)
        appendBE(0xBAD0_0001, to: &corruptWAL) // corrupted header cksum1
        appendBE(0xBAD0_0002, to: &corruptWAL) // corrupted header cksum2

        // Append a frame claiming commitSize = 2 with matching salts (would previously have been accepted!).
        appendBE(1, to: &corruptWAL) // page 1
        appendBE(2, to: &corruptWAL) // commitSize = 2
        appendBE(walSalt1, to: &corruptWAL)
        appendBE(walSalt2, to: &corruptWAL)
        appendBE(0, to: &corruptWAL)
        appendBE(0, to: &corruptWAL)
        corruptWAL.append(Data(repeating: 0xCC, count: 4096))

        let corruptResult = try WeChatSQLCipherVFS.indexWALFrames(data: corruptWAL)
        #expect(corruptResult.pageMap.isEmpty)
        #expect(corruptResult.lastCommitDBPages == nil)

        // Part B: Verify WAL snapshot isolation — once opened via WeChatReadOnlySQLite, overwriting/truncating
        // the `-wal` file on disk must NOT cause torn reads on the live VFS session!
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("wx-vfs-snapshot-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let rawKey = try WeChatSQLCipherDecryptor.parseRawKey(hex: String(repeating: "5e", count: 32))
        let salt = Data((0..<16).map { UInt8(($0 * 5 + 9) & 0xFF) })
        let keys = try WeChatSQLCipherDecryptor.deriveKeys(rawKey: rawKey, salt: salt)

        func makeWALDB(at url: URL, rows: [(Int, String)]) throws -> Data {
            let queue = try DatabaseQueue(path: url.path)
            try queue.writeWithoutTransaction { db in
                try db.execute(sql: "PRAGMA page_size = 4096;")
                var reserve: Int32 = 80
                _ = sqlite3_file_control(db.sqliteConnection, "main", SQLITE_FCNTL_RESERVE_BYTES, &reserve)
                try db.execute(sql: "VACUUM;")
                try db.execute(sql: "PRAGMA journal_mode = WAL;")
                try db.execute(sql: "CREATE TABLE notes (id INTEGER PRIMARY KEY, val TEXT NOT NULL);")
                for (id, val) in rows {
                    try db.execute(sql: "INSERT INTO notes (id, val) VALUES (?, ?);", arguments: [id, val])
                }
                try db.execute(sql: "PRAGMA wal_checkpoint(TRUNCATE);")
            }
            return try Data(contentsOf: url)
        }

        func encryptDB(_ plain: Data) throws -> Data {
            var out = Data()
            for i in 0..<(plain.count / 4096) {
                let page = plain.subdata(in: (i * 4096)..<((i + 1) * 4096))
                let iv = Data((0..<16).map { UInt8((i * 17 + $0 * 3 + 1) & 0xFF) })
                out.append(try WeChatSQLCipherDecryptor.encryptPage(page, pageIndex: i, salt: salt, keys: keys, iv: iv))
            }
            return out
        }

        let v1Plain = try makeWALDB(at: tmpDir.appendingPathComponent("v1.db"), rows: [(1, "base_v1")])
        let v2Plain = try makeWALDB(at: tmpDir.appendingPathComponent("v2.db"), rows: [(1, "base_v1"), (2, "wal_snap_v2")])
        let encV1 = try encryptDB(v1Plain)
        let encV2 = try encryptDB(v2Plain)

        let encDBURL = tmpDir.appendingPathComponent("wx_snap.db")
        let encWALURL = URL(fileURLWithPath: encDBURL.path + "-wal")
        try encV1.write(to: encDBURL)

        var validWAL = Data()
        var header = Data()
        appendBE(0x377F_0683, to: &header)
        appendBE(3_007_000, to: &header)
        appendBE(4096, to: &header)
        appendBE(1, to: &header)
        appendBE(walSalt1, to: &header)
        appendBE(walSalt2, to: &header)
        let hdrCk = WeChatSQLCipherDecryptor.walChecksumBytes(header, initial: (0, 0), bigEndian: true)
        appendBE(hdrCk.0, to: &header)
        appendBE(hdrCk.1, to: &header)
        validWAL.append(header)

        var runningCk = hdrCk
        let v2Pages = encV2.count / 4096
        for i in 0..<v2Pages {
            let page = encV2.subdata(in: (i * 4096)..<((i + 1) * 4096))
            var framePrefix = Data()
            appendBE(UInt32(i + 1), to: &framePrefix)
            appendBE(i == v2Pages - 1 ? UInt32(v2Pages) : 0, to: &framePrefix)
            runningCk = WeChatSQLCipherDecryptor.walChecksumBytes(framePrefix, initial: runningCk, bigEndian: true)
            runningCk = WeChatSQLCipherDecryptor.walChecksumBytes(page, initial: runningCk, bigEndian: true)

            validWAL.append(framePrefix)
            appendBE(walSalt1, to: &validWAL)
            appendBE(walSalt2, to: &validWAL)
            appendBE(runningCk.0, to: &validWAL)
            appendBE(runningCk.1, to: &validWAL)
            validWAL.append(page)
        }
        try validWAL.write(to: encWALURL)

        // Open VFS session (which snapshots `-wal` into memory).
        let vfsDB = try WeChatReadOnlySQLite(sourceDBURL: encDBURL, rawKey: rawKey)

        // Simulate WeChat checkpointing & truncating `-wal` to 0 bytes on disk BEFORE our query runs!
        try Data().write(to: encWALURL, options: .atomic)

        // Because the WAL was snapshotted into RAM at open time, querying MUST still return both rows cleanly!
        let rows = try vfsDB.query("SELECT id, val FROM notes ORDER BY id ASC")
        #expect(rows.count == 2)
        #expect(rows[0].string("val") == "base_v1")
        #expect(rows[1].string("val") == "wal_snap_v2")
    }
}
