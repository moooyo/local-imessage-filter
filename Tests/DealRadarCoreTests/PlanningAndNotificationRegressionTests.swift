@testable import DealRadarCore
import Foundation
import Testing

private final class LevelAwareMockNotificationClient: NotificationCenterClient, @unchecked Sendable {
    private let lock = NSLock()
    private let reportMustGrabInSnapshot: Bool
    private(set) var stored: [String: (snapshot: PendingNotificationSnapshot, isMustGrab: Bool)] = [:]
    private(set) var scheduledCalls: [ScheduledReminder] = []
    private(set) var removedCalls: [[String]] = []

    init(reportMustGrabInSnapshot: Bool = true) {
        self.reportMustGrabInSnapshot = reportMustGrabInSnapshot
    }

    func pendingRequests() async -> [PendingNotificationSnapshot] {
        lock.withLock { stored.values.map(\.snapshot) }
    }

    func removePendingRequests(withIdentifiers identifiers: [String]) async {
        lock.withLock {
            removedCalls.append(identifiers)
            for id in identifiers { stored.removeValue(forKey: id) }
        }
    }

    func schedule(_ reminder: ScheduledReminder) async throws {
        lock.withLock {
            scheduledCalls.append(reminder)
            let snap: PendingNotificationSnapshot
            if reportMustGrabInSnapshot {
                snap = PendingNotificationSnapshot(
                    identifier: reminder.stableID,
                    title: reminder.title,
                    body: reminder.body,
                    fireDate: reminder.fireDate,
                    isMustGrab: reminder.isMustGrab
                )
            } else {
                snap = PendingNotificationSnapshot(
                    identifier: reminder.stableID,
                    title: reminder.title,
                    body: reminder.body,
                    fireDate: reminder.fireDate
                )
            }
            stored[reminder.stableID] = (snap, reminder.isMustGrab)
        }
    }

    func simulateDeliver(upTo instant: Date) -> [String] {
        lock.withLock {
            let fired = stored
                .filter { ($0.value.snapshot.fireDate ?? .distantFuture) <= instant }
                .map(\.key)
                .sorted()
            for id in fired { stored.removeValue(forKey: id) }
            return fired
        }
    }

    func resetLog() {
        lock.withLock {
            scheduledCalls.removeAll()
            removedCalls.removeAll()
        }
    }
}

@Suite("Event Planning & Notification Kernel Regressions (Items 11, 17-22)")
struct PlanningAndNotificationRegressionTests {
    private let tzSH = TimeZone(identifier: "Asia/Shanghai")!
    private let tzLA = TimeZone(identifier: "America/Los_Angeles")!
    private let tzTYO = TimeZone(identifier: "Asia/Tokyo")!

    private func iso(_ raw: String) throws -> Date {
        try #require(ISO8601Timestamp.date(from: raw))
    }

    // MARK: - Item 11: Timed Offer Validity Cutoff & Filtered Multi-Deadline Fallback

