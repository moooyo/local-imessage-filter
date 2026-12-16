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

    func seed(_ snapshots: [PendingNotificationSnapshot]) {
        lock.withLock {
            for snap in snapshots {
                stored[snap.identifier] = (snap, snap.isMustGrab)
            }
        }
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
            now: dec19, localTimeZone: tzSH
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
            now: try iso("2026-12-18T17:00:00+08:00"), localTimeZone: tzSH
        )
        let afterCutoff = PendingActionPlanner.plan(
            offers: [sameDayOffer], participations: [sameDayPart], entitlements: [],
            now: try iso("2026-12-18T19:00:00+08:00"), localTimeZone: tzSH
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
        _ = try walletRepo.updateUserProfile(quietStartHour: 23, quietEndHour: 8, daytimeReminderHour: 7)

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
        _ = try await reconciler.reconcile(now: night, localTimeZone: tzSH)
        let beforeIDs = Set(await mock.pendingRequests().map(\.identifier))
        #expect(beforeIDs.contains { $0.hasSuffix(":1h") })
        #expect(beforeIDs.contains("payout:ent-item18-payout:d+1"))
        #expect(beforeIDs.contains("wallet:ent-item18-voucher:1d"))
        #expect(beforeIDs.contains { $0.contains(":personal:pr-0730:at") })

        // Reconcile at 07:56: raw 07:00/07:30 passed, but deferred 08:00 is still in the future.
        let morning0756 = try iso("2026-12-20T07:56:00+08:00")
        let s2 = try await reconciler.reconcile(now: morning0756, localTimeZone: tzSH)
        let afterIDs = Set(await mock.pendingRequests().map(\.identifier))
        #expect(s2.removedCount == 0)
        #expect(afterIDs == beforeIDs)

        // After 08:01, the 08:00 deferred reminders are no longer desired.
        let morning0801 = try iso("2026-12-20T08:01:00+08:00")
        _ = try await reconciler.reconcile(now: morning0801, localTimeZone: tzSH)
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

        let profile = try walletRepo.updateUserProfile(quietStartHour: 23, quietEndHour: 8)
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

        _ = try await reconciler.reconcile(now: try iso("2026-12-19T20:00:00+08:00"), localTimeZone: tzSH)
        let fired1 = mock.simulateDeliver(upTo: try iso("2026-12-19T22:50:00+08:00"))
        #expect(fired1.count == 1)

        // Reconcile at 22:51 after 22:50 alert already fired -> must NOT schedule a 22:59 duplicate!
        _ = try await reconciler.reconcile(now: try iso("2026-12-19T22:51:00+08:00"), localTimeZone: tzSH)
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
            profile: profile, now: now, localTimeZone: tzSH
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
            profile: profile, now: now, localTimeZone: tzSH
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

        _ = try walletRepo.updateUserProfile(quietStartHour: 23, quietEndHour: 8)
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
        _ = try await recPhone.reconcile(now: now, localTimeZone: tzSH)
        _ = try await recLegacy.reconcile(now: now, localTimeZone: tzSH)
        let dropID = try #require(mockPhone.stored.keys.first { $0.contains(":drop:") })
        #expect(mockPhone.stored[dropID]?.isMustGrab == false)

        // Upgrade .normal -> .mustGrab: same stableID, rescheduled with isMustGrab == true.
        _ = try walletRepo.setReminderLevel(offerId: dropOffer.id, periodKey: "2026-12", level: .mustGrab, now: "2026-12-19T12:01:00Z")
        mockPhone.resetLog()
        mockLegacyPhone.resetLog()
        let upSummary = try await recPhone.reconcile(now: now, localTimeZone: tzSH)
        _ = try await recLegacy.reconcile(now: now, localTimeZone: tzSH)
        #expect(upSummary.addedCount == 1)
        #expect(upSummary.unchangedCount == 0)
        #expect(mockPhone.stored[dropID]?.isMustGrab == true)
        #expect(mockLegacyPhone.stored[dropID]?.isMustGrab == true)

        // Steady state while .mustGrab: unchanged.
        mockPhone.resetLog()
        let steadySummary = try await recPhone.reconcile(now: now, localTimeZone: tzSH)
        #expect(steadySummary.addedCount == 0)
        #expect(steadySummary.unchangedCount == 1)

        // Downgrade .mustGrab -> .normal: same stableID, rescheduled with isMustGrab == false.
        _ = try walletRepo.setReminderLevel(offerId: dropOffer.id, periodKey: "2026-12", level: .normal, now: "2026-12-19T12:02:00Z")
        mockPhone.resetLog()
        let downSummary = try await recPhone.reconcile(now: now, localTimeZone: tzSH)
        #expect(downSummary.addedCount == 1)
        #expect(downSummary.unchangedCount == 0)
        #expect(mockPhone.stored[dropID]?.isMustGrab == false)
    }

    // MARK: - Item 21: Airline Account Isolation From Non-Airline Wallet Expiry Path

    @Test("Item 21: points/miles accounts with account-level expiresAt never double-count or leak stale/calibrated wallet expiry")
    func testAirlineAccountExcludedFromGenericWalletExpiry() throws {
        let now = try iso("2026-12-15T09:00:00+08:00")
        let profile = UserProfileRecord(daytimeReminderHour: 10)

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
        let pendingHealthy = PendingActionPlanner.plan(offers: [], participations: [], entitlements: [healthyAir], now: now, localTimeZone: tzSH)
        let calHealthy = CalendarPlanner.planCalendarEvents(offers: [], participations: [], entitlements: [healthyAir], year: 2026, month: 12, localTimeZone: tzSH)
        let remHealthy = CalendarPlanner.planReminders(offers: [], participations: [], entitlements: [healthyAir], profile: profile, now: now, localTimeZone: tzSH)
        #expect(pendingHealthy.badgeCount == 1)
        #expect(pendingHealthy.items.allSatisfy { $0.identity.stableID.hasPrefix("airline:") })
        #expect(calHealthy.count == 1)
        #expect(remHealthy.count == 1)

        // Stale login with account-level expiresAt -> zero items across all surfaces.
        var staleAir = healthyAir
        var staleMeta = staleAir.airlineMetadata
        staleMeta.sessionNeedsReauth = true
        staleAir.airlineMetadata = staleMeta
        #expect(PendingActionPlanner.plan(offers: [], participations: [], entitlements: [staleAir], now: now, localTimeZone: tzSH).badgeCount == 0)
        #expect(CalendarPlanner.planCalendarEvents(offers: [], participations: [], entitlements: [staleAir], year: 2026, month: 12, localTimeZone: tzSH).isEmpty)
        #expect(CalendarPlanner.planReminders(offers: [], participations: [], entitlements: [staleAir], profile: profile, now: now, localTimeZone: tzSH).isEmpty)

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
        #expect(PendingActionPlanner.plan(offers: [], participations: [], entitlements: [totalOnlyAir], now: now, localTimeZone: tzSH).badgeCount == 0)
        #expect(CalendarPlanner.planReminders(offers: [], participations: [], entitlements: [totalOnlyAir], profile: profile, now: now, localTimeZone: tzSH).isEmpty)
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
        let pendDec = PendingActionPlanner.plan(offers: [friOffer], participations: [friPart], entitlements: [], now: try iso("2026-12-10T09:00:00+08:00"), localTimeZone: tzSH)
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

        let index = CalendarPlanner.makeQuotaIndex(offers: [totalOffer], participations: [novPart, decPart, otherCardPart])
        let cap = PeriodQuota(count: 2, period: .total)
        #expect(index.count(for: decPart, quota: cap) == 2)
        #expect(index.isExhausted(for: decPart, quota: cap))
        #expect(!index.isExhausted(for: otherCardPart, quota: cap))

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
        #expect(quotaUseCount(for: decQPart, quota: PeriodQuota(count: 2, period: .quarterly), participations: allQ) == 2)
        #expect(quotaUseCount(for: decQPart, quota: PeriodQuota(count: 3, period: .yearly), participations: allQ) == 3)
        #expect(quotaUseCount(for: decQPart, quota: PeriodQuota(count: 4, period: .total), participations: allQ) == 4)
        #expect(quotaUseCount(for: decQPart, quota: PeriodQuota(count: 2, period: .monthly), participations: allQ) == 1)
    }

    // MARK: - Group 21: Cross-Timezone Date-Only Enrollment Deadline & Quiet-Hour Revalidation

    @Test("Group 21: date-only enrollment deadlines evaluate in governing time zone both eastbound and westbound, and quiet-hour deferral rechecks governing expiry")
    func testCrossTimezoneDateOnlyEnrollmentAndQuietDeferral() throws {
        let tzHST = TimeZone(identifier: "Pacific/Honolulu")!
        let tzNY = TimeZone(identifier: "America/New_York")!

        // 1A: China offer (govTZ = Asia/Shanghai), date-only enrollmentDeadline = 2026-12-20.
        // At 2026-12-20T18:00:00Z => 2026-12-21 02:00 +08:00 (expired in SH), 2026-12-20 10:00 -08:00 (LA).
        let cnOffer = OfferRecord(
            id: "offer-g21-cn",
            issuer: "CMB",
            title: "CN Date-Only Signup",
            benefit: "CNY 100",
            category: .taskCampaign,
            deadline: "2026-12-20",
            planningRules: OfferPlanningRules(enrollmentMode: .manual, enrollmentDeadline: "2026-12-20"),
            trackedAt: "2026-12-10T00:00:00Z"
        )
        let cnPart = ParticipationRecord(offerId: cnOffer.id, periodKey: "2026-12", trackingEnabled: true, reminderLevel: .normal)
        let nowAfterCNExpiry = try iso("2026-12-20T18:00:00Z")

        let occLA = CalendarPlanner.expandTrackedOccurrences(
            offers: [cnOffer], participations: [cnPart],
            from: nowAfterCNExpiry, to: nowAfterCNExpiry.addingTimeInterval(7 * 86_400),
            localTimeZone: tzLA
        )
        let pendingLA = PendingActionPlanner.plan(
            offers: [cnOffer], participations: [cnPart], entitlements: [],
            now: nowAfterCNExpiry, localTimeZone: tzLA
        )
        #expect(occLA.isEmpty)
        #expect(pendingLA.badgeCount == 0)

        // Quiet-hour deferral in Honolulu (UTC-10, quiet 23-08, daytimeHour=23):
        // 1d lead (Dec 19 23:00 HST) defers to Dec 20 08:00 HST = Dec 21 02:00 +08:00 (2h past SH expiry) -> dropped!
        let hstProfile = UserProfileRecord(quietStartHour: 23, quietEndHour: 8, daytimeReminderHour: 23)
        let remHST = CalendarPlanner.planReminders(
            offers: [cnOffer], participations: [cnPart], entitlements: [],
            profile: hstProfile, now: try iso("2026-12-19T00:00:00Z"), localTimeZone: tzHST
        )
        #expect(remHST.isEmpty)

        // 1B: US offer (dropSchedule.timezone = America/New_York), date-only enrollmentDeadline = 2026-12-20.
        // At 2026-12-20T18:00:00Z => NY is Dec 20 13:00 EST (11h open!), SH is Dec 21 02:00 CST.
        let usOffer = OfferRecord(
            id: "offer-g21-us",
            issuer: "Chase",
            title: "US Date-Only Signup + Drop",
            benefit: "$50",
            category: .timedDrop,
            deadline: "2026-12-25",
            planningRules: OfferPlanningRules(
                enrollmentMode: .manual,
                enrollmentDeadline: "2026-12-20",
                dropSchedule: DropSchedule(cadence: .oneTime, hour: 10, minute: 0, timezone: "America/New_York", oneTimeDate: CivilDate(year: 2026, month: 12, day: 22))
            ),
            trackedAt: "2026-12-10T00:00:00Z"
        )
        let usPart = ParticipationRecord(offerId: usOffer.id, periodKey: "2026-12", trackingEnabled: true, reminderLevel: .normal)
        let usPendingNY = PendingActionPlanner.plan(offers: [usOffer], participations: [usPart], entitlements: [], now: nowAfterCNExpiry, localTimeZone: tzNY)
        let usPendingSH = PendingActionPlanner.plan(offers: [usOffer], participations: [usPart], entitlements: [], now: nowAfterCNExpiry, localTimeZone: tzSH)
        let usEnrollNY = usPendingNY.items.filter { $0.identity.stableID.contains(":enrollment:") }
        let usEnrollSH = usPendingSH.items.filter { $0.identity.stableID.contains(":enrollment:") }
        #expect(usEnrollNY.count == 1)
        #expect(usEnrollSH.count == 1)
        #expect(usEnrollSH.first?.governingTimeZoneID == "America/New_York")

        // Stale date-only confirmation rejected once expired in governing zone (SH), allowed while open in NY.
        let db = try DatabaseContainer(inMemory: true)
        let offerRepo = OfferRepository(container: db)
        let walletRepo = WalletRepository(container: db)
        _ = try offerRepo.insertOffer(cnOffer)
        _ = try offerRepo.insertOffer(usOffer)
        let storedCN = try walletRepo.enableTrackingAndReminders(offerId: cnOffer.id, periodKey: "2026-12", now: "2026-12-10T00:00:00Z")
        let storedUS = try walletRepo.enableTrackingAndReminders(offerId: usOffer.id, periodKey: "2026-12", now: "2026-12-10T00:00:00Z")
        let cnSlot = OccurrenceIdentity(participationID: storedCN.id, offerID: cnOffer.id, periodKey: "2026-12", kind: .enrollmentWindow, slotKey: "2026-12-20")
        let usSlot = OccurrenceIdentity(participationID: storedUS.id, offerID: usOffer.id, periodKey: "2026-12", kind: .enrollmentWindow, slotKey: "2026-12-20")
        #expect(throws: WriteConflict.stale(cnSlot.stateKey)) {
            try walletRepo.changeOccurrence(cnSlot, to: .enrolled, basedOn: storedCN, now: "2026-12-20T18:00:00Z")
        }
        let confirmedUS = try walletRepo.changeOccurrence(usSlot, to: .enrolled, basedOn: storedUS, now: "2026-12-20T18:00:00Z")
        #expect(confirmedUS.occurrenceState(for: usSlot)?.status == .enrolled)
    }

    // MARK: - Group 22: PeriodQuota Exhaustion Suppresses Future Enrollment Windows & Blocks Confirmation

    @Test("Group 22: quota exhaustion suppresses future enrollment windows across all surfaces, blocks stale confirmation, and preserves historical/unsettled records")
    func testQuotaExhaustionSuppressesEnrollmentAndBlocksConfirmation() throws {
        let db = try DatabaseContainer(inMemory: true)
        let offerRepo = OfferRepository(container: db)
        let walletRepo = WalletRepository(container: db)

        // 2A: Days 1, 11, 21 — monthly cap 1 exhausted on Dec 1.
        let multiDayOffer = try offerRepo.insertOffer(OfferRecord(
            id: "offer-g22-days11121",
            issuer: "BOC",
            title: "Days 1/11/21 One Monthly Claim",
            benefit: "CNY 30",
            category: .taskCampaign,
            deadline: "2026-12-31",
            planningRules: OfferPlanningRules(
                enrollmentMode: .manual,
                enrollmentDeadline: "2026-12-01",
                additionalEnrollmentDeadlines: ["2026-12-11", "2026-12-21"],
                periodQuota: PeriodQuota(count: 1, period: .monthly)
            ),
            trackedAt: "2026-12-01T00:00:00Z"
        ))
        var p2a = try walletRepo.enableTrackingAndReminders(offerId: multiDayOffer.id, periodKey: "2026-12", reminderLevel: .normal, now: "2026-12-01T00:00:00Z")
        let dec1ID = OccurrenceIdentity(participationID: p2a.id, offerID: multiDayOffer.id, periodKey: "2026-12", kind: .enrollmentWindow, slotKey: "2026-12-01")
        let dec11ID = OccurrenceIdentity(participationID: p2a.id, offerID: multiDayOffer.id, periodKey: "2026-12", kind: .enrollmentWindow, slotKey: "2026-12-11")
        p2a = try walletRepo.changeOccurrence(dec1ID, to: .enrolled, basedOn: p2a, now: "2026-12-01T08:00:00+08:00")
        p2a = try walletRepo.recordPeriodQuotaUse(offerId: multiDayOffer.id, periodKey: "2026-12", useActionId: "win-dec1", now: "2026-12-01T12:00:00Z")

        let nowDec10 = try iso("2026-12-10T09:00:00+08:00")
        let profile = UserProfileRecord(daytimeReminderHour: 10)
        #expect(CalendarPlanner.expandTrackedOccurrences(offers: [multiDayOffer], participations: [p2a], from: nowDec10, to: try iso("2026-12-31T23:59:59+08:00"), localTimeZone: tzSH).isEmpty)
        #expect(PendingActionPlanner.plan(offers: [multiDayOffer], participations: [p2a], entitlements: [], now: nowDec10, windowDays: 14, localTimeZone: tzSH).badgeCount == 0)
        #expect(CalendarPlanner.planReminders(offers: [multiDayOffer], participations: [p2a], entitlements: [], profile: profile, now: nowDec10, localTimeZone: tzSH).isEmpty)

        // Calendar preserves historical confirmed Dec 1 while suppressing unconfirmed Dec 11 & Dec 21.
        let cal2a = CalendarPlanner.planCalendarEvents(offers: [multiDayOffer], participations: [p2a], entitlements: [], year: 2026, month: 12, localTimeZone: tzSH)
        #expect(cal2a.map(\.localDate) == [CivilDate(year: 2026, month: 12, day: 1)])
        #expect(cal2a.first?.subtitle == "已报名")

        // Stale confirmation of Dec 11 must be blocked.
        #expect(throws: WriteConflict.inactive) {
            try walletRepo.changeOccurrence(dec11ID, to: .enrolled, basedOn: p2a, now: "2026-12-10T09:00:00+08:00")
        }

        // 2B: Hybrid campaign with total cap 2 exhausted across Oct + Nov suppresses BOTH enrollment and drops while keeping unsettled claimable entitlement.
        let hybridOffer = try offerRepo.insertOffer(OfferRecord(
            id: "offer-g22-hybrid-total",
            issuer: "CMB",
            title: "Enroll + Drop Win Twice Overall",
            benefit: "CNY 100",
            category: .timedDrop,
            deadline: "2026-12-31",
            planningRules: OfferPlanningRules(
                enrollmentMode: .manual,
                enrollmentDeadline: "2026-12-15",
                periodQuota: PeriodQuota(count: 2, period: .total),
                dropSchedule: DropSchedule(cadence: .weekly, hour: 10, minute: 0, timezone: "Asia/Shanghai", weekdays: [5])
            ),
            trackedAt: "2026-10-01T00:00:00Z"
        ))
        _ = try walletRepo.enableTrackingAndReminders(offerId: hybridOffer.id, periodKey: "2026-10", now: "2026-10-01T00:00:00Z")
        let octPart = try walletRepo.recordPeriodQuotaUse(offerId: hybridOffer.id, periodKey: "2026-10", useActionId: "win-oct", now: "2026-10-05T00:00:00Z")
        _ = try walletRepo.enableTrackingAndReminders(offerId: hybridOffer.id, periodKey: "2026-11", now: "2026-11-01T00:00:00Z")
        let novPart = try walletRepo.recordPeriodQuotaUse(offerId: hybridOffer.id, periodKey: "2026-11", useActionId: "win-nov", now: "2026-11-05T00:00:00Z")
        let decPart = try walletRepo.enableTrackingAndReminders(offerId: hybridOffer.id, periodKey: "2026-12", reminderLevel: .normal, now: "2026-12-01T00:00:00Z")
        let unsettledNovClaim = EntitlementRecord(
            id: "ent-g22-nov-claim",
            family: .voucherInstance,
            issuer: "CMB",
            title: "Nov Claimable Award",
            valueDisplay: "CNY 100",
            linkedOfferId: hybridOffer.id,
            periodKey: "2026-11",
            expiresAt: "2026-12-15",
            state: .claimable
        )

        #expect(CalendarPlanner.expandTrackedOccurrences(offers: [hybridOffer], participations: [octPart, novPart, decPart], from: nowDec10, to: try iso("2026-12-31T23:59:59+08:00"), localTimeZone: tzSH).isEmpty)
        let pending2b = PendingActionPlanner.plan(offers: [hybridOffer], participations: [octPart, novPart, decPart], entitlements: [unsettledNovClaim], now: nowDec10, localTimeZone: tzSH)
        #expect(pending2b.items.map(\.identity) == [.walletExpiry(entitlementID: unsettledNovClaim.id)])
        #expect(CalendarPlanner.planReminders(offers: [hybridOffer], participations: [octPart, novPart, decPart], entitlements: [], profile: profile, now: nowDec10, localTimeZone: tzSH).isEmpty)

        let decEnrollID = OccurrenceIdentity(participationID: decPart.id, offerID: hybridOffer.id, periodKey: "2026-12", kind: .enrollmentWindow, slotKey: "2026-12-15")
        #expect(throws: WriteConflict.inactive) {
            try walletRepo.changeOccurrence(decEnrollID, to: .enrolled, basedOn: decPart, now: "2026-12-10T09:00:00+08:00")
        }
    }

    // MARK: - Group 23: Weekly/Daily Quota Scoping & Weekly/Daily PeriodKey Bounding

    @Test("Group 23: weekly/daily quotas never over-suppress undated monthly uses, scope dated uses to exact week/day, and bound ISO week/day period keys without unbounded fallback")
    func testWeeklyDailyQuotaScopingAndPeriodKeyBounding() throws {
        let weeklyOffer = OfferRecord(
            id: "offer-g23-weekly",
            issuer: "SPDB",
            title: "Fridays 10:00 Once Weekly",
            benefit: "CNY 20",
            category: .timedDrop,
            deadline: "2027-01-31",
            planningRules: OfferPlanningRules(
                enrollmentMode: EnrollmentMode.none,
                periodQuota: PeriodQuota(count: 1, period: .weekly),
                dropSchedule: DropSchedule(cadence: .weekly, hour: 10, minute: 0, timezone: "Asia/Shanghai", weekdays: [5])
            ),
            trackedAt: "2026-12-01T00:00:00Z"
        )
        let nowDec10 = try iso("2026-12-10T09:00:00+08:00")
        let decEnd = try iso("2026-12-31T23:59:59+08:00")

        // 4A: Undated quotaUseId on monthly "2026-12" must NOT exhaust all remaining Fridays under .weekly cap.
        let undatedPart = ParticipationRecord(offerId: weeklyOffer.id, periodKey: "2026-12", trackingEnabled: true, reminderLevel: .normal, quotaUseIds: ["use-dec4"])
        let occ4a = CalendarPlanner.expandTrackedOccurrences(offers: [weeklyOffer], participations: [undatedPart], from: nowDec10, to: decEnd, localTimeZone: tzSH)
        let pend4a = PendingActionPlanner.plan(offers: [weeklyOffer], participations: [undatedPart], entitlements: [], now: nowDec10, localTimeZone: tzSH)
        let rem4a = CalendarPlanner.planReminders(offers: [weeklyOffer], participations: [undatedPart], entitlements: [], profile: UserProfileRecord(), now: nowDec10, localTimeZone: tzSH)
        #expect(occ4a.map(\.localDate.isoString) == ["2026-12-11", "2026-12-18", "2026-12-25"])
        #expect(pend4a.badgeCount == 1)
        #expect(rem4a.count == 3)

        // Dated weekly quota use on Mon Dec 7 (2026-W50) via recordPeriodQuotaUse suppresses Fri Dec 11 (W50) only, keeping W51/W52 open!
        let db = try DatabaseContainer(inMemory: true)
        let offerRepo = OfferRepository(container: db)
        let walletRepo = WalletRepository(container: db)
        _ = try offerRepo.insertOffer(weeklyOffer)
        var datedPart = try walletRepo.enableTrackingAndReminders(offerId: weeklyOffer.id, periodKey: "2026-12", reminderLevel: .normal, now: "2026-12-01T00:00:00Z")
        datedPart = try walletRepo.recordPeriodQuotaUse(
            offerId: weeklyOffer.id, periodKey: "2026-12", useActionId: "win-mon",
            occurredOn: CivilDate(year: 2026, month: 12, day: 7), now: "2026-12-07T10:30:00+08:00"
        )
        let occDated = CalendarPlanner.expandTrackedOccurrences(offers: [weeklyOffer], participations: [datedPart], from: nowDec10, to: decEnd, localTimeZone: tzSH)
        #expect(occDated.map(\.localDate.isoString) == ["2026-12-18", "2026-12-25"])
        let dec11Drop = OccurrenceIdentity(participationID: datedPart.id, offerID: weeklyOffer.id, periodKey: "2026-12", kind: .timedDrop, slotKey: "2026-12-11@10:00")
        #expect(throws: WriteConflict.inactive) {
            try walletRepo.changeOccurrence(dec11Drop, to: .enrolled, basedOn: datedPart, now: "2026-12-10T09:00:00+08:00")
        }

        // Daily quota with dated use suppresses only that single day.
        let dailyOffer = OfferRecord(
            id: "offer-g23-daily",
            issuer: "SPDB",
            title: "Daily Drop Once Per Day",
            benefit: "CNY 5",
            category: .timedDrop,
            deadline: "2026-12-31",
            planningRules: OfferPlanningRules(
                enrollmentMode: EnrollmentMode.none,
                periodQuota: PeriodQuota(count: 1, period: .daily),
                dropSchedule: DropSchedule(cadence: .daily, hour: 10, minute: 0, timezone: "Asia/Shanghai")
            ),
            trackedAt: "2026-12-01T00:00:00Z"
        )
        let dailyPart = ParticipationRecord(
            offerId: dailyOffer.id, periodKey: "2026-12", trackingEnabled: true,
            quotaUseIds: [ParticipationRecord.QuotaUse(actionId: "win-1", occurredOn: CivilDate(year: 2026, month: 12, day: 11)).encoded]
        )
        let dailyOcc = CalendarPlanner.expandTrackedOccurrences(
            offers: [dailyOffer], participations: [dailyPart],
            from: nowDec10, to: try iso("2026-12-12T23:59:59+08:00"), localTimeZone: tzSH
        )
        #expect(dailyOcc.map(\.localDate.isoString) == ["2026-12-10", "2026-12-12"])

        // 4B: Explicit ISO week periodKey "2026-W49" bounds strictly to Mon 2026-11-30..Sun 2026-12-06 (only Fri 12-04).
        let weekPart = ParticipationRecord(offerId: weeklyOffer.id, periodKey: "2026-W49", trackingEnabled: true, reminderLevel: .normal)
        let occ4b = CalendarPlanner.expandTrackedOccurrences(
            offers: [weeklyOffer], participations: [weekPart],
            from: try iso("2026-12-01T00:00:00+08:00"), to: try iso("2027-02-15T00:00:00+08:00"), localTimeZone: tzSH
        )
        #expect(occ4b.map(\.localDate.isoString) == ["2026-12-04"])

        // Explicit daily periodKey "2026-12-11" bounds strictly to that day; unparseable/invalid periodKeys never expand unboundedly!
        let dayKeyPart = ParticipationRecord(offerId: dailyOffer.id, periodKey: "2026-12-11", trackingEnabled: true)
        let dayKeyOcc = CalendarPlanner.expandTrackedOccurrences(offers: [dailyOffer], participations: [dayKeyPart], from: nowDec10, to: decEnd, localTimeZone: tzSH)
        #expect(dayKeyOcc.map(\.localDate.isoString) == ["2026-12-11"])

        let badWeekPart = ParticipationRecord(offerId: weeklyOffer.id, periodKey: "2025-W53", trackingEnabled: true)
        let unknownKeyPart = ParticipationRecord(offerId: weeklyOffer.id, periodKey: "custom-cycle", trackingEnabled: true)
        #expect(CalendarPlanner.periodBounds(for: "2025-W53") == nil)
        #expect(CalendarPlanner.periodBounds(for: "2026-02-30") == nil)
        #expect(CalendarPlanner.expandTrackedOccurrences(offers: [weeklyOffer], participations: [badWeekPart, unknownKeyPart], from: nowDec10, to: decEnd, localTimeZone: tzSH).isEmpty)
    }

    // MARK: - Group 24: Personal Reminders Respect Offer Expiry & Quiet-Hour Deferral Revalidation

    @Test("Group 24: personal reminders cancel when offer expires, when quiet-hour deferral crosses deadline, or when quota is exhausted")
    func testPersonalReminderExpiryAndQuietDeferralRevalidation() throws {
        let profile = UserProfileRecord(quietStartHour: 23, quietEndHour: 8, daytimeReminderHour: 10)

        // 3A: Timed offer ends 07:45+08:00; personal reminder at 07:30+08:00 defers to 08:00+08:00 (>= 07:45) -> cancelled!
        let earlyEndOffer = OfferRecord(
            id: "offer-g24-early",
            issuer: "ICBC",
            title: "Ends at 07:45",
            benefit: "CNY 50",
            category: .taskCampaign,
            deadline: "2026-12-20T07:45:00+08:00",
            planningRules: OfferPlanningRules(enrollmentMode: .manual, enrollmentDeadline: "2026-12-20T07:45:00+08:00"),
            trackedAt: "2026-12-18T00:00:00Z"
        )
        let earlyEndPart = ParticipationRecord(
            offerId: earlyEndOffer.id,
            periodKey: "2026-12",
            trackingEnabled: true,
            reminderLevel: .normal,
            personalReminders: [
                PersonalReminderTime(id: "pr-0730", fireAt: "2026-12-20T07:30:00+08:00", timeZone: "Asia/Shanghai", enabled: true, label: "My 07:30 alarm"),
            ]
        )
        let rem3a = CalendarPlanner.planReminders(
            offers: [earlyEndOffer], participations: [earlyEndPart], entitlements: [],
            profile: profile, now: try iso("2026-12-19T20:00:00+08:00"), localTimeZone: tzSH
        )
        #expect(rem3a.filter { $0.kind == .personalReminder }.isEmpty)

        // 3B: Date-only expired offer (deadline=2026-12-19); personal reminder for Dec 22 -> cancelled!
        let expiredOffer = OfferRecord(
            id: "offer-g24-expired",
            issuer: "CITIC",
            title: "Ended Dec 19",
            benefit: "CNY 20",
            category: .taskCampaign,
            deadline: "2026-12-19",
            planningRules: OfferPlanningRules(enrollmentMode: .manual, enrollmentDeadline: "2026-12-19"),
            trackedAt: "2026-12-10T00:00:00Z"
        )
        let expiredPart = ParticipationRecord(
            offerId: expiredOffer.id,
            periodKey: "2026-12",
            trackingEnabled: true,
            reminderLevel: .off,
            personalReminders: [
                PersonalReminderTime(id: "pr-dec22", fireAt: "2026-12-22T10:00:00+08:00", timeZone: "Asia/Shanghai", enabled: true, label: "Offline reminder"),
            ]
        )
        let rem3b = CalendarPlanner.planReminders(
            offers: [expiredOffer], participations: [expiredPart], entitlements: [],
            profile: profile, now: try iso("2026-12-20T09:00:00+08:00"), localTimeZone: tzSH
        )
        #expect(rem3b.isEmpty)

        // WalletRepository.savePersonalReminder rejects active personal reminders past known deadline, while allowing disabled saved drafts.
        let db = try DatabaseContainer(inMemory: true)
        let offerRepo = OfferRepository(container: db)
        let walletRepo = WalletRepository(container: db)
        _ = try offerRepo.insertOffer(expiredOffer)
        let stored = try walletRepo.enableTrackingAndReminders(offerId: expiredOffer.id, periodKey: "2026-12", now: "2026-12-10T00:00:00Z")
        #expect(throws: WriteConflict.stale("fire_at")) {
            try walletRepo.savePersonalReminder(
                PersonalReminderTime(id: "pr-past-cutoff", fireAt: "2026-12-22T10:00:00+08:00", timeZone: "Asia/Shanghai", enabled: true),
                basedOn: stored, now: "2026-12-15T10:00:00+08:00"
            )
        }
        let savedDisabled = try walletRepo.savePersonalReminder(
            PersonalReminderTime(id: "pr-disabled-draft", fireAt: "2026-12-22T10:00:00+08:00", timeZone: "Asia/Shanghai", enabled: false),
            basedOn: stored, now: "2026-12-15T10:00:00+08:00"
        )
        #expect(savedDisabled.personalReminders.first?.enabled == false)
    }

    // MARK: - Group 36: Unknown Enrollment Mode Prompts Verification Without Mandatory Reminder

    @Test("Group 36: enrollmentMode == .unknown prompts enrollment verification separately from fit verification and never schedules a mandatory signup reminder")
    func testUnknownEnrollmentModePromptsVerificationWithoutMandatoryReminder() throws {
        let now = try iso("2026-12-20T09:00:00+08:00")
        let decEnd = try iso("2026-12-31T00:00:00+08:00")
        let profile = UserProfileRecord(catalogInitialized: true)

        let unkOffer = OfferRecord(
            id: "offer-g36-unknown",
            issuer: "ABC",
            title: "Unknown Enrollment Mode",
            benefit: "CNY 50",
            category: .taskCampaign,
            deadline: "2026-12-25",
            planningRules: OfferPlanningRules(enrollmentMode: .unknown, enrollmentDeadline: "2026-12-25"),
            trackedAt: "2026-12-10T00:00:00Z"
        )
        let unkPart = ParticipationRecord(offerId: unkOffer.id, periodKey: "2026-12", trackingEnabled: true, reminderLevel: .normal)

        let occ = CalendarPlanner.expandTrackedOccurrences(offers: [unkOffer], participations: [unkPart], from: now, to: decEnd, localTimeZone: tzSH)
        let rem = CalendarPlanner.planReminders(offers: [unkOffer], participations: [unkPart], entitlements: [], profile: profile, now: now, localTimeZone: tzSH)
        let pending = PendingActionPlanner.plan(offers: [unkOffer], participations: [unkPart], entitlements: [], profile: profile, now: now, localTimeZone: tzSH)

        #expect(occ.count == 1)
        #expect(occ[0].label == "核对报名方式")
        #expect(!occ[0].requiresFitVerification)
        #expect(occ[0].requiresEnrollmentVerification)
        #expect(occ[0].requiresVerification)
        #expect(rem.isEmpty)

        #expect(pending.badgeCount == 1)
        #expect(pending.items[0].detail == "核对报名方式")
        #expect(!pending.items[0].requiresFitVerification)
        #expect(pending.items[0].requiresEnrollmentVerification)
        #expect(!pending.items[0].remindersEnabled)

        // When BOTH fit is pending AND enrollment mode is unknown, both verification flags are distinct and true.
        var bothUncertain = unkOffer
        bothUncertain.fitPredicate = FitPredicate(clauses: [SingleCardClause(bank: "ABC", audience: .invited)], hasUnmodeledCondition: true)
        let bothOcc = CalendarPlanner.expandTrackedOccurrences(
            offers: [bothUncertain], participations: [unkPart],
            holdings: [HoldingRecord(kind: .card, institution: "ABC", name: "Card", cardType: .credit)],
            profile: profile, from: now, to: decEnd, localTimeZone: tzSH
        )
        #expect(bothOcc.count == 1)
        #expect(bothOcc[0].requiresFitVerification)
        #expect(bothOcc[0].requiresEnrollmentVerification)
        #expect(bothOcc[0].label == "核对资格与报名方式")
    }

    @Test("NotificationReconciler computes minimal stable-ID diffs, removes muted items & preserves unrelated alerts")
    func testNotificationReconcilerDiff() async throws {
        let db = try DatabaseContainer(inMemory: true)
        let offerRepo = OfferRepository(container: db)
        let walletRepo = WalletRepository(container: db)
        let mockCenter = LevelAwareMockNotificationClient(reportMustGrabInSnapshot: true)
        let reconciler = NotificationReconciler(offerRepository: offerRepo, walletRepository: walletRepo, client: mockCenter)

        let now = try #require(ISO8601Timestamp.date(from: "2026-12-10T02:00:00Z")) // 10:00 CST

        // Seed an unrelated non-managed notification (must never be removed!) and a stale managed notification.
        mockCenter.seed([
            PendingNotificationSnapshot(identifier: "system:unrelated", title: "Other", body: "Keep", fireDate: nil),
            PendingNotificationSnapshot(identifier: "wallet:stale-old:1d", title: "Old", body: "Gone", fireDate: now.addingTimeInterval(3600)),
        ])

        let voucher = EntitlementRecord(id: "ent-1", family: .voucherInstance, issuer: "招行", title: "25元券", valueDisplay: "¥25", expiresAt: "2026-12-20")
        _ = try walletRepo.grantEntitlements([voucher])

        // First reconcile: adds 7d + 1d for ent-1, removes stale-old, keeps system:unrelated.
        let s1 = try await reconciler.reconcile(now: now, horizonDays: 20, localTimeZone: tzSH)
        #expect(s1.desiredCount == 2)
        #expect(s1.addedCount == 2)
        #expect(s1.removedCount == 1)
        #expect(mockCenter.stored["system:unrelated"] != nil)
        #expect(mockCenter.stored["wallet:ent-1:7d"] != nil)
        #expect(mockCenter.stored["wallet:ent-1:1d"] != nil)

        // Second reconcile with no state change: 0 added, 0 removed, 2 unchanged.
        let s2 = try await reconciler.reconcile(now: now, horizonDays: 20, localTimeZone: tzSH)
        #expect(s2.addedCount == 0 && s2.removedCount == 0 && s2.unchangedCount == 2)

        // Mute voucher (Q1) -> both wallet reminders removed cleanly.
        _ = try walletRepo.setEntitlementMuted(entitlementId: "ent-1", muted: true)
        let s3 = try await reconciler.reconcile(now: now, horizonDays: 20, localTimeZone: tzSH)
        #expect(s3.desiredCount == 0 && s3.removedCount == 2)
        #expect(Set(mockCenter.stored.keys) == ["system:unrelated"])

        // Clear all managed reminders keeps unrelated notifications intact.
        _ = try walletRepo.setEntitlementMuted(entitlementId: "ent-1", muted: false)
        _ = try await reconciler.reconcile(now: now, horizonDays: 20, localTimeZone: tzSH)
        await reconciler.clearAllManagedReminders()
        #expect(Set(mockCenter.stored.keys) == ["system:unrelated"])
    }
}
