import Foundation
import Testing
@testable import DealRadarCore

@Suite("Rolling Expiry Allowance Pools & Spend Auto-Sync")
struct RollingExpiryBatchTests {
    @Test("CITIC 36+1 and CIB Xingqingnian grant and expiry schedules compute exact calendar dates across year boundaries")
    func ruleDateCalculations() {
        let citicRule = RollingExpiryRule(
            grantSchedule: .nextMonthOnDay(1),
            expirySchedule: .nextMonthDay(5),
            monthlyRedemptionCapMinorUnits: 300,
            annualEarnCapMinorUnits: 3600,
            unit: .points
        )
        let decGrant = citicRule.grantDate(forPeriodKey: "2026-12", fallback: CivilDate(year: 2026, month: 12, day: 20))
        #expect(decGrant == CivilDate(year: 2027, month: 1, day: 1))
        #expect(citicRule.expiryDate(fromGrantDate: decGrant) == CivilDate(year: 2027, month: 2, day: 5))

        let novGrant = citicRule.grantDate(forPeriodKey: "2026-11", fallback: CivilDate(year: 2026, month: 11, day: 30))
        #expect(novGrant == CivilDate(year: 2026, month: 12, day: 1))
        #expect(citicRule.expiryDate(fromGrantDate: novGrant) == CivilDate(year: 2027, month: 1, day: 5))

        let cibRule = RollingExpiryRule(
            grantSchedule: .nextMonthOnDay(3),
            expirySchedule: .daysAfterGrant(60),
            unit: .points
        )
        let cibGrant = cibRule.grantDate(forPeriodKey: "2026-12", fallback: CivilDate(year: 2026, month: 12, day: 20))
        #expect(cibGrant == CivilDate(year: 2027, month: 1, day: 3))
        let lastDay = cibRule.expiryDate(fromGrantDate: cibGrant)
        #expect(lastDay == CivilDate(year: 2027, month: 3, day: 3))
        #expect(cibRule.expiryDate(fromGrantDate: .init(year: 2028, month: 1, day: 3)) == CivilDate(year: 2028, month: 3, day: 2))
        let singleDay = RollingExpiryRule(grantSchedule: .immediate, expirySchedule: .daysAfterGrant(1))
        #expect(singleDay.expiryDate(fromGrantDate: cibGrant) == cibGrant)

        var pool = EntitlementRecord(family: .allowancePool, issuer: "兴业银行", title: "权益点", valueDisplay: "1 点",
                                     rewardMetadata: .init(rollingExpiryRule: cibRule))
        pool.buckets = [.init(label: "December", quantity: .init(minorUnits: 100, unit: .points), availableFrom: cibGrant,
                              expiresAt: lastDay, kind: .redeemableExpiry, batchID: "dec")]
        #expect(pool.resolvedRollingBatches(asOf: cibGrant).activeTotalMinorUnits == 100)
        #expect(pool.resolvedRollingBatches(asOf: lastDay).activeTotalMinorUnits == 100)
        #expect(pool.resolvedRollingBatches(asOf: lastDay.addingDays(1)).activeTotalMinorUnits == 0)
        let zone = ISO8601Timestamp.shanghaiTimeZone
        let reminders = CalendarPlanner.planReminders(offers: [], participations: [], entitlements: [pool],
            now: lastDay.addingDays(-8).date(in: zone.identifier)!, localTimeZone: zone)
        #expect(reminders.map { CalendarPlanner.civilDate(of: $0.fireDate, in: zone) }.sorted() == [lastDay.addingDays(-7), lastDay.addingDays(-1)])
    }

