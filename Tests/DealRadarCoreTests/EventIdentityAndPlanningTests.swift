@testable import DealRadarCore
import Foundation
import Testing

private final class InMemoryNotificationCenter: NotificationCenterClient, @unchecked Sendable {
    private let lock = NSLock()
    private var scheduled: [String: (snapshot: PendingNotificationSnapshot, reminder: ScheduledReminder?)] = [:]
    private(set) var removedIDs: [String] = []

    func seed(_ items: [PendingNotificationSnapshot]) {
        lock.withLock {
            for item in items {
                scheduled[item.identifier] = (item, nil)
            }
        }
    }

    var allPendingIDs: Set<String> {
        lock.withLock { Set(scheduled.keys) }
    }

    func scheduledReminder(id: String) -> ScheduledReminder? {
        lock.withLock { scheduled[id]?.reminder }
    }

    func pendingRequests() async -> [PendingNotificationSnapshot] {
        lock.withLock { scheduled.values.map(\.snapshot) }
    }

    func removePendingRequests(withIdentifiers identifiers: [String]) async {
        lock.withLock {
            removedIDs.append(contentsOf: identifiers)
            for id in identifiers { scheduled.removeValue(forKey: id) }
        }
    }

    func schedule(_ reminder: ScheduledReminder) async throws {
        lock.withLock {
            let snap = PendingNotificationSnapshot(
                identifier: reminder.stableID,
                title: reminder.title,
                body: reminder.body,
                fireDate: reminder.fireDate
            )
            scheduled[reminder.stableID] = (snap, reminder)
        }
    }
}

@Suite("Step 4 — Typed Occurrence & Airline Event Identity, Decision D, Visibility vs Mute, Quiet/Date-Only")
struct EventIdentityAndPlanningTests {

    private let shanghaiTZ = TimeZone(identifier: "Asia/Shanghai")!

    // MARK: - 1. Typed Identity Determinism

    @Test("Typed OccurrenceIdentity and AirlineEventIdentity produce stable cross-surface keys")
    func testTypedIdentityStability() {
        let drop1 = OccurrenceIdentity(
            participationID: "part-1",
            offerID: "offer-1",
            periodKey: "2026-12",
            kind: .timedDrop,
            slotKey: OccurrenceIdentity.timedSlotKey(CivilDate(year: 2026, month: 12, day: 18), hour: 10, minute: 0)
        )
        let enroll1 = OccurrenceIdentity(
            participationID: "part-1",
            offerID: "offer-1",
            periodKey: "2026-12",
            kind: .enrollmentWindow,
            slotKey: OccurrenceIdentity.dateSlotKey(CivilDate(year: 2026, month: 12, day: 18))
        )
        #expect(drop1.stateKey == "drop:2026-12-18@10:00")
        #expect(enroll1.stateKey == "enrollment:2026-12-18")
        #expect(drop1.stateKey != enroll1.stateKey)
        #expect(drop1.stableID == "occ:part-1:drop:2026-12-18@10:00")

        // Qualification always drops batchID (Decision D merges same-account same-date qualifying units)
        let qualID = AirlineEventIdentity(
            entitlementID: "air-ca",
            localDate: CivilDate(year: 2026, month: 12, day: 23),
            kind: .qualification,
            batchID: "ignored-for-qual"
        )
        #expect(qualID.batchID == nil)
        #expect(qualID.stableID == "airline:air-ca:2026-12-23:qualification")

        // Redeemable expiry preserves distinct batchID when provided
        let redA = AirlineEventIdentity(
            entitlementID: "air-ca",
            localDate: CivilDate(year: 2026, month: 12, day: 23),
            kind: .redeemableExpiry,
            batchID: "batch-a"
        )
        let redB = AirlineEventIdentity(
            entitlementID: "air-ca",
            localDate: CivilDate(year: 2026, month: 12, day: 23),
            kind: .redeemableExpiry,
            batchID: "batch-b"
        )
        #expect(redA.stableID != redB.stableID)
        #expect(redA.stableID == "airline:air-ca:2026-12-23:redeemable_expiry:batch-a")
        #expect(ActionEventIdentity.airlineValidity(redA).stableID == redA.stableID)
    }

    // MARK: - 2. Two Fridays (12/18 & 12/25) Independent Occurrences, Period Bounding & Quota

    @Test("Two Fridays (12/18 & 12/25): skipping/confirming 12/18 preserves 12/25, bounds to period/validity/quota, and never closes open enrollment")
    func testTwoFridaysIndependentOccurrences() throws {
        // 2026-12-16 09:00 CST (Wednesday): both Friday 12/18 and Friday 12/25 are upcoming in December!
        let now = try #require(ISO8601Timestamp.date(from: "2026-12-16T01:00:00Z"))
        let profile = UserProfileRecord(primaryReminderDevice: .iphone, quietStartHour: 23, quietEndHour: 8, daytimeReminderHour: 10)

        let offer = OfferRecord(
            id: "offer-friday",
            issuer: "招商银行",
            title: "周五10点超市立减",
            benefit: "满100减20",
            category: .timedDrop,
            deadline: "2026-12-31",
            planningRules: OfferPlanningRules(
                enrollmentMode: .manual,
                enrollmentDeadline: "2026-12-18",
                periodQuota: PeriodQuota(count: 2, period: .monthly, resetDay: 1),
                dropSchedule: DropSchedule(
                    cadence: .weekly,
                    hour: 10,
                    minute: 0,
                    timezone: "Asia/Shanghai",
                    weekdays: [5] // Friday only
                )
            )
        )

        var part = ParticipationRecord(
            offerId: offer.id,
            periodKey: "2026-12",
            enrollmentState: .notEnrolled,
            trackingEnabled: true,
            reminderLevel: .normal
        )

        let fri18 = OccurrenceIdentity(
            participationID: part.id,
            offerID: offer.id,
            periodKey: "2026-12",
            kind: .timedDrop,
            slotKey: "2026-12-18@10:00"
        )
        let fri25 = OccurrenceIdentity(
            participationID: part.id,
            offerID: offer.id,
            periodKey: "2026-12",
            kind: .timedDrop,
            slotKey: "2026-12-25@10:00"
        )
        let enroll18 = OccurrenceIdentity(
            participationID: part.id,
            offerID: offer.id,
            periodKey: "2026-12",
            kind: .enrollmentWindow,
            slotKey: "2026-12-18"
        )

        // Initially: both Fridays 12/18 and 12/25 are scheduled, and NO January 2027-01-01 rollover!
        let initialReminders = CalendarPlanner.planReminders(
            offers: [offer], participations: [part], entitlements: [],
            profile: profile, device: .iphone, syncEnabled: true,
            now: now, horizonDays: 30, localTimeZone: shanghaiTZ
        )
        let initialDropIDs = Set(initialReminders.filter { $0.kind == .timedDrop }.map(\.stableID))
        #expect(initialDropIDs.contains("\(fri18.stableID):10m"))
        #expect(initialDropIDs.contains("\(fri25.stableID):10m"))
        #expect(initialDropIDs.count == 2) // Strict December period bound: no 2027-01-01!

        // Calendar events for December 2026 expose both drops + enrollment window with matching typed identities
        let calEvents = CalendarPlanner.planCalendarEvents(
            offers: [offer], participations: [part], entitlements: [],
            profile: profile, year: 2026, month: 12, localTimeZone: shanghaiTZ
        )
        let calIDs = Set(calEvents.map(\.identity))
        #expect(calIDs.contains(.trackedOccurrence(fri18)))
        #expect(calIDs.contains(.trackedOccurrence(fri25)))
        #expect(calIDs.contains(.trackedOccurrence(enroll18)))

        // Skip Friday 12/25 -> MUST NOT close open enrollment window on 12/18 or Friday 12/18 drop!
        var skipped25 = part
        skipped25.setOccurrenceState(.skipped, for: fri25, now: "2026-12-16T02:00:00Z")
        let afterSkip25Reminders = CalendarPlanner.planReminders(
            offers: [offer], participations: [skipped25], entitlements: [],
            profile: profile, device: .iphone, syncEnabled: true,
            now: now, horizonDays: 30, localTimeZone: shanghaiTZ
        )
        #expect(afterSkip25Reminders.contains { $0.stableID == "\(fri18.stableID):10m" })
        #expect(!afterSkip25Reminders.contains { $0.stableID == "\(fri25.stableID):10m" })
        #expect(afterSkip25Reminders.contains { $0.stableID.hasPrefix("\(enroll18.stableID):") })

        // Skip Friday 12/18 on original part -> cancels ONLY 12/18, leaves 12/25 active!
        part.setOccurrenceState(.skipped, for: fri18, now: "2026-12-16T02:00:00Z")
        let afterSkip18Reminders = CalendarPlanner.planReminders(
            offers: [offer], participations: [part], entitlements: [],
            profile: profile, device: .iphone, syncEnabled: true,
            now: now, horizonDays: 30, localTimeZone: shanghaiTZ
        )
        #expect(!afterSkip18Reminders.contains { $0.stableID == "\(fri18.stableID):10m" })
        #expect(afterSkip18Reminders.contains { $0.stableID == "\(fri25.stableID):10m" })

        // Pending Actions on 2026-12-19 (within 7d of 12/25): 12/25 stays actionable!
        let dec19 = try #require(ISO8601Timestamp.date(from: "2026-12-19T01:00:00Z"))
        let pendingAfterSkip18 = PendingActionPlanner.plan(
            offers: [offer], participations: [part], entitlements: [],
            profile: profile, device: .iphone, now: dec19, windowDays: 7, localTimeZone: shanghaiTZ
        )
        #expect(pendingAfterSkip18.items.contains { $0.identity == .trackedOccurrence(fri25) })
        #expect(!pendingAfterSkip18.items.contains { $0.identity == .trackedOccurrence(fri18) })

        // Confirming period quota exhaustion (2 of 2 used) suppresses remaining future Friday 12/25!
        var exhausted = part
        exhausted.quotaUseIds = ["use-1", "use-2"]
        let afterQuotaReminders = CalendarPlanner.planReminders(
            offers: [offer], participations: [exhausted], entitlements: [],
            profile: profile, device: .iphone, syncEnabled: true,
            now: dec19, horizonDays: 30, localTimeZone: shanghaiTZ
        )
        #expect(!afterQuotaReminders.contains { $0.kind == .timedDrop })

        // Missing weekdays on weekly schedule or missing dayOfMonth on monthly schedule MUST NOT fabricate occurrences
        let badWeekly = OfferRecord(
            id: "o-bad-weekly", issuer: "招行", title: "每周抢券", benefit: "10元", category: .timedDrop,
            deadline: "2026-12-31",
            planningRules: OfferPlanningRules(dropSchedule: DropSchedule(cadence: .weekly, hour: 10, minute: 0, weekdays: nil))
        )
        let badMonthly = OfferRecord(
            id: "o-bad-monthly", issuer: "招行", title: "每月抢券", benefit: "10元", category: .timedDrop,
            deadline: "2026-12-31",
            planningRules: OfferPlanningRules(dropSchedule: DropSchedule(cadence: .monthly, hour: 10, minute: 0, dayOfMonth: nil))
        )
        let badParts = [
            ParticipationRecord(offerId: badWeekly.id, periodKey: "2026-12", trackingEnabled: true, reminderLevel: .normal),
            ParticipationRecord(offerId: badMonthly.id, periodKey: "2026-12", trackingEnabled: true, reminderLevel: .normal),
        ]
        let badReminders = CalendarPlanner.planReminders(
            offers: [badWeekly, badMonthly], participations: badParts, entitlements: [],
            profile: profile, device: .iphone, syncEnabled: true,
            now: now, horizonDays: 30, localTimeZone: shanghaiTZ
        )
        #expect(badReminders.filter { $0.kind == .timedDrop }.isEmpty)
    }

