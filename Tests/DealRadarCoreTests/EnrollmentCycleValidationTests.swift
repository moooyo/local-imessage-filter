import Foundation
import Testing
@testable import DealRadarCore

@Suite("Verified enrollment cycle & period granularity validation (Decision 2A / Audit #14)")
struct EnrollmentCycleValidationTests {
    private let issuer = "招商银行"
    private let campaign = "茶饮节"
    private let now = "2026-12-15T04:00:00Z"

    private func makeOffer(
        id: String = "offer-cycle",
        cadence: String? = "每月有礼",
        deadline: String? = "2026-12-31",
        cycle: EnrollmentCycle? = nil
    ) -> OfferRecord {
        OfferRecord(
            id: id,
            issuer: issuer,
            title: campaign,
            benefit: "奖励",
            category: .taskCampaign,
            cadence: cadence,
            deadline: deadline,
            planningRules: cycle.map { OfferPlanningRules(enrollmentMode: .manual, enrollmentCycle: $0) },
            publishedAt: "2026-10-01T00:00:00Z"
        )
    }

    private func makeSource(
        _ repo: SourceRepository,
        id: String = "notice",
        text: String = "【招商银行】茶饮节您已报名本期活动。"
    ) throws -> SourceRecord {
        try repo.captureSource(
            SourceRecord(
                id: id,
                kind: .messages,
                streamKey: "test",
                receivedAt: now,
                discoverStatus: .done,
                rawText: text
            ),
            now: now
        )
    }

    private func enrollmentFact(period: String? = nil) -> FactReadItem {
        FactReadItem(
            src: "B1",
            category: .enrollment,
            polarity: .confirmed,
            issuer: issuer,
            campaignName: campaign,
            summary: "报名成功",
            period: period
        )
    }

    private func progressFact(period: String? = nil) -> FactReadItem {
        FactReadItem(
            src: "B1",
            category: .progress,
            polarity: .confirmed,
            issuer: issuer,
            campaignName: campaign,
            summary: "新增100元",
            amount: 100,
            unit: .cny,
            progressKind: .delta,
            cutoffDate: "2026-12-13",
            period: period
        )
    }

    // MARK: - Audit #14: Ambiguous Marketing Cadence Stays Pending Until Mac Verifies Rule

