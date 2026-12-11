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

        let eventMac = CampaignProgressEvent.delta(dealID: id, periodKey: "2026-11", signedDelta: 5_000, effectiveAt: t0, origin: .manualDelta, note: "Mac", hlcTimestamp: hlcOld)
        let eventIOS = CampaignProgressEvent.delta(dealID: id, periodKey: "2026-11", signedDelta: 4_000, effectiveAt: t0.addingTimeInterval(10), origin: .manualDelta, note: "iPhone", hlcTimestamp: hlcNew)

        let a = DealItem(
            id: id,
            offerKind: .campaign,
            campaign: CampaignDetails(
                recurrence: .monthly,
                progressUnit: .cny,
                targetValue: 20_000,
                periodKey: "2026-11",
                progressEvents: [eventMac]
            ),
            issuerName: "招商银行",
            domain: .bank,
            title: "招行月月刷",
            actionEntries: [ActionEntry(kind: .link, label: "链接A", value: "https://a.example.com")],
            lifecycle: .campaign(.inProgress),
            discoveredAt: t0,
            updatedAt: t0.addingTimeInterval(60), // Wall clock appears newer, but HLC is older
            hlcTimestamp: hlcOld
        )

        let b = DealItem(
            id: id,
            offerKind: .campaign,
            campaign: CampaignDetails(
                recurrence: .monthly,
                progressUnit: .cny,
                targetValue: 20_000,
                periodKey: "2026-11",
                progressEvents: [eventIOS]
            ),
            issuerName: "招商银行",
            domain: .bank,
            title: "招行月月刷（修订）",
            actionEntries: [ActionEntry(kind: .couponCode, label: "券码", value: "CMB999")],
            lifecycle: .campaign(.completed),
            discoveredAt: t0,
            updatedAt: t0,
            hlcTimestamp: hlcNew,
            userEdited: true
        )

        // Commutativity: merge(a, b) == merge(b, a)
        // Concurrent offline deltas (+5000 on Mac, +4000 on iPhone) sum cleanly to 9000!
        let ab = SyncMergeService.merge(local: a, remote: b)
        let ba = SyncMergeService.merge(local: b, remote: a)
        #expect(ab == ba)
        #expect(ab.title == "招行月月刷（修订）")
        #expect(ab.lifecycle == .campaign(.completed))
        #expect(ab.campaign?.currentValue == 9_000)
        #expect(ab.campaign?.progressEvents.count == 2)
        #expect(ab.actionEntries.count == 2)

        // Idempotency: merge(ab, ab) == ab
        #expect(SyncMergeService.merge(local: ab, remote: ab) == ab)
    }

    @Test("CrossDeviceDedupService converges Mac + iPhone duplicate UUIDs to one canonical winner with redirect tombstone")
    func crossDeviceDedupConvergence() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("dealradar-xdedup-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let repo = try DealRepository(databaseURL: tempRoot.appendingPathComponent("xdedup.sqlite"))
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
            lifecycle: .reward(.redeemed),
            rawText: "微信分享：招行周三美食满100减50",
            discoveredAt: now,
            userEdited: true
        )

        _ = try await repo.upsertLocalDeal(macDeal)
        _ = try await repo.upsertLocalDeal(iphoneDeal)
        #expect(try await repo.loadAllDeals().count == 2)

        let directives = try await repo.applyCrossDeviceDedup(now: now)
        #expect(directives.count == 1)
        let expectedWinnerID = macDeal.id.uuidString < iphoneDeal.id.uuidString ? macDeal.id : iphoneDeal.id
        let expectedLoserID = expectedWinnerID == macDeal.id ? iphoneDeal.id : macDeal.id
        #expect(directives[0].winner.id == expectedWinnerID)
        #expect(directives[0].winner.lifecycle == .reward(.redeemed))
        #expect(directives[0].winner.userEdited == true)
        #expect(directives[0].loserTombstone.id == expectedLoserID)
        #expect(directives[0].loserTombstone.isDeleted == true)
        #expect(directives[0].loserTombstone.mergedIntoID == expectedWinnerID)

        // Only 1 active deal remains, and resolving the loser UUID redirects to the winner UUID.
        let active = try await repo.loadAllDeals()
        #expect(active.count == 1)
        #expect(active[0].id == expectedWinnerID)
        #expect(active[0].lifecycle == .reward(.redeemed))
        #expect(await repo.resolveCanonicalDealID(for: expectedLoserID) == expectedWinnerID)

        // Concurrent offline edits on BOTH devices MUST still pick the exact same winner (zero mutual tombstone cycle).
        var macEditedA = macDeal
        macEditedA.userEdited = true
        macEditedA.title = "招行周三美食满100减50券"
        var iphoneEditedB = iphoneDeal
        iphoneEditedB.userEdited = true
        iphoneEditedB.lifecycle = .reward(.redeemed)
        let macChoice = CrossDeviceDedupService.canonicalWinner(macEditedA, iphoneEditedB)
        let iphoneChoice = CrossDeviceDedupService.canonicalWinner(iphoneEditedB, macEditedA)
        #expect(macChoice.winner.id == iphoneChoice.winner.id)
        #expect(macChoice.loser.id == iphoneChoice.loser.id)

        // 3-way multi-duplicate merge must preserve all 3 sources without stale-winner overwrite.
        let thirdDeal = DealItem(
            offerKind: .reward,
            issuerName: "招商银行",
            domain: .bank,
            title: "招行周三美食满100减50券",
            benefitSummary: "满100减50",
            expireTime: expire,
            rawText: "邮件转发：招行周三美食满100减50",
            discoveredAt: now.addingTimeInterval(60)
        )
        let triDirectives = CrossDeviceDedupService.findMergeDirectives(in: [macDeal, iphoneDeal, thirdDeal], now: now, nodeID: "mac")
        #expect(triDirectives.count == 2)
        let survivingWinnerID = [macDeal.id, iphoneDeal.id, thirdDeal.id].sorted { $0.uuidString < $1.uuidString }.first!
        for d in triDirectives {
            #expect(d.winner.id == survivingWinnerID)
            #expect(d.winner.associatedSources.count >= 2)
        }
    }

    @Test("SyncMergeService preserves commutativity on equal HLC ties, ISO periodKey over 'once', and earliest discoveredAt")
    func syncMergeTieBreakAndPeriodKeyOrdering() {
        let id = UUID()
        let t0 = Date(timeIntervalSince1970: 1_750_000_000)
        let sameHLC = HybridLogicalClock(date: t0, logical: 1, nodeID: "same").encodedString

        let oneTime = DealItem(
            id: id,
            offerKind: .campaign,
            campaign: CampaignDetails(
                recurrence: .oneTime,
                progressUnit: .cny,
                currentValue: 1_000,
                targetValue: 5_000,
                periodKey: "once"
            ),
            issuerName: "招商银行",
            domain: .bank,
            title: "活动A",
            imageFilePaths: ["/mac/img1.jpg"],
            discoveredAt: t0,
            updatedAt: t0,
            hlcTimestamp: sameHLC,
            userEdited: true
        )
        let monthly = DealItem(
            id: id,
            offerKind: .campaign,
            campaign: CampaignDetails(
                recurrence: .monthly,
                progressUnit: .cny,
                currentValue: 2_000,
                targetValue: 5_000,
                periodKey: "2026-12"
            ),
            issuerName: "招商银行",
            domain: .bank,
            title: "活动B",
            imageFilePaths: ["/ios/img2.jpg"],
            discoveredAt: t0.addingTimeInterval(300),
            updatedAt: t0,
            hlcTimestamp: sameHLC,
            userEdited: true
        )

        let ab = SyncMergeService.merge(local: oneTime, remote: monthly)
        let ba = SyncMergeService.merge(local: monthly, remote: oneTime)
        #expect(ab == ba)
        #expect(ab.campaign?.periodKey == "2026-12")
        #expect(ab.discoveredAt == t0)
        #expect(ab.imageFilePaths.count == 2)
    }

    @Test("DealRecordCodec v3 encrypts DealLifecycle payload and rejects unencrypted legacy records")
    func dealRecordCodecV3EncryptedOnly() throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("dealradar-v3-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let deal = DealItem(
            issuerName: "中国国航",
            domain: .airline,
            title: "国航机票立减100",
            actionEntries: [ActionEntry(kind: .couponCode, label: "券码", value: "CA100SECRET")],
            lifecycle: .reward(.available),
            rawText: "【中国国航】您的专属机票券码 CA100SECRET",
            hlcTimestamp: HybridLogicalClock(date: Date(), logical: 1, nodeID: "mac").encodedString
        )

        let v3Record = try DealRecordCodec.encode(deal: deal, existingSystemFields: nil)
        #expect((v3Record["schemaVersion"] as? Int64) == 3)
        #expect((v3Record["lifecycleState"] as? String) == RewardLifecycle.available.rawValue)
        #expect(v3Record["payloadJSON"] == nil)
        #expect(v3Record.encryptedValues["encryptedPayloadJSON"] as? Data != nil)

        let decodedV3 = try DealRecordCodec.decode(record: v3Record, attachmentsDirectory: tempRoot)
        #expect(decodedV3.id == deal.id)
        #expect(decodedV3.lifecycle == .reward(.available))
        #expect(decodedV3.rawText == deal.rawText)
        #expect(decodedV3.hlcTimestamp == deal.hlcTimestamp)

        // Plaintext v1 record without encryptedPayloadJSON is cleanly rejected (pre-release v3 cutover).
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let legacyRecord = CKRecord(recordType: DealRecordCodec.dealRecordType, recordID: DealRecordCodec.recordID(for: deal.id))
        legacyRecord["schemaVersion"] = Int64(1) as CKRecordValue
        legacyRecord["payloadJSON"] = try encoder.encode(deal) as CKRecordValue
        #expect(throws: Error.self) {
            _ = try DealRecordCodec.decode(record: legacyRecord, attachmentsDirectory: tempRoot)
        }
    }

    @Test("SQL-pushed queryDealSummaries and fetchSidebarIssuerCounts work directly on indexed columns")
    func sqlPushedSummaryAndSidebarQueries() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("dealradar-sqlproj-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let repo = try DealRepository(databaseURL: tempRoot.appendingPathComponent("proj.sqlite"))
        _ = try await repo.upsertLocalDeal(DealItem(issuerName: "招商银行", domain: .bank, title: "招行活动1", lifecycle: .reward(.available)))
        _ = try await repo.upsertLocalDeal(DealItem(issuerName: "招商银行", domain: .bank, title: "招行活动2", lifecycle: .reward(.redeemed)))
        _ = try await repo.upsertLocalDeal(DealItem(issuerName: "中国国航", domain: .airline, title: "国航里程礼", lifecycle: .reward(.available)))

        let bankSummaries = try await repo.queryDealSummaries(query: DealListQuery(destination: .issuer(domain: .bank, name: "招商银行")))
        #expect(bankSummaries.count == 2)
        #expect(bankSummaries.allSatisfy { $0.domain == .bank })

        let aggregates = try await repo.fetchSidebarIssuerCounts()
        #expect(aggregates.count == 2)
        let cmb = try #require(aggregates.first { $0.issuerName == "招商银行" })
        #expect(cmb.activeCount == 1)
        #expect(cmb.totalCount == 2)
    }

    @Test("DealRepository persists local-only UserCard, TransactionEvent idempotently, and TransactionMatchRecord")
    func localWalletAndTransactionPersistence() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("dealradar-txn-db-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let repo = try DealRepository(databaseURL: tempRoot.appendingPathComponent("txn.sqlite"))
        let card = UserCard(
            issuerName: "招商银行",
            cardLast4: "8848",
            cardKind: .credit,
            network: "Visa",
            productName: "经典白金卡"
        )
        try await repo.upsertUserCard(card)
        let loadedCards = try await repo.loadUserCards(activeOnly: true)
        #expect(loadedCards.count == 1)
        #expect(loadedCards[0].cardLast4 == "8848")

        let now = Date()
        let deal = DealItem(offerKind: .campaign, issuerName: "招商银行", domain: .bank, title: "月月刷")
        _ = try await repo.upsertLocalDeal(deal)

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
        #expect(try await repo.insertTransactionEventIfNew(event) == true)
        // Duplicate sourceMessageID is idempotently ignored.
        #expect(try await repo.insertTransactionEventIfNew(event) == false)
        #expect(try await repo.loadRecentTransactionEvents().count == 1)

        let match = TransactionMatchRecord(
            transactionID: event.id,
            dealID: deal.id,
            periodKey: "2026-12",
            deltaValue: 128.5,
            unit: .cny,
            status: .applied,
            matchedAt: now,
            reason: "Matched CMB credit card"
        )
        try await repo.upsertTransactionMatch(match)
        let loadedMatches = try await repo.loadTransactionMatches(forDealID: deal.id)
        #expect(loadedMatches.count == 1)
        #expect(loadedMatches[0].deltaValue == 128.5)

        try await repo.saveLastTransactionRowID(99_887)
        #expect(await repo.loadLastTransactionRowID() == 99_887)
    }
}
