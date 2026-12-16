import Foundation
import Testing
@testable import DealRadarCore

@Suite("Campaign tracking lifecycle (#10) and automatic-tracking undo (#16)")
struct TrackingConvergenceAndUndoTests {
    private let t0 = "2026-12-10T08:00:00.000Z"
    private let t1 = "2026-12-10T08:30:00.000Z"
    private let t2 = "2026-12-10T09:00:00.000Z"
    private let t3 = "2026-12-10T09:05:00.000Z"
    private let t4 = "2026-12-10T09:10:00.000Z"
    private let t5 = "2026-12-10T09:15:00.000Z"
    private let t6 = "2026-12-10T09:20:00.000Z"

    private struct LocalHost {
        let container: DatabaseContainer
        let offers: OfferRepository
        let wallet: WalletRepository
        let sources: SourceRepository

        init() throws {
            let db = try DatabaseContainer(inMemory: true)
            container = db
            offers = OfferRepository(container: db)
            wallet = WalletRepository(container: db)
            sources = SourceRepository(container: db)
        }
    }

    private func makeOffer(_ id: String = "offer-track") -> OfferRecord {
        OfferRecord(
            id: id,
            issuer: "SyntheticBank",
            title: "Monthly Spend Challenge",
            benefit: "50 CNY rebate",
            category: .taskCampaign,
            cadence: "monthly",
            deadline: "2027-03-31",
            planningRules: OfferPlanningRules(
                enrollmentMode: .manual,
                enrollmentDeadline: "2027-01-20"
            ),
            publishedAt: t0,
            createdAt: t0
        )
    }

    // MARK: - #10: Stop vs Later Explicit Join & Same-Tick Local Rejoin

