import Foundation
import Testing
@testable import DealRadarCore

@Suite("Reward lifecycle unified allocation, capacity, and structured amount settlement")
struct RewardLifecycleAllocationTests {
    private let t0 = "2026-12-01T08:00:00Z"
    private let t1 = "2026-12-02T08:00:00Z"
    private let t2 = "2026-12-03T08:00:00Z"
    private let t3 = "2026-12-10T08:00:00Z"
    private let period = "2026-12"

    private func makeOffer(_ repo: OfferRepository, id: String = "offer-a", title: String = "Coffee") throws -> OfferRecord {
        try repo.insertOffer(
            OfferRecord(
                id: id,
                issuer: "招商银行",
                title: title,
                benefit: "¥10",
                category: .taskCampaign,
                deadline: "2026-12-31",
                publishedAt: t0,
                createdAt: t0,
                aiUpdatedAt: t0
            )
        )
    }

    private func makeSource(
        _ repo: SourceRepository,
        id: String,
        text: String,
        receivedAt: String
    ) throws -> SourceRecord {
        try repo.captureSource(
            SourceRecord(
                id: id,
                kind: .messages,
                streamKey: "synthetic",
                receivedAt: receivedAt,
                discoverStatus: .done,
                rawText: text
            )
        )
    }

    private func commitRewardFact(
        sources: SourceRepository,
        sourceId: String,
        offer: OfferRecord,
        category: FactCategory,
        when: String,
        quantity: Int? = nil,
        amount: Double? = 10,
        unit: MeasureUnit? = .cny,
        code: String? = nil,
        rewardKind: RewardKind? = .voucher,
        periodKey: String = "2026-12",
        now: String
    ) throws {
        let summary = "\(offer.title) \(category.rawValue)"
        let msg = try makeSource(sources, id: sourceId, text: summary, receivedAt: when)
        let fact = FactReadItem(
            src: "B1",
            category: category,
            polarity: category == .awardPromised ? .expectedFuture : .confirmed,
            issuer: "招行",
            campaignName: offer.title,
            summary: summary,
            quantity: quantity,
            amount: amount,
            unit: unit,
            credentialCode: code,
            period: periodKey,
            rewardKind: rewardKind
        )
        _ = try sources.commitFacts([.init(fact: fact, target: offer)], source: msg, now: now)
    }

    @Test("Same-batch two claim rights with one delivery close exactly one slot in both forward and reverse order")
    func sameBatchTwoClaimsOneDeliveryIsOrderIndependent() throws {
        for reverse in [false, true] {
            let db = try DatabaseContainer(inMemory: true)
            let offers = OfferRepository(container: db)
            let sources = SourceRepository(container: db)
            let wallet = WalletRepository(container: db)
            let offer = try makeOffer(offers)

            for deliver in [reverse, !reverse] {
                try commitRewardFact(
                    sources: sources,
                    sourceId: deliver ? "paid-1" : "right-batch",
                    offer: offer,
                    category: deliver ? .awardDelivered : .claimUnlocked,
                    when: deliver ? t1 : t0,
                    quantity: deliver ? 1 : 2,
                    amount: 10,
                    unit: .cny,
                    code: deliver ? "DEMO-1" : nil,
                    now: t2
                )
            }

            let rowsAfterOne = try wallet.fetchActiveEntitlements()
            #expect(rowsAfterOne.map(\.state.rawValue).sorted() == ["available", "claimable", "fulfilled"])
            let delivery1 = try #require(rowsAfterOne.first { $0.state == .available })
            let fulfilled1 = try #require(rowsAfterOne.first { $0.state == .fulfilled })
            #expect(delivery1.rewardMetadata.fulfillsIds == [fulfilled1.id])
            #expect(fulfilled1.rewardMetadata.fulfilledByIds == [delivery1.id])

            // A second delivery closes the remaining open claimable slot 1-to-1.
            try commitRewardFact(
                sources: sources,
                sourceId: "paid-2",
                offer: offer,
                category: .awardDelivered,
                when: t2,
                quantity: 1,
                amount: 10,
                unit: .cny,
                code: "DEMO-2",
                now: t2
            )
            let rowsAfterTwo = try wallet.fetchActiveEntitlements()
            #expect(rowsAfterTwo.map(\.state.rawValue).sorted() == ["available", "available", "fulfilled", "fulfilled"])
            let deliveries = rowsAfterTwo.filter { $0.state == .available }
            #expect(deliveries.allSatisfy { $0.rewardMetadata.fulfillsIds?.count == 1 })
            let linkedPriorIds = Set(deliveries.flatMap { $0.rewardMetadata.fulfillsIds ?? [] })
            #expect(linkedPriorIds.count == 2)
        }
    }