    @Test("Item 11: date-only enrollment cannot leak past timed offer deadline, and filtered single in-period deadline inherits period enrollment")
    func testEnrollmentValidityCutoffAndFilteredFallback() throws {
        let db = try DatabaseContainer(inMemory: true)
        let offerRepo = OfferRepository(container: db)
        let walletRepo = WalletRepository(container: db)

        // Timed campaign cutoff Dec 18 18:00 vs date-only Dec 25 signup -> never actionable.
        let expiredCutoffOffer = try offerRepo.insertOffer(OfferRecord(
            id: "offer-item11-leak",
            issuer: "CMB",
            title: "Timed Cutoff Campaign",
            benefit: "CNY 60",
            category: .taskCampaign,
            deadline: "2026-12-18T18:00:00+08:00",
            planningRules: OfferPlanningRules(enrollmentMode: .manual, enrollmentDeadline: "2026-12-25"),
            trackedAt: "2026-12-10T00:00:00Z"
        ))
        let leakPart = try walletRepo.enableTrackingAndReminders(
            offerId: expiredCutoffOffer.id, periodKey: "2026-12", reminderLevel: .normal, now: "2026-12-10T00:00:00Z"
        )

        let dec19 = try iso("2026-12-19T09:00:00+08:00")
        let decEnd = try iso("2026-12-31T23:59:59+08:00")
        let occAfterEnd = CalendarPlanner.expandTrackedOccurrences(
            offers: [expiredCutoffOffer], participations: [leakPart], from: dec19, to: decEnd, localTimeZone: tzSH
        )
        let pendingAfterEnd = PendingActionPlanner.plan(
            offers: [expiredCutoffOffer], participations: [leakPart], entitlements: [],
            device: .mac, now: dec19, localTimeZone: tzSH
        )
        let calendarDec = CalendarPlanner.planCalendarEvents(
            offers: [expiredCutoffOffer], participations: [leakPart], entitlements: [],
            year: 2026, month: 12, localTimeZone: tzSH
        )
        #expect(occAfterEnd.isEmpty)
        #expect(pendingAfterEnd.badgeCount == 0)
        #expect(calendarDec.isEmpty)

        // Same-day date-only signup on Dec 18 respects timed cutoff Dec 18 18:00.
        let sameDayOffer = OfferRecord(
            id: "offer-item11-sameday",
            issuer: "CMB",
            title: "Same Day Cutoff",
            benefit: "CNY 20",
            category: .taskCampaign,
            deadline: "2026-12-18T18:00:00+08:00",
            planningRules: OfferPlanningRules(enrollmentMode: .manual, enrollmentDeadline: "2026-12-18"),
            trackedAt: "2026-12-10T00:00:00Z"
        )
        let sameDayPart = ParticipationRecord(offerId: sameDayOffer.id, periodKey: "2026-12", trackingEnabled: true, reminderLevel: .normal)
        let beforeCutoff = PendingActionPlanner.plan(
            offers: [sameDayOffer], participations: [sameDayPart], entitlements: [],
            device: .iphone, now: try iso("2026-12-18T17:00:00+08:00"), localTimeZone: tzSH
        )
        let afterCutoff = PendingActionPlanner.plan(
            offers: [sameDayOffer], participations: [sameDayPart], entitlements: [],
            device: .iphone, now: try iso("2026-12-18T19:00:00+08:00"), localTimeZone: tzSH
        )
        #expect(beforeCutoff.badgeCount == 1)
        #expect(afterCutoff.badgeCount == 0)

        // Cross-period & duplicate deadlines filtered before deciding single vs multi-window fallback.
        let multiOffer = try offerRepo.insertOffer(OfferRecord(
            id: "offer-item11-multi",
            issuer: "BOC",
            title: "Prior Plus Current Deadline",
            benefit: "CNY 40",
            category: .taskCampaign,
            deadline: "2026-12-25",
            planningRules: OfferPlanningRules(
                enrollmentMode: .manual,
                enrollmentDeadline: "2026-12-22",
                additionalEnrollmentDeadlines: ["2026-11-22", "2026-12-22", "2026-12-29"]
            ),
            trackedAt: "2026-12-10T00:00:00Z"
        ))
        _ = try walletRepo.enableTrackingAndReminders(
            offerId: multiOffer.id, periodKey: "2026-12", reminderLevel: .normal, now: "2026-12-10T00:00:00Z"
        )
        let enrolledPart = try walletRepo.confirmEnrollment(
            offerId: multiOffer.id, periodKey: "2026-12", state: .enrolled, now: "2026-12-12T00:00:00Z"
        )
        let activeMulti = CalendarPlanner.expandTrackedOccurrences(
            offers: [multiOffer], participations: [enrolledPart], from: dec19, to: decEnd, localTimeZone: tzSH
        )
        #expect(activeMulti.isEmpty)
        let allMulti = CalendarPlanner.expandTrackedOccurrences(
            offers: [multiOffer], participations: [enrolledPart], from: dec19, to: decEnd,
            localTimeZone: tzSH, includeInactiveStates: true
        )
        #expect(allMulti.count == 1)
        #expect(allMulti[0].effectiveState == .enrolled)
    }

    // MARK: - Item 17: Month Boundaries (00:00) & Cross-Timezone Governing Calendar Dates

