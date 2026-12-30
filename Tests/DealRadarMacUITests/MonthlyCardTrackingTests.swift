import DealRadarCore
@testable import DealRadarMacUI
import XCTest

@MainActor
final class MonthlyCardTrackingTests: XCTestCase {
    private let dec = CivilDate(year: 2026, month: 12, day: 31)
    private let jan = CivilDate(year: 2027, month: 1, day: 1)
    private let feb = CivilDate(year: 2027, month: 2, day: 1)
    private let amount = ScaledQuantity(minorUnits: 200_000, unit: .cny)

    private func seed(_ db: DatabaseContainer, id: String = "plan", cycle: EnrollmentCycle = .monthly,
                      reset: Bool? = true, deadline: String? = "2027-03-31", manual: Bool = false) throws -> ParticipationRecord {
        let wallet = WalletRepository(container: db)
        let card = try wallet.saveHolding(.init(id: id + "-card", kind: .card, institution: "兴业银行",
                                               name: "测试卡", cardType: .credit, last4: "1234"))
        let offer = try OfferRepository(container: db).insertOffer(.init(
            id: id, issuer: card.institution, title: "每月消费", benefit: "每月满 2,000 得 1 点",
            category: .taskCampaign, cadence: "每月", deadline: deadline,
            planningRules: .init(enrollmentMode: manual ? .manual : EnrollmentMode.none, enrollmentCycle: cycle,
                                 tiers: [.init(threshold: amount, reward: "1 点", rewardQuantity: .init(minorUnits: 100, unit: .points))],
                                 autoTrackSpendProgress: !manual, resetsSpendMonthly: reset),
            publishedAt: "2026-12-10T00:00:00Z", isManual: true
        ))
        return try wallet.enableTrackingAndReminders(offerId: offer.id, periodKey: "2026-12", subjectHoldingId: card.id,
                                                      reminderLevel: .normal, now: "2026-12-11T00:00:00Z")
    }

    func testManualProgressCannotLeakAcrossMonthsOrRewritePreviousGrant() throws {
        let db = try DatabaseContainer(inMemory: true)
        let repo = WalletRepository(container: db)
        let prior = try seed(db)
        let pool = EntitlementRecord(family: .allowancePool, issuer: "兴业银行", title: "生活礼", valueDisplay: "点数",
            linkedHoldingIds: ["plan-card"], linkedOfferId: "plan", rewardMetadata: .init(rollingExpiryRule: .init(
                grantSchedule: .nextMonthOnDay(3), expirySchedule: .daysAfterGrant(60), unit: .points)))
        _ = try repo.grantEntitlements([pool])
        let old = WorkspaceStore(container: db, fixedReferenceDate: dec)
        try old.recordProgress(offerId: "plan", label: "十二月", value: amount, cutoffDate: dec)
        let earned = try XCTUnwrap(repo.fetchEntitlement(id: pool.id))
        XCTAssertEqual(earned.resolvedRollingBatches(asOf: jan).pendingTotalMinorUnits, 100)
        let store = WorkspaceStore(container: db, fixedReferenceDate: jan)
        store.reload()
        let row = try XCTUnwrap(store.walletCardTodoSummary(for: "plan-card").monthlyTasks.first)
        XCTAssertEqual(row.currentParticipation.periodKey, "2027-01")
        XCTAssertNil(row.headlineProgress)
        XCTAssertFalse(store.isTaskSpendAchieved(row))
        XCTAssertTrue(store.pendingProjection().progressItems.isEmpty)
        XCTAssertThrowsError(try store.recordProgress(offerId: "plan", label: "错月", value: amount, cutoffDate: dec))
        XCTAssertThrowsError(try store.recordProgress(offerId: "plan", label: "旧窗口", value: amount, cutoffDate: jan,
                                                       editingParticipationID: prior.id))
        XCTAssertEqual(try repo.fetchEntitlement(id: pool.id), earned)
        try store.recordProgress(offerId: "plan", label: "一月", value: amount, cutoffDate: jan)
        let records = try repo.fetchParticipations(offerId: "plan")
        XCTAssertEqual(records.map(\.periodKey), ["2027-01", "2026-12"])
        XCTAssertEqual(records.map { $0.logs.map(\.label) }, [["一月"], ["十二月"]])
        let after = try XCTUnwrap(repo.fetchEntitlement(id: pool.id))
        XCTAssertTrue(after.buckets.contains(try XCTUnwrap(earned.buckets.first)))
        XCTAssertEqual(after.buckets.count, 2)
        XCTAssertEqual(after.resolvedRollingBatches(asOf: jan.addingDays(2)).activeTotalMinorUnits, 100)
    }

