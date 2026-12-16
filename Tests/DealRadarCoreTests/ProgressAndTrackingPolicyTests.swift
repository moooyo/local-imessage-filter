import Foundation
import Testing
@testable import DealRadarCore

@Suite("Manual/official progress boundaries and stop tracking without EnrollmentState.stopped")
struct ProgressAndTrackingPolicyTests {
    private let t0 = "2026-12-10T08:00:00.000Z"
    private let t1 = "2026-12-12T08:00:00.000Z"
    private let t2 = "2026-12-14T08:00:00.000Z"
    private let t3 = "2026-12-16T08:00:00.000Z"
    private let t4 = "2026-12-18T08:00:00.000Z"

    private func makeOffer(_ id: String = "offer-progress") -> OfferRecord {
        OfferRecord(
            id: id,
            issuer: "招商银行",
            title: "12月消费达标礼",
            benefit: "满 ¥3,000 送 ¥50",
            category: .taskCampaign,
            deadline: "2026-12-31",
            planningRules: OfferPlanningRules(
                enrollmentMode: .manual,
                enrollmentDeadline: "2026-12-28"
            ),
            publishedAt: t0,
            createdAt: t0,
            aiUpdatedAt: t0
        )
    }

    @Test func manualProgressRequiresBaselinePreservesScreenshotAndNeverAdvancesAIClock() throws {
        let db = try DatabaseContainer(inMemory: true)
        let offerRepo = OfferRepository(container: db)
        let wallet = WalletRepository(container: db)
        let offer = try offerRepo.insertOffer(makeOffer())

        let initial = try wallet.enableTrackingAndReminders(offerId: offer.id, periodKey: "2026-12", now: t0)
        let aiBefore = initial.aiUpdatedAt

        // Official origin and tombstoned snapshots are rejected by the manual command.
        let officialSnap = ProgressSnapshot(
            id: "off-1", label: "官方 ¥1,000", value: ScaledQuantity(minorUnits: 100_000, unit: .cny),
            cutoffDate: CivilDate(year: 2026, month: 12, day: 12), origin: .official, createdAt: t1
        )
        #expect(throws: WriteConflict.invalidQuantity) {
            try wallet.recordManualProgress(officialSnap, basedOn: initial, now: t1)
        }
        let deletedManual = ProgressSnapshot(
            id: "del-1", label: "deleted", origin: .manualMac, createdAt: t1, deletedAt: t1
        )
        #expect(throws: WriteConflict.invalidQuantity) {
            try wallet.recordManualProgress(deletedManual, basedOn: initial, now: t1)
        }

        // Direct manual entry succeeds with current baseline and preserves aiUpdatedAt.
        let macSnap = ProgressSnapshot(
            id: "mac-1", label: "手工 ¥1,500", value: ScaledQuantity(minorUnits: 150_000, unit: .cny),
            cutoffDate: CivilDate(year: 2026, month: 12, day: 12), origin: .manualMac, createdAt: t1
        )
        let afterMac = try wallet.recordManualProgress(macSnap, basedOn: initial, now: t1)
        #expect(afterMac.aiUpdatedAt == aiBefore)
        #expect(afterMac.logs.map(\.origin) == [.manualMac])

        // Reusing stale baseline after a progress update is rejected.
        let iphoneSnap = ProgressSnapshot(
            id: "ios-1", label: "手工 ¥2,000", value: ScaledQuantity(minorUnits: 200_000, unit: .cny),
            cutoffDate: CivilDate(year: 2026, month: 12, day: 14), origin: .manualIphone, createdAt: t2
        )
        #expect(throws: WriteConflict.stale("progress")) {
            try wallet.recordManualProgress(iphoneSnap, basedOn: initial, now: t2)
        }
        let afterIphone = try wallet.recordManualProgress(iphoneSnap, basedOn: afterMac, now: t2)
        #expect(afterIphone.aiUpdatedAt == aiBefore)

        // Confirmed screenshot import preserves .screenshot origin and does not advance aiUpdatedAt.
        let screenshotSnap = ProgressSnapshot(
            id: "shot-1", label: "截图 ¥2,400", value: ScaledQuantity(minorUnits: 240_000, unit: .cny),
            cutoffDate: CivilDate(year: 2026, month: 12, day: 16), origin: .screenshot, createdAt: t3
        )
        let afterShot = try wallet.recordManualProgress(screenshotSnap, basedOn: afterIphone, now: t3)
        #expect(afterShot.aiUpdatedAt == aiBefore)
        #expect(afterShot.logs.first(where: { $0.id == "shot-1" })?.origin == .screenshot)

        // Stopping tracking rejects subsequent manual progress with .inactive; rejoining invalidates old baseline.
        try wallet.stopTracking(offerId: offer.id, now: t3)
        #expect(throws: WriteConflict.inactive) {
            try wallet.recordManualProgress(
                ProgressSnapshot(id: "post-stop", label: "¥2,600", origin: .manualMac, createdAt: t4),
                basedOn: afterShot, now: t4
            )
        }
        let rejoined = try wallet.enableTrackingAndReminders(offerId: offer.id, periodKey: "2026-12", now: t4)
        #expect(throws: WriteConflict.stale("progress")) {
            try wallet.recordManualProgress(
                ProgressSnapshot(id: "stale-rejoin", label: "¥2,600", origin: .manualMac, createdAt: t4),
                basedOn: afterShot, now: t4
            )
        }
        let afterRejoin = try wallet.recordManualProgress(
            ProgressSnapshot(id: "fresh-rejoin", label: "¥2,600", origin: .manualMac, createdAt: t4),
            basedOn: rejoined, now: t4
        )
        #expect(afterRejoin.logs.contains(where: { $0.id == "fresh-rejoin" }))
    }

    @Test func officialProgressRejectsManualOriginsIsIdempotentAndDoesNotResumeStoppedPlan() throws {
        let db = try DatabaseContainer(inMemory: true)
        let offerRepo = OfferRepository(container: db)
        let wallet = WalletRepository(container: db)
        let offer = try offerRepo.insertOffer(makeOffer())

        for disallowed in [LogOrigin.manualMac, .manualIphone, .screenshot] {
            let snap = ProgressSnapshot(label: "bad", origin: disallowed, createdAt: t0)
            #expect(throws: WriteConflict.invalidQuantity) {
                try wallet.recordOfficialProgress(offerId: offer.id, periodKey: "2026-12", snapshot: snap, now: t0)
            }
        }
        #expect(throws: WriteConflict.invalidQuantity) {
            try wallet.recordOfficialProgress(
                offerId: offer.id, periodKey: "2026-12",
                snapshot: ProgressSnapshot(label: "del", origin: .official, createdAt: t0, deletedAt: t0), now: t0
            )
        }

        let enrolled = try wallet.confirmEnrollment(offerId: offer.id, periodKey: "2026-12", now: t0)
        try wallet.stopTracking(offerId: offer.id, now: t1)

        // Late official progress on a stopped campaign records history without restarting tracking or advancing aiUpdatedAt.
        let officialSnap = ProgressSnapshot(
            originKey: "sms-1:B1:progress",
            label: "截至12月14日已消费 ¥2,100",
            value: ScaledQuantity(minorUnits: 210_000, unit: .cny),
            cutoffDate: CivilDate(year: 2026, month: 12, day: 14),
            origin: .official,
            sourceId: "sms-1",
            sourceBlock: "B1",
            createdAt: t2
        )
        let recorded = try wallet.recordOfficialProgress(offerId: offer.id, periodKey: "2026-12", snapshot: officialSnap, now: t2)
        #expect(!recorded.trackingEnabled)
        #expect(recorded.enrollmentState == .enrolled)
        #expect(recorded.aiUpdatedAt == enrolled.aiUpdatedAt)
        #expect(recorded.logs.count == 1 && recorded.sourceIds == ["sms-1"])

        // Idempotent replay produces no revision bump.
        let replayed = try wallet.recordOfficialProgress(offerId: offer.id, periodKey: "2026-12", snapshot: officialSnap, now: t3)
        #expect(replayed.localRevision == recorded.localRevision)

        // Late official progress for another period also stays untracked.
        let otherPeriod = try wallet.recordOfficialProgress(offerId: offer.id, periodKey: "2026-11", snapshot: officialSnap, now: t3)
        #expect(!otherPeriod.trackingEnabled)
        #expect(otherPeriod.enrollmentState == .notEnrolled)
    }

    @Test func headlineProtectsManualAndScreenshotAgainstOlderSameDayAndUndatedOfficial() throws {
        let olderOfficial = ProgressSnapshot(
            id: "off-old", label: "官方 12/12", value: ScaledQuantity(minorUnits: 120_000, unit: .cny),
            cutoffDate: CivilDate(year: 2026, month: 12, day: 12), origin: .official, createdAt: "2026-12-15T09:00:00Z"
        )
        let sameDayOfficial = ProgressSnapshot(
            id: "off-same", label: "官方 12/14", value: ScaledQuantity(minorUnits: 180_000, unit: .cny),
            cutoffDate: CivilDate(year: 2026, month: 12, day: 14), origin: .official, createdAt: "2026-12-15T10:00:00Z"
        )
        let undatedOfficial = ProgressSnapshot(
            id: "off-undated", label: "还差 ¥600", value: ScaledQuantity(minorUnits: 60_000, unit: .cny),
            isRemainingGap: true, cutoffDate: nil, origin: .official, createdAt: "2026-12-16T09:00:00Z"
        )
        let newerOfficial = ProgressSnapshot(
            id: "off-new", label: "已达标", isAchieved: true,
            cutoffDate: CivilDate(year: 2026, month: 12, day: 16), origin: .official, createdAt: "2026-12-16T12:00:00Z"
        )

        // Both direct manual and confirmed screenshot resist older, same-day, and undated official snapshots.
        for userOrigin in [LogOrigin.manualMac, .manualIphone, .screenshot] {
            let userSnap = ProgressSnapshot(
                id: "user-\(userOrigin.rawValue)", label: "用户确认 ¥2,400",
                value: ScaledQuantity(minorUnits: 240_000, unit: .cny),
                cutoffDate: CivilDate(year: 2026, month: 12, day: 14),
                origin: userOrigin, createdAt: "2026-12-14T10:00:00Z"
            )
            let blocked = BalanceCalculator.headlineProgressSnapshot(from: [olderOfficial, sameDayOfficial, undatedOfficial, userSnap])
            #expect(blocked?.id == userSnap.id)
            #expect(blocked?.origin == userOrigin)

            let advanced = BalanceCalculator.headlineProgressSnapshot(from: [olderOfficial, sameDayOfficial, undatedOfficial, userSnap, newerOfficial])
            #expect(advanced?.id == newerOfficial.id)
        }

        // Newer undated manual snapshot after an older dated manual snapshot is not displaced by an intermediate official snapshot.
        let datedManual = ProgressSnapshot(
            id: "man-old", label: "手工 12/10", cutoffDate: CivilDate(year: 2026, month: 12, day: 10),
            origin: .manualMac, createdAt: "2026-12-10T10:00:00Z"
        )
        let undatedManual = ProgressSnapshot(
            id: "man-new", label: "手工 12/15", cutoffDate: nil,
            origin: .manualIphone, createdAt: "2026-12-15T01:00:00Z" // 2026-12-15 09:00 Asia/Shanghai
        )
        #expect(BalanceCalculator.headlineProgressSnapshot(from: [datedManual, olderOfficial, sameDayOfficial, undatedManual])?.id == "man-new")
        #expect(BalanceCalculator.headlineProgressSnapshot(from: [datedManual, undatedManual, newerOfficial])?.id == "off-new")

        // Soft-deleting the manual override reveals the underlying official snapshot.
        var deletedUser = undatedManual
        deletedUser.deletedAt = "2026-12-15T02:00:00Z"
        #expect(BalanceCalculator.headlineProgressSnapshot(from: [sameDayOfficial, deletedUser])?.id == sameDayOfficial.id)

        // Screenshot origin survives CloudKit codec round-trip.
        let part = ParticipationRecord(
            offerId: "o1", periodKey: "2026-12", enrollmentState: .enrolled, trackingEnabled: true,
            logs: [ProgressSnapshot(id: "s1", label: "截图 ¥2,400", origin: .screenshot, createdAt: t2)]
        )
        let decoded = try #require(CloudKitRecordCodec.decodeParticipation(from: CloudKitRecordCodec.encode(part)))
        #expect(decoded.logs.first?.origin == .screenshot)
    }

    @Test(arguments: [true, false])
    func stopTrackingUsesTrackingEnabledPreservesHistorySupportsRejoinAndLateOfficialFacts(childFirst: Bool) throws {
        #expect(EnrollmentState.allCases == [.notEnrolled, .enrolled, .skipped])

        let mac = try DatabaseContainer(inMemory: true)
        let phone = try DatabaseContainer(inMemory: true)
        let offerRepo = OfferRepository(container: mac)
        let macWallet = WalletRepository(container: mac)
        let phoneSync = SyncApplier(container: phone)
        let offer = try offerRepo.insertOffer(makeOffer())

        // Track, confirm enrollment, add progress and a future personal reminder.
        let joined = try macWallet.enableTrackingAndReminders(offerId: offer.id, periodKey: "2026-12", reminderLevel: .normal, now: t0)
        let enrolled = try macWallet.confirmEnrollment(offerId: offer.id, periodKey: "2026-12", state: .enrolled, now: t0)
        let withProgress = try macWallet.recordManualProgress(
            ProgressSnapshot(id: "m1", label: "已消费 ¥1,500", value: ScaledQuantity(minorUnits: 150_000, unit: .cny),
                             cutoffDate: CivilDate(year: 2026, month: 12, day: 12), origin: .manualMac, createdAt: t1),
            basedOn: enrolled, now: t1
        )
        _ = try macWallet.savePersonalReminder(
            PersonalReminderTime(id: "pr-1", fireAt: "2026-12-22T02:00:00.000Z", timeZone: "Asia/Shanghai"),
            basedOn: withProgress, now: t1
        )
        #expect(joined.trackingEnabled)

        // Stop tracking: history preserved, future occurrences and reminders cleared.
        try macWallet.stopTracking(offerId: offer.id, now: t2)
        let stoppedOffer = try #require(try offerRepo.fetchOffer(id: offer.id))
        let stoppedPart = try #require(try macWallet.fetchParticipation(offerId: offer.id, periodKey: "2026-12"))
        #expect(!stoppedPart.trackingEnabled)
        #expect(stoppedPart.reminderLevel == .off)
        #expect(stoppedPart.enrollmentState == .enrolled)
        #expect(stoppedPart.logs.count == 1)
        #expect(stoppedPart.personalReminders.first?.deletedAt == t2)

        let windowStart = try #require(ISO8601Timestamp.date(from: t2))
        let windowEnd = windowStart.addingTimeInterval(20 * 86_400)
        #expect(CalendarPlanner.expandTrackedOccurrences(
            offers: [stoppedOffer], participations: [stoppedPart], from: windowStart, to: windowEnd
        ).isEmpty)
        #expect(CalendarPlanner.planReminders(
            offers: [stoppedOffer], participations: [stoppedPart], entitlements: [],
            profile: UserProfileRecord(), device: .mac, syncEnabled: false, now: windowStart
        ).isEmpty)

        // Late official enrollment and progress pass EvidenceGuard and persist as history without resuming tracking.
        let lateSource = SourceRecord(
            id: "src-late", kind: .messages, streamKey: "messages", receivedAt: t3,
            rawText: "【招商银行】12月消费达标礼报名成功，已消费 ¥2,500",
            blocks: [SourceBlock(id: "B1", author: "95555", text: "【招商银行】12月消费达标礼报名成功，已消费 ¥2,500")]
        )
        let lateEnrollFact = FactReadItem(
            src: "B1", category: .enrollment, polarity: .confirmed, issuer: "招商银行",
            campaignName: "12月消费达标礼", summary: "报名成功", period: "2026-12"
        )
        let lateProgressFact = FactReadItem(
            src: "B1", category: .progress, polarity: .confirmed, issuer: "招商银行",
            campaignName: "12月消费达标礼", summary: "已消费 ¥2,500", amount: 2500, unit: .cny,
            cutoffDate: "2026-12-16", period: "2026-12"
        )
        guard case .confirmEnrollment(let eid, let ePeriod, _, let esid) = EvidenceGuard.validateFact(
            lateEnrollFact, source: lateSource, matchedOfferIds: [offer.id], targetOffer: stoppedOffer
        ) else {
            Issue.record("Late enrollment fact should not be blocked by EvidenceGuard")
            return
        }
        guard case .recordProgress(let pid, let pPeriod, let pSnap) = EvidenceGuard.validateFact(
            lateProgressFact, source: lateSource, matchedOfferIds: [offer.id], targetOffer: stoppedOffer
        ) else {
            Issue.record("Late progress fact should not be blocked by EvidenceGuard")
            return
        }
        let afterLateEnroll = try macWallet.recordOfficialEnrollment(offerId: eid, periodKey: #require(ePeriod), sourceId: esid, now: t3)
        let afterLateProgress = try macWallet.recordOfficialProgress(offerId: pid, periodKey: #require(pPeriod), snapshot: pSnap, now: t3)
        #expect(!afterLateEnroll.trackingEnabled && afterLateEnroll.enrollmentState == .enrolled)
        #expect(!afterLateProgress.trackingEnabled && afterLateProgress.logs.count == 2)
        #expect(BalanceCalculator.headlineProgressSnapshot(from: afterLateProgress.logs)?.id == pSnap.id)

        // Sync stopped state to phone, then explicitly rejoin on Mac and deliver parent/child in either order.
        let stoppedBatch = CloudKitInboundBatch(offers: [stoppedOffer], participations: [afterLateProgress])
        try phoneSync.applyCloudKitBatch(stoppedBatch)
        let rejoined = try macWallet.enableTrackingAndReminders(offerId: offer.id, periodKey: "2026-12", reminderLevel: .normal, now: t4)
        #expect(rejoined.trackingEnabled && rejoined.enrollmentState == .enrolled && rejoined.logs.count == 2)

        let parentBatch = CloudKitInboundBatch(offers: try offerRepo.fetchActiveOffers())
        let childBatch = CloudKitInboundBatch(participations: try macWallet.fetchParticipations())
        for batch in childFirst ? [childBatch, parentBatch, stoppedBatch] : [parentBatch, childBatch, stoppedBatch] {
            try phoneSync.applyCloudKitBatch(batch)
        }
        let phonePart = try #require(try WalletRepository(container: phone).fetchParticipation(offerId: offer.id, periodKey: "2026-12"))
        #expect(phonePart.trackingEnabled && phonePart.reminderLevel == .normal)
        #expect(phonePart.enrollmentState == .enrolled && phonePart.logs.count == 2)
    }
}