    @Test(
        "Ambiguous marketing cadence with undated enrollment stays pending across all period choices until Mac verifies cycle",
        arguments: ["每月", "每月有礼"]
    )
    func marketingCadenceWithoutVerifiedCycleBlocksUndatedConfirmation(cadence: String) throws {
        let choices = [
            "2026-12", "2026-12-15", "2026-W51", "2026-Q4", "2026",
            "one_time", "2026-13", "2024-01", "2027-01"
        ]
        for choice in choices {
            let db = try DatabaseContainer(inMemory: true)
            let offers = OfferRepository(container: db)
            let sources = SourceRepository(container: db)
            let wallet = WalletRepository(container: db)

            let offer = try offers.insertOffer(makeOffer(cadence: cadence, cycle: nil))
            let src = try makeSource(sources)
            let commit = try sources.commitFacts(
                [.init(fact: enrollmentFact(period: nil), unresolved: [offer])],
                source: src,
                now: now
            )
            #expect(commit.queued == 1 && commit.applied == 0)

            let pending = try #require(try sources.fetchSourcesWithPendingFacts().first?.pendingFacts.first)
            #expect(throws: WriteConflict.stale("period")) {
                try sources.confirmPendingEnrollment(
                    sourceId: src.id,
                    pending: pending,
                    offer: offer,
                    periodKey: choice,
                    now: now
                )
            }
            #expect(try wallet.fetchParticipations().isEmpty)
            #expect(try sources.fetchSourcesWithPendingFacts().first?.pendingFacts.count == 1)
        }
    }

    // MARK: - Explicit Verified Signup Cycle Enforces Granularity (Not Marketing Cadence)

    @Test("Verified enrollment cycle enforces exact granularity and ignores marketing cadence")
    func verifiedCycleEnforcesExactPeriodGranularity() throws {
        let samples: [(EnrollmentCycle, String)] = [
            (.daily, "2026-12-15"),
            (.weekly, "2026-W51"),
            (.monthly, "2026-12"),
            (.quarterly, "2026-Q4"),
            (.yearly, "2026"),
            (.oneTime, "one_time"),
        ]

        for (verifiedCycle, matchingPeriod) in samples {
            let offer = makeOffer(cadence: "每月有礼", deadline: "2026-12-31", cycle: verifiedCycle)
            #expect(CalendarPlanner.isValidReceiptPeriod(matchingPeriod, for: offer))

            for (otherCycle, otherPeriod) in samples where otherCycle != verifiedCycle {
                #expect(
                    !CalendarPlanner.isValidReceiptPeriod(otherPeriod, for: offer),
                    "Verified \(verifiedCycle.rawValue) must reject \(otherCycle.rawValue) period \(otherPeriod)"
                )
            }
            for invalid in ["2026-13", "2026-02-30", "2025-W53", "2026-w51", "2027-01", ""] {
                #expect(!CalendarPlanner.isValidReceiptPeriod(invalid, for: offer))
            }
        }
    }

    @Test("A monthly reward quota does not prove monthly enrollment")
    func monthlyQuotaIsNotAnEnrollmentCycle() throws {
        var offer = makeOffer(cadence: "每月有礼")
        offer.planningRules = .init(enrollmentMode: .manual, periodQuota: .init(count: 1, period: .monthly))
        #expect(CalendarPlanner.resolveReceiptPeriod(modelPeriod: nil, for: offer).needsCycleVerification)
        #expect(CalendarPlanner.isValidReceiptPeriod("2026-Q4", for: offer))
        offer.planningRules?.enrollmentCycle = .monthly
        #expect(!CalendarPlanner.resolveReceiptPeriod(modelPeriod: nil, for: offer).needsCycleVerification)
        #expect(!CalendarPlanner.isValidReceiptPeriod("2026-Q4", for: offer))
        #expect(CalendarPlanner.isValidReceiptPeriod("2026-12", for: offer))
    }

    @Test("CampaignScope queues mismatched explicit granularity and auto-commits matching verified cycle")
    func campaignScopeRespectsVerifiedCycle() throws {
        let db = try DatabaseContainer(inMemory: true)
        let offers = OfferRepository(container: db)
        let sources = SourceRepository(container: db)
        let wallet = WalletRepository(container: db)

        let offer = try offers.insertOffer(makeOffer(cadence: "每月有礼", cycle: .monthly))

        for wrong in ["2026-12-15", "2026-W51", "2026-Q4", "2026", "one_time"] {
            let src = try makeSource(sources, id: "bad-\(wrong)")
            let res = try sources.commitFacts(
                [.init(fact: enrollmentFact(period: wrong), target: offer)],
                source: src,
                now: now
            )
            #expect(res.queued == 1 && res.applied == 0, "Mismatched period \(wrong) must stay pending")
        }
        #expect(try wallet.fetchParticipations().isEmpty)

        let okSrc = try makeSource(sources, id: "ok-month", text: "【招商银行】茶饮节12月报名成功。")
        let okRes = try sources.commitFacts(
            [.init(fact: enrollmentFact(period: "2026-12"), target: offer)],
            source: okSrc,
            now: now
        )
        #expect(okRes.applied == 1 && okRes.queued == 0)
        #expect(try wallet.fetchParticipations().map(\.periodKey) == ["2026-12"])
    }

    @Test("Mac verifying real cycle via updateOfferFields unlocks only matching period granularity")
    func macRuleVerificationViaUpdateOfferFieldsUnlocksMatchingPeriod() throws {
        let db = try DatabaseContainer(inMemory: true)
        let offers = OfferRepository(container: db)
        let sources = SourceRepository(container: db)
        let wallet = WalletRepository(container: db)

        let offer = try offers.insertOffer(makeOffer(cadence: "每月有礼", cycle: nil))
        let src = try makeSource(sources)
        _ = try sources.commitFacts(
            [.init(fact: enrollmentFact(period: nil), target: offer)],
            source: src,
            now: now
        )
        let pending = try #require(try sources.fetchSourcesWithPendingFacts().first?.pendingFacts.first)

        // Before verification: blocked.
        #expect(throws: WriteConflict.stale("period")) {
            try sources.confirmPendingEnrollment(sourceId: src.id, pending: pending, offer: offer, periodKey: "2026-Q4", now: now)
        }

        // Mac verifies this '每月有礼' campaign actually enrolls quarterly.
        let verified = try offers.updateOfferFields(
            offerId: offer.id,
            patch: .init(planningRules: .some(OfferPlanningRules(enrollmentMode: .manual, enrollmentCycle: .quarterly))),
            basedOn: offer,
            now: now
        )

        // Monthly/yearly/day/week/one_time remain rejected; quarterly succeeds.
        for rejected in ["2026-12", "2026-12-15", "2026-W51", "2026", "one_time"] {
            #expect(throws: WriteConflict.stale("period")) {
                try sources.confirmPendingEnrollment(sourceId: src.id, pending: pending, offer: verified, periodKey: rejected, now: now)
            }
        }
        _ = try sources.confirmPendingEnrollment(sourceId: src.id, pending: pending, offer: verified, periodKey: "2026-Q4", now: now)
        #expect(try wallet.fetchParticipations().map(\.periodKey) == ["2026-Q4"])
    }

    @Test("Verified one_time signup overrides marketing cadence and resolves undated enrollment")
    func verifiedOneTimeOverridesMarketingCadence() throws {
        let db = try DatabaseContainer(inMemory: true)
        let offers = OfferRepository(container: db)
        let sources = SourceRepository(container: db)
        let wallet = WalletRepository(container: db)

        let offer = try offers.insertOffer(makeOffer(cadence: "每月有礼", deadline: "2026-12-31", cycle: .oneTime))
        let src = try makeSource(sources, id: "onetime-enroll")
        let res = try sources.commitFacts(
            [.init(fact: enrollmentFact(period: nil), target: offer)],
            source: src,
            now: now
        )
        #expect(res.applied == 1 && res.queued == 0)
        #expect(try wallet.fetchParticipations().map(\.periodKey) == ["one_time"])

        // Monthly progress under one-time enrollment remains valid, while undated progress does not default to one_time.
        let progExplicit = try makeSource(sources, id: "onetime-prog-dec", text: "【招商银行】茶饮节12月新增100元")
        let explicitRes = try sources.commitFacts(
            [.init(fact: progressFact(period: "2026-12"), target: offer)],
            source: progExplicit,
            now: now
        )
        #expect(explicitRes.applied == 1 && explicitRes.queued == 0)

        let progUndated = try makeSource(sources, id: "onetime-prog-nil", text: "【招商银行】茶饮节新增100元")
        let undatedRes = try sources.commitFacts(
            [.init(fact: progressFact(period: nil), target: offer)],
            source: progUndated,
            now: now
        )
        #expect(undatedRes.queued == 1 && undatedRes.applied == 0)
    }

    // MARK: - No Blanket Ban on Explicit Dated Periods, Ordinary Tracking, or Illegal Month Correction

    @Test("Valid explicit dated receipt periods still commit and confirm without verified cycle")
    func validExplicitDatedReceiptPeriodsAreNotBlanketBanned() throws {
        let db = try DatabaseContainer(inMemory: true)
        let offers = OfferRepository(container: db)
        let sources = SourceRepository(container: db)
        let wallet = WalletRepository(container: db)

        let a = try offers.insertOffer(makeOffer(id: "a", cadence: "每月有礼", cycle: nil))
        let b = try offers.insertOffer(makeOffer(id: "b", cadence: "每月有礼", cycle: nil))

        // Direct auto-commit with valid explicit dated receipt period.
        let directSrc = try makeSource(sources, id: "direct", text: "【招商银行】茶饮节12月报名成功。")
        let direct = try sources.commitFacts(
            [.init(fact: enrollmentFact(period: "2026-12"), target: a)],
            source: directSrc,
            now: now
        )
        #expect(direct.applied == 1 && direct.queued == 0)

        // Pending due to ambiguous offer (valid explicit period "2026-12") confirms cleanly without requiring cycle edit.
        let ambigSrc = try makeSource(sources, id: "ambig", text: "【招商银行】茶饮节12月报名成功。")
        _ = try sources.commitFacts(
            [.init(fact: enrollmentFact(period: "2026-12"), unresolved: [a, b])],
            source: ambigSrc,
            now: now
        )
        let pending = try #require(try sources.fetchSourcesWithPendingFacts().first?.pendingFacts.first)
        #expect(throws: WriteConflict.stale("period")) {
            try sources.confirmPendingEnrollment(sourceId: ambigSrc.id, pending: pending, offer: b, periodKey: "2026-11", now: now)
        }
        _ = try sources.confirmPendingEnrollment(sourceId: ambigSrc.id, pending: pending, offer: b, periodKey: "2026-12", now: now)
        #expect(try wallet.fetchParticipation(offerId: b.id, periodKey: "2026-12")?.enrollmentState == .enrolled)
    }

    @Test("Ordinary tracking works without verified cycle and anchors undated receipts to the tracked period")
    func ordinaryTrackingIsNotBlanketBanned() throws {
        let db = try DatabaseContainer(inMemory: true)
        let offers = OfferRepository(container: db)
        let sources = SourceRepository(container: db)
        let wallet = WalletRepository(container: db)

        let a = try offers.insertOffer(makeOffer(id: "a", cadence: "每月有礼", cycle: nil))
        let b = try offers.insertOffer(makeOffer(id: "b", cadence: "每月有礼", cycle: nil))
        let tracked = try wallet.enableTrackingAndReminders(offerId: a.id, periodKey: "2026-12", now: now)

        // Unambiguous offer with single matching tracked period resolves cleanly.
        let src1 = try makeSource(sources, id: "tracked-auto")
        let res1 = try sources.commitFacts(
            [.init(fact: enrollmentFact(period: nil), target: a)],
            source: src1,
            now: now
        )
        #expect(res1.applied == 1 && res1.queued == 0)
        #expect(try wallet.fetchParticipation(offerId: a.id, periodKey: "2026-12")?.enrollmentState == .enrolled)

        // Pending undated receipt can confirm onto an existing tracked participation, but not a new unverified period.
        let trackedB = try wallet.enableTrackingAndReminders(offerId: b.id, periodKey: "2026-12", now: now)
        let src2 = try makeSource(sources, id: "tracked-review")
        _ = try sources.commitFacts(
            [.init(fact: enrollmentFact(period: nil), unresolved: [a, b])],
            source: src2,
            now: now
        )
        let pending = try #require(try sources.fetchSourcesWithPendingFacts().first?.pendingFacts.first)
        #expect(throws: WriteConflict.stale("period")) {
            try sources.confirmPendingEnrollment(sourceId: src2.id, pending: pending, offer: b, periodKey: "2026-Q4", now: now)
        }
        _ = try sources.confirmPendingEnrollment(
            sourceId: src2.id,
            pending: pending,
            offer: b,
            periodKey: "2026-12",
            basedOn: trackedB,
            now: now
        )
        #expect(tracked.id != trackedB.id)
        #expect(try wallet.fetchParticipation(offerId: b.id, periodKey: "2026-12")?.enrollmentState == .enrolled)
    }

    @Test("Invalid explicit periods do not bypass unverified signup cycle guard (malformed, out of deadline, invalid one_time)")
    func invalidExplicitPeriodsDoNotBypassCycleVerification() throws {
        let invalidPeriods = ["2026-13", "2026-02-30", "2027-01", "one_time"]
        let unverifiedOffers: [OfferRecord] = [
            makeOffer(id: "offer-cadence", cadence: "每月有礼", deadline: "2026-12-31", cycle: nil),
            OfferRecord(
                id: "offer-quota",
                issuer: issuer,
                title: campaign,
                benefit: "奖励",
                category: .taskCampaign,
                cadence: nil,
                deadline: "2026-12-31",
                planningRules: .init(enrollmentMode: .manual, periodQuota: .init(count: 1, period: .monthly)),
                publishedAt: "2026-10-01T00:00:00Z"
            ),
        ]

        for template in unverifiedOffers {
            for invalid in invalidPeriods {
                if invalid == "one_time", template.cadence == nil {
                    // Explicit "one_time" without contradicting marketing cadence is valid for a quota-only offer.
                    #expect(!CalendarPlanner.resolveReceiptPeriod(modelPeriod: invalid, for: template).needsCycleVerification)
                    continue
                }
                #expect(
                    CalendarPlanner.resolveReceiptPeriod(modelPeriod: invalid, for: template).needsCycleVerification,
                    "Invalid period \(invalid) must still require cycle verification on \(template.id)"
                )

                let db = try DatabaseContainer(inMemory: true)
                let offers = OfferRepository(container: db)
                let sources = SourceRepository(container: db)
                let wallet = WalletRepository(container: db)

                let offer = try offers.insertOffer(template)
                let src = try makeSource(sources, id: "invalid-\(template.id)-\(invalid)")
                let commit = try sources.commitFacts(
                    [.init(fact: enrollmentFact(period: invalid), unresolved: [offer])],
                    source: src,
                    now: now
                )
                #expect(commit.queued == 1 && commit.applied == 0)

                let pending = try #require(try sources.fetchSourcesWithPendingFacts().first?.pendingFacts.first)
                for attempt in ["2026", "2026-12", "2026-Q4", invalid] {
                    #expect(throws: WriteConflict.stale("period")) {
                        try sources.confirmPendingEnrollment(
                            sourceId: src.id,
                            pending: pending,
                            offer: offer,
                            periodKey: attempt,
                            now: now
                        )
                    }
                }
                #expect(try wallet.fetchParticipations().isEmpty)

                // Mismatched verified cycle rolls back atomically; matching verified cycle allows legitimate correction.
                #expect(throws: WriteConflict.stale("period")) {
                    try sources.confirmPendingEnrollment(
                        sourceId: src.id,
                        pending: pending,
                        offer: offer,
                        periodKey: "2026",
                        verifiedEnrollmentCycle: .monthly,
                        now: now
                    )
                }
                #expect(try offers.fetchOffer(id: offer.id)?.planningRules?.enrollmentCycle == nil)

                _ = try sources.confirmPendingEnrollment(
                    sourceId: src.id,
                    pending: pending,
                    offer: offer,
                    periodKey: "2026-12",
                    verifiedEnrollmentCycle: .monthly,
                    now: now
                )
                #expect(try offers.fetchOffer(id: offer.id)?.planningRules?.enrollmentCycle == .monthly)
                #expect(try wallet.fetchParticipations().map(\.periodKey) == ["2026-12"])
            }
        }
    }

    @Test("Correction of illegal month requires verification on unverified marketing cadence and works once verified or tracked")
    func illegalMonthCorrectionWorksWithoutBlanketBan() throws {
        // 1. Unverified marketing cadence: illegal month "2026-13" cannot bypass verification,
        //    but can still be corrected onto an existing tracked participation or via atomic Mac verification.
        do {
            let db = try DatabaseContainer(inMemory: true)
            let offers = OfferRepository(container: db)
            let sources = SourceRepository(container: db)
            let wallet = WalletRepository(container: db)

            let offer = try offers.insertOffer(makeOffer(cadence: "每月有礼", cycle: nil))
            let tracked = try wallet.enableTrackingAndReminders(offerId: offer.id, periodKey: "2026-12", now: now)
            let src = try makeSource(sources, id: "illegal-unverified-tracked")
            let res = try sources.commitFacts(
                [.init(fact: enrollmentFact(period: "2026-13"), target: offer)],
                source: src,
                now: now
            )
            #expect(res.queued == 1)
            let pending = try #require(try sources.fetchSourcesWithPendingFacts().first?.pendingFacts.first)
            for rejected in ["2026-13", "2026", "2026-11"] {
                #expect(throws: WriteConflict.stale("period")) {
                    try sources.confirmPendingEnrollment(sourceId: src.id, pending: pending, offer: offer, periodKey: rejected, now: now)
                }
            }
            _ = try sources.confirmPendingEnrollment(
                sourceId: src.id,
                pending: pending,
                offer: offer,
                periodKey: "2026-12",
                basedOn: tracked,
                now: now
            )
            #expect(try wallet.fetchParticipation(offerId: offer.id, periodKey: "2026-12")?.enrollmentState == .enrolled)
        }

        // 2. Verified monthly cycle: illegal month "2026-13" rejects non-monthly corrections and accepts "2026-12".
        do {
            let db = try DatabaseContainer(inMemory: true)
            let offers = OfferRepository(container: db)
            let sources = SourceRepository(container: db)
            let wallet = WalletRepository(container: db)

            let offer = try offers.insertOffer(makeOffer(cadence: "每月有礼", cycle: .monthly))
            let src = try makeSource(sources, id: "illegal-verified")
            _ = try sources.commitFacts(
                [.init(fact: enrollmentFact(period: "2026-13"), target: offer)],
                source: src,
                now: now
            )
            let pending = try #require(try sources.fetchSourcesWithPendingFacts().first?.pendingFacts.first)
            for wrong in ["2026-Q4", "2026", "2026-W51", "2026-12-15", "one_time"] {
                #expect(throws: WriteConflict.stale("period")) {
                    try sources.confirmPendingEnrollment(sourceId: src.id, pending: pending, offer: offer, periodKey: wrong, now: now)
                }
            }
            _ = try sources.confirmPendingEnrollment(sourceId: src.id, pending: pending, offer: offer, periodKey: "2026-12", now: now)
            #expect(try wallet.fetchParticipations().map(\.periodKey) == ["2026-12"])
        }
    }

    // MARK: - Compound Periods (Quarterly Signup + Monthly Progress) & Sync Persistence

    @Test("Quarterly signup accepts monthly progress while rejecting coarser yearly or one_time progress")
    func compoundQuarterlySignupAllowsFinerMonthlyProgress() throws {
        let db = try DatabaseContainer(inMemory: true)
        let offers = OfferRepository(container: db)
        let sources = SourceRepository(container: db)
        let wallet = WalletRepository(container: db)

        let offer = try offers.insertOffer(makeOffer(cadence: "每月有礼", cycle: .quarterly))

        let monthlyProg = try makeSource(sources, id: "q-monthly-prog", text: "【招商银行】茶饮节12月新增100元")
        let monthlyRes = try sources.commitFacts(
            [.init(fact: progressFact(period: "2026-12"), target: offer)],
            source: monthlyProg,
            now: now
        )
        #expect(monthlyRes.applied == 1 && monthlyRes.queued == 0)
        #expect(try wallet.fetchParticipation(offerId: offer.id, periodKey: "2026-12")?.logs.count == 1)

        for tooCoarse in ["2026", "one_time"] {
            let src = try makeSource(sources, id: "q-coarse-\(tooCoarse)", text: "【招商银行】茶饮节新增100元")
            let res = try sources.commitFacts(
                [.init(fact: progressFact(period: tooCoarse), target: offer)],
                source: src,
                now: now
            )
            #expect(res.queued == 1 && res.applied == 0)
            let pending = try #require(try sources.fetchSourcesWithPendingFacts().first { $0.id == src.id }?.pendingFacts.first)
            #expect(throws: WriteConflict.stale("period")) {
                try sources.confirmPendingCampaignFact(sourceId: src.id, pending: pending, offer: offer, periodKey: tooCoarse, now: now)
            }
        }
    }

    @Test("OfferPlanningRules.enrollmentCycle survives SQLite and CloudKit codec round-trips")
    func enrollmentCyclePersistsAcrossStorageAndCodec() throws {
        let db = try DatabaseContainer(inMemory: true)
        let offers = OfferRepository(container: db)
        let saved = try offers.insertOffer(makeOffer(cycle: .quarterly))
        let fetched = try #require(try offers.fetchOffer(id: saved.id))
        #expect(fetched.planningRules?.enrollmentCycle == .quarterly)

        let encoded = CloudKitRecordCodec.encode(fetched)
        let decoded = try #require(CloudKitRecordCodec.decodeOffer(from: encoded))
        #expect(decoded.planningRules?.enrollmentCycle == .quarterly)

    }

    @Test("Atomic Mac confirmation with verifiedEnrollmentCycle rolls back on mismatch, persists rule on match, and preserves rule on undo")
    func atomicVerifiedEnrollmentCycleConfirmationAndUndo() throws {
        let db = try DatabaseContainer(inMemory: true)
        let offers = OfferRepository(container: db)
        let sources = SourceRepository(container: db)
        let wallet = WalletRepository(container: db)

        let offer = try offers.insertOffer(makeOffer(cadence: "每月有礼", cycle: nil))
        let src = try makeSource(sources, id: "atomic-cycle")
        _ = try sources.commitFacts(
            [.init(fact: enrollmentFact(period: nil), target: offer)],
            source: src,
            now: now
        )
        let pending = try #require(try sources.fetchSourcesWithPendingFacts().first?.pendingFacts.first)

        // Mismatched period with verified cycle must roll back completely without mutating offer.planningRules.
        #expect(throws: WriteConflict.stale("period")) {
            try sources.confirmPendingEnrollment(
                sourceId: src.id,
                pending: pending,
                offer: offer,
                periodKey: "2026-12",
                verifiedEnrollmentCycle: .quarterly,
                now: now
            )
        }
        let unchangedOffer = try #require(try offers.fetchOffer(id: offer.id))
        #expect(unchangedOffer.planningRules?.enrollmentCycle == nil)
        #expect(unchangedOffer.userFieldTimestamps["planning_json"] == nil)
        #expect(try wallet.fetchParticipations().isEmpty)

        // Matching period with verified cycle persists both planning_json and participation atomically.
        let undo = try sources.confirmPendingEnrollment(
            sourceId: src.id,
            pending: pending,
            offer: offer,
            periodKey: "2026-Q4",
            verifiedEnrollmentCycle: .quarterly,
            now: now
        )
        let verifiedOffer = try #require(try offers.fetchOffer(id: offer.id))
        #expect(verifiedOffer.planningRules?.enrollmentCycle == .quarterly)
        #expect(verifiedOffer.userFieldTimestamps["planning_json"] != nil)
        #expect(verifiedOffer.syncDirty)
        #expect(try wallet.fetchParticipations().map(\.periodKey) == ["2026-Q4"])

        // Undoing the enrollment reopens only the receipt while keeping the verified rule on the offer.
        try sources.undoPendingEnrollment(undo, now: "2026-12-15T05:00:00Z")
        let afterUndo = try #require(try offers.fetchOffer(id: offer.id))
        #expect(afterUndo.planningRules?.enrollmentCycle == .quarterly)
        #expect(try sources.fetchSourcesWithPendingFacts().first?.pendingFacts.count == 1)

        // Stale snapshot of offer (before planning_json changed) cannot be confirmed again.
        let reopened = try #require(try sources.fetchSourcesWithPendingFacts().first?.pendingFacts.first)
        #expect(throws: WriteConflict.stale("receipt")) {
            try sources.confirmPendingEnrollment(
                sourceId: src.id,
                pending: reopened,
                offer: offer,
                periodKey: "2026-Q4",
                now: "2026-12-15T06:00:00Z"
            )
        }
    }

    @Test("Explicit enrollmentCycle overrides periodQuota granularity for compound campaigns")
    func explicitEnrollmentCycleOverridesPeriodQuota() throws {
        // Quarterly signup with monthly reward quota: enrollment requires YYYY-Q#, progress allows YYYY-MM.
        let compound = OfferRecord(
            id: "offer-compound",
            issuer: issuer,
            title: campaign,
            benefit: "奖励",
            category: .taskCampaign,
            cadence: "每月有礼",
            deadline: "2026-12-31",
            planningRules: OfferPlanningRules(
                enrollmentMode: .manual,
                enrollmentCycle: .quarterly,
                periodQuota: PeriodQuota(count: 1, period: .monthly)
            ),
            publishedAt: "2026-10-01T00:00:00Z"
        )
        #expect(compound.planningRules?.enrollmentCycle == .quarterly)
        #expect(CalendarPlanner.isValidReceiptPeriod("2026-Q4", for: compound, category: .enrollment))
        #expect(!CalendarPlanner.isValidReceiptPeriod("2026-12", for: compound, category: .enrollment))
        #expect(CalendarPlanner.isValidReceiptPeriod("2026-12", for: compound, category: .progress))
        #expect(!CalendarPlanner.isValidReceiptPeriod("2026", for: compound, category: .progress))
    }
}