    @Test("Two ambiguous claim rights from different notifications and one delivery never close across all 6 arrival orders")
    func twoDifferentNotificationClaimsAndOneDeliveryStayOpenAcrossAllSixOrders() throws {
        let permutations = [
            [0, 1, 2], [0, 2, 1], [1, 0, 2],
            [1, 2, 0], [2, 0, 1], [2, 1, 0],
        ]
        let times = [t0, t1, t2]

        for order in permutations {
            let db = try DatabaseContainer(inMemory: true)
            let offers = OfferRepository(container: db)
            let sources = SourceRepository(container: db)
            let wallet = WalletRepository(container: db)
            let offer = try makeOffer(offers)

            for i in order {
                try commitRewardFact(
                    sources: sources,
                    sourceId: "s\(i)",
                    offer: offer,
                    category: i == 2 ? .awardDelivered : .claimUnlocked,
                    when: times[i],
                    amount: 10,
                    unit: .cny,
                    code: i == 2 ? "SYN-1" : nil,
                    now: t2
                )
            }

            let rows = try wallet.fetchActiveEntitlements()
            #expect(rows.map(\.state.rawValue).sorted() == ["available", "claimable", "claimable"])
            let delivery = try #require(rows.first { $0.state == .available })
            #expect(delivery.rewardMetadata.fulfillsIds == nil)
            #expect(rows.filter { $0.state == .claimable }.allSatisfy { $0.rewardMetadata.fulfilledByIds == nil })
        }

        // Chronologically separated rewards in the same period remain unambiguous across all 6 arrival orders:
        // claim1 (t0) -> delivery1 (t1), then claim2 (t3) arrives after delivery1.
        let sequentialTimes = [t0, t1, t3]
        for order in permutations {
            let db = try DatabaseContainer(inMemory: true)
            let offers = OfferRepository(container: db)
            let sources = SourceRepository(container: db)
            let wallet = WalletRepository(container: db)
            let offer = try makeOffer(offers)

            for i in order {
                let isDelivery = (i == 1)
                try commitRewardFact(
                    sources: sources,
                    sourceId: "seq\(i)",
                    offer: offer,
                    category: isDelivery ? .awardDelivered : .claimUnlocked,
                    when: sequentialTimes[i],
                    amount: 10,
                    unit: .cny,
                    code: isDelivery ? "SEQ-1" : nil,
                    now: t3
                )
            }

            let rows = try wallet.fetchActiveEntitlements()
            #expect(rows.map(\.state.rawValue).sorted() == ["available", "claimable", "fulfilled"])
            let claim1 = try #require(rows.first { $0.sourceIds == ["seq0"] })
            let claim2 = try #require(rows.first { $0.sourceIds == ["seq2"] })
            let delivery = try #require(rows.first { $0.sourceIds == ["seq1"] })
            #expect(claim1.state == .fulfilled)
            #expect(claim2.state == .claimable)
            #expect(delivery.rewardMetadata.fulfillsIds == [claim1.id])
        }
    }

