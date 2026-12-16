import Foundation
import GRDB
import Testing
@testable import DealRadarCore

@Suite("Reward tier isolation, credential conservation, and order-independent participation rebinding")
struct RewardTierCredentialRebindTests {
    private let t0 = "2026-12-01T02:00:00Z"
    private let t1 = "2026-12-02T02:00:00Z"
    private let t2 = "2026-12-03T02:00:00Z"
    private let t3 = "2026-12-04T02:00:00Z"
    private let period = "2026-12"
    private let shanghaiTZ = TimeZone(identifier: "Asia/Shanghai")!

    private func makeOffer(_ repo: OfferRepository, id: String = "offer-a", title: String = "Coffee a") throws -> OfferRecord {
        if let existing = try repo.fetchOffer(id: id) { return existing }
        return try repo.insertOffer(
            OfferRecord(
                id: id,
                issuer: "招行",
                title: title,
                benefit: "10",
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

    private func makeFact(
        _ category: FactCategory,
        summary: String,
        period: String? = "2026-12",
        card: String? = nil,
        quantity: Int? = nil,
        amount: Double? = nil,
        unit: MeasureUnit? = nil,
        code: String? = nil,
        reward: RewardKind? = nil,
        expiry: String? = nil,
        name: String? = "Coffee a"
    ) -> FactReadItem {
        FactReadItem(
            src: "B1",
            category: category,
            polarity: category == .awardPromised ? .expectedFuture : .confirmed,
            issuer: "招行",
            campaignName: name,
            summary: summary,
            quantity: quantity,
            amount: amount,
            unit: unit ?? (amount == nil ? nil : .cny),
            credentialCode: code,
            expiresAt: expiry,
            period: period,
            cardLast4: card,
            rewardKind: reward
        )
    }

    // MARK: - Finding #6: Same-Batch Distinct Tiers vs Interchangeable Slots

    @Test("Same-batch distinct tiers never allocate an unknown-amount delivery across 12 source IDs")
    func sameBatchDistinctTiersNeverCloseForUnknownAmountDelivery() throws {
        // 12 independent source IDs verify UUIDv5 ordering cannot arbitrarily close ¥20 or ¥50.
        for index in 0..<12 {
            let db = try DatabaseContainer(inMemory: true)
            let offers = OfferRepository(container: db)
            let sources = SourceRepository(container: db)
            let wallet = WalletRepository(container: db)
            let offer = try makeOffer(offers)

            let claimMsg = try makeSource(sources, id: "claim-\(index)", text: "Coffee a 可领取20元餐券和50元出行券", receivedAt: t0)
            let plans = [20.0, 50.0].map { value in
                SourceRepository.FactPlan(
                    fact: makeFact(.claimUnlocked, summary: "Coffee a 可领取\(Int(value))元券", amount: value, reward: .voucher, expiry: "2026-12-06"),
                    target: offer
                )
            }
            _ = try sources.commitFacts(plans, source: claimMsg, now: t0)

            let deliverMsg = try makeSource(sources, id: "delivered-\(index)", text: "Coffee a 其中一张券已到账，码 SYN", receivedAt: t1)
            _ = try sources.commitFacts(
                [.init(fact: makeFact(.awardDelivered, summary: deliverMsg.rawText, amount: nil, code: "SYN", reward: .voucher), target: offer)],
                source: deliverMsg,
                now: t1
            )

            let rights = try wallet.fetchActiveEntitlements()
                .filter { $0.family == .recurringClaimRight }
                .map { "\($0.valueDisplay):\($0.state.rawValue)" }
                .sorted()
            #expect(rights == ["¥20:claimable", "¥50:claimable"])
        }

        // Positive control: explicit ¥20 closes only ¥20; negative control: ¥30 closes neither.
        for (mode, amount, expected) in [
            ("single", 20.0, ["¥20:fulfilled", "¥50:claimable"]),
            ("conflict", 30.0, ["¥20:claimable", "¥50:claimable"]),
        ] {
            let db = try DatabaseContainer(inMemory: true)
            let offers = OfferRepository(container: db)
            let sources = SourceRepository(container: db)
            let wallet = WalletRepository(container: db)
            let offer = try makeOffer(offers)

            let claimMsg = try makeSource(sources, id: "claim-\(mode)", text: "Coffee a 可领取20元餐券和50元出行券", receivedAt: t0)
            let plans = [20.0, 50.0].map { value in
                SourceRepository.FactPlan(
                    fact: makeFact(.claimUnlocked, summary: "Coffee a 可领取\(Int(value))元券", amount: value, reward: .voucher, expiry: "2026-12-06"),
                    target: offer
                )
            }
            _ = try sources.commitFacts(plans, source: claimMsg, now: t0)

            let deliverMsg = try makeSource(sources, id: "deliver-\(mode)", text: "Coffee a \(Int(amount))元券到账，码 SYN", receivedAt: t1)
            _ = try sources.commitFacts(
                [.init(fact: makeFact(.awardDelivered, summary: deliverMsg.rawText, amount: amount, code: "SYN", reward: .voucher), target: offer)],
                source: deliverMsg,
                now: t1
            )

            let rights = try wallet.fetchActiveEntitlements()
                .filter { $0.family == .recurringClaimRight }
                .map { "\($0.valueDisplay):\($0.state.rawValue)" }
                .sorted()
            #expect(rights == expected)
        }
    }

    @Test("Same-batch distinct amountless tiers stay open while identical quantity slots allocate one slot")
    func sameBatchDistinctAmountlessTiersVsIdenticalSlots() throws {
        // Distinct amountless tiers in one issuance batch must not be treated as interchangeable.
        do {
            let db = try DatabaseContainer(inMemory: true)
            let offers = OfferRepository(container: db)
            let wallet = WalletRepository(container: db)
            let offer = try makeOffer(offers)

            let upgradeClaim = EntitlementRecord(
                originKey: "noncash-upgrade",
                family: .recurringClaimRight,
                issuer: "招行",
                title: "Coffee a",
                valueDisplay: "免费升房券",
                linkedOfferId: offer.id,
                periodKey: period,
                issuanceBatchId: "noncash-mixed:B1",
                rewardMetadata: RewardMetadata(rewardKind: .voucher),
                state: .claimable,
                sourceIds: ["noncash-mixed"],
                createdAt: t0,
                systemUpdatedAt: t0
            )
            let breakfastClaim = EntitlementRecord(
                originKey: "noncash-breakfast",
                family: .recurringClaimRight,
                issuer: "招行",
                title: "Coffee a",
                valueDisplay: "免费早餐券",
                linkedOfferId: offer.id,
                periodKey: period,
                issuanceBatchId: "noncash-mixed:B1",
                rewardMetadata: RewardMetadata(rewardKind: .voucher),
                state: .claimable,
                sourceIds: ["noncash-mixed"],
                createdAt: t0,
                systemUpdatedAt: t0
            )
            let deliver = EntitlementRecord(
                originKey: "noncash-deliver",
                family: .voucherInstance,
                issuer: "招行",
                title: "Coffee a",
                valueDisplay: "其中一张券",
                credentialCode: "UP1",
                linkedOfferId: offer.id,
                periodKey: period,
                issuanceBatchId: "noncash-deliver:B1",
                rewardMetadata: RewardMetadata(rewardKind: .voucher),
                state: .available,
                sourceIds: ["noncash-deliver"],
                createdAt: t1,
                systemUpdatedAt: t1
            )
            _ = try wallet.grantEntitlements([upgradeClaim, breakfastClaim], now: t0)
            _ = try wallet.grantEntitlements([deliver], now: t1)

            let rights = try wallet.fetchActiveEntitlements().filter { $0.family == .recurringClaimRight }
            #expect(rights.count == 2)
            #expect(rights.allSatisfy { $0.state == .claimable })
        }

        // Identical slots (quantity: 2) in one issuance batch remain interchangeable for an unknown-amount delivery.
        do {
            let db = try DatabaseContainer(inMemory: true)
            let offers = OfferRepository(container: db)
            let sources = SourceRepository(container: db)
            let wallet = WalletRepository(container: db)
            let offer = try makeOffer(offers)

            let claimMsg = try makeSource(sources, id: "same-tier-qty2", text: "Coffee a 可领取2张20元券", receivedAt: t0)
            _ = try sources.commitFacts(
                [.init(fact: makeFact(.claimUnlocked, summary: "Coffee a 可领取2张20元券", quantity: 2, amount: 20, reward: .voucher, expiry: "2026-12-06"), target: offer)],
                source: claimMsg,
                now: t0
            )

            let deliverMsg = try makeSource(sources, id: "same-tier-deliver", text: "Coffee a 其中一张券已到账，码 SYN", receivedAt: t1)
            _ = try sources.commitFacts(
                [.init(fact: makeFact(.awardDelivered, summary: deliverMsg.rawText, amount: nil, code: "SYN", reward: .voucher), target: offer)],
                source: deliverMsg,
                now: t1
            )

            let rights = try wallet.fetchActiveEntitlements()
                .filter { $0.family == .recurringClaimRight }
                .map(\.state.rawValue)
                .sorted()
            #expect(rights == ["claimable", "fulfilled"])
        }

        // Same-batch same-amount rights with distinct expiry dates are distinct tiers and stay open for unknown-amount delivery.
        do {
            let db = try DatabaseContainer(inMemory: true)
            let offers = OfferRepository(container: db)
            let wallet = WalletRepository(container: db)
            let offer = try makeOffer(offers)

            let early = EntitlementRecord(
                originKey: "exp-early",
                family: .recurringClaimRight,
                issuer: "招行",
                title: "Coffee a",
                valueDisplay: "¥20",
                linkedOfferId: offer.id,
                periodKey: period,
                issuanceBatchId: "exp-batch:B1",
                expiresAt: "2026-12-10",
                rewardMetadata: RewardMetadata(rewardKind: .voucher, amountMinorUnits: 2000, amountUnit: .cny),
                state: .claimable,
                sourceIds: ["exp-batch"],
                createdAt: t0,
                systemUpdatedAt: t0
            )
            let late = EntitlementRecord(
                originKey: "exp-late",
                family: .recurringClaimRight,
                issuer: "招行",
                title: "Coffee a",
                valueDisplay: "¥20",
                linkedOfferId: offer.id,
                periodKey: period,
                issuanceBatchId: "exp-batch:B1",
                expiresAt: "2026-12-25",
                rewardMetadata: RewardMetadata(rewardKind: .voucher, amountMinorUnits: 2000, amountUnit: .cny),
                state: .claimable,
                sourceIds: ["exp-batch"],
                createdAt: t0,
                systemUpdatedAt: t0
            )
            let deliver = EntitlementRecord(
                originKey: "exp-deliver",
                family: .voucherInstance,
                issuer: "招行",
                title: "Coffee a",
                valueDisplay: "券",
                credentialCode: "EXP-1",
                linkedOfferId: offer.id,
                periodKey: period,
                issuanceBatchId: "exp-deliver:B1",
                rewardMetadata: RewardMetadata(rewardKind: .voucher),
                state: .available,
                sourceIds: ["exp-deliver"],
                createdAt: t1,
                systemUpdatedAt: t1
            )
            _ = try wallet.grantEntitlements([early, late], now: t0)
            _ = try wallet.grantEntitlements([deliver], now: t1)

            let rights = try wallet.fetchActiveEntitlements().filter { $0.family == .recurringClaimRight }
            #expect(rights.count == 2)
            #expect(rights.allSatisfy { $0.state == .claimable })
        }
    }

    // MARK: - Finding #17: Same-Code Incompatible Card / Amount Conservation & Ambiguity

    @Test("Same credential code across incompatible cards or amounts conserves independent assets and flags genuine ambiguity")
    func sameCodeIncompatibleCardOrAmountConservesIndependentAssets() throws {
        // 1. Reproduce two-cards (untracked), two-cards-tracked, and different-code controls.
        for mode in ["two-cards", "two-cards-tracked", "different-code"] {
            let db = try DatabaseContainer(inMemory: true)
            let offers = OfferRepository(container: db)
            let sources = SourceRepository(container: db)
            let wallet = WalletRepository(container: db)
            let offer = try makeOffer(offers)

            for cardId in ["1111", "2222"] {
                _ = try wallet.saveHolding(
                    HoldingRecord(id: cardId, kind: .card, institution: "招行", name: "Card \(cardId)", last4: cardId),
                    now: t0
                )
                if mode == "two-cards-tracked" {
                    _ = try wallet.enableTrackingAndReminders(offerId: offer.id, periodKey: period, subjectHoldingId: cardId, now: t0)
                }
            }

            let times = [t0, t1]
            for (index, cardId) in ["1111", "2222"].enumerated() {
                let code = mode == "different-code" ? cardId : "SYN"
                let amount = Double(10 + index * 10)
                let msg = try makeSource(
                    sources,
                    id: cardId,
                    text: "Coffee a 12月 \(cardId)卡 已发\(Int(amount))元券，兑换码 \(code)",
                    receivedAt: times[index]
                )
                _ = try sources.commitFacts(
                    [.init(fact: makeFact(.awardDelivered, summary: msg.rawText, card: cardId, amount: amount, code: code, reward: .voucher), target: offer)],
                    source: msg,
                    now: t3
                )
            }

            let rows = try wallet.fetchActiveEntitlements()
            let summary = rows.map { "\($0.linkedHoldingIds):\($0.valueDisplay):\($0.sourceIds.sorted())" }.sorted()
            #expect(summary == [
                "[\"1111\"]:¥10:[\"1111\"]",
                "[\"2222\"]:¥20:[\"2222\"]",
            ])

            // 2. When two active vouchers share code "SYN", an unscoped reminder is genuinely ambiguous -> .stale("credential").
            if mode == "two-cards" {
                let ambiguous = EntitlementRecord(
                    originKey: "ambiguous-syn",
                    family: .voucherInstance,
                    issuer: "招行",
                    title: "Coffee a",
                    valueDisplay: "券",
                    credentialCode: "SYN",
                    linkedOfferId: offer.id,
                    periodKey: period,
                    state: .available,
                    sourceIds: ["reminder-unscoped"],
                    createdAt: t2,
                    systemUpdatedAt: t2
                )
                #expect(throws: WriteConflict.stale("credential")) {
                    _ = try wallet.grantEntitlements([ambiguous], now: t3)
                }
                #expect(try wallet.fetchActiveEntitlements().count == 2)
            }
        }

        // 3. Same card with different amount, or different card with same amount, both stay independent.
        do {
            let db = try DatabaseContainer(inMemory: true)
            let offers = OfferRepository(container: db)
            let wallet = WalletRepository(container: db)
            let offer = try makeOffer(offers)

            let v1 = EntitlementRecord(
                originKey: "same-card-10",
                family: .voucherInstance,
                issuer: "招行",
                title: "Coffee a",
                valueDisplay: "¥10",
                credentialCode: "DUP-CODE",
                linkedHoldingIds: ["1111"],
                linkedOfferId: offer.id,
                periodKey: period,
                rewardMetadata: RewardMetadata(rewardKind: .voucher, amountMinorUnits: 1000, amountUnit: .cny),
                state: .available,
                sourceIds: ["s1"],
                createdAt: t0,
                systemUpdatedAt: t0
            )
            let v2DiffAmount = EntitlementRecord(
                originKey: "same-card-20",
                family: .voucherInstance,
                issuer: "招行",
                title: "Coffee a",
                valueDisplay: "¥20",
                credentialCode: "DUP-CODE",
                linkedHoldingIds: ["1111"],
                linkedOfferId: offer.id,
                periodKey: period,
                rewardMetadata: RewardMetadata(rewardKind: .voucher, amountMinorUnits: 2000, amountUnit: .cny),
                state: .available,
                sourceIds: ["s2"],
                createdAt: t1,
                systemUpdatedAt: t1
            )
            let v3DiffCard = EntitlementRecord(
                originKey: "other-card-10",
                family: .voucherInstance,
                issuer: "招行",
                title: "Coffee a",
                valueDisplay: "¥10",
                credentialCode: "DUP-CODE",
                linkedHoldingIds: ["2222"],
                linkedOfferId: offer.id,
                periodKey: period,
                rewardMetadata: RewardMetadata(rewardKind: .voucher, amountMinorUnits: 1000, amountUnit: .cny),
                state: .available,
                sourceIds: ["s3"],
                createdAt: t2,
                systemUpdatedAt: t2
            )

            _ = try wallet.grantEntitlements([v1, v2DiffAmount, v3DiffCard], now: t3)
            let saved = try wallet.fetchActiveEntitlements()
            #expect(saved.count == 3)
            #expect(Set(saved.map(\.id)).count == 3)
        }

        // 4. Compatible unique reminder merges cleanly and enriches missing holding/amount without overwriting existing ones.
        do {
            let db = try DatabaseContainer(inMemory: true)
            let offers = OfferRepository(container: db)
            let wallet = WalletRepository(container: db)
            let offer = try makeOffer(offers)

            let initial = EntitlementRecord(
                originKey: "enrich-initial",
                family: .voucherInstance,
                issuer: "招行",
                title: "Coffee a",
                valueDisplay: "券",
                credentialCode: "UNIQUE-1",
                linkedOfferId: offer.id,
                periodKey: period,
                state: .available,
                sourceIds: ["s1"],
                createdAt: t0,
                systemUpdatedAt: t0
            )
            let enriched = EntitlementRecord(
                originKey: "enrich-followup",
                family: .voucherInstance,
                issuer: "招行",
                title: "Coffee a",
                valueDisplay: "¥15",
                credentialCode: "UNIQUE-1",
                linkedHoldingIds: ["1111"],
                linkedOfferId: offer.id,
                periodKey: period,
                rewardMetadata: RewardMetadata(rewardKind: .voucher, amountMinorUnits: 1500, amountUnit: .cny),
                state: .available,
                sourceIds: ["s2"],
                createdAt: t1,
                systemUpdatedAt: t1
            )
            let first = try wallet.grantEntitlements([initial], now: t0)
            let second = try wallet.grantEntitlements([enriched], now: t1)
            #expect(second.count == 1)
            #expect(second[0].id == first[0].id)
            #expect(second[0].linkedHoldingIds == ["1111"])
            #expect(second[0].rewardMetadata.amountMinorUnits == 1500)
            #expect(second[0].sourceIds == ["s1", "s2"])
        }

        // 5. Participation-inferred holding conflict with empty linkedHoldingIds still conserves independent assets.
        do {
            let db = try DatabaseContainer(inMemory: true)
            let offers = OfferRepository(container: db)
            let wallet = WalletRepository(container: db)
            let offer = try makeOffer(offers)
            for cardId in ["1111", "2222"] {
                _ = try wallet.saveHolding(
                    HoldingRecord(id: cardId, kind: .card, institution: "招行", name: "Card \(cardId)", last4: cardId),
                    now: t0
                )
            }
            let p1111 = try wallet.enableTrackingAndReminders(offerId: offer.id, periodKey: period, subjectHoldingId: "1111", now: t0)

            let existing = EntitlementRecord(
                originKey: "part-inferred-1111",
                family: .voucherInstance,
                issuer: "招行",
                title: "Coffee a",
                valueDisplay: "¥10",
                credentialCode: "PART-SYN",
                linkedHoldingIds: [],
                linkedOfferId: offer.id,
                linkedParticipationId: p1111.id,
                periodKey: period,
                rewardMetadata: RewardMetadata(rewardKind: .voucher, amountMinorUnits: 1000, amountUnit: .cny),
                state: .available,
                sourceIds: ["s1"],
                createdAt: t0,
                systemUpdatedAt: t0
            )
            let incoming2222 = EntitlementRecord(
                originKey: "direct-card-2222",
                family: .voucherInstance,
                issuer: "招行",
                title: "Coffee a",
                valueDisplay: "¥10",
                credentialCode: "PART-SYN",
                linkedHoldingIds: ["2222"],
                linkedOfferId: offer.id,
                periodKey: period,
                rewardMetadata: RewardMetadata(rewardKind: .voucher, amountMinorUnits: 1000, amountUnit: .cny),
                state: .available,
                sourceIds: ["s2"],
                createdAt: t1,
                systemUpdatedAt: t1
            )
            _ = try wallet.grantEntitlements([existing], now: t0)
            _ = try wallet.grantEntitlements([incoming2222], now: t1)
            #expect(try wallet.fetchActiveEntitlements().count == 2)
        }
    }