    func testSignupAndSpendCyclesAreIndependent() throws {
        let db = try DatabaseContainer(inMemory: true)
        let repo = WalletRepository(container: db)
        let once = try seed(db, id: "once", cycle: .oneTime, manual: true)
        let monthly = try seed(db, id: "monthly", manual: true)
        let old = WorkspaceStore(container: db, fixedReferenceDate: dec)
        for part in [once, monthly] {
            try old.confirmTaskEnrollment(for: XCTUnwrap(old.trackedCampaign(offerId: part.offerId)))
            try old.recordProgress(offerId: part.offerId, label: "上期", value: amount, cutoffDate: dec)
        }
        let next = WorkspaceStore(container: db, fixedReferenceDate: jan)
        for id in ["once", "monthly"] {
            let row = try XCTUnwrap(next.trackedCampaign(offerId: id))
            XCTAssertEqual(row.currentParticipation.periodKey, "2027-01")
            XCTAssertEqual(next.taskNeedsEnrollment(row), id == "monthly")
            XCTAssertTrue(next.taskNeedsSpend(row))
            XCTAssertEqual(row.currentParticipation.reminderLevel, .normal)
            XCTAssertTrue(row.currentParticipation.personalReminders.isEmpty)
            XCTAssertTrue(row.currentParticipation.occurrenceStates.isEmpty)
            XCTAssertTrue(row.currentParticipation.logs.isEmpty)
            XCTAssertFalse(try XCTUnwrap(row.offer.planningRules).isAutoSpendProgressEnabled)
        }
        let febStore = WorkspaceStore(container: db, fixedReferenceDate: feb)
        XCTAssertFalse(febStore.taskNeedsEnrollment(try XCTUnwrap(febStore.trackedCampaign(offerId: "once"))))
        XCTAssertEqual(try repo.fetchParticipations(offerId: "once").count, 3)
    }

    func testExpiredUnconfirmedAndStoppedPlansCannotRenewOrAcceptNextMonthProgress() throws {
        let db = try DatabaseContainer(inMemory: true)
        let repo = WalletRepository(container: db)
        _ = try seed(db, id: "expired", deadline: dec.isoString)
        _ = try seed(db, id: "unconfirmed", reset: nil)
        _ = try seed(db, id: "undated", deadline: nil)
        _ = try seed(db, id: "stopped")
        try repo.stopTracking(offerId: "stopped")
        let store = WorkspaceStore(container: db, fixedReferenceDate: jan)
        for id in ["expired", "unconfirmed", "undated", "stopped"] {
            XCTAssertFalse(store.walletCardTodoSummary(for: id + "-card").hasTodo)
            XCTAssertThrowsError(try store.recordProgress(offerId: id, label: "错月", value: amount, cutoffDate: jan))
            XCTAssertEqual(try repo.fetchParticipations(offerId: id).map(\.periodKey), ["2026-12"])
        }
        XCTAssertTrue(store.filteredTrackedCampaigns().isEmpty)
        XCTAssertEqual(store.trackingPhaseCounts()[.history], 4)
    }

    func testFuturePeriodNeverReplacesCurrentMonthAndExplicitSkipIsRespected() throws {
        let db = try DatabaseContainer(inMemory: true)
        let repo = WalletRepository(container: db)
        let original = try seed(db)
        _ = try repo.enableTrackingAndReminders(offerId: "plan", periodKey: "2027-01", subjectHoldingId: "plan-card")
        _ = try repo.confirmEnrollment(offerId: "plan", periodKey: "2027-01", subjectHoldingId: "plan-card", state: .skipped)
        let old = WorkspaceStore(container: db, fixedReferenceDate: dec)
        XCTAssertEqual(old.trackedCampaign(offerId: "plan")?.currentParticipation.id, original.id)
        let skipped = WorkspaceStore(container: db, fixedReferenceDate: jan)
        XCTAssertTrue(skipped.walletCardTodoSummary(for: "plan-card").monthlyTasks.isEmpty)
        let next = WorkspaceStore(container: db, fixedReferenceDate: feb)
        XCTAssertEqual(next.walletCardTodoSummary(for: "plan-card").monthlyTasks.first?.currentParticipation.periodKey, "2027-02")
    }