    @Test("Claim -> promise -> delivery chains cleanly across all 6 arrival orders and consumes single-unit capacity")
    func claimPromiseDeliveryChainAcrossAllSixOrdersAndCapacityLimit() throws {
        let permutations = [
            [0, 1, 2], [0, 2, 1], [1, 0, 2],
            [1, 2, 0], [2, 0, 1], [2, 1, 0],
        ]
        let stages: [FactCategory] = [.claimUnlocked, .awardPromised, .awardDelivered]
        let times = [t0, t1, t2]

        for order in permutations {
            let db = try DatabaseContainer(inMemory: true)
            let offers = OfferRepository(container: db)
            let sources = SourceRepository(container: db)
            let wallet = WalletRepository(container: db)
            let offer = try makeOffer(offers)

            for i in order {
                try commitRewardFact(
                    sources: sources,
                    sourceId: "chain-\(i)",
                    offer: offer,
                    category: stages[i],
                    when: times[i],
                    amount: 10,
                    unit: .cny,
                    code: i == 2 ? "CHAIN-1" : nil,
                    now: t2
                )
            }

            let rows = try wallet.fetchActiveEntitlements()
            let claim = try #require(rows.first { $0.sourceIds == ["chain-0"] })
            let promise = try #require(rows.first { $0.sourceIds == ["chain-1"] })
            let delivery = try #require(rows.first { $0.sourceIds == ["chain-2"] })
            #expect(claim.state == .fulfilled)
            #expect(claim.rewardMetadata.fulfilledByIds == [promise.id])
            #expect(promise.state == .fulfilled)
            #expect(promise.rewardMetadata.fulfillsIds == [claim.id])
            #expect(promise.rewardMetadata.fulfilledByIds == [delivery.id])
            #expect(delivery.state == .available)
            #expect(delivery.rewardMetadata.fulfillsIds == [promise.id])
        }

        // Two same-batch claims + 1 promise + 1 delivery: delivery closes promise, leaving second claim open.
        for order in permutations {
            let db = try DatabaseContainer(inMemory: true)
            let offers = OfferRepository(container: db)
            let sources = SourceRepository(container: db)
            let wallet = WalletRepository(container: db)
            let offer = try makeOffer(offers)

            for i in order {
                try commitRewardFact(
                    sources: sources,
                    sourceId: "cap-\(i)",
                    offer: offer,
                    category: stages[i],
                    when: times[i],
                    quantity: i == 0 ? 2 : 1,
                    amount: 10,
                    unit: .cny,
                    code: i == 2 ? "CAP-1" : nil,
                    now: t2
                )
            }

            let rows = try wallet.fetchActiveEntitlements()
            #expect(rows.map(\.state.rawValue).sorted() == ["available", "claimable", "fulfilled", "fulfilled"])
            let delivery = try #require(rows.first { $0.state == .available })
            let promise = try #require(rows.first { $0.sourceIds == ["cap-1"] })
            #expect(delivery.rewardMetadata.fulfillsIds == [promise.id])
        }
    }