    // MARK: - 3. Decision D Airline Aggregation (Same-Day Redeem + Qualifying Miles/Segments & No False Alarms)

    @Test("Decision D: same-day redeemable expiry stays separate while same-account qualifying miles & segments merge into 1 item/badge/plan")
    func testAirlineDecisionDAggregationAndGuards() throws {
        // 2026-12-15 09:00 CST -> 8 days before 2026-12-23 so both 7d (12/16 10:00) and 1d (12/22 10:00) leads are future!
        let dec15 = try #require(ISO8601Timestamp.date(from: "2026-12-15T01:00:00Z"))
        // 2026-12-18 09:00 CST -> 5 days before 2026-12-23 (inside 7-day Pending Actions window)
        let dec18 = try #require(ISO8601Timestamp.date(from: "2026-12-18T01:00:00Z"))
        let profile = UserProfileRecord(primaryReminderDevice: .iphone, daytimeReminderHour: 10)
        let dec23 = CivilDate(year: 2026, month: 12, day: 23)

        let caAccount = EntitlementRecord(
            id: "air-ca",
            family: .pointsMilesAccount,
            issuer: "中国国际航空",
            title: "凤凰知音",
            valueDisplay: "12,380 里程",
            buckets: [
                EntitlementBucket(label: "2026-12 兑换到期", quantity: ScaledQuantity(decimal: 1200, unit: .miles), expiresAt: dec23, kind: .redeemableExpiry),
                EntitlementBucket(label: "定级里程滚动", quantity: ScaledQuantity(decimal: 800, unit: .miles), expiresAt: dec23, kind: .qualifyingMilesRolloff),
                EntitlementBucket(label: "定级航段滚动", quantity: ScaledQuantity(decimal: 1.5, unit: .count), expiresAt: dec23, kind: .qualifyingSegmentsRolloff),
            ],
            airlineMetadata: AirlineMetadata(
                programName: "凤凰知音",
                eliteTier: "普卡会员",
                qualifyingMiles: ScaledQuantity(decimal: 8600, unit: .miles),
                qualifyingSegments: ScaledQuantity(decimal: 9.5, unit: .count),
                lastRefreshedAt: "2026-12-15T00:00:00Z",
                sessionNeedsReauth: false,
                accountTimeZone: "Asia/Shanghai"
            )
        )

        // 1) Shared projection yields exactly 2 events on 2026-12-23: 1 redeemable + 1 merged qualification
        let events = CalendarPlanner.planAirlineValidityEvents(entitlements: [caAccount], localTimeZone: shanghaiTZ)
        #expect(events.count == 2)
        let redeemEvent = try #require(events.first { $0.kind == .redeemableExpiry })
        let qualEvent = try #require(events.first { $0.kind == .qualification })
        #expect(redeemEvent.redeemableMiles?.minorUnits == 120_000)
        #expect(qualEvent.qualifyingMilesRolloff?.minorUnits == 80_000)
        #expect(qualEvent.qualifyingSegmentsRolloff?.minorUnits == 150) // 1.5 segments

        // 2) Pending Actions on 12/18: 2 distinct items (1 redeemable + 1 merged qualifying), badgeCount == 2!
        let pending = PendingActionPlanner.plan(
            offers: [], participations: [], entitlements: [caAccount],
            profile: profile, device: .iphone, now: dec18, windowDays: 7, localTimeZone: shanghaiTZ
        )
        #expect(pending.badgeCount == 2)
        #expect(pending.items(in: .expiringWallet).count == 2)
        #expect(Set(pending.items.map(\.identity)) == [
            .airlineValidity(AirlineEventIdentity(entitlementID: "air-ca", localDate: dec23, kind: .redeemableExpiry)),
            .airlineValidity(AirlineEventIdentity(entitlementID: "air-ca", localDate: dec23, kind: .qualification)),
        ])

        // 3) Notifications on 12/15: 2 reminder plans x (7d + 1d) = 4 notifications, stable typed IDs
        let reminders = CalendarPlanner.planReminders(
            offers: [], participations: [], entitlements: [caAccount],
            profile: profile, device: .iphone, syncEnabled: true,
            now: dec15, horizonDays: 20, localTimeZone: shanghaiTZ
        )
        let ids = Set(reminders.map(\.stableID))
        #expect(ids == [
            "airline:air-ca:2026-12-23:redeemable_expiry:7d",
            "airline:air-ca:2026-12-23:redeemable_expiry:1d",
            "airline:air-ca:2026-12-23:qualification:7d",
            "airline:air-ca:2026-12-23:qualification:1d",
        ])

        // 4) Unified evaluation cutoff + same-day redeemable expiry -> still 1 merged qualification + 1 redeemable
        let cutoffAccount = EntitlementRecord(
            id: "air-cutoff",
            family: .pointsMilesAccount,
            issuer: "国航",
            title: "考核账户",
            valueDisplay: "5,000 里程",
            buckets: [
                EntitlementBucket(label: "兑换批次", quantity: ScaledQuantity(decimal: 500, unit: .miles), expiresAt: dec23, kind: .redeemableExpiry),
            ],
            airlineMetadata: AirlineMetadata(
                programName: "凤凰知音",
                qualifyingMiles: ScaledQuantity(decimal: 5000, unit: .miles),
                qualifyingSegments: ScaledQuantity(decimal: 4, unit: .count),
                qualifyingEvaluationCutoff: dec23
            )
        )
        let cutoffEvents = CalendarPlanner.planAirlineValidityEvents(entitlements: [cutoffAccount], localTimeZone: shanghaiTZ)
        #expect(cutoffEvents.count == 2)
        #expect(cutoffEvents.first { $0.kind == .qualification }?.hasEvaluationCutoff == true)

        // 5) Separate same-date redeemable batches with distinct batchIDs stay separate
        let twoBatchAccount = EntitlementRecord(
            id: "air-batches",
            family: .pointsMilesAccount,
            issuer: "国泰",
            title: "亚洲万里通",
            valueDisplay: "3,000 里程",
            buckets: [
                EntitlementBucket(label: "促销批次A", quantity: ScaledQuantity(decimal: 1000, unit: .miles), expiresAt: dec23, kind: .redeemableExpiry, batchID: "promo-a"),
                EntitlementBucket(label: "基础批次B", quantity: ScaledQuantity(decimal: 2000, unit: .miles), expiresAt: dec23, kind: .redeemableExpiry, batchID: "base-b"),
            ]
        )
        let batchEvents = CalendarPlanner.planAirlineValidityEvents(entitlements: [twoBatchAccount], localTimeZone: shanghaiTZ)
        #expect(batchEvents.count == 2)
        #expect(Set(batchEvents.map(\.identity.stableID)) == [
            "airline:air-batches:2026-12-23:redeemable_expiry:promo-a",
            "airline:air-batches:2026-12-23:redeemable_expiry:base-b",
        ])

        // 6) Expired login (stale snapshot) -> ZERO pending items and ZERO reminders
        var staleCA = caAccount
        var staleMeta = staleCA.airlineMetadata
        staleMeta.sessionNeedsReauth = true
        staleCA.airlineMetadata = staleMeta
        #expect(CalendarPlanner.planAirlineValidityEvents(entitlements: [staleCA], localTimeZone: shanghaiTZ).isEmpty)
        #expect(PendingActionPlanner.plan(offers: [], participations: [], entitlements: [staleCA], profile: profile, device: .iphone, now: dec18, localTimeZone: shanghaiTZ).badgeCount == 0)

        // 7) Manually calibrated balance -> ZERO redeemable expiry alerts/pending (no guessed dates), tierExpiresAt alone produces ZERO qualification alerts
        let calibratedTierOnly = EntitlementRecord(
            id: "air-cal",
            family: .pointsMilesAccount,
            issuer: "国泰",
            title: "手动校准账户",
            valueDisplay: "10,000 里程",
            buckets: [
                EntitlementBucket(label: "旧批次", quantity: ScaledQuantity(decimal: 1200, unit: .miles), expiresAt: dec23, kind: .redeemableExpiry),
                EntitlementBucket(label: "无日期批次", quantity: ScaledQuantity(decimal: 500, unit: .miles), expiresAt: nil, kind: .qualifyingMilesRolloff),
            ],
            airlineMetadata: AirlineMetadata(
                tierExpiresAt: dec23, // Tier expiry MUST NOT trigger a qualification cutoff!
                redeemableBatchesPendingVerification: true
            )
        )
        #expect(CalendarPlanner.planAirlineValidityEvents(entitlements: [calibratedTierOnly], localTimeZone: shanghaiTZ).isEmpty)
        #expect(PendingActionPlanner.plan(offers: [], participations: [], entitlements: [calibratedTierOnly], profile: profile, device: .iphone, now: dec18, localTimeZone: shanghaiTZ).badgeCount == 0)
    }

    // MARK: - 4. Visibility vs Mute, Shared Pool Deduplication & Pending Actions Rules

    @Test("Visibility vs mute: muted entitlements and reminder-off tracked offers stay in Pending Actions and badge count, while OS notifications stay silent")
    func testVisibilityVsMuteAndPendingActionBoundaries() throws {
        let now = try #require(ISO8601Timestamp.date(from: "2026-12-16T01:00:00Z")) // 09:00 CST
        let profile = UserProfileRecord(catalogInitialized: true, primaryReminderDevice: .iphone, daytimeReminderHour: 10)

        // Muted shared pool linked to 3 cards -> 1 pending item, 0 notifications!
        let mutedSharedPool = EntitlementRecord(
            id: "pool-shared",
            family: .allowancePool,
            issuer: "招行",
            title: "机场贵宾厅",
            valueDisplay: "6 次",
            linkedHoldingIds: ["card-1", "card-2", "card-3"],
            expiresAt: "2026-12-20",
            logs: [EntitlementLogEntry(kind: .balanceCheckpoint, deltaMinorUnits: 600, unit: .count, origin: .manualMac)],
            state: .available,
            muted: true
        )

        // Ordinary waiting for payout (no official deadline) -> NOT a pending action!
        let waitingPayout = EntitlementRecord(
            id: "ent-wait",
            family: .voucherInstance,
            issuer: "招行",
            title: "预计下月发放券",
            valueDisplay: "¥50",
            state: .promised
        )

        // Tracked offer with reminders OFF + progress snapshot -> 1 pending item (enrollment), 0 notifications, snapshot NOT counted!
        let trackedOffer = OfferRecord(
            id: "o-tracked",
            issuer: "工行",
            title: "12月消费礼",
            benefit: "返50元",
            category: .taskCampaign,
            deadline: "2026-12-20",
            planningRules: OfferPlanningRules(enrollmentMode: .manual, enrollmentDeadline: "2026-12-20")
        )
        let trackedPart = ParticipationRecord(
            offerId: trackedOffer.id,
            periodKey: "2026-12",
            enrollmentState: .notEnrolled,
            trackingEnabled: true,
            reminderLevel: .off,
            logs: [ProgressSnapshot(label: "已消费 ¥2,000", value: ScaledQuantity(decimal: 2000, unit: .cny), origin: .manualMac)]
        )

        // Ineligible offer (fitOverride == .ineligible) -> excluded from new enrollment pending items!
        let ineligibleOffer = OfferRecord(
            id: "o-ineligible",
            issuer: "建行",
            title: "不适用活动",
            benefit: "返30元",
            category: .taskCampaign,
            deadline: "2026-12-20",
            fitOverride: .ineligible,
            planningRules: OfferPlanningRules(enrollmentMode: .manual, enrollmentDeadline: "2026-12-20")
        )
        let ineligiblePart = ParticipationRecord(
            offerId: ineligibleOffer.id,
            periodKey: "2026-12",
            enrollmentState: .notEnrolled,
            trackingEnabled: true,
            reminderLevel: .normal
        )

        // Mac-only pending fact confirmation (query-only projection for planner tests)
        var srcWithPendingFact = SourceRecord(
            id: "src-1",
            kind: .messages,
            streamKey: "messages",
            receivedAt: "2026-12-16T00:00:00Z"
        )
        srcWithPendingFact.pendingFacts = [
            PendingFactItem(
                id: "pf-ambig",
                fact: FactReadItem(src: "B1", category: .enrollment, polarity: .confirmed, issuer: "招行", campaignName: "消费礼", summary: "已报名"),
                candidateOfferIds: ["o1", "o2"],
                createdAt: "2026-12-16T00:00:00Z"
            )
        ]

        // OS notifications: 0 (pool is muted, trackedOffer has reminders off, ineligibleOffer is ineligible, waitingPayout has no deadline)
        let reminders = CalendarPlanner.planReminders(
            offers: [trackedOffer, ineligibleOffer],
            participations: [trackedPart, ineligiblePart],
            entitlements: [mutedSharedPool, waitingPayout],
            profile: profile,
            device: .iphone,
            syncEnabled: true,
            now: now,
            horizonDays: 14,
            localTimeZone: shanghaiTZ
        )
        #expect(reminders.isEmpty)

        // Mac Pending Actions: 3 items (1 Needs Confirmation + 1 Muted Shared Pool + 1 Reminder-Off Tracked Offer)
        let macPending = PendingActionPlanner.plan(
            offers: [trackedOffer, ineligibleOffer],
            participations: [trackedPart, ineligiblePart],
            entitlements: [mutedSharedPool, waitingPayout],
            sourcesWithPendingFacts: [srcWithPendingFact],
            profile: profile,
            device: .mac,
            now: now,
            windowDays: 7,
            localTimeZone: shanghaiTZ
        )
        #expect(macPending.badgeCount == 3)
        #expect(macPending.items.map(\.section) == [.needsConfirmation, .expiringWallet, .trackedDeadlinesAndDrops])
        #expect(macPending.items(in: .expiringWallet).first?.isMuted == true)
        #expect(macPending.items(in: .trackedDeadlinesAndDrops).first?.remindersEnabled == false)

        // iPhone Pending Actions: 2 items (Mac-only receipt decisions excluded!)
        let iosPending = PendingActionPlanner.plan(
            offers: [trackedOffer, ineligibleOffer],
            participations: [trackedPart, ineligiblePart],
            entitlements: [mutedSharedPool, waitingPayout],
            sourcesWithPendingFacts: [srcWithPendingFact],
            profile: profile,
            device: .iphone,
            now: now,
            windowDays: 7,
            localTimeZone: shanghaiTZ
        )
        #expect(iosPending.badgeCount == 2)
        #expect(iosPending.items(in: .needsConfirmation).isEmpty)
    }

    // MARK: - 5. Date-Only vs Timed Deadlines & Quiet Hours (Including Pre-Quiet Timed Drop Alert)

    @Test("Date-only deadlines use designated daytime hour without fabricated 18:00 or 1h lead; timed drops during quiet hours pre-alert once before quiet hours or skip silently")
    func testDateOnlyAndQuietHoursRules() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = shanghaiTZ

        let profile = UserProfileRecord(
            primaryReminderDevice: .iphone,
            quietStartHour: 23,
            quietEndHour: 8,
            daytimeReminderHour: 9
        )

        // A. Date-only tracked deadline "2026-12-20" -> schedules at 09:00 on 12/19 and 12/20; NO 1h lead, NO 18:00!
        let dec15 = try #require(ISO8601Timestamp.date(from: "2026-12-15T00:00:00Z")) // 08:00 CST
        let dateOnlyOffer = OfferRecord(
            id: "o-dateonly",
            issuer: "中行",
            title: "纯日期截止活动",
            benefit: "返30元",
            category: .taskCampaign,
            deadline: "2026-12-20",
            planningRules: OfferPlanningRules(enrollmentMode: .manual, enrollmentDeadline: "2026-12-20")
        )
        let dateOnlyPart = ParticipationRecord(offerId: dateOnlyOffer.id, periodKey: "2026-12", trackingEnabled: true, reminderLevel: .normal)
        let dateOnlyReminders = CalendarPlanner.planReminders(
            offers: [dateOnlyOffer], participations: [dateOnlyPart], entitlements: [],
            profile: profile, device: .iphone, syncEnabled: true,
            now: dec15, horizonDays: 10, localTimeZone: shanghaiTZ
        )
        #expect(dateOnlyReminders.count == 1)
        #expect(dateOnlyReminders.first?.stableID.hasSuffix(":1d") == true)
        #expect(!dateOnlyReminders.contains { $0.stableID.hasSuffix(":1h") })
        for rem in dateOnlyReminders {
            #expect(cal.component(.hour, from: rem.fireDate) == 9)
            #expect(cal.component(.minute, from: rem.fireDate) == 0)
        }

        // On 2026-12-20 14:00 CST (past 09:00 reminder, still on local date 2026-12-20): still valid in Pending Actions!
        let dec20Afternoon = try #require(ISO8601Timestamp.date(from: "2026-12-20T06:00:00Z")) // 14:00 CST
        let pendingOnDay = PendingActionPlanner.plan(
            offers: [dateOnlyOffer], participations: [dateOnlyPart], entitlements: [],
            profile: profile, device: .iphone, now: dec20Afternoon, windowDays: 7, localTimeZone: shanghaiTZ
        )
        #expect(pendingOnDay.badgeCount == 1)

        // B. Timed deadline "2026-12-20T12:00:00Z" (20:00 CST) -> DOES schedule 1d and 1h leads!
        let timedOffer = OfferRecord(
            id: "o-timed",
            issuer: "中行",
            title: "精确截止活动",
            benefit: "返30元",
            category: .taskCampaign,
            planningRules: OfferPlanningRules(enrollmentMode: .manual, enrollmentDeadline: "2026-12-20T12:00:00Z")
        )
        let timedPart = ParticipationRecord(offerId: timedOffer.id, periodKey: "2026-12", trackingEnabled: true, reminderLevel: .normal)
        let timedReminders = CalendarPlanner.planReminders(
            offers: [timedOffer], participations: [timedPart], entitlements: [],
            profile: profile, device: .iphone, syncEnabled: true,
            now: dec15, horizonDays: 10, localTimeZone: shanghaiTZ
        )
        #expect(timedReminders.contains { $0.stableID.hasSuffix(":1d") })
        #expect(timedReminders.contains { $0.stableID.hasSuffix(":1h") })

        // B2. Ordinary timed deadline during quiet hours:
        // - Deadline at 02:00 CST (2026-12-18T18:00:00Z): 1d lead (02:00 CST on 12/18) defers to 08:00 CST (< deadline);
        //   1h lead (01:00 CST on 12/19) would defer to 08:00 CST (>= 02:00 deadline) -> DROPPED, never wakes for expired task!
        let quietExpireOffer = OfferRecord(
            id: "o-quiet-exp",
            issuer: "中行",
            title: "凌晨两点截止",
            benefit: "返15元",
            category: .taskCampaign,
            planningRules: OfferPlanningRules(enrollmentMode: .manual, enrollmentDeadline: "2026-12-18T18:00:00Z")
        )
        let quietExpirePart = ParticipationRecord(offerId: quietExpireOffer.id, periodKey: "2026-12", trackingEnabled: true, reminderLevel: .normal)
        let quietExpireReminders = CalendarPlanner.planReminders(
            offers: [quietExpireOffer], participations: [quietExpirePart], entitlements: [],
            profile: profile, device: .iphone, syncEnabled: true,
            now: dec15, horizonDays: 10, localTimeZone: shanghaiTZ
        )
        #expect(quietExpireReminders.count == 1)
        #expect(quietExpireReminders[0].stableID.hasSuffix(":1d"))
        #expect(cal.component(.hour, from: quietExpireReminders[0].fireDate) == 8)

        // - Deadline at 08:30 CST (2026-12-19T00:30:00Z): 1h lead (07:30 CST) defers to 08:00 CST (< 08:30 deadline -> KEPT!)
        let deferrableDeadlineOffer = OfferRecord(
            id: "o-quiet-defer",
            issuer: "中行",
            title: "早八点半截止",
            benefit: "返15元",
            category: .taskCampaign,
            planningRules: OfferPlanningRules(enrollmentMode: .manual, enrollmentDeadline: "2026-12-19T00:30:00Z")
        )
        let deferrablePart = ParticipationRecord(offerId: deferrableDeadlineOffer.id, periodKey: "2026-12", trackingEnabled: true, reminderLevel: .normal)
        let deferrableReminders = CalendarPlanner.planReminders(
            offers: [deferrableDeadlineOffer], participations: [deferrablePart], entitlements: [],
            profile: profile, device: .iphone, syncEnabled: true,
            now: dec15, horizonDays: 10, localTimeZone: shanghaiTZ
        )
        #expect(deferrableReminders.contains { $0.stableID.hasSuffix(":1h") && cal.component(.hour, from: $0.fireDate) == 8 && cal.component(.minute, from: $0.fireDate) == 0 })

        // C. Ordinary timed drop at 01:00 CST on 2026-12-19 (inside quiet hours 23:00–08:00, cannot defer to 08:00)
        let midnightDropOffer = OfferRecord(
            id: "o-midnight",
            issuer: "招行",
            title: "凌晨一点开抢",
            benefit: "立减50",
            category: .timedDrop,
            deadline: "2026-12-19",
            planningRules: OfferPlanningRules(
                enrollmentMode: EnrollmentMode.none,
                dropSchedule: DropSchedule(
                    cadence: .oneTime,
                    hour: 1,
                    minute: 0,
                    timezone: "Asia/Shanghai",
                    oneTimeDate: CivilDate(year: 2026, month: 12, day: 19)
                )
            )
        )
        let ordinaryDropPart = ParticipationRecord(offerId: midnightDropOffer.id, periodKey: "2026-12", trackingEnabled: true, reminderLevel: .normal)

        // Known in advance at 20:00 CST on 12/18 -> schedules ONCE before quiet hours (< 23:00 CST)!
        let beforeQuiet = try #require(ISO8601Timestamp.date(from: "2026-12-18T12:00:00Z")) // 20:00 CST
        let preQuietReminders = CalendarPlanner.planReminders(
            offers: [midnightDropOffer], participations: [ordinaryDropPart], entitlements: [],
            profile: profile, device: .iphone, syncEnabled: true,
            now: beforeQuiet, horizonDays: 5, localTimeZone: shanghaiTZ
        )
        #expect(preQuietReminders.count == 1)
        let preQuietFire = try #require(preQuietReminders.first?.fireDate)
        #expect(cal.component(.day, from: preQuietFire) == 18)
        #expect(cal.component(.hour, from: preQuietFire) == 22)

        // Discovered AFTER quiet hours started (23:15 CST on 12/18) -> skips silently!
        let duringQuiet = try #require(ISO8601Timestamp.date(from: "2026-12-18T15:15:00Z")) // 23:15 CST
        let skippedDuringQuiet = CalendarPlanner.planReminders(
            offers: [midnightDropOffer], participations: [ordinaryDropPart], entitlements: [],
            profile: profile, device: .iphone, syncEnabled: true,
            now: duringQuiet, horizonDays: 5, localTimeZone: shanghaiTZ
        )
        #expect(skippedDuringQuiet.isEmpty)

        // Must-grab timed drop at 01:00 CST -> runs ON SCHEDULE at 00:50 CST during quiet hours & on BOTH devices!
        let mustGrabPart = ParticipationRecord(offerId: midnightDropOffer.id, periodKey: "2026-12", trackingEnabled: true, reminderLevel: .mustGrab)
        let mustGrabMac = CalendarPlanner.planReminders(
            offers: [midnightDropOffer], participations: [mustGrabPart], entitlements: [],
            profile: profile, device: .mac, syncEnabled: true,
            now: duringQuiet, horizonDays: 5, localTimeZone: shanghaiTZ
        )
        #expect(mustGrabMac.count == 1)
        #expect(cal.component(.hour, from: mustGrabMac[0].fireDate) == 0)
        #expect(cal.component(.minute, from: mustGrabMac[0].fireDate) == 50)
    }

    // MARK: - 6. Bounded Overdue Payout Checks (D+1 & D+8 Only) & Offline Personal Reminders

    @Test("Bounded overdue payout checks fire at most D+1 and D+8 for official deadlines and cancel on resolution; offline personal reminders dedup cleanly")
    func testBoundedOverduePayoutAndPersonalReminders() throws {
        let profile = UserProfileRecord(primaryReminderDevice: .iphone, daytimeReminderHour: 10)
        let dec10 = try #require(ISO8601Timestamp.date(from: "2026-12-10T01:00:00Z")) // 09:00 CST
        let dec17 = try #require(ISO8601Timestamp.date(from: "2026-12-17T04:00:00Z")) // 12:00 CST

        let promisedWithDeadline = EntitlementRecord(
            id: "ent-payout",
            family: .voucherInstance,
            issuer: "星海银行",
            title: "11月达标礼",
            valueDisplay: "¥50",
            expectedPayoutDeadline: "2026-12-15",
            state: .promised
        )

        // Before deadline: schedules D+1 (12/16 10:00) and D+8 (12/23 10:00), max 2 checks even over 60 days!
        let checks = CalendarPlanner.planReminders(
            offers: [], participations: [], entitlements: [promisedWithDeadline],
            profile: profile, device: .iphone, syncEnabled: true,
            now: dec10, horizonDays: 60, localTimeZone: shanghaiTZ
        )
        #expect(Set(checks.map(\.stableID)) == ["payout:ent-payout:d+1", "payout:ent-payout:d+8"])

        // Before deadline: NOT yet overdue in Pending Actions (ordinary wait)
        #expect(PendingActionPlanner.plan(offers: [], participations: [], entitlements: [promisedWithDeadline], profile: profile, device: .iphone, now: dec10, localTimeZone: shanghaiTZ).badgeCount == 0)

        // After deadline (12/17): D+1 passed, D+8 stays scheduled, without creating a permanent overdue badge.
        let checksAfter = CalendarPlanner.planReminders(
            offers: [], participations: [], entitlements: [promisedWithDeadline],
            profile: profile, device: .iphone, syncEnabled: true,
            now: dec17, horizonDays: 60, localTimeZone: shanghaiTZ
        )
        #expect(checksAfter.map(\.stableID) == ["payout:ent-payout:d+8"])
        let overduePending = PendingActionPlanner.plan(
            offers: [], participations: [], entitlements: [promisedWithDeadline],
            profile: profile, device: .iphone, now: dec17, localTimeZone: shanghaiTZ
        )
        #expect(overduePending.badgeCount == 0)

        // Offline personal reminder: schedules when enabled and no Mac rule duplicates it, clears on stop!
        let offlineOffer = OfferRecord(id: "o-offline", issuer: "招行", title: "离线跟踪活动", benefit: "返20元", category: .taskCampaign)
        let pr = PersonalReminderTime(id: "pr-1", fireAt: "2026-12-18T02:00:00Z", timeZone: "Asia/Shanghai", enabled: true, label: "记得报名")
        let disabledPR = PersonalReminderTime(id: "pr-disabled", fireAt: "2026-12-19T02:00:00Z", timeZone: "Asia/Shanghai", enabled: false)
        var offlinePart = ParticipationRecord(
            offerId: offlineOffer.id,
            periodKey: "2026-12",
            trackingEnabled: true,
            reminderLevel: .off, // Personal reminder enabled independently of rule reminderLevel!
            personalReminders: [pr, disabledPR]
        )
        let prReminders = CalendarPlanner.planReminders(
            offers: [offlineOffer], participations: [offlinePart], entitlements: [],
            profile: profile, device: .iphone, syncEnabled: true,
            now: dec10, horizonDays: 20, localTimeZone: shanghaiTZ
        )
        #expect(prReminders.count == 1)
        #expect(prReminders[0].stableID == "occ:\(offlinePart.id):personal:pr-1:at")

        // Stopping tracking clears unexecuted personal reminders
        offlinePart.trackingEnabled = false
        offlinePart.clearUnexecutedPersonalReminders(after: dec10, now: "2026-12-10T02:00:00Z")
        let afterStop = CalendarPlanner.planReminders(
            offers: [offlineOffer], participations: [offlinePart], entitlements: [],
            profile: profile, device: .iphone, syncEnabled: true,
            now: dec10, horizonDays: 20, localTimeZone: shanghaiTZ
        )
        #expect(afterStop.isEmpty)
    }

    // MARK: - 7. NotificationReconciler Per-Occurrence Diff & Stale Request Cleanup

    @Test("NotificationReconciler removes only skipped Friday occurrence and cleans up stale IDs without touching unrelated system alerts")
    func testReconcilerOccurrenceDiffAndCleanup() async throws {
        let db = try DatabaseContainer(inMemory: true)
        let offerRepo = OfferRepository(container: db)
        let walletRepo = WalletRepository(container: db)
        let mockCenter = InMemoryNotificationCenter()
        let reconciler = NotificationReconciler(offerRepository: offerRepo, walletRepository: walletRepo, client: mockCenter)

        let now = try #require(ISO8601Timestamp.date(from: "2026-12-16T01:00:00Z")) // 09:00 CST
        mockCenter.seed([
            PendingNotificationSnapshot(identifier: "system:unrelated", title: "System", body: "Keep", fireDate: nil),
            PendingNotificationSnapshot(identifier: "airline:stale:2026-12-11:qualification:1d", title: "Stale", body: "Clean", fireDate: now.addingTimeInterval(3600)),
        ])

        let offer = try offerRepo.insertOffer(
            OfferRecord(
                id: "o-rec-fri",
                issuer: "招商银行",
                title: "周五抢券",
                benefit: "20元",
                category: .timedDrop,
                deadline: "2026-12-31",
                planningRules: OfferPlanningRules(
                    enrollmentMode: EnrollmentMode.none,
                    dropSchedule: DropSchedule(cadence: .weekly, hour: 10, minute: 0, timezone: "Asia/Shanghai", weekdays: [5])
                )
            )
        )
        let part = try walletRepo.enableTrackingAndReminders(
            offerId: offer.id,
            periodKey: "2026-12",
            reminderLevel: .normal
        )

        let fri18 = OccurrenceIdentity(participationID: part.id, offerID: offer.id, periodKey: "2026-12", kind: .timedDrop, slotKey: "2026-12-18@10:00")
        let fri25 = OccurrenceIdentity(participationID: part.id, offerID: offer.id, periodKey: "2026-12", kind: .timedDrop, slotKey: "2026-12-25@10:00")

        let s1 = try await reconciler.reconcile(device: .iphone, syncEnabled: true, now: now, horizonDays: 20, localTimeZone: shanghaiTZ)
        #expect(s1.desiredCount == 2)
        #expect(s1.removedCount == 1) // stale airline event removed
        #expect(mockCenter.allPendingIDs == ["system:unrelated", "\(fri18.stableID):10m", "\(fri25.stableID):10m"])

        try walletRepo.changeOccurrence(fri18, to: .skipped, basedOn: part, now: "2026-12-16T02:00:00Z")
        let s2 = try await reconciler.reconcile(device: .iphone, syncEnabled: true, now: now, horizonDays: 20, localTimeZone: shanghaiTZ)
        #expect(s2.desiredCount == 1)
        #expect(s2.removedCount == 1)
        #expect(s2.unchangedCount == 1)
        #expect(mockCenter.allPendingIDs == ["system:unrelated", "\(fri25.stableID):10m"])

        // Verify typed routing metadata on scheduled reminder
        let rem25 = try #require(mockCenter.scheduledReminder(id: "\(fri25.stableID):10m"))
        #expect(rem25.routingUserInfo["eventStableID"] == fri25.stableID)
        #expect(rem25.routingUserInfo["periodKey"] == "2026-12")
        #expect(rem25.routingUserInfo["occurrenceStateKey"] == fri25.stateKey)
    }

    // MARK: - 8. Explicitly Stopped Campaign, Cross-Timezone Quiet Hours, Must-Grab Guard, Personal Dedup & Cross-Account Airline Separation

    @Test("Explicitly stopped campaign excludes future occurrences while preserving unsettled entitlements; cross-timezone quiet hours, must_grab guard, personal dedup & cross-account airline separation")
    func testStoppedCampaignAndEdgeCases() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = shanghaiTZ

        let profile = UserProfileRecord(primaryReminderDevice: .iphone, quietStartHour: 23, quietEndHour: 8, daytimeReminderHour: 10)
        let now = try #require(ISO8601Timestamp.date(from: "2026-12-16T01:00:00Z")) // 09:00 CST

        // 1) Explicitly stopped campaign (trackedAt == nil && userFieldTs["tracked_at"] != nil):
        // even if a late receipt kept trackingEnabled == true on a participation, future occurrences are suppressed!
        let stoppedOffer = OfferRecord(
            id: "o-stopped",
            issuer: "招行",
            title: "已停止跟踪活动",
            benefit: "返30元",
            category: .timedDrop,
            deadline: "2026-12-31",
            planningRules: OfferPlanningRules(
                enrollmentMode: .manual,
                enrollmentDeadline: "2026-12-20",
                dropSchedule: DropSchedule(cadence: .weekly, hour: 10, minute: 0, timezone: "Asia/Shanghai", weekdays: [5])
            ),
            trackedAt: nil,
            userFieldTs: ["tracked_at": "2026-12-15T10:00:00Z"]
        )
        let latePart = ParticipationRecord(
            offerId: stoppedOffer.id,
            periodKey: "2026-12",
            trackingEnabled: true,
            reminderLevel: .mustGrab,
            personalReminders: [PersonalReminderTime(id: "pr-stop", fireAt: "2026-12-18T02:00:00Z", enabled: true)]
        )
        let unsettledPriorClaim = EntitlementRecord(
            id: "ent-prior-claim",
            family: .recurringClaimRight,
            issuer: "招行",
            title: "11月待领取奖励",
            valueDisplay: "¥30",
            linkedOfferId: stoppedOffer.id,
            periodKey: "2026-11",
            expiresAt: "2026-12-20",
            state: .claimable
        )
        let stoppedReminders = CalendarPlanner.planReminders(
            offers: [stoppedOffer], participations: [latePart], entitlements: [unsettledPriorClaim],
            profile: profile, device: .iphone, syncEnabled: true,
            now: now, horizonDays: 20, localTimeZone: shanghaiTZ
        )
        #expect(stoppedReminders.allSatisfy { $0.targetRecordID == unsettledPriorClaim.id })
        let stoppedPending = PendingActionPlanner.plan(
            offers: [stoppedOffer], participations: [latePart], entitlements: [unsettledPriorClaim],
            profile: profile, device: .iphone, now: now, windowDays: 7, localTimeZone: shanghaiTZ
        )
        #expect(stoppedPending.items.map(\.identity) == [.walletExpiry(entitlementID: unsettledPriorClaim.id)])

        // 2) Non-timed-drop offer with reminderLevel == .mustGrab MUST NOT get dual-device redundancy on non-primary Mac (C4)
        let nonDropOffer = OfferRecord(
            id: "o-nondrop",
            issuer: "工行",
            title: "普通报名活动",
            benefit: "返20",
            category: .taskCampaign,
            deadline: "2026-12-20",
            planningRules: OfferPlanningRules(enrollmentMode: .manual, enrollmentDeadline: "2026-12-20")
        )
        let nonDropPart = ParticipationRecord(offerId: nonDropOffer.id, periodKey: "2026-12", trackingEnabled: true, reminderLevel: .mustGrab)
        let macNonDrop = CalendarPlanner.planReminders(
            offers: [nonDropOffer], participations: [nonDropPart], entitlements: [],
            profile: profile, device: .mac, syncEnabled: true,
            now: now, horizonDays: 10, localTimeZone: shanghaiTZ
        )
        #expect(macNonDrop.isEmpty)

        // 3) Ordinary timed drop at 08:05 CST (rawFire 07:55 in quiet hours) defers cleanly to 08:00 CST (still < opening!)
        let earlyMorningDrop = OfferRecord(
            id: "o-0805",
            issuer: "招行",
            title: "早八点零五抢券",
            benefit: "10元",
            category: .timedDrop,
            deadline: "2026-12-19",
            planningRules: OfferPlanningRules(
                enrollmentMode: EnrollmentMode.none,
                dropSchedule: DropSchedule(cadence: .oneTime, hour: 8, minute: 5, timezone: "Asia/Shanghai", oneTimeDate: CivilDate(year: 2026, month: 12, day: 19))
            )
        )
        let earlyPart = ParticipationRecord(offerId: earlyMorningDrop.id, periodKey: "2026-12", trackingEnabled: true, reminderLevel: .normal)
        let deferredReminders = CalendarPlanner.planReminders(
            offers: [earlyMorningDrop], participations: [earlyPart], entitlements: [],
            profile: profile, device: .iphone, syncEnabled: true,
            now: now, horizonDays: 10, localTimeZone: shanghaiTZ
        )
        #expect(deferredReminders.count == 1)
        #expect(cal.component(.hour, from: deferredReminders[0].fireDate) == 8)
        #expect(cal.component(.minute, from: deferredReminders[0].fireDate) == 0)

        // 4) Personal reminder deduplicates cleanly when Mac rule-based reminder arrives within 10 minutes
        let dedupPart = ParticipationRecord(
            offerId: earlyMorningDrop.id,
            periodKey: "2026-12",
            trackingEnabled: true,
            reminderLevel: .normal,
            personalReminders: [
                // 2026-12-19 08:00 CST = 2026-12-19T00:00:00Z -> matches deferred rule fireDate within 10 min!
                PersonalReminderTime(id: "pr-dup", fireAt: "2026-12-19T00:02:00Z", timeZone: "Asia/Shanghai", enabled: true)
            ]
        )
        let dedupReminders = CalendarPlanner.planReminders(
            offers: [earlyMorningDrop], participations: [dedupPart], entitlements: [],
            profile: profile, device: .iphone, syncEnabled: true,
            now: now, horizonDays: 10, localTimeZone: shanghaiTZ
        )
        #expect(dedupReminders.count == 1)
        #expect(dedupReminders[0].kind == .timedDrop)

        // 5) Cross-timezone drop: New York 12:00 EST (2026-12-18) = 2026-12-19 01:00 CST -> quiet hours evaluated in CST!
        let nyOffer = OfferRecord(
            id: "o-ny",
            issuer: "Amex",
            title: "NY Noon Drop",
            benefit: "$20",
            category: .timedDrop,
            deadline: "2026-12-19",
            planningRules: OfferPlanningRules(
                enrollmentMode: EnrollmentMode.none,
                dropSchedule: DropSchedule(cadence: .oneTime, hour: 12, minute: 0, timezone: "America/New_York", oneTimeDate: CivilDate(year: 2026, month: 12, day: 18))
            )
        )
        let nyPart = ParticipationRecord(offerId: nyOffer.id, periodKey: "2026-12", trackingEnabled: true, reminderLevel: .normal)
        let beforeQuietCST = try #require(ISO8601Timestamp.date(from: "2026-12-18T12:00:00Z")) // 20:00 CST
        let nyReminders = CalendarPlanner.planReminders(
            offers: [nyOffer], participations: [nyPart], entitlements: [],
            profile: profile, device: .iphone, syncEnabled: true,
            now: beforeQuietCST, horizonDays: 5, localTimeZone: shanghaiTZ
        )
        #expect(nyReminders.count == 1)
        #expect(cal.component(.hour, from: nyReminders[0].fireDate) == 22) // Pre-quiet alert before 23:00 CST!
        #expect(nyReminders[0].governingTimeZoneID == "America/New_York")

        // 6) Different airline accounts on the same date NEVER merge; same account on different dates NEVER merge
        let dec23 = CivilDate(year: 2026, month: 12, day: 23)
        let dec24 = CivilDate(year: 2026, month: 12, day: 24)
        let acc1 = EntitlementRecord(
            id: "air-1", family: .pointsMilesAccount, issuer: "国航", title: "国航1", valueDisplay: "1000",
            buckets: [
                EntitlementBucket(label: "定级里程", quantity: ScaledQuantity(decimal: 500, unit: .miles), expiresAt: dec23, kind: .qualifyingMilesRolloff),
                EntitlementBucket(label: "次日航段", quantity: ScaledQuantity(decimal: 1, unit: .count), expiresAt: dec24, kind: .qualifyingSegmentsRolloff),
            ]
        )
        let acc2 = EntitlementRecord(
            id: "air-2", family: .pointsMilesAccount, issuer: "国泰", title: "国泰2", valueDisplay: "2000",
            buckets: [
                EntitlementBucket(label: "定级航段", quantity: ScaledQuantity(decimal: 2, unit: .count), expiresAt: dec23, kind: .qualifyingSegmentsRolloff),
            ]
        )
        let splitAirEvents = CalendarPlanner.planAirlineValidityEvents(entitlements: [acc1, acc2], localTimeZone: shanghaiTZ)
        #expect(splitAirEvents.count == 3)

        // 7) Uncertain fit (FitStatus.pending) surfaces in Pending Actions with requiresFitVerification == true
        let pendingFitOffer = OfferRecord(
            id: "o-pending-fit",
            issuer: "招商银行",
            title: "受邀特惠",
            benefit: "返50元",
            category: .taskCampaign,
            deadline: "2026-12-20",
            fitPredicate: FitPredicate(
                clauses: [SingleCardClause(bank: "招商银行", audience: .invited)],
                hasUnmodeledCondition: true
            ),
            planningRules: OfferPlanningRules(enrollmentMode: .manual, enrollmentDeadline: "2026-12-20")
        )
        let pendingFitPart = ParticipationRecord(offerId: pendingFitOffer.id, periodKey: "2026-12", trackingEnabled: true, reminderLevel: .off)
        let pendingFitSummary = PendingActionPlanner.plan(
            offers: [pendingFitOffer], participations: [pendingFitPart], entitlements: [],
            holdings: [HoldingRecord(kind: .card, institution: "招行", name: "经典白", cardType: .credit)],
            profile: profile, device: .iphone, now: now, windowDays: 7, localTimeZone: shanghaiTZ
        )
        #expect(pendingFitSummary.badgeCount == 1)
        #expect(pendingFitSummary.items.first?.requiresFitVerification == true)
    }

    // MARK: - 9. Reminder Routing Derived From Event Identity

    @Test("ScheduledReminder derives routing and stable ID from required ActionEventIdentity + offset and rejects contradictions")
    func testReminderRoutingDerivedFromEventIdentity() throws {
        let fireDate = try #require(ISO8601Timestamp.date(from: "2026-12-18T01:50:00Z"))

        let occ = OccurrenceIdentity(
            participationID: "part-route", offerID: "offer-a", periodKey: "2026-12",
            kind: .timedDrop, slotKey: "2026-12-18@10:00"
        )
        let occReminder = try #require(ScheduledReminder(
            eventIdentity: .trackedOccurrence(occ), offsetLabel: "10m",
            title: "CMB · Drop", body: "Opening soon", fireDate: fireDate,
            isMustGrab: true, governingTimeZoneID: "Asia/Shanghai"
        ))
        #expect(occReminder.stableID == "\(occ.stableID):10m")
        #expect(occReminder.kind == .timedDrop)
        #expect(occReminder.targetRecordID == "offer-a")
        #expect(occReminder.periodKey == "2026-12")
        #expect(occReminder.occurrenceStateKey == occ.stateKey)
        #expect(occReminder.routingUserInfo == [
            "kind": "timed_drop", "targetRecordID": "offer-a", "eventStableID": occ.stableID,
            "periodKey": "2026-12", "occurrenceStateKey": occ.stateKey, "governingTimeZoneID": "Asia/Shanghai",
        ])

        // Non-payout rejects payoutPeriodKey; non-drop rejects isMustGrab; pendingFact and blank offset rejected
        #expect(ScheduledReminder(eventIdentity: .trackedOccurrence(occ), offsetLabel: "10m", title: "T", body: "B", fireDate: fireDate, payoutPeriodKey: "2027-01") == nil)
        let enrollOcc = OccurrenceIdentity(participationID: "part-route", offerID: "offer-a", periodKey: "2026-12", kind: .enrollmentWindow, slotKey: "2026-12-20")
        #expect(ScheduledReminder(eventIdentity: .trackedOccurrence(enrollOcc), offsetLabel: "1d", title: "T", body: "B", fireDate: fireDate)?.kind == .trackedDeadline)
        #expect(ScheduledReminder(eventIdentity: .trackedOccurrence(enrollOcc), offsetLabel: "1d", title: "T", body: "B", fireDate: fireDate, isMustGrab: true) == nil)
        #expect(ScheduledReminder(eventIdentity: .walletExpiry(entitlementID: "ent-1"), offsetLabel: "7d", title: "T", body: "B", fireDate: fireDate, isMustGrab: true) == nil)
        #expect(ScheduledReminder(eventIdentity: .pendingFactConfirmation(sourceID: "s1", pendingFactID: "p1"), offsetLabel: "at", title: "T", body: "B", fireDate: fireDate) == nil)
        #expect(ScheduledReminder(eventIdentity: .walletExpiry(entitlementID: "ent-1"), offsetLabel: "   ", title: "T", body: "B", fireDate: fireDate) == nil)

        // Airline validity 7d + 1d remain distinct requests with derived fields
        let airID = AirlineEventIdentity(entitlementID: "air-ca", localDate: CivilDate(year: 2026, month: 12, day: 25), kind: .redeemableExpiry, batchID: "b1")
        let air7d = try #require(ScheduledReminder(eventIdentity: .airlineValidity(airID), offsetLabel: "7d", title: "Air", body: "7d", fireDate: fireDate, governingTimeZoneID: "Asia/Shanghai"))
        let air1d = try #require(ScheduledReminder(eventIdentity: .airlineValidity(airID), offsetLabel: "1d", title: "Air", body: "1d", fireDate: fireDate.addingTimeInterval(6 * 86_400), governingTimeZoneID: "Asia/Shanghai"))
        #expect(air7d.stableID == "\(airID.stableID):7d" && air1d.stableID == "\(airID.stableID):1d")
        #expect(air7d.routingUserInfo == [
            "kind": "airline_validity", "targetRecordID": "air-ca", "eventStableID": airID.stableID,
            "airlineLocalDate": "2026-12-25", "airlineEventKind": "redeemable_expiry", "governingTimeZoneID": "Asia/Shanghai",
        ])
        #expect(ScheduledReminder(eventIdentity: .airlineValidity(airID), offsetLabel: "7d", title: "Air", body: "7d", fireDate: fireDate, payoutPeriodKey: "2026-12") == nil)

        // Overdue payout preserves independent entitlement periodKey in planned routingUserInfo
        let payoutEnt = EntitlementRecord(
            id: "ent-pay-plan", family: .voucherInstance, issuer: "CMB", title: "Nov Reward", valueDisplay: "¥50",
            periodKey: "2026-11", expectedPayoutDeadline: "2026-12-17", state: .promised
        )
        let planNow = try #require(ISO8601Timestamp.date(from: "2026-12-16T01:00:00Z"))
        let plannedPayouts = CalendarPlanner.planReminders(
            offers: [], participations: [], entitlements: [payoutEnt],
            profile: UserProfileRecord(primaryReminderDevice: .iphone, quietStartHour: 23, quietEndHour: 8, daytimeReminderHour: 10),
            device: .iphone, syncEnabled: true, now: planNow, horizonDays: 20, localTimeZone: shanghaiTZ
        )
        #expect(plannedPayouts.map(\.stableID) == ["payout:ent-pay-plan:d+1", "payout:ent-pay-plan:d+8"])
        #expect(plannedPayouts.allSatisfy { $0.routingUserInfo["periodKey"] == "2026-11" })
    }

    // MARK: - 10. Capture Boundary, Actionable Receipt Filtering & Purged Candidate Retirement

    @Test("captureSource never persists projected pendingFacts and purging sole candidate closes orphaned award review while preserving independent asset")
    func testCaptureBoundaryAndPurgedCandidateRetirement() throws {
        let db = try DatabaseContainer(inMemory: true)
        let offers = OfferRepository(container: db)
        let wallet = WalletRepository(container: db)
        let sources = SourceRepository(container: db)
        let now = "2026-12-18T02:00:00Z"
        let planNow = try #require(ISO8601Timestamp.date(from: now))

        // 1) captureSource must ignore any projected pendingFacts rather than persisting forged receipt decisions.
        var projected = SourceRecord(id: "src-forged", kind: .messages, streamKey: "messages", receivedAt: now, rawText: "报名成功")
        projected.pendingFacts = [
            PendingFactItem(
                id: "forged-fact",
                fact: FactReadItem(src: "B1", category: .enrollment, polarity: .confirmed, issuer: "招行", campaignName: "测试", summary: "已报名"),
                candidateOfferIds: ["o-none"],
                createdAt: now
            )
        ]
        let saved = try sources.captureSource(projected, now: now)
        #expect(saved.pendingFacts.isEmpty)
        #expect(try sources.fetchSourcesWithPendingFacts().isEmpty)
        #expect(try sources.receiptFacts(for: .source("src-forged")).isEmpty)

        // 2) PendingActionPlanner excludes progress reviews and candidate-less pending items from badge count.
        var plannerSrc = SourceRecord(id: "src-plan", kind: .messages, streamKey: "messages", receivedAt: now)
        plannerSrc.pendingFacts = [
            PendingFactItem(
                id: "pf-progress",
                fact: FactReadItem(src: "B1", category: .progress, polarity: .confirmed, issuer: "招行", campaignName: "消费礼", summary: "新增100元"),
                candidateOfferIds: ["o1"],
                createdAt: now
            ),
            PendingFactItem(
                id: "pf-empty",
                fact: FactReadItem(src: "B1", category: .awardDelivered, polarity: .confirmed, issuer: "招行", campaignName: "消费礼", summary: "已发券"),
                candidateOfferIds: [],
                createdAt: now
            ),
        ]
        let filteredSummary = PendingActionPlanner.plan(
            offers: [], participations: [], entitlements: [],
            sourcesWithPendingFacts: [plannerSrc],
            device: .mac, now: planNow, localTimeZone: shanghaiTZ
        )
        #expect(filteredSummary.badgeCount == 0)

        // 3) Purging sole candidate closes coded awardDelivered review as .applied (keeping independent voucher)
        //    and retires enrollment review as .retired; purging one of two candidates keeps the review .pending.
        let soleOffer = try offers.insertOffer(OfferRecord(
            id: "o-sole", issuer: "招商银行", title: "咖啡活动", benefit: "25元券",
            category: .taskCampaign, cadence: "每月1次", deadline: "2026-12-31", publishedAt: now
        ))
        let keepOffer = try offers.insertOffer(OfferRecord(
            id: "o-keep", issuer: "招商银行", title: "备用活动", benefit: "25元券",
            category: .taskCampaign, cadence: "每月1次", deadline: "2026-12-31", publishedAt: now
        ))

        let awardSrc = try sources.captureSource(SourceRecord(
            id: "src-award", kind: .messages, streamKey: "messages", receivedAt: now,
            discoverStatus: .done, factStatus: .pending, rawText: "【招商银行】咖啡活动已发券 CODE-SOLO。"
        ), now: now)
        let awardFact = FactReadItem(
            src: "B1", category: .awardDelivered, polarity: .confirmed, issuer: "招商银行",
            campaignName: "咖啡活动", summary: "已发券 CODE-SOLO", amount: 25, unit: .cny,
            credentialCode: "CODE-SOLO", rewardKind: .voucher
        )
        let awardCommit = try sources.commitFacts([.init(fact: awardFact, unresolved: [soleOffer])], source: awardSrc, now: now)
        #expect(awardCommit.queued == 1)

        let enrollSrc = try sources.captureSource(SourceRecord(
            id: "src-enroll", kind: .messages, streamKey: "messages", receivedAt: now,
            discoverStatus: .done, factStatus: .pending, rawText: "【招商银行】咖啡活动已报名成功。"
        ), now: now)
        let enrollFact = FactReadItem(
            src: "B1", category: .enrollment, polarity: .confirmed, issuer: "招商银行",
            campaignName: "咖啡活动", summary: "已报名成功", period: "2026-12"
        )
        let enrollCommit = try sources.commitFacts([.init(fact: enrollFact, unresolved: [soleOffer])], source: enrollSrc, now: now)
        #expect(enrollCommit.queued == 1)

        let multiSrc = try sources.captureSource(SourceRecord(
            id: "src-multi", kind: .messages, streamKey: "messages", receivedAt: now,
            discoverStatus: .done, factStatus: .pending, rawText: "【招商银行】活动已发券 CODE-MULTI。"
        ), now: now)
        let multiFact = FactReadItem(
            src: "B1", category: .awardDelivered, polarity: .confirmed, issuer: "招商银行",
            campaignName: "咖啡活动", summary: "已发券 CODE-MULTI", amount: 25, unit: .cny,
            credentialCode: "CODE-MULTI", rewardKind: .voucher
        )
        let multiCommit = try sources.commitFacts([.init(fact: multiFact, unresolved: [soleOffer, keepOffer])], source: multiSrc, now: now)
        #expect(multiCommit.queued == 1)

        let beforePurge = PendingActionPlanner.plan(
            offers: try offers.fetchActiveOffers(), participations: [], entitlements: try wallet.fetchActiveEntitlements(),
            sourcesWithPendingFacts: try sources.fetchSourcesWithPendingFacts(),
            device: .mac, now: planNow, localTimeZone: shanghaiTZ
        )
        #expect(beforePurge.badgeCount == 3)

        _ = try offers.softDeleteOffer(offerId: soleOffer.id, now: "2026-11-01T00:00:00Z")
        #expect(try offers.purgeExpiredTrash(olderThan: planNow, now: now) == 1)

        let afterAward = try #require(try sources.receiptFacts(for: .source(awardSrc.id)).first)
        #expect(afterAward.decision == .applied)
        #expect(afterAward.offerID == nil && afterAward.participationID == nil)
        #expect(afterAward.review.candidateOfferIds.isEmpty)
        #expect(afterAward.entitlementIDs.count == 1)

        let afterEnroll = try #require(try sources.receiptFacts(for: .source(enrollSrc.id)).first)
        #expect(afterEnroll.decision == .retired)
        #expect(afterEnroll.review.candidateOfferIds.isEmpty)

        let afterMulti = try #require(try sources.receiptFacts(for: .source(multiSrc.id)).first)
        #expect(afterMulti.decision == .pending)
        #expect(afterMulti.review.candidateOfferIds == [keepOffer.id])

        // Both independent vouchers survive and only the remaining multi-candidate review counts in badge.
        let vouchers = try wallet.fetchActiveEntitlements()
        #expect(Set(vouchers.compactMap(\.credentialCode)) == ["CODE-SOLO", "CODE-MULTI"])
        let afterPurge = PendingActionPlanner.plan(
            offers: try offers.fetchActiveOffers(), participations: [], entitlements: vouchers,
            sourcesWithPendingFacts: try sources.fetchSourcesWithPendingFacts(),
            device: .mac, now: planNow, localTimeZone: shanghaiTZ
        )
        #expect(afterPurge.badgeCount == 1)

        // Replaying the closed award source must not reissue a duplicate voucher.
        try sources.markSourceLaneStatus(sourceId: awardSrc.id, factStatus: .pending, now: now)
        _ = try sources.commitFacts([.init(fact: awardFact)], source: awardSrc, now: now)
        #expect(try wallet.fetchActiveEntitlements().filter { $0.credentialCode == "CODE-SOLO" }.count == 1)
    }
}