    @Test("Deterministic FIFO replay deducts earliest expiring batch, restores on undo, and rolls off expired points")
    func fifoDeductionUndoAndRollOff() throws {
        let db = try DatabaseContainer(inMemory: true)
        let repo = WalletRepository(container: db)

        let rule = RollingExpiryRule(
            grantSchedule: .nextMonthOnDay(1),
            expirySchedule: .nextMonthDay(5),
            monthlyRedemptionCapMinorUnits: 300,
            annualEarnCapMinorUnits: 3600,
            unit: .points
        )
        var ent = EntitlementRecord(
            id: "ent-citic-36plus1-test",
            family: .allowancePool,
            issuer: "中信银行",
            title: "36+1 新生活",
            valueDisplay: "3点/月",
            state: .available
        )
        ent.rewardMetadata = RewardMetadata(
            allowanceEligibility: .limitedToLinkedHoldings,
            rollingExpiryRule: rule
        )
        _ = try repo.grantEntitlements([ent])

        _ = try repo.recordRollingBatchGrant(
            entitlementId: ent.id,
            label: "11月达标",
            quantity: ScaledQuantity(minorUnits: 300, unit: .points),
            availableFrom: CivilDate(year: 2026, month: 12, day: 1),
            expiresAt: CivilDate(year: 2027, month: 1, day: 5),
            batchID: "spend:citic:2026-11",
            asOf: CivilDate(year: 2027, month: 1, day: 2),
            now: "2026-12-01T01:00:00Z"
        )
        _ = try repo.recordRollingBatchGrant(
            entitlementId: ent.id,
            label: "12月达标",
            quantity: ScaledQuantity(minorUnits: 300, unit: .points),
            availableFrom: CivilDate(year: 2027, month: 1, day: 1),
            expiresAt: CivilDate(year: 2027, month: 2, day: 5),
            batchID: "spend:citic:2026-12",
            asOf: CivilDate(year: 2027, month: 1, day: 2),
            now: "2027-01-01T01:00:00Z"
        )

        // On 2026-12-20, Dec batch is still pending; active balance is 3 pts expiring 2027-01-05.
        let fetched = try repo.fetchEntitlement(id: ent.id)
        let beforeJan = try #require(fetched)
        let dec20 = CivilDate(year: 2026, month: 12, day: 20)
        #expect(beforeJan.effectivePoolBalance(asOf: dec20)?.minorUnits == 300)
        #expect(beforeJan.resolvedRollingBatches(asOf: dec20).pending.count == 1)

        // On 2027-01-02, both batches are active (6 pts total); spending 2 pts consumes from 2027-01-05 first.
        let useLog = EntitlementLogEntry(
            id: "use-hema-2pts",
            kind: .use,
            deltaMinorUnits: -200,
            unit: .points,
            effectiveAt: "2027-01-02T10:00:00Z",
            origin: .manualMac,
            createdAt: "2027-01-02T10:00:00Z"
        )
        let afterUse = try repo.recordEntitlementUse(entitlementId: ent.id, entry: useLog, now: "2027-01-02T10:00:00Z")
        let jan2 = CivilDate(year: 2027, month: 1, day: 2)
        #expect(afterUse.effectivePoolBalance(asOf: jan2)?.minorUnits == 400)
        let earliest = try #require(afterUse.earliestRollingExpiryBatch(asOf: jan2))
        #expect(earliest.quantity.minorUnits == 100)
        #expect(earliest.date == CivilDate(year: 2027, month: 1, day: 5))
        #expect(earliest.daysRemaining == 3)

        // On 2027-01-06, the remaining 1 pt rolls off automatically; active balance becomes 3 pts expiring 2027-02-05.
        let jan6 = CivilDate(year: 2027, month: 1, day: 6)
        #expect(afterUse.effectivePoolBalance(asOf: jan6)?.minorUnits == 300)
        let nextEarliest = try #require(afterUse.earliestRollingExpiryBatch(asOf: jan6))
        #expect(nextEarliest.quantity.minorUnits == 300)
        #expect(nextEarliest.date == CivilDate(year: 2027, month: 2, day: 5))
        #expect(afterUse.resolvedRollingBatches(asOf: jan6).expired.first?.quantity.minorUnits == 100)

        // Undo restores the 2 pts back to the 2027-01-05 batch.
        let afterUndo = try repo.softDeleteEntitlementLog(entitlementId: ent.id, logId: useLog.id, now: "2027-01-02T10:05:00Z")
        #expect(afterUndo.effectivePoolBalance(asOf: jan2)?.minorUnits == 600)
        #expect(afterUndo.earliestRollingExpiryBatch(asOf: jan2)?.quantity.minorUnits == 300)
    }