    @Test("Split reward ¥50 via two ¥25 codes fulfills exactly one ¥50 right regardless of order and never over-closes")
    func splitRewardFiftyViaTwoTwentyFiveCodes() throws {
        // 1. Forward, reverse, and incremental arrival for single ¥50 right + same-batch [¥25, ¥25].
        for reverse in [false, true] {
            let db = try DatabaseContainer(inMemory: true)
            let offers = OfferRepository(container: db)
            let sources = SourceRepository(container: db)
            let wallet = WalletRepository(container: db)
            let offer = try makeOffer(offers)

            let commitClaim: () throws -> Void = {
                try self.commitRewardFact(
                    sources: sources,
                    sourceId: "claim-50",
                    offer: offer,
                    category: .claimUnlocked,
                    when: self.t0,
                    amount: 50,
                    unit: .cny,
                    now: self.t2
                )
            }
            let commitTwo25: () throws -> Void = {
                let notice = try self.makeSource(sources, id: "deliver-two25", text: "Coffee 两张25元券", receivedAt: self.t1)
                let plans = ["V25-A", "V25-B"].map { (code: String) in
                    SourceRepository.FactPlan(
                        fact: FactReadItem(
                            src: "B1",
                            category: .awardDelivered,
                            polarity: .confirmed,
                            issuer: "招行",
                            campaignName: offer.title,
                            summary: "25元券 \(code)",
                            amount: 25,
                            unit: .cny,
                            credentialCode: code,
                            period: self.period,
                            rewardKind: .voucher
                        ),
                        target: offer
                    )
                }
                _ = try sources.commitFacts(plans, source: notice, now: self.t2)
            }

            if reverse {
                try commitTwo25()
                try commitClaim()
            } else {
                try commitClaim()
                try commitTwo25()
            }

            let rows = try wallet.fetchActiveEntitlements()
            let vouchers = rows.filter { $0.state == .available }
            let claim = try #require(rows.first { $0.family == .recurringClaimRight })
            #expect(vouchers.count == 2)
            #expect(claim.state == .fulfilled)
            #expect(claim.rewardMetadata.fulfilledByIds == vouchers.map(\.id).sorted())
            #expect(vouchers.allSatisfy { $0.rewardMetadata.fulfillsIds == [claim.id] })
        }

        // 2. Two same-batch ¥50 rights + one [¥25, ¥25] split batch must close ONLY ONE ¥50 right.
        let db2 = try DatabaseContainer(inMemory: true)
        let offers2 = OfferRepository(container: db2)
        let sources2 = SourceRepository(container: db2)
        let wallet2 = WalletRepository(container: db2)
        let offer2 = try makeOffer(offers2)
        try commitRewardFact(
            sources: sources2,
            sourceId: "claims-two-50",
            offer: offer2,
            category: .claimUnlocked,
            when: t0,
            quantity: 2,
            amount: 50,
            unit: .cny,
            now: t1
        )
        let notice2 = try makeSource(sources2, id: "deliver-one-split50", text: "Coffee 两张25元券", receivedAt: t1)
        let plans2 = ["S25-A", "S25-B"].map { (code: String) in
            SourceRepository.FactPlan(
                fact: FactReadItem(
                    src: "B1",
                    category: .awardDelivered,
                    polarity: .confirmed,
                    issuer: "招行",
                    campaignName: offer2.title,
                    summary: "25元券 \(code)",
                    amount: 25,
                    unit: .cny,
                    credentialCode: code,
                    period: period,
                    rewardKind: .voucher
                ),
                target: offer2
            )
        }
        _ = try sources2.commitFacts(plans2, source: notice2, now: t2)
        let rows2 = try wallet2.fetchActiveEntitlements()
        #expect(rows2.map(\.state.rawValue).sorted() == ["available", "available", "claimable", "fulfilled"])

        // 3. Two ¥25 vouchers from DIFFERENT notifications never combine to guess a ¥50 right.
        let db3 = try DatabaseContainer(inMemory: true)
        let offers3 = OfferRepository(container: db3)
        let sources3 = SourceRepository(container: db3)
        let wallet3 = WalletRepository(container: db3)
        let offer3 = try makeOffer(offers3)
        try commitRewardFact(sources: sources3, sourceId: "c50", offer: offer3, category: .claimUnlocked, when: t0, amount: 50, unit: .cny, now: t0)
        try commitRewardFact(sources: sources3, sourceId: "d25-1", offer: offer3, category: .awardDelivered, when: t1, amount: 25, unit: .cny, code: "SEP-A", now: t1)
        try commitRewardFact(sources: sources3, sourceId: "d25-2", offer: offer3, category: .awardDelivered, when: t2, amount: 25, unit: .cny, code: "SEP-B", now: t2)
        let rows3 = try wallet3.fetchActiveEntitlements()
        #expect(rows3.first { $0.family == .recurringClaimRight }?.state == .claimable)
    }