    @Test("Item 17: 00:00 month-start drops and cross-timezone boundary drops appear in exactly one governing calendar month")
    func testCalendarMidnightAndCrossTimezoneMonthBoundaries() {
        let midnightOffer = OfferRecord(
            id: "offer-item17-mid",
            issuer: "CMB",
            title: "Dec 1 Midnight Drop",
            benefit: "CNY 50",
            category: .timedDrop,
            deadline: "2026-12-31",
            planningRules: OfferPlanningRules(
                enrollmentMode: EnrollmentMode.none,
                dropSchedule: DropSchedule(cadence: .monthly, hour: 0, minute: 0, timezone: "Asia/Shanghai", dayOfMonth: 1)
            ),
            trackedAt: "2026-11-20T00:00:00Z"
        )
        let morningOffer = OfferRecord(
            id: "offer-item17-10am",
            issuer: "BOC",
            title: "Dec 1 10:00 Shanghai Drop",
            benefit: "CNY 30",
            category: .timedDrop,
            deadline: "2026-12-31",
            planningRules: OfferPlanningRules(
                enrollmentMode: EnrollmentMode.none,
                dropSchedule: DropSchedule(cadence: .oneTime, hour: 10, minute: 0, timezone: "Asia/Shanghai", oneTimeDate: CivilDate(year: 2026, month: 12, day: 1))
            ),
            trackedAt: "2026-11-20T00:00:00Z"
        )
        let lateOffer = OfferRecord(
            id: "offer-item17-2330",
            issuer: "ICBC",
            title: "Dec 31 23:30 Shanghai Drop",
            benefit: "CNY 20",
            category: .timedDrop,
            deadline: "2026-12-31",
            planningRules: OfferPlanningRules(
                enrollmentMode: EnrollmentMode.none,
                dropSchedule: DropSchedule(cadence: .oneTime, hour: 23, minute: 30, timezone: "Asia/Shanghai", oneTimeDate: CivilDate(year: 2026, month: 12, day: 31))
            ),
            trackedAt: "2026-11-20T00:00:00Z"
        )
        let offers = [midnightOffer, morningOffer, lateOffer]
        let parts = offers.map {
            ParticipationRecord(offerId: $0.id, periodKey: "2026-12", trackingEnabled: true, reminderLevel: .normal)
        }

        let novSH = CalendarPlanner.planCalendarEvents(offers: offers, participations: parts, entitlements: [], year: 2026, month: 11, localTimeZone: tzSH)
        let decSH = CalendarPlanner.planCalendarEvents(offers: offers, participations: parts, entitlements: [], year: 2026, month: 12, localTimeZone: tzSH)
        let novLA = CalendarPlanner.planCalendarEvents(offers: offers, participations: parts, entitlements: [], year: 2026, month: 11, localTimeZone: tzLA)
        let decLA = CalendarPlanner.planCalendarEvents(offers: offers, participations: parts, entitlements: [], year: 2026, month: 12, localTimeZone: tzLA)
        let decTYO = CalendarPlanner.planCalendarEvents(offers: offers, participations: parts, entitlements: [], year: 2026, month: 12, localTimeZone: tzTYO)
        let janTYO = CalendarPlanner.planCalendarEvents(offers: offers, participations: parts, entitlements: [], year: 2027, month: 1, localTimeZone: tzTYO)

        #expect(!novSH.contains { $0.targetRecordID == "offer-item17-mid" })
        #expect(decSH.contains { $0.targetRecordID == "offer-item17-mid" })

        #expect(!novLA.contains { $0.targetRecordID == "offer-item17-10am" })
        #expect(decLA.contains { $0.targetRecordID == "offer-item17-10am" })

        #expect(decTYO.contains { $0.targetRecordID == "offer-item17-2330" })
        #expect(!janTYO.contains { $0.targetRecordID == "offer-item17-2330" })
    }

    // MARK: - Item 18: Mid-Quiet Reconcile Preserves Deferred 08:00 Reminders