    @Test("SpendTier earnedRewardQuantity and idempotent syncSpendEarnedRollingBatch upgrade cleanly and enforce annual cap")
    func spendAutoSyncIdempotencyAndCap() throws {
        let planning = OfferPlanningRules(
            enrollmentCycle: .monthly,
            tiers: [
                SpendTier(
                    threshold: ScaledQuantity(minorUnits: 200_000, unit: .cny),
                    reward: "36+1 权益 1 点",
                    highestOnly: true,
                    rewardQuantity: ScaledQuantity(minorUnits: 100, unit: .points)
                ),
                SpendTier(
                    threshold: ScaledQuantity(minorUnits: 400_000, unit: .cny),
                    reward: "36+1 权益 2 点",
                    highestOnly: true,
                    rewardQuantity: ScaledQuantity(minorUnits: 200, unit: .points)
                ),
                SpendTier(
                    threshold: ScaledQuantity(minorUnits: 600_000, unit: .cny),
                    reward: "36+1 权益拿满 3 点",
                    highestOnly: true,
                    rewardQuantity: ScaledQuantity(minorUnits: 300, unit: .points)
                ),
                SpendTier(
                    threshold: ScaledQuantity(minorUnits: 800_000, unit: .cny),
                    reward: "首年年费刷免达标",
                    highestOnly: true
                ),
            ]
        )

        #expect(planning.earnedRewardQuantity(for: ScaledQuantity(minorUnits: 150_000, unit: .cny)) == nil)
        #expect(planning.earnedRewardQuantity(for: ScaledQuantity(minorUnits: 250_000, unit: .cny))?.minorUnits == 100)
        #expect(planning.earnedRewardQuantity(for: ScaledQuantity(minorUnits: 620_000, unit: .cny))?.minorUnits == 300)
        #expect(planning.earnedRewardQuantity(for: ScaledQuantity(minorUnits: 850_000, unit: .cny))?.minorUnits == 300)

        let db = try DatabaseContainer(inMemory: true)
        let repo = WalletRepository(container: db)
        let rule = RollingExpiryRule(
            grantSchedule: .nextMonthOnDay(1),
            expirySchedule: .nextMonthDay(5),
            annualEarnCapMinorUnits: 500, // 5 pts test cap
            unit: .points
        )
        var ent = EntitlementRecord(
            id: "ent-cap-test",
            family: .allowancePool,
            issuer: "中信银行",
            title: "36+1 新生活",
            valueDisplay: "3点/月",
            linkedOfferId: "offer-36plus1",
            state: .available
        )
        ent.rewardMetadata = RewardMetadata(rollingExpiryRule: rule)
        _ = try repo.grantEntitlements([ent])

        let dec20 = CivilDate(year: 2026, month: 12, day: 20)
        // First month sync: 3 pts for 2026-11
        let nov = try repo.syncSpendEarnedRollingBatch(
            entitlementId: ent.id,
            batchID: "spend:offer-36plus1:2026-11",
            label: "11月达标",
            earnedQuantity: ScaledQuantity(minorUnits: 300, unit: .points),
            availableFrom: CivilDate(year: 2026, month: 12, day: 1),
            expiresAt: CivilDate(year: 2027, month: 1, day: 5),
            periodYear: 2026,
            asOf: dec20
        )
        #expect(nov.appliedQuantity?.minorUnits == 300)

        // Second month sync in same year (2026-12): starts at 1 pt, upgrades to 3 pts -> capped at remaining 2 pts (5 - 3 = 2)
        let decLow = try repo.syncSpendEarnedRollingBatch(
            entitlementId: ent.id,
            batchID: "spend:offer-36plus1:2026-12",
            label: "12月达标",
            earnedQuantity: ScaledQuantity(minorUnits: 100, unit: .points),
            availableFrom: CivilDate(year: 2027, month: 1, day: 1),
            expiresAt: CivilDate(year: 2027, month: 2, day: 5),
            periodYear: 2026,
            asOf: dec20
        )
        #expect(decLow.appliedQuantity?.minorUnits == 100)

        let decHigh = try repo.syncSpendEarnedRollingBatch(
            entitlementId: ent.id,
            batchID: "spend:offer-36plus1:2026-12",
            label: "12月达标",
            earnedQuantity: ScaledQuantity(minorUnits: 300, unit: .points),
            availableFrom: CivilDate(year: 2027, month: 1, day: 1),
            expiresAt: CivilDate(year: 2027, month: 2, day: 5),
            periodYear: 2026,
            asOf: dec20
        )
        #expect(decHigh.appliedQuantity?.minorUnits == 200)
        #expect(decHigh.record.buckets.count == 2)
    }