    // MARK: - Finding #12: Order-Independent Enrollment + Reward Reconciliation

    @Test("All 6 permutations of enrollment, claim, and delivery converge with zero claim reminders and updated ReceiptFacts")
    func allSixPermutationsOfEnrollmentClaimAndDeliveryConverge() throws {
        let permutations = [
            [0, 1, 2], [1, 0, 2], [1, 2, 0],
            [2, 1, 0], [2, 0, 1], [0, 2, 1],
        ]
        let times = [t0, t1, t2]
        let texts = [
            "Coffee a 12月已报名",
            "Coffee a 12月10元券可领取",
            "Coffee a 12月10元券已发放 SYN",
        ]
        let categories: [FactCategory] = [.enrollment, .claimUnlocked, .awardDelivered]

        for order in permutations {
            let db = try DatabaseContainer(inMemory: true)
            let offers = OfferRepository(container: db)
            let sources = SourceRepository(container: db)
            let wallet = WalletRepository(container: db)
            let offer = try makeOffer(offers)

            for step in order {
                let msg = try makeSource(sources, id: "s\(step)", text: texts[step], receivedAt: times[step])
                let fact = makeFact(
                    categories[step],
                    summary: msg.rawText,
                    amount: step == 0 ? nil : 10,
                    code: step == 2 ? "SYN" : nil,
                    reward: step == 0 ? nil : .voucher,
                    expiry: step == 1 ? "2026-12-06" : nil
                )
                _ = try sources.commitFacts([.init(fact: fact, target: offer)], source: msg, now: t3)
            }

            let part = try #require(try wallet.fetchParticipation(offerId: offer.id, periodKey: period))
            let entitlements = try wallet.fetchActiveEntitlements()
            let states = entitlements.map {
                "\($0.state.rawValue)@\($0.linkedParticipationId == part.id ? "part" : "-")"
            }.sorted()
            #expect(states == ["available@part", "fulfilled@part"])

            let tasks = PendingActionPlanner.plan(
                offers: try offers.fetchActiveOffers(),
                participations: try wallet.fetchParticipations(),
                entitlements: entitlements,
                device: .mac,
                now: ISO8601Timestamp.date(from: t3)!,
                localTimeZone: shanghaiTZ
            ).items
            #expect(tasks.isEmpty)

            // Every reward ReceiptFact must have its participationID synchronized with the rebound entitlement.
            for ent in entitlements {
                let facts = try sources.receiptFacts(for: .entitlement(ent.id))
                #expect(!facts.isEmpty)
                #expect(facts.allSatisfy { $0.participationID == part.id })
            }
        }
    }