    @Test("Item 18: mid-quiet reconcile at 07:56 keeps deferred 08:00 enrollment, payout, date-only, drop, and personal reminders")
    func testMidQuietReconcilePreservesDeferredReminders() async throws {
        let db = try DatabaseContainer(inMemory: true)
        let offerRepo = OfferRepository(container: db)
        let walletRepo = WalletRepository(container: db)
        let mock = LevelAwareMockNotificationClient()
        let reconciler = NotificationReconciler(offerRepository: offerRepo, walletRepository: walletRepo, client: mock)

        // Quiet 23:00-08:00; daytimeReminderHour = 7 also exercises date-only deferral to 08:00.
        _ = try walletRepo.updateUserProfile(primaryReminderDevice: .iphone, quietStartHour: 23, quietEndHour: 8, daytimeReminderHour: 7)

        let enrollOffer = try offerRepo.insertOffer(OfferRecord(
            id: "offer-item18-enroll",
            issuer: "CMB",
            title: "Early Cutoff",
            benefit: "CNY 100",
            category: .taskCampaign,
            deadline: "2026-12-20T08:30:00+08:00",
            planningRules: OfferPlanningRules(enrollmentMode: .manual, enrollmentDeadline: "2026-12-20T08:30:00+08:00"),
            trackedAt: "2026-12-19T12:00:00Z"
        ))
        _ = try walletRepo.enableTrackingAndReminders(offerId: enrollOffer.id, periodKey: "2026-12", reminderLevel: .normal, now: "2026-12-19T12:00:00Z")

        let personalOffer = try offerRepo.insertOffer(OfferRecord(
            id: "offer-item18-personal",
            issuer: "BOC",
            title: "Personal Quiet Reminder",
            benefit: "CNY 30",
            category: .taskCampaign,
            deadline: "2026-12-25",
            trackedAt: "2026-12-19T12:00:00Z"
        ))
        var personalPart = try walletRepo.enableTrackingAndReminders(offerId: personalOffer.id, periodKey: "2026-12", reminderLevel: .off, now: "2026-12-19T12:00:00Z")
        personalPart = try walletRepo.savePersonalReminder(
            PersonalReminderTime(id: "pr-0730", fireAt: "2026-12-20T07:30:00+08:00", timeZone: "Asia/Shanghai", enabled: true),
            basedOn: personalPart,
            now: "2026-12-19T20:00:00+08:00"
        )

        _ = try walletRepo.grantEntitlements([
            EntitlementRecord(
                id: "ent-item18-payout",
                family: .voucherInstance,
                issuer: "CITIC",
                title: "Promised Cashback",
                valueDisplay: "CNY 50",
                expectedPayoutDeadline: "2026-12-19T07:30:00+08:00",
                state: .promised
            ),
            EntitlementRecord(
                id: "ent-item18-voucher",
                family: .voucherInstance,
                issuer: "ICBC",
                title: "Date-Only Voucher",
                valueDisplay: "CNY 20",
                expiresAt: "2026-12-21",
                state: .available
            ),
        ])

        let night = try iso("2026-12-19T20:00:00+08:00")
        _ = try await reconciler.reconcile(device: .iphone, syncEnabled: true, now: night, localTimeZone: tzSH)
        let beforeIDs = Set(await mock.pendingRequests().map(\.identifier))
        #expect(beforeIDs.contains { $0.hasSuffix(":1h") })
        #expect(beforeIDs.contains("payout:ent-item18-payout:d+1"))
        #expect(beforeIDs.contains("wallet:ent-item18-voucher:1d"))
        #expect(beforeIDs.contains { $0.contains(":personal:pr-0730:at") })

        // Reconcile at 07:56: raw 07:00/07:30 passed, but deferred 08:00 is still in the future.
        let morning0756 = try iso("2026-12-20T07:56:00+08:00")
        let s2 = try await reconciler.reconcile(device: .iphone, syncEnabled: true, now: morning0756, localTimeZone: tzSH)
        let afterIDs = Set(await mock.pendingRequests().map(\.identifier))
        #expect(s2.removedCount == 0)
        #expect(afterIDs == beforeIDs)

        // After 08:01, the 08:00 deferred reminders are no longer desired.
        let morning0801 = try iso("2026-12-20T08:01:00+08:00")
        _ = try await reconciler.reconcile(device: .iphone, syncEnabled: true, now: morning0801, localTimeZone: tzSH)
        let postIDs = Set(await mock.pendingRequests().map(\.identifier))
        #expect(!postIDs.contains { $0.hasSuffix(":1h") })
        #expect(!postIDs.contains("payout:ent-item18-payout:d+1"))
        #expect(!postIDs.contains("wallet:ent-item18-voucher:1d"))
        #expect(!postIDs.contains { $0.contains(":personal:pr-0730:at") })
    }

    // MARK: - Item 19 & S6B: Single Pre-Quiet Alert, Final-Time Personal Dedup & Ineligible Guard