    @Test("CalendarPlanner projects distinct rolling batch expiry events into Pending Actions and Reminders")
    func calendarPendingAndReminderProjection() {
        var ent = EntitlementRecord(
            id: "ent-rolling-alert",
            family: .allowancePool,
            issuer: "中信银行",
            title: "36+1 新生活",
            valueDisplay: "3点/月",
            buckets: [
                EntitlementBucket(
                    label: "11月达标",
                    quantity: ScaledQuantity(minorUnits: 200, unit: .points),
                    availableFrom: CivilDate(year: 2026, month: 12, day: 1),
                    expiresAt: CivilDate(year: 2027, month: 1, day: 5),
                    kind: .redeemableExpiry,
                    batchID: "spend:citic:2026-11"
                ),
                EntitlementBucket(
                    label: "12月达标",
                    quantity: ScaledQuantity(minorUnits: 300, unit: .points),
                    availableFrom: CivilDate(year: 2027, month: 1, day: 1),
                    expiresAt: CivilDate(year: 2027, month: 2, day: 5),
                    kind: .redeemableExpiry,
                    batchID: "spend:citic:2026-12"
                ),
            ],
            state: .available
        )
        ent.rewardMetadata = RewardMetadata(
            rollingExpiryRule: RollingExpiryRule(
                grantSchedule: .nextMonthOnDay(1),
                expirySchedule: .nextMonthDay(5),
                unit: .points
            )
        )

        // On 2027-01-01 (4 days before Jan 5), the 2-point batch enters Pending Actions with point count in title.
        let jan1 = CivilDate(year: 2027, month: 1, day: 1).date(in: "Asia/Shanghai", hour: 9, minute: 0)!
        let pending = PendingActionPlanner.plan(
            offers: [],
            participations: [],
            entitlements: [ent],
            sourcesWithPendingFacts: [],
            holdings: [],
            now: jan1,
            localTimeZone: ISO8601Timestamp.shanghaiTimeZone
        )
        #expect(pending.badgeCount == 1)
        #expect(pending.items.first?.identity == .rollingBatchExpiry(entitlementID: ent.id, expiresAt: CivilDate(year: 2027, month: 1, day: 5)))
        #expect(pending.items.first?.title.contains("2点") == true)

        // Reminders scheduled over 45 days include both Jan 5 (1d lead) and Feb 5 (7d + 1d leads).
        let reminders = CalendarPlanner.planReminders(
            offers: [],
            participations: [],
            entitlements: [ent],
            holdings: [],
            now: jan1,
            horizonDays: 45,
            localTimeZone: ISO8601Timestamp.shanghaiTimeZone
        )
        let identities = Set(reminders.map(\.eventIdentity))
        #expect(identities.contains(.rollingBatchExpiry(entitlementID: ent.id, expiresAt: CivilDate(year: 2027, month: 1, day: 5))))
        #expect(identities.contains(.rollingBatchExpiry(entitlementID: ent.id, expiresAt: CivilDate(year: 2027, month: 2, day: 5))))
    }