    @Test("#10: Explicit rejoin resumes campaign and only chosen period while stopped periods remain inactive")
    func stopThenExplicitRejoinResumesOnlyChosenPeriod() throws {
        let mac = try LocalHost()

        let offer = try mac.offers.insertOffer(makeOffer("offer-10-rejoin"))
        _ = try mac.wallet.enableTrackingAndReminders(
            offerId: offer.id, periodKey: "2026-12", reminderLevel: .normal, now: t0
        )
        _ = try mac.wallet.enableTrackingAndReminders(
            offerId: offer.id, periodKey: "2026-11", reminderLevel: .normal, now: t1
        )
        try mac.wallet.stopTracking(offerId: offer.id, now: t2)
        _ = try mac.wallet.enableTrackingAndReminders(
            offerId: offer.id, periodKey: "2027-01", reminderLevel: .normal, now: t3
        )

        let resumedOffer = try #require(try mac.offers.fetchOffer(id: offer.id))
        let pNov = try #require(try mac.wallet.fetchParticipation(offerId: offer.id, periodKey: "2026-11"))
        let pDec = try #require(try mac.wallet.fetchParticipation(offerId: offer.id, periodKey: "2026-12"))
        let pJan = try #require(try mac.wallet.fetchParticipation(offerId: offer.id, periodKey: "2027-01"))

        #expect(!CalendarPlanner.isCampaignExplicitlyStopped(resumedOffer))
        #expect(resumedOffer.trackedAt == t3)

        // Only the chosen post-stop period (2027-01) is active; earlier periods remain stopped.
        #expect(!pNov.trackingEnabled && pNov.reminderLevel == .off)
        #expect(!pDec.trackingEnabled && pDec.reminderLevel == .off)
        #expect(pJan.trackingEnabled && pJan.reminderLevel == .normal)

        // Normal operations on 2027-01 succeed; earlier stopped periods stay inactive.
        let enrolled = try mac.wallet.confirmEnrollment(
            offerId: offer.id, periodKey: "2027-01", state: .enrolled, now: t5
        )
        #expect(enrolled.enrollmentState == .enrolled)
        let muted = try mac.wallet.setReminderLevel(
            offerId: offer.id, periodKey: "2027-01", level: .off, now: t5
        )
        #expect(muted.reminderLevel == .off)
        let snap = ProgressSnapshot(
            label: "Spent 100",
            value: ScaledQuantity(minorUnits: 10_000, unit: .cny),
            progressKind: .total,
            cutoffDate: CivilDate(year: 2027, month: 1, day: 5),
            origin: .manualMac,
            createdAt: t5
        )
        let progressed = try mac.wallet.recordManualProgress(snap, basedOn: muted, now: t5)
        #expect(progressed.logs.count == 1)

        #expect(throws: WriteConflict.inactive) {
            try mac.wallet.setReminderLevel(offerId: offer.id, periodKey: "2026-12", level: .normal, now: t5)
        }
        #expect(throws: WriteConflict.inactive) {
            try mac.wallet.confirmEnrollment(offerId: offer.id, periodKey: "2026-11", state: .enrolled, now: t5)
        }

        // Sequential local stop then rejoin in the same clock tick remains strictly ordered (rejoin wins).
        let local = try LocalHost()
        let seqOffer = try local.offers.insertOffer(makeOffer("offer-seq-same-tick"))
        _ = try local.wallet.enableTrackingAndReminders(offerId: seqOffer.id, periodKey: "2026-12", now: t0)
        try local.wallet.stopTracking(offerId: seqOffer.id, now: t2)
        let rejoined = try local.wallet.enableTrackingAndReminders(
            offerId: seqOffer.id, periodKey: "2027-01", reminderLevel: .normal, now: t2
        )
        let afterRejoin = try #require(try local.offers.fetchOffer(id: seqOffer.id))
        #expect(!CalendarPlanner.isCampaignExplicitlyStopped(afterRejoin))
        #expect(afterRejoin.trackedAt != nil)
        #expect(rejoined.trackingEnabled && rejoined.reminderLevel == .normal)
    }

    @Test("#10: Late automatic tracking never overrides explicit stop, while post-rejoin automatic tracking stays active")
    func automaticTrackingRespectsStopAndPostRejoinEpoch() throws {
        let mac = try LocalHost()

        let offer = try mac.offers.insertOffer(makeOffer("offer-auto-vs-stop"))
        _ = try mac.wallet.enableTrackingAndReminders(offerId: offer.id, periodKey: "2026-12", now: t0)

        // Stop at t2; an official enrollment receipt arrives at t3 > t2.
        try mac.wallet.stopTracking(offerId: offer.id, now: t2)
        let srcPostStop = SourceRecord(
            id: "src-post-stop-auto", kind: .messages, streamKey: "sms:synthetic", upstreamId: "u-off-1",
            senderId: "95500", receivedAt: t3, sourceTimezone: "Asia/Shanghai",
            discoverStatus: .done, factStatus: .pending,
            rawText: "Monthly Spend Challenge 2027-01 enrollment confirmed",
            blocks: [SourceBlock(id: "B1", author: "95500", text: "Monthly Spend Challenge 2027-01 enrollment confirmed")],
            createdAt: t3, updatedAt: t3
        )
        try mac.sources.captureSource(srcPostStop, now: t3)
        let factJan = FactReadItem(
            src: "B1", category: .enrollment, polarity: .confirmed,
            issuer: "SyntheticBank", campaignName: "Monthly Spend Challenge",
            summary: "Enrolled 2027-01", period: "2027-01"
        )
        _ = try mac.sources.commitFacts(
            [.init(fact: factJan, target: try #require(try mac.offers.fetchOffer(id: offer.id)))],
            source: srcPostStop, now: t3
        )

        let stoppedOffer = try #require(try mac.offers.fetchOffer(id: offer.id))
        let pJanStopped = try #require(try mac.wallet.fetchParticipation(offerId: offer.id, periodKey: "2027-01"))
        #expect(CalendarPlanner.isCampaignExplicitlyStopped(stoppedOffer))
        #expect(stoppedOffer.trackedAt == nil)
        #expect(pJanStopped.enrollmentState == .enrolled)
        #expect(!pJanStopped.trackingEnabled)

        // Now explicitly rejoin 2027-02 at t5, and a subsequent official receipt for 2027-03 arrives at t6 > t5.
        _ = try mac.wallet.enableTrackingAndReminders(offerId: offer.id, periodKey: "2027-02", reminderLevel: .normal, now: t5)
        let srcPostRejoin = SourceRecord(
            id: "src-post-rejoin", kind: .messages, streamKey: "sms:synthetic", upstreamId: "u-post-1",
            senderId: "95500", receivedAt: t6, sourceTimezone: "Asia/Shanghai",
            discoverStatus: .done, factStatus: .pending,
            rawText: "Monthly Spend Challenge 2027-03 enrollment confirmed",
            blocks: [SourceBlock(id: "B1", author: "95500", text: "Monthly Spend Challenge 2027-03 enrollment confirmed")],
            createdAt: t6, updatedAt: t6
        )
        try mac.sources.captureSource(srcPostRejoin, now: t6)
        let factMar = FactReadItem(
            src: "B1", category: .enrollment, polarity: .confirmed,
            issuer: "SyntheticBank", campaignName: "Monthly Spend Challenge",
            summary: "Enrolled 2027-03", period: "2027-03"
        )
        _ = try mac.sources.commitFacts(
            [.init(fact: factMar, target: try #require(try mac.offers.fetchOffer(id: offer.id)))],
            source: srcPostRejoin, now: t6
        )

        let o = try #require(try mac.offers.fetchOffer(id: offer.id))
        let pDec = try #require(try mac.wallet.fetchParticipation(offerId: offer.id, periodKey: "2026-12"))
        let pJan = try #require(try mac.wallet.fetchParticipation(offerId: offer.id, periodKey: "2027-01"))
        let pFeb = try #require(try mac.wallet.fetchParticipation(offerId: offer.id, periodKey: "2027-02"))
        let pMar = try #require(try mac.wallet.fetchParticipation(offerId: offer.id, periodKey: "2027-03"))
        #expect(!CalendarPlanner.isCampaignExplicitlyStopped(o))
        #expect(o.trackedAt == t5)
        #expect(!pDec.trackingEnabled)
        #expect(!pJan.trackingEnabled)
        #expect(pFeb.trackingEnabled && pFeb.reminderLevel == .normal)
        #expect(pMar.trackingEnabled && pMar.enrollmentState == .enrolled)
    }

    // MARK: - #16: Undo Pending Enrollment Restores Untracked State

    @Test("#16: Undoing automatic enrollment tracking restores untracked state (not stopped) and allows re-confirmation")
    func undoPendingEnrollmentRestoresUntrackedAndAllowsReconfirmAndFutureReceipts() throws {
        let mac = try LocalHost()

        let offer = try mac.offers.insertOffer(makeOffer("offer-16-undo"))

        // Ambiguous enrollment SMS without explicit period -> queued for Mac review.
        let src1 = SourceRecord(
            id: "src-ambig-16", kind: .messages, streamKey: "sms:synthetic", upstreamId: "msg-16-1",
            senderId: "95500", receivedAt: t1, sourceTimezone: "Asia/Shanghai",
            discoverStatus: .done, factStatus: .pending,
            rawText: "Monthly Spend Challenge enrollment confirmed",
            blocks: [SourceBlock(id: "B1", author: "95500", text: "Monthly Spend Challenge enrollment confirmed")],
            createdAt: t1, updatedAt: t1
        )
        try mac.sources.captureSource(src1, now: t1)
        let ambigFact = FactReadItem(
            src: "B1", category: .enrollment, polarity: .confirmed,
            issuer: "SyntheticBank", campaignName: "Monthly Spend Challenge",
            summary: "Enrolled in Monthly Spend Challenge"
        )
        let savedOffer = try #require(try mac.offers.fetchOffer(id: offer.id))
        let queued = try mac.sources.commitFacts([.init(fact: ambigFact, target: savedOffer)], source: src1, now: t1)
        #expect(queued.queued == 1)
        let pending = try #require(try mac.sources.fetchSourcesWithPendingFacts().first?.pendingFacts.first)

        // Confirm on 2026-12 -> auto-tracks.
        let undo1 = try mac.sources.confirmPendingEnrollment(
            sourceId: src1.id, pending: pending, offer: savedOffer, periodKey: "2026-12", now: t1
        )
        let confirmedOffer = try #require(try mac.offers.fetchOffer(id: offer.id))
        let confirmedPart = try #require(try mac.wallet.fetchParticipation(offerId: offer.id, periodKey: "2026-12"))
        #expect(confirmedOffer.trackedAt != nil && confirmedPart.trackingEnabled)

        // Undo -> removes source attribution and reverts tracking without explicit stop.
        try mac.sources.undoPendingEnrollment(undo1, now: t2)
        let afterUndoOffer = try #require(try mac.offers.fetchOffer(id: offer.id))
        let afterUndoPart = try #require(try mac.wallet.fetchParticipation(offerId: offer.id, periodKey: "2026-12"))
        #expect(afterUndoOffer.trackedAt == nil)
        #expect(!CalendarPlanner.isCampaignExplicitlyStopped(afterUndoOffer))
        #expect(afterUndoOffer.userFieldTimestamps["tracked_at"] == nil)
        #expect(afterUndoPart.sourceIds.isEmpty)
        #expect(!afterUndoPart.trackingEnabled)
        #expect(afterUndoPart.enrollmentState == .notEnrolled)
        #expect(afterUndoPart.userFieldTimestamps["tracking_enabled"] == nil)

        // Re-confirm on the SAME period (2026-12) -> auto-tracks again!
        let restored1 = try #require(try mac.sources.fetchSourcesWithPendingFacts().first?.pendingFacts.first)
        let backDec = try mac.wallet.fetchParticipation(offerId: offer.id, periodKey: "2026-12")
        let undo2 = try mac.sources.confirmPendingEnrollment(
            sourceId: src1.id,
            pending: restored1,
            offer: try #require(try mac.offers.fetchOffer(id: offer.id)),
            periodKey: "2026-12",
            basedOn: backDec,
            now: t3
        )
        let reconfirmedOffer = try #require(try mac.offers.fetchOffer(id: offer.id))
        let reconfirmedDec = try #require(try mac.wallet.fetchParticipation(offerId: offer.id, periodKey: "2026-12"))
        #expect(reconfirmedOffer.trackedAt != nil && !CalendarPlanner.isCampaignExplicitlyStopped(reconfirmedOffer))
        #expect(reconfirmedDec.trackingEnabled && reconfirmedDec.enrollmentState == .enrolled)
        #expect(reconfirmedDec.sourceIds == [src1.id])

        // Undo again, then re-confirm on a DIFFERENT period (2027-01) -> auto-tracks 2027-01!
        try mac.sources.undoPendingEnrollment(undo2, now: t4)
        let restored2 = try #require(try mac.sources.fetchSourcesWithPendingFacts().first?.pendingFacts.first)
        _ = try mac.sources.confirmPendingEnrollment(
            sourceId: src1.id,
            pending: restored2,
            offer: try #require(try mac.offers.fetchOffer(id: offer.id)),
            periodKey: "2027-01",
            now: t5
        )
        let pJan = try #require(try mac.wallet.fetchParticipation(offerId: offer.id, periodKey: "2027-01"))
        #expect(pJan.trackingEnabled && pJan.enrollmentState == .enrolled)
        #expect(try #require(try mac.offers.fetchOffer(id: offer.id)).trackedAt != nil)

        // New unambiguous official receipt for 2027-02 also auto-tracks cleanly.
        let src2 = SourceRecord(
            id: "src-clear-16", kind: .messages, streamKey: "sms:synthetic", upstreamId: "msg-16-2",
            senderId: "95500", receivedAt: t6, sourceTimezone: "Asia/Shanghai",
            discoverStatus: .done, factStatus: .pending,
            rawText: "Monthly Spend Challenge 2027-02 enrollment confirmed",
            blocks: [SourceBlock(id: "B1", author: "95500", text: "Monthly Spend Challenge 2027-02 enrollment confirmed")],
            createdAt: t6, updatedAt: t6
        )
        try mac.sources.captureSource(src2, now: t6)
        let clearFact = FactReadItem(
            src: "B1", category: .enrollment, polarity: .confirmed,
            issuer: "SyntheticBank", campaignName: "Monthly Spend Challenge",
            summary: "Enrolled 2027-02", period: "2027-02"
        )
        _ = try mac.sources.commitFacts(
            [.init(fact: clearFact, target: try #require(try mac.offers.fetchOffer(id: offer.id)))],
            source: src2, now: t6
        )
        let pFeb = try #require(try mac.wallet.fetchParticipation(offerId: offer.id, periodKey: "2027-02"))
        #expect(pFeb.enrollmentState == .enrolled && pFeb.trackingEnabled)

        // Manual confirmEnrollment on 2026-12 succeeds (never poisoned as inactive/stopped).
        let enrolledDec = try mac.wallet.confirmEnrollment(
            offerId: offer.id, periodKey: "2026-12", state: .enrolled, now: t6
        )
        #expect(enrolledDec.enrollmentState == .enrolled && enrolledDec.trackingEnabled)
    }

    @Test("#16: Undo preserves explicit stop and manual OfferRepository merge compatibility")
    func undoPreservesExplicitStopAndManualOfferMerge() throws {
        // 1) Confirm + undo on a truly stopped offer preserves explicit stop.
        let r1 = try LocalHost()
        let stoppedOffer = try r1.offers.insertOffer(makeOffer("offer-stopped-undo"))
        _ = try r1.wallet.enableTrackingAndReminders(offerId: stoppedOffer.id, periodKey: "2026-11", now: t0)
        try r1.wallet.stopTracking(offerId: stoppedOffer.id, now: t1)
        let src = SourceRecord(
            id: "src-stop-1", kind: .messages, streamKey: "sms:synthetic", upstreamId: "msg-stop-1",
            senderId: "95500", receivedAt: t2, sourceTimezone: "Asia/Shanghai",
            discoverStatus: .done, factStatus: .pending,
            rawText: "Monthly Spend Challenge enrollment confirmed",
            blocks: [SourceBlock(id: "B1", author: "95500", text: "Monthly Spend Challenge enrollment confirmed")],
            createdAt: t2, updatedAt: t2
        )
        try r1.sources.captureSource(src, now: t2)
        let fact = FactReadItem(
            src: "B1", category: .enrollment, polarity: .confirmed,
            issuer: "SyntheticBank", campaignName: "Monthly Spend Challenge",
            summary: "Enrolled"
        )
        let currentStopped = try #require(try r1.offers.fetchOffer(id: stoppedOffer.id))
        _ = try r1.sources.commitFacts([.init(fact: fact, target: currentStopped)], source: src, now: t2)
        let pendingStopped = try #require(try r1.sources.fetchSourcesWithPendingFacts().first?.pendingFacts.first)
        let undoStopped = try r1.sources.confirmPendingEnrollment(
            sourceId: src.id, pending: pendingStopped, offer: currentStopped, periodKey: "2026-12", now: t2
        )
        let partWhileStopped = try #require(try r1.wallet.fetchParticipation(offerId: stoppedOffer.id, periodKey: "2026-12"))
        #expect(!partWhileStopped.trackingEnabled && partWhileStopped.enrollmentState == .enrolled)
        try r1.sources.undoPendingEnrollment(undoStopped, now: t3)
        let stillStopped = try #require(try r1.offers.fetchOffer(id: stoppedOffer.id))
        #expect(CalendarPlanner.isCampaignExplicitlyStopped(stillStopped))
        #expect(stillStopped.trackedAt == nil)

        // 2) Manual OfferRepository.mergeOffers treats an undone offer as untracked (no bogus tracked_at conflict).
        let mergeHost = try LocalHost()
        let undoneOffer = try mergeHost.offers.insertOffer(makeOffer("offer-merge-undone"))
        let activeOffer = try mergeHost.offers.insertOffer(makeOffer("offer-merge-active"))
        _ = try mergeHost.wallet.enableTrackingAndReminders(offerId: activeOffer.id, periodKey: "2026-12", now: t0)
        let src3 = SourceRecord(
            id: "src-merge-undo", kind: .messages, streamKey: "sms:synthetic", upstreamId: "msg-mu",
            senderId: "95500", receivedAt: t1, sourceTimezone: "Asia/Shanghai",
            discoverStatus: .done, factStatus: .pending,
            rawText: "Monthly Spend Challenge enrollment confirmed",
            blocks: [SourceBlock(id: "B1", author: "95500", text: "Monthly Spend Challenge enrollment confirmed")],
            createdAt: t1, updatedAt: t1
        )
        try mergeHost.sources.captureSource(src3, now: t1)
        _ = try mergeHost.sources.commitFacts(
            [.init(fact: fact, target: try #require(try mergeHost.offers.fetchOffer(id: undoneOffer.id)))],
            source: src3, now: t1
        )
        let pending3 = try #require(try mergeHost.sources.fetchSourcesWithPendingFacts().first?.pendingFacts.first)
        let undo3 = try mergeHost.sources.confirmPendingEnrollment(
            sourceId: src3.id,
            pending: pending3,
            offer: try #require(try mergeHost.offers.fetchOffer(id: undoneOffer.id)),
            periodKey: "2026-12",
            now: t1
        )
        try mergeHost.sources.undoPendingEnrollment(undo3, now: t2)

        let merged = try mergeHost.offers.mergeOffers(sourceOfferId: activeOffer.id, into: undoneOffer.id, now: t3)
        #expect(!CalendarPlanner.isCampaignExplicitlyStopped(merged))
        #expect(merged.trackedAt != nil)
    }

    // MARK: - Review #16-#19: Resume Boundary, Merge/Split Tracking Intent, Post-Fire Personal Reminder

    @Test("Adding a later period preserves campaign resume boundary and post-resume reminders")
    func laterExplicitPeriodJoinPreservesResumeBoundaryAndReminders() throws {
        let mac = try LocalHost()
        let offer = try mac.offers.insertOffer(makeOffer("offer-rev16"))

        _ = try mac.wallet.enableTrackingAndReminders(offerId: offer.id, periodKey: "2026-03", now: "2026-03-05T10:00:00Z")
        try mac.wallet.stopTracking(offerId: offer.id, now: "2026-03-10T10:00:00Z")
        _ = try mac.wallet.enableTrackingAndReminders(offerId: offer.id, periodKey: "2026-04", reminderLevel: .normal, now: "2026-04-01T10:00:00Z")

        var pMay = try mac.wallet.confirmEnrollment(offerId: offer.id, periodKey: "2026-05", state: .enrolled, now: "2026-05-02T10:00:00Z")
        pMay = try mac.wallet.setReminderLevel(offerId: offer.id, periodKey: "2026-05", level: .normal, now: "2026-05-02T10:01:00Z")
        _ = try mac.wallet.savePersonalReminder(
            PersonalReminderTime(id: "pr-may", fireAt: "2026-05-20T09:00:00+08:00", timeZone: "Asia/Shanghai", enabled: true, label: "May check"),
            basedOn: pMay,
            now: "2026-05-02T10:02:00Z"
        )

        // Appending June must not move the April resume boundary forward.
        _ = try mac.wallet.enableTrackingAndReminders(offerId: offer.id, periodKey: "2026-06", now: "2026-05-03T10:00:00Z")
        let afterJune = try #require(try mac.offers.fetchOffer(id: offer.id))
        #expect(afterJune.effectiveTrackingJoinedAt == "2026-04-01T10:00:00Z")

        let pMar = try #require(try mac.wallet.fetchParticipation(offerId: offer.id, periodKey: "2026-03"))
        let pMayAfter = try #require(try mac.wallet.fetchParticipation(offerId: offer.id, periodKey: "2026-05"))
        let pJunAfter = try #require(try mac.wallet.fetchParticipation(offerId: offer.id, periodKey: "2026-06"))
        let prAfter = try #require(pMayAfter.personalReminders.first(where: { $0.id == "pr-may" }))
        #expect(!pMar.trackingEnabled)
        #expect(pMayAfter.trackingEnabled && pMayAfter.reminderLevel == .normal)
        #expect(prAfter.isActive && prAfter.deletedAt == nil)
        #expect(pJunAfter.trackingEnabled && pJunAfter.userFieldTimestamps["explicit_join"] == "2026-05-03T10:00:00Z")
    }

    @Test("Manual merge preserves migrated active periods over historic target stop and cleans up reminders on stop choice")
    func mergeOffersReconcilesActiveMigrationAndStopCleanup() throws {
        // 1) Both active; target A had a historic stop newer than absorbed B's join.
        let r1 = try LocalHost()
        let offerA = try r1.offers.insertOffer(makeOffer("offer-rev17-A"))
        let offerB = try r1.offers.insertOffer(makeOffer("offer-rev17-B"))
        _ = try r1.wallet.enableTrackingAndReminders(offerId: offerA.id, periodKey: "2026-03", now: "2026-03-01T10:00:00Z")
        try r1.wallet.stopTracking(offerId: offerA.id, now: "2026-03-10T10:00:00Z")
        _ = try r1.wallet.enableTrackingAndReminders(offerId: offerA.id, periodKey: "2026-04", reminderLevel: .normal, now: "2026-04-01T10:00:00Z")

        var pB = try r1.wallet.enableTrackingAndReminders(offerId: offerB.id, periodKey: "2026-05", reminderLevel: .normal, now: "2026-03-05T10:00:00Z")
        _ = try r1.wallet.savePersonalReminder(
            PersonalReminderTime(id: "pr-b-may", fireAt: "2026-05-15T09:00:00+08:00", timeZone: "Asia/Shanghai", enabled: true),
            basedOn: pB,
            now: "2026-03-05T10:05:00Z"
        )

        let mergedA = try r1.offers.mergeOffers(sourceOfferId: offerB.id, into: offerA.id, now: "2026-04-05T10:00:00Z")
        let movedMay = try #require(try r1.wallet.fetchParticipation(offerId: offerA.id, periodKey: "2026-05"))
        let prB = try #require(movedMay.personalReminders.first(where: { $0.id == "pr-b-may" }))
        #expect(!CalendarPlanner.isCampaignExplicitlyStopped(mergedA))
        #expect(movedMay.trackingEnabled && movedMay.reminderLevel == .normal)
        #expect(prB.isActive && prB.deletedAt == nil)

        // 2) Choosing stopped target clears migrated personal reminders and stamps tracking clocks via the unified rule.
        let r2 = try LocalHost()
        let stoppedA = try r2.offers.insertOffer(makeOffer("offer-rev17-stop-A"))
        let activeB = try r2.offers.insertOffer(makeOffer("offer-rev17-stop-B"))
        _ = try r2.wallet.enableTrackingAndReminders(offerId: stoppedA.id, periodKey: "2026-04", now: "2026-04-01T10:00:00Z")
        try r2.wallet.stopTracking(offerId: stoppedA.id, now: "2026-04-02T10:00:00Z")
        pB = try r2.wallet.enableTrackingAndReminders(offerId: activeB.id, periodKey: "2026-05", reminderLevel: .normal, now: "2026-04-03T10:00:00Z")
        _ = try r2.wallet.savePersonalReminder(
            PersonalReminderTime(id: "pr-b-stop", fireAt: "2026-05-15T09:00:00+08:00", timeZone: "Asia/Shanghai", enabled: true),
            basedOn: pB,
            now: "2026-04-03T10:05:00Z"
        )

        let mergedStop = try r2.offers.mergeOffers(
            sourceOfferId: activeB.id,
            into: stoppedA.id,
            resolution: OfferMergeResolution(fieldChoices: ["tracked_at": .keepTarget]),
            now: "2026-04-04T10:00:00Z"
        )
        let movedStopped = try #require(try r2.wallet.fetchParticipation(offerId: stoppedA.id, periodKey: "2026-05"))
        let prStopped = try #require(movedStopped.personalReminders.first(where: { $0.id == "pr-b-stop" }))
        #expect(CalendarPlanner.isCampaignExplicitlyStopped(mergedStop))
        #expect(!movedStopped.trackingEnabled && movedStopped.reminderLevel == .off)
        #expect(!prStopped.isActive && prStopped.deletedAt == "2026-04-04T10:00:00Z")
        #expect(movedStopped.userFieldTimestamps["tracking_enabled"] == "2026-04-04T10:00:00Z")
    }

    @Test("Splitting out an auto-tracked enrollment migrates auto tracking without explicit lock and clears orphan")
    func splitEvidenceSeparatesAutoTrackingFromExplicitDecisions() throws {
        let host = try LocalHost()
        let baseOffer = OfferRecord(
            id: "offer-rev18",
            issuer: "CMB",
            title: "Merged Promo",
            benefit: "50 CNY rebate",
            category: .taskCampaign,
            evidence: [
                OfferEvidence(sourceId: "src-18-a", kind: .official, note: "CMB promo", observedAt: t0),
                OfferEvidence(sourceId: "src-18-b", kind: .official, note: "BOC promo", observedAt: t1),
            ],
            sourceIds: ["src-18-a", "src-18-b"],
            publishedAt: t0,
            createdAt: t0
        )
        _ = try host.offers.insertOffer(baseOffer)
        let srcB = SourceRecord(
            id: "src-18-b", kind: .messages, streamKey: "sms:synthetic", upstreamId: "u-18-b",
            senderId: "95566", receivedAt: t1, sourceTimezone: "Asia/Shanghai",
            discoverStatus: .done, factStatus: .pending,
            rawText: "Merged Promo 2026-12 enrollment confirmed",
            blocks: [SourceBlock(id: "B1", author: "95566", text: "Merged Promo 2026-12 enrollment confirmed")],
            createdAt: t1, updatedAt: t1
        )
        try host.sources.captureSource(srcB, now: t1)
        let enrollFact = FactReadItem(
            src: "B1", category: .enrollment, polarity: .confirmed,
            issuer: "BOC", campaignName: "Merged Promo", summary: "Enrolled 2026-12", period: "2026-12"
        )
        _ = try host.sources.commitFacts(
            [.init(fact: enrollFact, target: try #require(try host.offers.fetchOffer(id: baseOffer.id)))],
            source: srcB,
            now: t1
        )
        let preSplit = try #require(try host.offers.fetchOffer(id: baseOffer.id))
        #expect(preSplit.trackedAt != nil && preSplit.userFieldTimestamps["tracked_at"] == nil)

        let (remaining, splitOff) = try host.offers.splitEvidence(
            from: baseOffer.id,
            sourceIds: ["src-18-b"],
            newTitle: "BOC Promo",
            now: t2
        )
        #expect(remaining.trackedAt == nil)
        #expect(remaining.userFieldTimestamps["tracked_at"] == nil)
        #expect(!CalendarPlanner.isCampaignExplicitlyStopped(remaining))
        #expect(splitOff.trackedAt != nil)
        #expect(splitOff.userFieldTimestamps["auto_tracked_at"] != nil)
        #expect(splitOff.userFieldTimestamps["tracked_at"] == nil)
    }

    @Test("Personal reminder can be acted on and undone after firing until its actual target deadline")
    func personalReminderActionAndUndoAllowedAfterFireUntilDeadline() throws {
        let host = try LocalHost()
        let offer = try host.offers.insertOffer(OfferRecord(
            id: "offer-rev19",
            issuer: "CMB",
            title: "April Enrollment",
            benefit: "50 CNY rebate",
            category: .taskCampaign,
            deadline: "2026-04-30",
            planningRules: OfferPlanningRules(enrollmentMode: .manual, enrollmentDeadline: "2026-04-20"),
            publishedAt: "2026-04-01T00:00:00Z",
            createdAt: "2026-04-01T00:00:00Z"
        ))
        var part = try host.wallet.enableTrackingAndReminders(offerId: offer.id, periodKey: "2026-04", now: "2026-04-01T08:00:00Z")
        part = try host.wallet.savePersonalReminder(
            PersonalReminderTime(id: "pr-enroll", fireAt: "2026-04-10T09:00:00+08:00", timeZone: "Asia/Shanghai", enabled: true, label: "Enroll"),
            basedOn: part,
            now: "2026-04-01T08:05:00Z"
        )
        part = try host.wallet.savePersonalReminder(
            PersonalReminderTime(id: "pr-memo", fireAt: "2026-04-10T08:30:00+08:00", timeZone: "Asia/Shanghai", enabled: true, label: "Spend check", target: .independentMemo),
            basedOn: part,
            now: "2026-04-01T08:06:00Z"
        )

        let shanghai = TimeZone(identifier: "Asia/Shanghai")!
        let beforeFirePlanned = CalendarPlanner.planReminders(
            offers: [offer], participations: [part], entitlements: [],
            profile: UserProfileRecord(),
            now: try #require(ISO8601Timestamp.date(from: "2026-04-10T08:00:00+08:00")),
            localTimeZone: shanghai
        )
        #expect(beforeFirePlanned.count == 2)
        let afterFirePlanned = CalendarPlanner.planReminders(
            offers: [offer], participations: [part], entitlements: [],
            profile: UserProfileRecord(),
            now: try #require(ISO8601Timestamp.date(from: "2026-04-10T09:05:00+08:00")),
            localTimeZone: shanghai
        )
        #expect(afterFirePlanned.isEmpty)

        let enrollPR = OccurrenceIdentity(participationID: part.id, offerID: offer.id, periodKey: "2026-04", kind: .personalReminder, slotKey: "pr-enroll")
        let memoPR = OccurrenceIdentity(participationID: part.id, offerID: offer.id, periodKey: "2026-04", kind: .personalReminder, slotKey: "pr-memo")

        // After 09:00 fire, before 2026-04-20 enrollment deadline: complete, undo, and re-complete all succeed.
        let completedAfterFire = try host.wallet.changeOccurrence(enrollPR, to: .enrolled, basedOn: part, now: "2026-04-10T09:05:00+08:00")
        #expect(completedAfterFire.occurrenceState(for: enrollPR)?.status == .enrolled)
        let undoneAfterFire = try host.wallet.changeOccurrence(enrollPR, to: .notEnrolled, basedOn: completedAfterFire, now: "2026-04-10T09:06:00+08:00")
        #expect(undoneAfterFire.occurrenceState(for: enrollPR)?.status == .notEnrolled)

        // After 2026-04-20 enrollment deadline (still before 04-30 offer deadline): bound reminder is rejected,
        // while independent memo remains actionable until 04-30 ends and is rejected on 05-01.
        #expect(throws: WriteConflict.stale(enrollPR.stateKey)) {
            try host.wallet.changeOccurrence(enrollPR, to: .enrolled, basedOn: undoneAfterFire, now: "2026-04-21T00:00:00+08:00")
        }
        let memoDone = try host.wallet.changeOccurrence(memoPR, to: .skipped, basedOn: undoneAfterFire, now: "2026-04-21T00:00:00+08:00")
        #expect(memoDone.occurrenceState(for: memoPR)?.status == .skipped)
        #expect(throws: WriteConflict.stale(memoPR.stateKey)) {
            try host.wallet.changeOccurrence(memoPR, to: .notEnrolled, basedOn: memoDone, now: "2026-05-01T00:00:00+08:00")
        }
    }

    // MARK: - Audit #19: Explicit Merge Tracking & Reminder Decisions

    @Test("Audit #19: mergeOffers honors explicit tracking choices and preserves active periods and reminders across collisions")
    func mergeOffersHonorsExplicitTrackingAndReminderChoicesAcrossCollisions() throws {
        let a1 = "2026-04-01T10:00:00Z"
        let a2 = "2026-04-02T10:00:00Z"
        let a3 = "2026-04-03T10:00:00Z"
        let a5 = "2026-04-05T10:00:00Z"
        let aMerge = "2026-04-06T10:00:00Z"

        // 1) A tracked(.mustGrab)@t1 < B stopped@t5, keepTarget -> target active + mustGrab + personal reminder survive.
        do {
            let r = try LocalHost()
            _ = try r.offers.insertOffer(makeOffer("m19-a1"))
            _ = try r.offers.insertOffer(makeOffer("m19-b1"))
            let pA = try r.wallet.enableTrackingAndReminders(offerId: "m19-a1", periodKey: "2026-04", reminderLevel: .mustGrab, now: a1)
            _ = try r.wallet.savePersonalReminder(
                PersonalReminderTime(id: "pr-a1", fireAt: "2026-04-15T09:00:00+08:00", timeZone: "Asia/Shanghai", enabled: true),
                basedOn: pA,
                now: a1
            )
            _ = try r.wallet.enableTrackingAndReminders(offerId: "m19-b1", periodKey: "2026-04", reminderLevel: .normal, now: a2)
            try r.wallet.stopTracking(offerId: "m19-b1", now: a5)

            let merged = try r.offers.mergeOffers(
                sourceOfferId: "m19-b1",
                into: "m19-a1",
                resolution: OfferMergeResolution(fieldChoices: ["tracked_at": .keepTarget]),
                now: aMerge
            )
            let p = try #require(try r.wallet.fetchParticipation(offerId: "m19-a1", periodKey: "2026-04"))
            #expect(merged.trackedAt != nil && !CalendarPlanner.isCampaignExplicitlyStopped(merged))
            #expect(p.trackingEnabled && p.reminderLevel == .mustGrab)
            #expect(p.personalReminders.first { $0.id == "pr-a1" }?.isActive == true)
        }

        // 2) A stopped@t5 > B tracked(.normal)@t1, keepAbsorbed -> absorbed active + normal + personal reminder survive.
        do {
            let mac = try LocalHost()
            _ = try mac.offers.insertOffer(makeOffer("m19-a2"))
            _ = try mac.offers.insertOffer(makeOffer("m19-b2"))
            let pB = try mac.wallet.enableTrackingAndReminders(offerId: "m19-b2", periodKey: "2026-04", reminderLevel: .normal, now: a1)
            _ = try mac.wallet.savePersonalReminder(
                PersonalReminderTime(id: "pr-b2", fireAt: "2026-04-15T09:00:00+08:00", timeZone: "Asia/Shanghai", enabled: true),
                basedOn: pB,
                now: a1
            )
            _ = try mac.wallet.enableTrackingAndReminders(offerId: "m19-a2", periodKey: "2026-04", reminderLevel: .normal, now: a2)
            try mac.wallet.stopTracking(offerId: "m19-a2", now: a5)

            let merged = try mac.offers.mergeOffers(
                sourceOfferId: "m19-b2",
                into: "m19-a2",
                resolution: OfferMergeResolution(fieldChoices: ["tracked_at": .keepAbsorbed]),
                now: aMerge
            )
            let off = try #require(try mac.offers.fetchOffer(id: "m19-a2"))
            let p = try #require(try mac.wallet.fetchParticipation(offerId: "m19-a2", periodKey: "2026-04"))
            #expect(merged.trackedAt != nil && !CalendarPlanner.isCampaignExplicitlyStopped(merged))
            #expect(off.trackedAt != nil && !CalendarPlanner.isCampaignExplicitlyStopped(off))
            #expect(p.trackingEnabled && p.reminderLevel == .normal)
            #expect(p.personalReminders.first { $0.id == "pr-b2" }?.isActive == true)
        }

        // 3) No offer conflict (both tracked): B historically stopped Apr@t2 then rejoined May@t3; A tracks Apr@t1.
        do {
            let r = try LocalHost()
            _ = try r.offers.insertOffer(makeOffer("m19-a3"))
            _ = try r.offers.insertOffer(makeOffer("m19-b3"))
            _ = try r.wallet.enableTrackingAndReminders(offerId: "m19-a3", periodKey: "2026-04", reminderLevel: .normal, now: a1)
            _ = try r.wallet.enableTrackingAndReminders(offerId: "m19-b3", periodKey: "2026-04", reminderLevel: .normal, now: a1)
            try r.wallet.stopTracking(offerId: "m19-b3", now: a2)
            _ = try r.wallet.enableTrackingAndReminders(offerId: "m19-b3", periodKey: "2026-05", reminderLevel: .normal, now: a3)

            let merged = try r.offers.mergeOffers(sourceOfferId: "m19-b3", into: "m19-a3", resolution: nil, now: aMerge)
            let pApr = try #require(try r.wallet.fetchParticipation(offerId: "m19-a3", periodKey: "2026-04"))
            let pMay = try #require(try r.wallet.fetchParticipation(offerId: "m19-a3", periodKey: "2026-05"))
            #expect(merged.trackedAt != nil)
            #expect(pApr.trackingEnabled && pApr.reminderLevel == .normal)
            #expect(pMay.trackingEnabled && pMay.reminderLevel == .normal)
        }

        // 4) Symmetric no offer conflict: A historically stopped Apr@t2 then rejoined May@t3; B tracks Apr@t1(.mustGrab).
        do {
            let mac = try LocalHost()
            _ = try mac.offers.insertOffer(makeOffer("m19-a4"))
            _ = try mac.offers.insertOffer(makeOffer("m19-b4"))
            _ = try mac.wallet.enableTrackingAndReminders(offerId: "m19-b4", periodKey: "2026-04", reminderLevel: .mustGrab, now: a1)
            _ = try mac.wallet.enableTrackingAndReminders(offerId: "m19-a4", periodKey: "2026-04", reminderLevel: .normal, now: a1)
            try mac.wallet.stopTracking(offerId: "m19-a4", now: a2)
            _ = try mac.wallet.enableTrackingAndReminders(offerId: "m19-a4", periodKey: "2026-05", reminderLevel: .normal, now: a3)

            let merged = try mac.offers.mergeOffers(sourceOfferId: "m19-b4", into: "m19-a4", resolution: nil, now: aMerge)
            #expect(merged.trackedAt != nil)
            let pApr = try #require(try mac.wallet.fetchParticipation(offerId: "m19-a4", periodKey: "2026-04"))
            let pMay = try #require(try mac.wallet.fetchParticipation(offerId: "m19-a4", periodKey: "2026-05"))
            #expect(pApr.trackingEnabled && pApr.reminderLevel == .mustGrab)
            #expect(pMay.trackingEnabled && pMay.reminderLevel == .normal)
        }
    }
}