    @Test("Item 19: pre-quiet timed drop delivers once, quiet-deferred personal reminders dedup by final time, and ineligible offers skip personal reminders")
    func testPreQuietSingleDeliveryAndPersonalDedupAndIneligible() async throws {
        let db = try DatabaseContainer(inMemory: true)
        let offerRepo = OfferRepository(container: db)
        let walletRepo = WalletRepository(container: db)
        let mock = LevelAwareMockNotificationClient()
        let reconciler = NotificationReconciler(offerRepository: offerRepo, walletRepository: walletRepo, client: mock)

        let profile = try walletRepo.updateUserProfile(primaryReminderDevice: .iphone, quietStartHour: 23, quietEndHour: 8)
        let midnightDrop = try offerRepo.insertOffer(OfferRecord(
            id: "offer-item19-drop",
            issuer: "SPDB",
            title: "00:00 Drop",
            benefit: "CNY 88",
            category: .timedDrop,
            deadline: "2026-12-31",
            planningRules: OfferPlanningRules(
                enrollmentMode: EnrollmentMode.none,
                dropSchedule: DropSchedule(cadence: .oneTime, hour: 0, minute: 0, timezone: "Asia/Shanghai", oneTimeDate: CivilDate(year: 2026, month: 12, day: 20))
            ),
            trackedAt: "2026-12-19T10:00:00Z"
        ))
        _ = try walletRepo.enableTrackingAndReminders(offerId: midnightDrop.id, periodKey: "2026-12", reminderLevel: .normal, now: "2026-12-19T10:00:00Z")

        _ = try await reconciler.reconcile(device: .iphone, syncEnabled: true, now: try iso("2026-12-19T20:00:00+08:00"), localTimeZone: tzSH)
        let fired1 = mock.simulateDeliver(upTo: try iso("2026-12-19T22:50:00+08:00"))
        #expect(fired1.count == 1)

        // Reconcile at 22:51 after 22:50 alert already fired -> must NOT schedule a 22:59 duplicate!
        _ = try await reconciler.reconcile(device: .iphone, syncEnabled: true, now: try iso("2026-12-19T22:51:00+08:00"), localTimeZone: tzSH)
        #expect(await mock.pendingRequests().isEmpty)
        let fired2 = mock.simulateDeliver(upTo: try iso("2026-12-19T22:59:00+08:00"))
        #expect(fired2.isEmpty)

        // Quiet-hours personal reminder dedup against deferred rule reminder at 08:00.
        let dedupOffer = OfferRecord(
            id: "offer-item19-dedup",
            issuer: "CMB",
            title: "Quiet Dedup",
            benefit: "CNY 50",
            category: .taskCampaign,
            deadline: "2026-12-20T08:30:00+08:00",
            planningRules: OfferPlanningRules(enrollmentMode: .manual, enrollmentDeadline: "2026-12-20T08:30:00+08:00"),
            trackedAt: "2026-12-19T00:00:00Z"
        )
        let dedupPart = ParticipationRecord(
            offerId: dedupOffer.id,
            periodKey: "2026-12",
            trackingEnabled: true,
            reminderLevel: .normal,
            personalReminders: [
                PersonalReminderTime(id: "pr-quiet-1", fireAt: "2026-12-20T07:30:00+08:00", timeZone: "Asia/Shanghai", enabled: true),
            ]
        )
        let now = try iso("2026-12-19T12:00:00+08:00")
        let dedupReminders = CalendarPlanner.planReminders(
            offers: [dedupOffer], participations: [dedupPart], entitlements: [],
            profile: profile, device: .iphone, syncEnabled: true, now: now, localTimeZone: tzSH
        )
        #expect(dedupReminders.count == 1)
        #expect(dedupReminders[0].kind == .trackedDeadline)

        // Ineligible offer (fitOverride == .ineligible) must not schedule personal reminders.
        let ineligOffer = OfferRecord(
            id: "offer-item19-inelig",
            issuer: "SPDB",
            title: "Ineligible Offer",
            benefit: "CNY 30",
            category: .taskCampaign,
            deadline: "2026-12-25",
            fitOverride: .ineligible,
            planningRules: OfferPlanningRules(enrollmentMode: .manual, enrollmentDeadline: "2026-12-25"),
            trackedAt: "2026-12-19T00:00:00Z"
        )
        let ineligPart = ParticipationRecord(
            offerId: ineligOffer.id,
            periodKey: "2026-12",
            trackingEnabled: true,
            reminderLevel: .normal,
            personalReminders: [
                PersonalReminderTime(id: "pr-inelig", fireAt: "2026-12-22T11:00:00+08:00", timeZone: "Asia/Shanghai", enabled: true),
            ]
        )
        let ineligReminders = CalendarPlanner.planReminders(
            offers: [ineligOffer], participations: [ineligPart], entitlements: [],
            profile: profile, device: .iphone, syncEnabled: true, now: now, localTimeZone: tzSH
        )
        #expect(ineligReminders.isEmpty)
    }

    // MARK: - Item 20: Reconciler isMustGrab Upgrade/Downgrade Diff With Stable Identity

