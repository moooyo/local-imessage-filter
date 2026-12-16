@testable import DealRadarCore
import Foundation
import Testing

private final class RegressionMockNotificationClient: NotificationCenterClient, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [String: PendingNotificationSnapshot] = [:]

    func pendingRequests() async -> [PendingNotificationSnapshot] {
        lock.withLock { stored.values.sorted { $0.identifier < $1.identifier } }
    }

    func removePendingRequests(withIdentifiers identifiers: [String]) async {
        lock.withLock {
            for id in identifiers { stored.removeValue(forKey: id) }
        }
    }

    func schedule(_ reminder: ScheduledReminder) async throws {
        lock.withLock {
            stored[reminder.stableID] = PendingNotificationSnapshot(
                identifier: reminder.stableID,
                title: reminder.title,
                body: reminder.body,
                fireDate: reminder.fireDate,
                isMustGrab: reminder.isMustGrab
            )
        }
    }
}

@Suite("Reminder Target Binding, Finer-Quota Dating & Per-Occurrence Ineligibility (Audit #20-#22)")
struct ReminderQuotaAndEligibilityRegressionTests {
    private let tzSH = TimeZone(identifier: "Asia/Shanghai")!

    private func iso(_ raw: String) throws -> Date {
        try #require(ISO8601Timestamp.date(from: raw))
    }

    // MARK: - #20: Personal Reminder Action Binding vs Independent Memo

