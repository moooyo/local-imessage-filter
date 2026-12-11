import CloudKit
import DealRadarCore
import DealRadarSync
import Foundation
import Testing

@Suite("DealRadar HLC, CRDT Convergence, Cross-Device Dedup & SQL Storage Tests")
struct DealRadarHLCAndStorageTests {

    @Test("HybridLogicalClock preserves monotonicity, lexicographical ordering, and clamps future skew")
    func hlcOrderingAndDriftClamp() {
        let base = Date(timeIntervalSince1970: 1_750_000_000)
        let c1 = HybridLogicalClock.tick(previous: nil, now: base, nodeID: "mac001")
        // Same wall millisecond advances logical counter monotonically.
        let c2 = HybridLogicalClock.tick(previous: c1, now: base, nodeID: "mac001")
        #expect(c2 > c1)
        #expect(c2.encodedString > c1.encodedString)
        #expect(HybridLogicalClock.parse(c2.encodedString) == c2)

        // Receiving a remote clock 72 hours in the future is clamped to <= 24h forward drift.
        let farFutureRemote = HybridLogicalClock(date: base.addingTimeInterval(72 * 3600), logical: 5, nodeID: "ios001")
        let received = HybridLogicalClock.receive(local: c2, remote: farFutureRemote, now: base, nodeID: "mac001")
        let maxAllowedMs = Int64((base.timeIntervalSince1970 * 1_000.0)) + HybridLogicalClock.maxForwardDriftMs
        #expect(received.physicalMs <= maxAllowedMs)
        #expect(received > c2)
    }

    @Test("SyncMergeService satisfies commutativity, idempotency, and HLC precedence")
    func syncMergeCRDTProperties() {
        let id = UUID()
        let t0 = Date(timeIntervalSince1970: 1_750_000_000)
        let hlcOld = HybridLogicalClock(date: t0, logical: 0, nodeID: "mac").encodedString
        let hlcNew = HybridLogicalClock(date: t0, logical: 2, nodeID: "ios").encodedString

        let entryMac = ProgressEntry(timestamp: t0, valueAfter: 5_000, delta: 5_000, note: "Mac")
        let entryIOS = ProgressEntry(timestamp: t0.addingTimeInterval(10), valueAfter: 9_000, delta: 4_000, note: "iPhone")

        let a = DealItem(
            id: id,
            offerKind: .campaign,
            campaign: CampaignDetails(
                recurrence: .monthly,
                stage: .inProgress,
                progressUnit: .cny,
                currentValue: 5_000,
                targetValue: 20_000,
                periodKey: "2026-11",
                progressHistory: [entryMac]
            ),
            issuerName: "招商银行",
            domain: .bank,
            title: "招行月月刷",
            actionEntries: [ActionEntry(kind: .link, label: "链接A", value: "https://a.example.com")],
            status: .unused,
            discoveredAt: t0,
            updatedAt: t0.addingTimeInterval(60), // Wall clock appears newer, but HLC is older
            hlcTimestamp: hlcOld
        )

        let b = DealItem(
            id: id,
            offerKind: .campaign,
            campaign: CampaignDetails(
                recurrence: .monthly,
                stage: .awaitingPayout,
                progressUnit: .cny,
                currentValue: 9_000,
                targetValue: 20_000,
                periodKey: "2026-11",
                progressHistory: [entryIOS]
            ),
            issuerName: "招商银行",
            domain: .bank,
            title: "招行月月刷（修订）",
            actionEntries: [ActionEntry(kind: .couponCode, label: "券码", value: "CMB999")],
            status: .used,
            discoveredAt: t0,
            updatedAt: t0,
            hlcTimestamp: hlcNew,
            userEdited: true
        )

        // Commutativity: merge(a, b) == merge(b, a)
        let ab = SyncMergeService.merge(local: a, remote: b)
        let ba = SyncMergeService.merge(local: b, remote: a)
        #expect(ab == ba)
        #expect(ab.title == "招行月月刷（修订）")
        #expect(ab.status == .used)
        #expect(ab.campaign?.currentValue == 9_000)
        #expect(ab.campaign?.progressHistory.count == 2)
        #expect(ab.actionEntries.count == 2)

        // Idempotency: merge(ab, ab) == ab
        #expect(SyncMergeService.merge(local: ab, remote: ab) == ab)
    }

    @Test("CrossDeviceDedupService converges Mac + iPhone duplicate UUIDs to one canonical winner with redirect tombstone")
    func crossDeviceDedupConvergence() throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("dealradar-xdedup-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let db = try DatabaseService(databaseURL: tempRoot.appendingPathComponent("xdedup.sqlite"))
        let now = Date()
        let expire = now.addingTimeInterval(10 * 86_400)

        let macDeal = DealItem(
            offerKind: .reward,
            issuerName: "招商银行",
            domain: .bank,
            title: "招行周三美食满100减50券",
            benefitSummary: "满100减50",
            expireTime: expire,
            rawText: "【招商银行】周三美食满100减50",
            discoveredAt: now.addingTimeInterval(-600)
        )
        let iphoneDeal = DealItem(
            offerKind: .reward,
            issuerName: "招商银行",
            domain: .bank,
            title: "招行周三美食满100减50券",
            benefitSummary: "满100减50",
            expireTime: expire,
            status: .used,
            rawText: "微信分享：招行周三美食满100减50",
            discoveredAt: now,
            userEdited: true
        )

        try db.upsertDeal(macDeal)
        try db.upsertDeal(iphoneDeal)
        #expect(try db.loadAllDeals().count == 2)

        let directives = try db.applyCrossDeviceDedup(now: now)
        #expect(directives.count == 1)
        // iPhone deal has userEdited + .used, so both devices deterministically pick iphoneDeal as winner.
        #expect(directives[0].winner.id == iphoneDeal.id)
        #expect(directives[0].loserTombstone.id == macDeal.id)
        #expect(directives[0].loserTombstone.isDeleted == true)
        #expect(directives[0].loserTombstone.mergedIntoID == iphoneDeal.id)

        // Only 1 active deal remains, and resolving the loser UUID redirects to the winner UUID.
        let active = try db.loadAllDeals()
        #expect(active.count == 1)
        #expect(active[0].id == iphoneDeal.id)
        #expect(db.resolveCanonicalDealID(for: macDeal.id) == iphoneDeal.id)
    }