    @Test("Item 20: reconciler updates system request on normal<->mustGrab transitions while preserving stableID")
    func testReconcilerMustGrabDiffAndStableIdentity() async throws {
        let db = try DatabaseContainer(inMemory: true)
        let offerRepo = OfferRepository(container: db)
        let walletRepo = WalletRepository(container: db)
        let mockPhone = LevelAwareMockNotificationClient(reportMustGrabInSnapshot: true)
        let mockLegacyPhone = LevelAwareMockNotificationClient(reportMustGrabInSnapshot: false)
        let recPhone = NotificationReconciler(offerRepository: offerRepo, walletRepository: walletRepo, client: mockPhone)
        let recLegacy = NotificationReconciler(offerRepository: offerRepo, walletRepository: walletRepo, client: mockLegacyPhone)

        _ = try walletRepo.updateUserProfile(primaryReminderDevice: .auto, quietStartHour: 23, quietEndHour: 8)
        let dropOffer = try offerRepo.insertOffer(OfferRecord(
            id: "offer-item20-drop",
            issuer: "CMB",
            title: "14:00 Drop",
            benefit: "CNY 100",
            category: .timedDrop,
            deadline: "2026-12-31",
            planningRules: OfferPlanningRules(
                enrollmentMode: EnrollmentMode.none,
                dropSchedule: DropSchedule(cadence: .oneTime, hour: 14, minute: 0, timezone: "Asia/Shanghai", oneTimeDate: CivilDate(year: 2026, month: 12, day: 20))
            ),
            trackedAt: "2026-12-19T00:00:00Z"
        ))
        _ = try walletRepo.enableTrackingAndReminders(offerId: dropOffer.id, periodKey: "2026-12", reminderLevel: .normal, now: "2026-12-19T00:00:00Z")

        let now = try iso("2026-12-19T12:00:00+08:00")
        _ = try await recPhone.reconcile(device: .iphone, syncEnabled: true, now: now, localTimeZone: tzSH)
        _ = try await recLegacy.reconcile(device: .iphone, syncEnabled: true, now: now, localTimeZone: tzSH)
        let dropID = try #require(mockPhone.stored.keys.first { $0.contains(":drop:") })
        #expect(mockPhone.stored[dropID]?.isMustGrab == false)

        // Upgrade .normal -> .mustGrab: same stableID, rescheduled with isMustGrab == true.
        _ = try walletRepo.setReminderLevel(offerId: dropOffer.id, periodKey: "2026-12", level: .mustGrab, now: "2026-12-19T12:01:00Z")
        mockPhone.resetLog()
        mockLegacyPhone.resetLog()
        let upSummary = try await recPhone.reconcile(device: .iphone, syncEnabled: true, now: now, localTimeZone: tzSH)
        _ = try await recLegacy.reconcile(device: .iphone, syncEnabled: true, now: now, localTimeZone: tzSH)
        #expect(upSummary.addedCount == 1)
        #expect(upSummary.unchangedCount == 0)
        #expect(mockPhone.stored[dropID]?.isMustGrab == true)
        #expect(mockLegacyPhone.stored[dropID]?.isMustGrab == true)

        // Steady state while .mustGrab: unchanged.
        mockPhone.resetLog()
        let steadySummary = try await recPhone.reconcile(device: .iphone, syncEnabled: true, now: now, localTimeZone: tzSH)
        #expect(steadySummary.addedCount == 0)
        #expect(steadySummary.unchangedCount == 1)

        // Downgrade .mustGrab -> .normal: same stableID, rescheduled with isMustGrab == false.
        _ = try walletRepo.setReminderLevel(offerId: dropOffer.id, periodKey: "2026-12", level: .normal, now: "2026-12-19T12:02:00Z")
        mockPhone.resetLog()
        let downSummary = try await recPhone.reconcile(device: .iphone, syncEnabled: true, now: now, localTimeZone: tzSH)
        #expect(downSummary.addedCount == 1)
        #expect(downSummary.unchangedCount == 0)
        #expect(mockPhone.stored[dropID]?.isMustGrab == false)
    }

    // MARK: - Item 21: Airline Account Isolation From Non-Airline Wallet Expiry Path