    @Test("reconcileRewards rebinds only compatible unique grants and stays conservative on multi-card conflicts")
    func reconcileRewardsRebindsUniquelyAndPreservesMultiCardIsolation() throws {
        // 1. Multi-card period: card-specific unlinked grants bind to their own participation; cardless grant stays unlinked.
        do {
            let db = try DatabaseContainer(inMemory: true)
            let offers = OfferRepository(container: db)
            let wallet = WalletRepository(container: db)
            let offer = try makeOffer(offers)

            for cardId in ["1111", "2222"] {
                _ = try wallet.saveHolding(
                    HoldingRecord(id: cardId, kind: .card, institution: "招行", name: "Card \(cardId)", last4: cardId),
                    now: t0
                )
            }

            let g1111 = EntitlementRecord(
                originKey: "g-1111",
                family: .voucherInstance,
                issuer: "招行",
                title: "Coffee a",
                valueDisplay: "¥10",
                credentialCode: "C-1111",
                linkedHoldingIds: ["1111"],
                linkedOfferId: offer.id,
                periodKey: period,
                rewardMetadata: RewardMetadata(rewardKind: .voucher, amountMinorUnits: 1000, amountUnit: .cny),
                state: .available,
                sourceIds: ["s1"],
                createdAt: t1,
                systemUpdatedAt: t1
            )
            let g2222 = EntitlementRecord(
                originKey: "g-2222",
                family: .voucherInstance,
                issuer: "招行",
                title: "Coffee a",
                valueDisplay: "¥20",
                credentialCode: "C-2222",
                linkedHoldingIds: ["2222"],
                linkedOfferId: offer.id,
                periodKey: period,
                rewardMetadata: RewardMetadata(rewardKind: .voucher, amountMinorUnits: 2000, amountUnit: .cny),
                state: .available,
                sourceIds: ["s2"],
                createdAt: t1,
                systemUpdatedAt: t1
            )
            let gUnscoped = EntitlementRecord(
                originKey: "g-unscoped",
                family: .recurringClaimRight,
                issuer: "招行",
                title: "Coffee a",
                valueDisplay: "¥10",
                linkedOfferId: offer.id,
                periodKey: period,
                rewardMetadata: RewardMetadata(rewardKind: .voucher, amountMinorUnits: 1000, amountUnit: .cny),
                state: .claimable,
                sourceIds: ["s3"],
                createdAt: t0,
                systemUpdatedAt: t0
            )
            _ = try wallet.grantEntitlements([g1111, g2222, gUnscoped], now: t1)

            // Enroll only 1111 first: g1111 binds to p1111; g2222 and gUnscoped MUST stay unlinked (multi-card evidence present).
            let p1111 = try wallet.enableTrackingAndReminders(offerId: offer.id, periodKey: period, subjectHoldingId: "1111", now: t2)
            try db.writer.write { rawDB in
                try WalletRepository.reconcileRewards(offerId: offer.id, periodKey: period, now: t2, in: rawDB)
            }
            #expect(try wallet.fetchEntitlement(id: g1111.id)?.linkedParticipationId == p1111.id)
            #expect(try wallet.fetchEntitlement(id: g2222.id)?.linkedParticipationId == nil)
            #expect(try wallet.fetchEntitlement(id: gUnscoped.id)?.linkedParticipationId == nil)
            #expect(try wallet.fetchEntitlement(id: gUnscoped.id)?.state == .claimable)

            // Enroll 2222 next: g2222 binds to p2222; gUnscoped STILL stays unlinked across two participations.
            let p2222 = try wallet.enableTrackingAndReminders(offerId: offer.id, periodKey: period, subjectHoldingId: "2222", now: t3)
            try db.writer.write { rawDB in
                try WalletRepository.reconcileRewards(offerId: offer.id, periodKey: period, now: t3, in: rawDB)
            }
            #expect(try wallet.fetchEntitlement(id: g1111.id)?.linkedParticipationId == p1111.id)
            #expect(try wallet.fetchEntitlement(id: g2222.id)?.linkedParticipationId == p2222.id)
            #expect(try wallet.fetchEntitlement(id: gUnscoped.id)?.linkedParticipationId == nil)
            #expect(try wallet.fetchEntitlement(id: gUnscoped.id)?.state == .claimable)
        }

        // 2. Card-scoped grant never binds to a cardless participation.
        do {
            let db = try DatabaseContainer(inMemory: true)
            let offers = OfferRepository(container: db)
            let wallet = WalletRepository(container: db)
            let offer = try makeOffer(offers)
            _ = try wallet.saveHolding(
                HoldingRecord(id: "1111", kind: .card, institution: "招行", name: "Card 1111", last4: "1111"),
                now: t0
            )
            let gCard = EntitlementRecord(
                originKey: "g-card-only",
                family: .voucherInstance,
                issuer: "招行",
                title: "Coffee a",
                valueDisplay: "¥10",
                credentialCode: "CARD-ONLY",
                linkedHoldingIds: ["1111"],
                linkedOfferId: offer.id,
                periodKey: period,
                rewardMetadata: RewardMetadata(rewardKind: .voucher, amountMinorUnits: 1000, amountUnit: .cny),
                state: .available,
                sourceIds: ["s1"],
                createdAt: t0,
                systemUpdatedAt: t0
            )
            _ = try wallet.grantEntitlements([gCard], now: t0)
            _ = try wallet.enableTrackingAndReminders(offerId: offer.id, periodKey: period, subjectHoldingId: nil, now: t1)
            try db.writer.write { rawDB in
                try WalletRepository.reconcileRewards(offerId: offer.id, periodKey: period, now: t1, in: rawDB)
            }
            #expect(try wallet.fetchEntitlement(id: gCard.id)?.linkedParticipationId == nil)
        }

        // 3. Single card-scoped flow across all 6 permutations of enrollment, claim, and delivery converges identically.
        let permutations = [
            [0, 1, 2], [1, 0, 2], [1, 2, 0],
            [2, 1, 0], [2, 0, 1], [0, 2, 1],
        ]
        let times = [t0, t1, t2]
        let categories: [FactCategory] = [.enrollment, .claimUnlocked, .awardDelivered]
        for order in permutations {
            let db = try DatabaseContainer(inMemory: true)
            let offers = OfferRepository(container: db)
            let sources = SourceRepository(container: db)
            let wallet = WalletRepository(container: db)
            let offer = try makeOffer(offers)
            _ = try wallet.saveHolding(
                HoldingRecord(id: "1111", kind: .card, institution: "招行", name: "Card 1111", last4: "1111"),
                now: t0
            )
            let texts = [
                "Coffee a 12月 1111卡已报名",
                "Coffee a 12月 1111卡10元券可领取",
                "Coffee a 12月 1111卡10元券已发放 SYN",
            ]
            for step in order {
                let msg = try makeSource(sources, id: "c\(step)", text: texts[step], receivedAt: times[step])
                let fact = makeFact(
                    categories[step],
                    summary: msg.rawText,
                    card: "1111",
                    amount: step == 0 ? nil : 10,
                    code: step == 2 ? "SYN" : nil,
                    reward: step == 0 ? nil : .voucher,
                    expiry: step == 1 ? "2026-12-06" : nil
                )
                _ = try sources.commitFacts([.init(fact: fact, target: offer)], source: msg, now: t3)
            }
            let part = try #require(try wallet.fetchParticipation(offerId: offer.id, periodKey: period, subjectHoldingId: "1111"))
            let entitlements = try wallet.fetchActiveEntitlements()
            let states = entitlements.map {
                "\($0.state.rawValue)@\($0.linkedParticipationId == part.id ? "part" : "-")"
            }.sorted()
            #expect(states == ["available@part", "fulfilled@part"])
        }
    }
}