    @Test("#20A: single-slot deduped personal reminder binds to its occurrence and never resurrects after enrollment or skip")
    func testSingleSlotPersonalReminderDoesNotResurrectAfterCompletionOrSkip() async throws {
        let db = try DatabaseContainer(inMemory: true)
        let offerRepo = OfferRepository(container: db)
        let walletRepo = WalletRepository(container: db)
        let mock = RegressionMockNotificationClient()
        let reconciler = NotificationReconciler(offerRepository: offerRepo, walletRepository: walletRepo, client: mock)

        let profile = try walletRepo.updateUserProfile(
            primaryReminderDevice: .iphone,
            quietStartHour: 23,
            quietEndHour: 8,
            daytimeReminderHour: 10
        )
        let offer = try offerRepo.insertOffer(OfferRecord(
            id: "offer-20a-single",
            issuer: "CMB",
            title: "Dec Manual Signup Campaign",
            benefit: "CNY 50",
            category: .taskCampaign,
            deadline: "2026-12-20T10:00:00+08:00",
            planningRules: OfferPlanningRules(
                enrollmentMode: .manual,
                enrollmentDeadline: "2026-12-20T10:00:00+08:00"
            ),
            trackedAt: "2026-12-16T01:00:00Z"
        ))

        var part = try walletRepo.enableTrackingAndReminders(
            offerId: offer.id,
            periodKey: "2026-12",
            reminderLevel: .normal,
            now: "2026-12-16T01:00:00Z"
        )
        let pr = PersonalReminderTime(
            id: "pr-dec19-1000",
            fireAt: "2026-12-19T10:00:00+08:00",
            timeZone: "Asia/Shanghai",
            enabled: true,
            label: "Offline signup reminder"
        )
        part = try walletRepo.savePersonalReminder(pr, basedOn: part, now: "2026-12-16T01:05:00Z")

        // Auto-bound to the sole enrollment slot and survives CloudKit transport.
        #expect(part.personalReminders.first?.target == .occurrence(stateKey: "enrollment:2026-12-20@10:00"))
        let decoded = try #require(CloudKitRecordCodec.decodeParticipation(from: CloudKitRecordCodec.encode(part)))
        #expect(decoded.personalReminders.first?.target == .occurrence(stateKey: "enrollment:2026-12-20@10:00"))

        // Before enrollment: 2 rule reminders (1d + 1h), personal reminder deduplicated.
        let tBefore = try iso("2026-12-18T10:00:00+08:00")
        let sBefore = try await reconciler.reconcile(device: .iphone, syncEnabled: true, now: tBefore, localTimeZone: tzSH)
        let reqsBefore = await mock.pendingRequests()
        #expect(sBefore.addedCount == 2)
        #expect(reqsBefore.count == 2)
        #expect(!reqsBefore.contains { $0.identifier.contains(":personal:") })

        // After period-level confirmEnrollment(.enrolled): both rule reminders removed, 0 resurrected personal reminders.
        let enrolledPart = try walletRepo.confirmEnrollment(
            offerId: offer.id, periodKey: "2026-12", state: .enrolled, now: "2026-12-18T11:00:00+08:00"
        )
        let tAfter = try iso("2026-12-18T11:05:00+08:00")
        let sAfter = try await reconciler.reconcile(device: .iphone, syncEnabled: true, now: tAfter, localTimeZone: tzSH)
        let reqsAfter = await mock.pendingRequests()
        #expect(sAfter.removedCount == 2)
        #expect(sAfter.addedCount == 0)
        #expect(reqsAfter.isEmpty)
        #expect(PendingActionPlanner.plan(
            offers: [offer], participations: [enrolledPart], entitlements: [],
            profile: profile, device: .iphone, now: tAfter, localTimeZone: tzSH
        ).badgeCount == 0)

        // Fresh DB: skipping the sole enrollment occurrence with reminderLevel == .off also suppresses the bound personal reminder.
        let dbB = try DatabaseContainer(inMemory: true)
        _ = try OfferRepository(container: dbB).insertOffer(offer)
        let walletB = WalletRepository(container: dbB)
        var partB = try walletB.enableTrackingAndReminders(
            offerId: offer.id, periodKey: "2026-12", reminderLevel: .off, now: "2026-12-16T01:00:00Z"
        )
        partB = try walletB.savePersonalReminder(pr, basedOn: partB, now: "2026-12-16T01:05:00Z")
        let remBeforeSkip = CalendarPlanner.planReminders(
            offers: [offer], participations: [partB], entitlements: [],
            profile: profile, device: .iphone, syncEnabled: true, now: tBefore, localTimeZone: tzSH
        )
        #expect(remBeforeSkip.count == 1 && remBeforeSkip[0].kind == .personalReminder)

        let enrollSlot = OccurrenceIdentity(
            participationID: partB.id, offerID: offer.id, periodKey: "2026-12",
            kind: .enrollmentWindow, slotKey: "2026-12-20@10:00"
        )
        let skippedB = try walletB.changeOccurrence(enrollSlot, to: .skipped, basedOn: partB, now: "2026-12-18T11:00:00+08:00")
        let remAfterSkip = CalendarPlanner.planReminders(
            offers: [offer], participations: [skippedB], entitlements: [],
            profile: profile, device: .iphone, syncEnabled: true, now: tAfter, localTimeZone: tzSH
        )
        #expect(remAfterSkip.isEmpty)

        // Completed bound reminder cannot be redundantly modified via changeOccurrence(.personalReminder).
        let personalOcc = OccurrenceIdentity(
            participationID: skippedB.id, offerID: offer.id, periodKey: "2026-12",
            kind: .personalReminder, slotKey: pr.id
        )
        #expect(throws: WriteConflict.stale(personalOcc.stateKey)) {
            try walletB.changeOccurrence(personalOcc, to: .skipped, basedOn: skippedB, now: "2026-12-18T11:05:00+08:00")
        }

        // Undoing the skip before fireAt restores the bound personal reminder cleanly.
        let undoneB = try walletB.changeOccurrence(enrollSlot, to: .notEnrolled, basedOn: skippedB, now: "2026-12-18T11:10:00+08:00")
        let remAfterUndo = CalendarPlanner.planReminders(
            offers: [offer], participations: [undoneB], entitlements: [],
            profile: profile, device: .iphone, syncEnabled: true, now: try iso("2026-12-18T11:15:00+08:00"), localTimeZone: tzSH
        )
        #expect(remAfterUndo.count == 1 && remAfterUndo[0].kind == .personalReminder)
    }

    @Test("#20B: independent memos survive occurrence completion, multi-slot bindings stay isolated, and unbound dedup never revives")
    func testIndependentMemoPreservationAndMultiSlotBinding() throws {
        let db = try DatabaseContainer(inMemory: true)
        let offerRepo = OfferRepository(container: db)
        let walletRepo = WalletRepository(container: db)
        let profile = try walletRepo.updateUserProfile(
            primaryReminderDevice: .iphone, quietStartHour: 23, quietEndHour: 8, daytimeReminderHour: 10
        )

        let singleOffer = try offerRepo.insertOffer(OfferRecord(
            id: "offer-20b-memo",
            issuer: "CMB",
            title: "Signup Plus Independent Memo",
            benefit: "CNY 50",
            category: .taskCampaign,
            deadline: "2026-12-31",
            planningRules: OfferPlanningRules(
                enrollmentMode: .manual,
                enrollmentDeadline: "2026-12-20T10:00:00+08:00"
            ),
            trackedAt: "2026-12-16T01:00:00Z"
        ))
        var part = try walletRepo.enableTrackingAndReminders(
            offerId: singleOffer.id, periodKey: "2026-12", reminderLevel: .normal, now: "2026-12-16T01:00:00Z"
        )
        let signupPR = PersonalReminderTime(
            id: "pr-signup",
            fireAt: "2026-12-19T10:00:00+08:00",
            timeZone: "Asia/Shanghai",
            enabled: true,
            label: "Signup reminder"
        )
        let memoPR = PersonalReminderTime(
            id: "pr-memo",
            fireAt: "2026-12-19T10:00:00+08:00",
            timeZone: "Asia/Shanghai",
            enabled: true,
            label: "Check cashback spend",
            target: .independentMemo
        )
        part = try walletRepo.savePersonalReminder(signupPR, basedOn: part, now: "2026-12-16T01:05:00Z")
        part = try walletRepo.savePersonalReminder(memoPR, basedOn: part, now: "2026-12-16T01:06:00Z")

        let tAfterEnroll = try iso("2026-12-18T11:05:00+08:00")
        let enrolledPart = try walletRepo.confirmEnrollment(
            offerId: singleOffer.id, periodKey: "2026-12", state: .enrolled, now: "2026-12-18T11:00:00+08:00"
        )
        let remAfterEnroll = CalendarPlanner.planReminders(
            offers: [singleOffer], participations: [enrolledPart], entitlements: [],
            profile: profile, device: .iphone, syncEnabled: true, now: tAfterEnroll, localTimeZone: tzSH
        )
        // Bound signup reminder is cancelled, while the independent memo survives.
        #expect(remAfterEnroll.map(\.stableID) == ["occ:\(enrolledPart.id):personal:pr-memo:at"])

        // Saving a reminder bound to the already-enrolled slot is rejected; saving a new post-enrollment memo succeeds.
        #expect(throws: WriteConflict.stale("personal_reminder")) {
            try walletRepo.savePersonalReminder(
                PersonalReminderTime(
                    id: "pr-late-bound",
                    fireAt: "2026-12-19T15:00:00+08:00",
                    timeZone: "Asia/Shanghai",
                    target: .occurrence(stateKey: "enrollment:2026-12-20@10:00")
                ),
                basedOn: enrolledPart,
                now: "2026-12-18T11:05:00+08:00"
            )
        }
        let postEnrollMemo = try walletRepo.savePersonalReminder(
            PersonalReminderTime(
                id: "pr-post-enroll",
                fireAt: "2026-12-22T10:00:00+08:00",
                timeZone: "Asia/Shanghai",
                label: "Post-enrollment spend check"
            ),
            basedOn: enrolledPart,
            now: "2026-12-18T11:06:00+08:00"
        )
        #expect(postEnrollMemo.personalReminders.first { $0.id == "pr-post-enroll" }?.target == .independentMemo)

        // Independent memo can be dismissed via changeOccurrence(.personalReminder) and undone.
        let memoOcc = OccurrenceIdentity(
            participationID: postEnrollMemo.id, offerID: singleOffer.id, periodKey: "2026-12",
            kind: .personalReminder, slotKey: "pr-memo"
        )
        let dismissedMemo = try walletRepo.changeOccurrence(memoOcc, to: .skipped, basedOn: postEnrollMemo, now: "2026-12-18T11:10:00+08:00")
        let remAfterDismiss = CalendarPlanner.planReminders(
            offers: [singleOffer], participations: [dismissedMemo], entitlements: [],
            profile: profile, device: .iphone, syncEnabled: true, now: try iso("2026-12-18T11:15:00+08:00"), localTimeZone: tzSH
        )
        #expect(remAfterDismiss.map(\.stableID) == ["occ:\(dismissedMemo.id):personal:pr-post-enroll:at"])

        // Skipping the entire period cancels all remaining independent memos.
        let periodSkipped = try walletRepo.confirmEnrollment(
            offerId: singleOffer.id, periodKey: "2026-12", state: .skipped, now: "2026-12-18T11:20:00+08:00"
        )
        #expect(CalendarPlanner.planReminders(
            offers: [singleOffer], participations: [periodSkipped], entitlements: [],
            profile: profile, device: .iphone, syncEnabled: true, now: try iso("2026-12-18T11:25:00+08:00"), localTimeZone: tzSH
        ).isEmpty)

        // Multi-slot campaign: deduped reminder binds to its matching slot (Dec 18), leaving Dec 25 open.
        let multiOffer = try offerRepo.insertOffer(OfferRecord(
            id: "offer-20b-multi",
            issuer: "BOC",
            title: "Two Enrollment Windows",
            benefit: "CNY 40",
            category: .taskCampaign,
            deadline: "2026-12-31",
            planningRules: OfferPlanningRules(
                enrollmentMode: .manual,
                enrollmentDeadline: "2026-12-18T10:00:00+08:00",
                additionalEnrollmentDeadlines: ["2026-12-25T10:00:00+08:00"]
            ),
            trackedAt: "2026-12-10T00:00:00Z"
        ))
        var multiPart = try walletRepo.enableTrackingAndReminders(
            offerId: multiOffer.id, periodKey: "2026-12", reminderLevel: .normal, now: "2026-12-10T00:00:00Z"
        )
        let dec18Slot = OccurrenceIdentity(
            participationID: multiPart.id, offerID: multiOffer.id, periodKey: "2026-12",
            kind: .enrollmentWindow, slotKey: "2026-12-18@10:00"
        )
        // Fire time matches Dec 18's 1d rule reminder -> auto-binds to Dec 18 slot.
        multiPart = try walletRepo.savePersonalReminder(
            PersonalReminderTime(id: "pr-dec17", fireAt: "2026-12-17T10:00:00+08:00", timeZone: "Asia/Shanghai"),
            basedOn: multiPart,
            now: "2026-12-15T10:00:00+08:00"
        )
        #expect(multiPart.personalReminders.first?.target == .occurrence(dec18Slot))

        // Rejects binding to Dec 18 with fireAt >= Dec 18 10:00.
        #expect(throws: WriteConflict.stale("fire_at")) {
            try walletRepo.savePersonalReminder(
                PersonalReminderTime(
                    id: "pr-after-slot",
                    fireAt: "2026-12-19T10:00:00+08:00",
                    timeZone: "Asia/Shanghai",
                    target: .occurrence(dec18Slot)
                ),
                basedOn: multiPart,
                now: "2026-12-15T10:05:00+08:00"
            )
        }

        let dec18Done = try walletRepo.changeOccurrence(dec18Slot, to: .enrolled, basedOn: multiPart, now: "2026-12-16T10:00:00+08:00")
        let multiRem = CalendarPlanner.planReminders(
            offers: [multiOffer], participations: [dec18Done], entitlements: [],
            profile: profile, device: .iphone, syncEnabled: true, now: try iso("2026-12-16T11:00:00+08:00"), localTimeZone: tzSH
        )
        #expect(!multiRem.contains { $0.kind == .personalReminder })
        #expect(multiRem.allSatisfy { $0.stableID.contains("2026-12-25@10:00") })

        // Unbound in-memory fixture (target == nil) that coincided with Dec 18's rule fire also never revives.
        var unboundPart = dec18Done
        unboundPart.personalReminders = [
            PersonalReminderTime(id: "pr-unbound-dec17", fireAt: "2026-12-17T10:00:00+08:00", timeZone: "Asia/Shanghai", target: nil)
        ]
        let unboundRem = CalendarPlanner.planReminders(
            offers: [multiOffer], participations: [unboundPart], entitlements: [],
            profile: profile, device: .iphone, syncEnabled: true, now: try iso("2026-12-16T11:00:00+08:00"), localTimeZone: tzSH
        )
        #expect(!unboundRem.contains { $0.kind == .personalReminder })
    }

    // MARK: - #21: Finer PeriodQuota on Broader / Cross-Boundary periodKey

    @Test("#21: recordPeriodQuotaUse stamps governing date when periodKey spans multiple quota buckets and rejects out-of-period now")
    func testFinerQuotaOnBroaderAndCrossMonthPeriods() throws {
        let db = try DatabaseContainer(inMemory: true)
        let offerRepo = OfferRepository(container: db)
        let walletRepo = WalletRepository(container: db)
        let profile = UserProfileRecord(primaryReminderDevice: .iphone)

        let monthlyCapOffer = try offerRepo.insertOffer(OfferRecord(
            id: "offer-21-q4-monthly",
            issuer: "BOC",
            title: "Monthly Cap 1 Friday Drop",
            benefit: "CNY 30",
            category: .timedDrop,
            deadline: "2027-01-31",
            planningRules: OfferPlanningRules(
                enrollmentMode: EnrollmentMode.none,
                periodQuota: PeriodQuota(count: 1, period: .monthly),
                dropSchedule: DropSchedule(
                    cadence: .weekly, hour: 10, minute: 0, timezone: "Asia/Shanghai", weekdays: [5]
                )
            ),
            trackedAt: "2026-10-01T00:00:00Z"
        ))

        // 1) Quarterly tracking "2026-Q4" with monthly cap=1 and omitted occurredOn.
        _ = try walletRepo.enableTrackingAndReminders(
            offerId: monthlyCapOffer.id, periodKey: "2026-Q4", reminderLevel: .normal, now: "2026-10-01T00:00:00Z"
        )
        let q4Part = try walletRepo.recordPeriodQuotaUse(
            offerId: monthlyCapOffer.id,
            periodKey: "2026-Q4",
            useActionId: "win-dec04",
            now: "2026-12-04T10:05:00+08:00"
        )
        #expect(q4Part.quotaUseIds == ["2026-12-04::win-dec04"])

        let nowDec10 = try iso("2026-12-10T09:00:00+08:00")
        let decEnd = try iso("2026-12-31T23:59:59+08:00")
        #expect(CalendarPlanner.expandTrackedOccurrences(
            offers: [monthlyCapOffer], participations: [q4Part], from: nowDec10, to: decEnd, localTimeZone: tzSH
        ).isEmpty)
        #expect(PendingActionPlanner.plan(
            offers: [monthlyCapOffer], participations: [q4Part], entitlements: [],
            profile: profile, device: .iphone, now: nowDec10, localTimeZone: tzSH
        ).badgeCount == 0)
        #expect(CalendarPlanner.planReminders(
            offers: [monthlyCapOffer], participations: [q4Part], entitlements: [],
            profile: profile, device: .iphone, syncEnabled: true, now: nowDec10, localTimeZone: tzSH
        ).isEmpty)

        let dec11Slot = OccurrenceIdentity(
            participationID: q4Part.id, offerID: monthlyCapOffer.id, periodKey: "2026-Q4",
            kind: .timedDrop, slotKey: "2026-12-11@10:00"
        )
        #expect(throws: WriteConflict.inactive) {
            try walletRepo.changeOccurrence(dec11Slot, to: .enrolled, basedOn: q4Part, now: "2026-12-10T09:00:00+08:00")
        }

        // Prior month (Nov) in the same Q4 participation stays unexhausted.
        let novOcc = CalendarPlanner.expandTrackedOccurrences(
            offers: [monthlyCapOffer], participations: [q4Part],
            from: try iso("2026-11-15T00:00:00+08:00"),
            to: try iso("2026-11-30T23:59:59+08:00"),
            localTimeZone: tzSH
        )
        #expect(novOcc.map(\.localDate.isoString) == ["2026-11-20", "2026-11-27"])

        // Out-of-period now without explicit occurredOn is rejected instead of silently uncounted.
        #expect(throws: WriteConflict.stale("quota_period")) {
            try walletRepo.recordPeriodQuotaUse(
                offerId: monthlyCapOffer.id,
                periodKey: "2026-Q4",
                useActionId: "win-too-late",
                now: "2027-01-05T10:00:00+08:00"
            )
        }
        #expect(throws: WriteConflict.invalidQuantity) {
            try walletRepo.recordPeriodQuotaUse(
                offerId: monthlyCapOffer.id,
                periodKey: "2026-Q4",
                useActionId: "win-bad-now",
                now: "not-a-timestamp"
            )
        }

        // 2) Cross-month / cross-year ISO week "2026-W53" (Dec 28..Jan 3) with monthly cap=1
        // resolves governing Asia/Shanghai date from UTC timestamp (2026-12-31T20:00:00Z == 2027-01-01 04:00+08:00).
        _ = try walletRepo.enableTrackingAndReminders(
            offerId: monthlyCapOffer.id, periodKey: "2026-W53", reminderLevel: .normal, now: "2026-12-28T00:00:00Z"
        )
        let w53Part = try walletRepo.recordPeriodQuotaUse(
            offerId: monthlyCapOffer.id,
            periodKey: "2026-W53",
            useActionId: "win-jan01",
            now: "2026-12-31T20:00:00Z"
        )
        #expect(w53Part.quotaUseIds == ["2027-01-01::win-jan01"])

        let janPart = try walletRepo.enableTrackingAndReminders(
            offerId: monthlyCapOffer.id, periodKey: "2027-01", reminderLevel: .normal, now: "2027-01-01T00:00:00Z"
        )
        let janOcc = CalendarPlanner.expandTrackedOccurrences(
            offers: [monthlyCapOffer], participations: [w53Part, janPart],
            from: try iso("2027-01-04T09:00:00+08:00"),
            to: try iso("2027-01-31T23:59:59+08:00"),
            localTimeZone: tzSH
        )
        #expect(janOcc.isEmpty)

        // 3) Yearly period "2026" with quarterly cap=1 stamps governing date and isolates Q4 from Q3.
        let quarterlyCapOffer = try offerRepo.insertOffer(OfferRecord(
            id: "offer-21-year-quarterly",
            issuer: "ICBC",
            title: "Quarterly Cap 1 Yearly Tracked",
            benefit: "CNY 100",
            category: .timedDrop,
            deadline: "2026-12-31",
            planningRules: OfferPlanningRules(
                enrollmentMode: EnrollmentMode.none,
                periodQuota: PeriodQuota(count: 1, period: .quarterly),
                dropSchedule: DropSchedule(cadence: .monthly, hour: 10, minute: 0, timezone: "Asia/Shanghai", dayOfMonth: 15)
            ),
            trackedAt: "2026-01-01T00:00:00Z"
        ))
        _ = try walletRepo.enableTrackingAndReminders(
            offerId: quarterlyCapOffer.id, periodKey: "2026", reminderLevel: .normal, now: "2026-01-01T00:00:00Z"
        )
        let yearPart = try walletRepo.recordPeriodQuotaUse(
            offerId: quarterlyCapOffer.id, periodKey: "2026", useActionId: "win-oct", now: "2026-10-15T10:05:00+08:00"
        )
        #expect(yearPart.quotaUseIds == ["2026-10-15::win-oct"])
        let q4Open = CalendarPlanner.expandTrackedOccurrences(
            offers: [quarterlyCapOffer], participations: [yearPart],
            from: try iso("2026-11-01T00:00:00+08:00"),
            to: try iso("2026-12-31T23:59:59+08:00"),
            localTimeZone: tzSH
        )
        let q3Open = CalendarPlanner.expandTrackedOccurrences(
            offers: [quarterlyCapOffer], participations: [yearPart],
            from: try iso("2026-09-01T00:00:00+08:00"),
            to: try iso("2026-09-30T23:59:59+08:00"),
            localTimeZone: tzSH
        )
        #expect(q4Open.isEmpty)
        #expect(q3Open.map(\.localDate.isoString) == ["2026-09-15"])
    }

    // MARK: - #22: Per-Occurrence Ineligibility Across Pending, Reminders, Calendar & Writes

    @Test("#22: ineligible offers suppress unconfirmed opportunities even when period is enrolled while preserving confirmed per-slot calendar history")
    func testPerOccurrenceIneligibilityAcrossAllSurfaces() throws {
        let db = try DatabaseContainer(inMemory: true)
        let offerRepo = OfferRepository(container: db)
        let walletRepo = WalletRepository(container: db)
        let profile = try walletRepo.updateUserProfile(catalogInitialized: true, primaryReminderDevice: .iphone)
        let now = try iso("2026-12-16T09:00:00+08:00")

        let hybridInelig = try offerRepo.insertOffer(OfferRecord(
            id: "offer-22-hybrid",
            issuer: "SPDB",
            title: "Ineligible Hybrid Drop",
            benefit: "CNY 50",
            category: .timedDrop,
            deadline: "2026-12-31",
            fitOverride: .ineligible,
            planningRules: OfferPlanningRules(
                enrollmentMode: .manual,
                enrollmentDeadline: "2026-12-18",
                additionalEnrollmentDeadlines: ["2026-12-25"],
                dropSchedule: DropSchedule(
                    cadence: .weekly, hour: 10, minute: 0, timezone: "Asia/Shanghai", weekdays: [5]
                )
            ),
            trackedAt: "2026-12-01T00:00:00Z"
        ))

        // Case 3A: Period-level enrollmentState == .enrolled on multi-slot ineligible offer leaks ZERO pending, reminders, or unconfirmed calendar events.
        var part3A = try walletRepo.enableTrackingAndReminders(
            offerId: hybridInelig.id, periodKey: "2026-12", reminderLevel: .mustGrab, now: "2026-12-01T00:00:00Z"
        )
        part3A = try walletRepo.confirmEnrollment(
            offerId: hybridInelig.id, periodKey: "2026-12", state: .enrolled, now: "2026-12-02T00:00:00Z"
        )
        part3A.personalReminders = [
            PersonalReminderTime(id: "pr-inelig-enrolled", fireAt: "2026-12-17T11:00:00+08:00", timeZone: "Asia/Shanghai", enabled: true)
        ]

        let pend3A7d = PendingActionPlanner.plan(
            offers: [hybridInelig], participations: [part3A], entitlements: [],
            profile: profile, device: .iphone, now: now, localTimeZone: tzSH
        )
        let pend3A14d = PendingActionPlanner.plan(
            offers: [hybridInelig], participations: [part3A], entitlements: [],
            profile: profile, device: .iphone, now: now, windowDays: 14, localTimeZone: tzSH
        )
        let rem3AiPhone = CalendarPlanner.planReminders(
            offers: [hybridInelig], participations: [part3A], entitlements: [],
            profile: profile, device: .iphone, syncEnabled: true, now: now, localTimeZone: tzSH
        )
        let rem3AMac = CalendarPlanner.planReminders(
            offers: [hybridInelig], participations: [part3A], entitlements: [],
            profile: profile, device: .mac, syncEnabled: true, now: now, localTimeZone: tzSH
        )
        let cal3A = CalendarPlanner.planCalendarEvents(
            offers: [hybridInelig], participations: [part3A], entitlements: [],
            profile: profile, year: 2026, month: 12, localTimeZone: tzSH
        )
        #expect(pend3A7d.badgeCount == 0)
        #expect(pend3A14d.badgeCount == 0)
        #expect(rem3AiPhone.isEmpty)
        #expect(rem3AMac.isEmpty)
        #expect(cal3A.isEmpty)

        // Confirming an unconfirmed slot on an ineligible offer via changeOccurrence is blocked.
        let dec18Drop = OccurrenceIdentity(
            participationID: part3A.id, offerID: hybridInelig.id, periodKey: "2026-12",
            kind: .timedDrop, slotKey: "2026-12-18@10:00"
        )
        #expect(throws: WriteConflict.stale(dec18Drop.stateKey)) {
            try walletRepo.changeOccurrence(dec18Drop, to: .enrolled, basedOn: part3A, now: "2026-12-16T09:00:00+08:00")
        }

        // Case 3B: Per-slot confirmed occurrence (enrollmentState == .notEnrolled) survives on Calendar when offer is .ineligible.
        let dbB = try DatabaseContainer(inMemory: true)
        let offerRepoB = OfferRepository(container: dbB)
        let walletB = WalletRepository(container: dbB)
        _ = try walletB.updateUserProfile(catalogInitialized: true, primaryReminderDevice: .iphone)
        var eligibleFirst = hybridInelig
        eligibleFirst.fitOverride = .eligible
        _ = try offerRepoB.insertOffer(eligibleFirst)
        var part3B = try walletB.enableTrackingAndReminders(
            offerId: eligibleFirst.id, periodKey: "2026-12", reminderLevel: .normal, now: "2026-12-01T00:00:00Z"
        )
        let dec18Enroll = OccurrenceIdentity(
            participationID: part3B.id, offerID: eligibleFirst.id, periodKey: "2026-12",
            kind: .enrollmentWindow, slotKey: "2026-12-18"
        )
        part3B = try walletB.changeOccurrence(dec18Enroll, to: .enrolled, basedOn: part3B, now: "2026-12-10T10:00:00+08:00")

        // Flip offer to .ineligible after confirming Dec 18.
        let nowInelig = try offerRepoB.setFitOverride(offerId: eligibleFirst.id, override: .ineligible, now: "2026-12-15T10:00:00+08:00")
        let cal3B = CalendarPlanner.planCalendarEvents(
            offers: [nowInelig], participations: [part3B], entitlements: [],
            profile: profile, year: 2026, month: 12, localTimeZone: tzSH
        )
        #expect(cal3B.count == 1)
        #expect(cal3B[0].identity == .trackedOccurrence(dec18Enroll))
        #expect(cal3B[0].occurrenceState == .enrolled)
        #expect(cal3B[0].subtitle == "已报名")
        #expect(!cal3B[0].remindersEnabled)

        #expect(PendingActionPlanner.plan(
            offers: [nowInelig], participations: [part3B], entitlements: [],
            profile: profile, device: .iphone, now: now, windowDays: 14, localTimeZone: tzSH
        ).badgeCount == 0)
        #expect(CalendarPlanner.planReminders(
            offers: [nowInelig], participations: [part3B], entitlements: [],
            profile: profile, device: .iphone, syncEnabled: true, now: now, localTimeZone: tzSH
        ).isEmpty)

        // Undoing the already-confirmed Dec 18 occurrence before expiry still succeeds.
        let undone3B = try walletB.changeOccurrence(dec18Enroll, to: .notEnrolled, basedOn: part3B, now: "2026-12-16T09:05:00+08:00")
        #expect(undone3B.occurrenceState(for: dec18Enroll)?.status == .notEnrolled)

        // Case 3C: Single enrollment window + weekly drops with period enrollmentState == .enrolled preserves only the confirmed enrollment on Calendar.
        let singleEnrollHybrid = OfferRecord(
            id: "offer-22-single-hybrid",
            issuer: "CMB",
            title: "Single Signup Plus Drops",
            benefit: "CNY 60",
            category: .timedDrop,
            deadline: "2026-12-31",
            fitOverride: .ineligible,
            planningRules: OfferPlanningRules(
                enrollmentMode: .manual,
                enrollmentDeadline: "2026-12-18",
                dropSchedule: DropSchedule(cadence: .weekly, hour: 10, minute: 0, timezone: "Asia/Shanghai", weekdays: [5])
            ),
            trackedAt: "2026-12-01T00:00:00Z"
        )
        let part3C = ParticipationRecord(
            offerId: singleEnrollHybrid.id,
            periodKey: "2026-12",
            enrollmentState: .enrolled,
            trackingEnabled: true,
            reminderLevel: .mustGrab
        )
        let cal3C = CalendarPlanner.planCalendarEvents(
            offers: [singleEnrollHybrid], participations: [part3C], entitlements: [],
            profile: profile, year: 2026, month: 12, localTimeZone: tzSH
        )
        #expect(cal3C.count == 1)
        #expect(cal3C[0].identity.stableID.contains(":enrollment:2026-12-18"))
        #expect(cal3C[0].occurrenceState == .enrolled)
        #expect(!cal3C[0].remindersEnabled)
        #expect(PendingActionPlanner.plan(
            offers: [singleEnrollHybrid], participations: [part3C], entitlements: [],
            profile: profile, device: .iphone, now: now, windowDays: 14, localTimeZone: tzSH
        ).badgeCount == 0)

        // Case 3D: Computed fitPredicate == .ineligible (no fitOverride; initialized catalog holds only another bank)
        // preserves confirmed drop while suppressing unconfirmed slots.
        let predicateInelig = OfferRecord(
            id: "offer-22-pred-inelig",
            issuer: "中信银行",
            title: "CITIC Credit Drop",
            benefit: "CNY 50",
            category: .timedDrop,
            deadline: "2026-12-31",
            fitPredicate: FitPredicate(clauses: [SingleCardClause(bank: "中信银行", cardType: .credit)]),
            planningRules: OfferPlanningRules(
                enrollmentMode: .manual,
                enrollmentDeadline: "2026-12-18",
                dropSchedule: DropSchedule(cadence: .weekly, hour: 10, minute: 0, timezone: "Asia/Shanghai", weekdays: [5])
            ),
            trackedAt: "2026-12-01T00:00:00Z"
        )
        let otherBankHolding = HoldingRecord(kind: .card, institution: "招商银行", name: "CMB Classic", network: .unionpay, cardType: .credit)
        #expect(FitEvaluator.evaluate(offer: predicateInelig, holdings: [otherBankHolding], catalogInitialized: true) == .ineligible)
        var part3D = ParticipationRecord(offerId: predicateInelig.id, periodKey: "2026-12", trackingEnabled: true, reminderLevel: .normal)
        let confirmedDrop = OccurrenceIdentity(
            participationID: part3D.id, offerID: predicateInelig.id, periodKey: "2026-12",
            kind: .timedDrop, slotKey: "2026-12-18@10:00"
        )
        part3D.setOccurrenceState(.enrolled, for: confirmedDrop, now: "2026-12-10T10:00:00+08:00")

        let cal3D = CalendarPlanner.planCalendarEvents(
            offers: [predicateInelig], participations: [part3D], entitlements: [],
            holdings: [otherBankHolding], profile: profile, year: 2026, month: 12, localTimeZone: tzSH
        )
        #expect(cal3D.map(\.identity) == [.trackedOccurrence(confirmedDrop)])
        #expect(PendingActionPlanner.plan(
            offers: [predicateInelig], participations: [part3D], entitlements: [],
            holdings: [otherBankHolding], profile: profile, device: .iphone, now: now, windowDays: 14, localTimeZone: tzSH
        ).badgeCount == 0)
        #expect(CalendarPlanner.planReminders(
            offers: [predicateInelig], participations: [part3D], entitlements: [],
            holdings: [otherBankHolding], profile: profile, device: .iphone, syncEnabled: true, now: now, localTimeZone: tzSH
        ).isEmpty)
    }

    // MARK: - Audit #20 + Decision 3A: Unbound Personal Reminders Are Memos, Never Mark Business Complete

    @Test("Audit #20 / 3A: unbound personal reminders are editable/closable memos, never mark business complete even with open quota, while bound reminders and real occurrences still work")
    func testUnboundPersonalReminderMemoSemanticsAndNoCrossWeekResurrection() throws {
        let db = try DatabaseContainer(inMemory: true)
        let offerRepo = OfferRepository(container: db)
        let walletRepo = WalletRepository(container: db)

        let rules = OfferPlanningRules(
            periodQuota: PeriodQuota(count: 1, period: .weekly),
            dropSchedule: DropSchedule(cadence: .weekly, hour: 10, minute: 0, timezone: "Asia/Shanghai", weekdays: [5])
        )
        let offer = try offerRepo.insertOffer(OfferRecord(
            id: "offer-audit20-weekly",
            issuer: "CMB",
            title: "Weekly Friday Drop",
            benefit: "CNY 10",
            category: .directDiscount,
            deadline: "2026-04-30",
            planningRules: rules,
            createdAt: "2026-04-01T00:00:00Z",
            aiUpdatedAt: "2026-04-01T00:00:00Z"
        ))

        let base = try walletRepo.enableTrackingAndReminders(
            offerId: offer.id, periodKey: "2026-04", reminderLevel: .normal, now: "2026-04-01T00:00:00Z"
        )
        let prW1 = PersonalReminderTime(
            id: "pr-w1",
            fireAt: "2026-04-03T01:00:00Z", // Fri Apr 3 09:00+08:00 (not matching 09:50 rule -> unbound)
            timeZone: "Asia/Shanghai",
            label: "Friday memo",
            target: nil,
            updatedAt: "2026-04-01T01:00:00Z"
        )
        let saved = try walletRepo.savePersonalReminder(prW1, basedOn: base, now: "2026-04-01T01:00:00Z")
        let storedW1 = try #require(saved.personalReminders.first { $0.id == "pr-w1" })
        #expect(storedW1.target == nil)
        #expect(!storedW1.isBoundToOccurrence)

        let occW1 = OccurrenceIdentity(
            participationID: saved.id, offerID: offer.id, periodKey: "2026-04",
            kind: .personalReminder, slotKey: "pr-w1"
        )

        // Decision 3A: Even before Week 1 quota is exhausted, an unbound reminder cannot directly mark business .enrolled.
        #expect(throws: WriteConflict.stale(occW1.stateKey)) {
            try walletRepo.changeOccurrence(occW1, to: .enrolled, basedOn: saved, now: "2026-04-03T01:05:00Z")
        }

        // Exhaust Week 1 quota on Apr 3.
        let exhausted = try walletRepo.recordPeriodQuotaUse(
            offerId: offer.id,
            periodKey: "2026-04",
            occurredOn: CivilDate(year: 2026, month: 4, day: 3),
            now: "2026-04-03T01:10:00Z"
        )

        // Both Week 1 (exhausted) and Week 2 (new quota) reject .enrolled on the old unbound reminder.
        #expect(throws: WriteConflict.stale(occW1.stateKey)) {
            try walletRepo.changeOccurrence(occW1, to: .enrolled, basedOn: exhausted, now: "2026-04-03T01:30:00Z")
        }
        #expect(throws: WriteConflict.stale(occW1.stateKey)) {
            try walletRepo.changeOccurrence(occW1, to: .enrolled, basedOn: exhausted, now: "2026-04-10T01:30:00Z")
        }

        // Planner target-open check evaluates the reminder's own fire date (Week 1), never borrowing Week 2 quota.
        let quotaIndex = CalendarPlanner.makeQuotaIndex(offers: [offer], participations: [exhausted])
        let apr3Fire = try iso("2026-04-03T01:00:00Z")
        let apr10Now = try iso("2026-04-10T01:30:00Z")
        let periodOcc = CalendarPlanner.expandParticipationOccurrences(
            offer: offer, participation: exhausted, holdings: [], profile: UserProfileRecord(),
            anchorDates: [apr10Now, apr3Fire], localTimeZone: tzSH, quotaIndex: quotaIndex
        )
        #expect(!CalendarPlanner.isPersonalReminderTargetOpen(
            storedW1, offer: offer, participation: exhausted,
            rawFire: apr3Fire, finalFire: apr3Fire, at: apr10Now,
            periodOccurrences: periodOcc, profile: UserProfileRecord(),
            localTimeZone: tzSH, quotaIndex: quotaIndex
        ))

        // Decision 3A: Unbound memo is closable (.skipped), undoable (.notEnrolled), and editable/disableable via savePersonalReminder.
        let closedMemo = try walletRepo.changeOccurrence(occW1, to: .skipped, basedOn: exhausted, now: "2026-04-03T01:30:00Z")
        #expect(closedMemo.occurrenceState(for: occW1)?.status == .skipped)
        let reopenedMemo = try walletRepo.changeOccurrence(occW1, to: .notEnrolled, basedOn: closedMemo, now: "2026-04-03T01:35:00Z")
        #expect(reopenedMemo.occurrenceState(for: occW1)?.status == .notEnrolled)

        var editedPR = try #require(reopenedMemo.personalReminders.first { $0.id == "pr-w1" })
        editedPR.label = "Moved to next week"
        editedPR.fireAt = "2026-04-10T01:00:00Z"
        let rescheduled = try walletRepo.savePersonalReminder(editedPR, basedOn: reopenedMemo, now: "2026-04-03T01:40:00Z")
        #expect(rescheduled.personalReminders.first { $0.id == "pr-w1" }?.label == "Moved to next week")

        var disabledPR = try #require(rescheduled.personalReminders.first { $0.id == "pr-w1" })
        disabledPR.enabled = false
        let afterDisable = try walletRepo.savePersonalReminder(disabledPR, basedOn: rescheduled, now: "2026-04-03T01:45:00Z")
        #expect(afterDisable.personalReminders.first { $0.id == "pr-w1" }?.enabled == false)

        // Explicit .independentMemo also rejects .enrolled while allowing .skipped.
        let memoSaved = try walletRepo.savePersonalReminder(
            PersonalReminderTime(
                id: "pr-explicit-memo",
                fireAt: "2026-04-10T01:00:00Z",
                timeZone: "Asia/Shanghai",
                label: "Explicit memo",
                target: .independentMemo
            ),
            basedOn: afterDisable,
            now: "2026-04-03T01:50:00Z"
        )
        let explicitMemoOcc = OccurrenceIdentity(
            participationID: memoSaved.id, offerID: offer.id, periodKey: "2026-04",
            kind: .personalReminder, slotKey: "pr-explicit-memo"
        )
        #expect(throws: WriteConflict.stale(explicitMemoOcc.stateKey)) {
            try walletRepo.changeOccurrence(explicitMemoOcc, to: .enrolled, basedOn: memoSaved, now: "2026-04-10T01:05:00Z")
        }
        let explicitMemoClosed = try walletRepo.changeOccurrence(explicitMemoOcc, to: .skipped, basedOn: memoSaved, now: "2026-04-10T01:05:00Z")
        #expect(explicitMemoClosed.occurrenceState(for: explicitMemoOcc)?.status == .skipped)

        // Bound personal reminder AND selecting the real occurrence in Week 2 both still work!
        let week2Drop = OccurrenceIdentity(
            participationID: explicitMemoClosed.id, offerID: offer.id, periodKey: "2026-04",
            kind: .timedDrop, slotKey: "2026-04-10@10:00"
        )
        let boundSaved = try walletRepo.savePersonalReminder(
            PersonalReminderTime(
                id: "pr-w2-bound",
                fireAt: "2026-04-10T01:30:00Z",
                timeZone: "Asia/Shanghai",
                label: "Week 2 drop",
                target: .occurrence(week2Drop)
            ),
            basedOn: explicitMemoClosed,
            now: "2026-04-03T02:00:00Z"
        )
        #expect(boundSaved.personalReminders.first { $0.id == "pr-w2-bound" }?.isBoundToOccurrence == true)
        let boundOcc = OccurrenceIdentity(
            participationID: boundSaved.id, offerID: offer.id, periodKey: "2026-04",
            kind: .personalReminder, slotKey: "pr-w2-bound"
        )
        let boundDone = try walletRepo.changeOccurrence(boundOcc, to: .enrolled, basedOn: boundSaved, now: "2026-04-10T01:35:00Z")
        #expect(boundDone.occurrenceState(for: boundOcc)?.status == .enrolled)
        let boundUndone = try walletRepo.changeOccurrence(boundOcc, to: .notEnrolled, basedOn: boundDone, now: "2026-04-10T01:36:00Z")
        #expect(boundUndone.occurrenceState(for: boundOcc)?.status == .notEnrolled)

        let realDone = try walletRepo.changeOccurrence(week2Drop, to: .enrolled, basedOn: boundUndone, now: "2026-04-10T01:40:00Z")
        #expect(realDone.occurrenceState(for: week2Drop)?.status == .enrolled)
    }
}