    @Test("Item 21: points/miles accounts with account-level expiresAt never double-count or leak stale/calibrated wallet expiry")
    func testAirlineAccountExcludedFromGenericWalletExpiry() throws {
        let now = try iso("2026-12-15T09:00:00+08:00")
        let profile = UserProfileRecord(primaryReminderDevice: .iphone, daytimeReminderHour: 10)

        let healthyAir = EntitlementRecord(
            id: "air-item21",
            family: .pointsMilesAccount,
            issuer: "China Eastern",
            title: "Eastern Miles",
            valueDisplay: "30,000 miles",
            expiresAt: "2026-12-20",
            buckets: [
                EntitlementBucket(label: "Dec 20 Batch", quantity: ScaledQuantity(minorUnits: 300_000, unit: .miles), expiresAt: CivilDate(year: 2026, month: 12, day: 20), kind: .redeemableExpiry),
            ],
            airlineMetadata: AirlineMetadata(programName: "Eastern Miles", accountTimeZone: "Asia/Shanghai")
        )
        let pendingHealthy = PendingActionPlanner.plan(offers: [], participations: [], entitlements: [healthyAir], device: .iphone, now: now, localTimeZone: tzSH)
        let calHealthy = CalendarPlanner.planCalendarEvents(offers: [], participations: [], entitlements: [healthyAir], year: 2026, month: 12, localTimeZone: tzSH)
        let remHealthy = CalendarPlanner.planReminders(offers: [], participations: [], entitlements: [healthyAir], profile: profile, device: .iphone, syncEnabled: true, now: now, localTimeZone: tzSH)
        #expect(pendingHealthy.badgeCount == 1)
        #expect(pendingHealthy.items.allSatisfy { $0.identity.stableID.hasPrefix("airline:") })
        #expect(calHealthy.count == 1)
        #expect(remHealthy.count == 1)

        // Stale login with account-level expiresAt -> zero items across all surfaces.
        var staleAir = healthyAir
        var staleMeta = staleAir.airlineMetadata
        staleMeta.sessionNeedsReauth = true
        staleAir.airlineMetadata = staleMeta
        #expect(PendingActionPlanner.plan(offers: [], participations: [], entitlements: [staleAir], device: .iphone, now: now, localTimeZone: tzSH).badgeCount == 0)
        #expect(CalendarPlanner.planCalendarEvents(offers: [], participations: [], entitlements: [staleAir], year: 2026, month: 12, localTimeZone: tzSH).isEmpty)
        #expect(CalendarPlanner.planReminders(offers: [], participations: [], entitlements: [staleAir], profile: profile, device: .iphone, syncEnabled: true, now: now, localTimeZone: tzSH).isEmpty)

        // Account-level expiresAt without verified expiry batches -> zero events.
        let totalOnlyAir = EntitlementRecord(
            id: "air-item21-nobatch",
            family: .pointsMilesAccount,
            issuer: "Air China",
            title: "PhoenixMiles",
            valueDisplay: "10,000 miles",
            expiresAt: "2026-12-20",
            buckets: []
        )
        #expect(PendingActionPlanner.plan(offers: [], participations: [], entitlements: [totalOnlyAir], device: .iphone, now: now, localTimeZone: tzSH).badgeCount == 0)
        #expect(CalendarPlanner.planReminders(offers: [], participations: [], entitlements: [totalOnlyAir], profile: profile, device: .iphone, syncEnabled: true, now: now, localTimeZone: tzSH).isEmpty)
    }

    // MARK: - Item 22: Quota Exhaustion Across Periods & Historical Confirmed Preservation