    @Test("DealRecordCodec v2 encrypts payload and remains backward compatible with legacy v1 plaintext records")
    func dealRecordCodecV2EncryptedAndV1Compat() throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("dealradar-v2-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let deal = DealItem(
            issuerName: "中国国航",
            domain: .airline,
            title: "国航机票立减100",
            actionEntries: [ActionEntry(kind: .couponCode, label: "券码", value: "CA100SECRET")],
            rawText: "【中国国航】您的专属机票券码 CA100SECRET",
            hlcTimestamp: HybridLogicalClock(date: Date(), logical: 1, nodeID: "mac").encodedString
        )

        let v2Record = try DealRecordCodec.encode(deal: deal, existingSystemFields: nil)
        #expect((v2Record["schemaVersion"] as? Int64) == 2)
        #expect(v2Record["payloadJSON"] == nil)
        #expect(v2Record.encryptedValues["encryptedPayloadJSON"] as? Data != nil)

        let decodedV2 = try DealRecordCodec.decode(record: v2Record, attachmentsDirectory: tempRoot)
        #expect(decodedV2.id == deal.id)
        #expect(decodedV2.rawText == deal.rawText)
        #expect(decodedV2.hlcTimestamp == deal.hlcTimestamp)

        // Legacy v1 plaintext record still decodes cleanly.
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let legacyRecord = CKRecord(recordType: DealRecordCodec.dealRecordType, recordID: DealRecordCodec.recordID(for: deal.id))
        legacyRecord["schemaVersion"] = Int64(1) as CKRecordValue
        legacyRecord["payloadJSON"] = try encoder.encode(deal) as CKRecordValue
        let decodedV1 = try DealRecordCodec.decode(record: legacyRecord, attachmentsDirectory: tempRoot)
        #expect(decodedV1.id == deal.id)
        #expect(decodedV1.actionEntries.first?.value == "CA100SECRET")
    }

    @Test("SQL-pushed queryDealSummaries and fetchSidebarIssuerCounts work directly on indexed columns")
    func sqlPushedSummaryAndSidebarQueries() throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("dealradar-sqlproj-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let db = try DatabaseService(databaseURL: tempRoot.appendingPathComponent("proj.sqlite"))
        try db.upsertDeal(DealItem(issuerName: "招商银行", domain: .bank, title: "招行活动1", status: .unused))
        try db.upsertDeal(DealItem(issuerName: "招商银行", domain: .bank, title: "招行活动2", status: .used))
        try db.upsertDeal(DealItem(issuerName: "中国国航", domain: .airline, title: "国航里程礼", status: .unused))

        let bankSummaries = try db.queryDealSummaries(domain: .bank)
        #expect(bankSummaries.count == 2)
        #expect(bankSummaries.allSatisfy { $0.domain == .bank })

        let aggregates = try db.fetchSidebarIssuerCounts()
        #expect(aggregates.count == 2)
        let cmb = try #require(aggregates.first { $0.issuerName == "招商银行" })
        #expect(cmb.activeCount == 1)
        #expect(cmb.totalCount == 2)
    }

    @Test("DatabaseService persists local-only UserCard, TransactionEvent idempotently, and TransactionMatchRecord")
    func localWalletAndTransactionPersistence() throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("dealradar-txn-db-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let db = try DatabaseService(databaseURL: tempRoot.appendingPathComponent("txn.sqlite"))
        let card = UserCard(
            issuerName: "招商银行",
            cardLast4: "8848",
            cardKind: .credit,
            network: "Visa",
            productName: "经典白金卡"
        )
        try db.upsertUserCard(card)
        let loadedCards = try db.loadUserCards(activeOnly: true)
        #expect(loadedCards.count == 1)
        #expect(loadedCards[0].cardLast4 == "8848")

        let now = Date()
        let event = TransactionEvent(
            issuerName: "招商银行",
            cardLast4: "8848",
            cardKind: .credit,
            transactionTime: now,
            amount: 128.5,
            currency: "CNY",
            direction: .debit,
            channel: .wechatPay,
            merchantName: "星巴克",
            sourceMessageID: "messages:guid-txn-1",
            dedupHash: "hash-1",
            sanitizedSnippet: "尾号8848消费128.50元"
        )
        #expect(try db.insertTransactionEventIfNew(event) == true)
        // Duplicate sourceMessageID is idempotently ignored.
        #expect(try db.insertTransactionEventIfNew(event) == false)
        #expect(try db.loadRecentTransactionEvents().count == 1)

        let dealID = UUID()
        let match = TransactionMatchRecord(
            transactionID: event.id,
            dealID: dealID,
            periodKey: "2026-12",
            deltaValue: 128.5,
            unit: .cny,
            status: .applied,
            matchedAt: now,
            reason: "Matched CMB credit card"
        )
        try db.upsertTransactionMatch(match)
        let loadedMatches = try db.loadTransactionMatches(forDealID: dealID)
        #expect(loadedMatches.count == 1)
        #expect(loadedMatches[0].deltaValue == 128.5)

        try db.saveLastTransactionRowID(99_887)
        #expect(db.loadLastTransactionRowID() == 99_887)
    }
}
