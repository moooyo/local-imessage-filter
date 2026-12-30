import Foundation
import Testing
@testable import DealRadarCore

@Suite("Slice C — Calendar Deadlines, Quota ResetDay, Quiet Hours, Annual Fees, Airline Dedup & Visibility")
struct CalendarAndQuotaAutomationTests {
    private let tzSH = TimeZone(identifier: "Asia/Shanghai")!
    private let tzHST = TimeZone(identifier: "Pacific/Honolulu")!

    private func iso(_ raw: String) throws -> Date {
        try #require(ISO8601Timestamp.date(from: raw))
    }

    // MARK: - 1. .campaignDeadline End-to-End Support

    @Test("1A: Auto/no-signup offers expand .campaignDeadline across occurrences, reminders, pending, calendar, and changeOccurrence")
    func testCampaignDeadlineEndToEndForAutoAndNoSignupOffers() throws {
        let db = try DatabaseContainer(inMemory: true)
        let offerRepo = OfferRepository(container: db)
        let walletRepo = WalletRepository(container: db)

        let autoOffer = try offerRepo.insertOffer(OfferRecord(
            id: "offer-c1-auto",
            issuer: "招商银行",
            title: "4月免报名消费礼",
            benefit: "满1万返50",
            category: .taskCampaign,
            deadline: "2026-04-20",
            planningRules: OfferPlanningRules(
                enrollmentMode: .auto,
                periodQuota: PeriodQuota(count: 1, period: .monthly)
            ),
            trackedAt: "2026-04-01T00:00:00Z"
        ))
        let timedNoSignup = try offerRepo.insertOffer(OfferRecord(
            id: "offer-c1-timed",
            issuer: "兴业银行",
            title: "限时达标截止",
            benefit: "返30元",
            category: .directDiscount,
            deadline: "2026-04-18T18:00:00+08:00",
            planningRules: OfferPlanningRules(enrollmentMode: EnrollmentMode.none),
            trackedAt: "2026-04-01T00:00:00Z"
        ))

        let autoPart = try walletRepo.enableTrackingAndReminders(
            offerId: autoOffer.id, periodKey: "2026-04", reminderLevel: .normal, now: "2026-04-01T00:00:00Z"
        )
        let timedPart = try walletRepo.enableTrackingAndReminders(
            offerId: timedNoSignup.id, periodKey: "2026-04", reminderLevel: .off, now: "2026-04-01T00:00:00Z"
        )

        let now = try iso("2026-04-15T09:00:00+08:00")
        let end = try iso("2026-04-30T23:59:59+08:00")
        let profile = UserProfileRecord(daytimeReminderHour: 10)

        // expandTrackedOccurrences emits both .campaignDeadline occurrences.
        let occs = CalendarPlanner.expandTrackedOccurrences(
            offers: [autoOffer, timedNoSignup],
            participations: [autoPart, timedPart],
            from: now,
            to: end,
            localTimeZone: tzSH
        )
        #expect(occs.count == 2)
        #expect(occs.allSatisfy { $0.identity.kind == .campaignDeadline })
        #expect(occs.map(\.identity.slotKey) == ["2026-04-18@18:00", "2026-04-20"])

        // planReminders schedules 1d lead at 10:00 for autoOffer (reminderLevel == .normal) and 0 for reminderLevel == .off.
        let reminders = CalendarPlanner.planReminders(
            offers: [autoOffer, timedNoSignup],
            participations: [autoPart, timedPart],
            entitlements: [],
            profile: profile,
            now: now,
            horizonDays: 10,
            localTimeZone: tzSH
        )
        let autoDeadlineID = OccurrenceIdentity(
            participationID: autoPart.id, offerID: autoOffer.id, periodKey: "2026-04",
            kind: .campaignDeadline, slotKey: "2026-04-20"
        )
        #expect(reminders.map(\.stableID) == ["\(autoDeadlineID.stableID):1d"])

        // PendingActionPlanner surfaces both within 7 days regardless of reminderLevel (C10).
        let pending = PendingActionPlanner.plan(
            offers: [autoOffer, timedNoSignup],
            participations: [autoPart, timedPart],
            entitlements: [],
            profile: profile,
            now: now,
            windowDays: 7,
            localTimeZone: tzSH
        )
        #expect(pending.badgeCount == 2)
        #expect(pending.items(in: .trackedDeadlinesAndDrops).count == 2)

        // planCalendarEvents(.trackingWorkspace) emits each deadline exactly once without duplication.
        let cal = CalendarPlanner.planCalendarEvents(
            offers: [autoOffer, timedNoSignup],
            participations: [autoPart, timedPart],
            entitlements: [],
            profile: profile,
            year: 2026,
            month: 4,
            localTimeZone: tzSH,
            options: .trackingWorkspace
        )
        #expect(cal.filter { $0.targetRecordID == autoOffer.id }.count == 1)
        #expect(cal.filter { $0.targetRecordID == timedNoSignup.id }.count == 1)

        // WalletRepository.changeOccurrence works end-to-end on .campaignDeadline.
        let done = try walletRepo.changeOccurrence(autoDeadlineID, to: .enrolled, basedOn: autoPart, now: "2026-04-15T10:00:00+08:00")
        #expect(done.occurrenceState(for: autoDeadlineID)?.status == .enrolled)
        let undone = try walletRepo.changeOccurrence(autoDeadlineID, to: .notEnrolled, basedOn: done, now: "2026-04-15T10:05:00+08:00")
        #expect(undone.occurrenceState(for: autoDeadlineID)?.status == .notEnrolled)

        // Quota exhaustion suppresses .campaignDeadline across calendar, pending, reminders, and blocks changeOccurrence.
        let exhausted = try walletRepo.recordPeriodQuotaUse(
            offerId: autoOffer.id, periodKey: "2026-04", useActionId: "u1", now: "2026-04-15T10:10:00+08:00"
        )
        let calExhausted = CalendarPlanner.planCalendarEvents(
            offers: [autoOffer],
            participations: [exhausted],
            entitlements: [],
            year: 2026,
            month: 4,
            localTimeZone: tzSH,
            options: .trackingWorkspace
        )
        #expect(calExhausted.isEmpty)
        #expect(PendingActionPlanner.plan(
            offers: [autoOffer], participations: [exhausted], entitlements: [], now: now, localTimeZone: tzSH
        ).badgeCount == 0)
        #expect(throws: WriteConflict.inactive) {
            try walletRepo.changeOccurrence(autoDeadlineID, to: .enrolled, basedOn: exhausted, now: "2026-04-15T10:15:00+08:00")
        }
    }

    @Test("1B: Distinct .campaignDeadline on manual offer respects QuotaIndex, fitStatus, enrollment-date dedup, and changeOccurrence")
    func testDistinctCampaignDeadlineRespectsQuotaFitAndChangeOccurrence() throws {
        let db = try DatabaseContainer(inMemory: true)
        let offerRepo = OfferRepository(container: db)
        let walletRepo = WalletRepository(container: db)

        let manualOffer = try offerRepo.insertOffer(OfferRecord(
            id: "offer-c1-manual",
            issuer: "中信银行",
            title: "先报名后达标",
            benefit: "返100元",
            category: .taskCampaign,
            deadline: "2026-04-30",
            planningRules: OfferPlanningRules(
                enrollmentMode: .manual,
                enrollmentDeadline: "2026-04-15",
                periodQuota: PeriodQuota(count: 1, period: .monthly)
            ),
            trackedAt: "2026-04-01T00:00:00Z"
        ))
        let part = try walletRepo.enableTrackingAndReminders(
            offerId: manualOffer.id, periodKey: "2026-04", reminderLevel: .normal, now: "2026-04-01T00:00:00Z"
        )
        let deadlineID = OccurrenceIdentity(
            participationID: part.id, offerID: manualOffer.id, periodKey: "2026-04",
            kind: .campaignDeadline, slotKey: "2026-04-30"
        )

        // Marking distinct .campaignDeadline via changeOccurrence succeeds and updates calendar subtitle.
        let skipped = try walletRepo.changeOccurrence(deadlineID, to: .skipped, basedOn: part, now: "2026-04-10T10:00:00+08:00")
        let calAfterSkip = CalendarPlanner.planCalendarEvents(
            offers: [manualOffer], participations: [skipped], entitlements: [],
            year: 2026, month: 4, localTimeZone: tzSH, options: .trackingWorkspace
        )
        #expect(!calAfterSkip.contains { $0.identity == .trackedOccurrence(deadlineID) })

        // Ineligible offer with period enrollmentState == .enrolled does NOT leak unconfirmed .campaignDeadline.
        var ineligOffer = manualOffer
        ineligOffer.fitOverride = .ineligible
        var periodEnrolled = part
        periodEnrolled.enrollmentState = .enrolled
        let calInelig = CalendarPlanner.planCalendarEvents(
            offers: [ineligOffer], participations: [periodEnrolled], entitlements: [],
            year: 2026, month: 4, localTimeZone: tzSH, options: .trackingWorkspace
        )
        #expect(!calInelig.contains { $0.identity == .trackedOccurrence(deadlineID) })
    }

    // MARK: - 2. PeriodQuota.resetDay End-to-End

    @Test("2: PeriodQuota.resetDay splits monthly, weekly, quarterly, and yearly quota buckets with month-end clamping")
    func testPeriodQuotaResetDayEndToEnd() throws {
        // Monthly resetDay = 15: [Mar 15..Apr 14] vs [Apr 15..May 14] vs [May 15..Jun 14]
        let monthlyQuota = PeriodQuota(count: 1, period: .monthly, resetDay: 15)
        #expect(CalendarPlanner.requiresExplicitQuotaDate(forPeriodKey: "2026-04", quota: monthlyQuota))
        #expect(!CalendarPlanner.requiresExplicitQuotaDate(forPeriodKey: "2026-04", quota: PeriodQuota(count: 1, period: .monthly, resetDay: 1)))
        #expect(!CalendarPlanner.requiresExplicitQuotaDate(forPeriodKey: "2026-04", quota: PeriodQuota(count: 1, period: .monthly)))

        let monthlyOffer = OfferRecord(
            id: "offer-reset-monthly",
            issuer: "招行",
            title: "15日重置每月1次",
            benefit: "立减20",
            category: .timedDrop,
            deadline: "2026-06-30",
            planningRules: OfferPlanningRules(
                enrollmentMode: EnrollmentMode.none,
                periodQuota: monthlyQuota,
                dropSchedule: DropSchedule(cadence: .daily, hour: 10, minute: 0, timezone: "Asia/Shanghai")
            ),
            trackedAt: "2026-04-01T00:00:00Z"
        )
        let aprPart = ParticipationRecord(
            offerId: monthlyOffer.id,
            periodKey: "2026-04",
            trackingEnabled: true,
            quotaUseIds: ["2026-04-10::u-cycle1", "2026-04-20::u-cycle2"]
        )
        let mayPart = ParticipationRecord(
            offerId: monthlyOffer.id,
            periodKey: "2026-05",
            trackingEnabled: true
        )
        let idx = CalendarPlanner.makeQuotaIndex(offers: [monthlyOffer], participations: [aprPart, mayPart])
        // Cycle [Mar 15..Apr 14] exhausted by Apr 10 use.
        #expect(idx.isExhausted(for: aprPart, quota: monthlyQuota, on: CivilDate(year: 2026, month: 4, day: 14)))
        // Cycle [Apr 15..May 14] exhausted by Apr 20 use across April and May participations!
        #expect(idx.isExhausted(for: aprPart, quota: monthlyQuota, on: CivilDate(year: 2026, month: 4, day: 15)))
        #expect(idx.isExhausted(for: mayPart, quota: monthlyQuota, on: CivilDate(year: 2026, month: 5, day: 14)))
        // Cycle [May 15..Jun 14] is fresh!
        #expect(!idx.isExhausted(for: mayPart, quota: monthlyQuota, on: CivilDate(year: 2026, month: 5, day: 15)))

        let mayOpen = CalendarPlanner.expandTrackedOccurrences(
            offers: [monthlyOffer],
            participations: [aprPart, mayPart],
            from: try iso("2026-05-12T00:00:00+08:00"),
            to: try iso("2026-05-16T23:59:59+08:00"),
            localTimeZone: tzSH
        )
        #expect(mayOpen.map(\.localDate.isoString) == ["2026-05-15", "2026-05-16"])

        // Month-end clamping: resetDay = 31 clamps to Feb 28 in non-leap 2026.
        let clampQuota = PeriodQuota(count: 1, period: .monthly, resetDay: 31)
        let clampPart = ParticipationRecord(
            offerId: "o-clamp",
            periodKey: "2026-02",
            quotaUseIds: ["2026-02-28::feb-cycle"]
        )
        let clampIdx = CalendarPlanner.QuotaIndex(participations: [clampPart], quotasByOfferID: ["o-clamp": clampQuota])
        #expect(!clampIdx.isExhausted(for: clampPart, quota: clampQuota, on: CivilDate(year: 2026, month: 2, day: 27)))
        #expect(clampIdx.isExhausted(for: clampPart, quota: clampQuota, on: CivilDate(year: 2026, month: 2, day: 28)))
        #expect(clampIdx.isExhausted(for: clampPart, quota: clampQuota, on: CivilDate(year: 2026, month: 3, day: 30)))
        #expect(!clampIdx.isExhausted(for: clampPart, quota: clampQuota, on: CivilDate(year: 2026, month: 3, day: 31)))

        // Weekly resetDay = 3 (Wednesday start): Wed Apr 1..Tue Apr 7 vs Wed Apr 8..Tue Apr 14.
        let wedQuota = PeriodQuota(count: 1, period: .weekly, resetDay: 3)
        #expect(CalendarPlanner.requiresExplicitQuotaDate(forPeriodKey: "2026-W15", quota: wedQuota))
        #expect(!CalendarPlanner.requiresExplicitQuotaDate(forPeriodKey: "2026-W15", quota: PeriodQuota(count: 1, period: .weekly, resetDay: 1)))
        let wedPart = ParticipationRecord(
            offerId: "o-wed",
            periodKey: "2026-04",
            quotaUseIds: ["2026-04-07::tue-use"]
        )
        let wedIdx = CalendarPlanner.QuotaIndex(participations: [wedPart], quotasByOfferID: ["o-wed": wedQuota])
        #expect(wedIdx.isExhausted(for: wedPart, quota: wedQuota, on: CivilDate(year: 2026, month: 4, day: 1)))
        #expect(wedIdx.isExhausted(for: wedPart, quota: wedQuota, on: CivilDate(year: 2026, month: 4, day: 7)))
        #expect(!wedIdx.isExhausted(for: wedPart, quota: wedQuota, on: CivilDate(year: 2026, month: 4, day: 8)))

        // Quarterly & yearly resetDay = 15.
        let qQuota = PeriodQuota(count: 1, period: .quarterly, resetDay: 15)
        #expect(CalendarPlanner.requiresExplicitQuotaDate(forPeriodKey: "2026-Q2", quota: qQuota))
        #expect(CalendarPlanner.requiresExplicitQuotaDate(forPeriodKey: "2026-04", quota: qQuota))
        #expect(!CalendarPlanner.requiresExplicitQuotaDate(forPeriodKey: "2026-05", quota: qQuota))
        let qPart = ParticipationRecord(offerId: "o-q15", periodKey: "2026", quotaUseIds: ["2026-04-14::q1-end"])
        let qIdx = CalendarPlanner.QuotaIndex(participations: [qPart], quotasByOfferID: ["o-q15": qQuota])
        #expect(qIdx.isExhausted(for: qPart, quota: qQuota, on: CivilDate(year: 2026, month: 1, day: 15)))
        #expect(!qIdx.isExhausted(for: qPart, quota: qQuota, on: CivilDate(year: 2026, month: 4, day: 15)))

        let yQuota = PeriodQuota(count: 1, period: .yearly, resetDay: 15)
        #expect(CalendarPlanner.requiresExplicitQuotaDate(forPeriodKey: "2026", quota: yQuota))
        #expect(CalendarPlanner.requiresExplicitQuotaDate(forPeriodKey: "2026-01", quota: yQuota))
        #expect(!CalendarPlanner.requiresExplicitQuotaDate(forPeriodKey: "2026-02", quota: yQuota))
        let yPart = ParticipationRecord(offerId: "o-y15", periodKey: "2026", quotaUseIds: ["2026-01-14::prev-year"])
        let yIdx = CalendarPlanner.QuotaIndex(participations: [yPart], quotasByOfferID: ["o-y15": yQuota])
        #expect(yIdx.isExhausted(for: yPart, quota: yQuota, on: CivilDate(year: 2025, month: 6, day: 1)))
        #expect(!yIdx.isExhausted(for: yPart, quota: yQuota, on: CivilDate(year: 2026, month: 1, day: 15)))
    }

    // MARK: - 3. Quiet-Hours Personal Reminder Fixes

    @Test("3: Quiet-hours rollover drops stale unbound reminders, preserves distinct independent memos, respects reminderLevel == .off, and aligns calendar")
    func testQuietHoursPersonalReminderFixes() throws {
        let profile = UserProfileRecord(quietStartHour: 23, quietEndHour: 8, daytimeReminderHour: 10)
        let now = try iso("2026-12-19T20:00:00+08:00")

        // 3A: Timed drop at 07:30+08:00 (offer ends Dec 31); unbound reminder at 07:00 rolls to 08:00 (>= 07:30) -> dropped in reminders AND calendar!
        let earlyDropOffer = OfferRecord(
            id: "offer-q-drop",
            issuer: "浦发银行",
            title: "早七点半开抢",
            benefit: "返20",
            category: .timedDrop,
            deadline: "2026-12-31",
            planningRules: OfferPlanningRules(
                enrollmentMode: EnrollmentMode.none,
                dropSchedule: DropSchedule(
                    cadence: .oneTime, hour: 7, minute: 30, timezone: "Asia/Shanghai",
                    oneTimeDate: CivilDate(year: 2026, month: 12, day: 20)
                )
            ),
            trackedAt: "2026-12-01T00:00:00Z"
        )
        let earlyDropPart = ParticipationRecord(
            offerId: earlyDropOffer.id,
            periodKey: "2026-12",
            trackingEnabled: true,
            reminderLevel: .off,
            personalReminders: [
                PersonalReminderTime(
                    id: "pr-unbound-late",
                    fireAt: "2026-12-20T07:00:00+08:00",
                    timeZone: "Asia/Shanghai",
                    enabled: true,
                    label: "07:00 闹钟",
                    target: nil
                ),
            ]
        )
        let dropRems = CalendarPlanner.planReminders(
            offers: [earlyDropOffer], participations: [earlyDropPart], entitlements: [],
            profile: profile, now: now, horizonDays: 10, localTimeZone: tzSH
        )
        #expect(dropRems.isEmpty)
        let dropCal = CalendarPlanner.planCalendarEvents(
            offers: [earlyDropOffer], participations: [earlyDropPart], entitlements: [],
            profile: profile, year: 2026, month: 12, localTimeZone: tzSH, options: .trackingWorkspace
        )
        #expect(!dropCal.contains {
            if case .trackedOccurrence(let occ) = $0.identity { return occ.kind == .personalReminder }
            return false
        })

        // 3B: Date-only occurrence on Dec 20 (Asia/Shanghai) viewed from Honolulu (UTC-10):
        // Dec 19 23:30 HST (= Dec 20 17:30 CST) rolls to Dec 20 08:00 HST (= Dec 21 02:00 CST > Dec 20!) -> dropped!
        let cnDateOffer = OfferRecord(
            id: "offer-q-cn",
            issuer: "工行",
            title: "12月20日报名",
            benefit: "返30",
            category: .taskCampaign,
            deadline: "2026-12-31",
            planningRules: OfferPlanningRules(enrollmentMode: .manual, enrollmentDeadline: "2026-12-20"),
            trackedAt: "2026-12-01T00:00:00Z"
        )
        let cnDatePart = ParticipationRecord(
            offerId: cnDateOffer.id,
            periodKey: "2026-12",
            trackingEnabled: true,
            reminderLevel: .off,
            personalReminders: [
                PersonalReminderTime(
                    id: "pr-hst-roll",
                    fireAt: "2026-12-19T23:30:00-10:00",
                    timeZone: "Pacific/Honolulu",
                    enabled: true,
                    target: nil
                ),
            ]
        )
        let hstRems = CalendarPlanner.planReminders(
            offers: [cnDateOffer], participations: [cnDatePart], entitlements: [],
            profile: profile, now: try iso("2026-12-19T10:00:00-10:00"), horizonDays: 10, localTimeZone: tzHST
        )
        #expect(hstRems.isEmpty)

        // 3C: Two distinct .independentMemo reminders pushed to 08:00 by quiet hours are BOTH preserved!
        let memoOffer = OfferRecord(
            id: "offer-q-memos",
            issuer: "招行",
            title: "双备忘活动",
            benefit: "返50",
            category: .taskCampaign,
            deadline: "2026-12-31",
            trackedAt: "2026-12-01T00:00:00Z"
        )
        let memoPart = ParticipationRecord(
            offerId: memoOffer.id,
            periodKey: "2026-12",
            trackingEnabled: true,
            reminderLevel: .off,
            personalReminders: [
                PersonalReminderTime(id: "memo-a", fireAt: "2026-12-20T01:00:00+08:00", timeZone: "Asia/Shanghai", label: "核对主卡", target: .independentMemo),
                PersonalReminderTime(id: "memo-b", fireAt: "2026-12-20T03:30:00+08:00", timeZone: "Asia/Shanghai", label: "核对积分", target: .independentMemo),
            ]
        )
        let memoRems = CalendarPlanner.planReminders(
            offers: [memoOffer], participations: [memoPart], entitlements: [],
            profile: profile, now: now, horizonDays: 10, localTimeZone: tzSH
        )
        #expect(memoRems.count == 2)
        #expect(Set(memoRems.map(\.body)) == ["核对主卡", "核对积分"])

        // 3D: With reminderLevel == .off, unbound personal reminder at 10:00 is NOT killed by hypothetical completed rule fire date.
        let twoSlotOffer = OfferRecord(
            id: "offer-q-off",
            issuer: "中行",
            title: "两期报名",
            benefit: "返40",
            category: .taskCampaign,
            deadline: "2026-12-31",
            planningRules: OfferPlanningRules(
                enrollmentMode: .manual,
                enrollmentDeadline: "2026-12-21T10:00:00+08:00",
                additionalEnrollmentDeadlines: ["2026-12-25T10:00:00+08:00"]
            ),
            trackedAt: "2026-12-01T00:00:00Z"
        )
        var offPart = ParticipationRecord(
            offerId: twoSlotOffer.id,
            periodKey: "2026-12",
            trackingEnabled: true,
            reminderLevel: .off,
            personalReminders: [
                // Matches Dec 21's hypothetical 1d rule fire (Dec 20 10:00), while Dec 25 is still open.
                PersonalReminderTime(id: "pr-off-10", fireAt: "2026-12-20T10:00:00+08:00", timeZone: "Asia/Shanghai", target: nil),
            ]
        )
        let dec21Slot = OccurrenceIdentity(
            participationID: offPart.id, offerID: twoSlotOffer.id, periodKey: "2026-12",
            kind: .enrollmentWindow, slotKey: "2026-12-21@10:00"
        )
        offPart.setOccurrenceState(.enrolled, for: dec21Slot, now: "2026-12-19T12:00:00+08:00")
        let offRems = CalendarPlanner.planReminders(
            offers: [twoSlotOffer], participations: [offPart], entitlements: [],
            profile: profile, now: now, horizonDays: 10, localTimeZone: tzSH
        )
        #expect(offRems.count == 1)
        #expect(offRems[0].kind == .personalReminder)
    }

    // MARK: - 4. PendingActionPlanner Non-Card activeProgress Expiration

    @Test("4: Non-card activeProgress expires when offer ends or periodKey is outside today")
    func testNonCardActiveProgressExpiration() throws {
        let now = try iso("2026-04-15T10:00:00+08:00")
        let snap = ProgressSnapshot(label: "已消费 ¥2,000", value: ScaledQuantity(minorUnits: 200_000, unit: .cny), origin: .manualMac)

        let activeOffer = OfferRecord(
            id: "o-prog-active", issuer: "招行", title: "进行中", benefit: "返50",
            category: .taskCampaign, deadline: "2026-06-30"
        )
        let endedOffer = OfferRecord(
            id: "o-prog-ended", issuer: "招行", title: "已结束", benefit: "返50",
            category: .taskCampaign, deadline: "2026-04-10"
        )

        let currentPart = ParticipationRecord(offerId: activeOffer.id, periodKey: "2026-04", trackingEnabled: true, logs: [snap])
        let pastPeriodPart = ParticipationRecord(offerId: activeOffer.id, periodKey: "2026-03", trackingEnabled: true, logs: [snap])
        let futurePeriodPart = ParticipationRecord(offerId: activeOffer.id, periodKey: "2026-05", trackingEnabled: true, logs: [snap])
        let endedOfferPart = ParticipationRecord(offerId: endedOffer.id, periodKey: "2026-04", trackingEnabled: true, logs: [snap])

        let summary = PendingActionPlanner.plan(
            offers: [activeOffer, endedOffer],
            participations: [currentPart, pastPeriodPart, futurePeriodPart, endedOfferPart],
            entitlements: [],
            now: now,
            localTimeZone: tzSH
        )
        let progressItems = summary.items(in: .activeProgress)
        #expect(progressItems.map(\.identity) == [.activeProgress(participationID: currentPart.id)])
    }

    // MARK: - 5. CardAnnualFee Multi-Year Range, Waived Next-Cycle Rollover & Leap-Day / CivilDate Validation

    @Test("5: Annual fees project all unwaived cycles in range, clamp invalid leap anchors, and CivilDate rejects invalid calendar dates")
    func testAnnualFeeMultiYearAndCivilDateValidation() throws {
        // CivilDate(isoString:) validates calendar day bounds.
        #expect(CivilDate(isoString: "2026-02-29") == nil)
        #expect(CivilDate(isoString: "2026-04-31") == nil)
        #expect(CivilDate(isoString: "2100-02-29") == nil)
        #expect(CivilDate(isoString: "2024-02-29") == CivilDate(year: 2024, month: 2, day: 29))
        #expect(CivilDate(isoString: "2000-02-29") == CivilDate(year: 2000, month: 2, day: 29))
        #expect(CivilDate(isoString: "2026-02-28") == CivilDate(year: 2026, month: 2, day: 28))

        // Invalid non-leap anchor CivilDate(2026, 2, 29) clamps to 2026-02-28 and restores 2028-02-29.
        let invalidLeapAnchor = CardAnnualFee(
            policy: .charged,
            amountMinorUnits: 360_000,
            billingDate: CivilDate(year: 2026, month: 2, day: 29)
        )
        #expect(invalidLeapAnchor.nextBillingDate(asOf: CivilDate(year: 2026, month: 1, day: 1)) == CivilDate(year: 2026, month: 2, day: 28))
        #expect(invalidLeapAnchor.nextBillingDate(asOf: CivilDate(year: 2026, month: 3, day: 1)) == CivilDate(year: 2027, month: 2, day: 28))
        #expect(invalidLeapAnchor.nextBillingDate(asOf: CivilDate(year: 2027, month: 3, day: 1)) == CivilDate(year: 2028, month: 2, day: 29))

        // Multi-year range & waived current cycle advances to next anniversary year.
        var waivedFee = CardAnnualFee(
            policy: .charged,
            amountMinorUnits: 360_000,
            billingDate: CivilDate(year: 2026, month: 12, day: 25)
        )
        waivedFee.setWaivedForCurrentCycle(true, asOf: CivilDate(year: 2026, month: 12, day: 20))

        let card = HoldingRecord(
            id: "card-multi-year",
            kind: .card,
            institution: "招商银行",
            name: "经典白",
            annualFee: waivedFee
        )

        let calEvents = CalendarPlanner.planCalendarEvents(
            offers: [], participations: [], entitlements: [], holdings: [card],
            from: CivilDate(year: 2026, month: 12, day: 1),
            to: CivilDate(year: 2028, month: 12, day: 31),
            localTimeZone: tzSH
        )
        #expect(calEvents.map(\.localDate) == [
            CivilDate(year: 2027, month: 12, day: 25),
            CivilDate(year: 2028, month: 12, day: 25),
        ])

        // 365-day reminder horizon starting Dec 20, 2026 captures 7d lead (Dec 18, 2027) for next unwaived cycle!
        let rems = CalendarPlanner.planReminders(
            offers: [], participations: [], entitlements: [], holdings: [card],
            now: try iso("2026-12-20T09:00:00+08:00"),
            horizonDays: 365,
            localTimeZone: tzSH
        )
        #expect(rems.map(\.eventIdentity) == [.cardAnnualFee(holdingID: card.id, billingDate: CivilDate(year: 2027, month: 12, day: 25))])
        #expect(rems.map(\.offsetLabel) == ["7d"])
    }

    // MARK: - 6. verifiedOfficialAirlineIssuerKeys Double-Suppression Fix

    @Test("6: Suppressed official airline accounts fall back to SMS mileage expiry alerts instead of silencing both")
    func testAirlineVerifiedKeysFallbackToSMS() throws {
        let now = try iso("2026-12-28T09:00:00+08:00")
        let smsAlert = EntitlementRecord(
            id: "sms-csair-exp",
            family: .voucherInstance,
            issuer: "中国南方航空",
            title: "南航里程即将过期",
            valueDisplay: "302里程",
            expiresAt: "2026-12-31",
            state: .available
        )
        #expect(smsAlert.isSMSMileageExpiryAlert)

        // Case A: Manually calibrated official account (`redeemableBatchesPendingVerification == true`) -> SMS stays visible!
        var pendingMeta = AirlineMetadata(programName: "明珠俱乐部", sessionNeedsReauth: false, redeemableBatchesPendingVerification: true)
        pendingMeta.redeemableVerifiedAt = "2026-12-28T05:00:00Z"
        let pendingOfficial = EntitlementRecord(
            id: "air-csair-pending",
            family: .pointsMilesAccount,
            issuer: "中国南方航空",
            title: "明珠俱乐部",
            valueDisplay: "5,000里程",
            buckets: [EntitlementBucket(label: "旧批次", quantity: ScaledQuantity(minorUnits: 30_200, unit: .miles), expiresAt: CivilDate(year: 2026, month: 12, day: 31), kind: .redeemableExpiry)],
            airlineMetadata: pendingMeta,
            state: .available
        )
        #expect(CalendarPlanner.verifiedOfficialAirlineIssuerKeys(from: [pendingOfficial]).isEmpty)
        let pendingA = PendingActionPlanner.plan(offers: [], participations: [], entitlements: [smsAlert, pendingOfficial], now: now, localTimeZone: tzSH)
        #expect(pendingA.items.map(\.targetRecordID) == [smsAlert.id])

        // Case B: Disproved official batches (balance 0 < cached batch 302) -> SMS stays visible!
        var disprovedMeta = AirlineMetadata(programName: "明珠俱乐部", sessionNeedsReauth: false)
        disprovedMeta.redeemableVerifiedAt = "2026-12-28T05:00:00Z"
        let disprovedOfficial = EntitlementRecord(
            id: "air-csair-disproved",
            family: .pointsMilesAccount,
            issuer: "中国南方航空",
            title: "明珠俱乐部",
            valueDisplay: "0里程",
            buckets: [EntitlementBucket(label: "旧批次", quantity: ScaledQuantity(minorUnits: 30_200, unit: .miles), expiresAt: CivilDate(year: 2026, month: 12, day: 31), kind: .redeemableExpiry)],
            airlineMetadata: disprovedMeta,
            logs: [EntitlementLogEntry(kind: .balanceCheckpoint, deltaMinorUnits: 0, unit: .miles, effectiveAt: "2026-12-28T05:00:00Z", origin: .airlineAPI)],
            state: .available
        )
        #expect(disprovedOfficial.hasDisprovedRedeemableExpiryBatches)
        #expect(CalendarPlanner.verifiedOfficialAirlineIssuerKeys(from: [disprovedOfficial]).isEmpty)
        let pendingB = PendingActionPlanner.plan(offers: [], participations: [], entitlements: [smsAlert, disprovedOfficial], now: now, localTimeZone: tzSH)
        #expect(pendingB.items.map(\.targetRecordID) == [smsAlert.id])

        // Case C: Inactive/expired official account -> SMS stays visible!
        var expiredOfficial = disprovedOfficial
        expiredOfficial.logs = [EntitlementLogEntry(kind: .balanceCheckpoint, deltaMinorUnits: 500_000, unit: .miles, effectiveAt: "2026-12-28T05:00:00Z", origin: .airlineAPI)]
        expiredOfficial.state = .expired
        #expect(CalendarPlanner.verifiedOfficialAirlineIssuerKeys(from: [expiredOfficial]).isEmpty)
    }

    // MARK: - 7. planCalendarEvents Rolling-Batch asOf Resolution

    @Test("7: planCalendarEvents resolves rolling batches against the viewed range rather than 1970-01-01 while preserving in-month expiries")
    func testCalendarRollingBatchAsOfResolution() {
        let pool = EntitlementRecord(
            id: "ent-rolling-cal",
            family: .allowancePool,
            issuer: "中信银行",
            title: "36+1 权益点",
            valueDisplay: "3点",
            buckets: [
                EntitlementBucket(
                    label: "12月达标",
                    quantity: ScaledQuantity(minorUnits: 300, unit: .points),
                    availableFrom: CivilDate(year: 2027, month: 1, day: 1),
                    expiresAt: CivilDate(year: 2027, month: 2, day: 5),
                    kind: .redeemableExpiry,
                    batchID: "b-dec"
                ),
            ],
            rewardMetadata: RewardMetadata(
                rollingExpiryRule: RollingExpiryRule(grantSchedule: .nextMonthOnDay(1), expirySchedule: .nextMonthDay(5), unit: .points)
            ),
            logs: [
                // Early manual use logged 2 days before nominal `availableFrom` relies on Pass 2 (`availableFrom <= today`).
                EntitlementLogEntry(
                    id: "use-early-grant",
                    kind: .use,
                    deltaMinorUnits: -100,
                    unit: .points,
                    effectiveAt: "2026-12-30T10:00:00Z",
                    origin: .manualMac,
                    createdAt: "2026-12-30T10:00:00Z"
                ),
            ],
            state: .available
        )

        let events = CalendarPlanner.planCalendarEvents(
            offers: [], participations: [], entitlements: [pool],
            year: 2027, month: 2, localTimeZone: tzSH
        )
        #expect(events.count == 1)
        #expect(events[0].localDate == CivilDate(year: 2027, month: 2, day: 5))
        // Backdated 1pt use deducted from 3pt batch -> 2点到期 (not 3点到期!).
        #expect(events[0].title.contains("2点到期"))
    }

    // MARK: - 8. Non-Shanghai Timed Deadlines, Half-Open Intervals & OfferVisibility.hasEnded

    @Test("8: Non-Shanghai timed deadlines govern in their offset, half-open intervals exclude exact cutoffs, and unparseable deadlines archive after 90d")
    func testNonShanghaiDeadlinesHalfOpenIntervalsAndHasEnded() throws {
        // 8A: Explicit -04:00 deadline on April 30 stays in April instead of truncating to Shanghai Apr 30 24:00 or dropping as May 1.
        let usOffer = OfferRecord(
            id: "offer-us-edt",
            issuer: "Amex",
            title: "April EDT Promo",
            benefit: "$50 credit",
            category: .taskCampaign,
            deadline: "2026-04-30T23:59:59-04:00",
            planningRules: OfferPlanningRules(enrollmentMode: .auto),
            trackedAt: "2026-04-01T00:00:00Z"
        )
        let govTZ = CalendarPlanner.governingTimeZone(for: usOffer)
        #expect(govTZ.secondsFromGMT() == -4 * 3_600)
        let expectedCutoff = try iso("2026-04-30T23:59:59-04:00")
        #expect(CalendarPlanner.offerValidityCutoff(for: usOffer, periodKey: "2026-04") == expectedCutoff)

        let usPart = ParticipationRecord(offerId: usOffer.id, periodKey: "2026-04", trackingEnabled: true, reminderLevel: .normal)
        let aprEvents = CalendarPlanner.planCalendarEvents(
            offers: [usOffer], participations: [usPart], entitlements: [],
            year: 2026, month: 4, localTimeZone: tzSH, options: .trackingWorkspace
        )
        #expect(aprEvents.count == 1)
        #expect(aprEvents[0].localDate == CivilDate(year: 2026, month: 4, day: 30))
        #expect(aprEvents[0].exactTime == expectedCutoff)

        let utcOffer = OfferRecord(
            id: "offer-utc-z",
            issuer: "HSBC UK",
            title: "April UTC Promo",
            benefit: "£20",
            category: .taskCampaign,
            deadline: "2026-04-30T23:59:59Z",
            planningRules: OfferPlanningRules(enrollmentMode: .auto)
        )
        #expect(CalendarPlanner.governingTimeZone(for: utcOffer).secondsFromGMT() == 0)

        // 8B: Half-open boundaries.
        // resolvedEnrollmentSlots rejects date-only Apr 10 when deadline is Apr 10 00:00+08:00.
        let midnightEndedOffer = OfferRecord(
            id: "offer-halfopen-slot",
            issuer: "招行",
            title: "零点截止",
            benefit: "返10",
            category: .taskCampaign,
            deadline: "2026-04-10T00:00:00+08:00",
            planningRules: OfferPlanningRules(enrollmentMode: .manual, enrollmentDeadline: "2026-04-10")
        )
        #expect(CalendarPlanner.resolvedEnrollmentSlots(for: midnightEndedOffer, periodKey: "2026-04").isEmpty)

        // expandTrackedOccurrences excludes date-only slot at exact timed offer cutoff (`last <= startDate`).
        let exactCutoffOffer = OfferRecord(
            id: "offer-halfopen-expand",
            issuer: "招行",
            title: "18点截止",
            benefit: "返10",
            category: .taskCampaign,
            deadline: "2026-04-10T18:00:00+08:00",
            planningRules: OfferPlanningRules(enrollmentMode: .manual, enrollmentDeadline: "2026-04-10")
        )
        let exactPart = ParticipationRecord(offerId: exactCutoffOffer.id, periodKey: "2026-04", trackingEnabled: true)
        let atCutoff = try iso("2026-04-10T18:00:00+08:00")
        #expect(CalendarPlanner.expandTrackedOccurrences(
            offers: [exactCutoffOffer], participations: [exactPart],
            from: atCutoff, to: try iso("2026-04-20T00:00:00+08:00"), localTimeZone: tzSH
        ).isEmpty)

        // expandDropOpenings excludes drop opening at exact timed offer cutoff (`instant < maxInstant`).
        let exactDropOffer = OfferRecord(
            id: "offer-halfopen-drop",
            issuer: "招行",
            title: "10点截止同刻开抢",
            benefit: "返10",
            category: .timedDrop,
            deadline: "2026-04-10T10:00:00+08:00",
            planningRules: OfferPlanningRules(
                enrollmentMode: EnrollmentMode.none,
                dropSchedule: DropSchedule(
                    cadence: .oneTime, hour: 10, minute: 0, timezone: "Asia/Shanghai",
                    oneTimeDate: CivilDate(year: 2026, month: 4, day: 10)
                )
            )
        )
        let dropPart = ParticipationRecord(offerId: exactDropOffer.id, periodKey: "2026-04", trackingEnabled: true)
        #expect(CalendarPlanner.expandTrackedOccurrences(
            offers: [exactDropOffer], participations: [dropPart],
            from: try iso("2026-04-10T08:00:00+08:00"), to: try iso("2026-04-10T12:00:00+08:00"), localTimeZone: tzSH
        ).isEmpty)

        // 8C: OfferVisibility.hasEnded archives unparseable non-long-term deadline after 90 days, while keeping "长期" exempt.
        let now = try iso("2026-12-30T00:00:00Z")
        let soldOutOld = OfferRecord(
            id: "o-soldout", issuer: "工行", title: "售完即止旧活动", benefit: "立减10",
            category: .directDiscount, deadline: "售完即止", publishedAt: "2026-01-01T00:00:00Z"
        )
        let longTermOld = OfferRecord(
            id: "o-longterm", issuer: "工行", title: "长期旧活动", benefit: "立减10",
            category: .directDiscount, deadline: "长期有效", publishedAt: "2026-01-01T00:00:00Z"
        )
        #expect(OfferVisibility.hasEnded(soldOutOld, now: now))
        #expect(!OfferVisibility.hasEnded(longTermOld, now: now))
    }

    // MARK: - 9. FitEvaluator Supplementary Card Exclusion

    @Test("9: FitEvaluator honors holdingMetadata.isPrimaryCard before falling back to card name for 附属卡 exclusion")
    func testFitEvaluatorSupplementaryCardMetadata() {
        let predicate = FitPredicate(
            clauses: [SingleCardClause(bank: "招商银行", cardType: .credit)],
            exclusions: ["不含附属卡"]
        )

        var suppCard = HoldingRecord(kind: .card, institution: "招商银行", name: "经典白金卡", cardType: .credit)
        suppCard.holdingMetadata.isPrimaryCard = false
        #expect(FitEvaluator.evaluate(predicate: predicate, holdings: [suppCard], catalogInitialized: true) == .ineligible)

        var primaryCard = HoldingRecord(kind: .card, institution: "招商银行", name: "经典白金卡", cardType: .credit)
        primaryCard.holdingMetadata.isPrimaryCard = true
        #expect(FitEvaluator.evaluate(predicate: predicate, holdings: [primaryCard], catalogInitialized: true) == .eligible)

        let unknownCard = HoldingRecord(kind: .card, institution: "招商银行", name: "经典白金卡", cardType: .credit)
        #expect(FitEvaluator.evaluate(predicate: predicate, holdings: [unknownCard], catalogInitialized: true) == .pending)

        let namedPrimaryCard = HoldingRecord(kind: .card, institution: "招商银行", name: "经典白金主卡", cardType: .credit)
        #expect(FitEvaluator.evaluate(predicate: predicate, holdings: [namedPrimaryCard], catalogInitialized: true) == .eligible)
    }
}