    @Test("Item 22: quota exhaustion preserves confirmed historical occurrences on Calendar and aggregates total/yearly/quarterly caps via reusable helper")
    func testQuotaExhaustionPreservesConfirmedAndCountsAcrossPeriods() throws {
        let friOffer = OfferRecord(
            id: "offer-item22-fri",
            issuer: "CMB",
            title: "Friday Cap 1/Month",
            benefit: "CNY 25",
            category: .timedDrop,
            deadline: "2026-12-31",
            planningRules: OfferPlanningRules(
                enrollmentMode: EnrollmentMode.none,
                periodQuota: PeriodQuota(count: 1, period: .monthly),
                dropSchedule: DropSchedule(cadence: .weekly, hour: 10, minute: 0, timezone: "Asia/Shanghai", weekdays: [5])
            ),
            trackedAt: "2026-12-01T00:00:00Z"
        )
        var friPart = ParticipationRecord(offerId: friOffer.id, periodKey: "2026-12", trackingEnabled: true, reminderLevel: .normal, quotaUseIds: ["use-dec4"])
        let dec4ID = OccurrenceIdentity(participationID: friPart.id, offerID: friOffer.id, periodKey: "2026-12", kind: .timedDrop, slotKey: "2026-12-04@10:00")
        friPart.setOccurrenceState(.enrolled, for: dec4ID, now: "2026-12-03T10:00:00+08:00")

        let calDec = CalendarPlanner.planCalendarEvents(offers: [friOffer], participations: [friPart], entitlements: [], year: 2026, month: 12, localTimeZone: tzSH)
        let pendDec = PendingActionPlanner.plan(offers: [friOffer], participations: [friPart], entitlements: [], device: .mac, now: try iso("2026-12-10T09:00:00+08:00"), localTimeZone: tzSH)
        #expect(calDec.count == 1)
        #expect(calDec[0].localDate == CivilDate(year: 2026, month: 12, day: 4))
        #expect(calDec[0].subtitle == "已报名")
        #expect(pendDec.badgeCount == 0)

        // Cross-period QuotaPeriod.total (2 uses across Nov + Dec -> exhausted, even if Nov is inactive).
        let totalOffer = OfferRecord(
            id: "offer-item22-total",
            issuer: "BOC",
            title: "Win Twice Overall",
            benefit: "CNY 100",
            category: .timedDrop,
            deadline: "2026-12-31",
            planningRules: OfferPlanningRules(
                enrollmentMode: EnrollmentMode.none,
                periodQuota: PeriodQuota(count: 2, period: .total),
                dropSchedule: DropSchedule(cadence: .weekly, hour: 10, minute: 0, timezone: "Asia/Shanghai", weekdays: [5])
            ),
            trackedAt: "2026-11-01T00:00:00Z"
        )
        let novPart = ParticipationRecord(offerId: totalOffer.id, periodKey: "2026-11", enrollmentState: .enrolled, trackingEnabled: false, quotaUseIds: ["total-use-1"])
        let decPart = ParticipationRecord(offerId: totalOffer.id, periodKey: "2026-12", trackingEnabled: true, reminderLevel: .normal, quotaUseIds: ["total-use-2"])
        let otherCardPart = ParticipationRecord(offerId: totalOffer.id, periodKey: "2026-11", subjectHoldingId: "card-2", trackingEnabled: true, quotaUseIds: ["other-card-use"])

        #expect(CalendarPlanner.quotaUseCount(for: decPart, quota: PeriodQuota(count: 2, period: .total), participations: [novPart, decPart, otherCardPart]) == 2)
        #expect(CalendarPlanner.isQuotaExhausted(for: decPart, quota: PeriodQuota(count: 2, period: .total), participations: [novPart, decPart, otherCardPart]))
        #expect(!CalendarPlanner.isQuotaExhausted(for: otherCardPart, quota: PeriodQuota(count: 2, period: .total), participations: [novPart, decPart, otherCardPart]))

        let totalOcc = CalendarPlanner.expandTrackedOccurrences(
            offers: [totalOffer], participations: [novPart, decPart],
            from: try iso("2026-12-10T09:00:00+08:00"), to: try iso("2026-12-31T23:59:59+08:00"), localTimeZone: tzSH
        )
        #expect(totalOcc.isEmpty)

        // Yearly & quarterly scope aggregation + duplicate use ID deduplication.
        let octPart = ParticipationRecord(offerId: "o-q", periodKey: "2026-10", quotaUseIds: ["u1", "shared"])
        let decQPart = ParticipationRecord(offerId: "o-q", periodKey: "2026-12", quotaUseIds: ["shared"])
        let sepPart = ParticipationRecord(offerId: "o-q", periodKey: "2026-09", quotaUseIds: ["u-q3"])
        let priorYearPart = ParticipationRecord(offerId: "o-q", periodKey: "2025-12", quotaUseIds: ["u-2025"])
        let allQ = [octPart, decQPart, sepPart, priorYearPart]
        #expect(CalendarPlanner.quotaUseCount(for: decQPart, quota: PeriodQuota(count: 2, period: .quarterly), participations: allQ) == 2)
        #expect(CalendarPlanner.quotaUseCount(for: decQPart, quota: PeriodQuota(count: 3, period: .yearly), participations: allQ) == 3)
        #expect(CalendarPlanner.quotaUseCount(for: decQPart, quota: PeriodQuota(count: 4, period: .total), participations: allQ) == 4)
        #expect(CalendarPlanner.quotaUseCount(for: decQPart, quota: PeriodQuota(count: 2, period: .monthly), participations: allQ) == 1)
    }
}