    @Test("Settlement reads only structured rewardMetadata amount and never parses valueDisplay")
    func displayAmountIsNeverParsedForSettlement() throws {
        // 1. Unstructured valueDisplay labels (including ranges like "¥10–¥30" and "¥10") never disambiguate against another tier.
        for label in ["¥10", "¥10–¥30", "¥30", "10元至30元"] {
            for secondHasStructuredAmount in [false, true] {
                let db = try DatabaseContainer(inMemory: true)
                let offer = try makeOffer(OfferRepository(container: db))
                let wallet = WalletRepository(container: db)

                let rightA = EntitlementRecord(
                    id: "right-a",
                    family: .recurringClaimRight,
                    issuer: "招行",
                    title: "Coffee",
                    valueDisplay: label,
                    linkedOfferId: offer.id,
                    periodKey: period,
                    state: .claimable,
                    createdAt: t0,
                    systemUpdatedAt: t0
                )
                let rightB = EntitlementRecord(
                    id: "right-b",
                    family: .recurringClaimRight,
                    issuer: "招行",
                    title: "Coffee",
                    valueDisplay: "¥50",
                    linkedOfferId: offer.id,
                    periodKey: period,
                    rewardMetadata: secondHasStructuredAmount
                        ? RewardMetadata(rewardKind: .voucher, amountMinorUnits: 5000, amountUnit: .cny)
                        : nil,
                    state: .claimable,
                    createdAt: t0,
                    systemUpdatedAt: t0
                )
                let grant = EntitlementRecord(
                    id: "grant-10",
                    family: .voucherInstance,
                    issuer: "招行",
                    title: "Coffee",
                    valueDisplay: "¥10",
                    credentialCode: "CODE-10",
                    linkedOfferId: offer.id,
                    periodKey: period,
                    rewardMetadata: RewardMetadata(rewardKind: .voucher, amountMinorUnits: 1000, amountUnit: .cny),
                    state: .available,
                    createdAt: t1,
                    systemUpdatedAt: t1
                )

                _ = try wallet.grantEntitlements([rightA, rightB], now: t0)
                _ = try wallet.grantEntitlements([grant], now: t1)
                #expect(try wallet.fetchEntitlement(id: "right-a")?.state == .claimable)
                #expect(try wallet.fetchEntitlement(id: "right-b")?.state == .claimable)
            }
        }

        // 2. Structured ¥10 right DOES disambiguate cleanly against structured ¥50 right.
        do {
            let db = try DatabaseContainer(inMemory: true)
            let offer = try makeOffer(OfferRepository(container: db))
            let wallet = WalletRepository(container: db)

            let right10 = EntitlementRecord(
                id: "right-10",
                family: .recurringClaimRight,
                issuer: "招行",
                title: "Coffee",
                valueDisplay: "10元咖啡券",
                linkedOfferId: offer.id,
                periodKey: period,
                rewardMetadata: RewardMetadata(rewardKind: .voucher, amountMinorUnits: 1000, amountUnit: .cny),
                state: .claimable,
                createdAt: t0,
                systemUpdatedAt: t0
            )
            let right50 = EntitlementRecord(
                id: "right-50",
                family: .recurringClaimRight,
                issuer: "招行",
                title: "Coffee",
                valueDisplay: "¥50",
                linkedOfferId: offer.id,
                periodKey: period,
                rewardMetadata: RewardMetadata(rewardKind: .voucher, amountMinorUnits: 5000, amountUnit: .cny),
                state: .claimable,
                createdAt: t0,
                systemUpdatedAt: t0
            )
            let grant = EntitlementRecord(
                id: "grant-10",
                family: .voucherInstance,
                issuer: "招行",
                title: "Coffee",
                valueDisplay: "10元券",
                credentialCode: "STRUCT-10",
                linkedOfferId: offer.id,
                periodKey: period,
                rewardMetadata: RewardMetadata(rewardKind: .voucher, amountMinorUnits: 1000, amountUnit: .cny),
                state: .available,
                createdAt: t1,
                systemUpdatedAt: t1
            )
            _ = try wallet.grantEntitlements([right10, right50], now: t0)
            _ = try wallet.grantEntitlements([grant], now: t1)
            #expect(try wallet.fetchEntitlement(id: "right-10")?.state == .fulfilled)
            #expect(try wallet.fetchEntitlement(id: "right-50")?.state == .claimable)
        }

        // 3. Amountless non-cash reward still closes when sole candidate, while structured mismatch never closes.
        for reverse in [false, true] {
            let db = try DatabaseContainer(inMemory: true)
            let offer = try makeOffer(OfferRepository(container: db))
            let wallet = WalletRepository(container: db)

            let nonCashClaim = EntitlementRecord(
                id: "nc-claim",
                family: .recurringClaimRight,
                issuer: "招行",
                title: "Hotel",
                valueDisplay: "免费升房一次",
                linkedOfferId: offer.id,
                periodKey: period,
                rewardMetadata: RewardMetadata(rewardKind: .voucher),
                state: .claimable,
                createdAt: t0,
                systemUpdatedAt: t0
            )
            let nonCashDeliver = EntitlementRecord(
                id: "nc-deliver",
                family: .voucherInstance,
                issuer: "招行",
                title: "Hotel",
                valueDisplay: "免费升房一次",
                credentialCode: "UPGRADE-1",
                linkedOfferId: offer.id,
                periodKey: period,
                rewardMetadata: RewardMetadata(rewardKind: .voucher),
                state: .available,
                createdAt: t1,
                systemUpdatedAt: t1
            )
            if reverse {
                _ = try wallet.grantEntitlements([nonCashDeliver], now: t1)
                _ = try wallet.grantEntitlements([nonCashClaim], now: t1)
            } else {
                _ = try wallet.grantEntitlements([nonCashClaim], now: t0)
                _ = try wallet.grantEntitlements([nonCashDeliver], now: t1)
            }
            #expect(try wallet.fetchEntitlement(id: "nc-claim")?.state == .fulfilled)
        }
    }