    func testUserCanEnableVerifiedMonthsAndOptOutWithoutLosingPastClaims() throws {
        let db = try DatabaseContainer(inMemory: true)
        let repo = WalletRepository(container: db)
        let first = try seed(db, cycle: .oneTime, reset: nil, manual: true)
        _ = try repo.grantEntitlements([.init(family: .recurringClaimRight, issuer: "兴业银行", title: "十二月奖励",
                                             valueDisplay: "1 次", linkedHoldingIds: ["plan-card"], linkedOfferId: "plan",
                                             linkedParticipationId: first.id, periodKey: first.periodKey, state: .claimable)])
        let old = WorkspaceStore(container: db, fixedReferenceDate: dec)
        let row = try XCTUnwrap(old.trackedCampaign(offerId: "plan"))
        try old.setMonthlySpendReset(true, for: row)
        let current = WorkspaceStore(container: db, fixedReferenceDate: jan)
        let next = try XCTUnwrap(current.trackedCampaign(offerId: "plan"))
        XCTAssertEqual(next.currentParticipation.periodKey, "2027-01")
        XCTAssertEqual(next.priorPeriodNote?.label, "十二月奖励")
        XCTAssertFalse(next.phases.contains(.claimable))
        XCTAssertTrue(current.taskNeedsEnrollment(next))
        XCTAssertThrowsError(try current.setMonthlySpendReset(false, for: row))
        try current.setMonthlySpendReset(false, for: next)
        let later = WorkspaceStore(container: db, fixedReferenceDate: feb)
        XCTAssertTrue(later.walletCardTodoSummary(for: "plan-card").monthlyTasks.isEmpty)
        XCTAssertEqual(later.walletCardTodoSummary(for: "plan-card").claimableRows.count, 1)
        XCTAssertEqual(try repo.fetchParticipations(offerId: "plan").count, 2)
    }

    func testFirstBankNoticeCanOpenMonthBeforeUIAndDoesNotCrossDeadline() throws {
        let db = try DatabaseContainer(inMemory: true)
        let repo = WalletRepository(container: db)
        _ = try seed(db, deadline: "2027-01-02")
        func apply(_ day: Int) throws -> Int {
            let d = CivilDate(year: 2027, month: 1, day: day)
            let now = "\(d.isoString)T07:00:02Z"
            let notice = SourceRecord(id: "test-\(day)", kind: .wxOfficial, streamKey: "wxdb:official",
                upstreamId: "test-\(day)", senderId: "兴业银行信用卡", receivedAt: now,
                rawText: "[链接] 交易提醒 — 交易时间：01月0\(day)日15点00分00秒成功交易\n交易类型：消费(尾号1234信用卡)\n交易金额：2000.00人民币\n可用额度：10000.00元\n交易说明：财付通快捷--测试商户")
            return try CardSpendProgressNoticeParser.syncParticipations(from: [notice], walletRepository: repo,
                                                                        referenceDate: d, now: now).count
        }
        XCTAssertEqual(try apply(1), 1)
        XCTAssertEqual(try apply(1), 0)
        XCTAssertEqual(try apply(2), 1)
        XCTAssertEqual(try apply(3), 0)
        let periods = try repo.fetchParticipations(offerId: "plan")
        XCTAssertEqual(periods.map(\.periodKey), ["2027-01", "2026-12"])
        XCTAssertEqual(periods.map { $0.logs.count }, [2, 0])
        XCTAssertTrue(WorkspaceStore(container: db, fixedReferenceDate: jan.addingDays(2)).walletCardTodoSummary(for: "plan-card").monthlyTasks.isEmpty)
    }
}