    private func cappedPool(cap: Int64? = 300) throws -> (WalletRepository, String) {
        let repo = WalletRepository(container: try DatabaseContainer(inMemory: true))
        let rule = RollingExpiryRule(grantSchedule: .nextMonthOnDay(1), expirySchedule: .nextMonthDay(5),
                                     monthlyRedemptionCapMinorUnits: cap, unit: .points)
        let buckets = ["2026-12-01", "2027-01-01", "2027-02-01"].map { date in
            let start = CivilDate(isoString: date)!
            return EntitlementBucket(label: date, quantity: .init(minorUnits: 300, unit: .points),
                                     availableFrom: start, expiresAt: rule.expiryDate(fromGrantDate: start), batchID: date)
        }
        let pool = EntitlementRecord(family: .allowancePool, issuer: "示例银行", title: "每月权益",
                                     valueDisplay: "每月 3 点", buckets: buckets, rewardMetadata: .init(rollingExpiryRule: rule))
        _ = try repo.grantEntitlements([pool])
        return (repo, pool.id)
    }

    private func usage(_ amount: Int64, at time: String = "2027-01-02T10:00:00Z") -> EntitlementLogEntry {
        .init(kind: .use, deltaMinorUnits: -amount, unit: .points, effectiveAt: time,
              origin: .manualMac, createdAt: "2027-02-04T10:00:00Z")
    }

    @Test("Overlapping grants share one monthly limit, including fractional use and undo")
    func monthlyCapAcrossBatches() throws {
        let (repo, id) = try cappedPool()
        let day = CivilDate(year: 2027, month: 1, day: 2)
        #expect(throws: MonthlyRedemptionCapError.self) {
            try repo.recordEntitlementUse(entitlementId: id, entry: usage(400))
        }
        let first = usage(200)
        _ = try repo.recordEntitlementUse(entitlementId: id, entry: first)
        _ = try repo.recordEntitlementUse(entitlementId: id, entry: usage(50))
        do {
            _ = try repo.recordEntitlementUse(entitlementId: id, entry: usage(100))
            Issue.record("Only half a point remains this month")
        } catch let error as MonthlyRedemptionCapError {
            #expect(error.used.minorUnits == 250)
            #expect(error.remaining.minorUnits == 50)
            #expect(error.localizedDescription.contains("0.5点"))
        }
        _ = try repo.recordEntitlementUse(entitlementId: id, entry: usage(50))
        let replay = try repo.recordEntitlementUse(entitlementId: id, entry: first)
        #expect(replay.effectivePoolBalance(asOf: day)?.minorUnits == 300)
        #expect(throws: MonthlyRedemptionCapError.self) {
            try repo.recordEntitlementUse(entitlementId: id, entry: usage(100))
        }
        _ = try repo.softDeleteEntitlementLog(entitlementId: id, logId: first.id)
        _ = try repo.recordEntitlementUse(entitlementId: id, entry: first)
        let afterUndo = try repo.recordEntitlementUse(entitlementId: id, entry: usage(200))
        #expect(afterUndo.effectivePoolBalance(asOf: day)?.minorUnits == 300)
    }

    @Test("Backdated redemptions use the Shanghai month, not the recording date or UTC month")
    func monthlyCapShanghaiBoundaries() throws {
        let (repo, id) = try cappedPool()
        _ = try repo.recordEntitlementUse(entitlementId: id, entry: usage(100, at: "2026-12-31T15:59:59Z"))
        _ = try repo.recordEntitlementUse(entitlementId: id, entry: usage(300, at: "2026-12-31T16:00:00Z"))
        #expect(throws: MonthlyRedemptionCapError.self) {
            try repo.recordEntitlementUse(entitlementId: id, entry: usage(100))
        }
        _ = try repo.recordEntitlementUse(entitlementId: id, entry: usage(300, at: "2027-01-31T16:00:00Z"))
    }

    @Test("No monthly cap leaves the entire active balance usable", arguments: [nil, Int64(0)])
    func uncappedPools(cap: Int64?) throws {
        let (repo, id) = try cappedPool(cap: cap)
        let used = try repo.recordEntitlementUse(entitlementId: id, entry: usage(600))
        #expect(used.effectivePoolBalance(asOf: CivilDate(year: 2027, month: 1, day: 2))?.minorUnits == 0)
    }
}