    @Test("Isolation preserves card, period, reward kind, used vouchers, and user-locked states with original linked evidence")
    func respectsCardPeriodRewardKindUsedStateAndUserLocks() throws {
        let db = try DatabaseContainer(inMemory: true)
        let offer = try makeOffer(OfferRepository(container: db))
        let wallet = WalletRepository(container: db)

        // 1. Period isolation: 2027-01 delivery never closes 2026-12 claim.
        let decClaim = EntitlementRecord(
            id: "dec-claim", family: .recurringClaimRight, issuer: "招行", title: "Coffee",
            valueDisplay: "¥10", linkedOfferId: offer.id, periodKey: "2026-12",
            rewardMetadata: RewardMetadata(rewardKind: .voucher, amountMinorUnits: 1000, amountUnit: .cny),
            state: .claimable, createdAt: t0, systemUpdatedAt: t0
        )
        let janDeliver = EntitlementRecord(
            id: "jan-deliver", family: .voucherInstance, issuer: "招行", title: "Coffee",
            valueDisplay: "¥10", credentialCode: "JAN-1", linkedOfferId: offer.id, periodKey: "2027-01",
            rewardMetadata: RewardMetadata(rewardKind: .voucher, amountMinorUnits: 1000, amountUnit: .cny),
            state: .available, createdAt: t1, systemUpdatedAt: t1
        )
        _ = try wallet.grantEntitlements([decClaim, janDeliver], now: t1)
        #expect(try wallet.fetchEntitlement(id: "dec-claim")?.state == .claimable)

        // 2. Card & rewardKind isolation: unscoped delivery never closes card-scoped claim; cashCredit never closes voucher.
        let card1Claim = EntitlementRecord(
            id: "c1-claim", family: .recurringClaimRight, issuer: "招行", title: "Coffee",
            valueDisplay: "¥20", linkedOfferId: offer.id, linkedParticipationId: "part-card1", periodKey: "2027-02",
            rewardMetadata: RewardMetadata(rewardKind: .voucher, amountMinorUnits: 2000, amountUnit: .cny),
            state: .claimable, createdAt: t0, systemUpdatedAt: t0
        )
        let card2Claim = EntitlementRecord(
            id: "c2-claim", family: .recurringClaimRight, issuer: "招行", title: "Coffee",
            valueDisplay: "¥20", linkedOfferId: offer.id, linkedParticipationId: "part-card2", periodKey: "2027-02",
            rewardMetadata: RewardMetadata(rewardKind: .voucher, amountMinorUnits: 2000, amountUnit: .cny),
            state: .claimable, createdAt: t0, systemUpdatedAt: t0
        )
        let unscopedDeliver = EntitlementRecord(
            id: "unscoped-deliver", family: .voucherInstance, issuer: "招行", title: "Coffee",
            valueDisplay: "¥20", credentialCode: "UNSCOPED-1", linkedOfferId: offer.id, periodKey: "2027-02",
            rewardMetadata: RewardMetadata(rewardKind: .voucher, amountMinorUnits: 2000, amountUnit: .cny),
            state: .available, createdAt: t1, systemUpdatedAt: t1
        )
        let card1CashCredit = EntitlementRecord(
            id: "c1-cash", family: .recurringClaimRight, issuer: "招行", title: "Coffee",
            valueDisplay: "¥20", linkedOfferId: offer.id, linkedParticipationId: "part-card1", periodKey: "2027-02",
            rewardMetadata: RewardMetadata(rewardKind: .cashCredit, amountMinorUnits: 2000, amountUnit: .cny),
            state: .credited, createdAt: t1, systemUpdatedAt: t1
        )
        _ = try wallet.grantEntitlements([card1Claim, card2Claim, unscopedDeliver, card1CashCredit], now: t1)
        #expect(try wallet.fetchEntitlement(id: "c1-claim")?.state == .claimable)
        #expect(try wallet.fetchEntitlement(id: "c2-claim")?.state == .claimable)

        // 3. Used voucher stays .used and fulfills a sole late-arriving claim without overwriting user state.
        let usedVoucher = EntitlementRecord(
            id: "used-v", family: .voucherInstance, issuer: "招行", title: "Coffee",
            valueDisplay: "¥15", credentialCode: "USED-1", linkedOfferId: offer.id, periodKey: "2027-03",
            rewardMetadata: RewardMetadata(rewardKind: .voucher, amountMinorUnits: 1500, amountUnit: .cny),
            state: .available, createdAt: t1, systemUpdatedAt: t1
        )
        _ = try wallet.grantEntitlements([usedVoucher], now: t1)
        _ = try wallet.recordEntitlementUse(
            entitlementId: "used-v",
            entry: EntitlementLogEntry(kind: .use, deltaMinorUnits: -100, unit: .count, effectiveAt: t1, origin: .manualMac, createdAt: t1),
            now: t1
        )
        let lateClaimForUsed = EntitlementRecord(
            id: "late-for-used", family: .recurringClaimRight, issuer: "招行", title: "Coffee",
            valueDisplay: "¥15", linkedOfferId: offer.id, periodKey: "2027-03",
            rewardMetadata: RewardMetadata(rewardKind: .voucher, amountMinorUnits: 1500, amountUnit: .cny),
            state: .claimable, createdAt: t0, systemUpdatedAt: t0
        )
        _ = try wallet.grantEntitlements([lateClaimForUsed], now: t2)
        let reloadedUsed = try #require(try wallet.fetchEntitlement(id: "used-v"))
        #expect(reloadedUsed.state == .used)
        #expect(reloadedUsed.userFieldTimestamps["state"] != nil)
        #expect(try wallet.fetchEntitlement(id: "late-for-used")?.state == .fulfilled)

        // 4. User-locked .claimable is never auto-closed; user-locked .fulfilled preserves link and consumes fulfiller capacity.
        let lockedClaim = EntitlementRecord(
            id: "locked-claim", family: .recurringClaimRight, issuer: "招行", title: "Coffee",
            valueDisplay: "¥30", linkedOfferId: offer.id, periodKey: "2027-04",
            rewardMetadata: RewardMetadata(rewardKind: .voucher, amountMinorUnits: 3000, amountUnit: .cny),
            state: .claimable, createdAt: t0, systemUpdatedAt: t0,
            userFieldTs: ["state": t0]
        )
        let deliverForLocked = EntitlementRecord(
            id: "deliver-locked", family: .voucherInstance, issuer: "招行", title: "Coffee",
            valueDisplay: "¥30", credentialCode: "LOCK-30", linkedOfferId: offer.id, periodKey: "2027-04",
            rewardMetadata: RewardMetadata(rewardKind: .voucher, amountMinorUnits: 3000, amountUnit: .cny),
            state: .available, createdAt: t1, systemUpdatedAt: t1
        )
        _ = try wallet.grantEntitlements([lockedClaim, deliverForLocked], now: t1)
        #expect(try wallet.fetchEntitlement(id: "locked-claim")?.state == .claimable)

        // User-locked .fulfilled linked to deliver-cap consumes deliver-cap's capacity so a second claim stays open.
        let deliverCap = EntitlementRecord(
            id: "deliver-cap", family: .voucherInstance, issuer: "招行", title: "Coffee",
            valueDisplay: "¥40", credentialCode: "CAP-40", linkedOfferId: offer.id, periodKey: "2027-05",
            rewardMetadata: RewardMetadata(rewardKind: .voucher, amountMinorUnits: 4000, amountUnit: .cny, fulfillsIds: ["locked-fulfilled"]),
            state: .available, createdAt: t1, systemUpdatedAt: t1
        )
        let lockedFulfilled = EntitlementRecord(
            id: "locked-fulfilled", family: .recurringClaimRight, issuer: "招行", title: "Coffee",
            valueDisplay: "¥40", linkedOfferId: offer.id, periodKey: "2027-05",
            rewardMetadata: RewardMetadata(rewardKind: .voucher, amountMinorUnits: 4000, amountUnit: .cny, fulfilledByIds: ["deliver-cap"]),
            state: .fulfilled, createdAt: t0, systemUpdatedAt: t0,
            userFieldTs: ["state": t1]
        )
        let extraClaim = EntitlementRecord(
            id: "extra-claim", family: .recurringClaimRight, issuer: "招行", title: "Coffee",
            valueDisplay: "¥40", linkedOfferId: offer.id, periodKey: "2027-05",
            rewardMetadata: RewardMetadata(rewardKind: .voucher, amountMinorUnits: 4000, amountUnit: .cny),
            state: .claimable, createdAt: t0, systemUpdatedAt: t0
        )
        _ = try wallet.grantEntitlements([deliverCap, lockedFulfilled, extraClaim], now: t2)
        #expect(try wallet.fetchEntitlement(id: "locked-fulfilled")?.state == .fulfilled)
        #expect(try wallet.fetchEntitlement(id: "locked-fulfilled")?.rewardMetadata.fulfilledByIds == ["deliver-cap"])
        #expect(try wallet.fetchEntitlement(id: "deliver-cap")?.rewardMetadata.fulfillsIds == ["locked-fulfilled"])
        #expect(try wallet.fetchEntitlement(id: "extra-claim")?.state == .claimable)
    }
}
