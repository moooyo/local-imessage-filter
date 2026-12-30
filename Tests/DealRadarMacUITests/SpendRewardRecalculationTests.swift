import DealRadarCore
@testable import DealRadarMacUI
import XCTest

@MainActor
final class SpendRewardRecalculationTests: XCTestCase {
    private let today = CivilDate(year: 2026, month: 12, day: 26)
    private let grant = CivilDate(year: 2027, month: 1, day: 3)

    private func setup() throws -> (DatabaseContainer, WalletRepository, WorkspaceStore) {
        let db = try DatabaseContainer(inMemory: true)
        let wallet = WalletRepository(container: db)
        _ = try wallet.saveHolding(.init(id: "card", kind: .card, institution: "兴业银行", name: "测试卡", last4: "1234"))
        let tiers = (1...3).map { n in
            SpendTier(threshold: .init(minorUnits: Int64(n) * 200_000, unit: .cny), reward: "\(n) 点",
                      rewardQuantity: .init(minorUnits: Int64(n) * 100, unit: .points))
        }
        _ = try OfferRepository(container: db).insertOffer(.init(id: "plan", issuer: "兴业银行", title: "测试活动",
            benefit: "积分", category: .taskCampaign, deadline: "2027-03-31",
            planningRules: .init(enrollmentMode: EnrollmentMode.none, tiers: tiers, resetsSpendMonthly: true),
            publishedAt: "2026-12-01T00:00:00Z"))
        _ = try wallet.enableTrackingAndReminders(offerId: "plan", periodKey: "2026-12", subjectHoldingId: "card")
        _ = try wallet.grantEntitlements([.init(id: "pool", family: .allowancePool, issuer: "兴业银行", title: "权益点",
            valueDisplay: "点", linkedHoldingIds: ["card"], linkedOfferId: "plan", rewardMetadata: .init(rollingExpiryRule:
                .init(grantSchedule: .nextMonthOnDay(3), expirySchedule: .daysAfterGrant(60))))])
        return (db, wallet, WorkspaceStore(container: db, fixedReferenceDate: today))
    }

    private func record(_ amount: Int64, on date: CivilDate, in store: WorkspaceStore) throws {
        try store.recordProgress(offerId: "plan", label: "进度", value: .init(minorUnits: amount, unit: .cny), cutoffDate: date)
    }

    private func verify(_ store: WorkspaceStore, _ wallet: WalletRepository, total: Int64?, points: Int64,
                        file: StaticString = #filePath, line: UInt = #line) throws {
        let pool = try XCTUnwrap(wallet.fetchEntitlement(id: "pool"))
        XCTAssertEqual(store.entitlementDetail(entitlementId: "pool", contextHoldingId: "card")?.entitlement.buckets, pool.buckets, file: file, line: line)
        XCTAssertEqual(store.trackedCampaign(offerId: "plan")?.headlineProgress?.value?.minorUnits, total, file: file, line: line)
        XCTAssertEqual(pool.resolvedRollingBatches(asOf: today).pendingTotalMinorUnits, points, file: file, line: line)
        XCTAssertEqual(pool.resolvedRollingBatches(asOf: grant).activeTotalMinorUnits, points, file: file, line: line)
        XCTAssertEqual(pool.logs.filter { $0.deletedAt == nil && $0.kind == .grant }.map(\.deltaMinorUnits),
                       points == 0 ? [] : [points], file: file, line: line)
    }

    func testUndoRestoresPreviousTierThenRemovesLastPendingGrant() throws {
        let (_, wallet, store) = try setup()
        try record(200_000, on: today.addingDays(-1), in: store)
        let first = try XCTUnwrap(store.activeToast?.undoToken)
        try record(600_000, on: today, in: store)
        try verify(store, wallet, total: 600_000, points: 300)
        store.undoActiveToastIfAvailable()
        try verify(store, wallet, total: 200_000, points: 100)
        XCTAssertTrue(store.performUndo(first))
        XCTAssertFalse(store.performUndo(first))
        try verify(store, wallet, total: nil, points: 0)
        XCTAssertNil(try wallet.fetchEntitlement(id: "pool")?.expiresAt)
    }

    func testBackfillAndUndoRecalculateNetOfLaterSpendAndRefund() throws {
        let (_, wallet, store) = try setup()
        func notice(_ id: String, _ action: String, _ amount: Int) -> SourceRecord {
            SourceRecord(id: id, kind: .wxOfficial, streamKey: "wxdb:bank", upstreamId: id, senderId: "兴业银行信用卡",
                         receivedAt: "2026-12-26T07:00:05Z", rawText: "交易时间：12月26日15点00分00秒\n交易类型：\(action)(尾号1234信用卡)\n交易金额：\(amount).00人民币")
        }
        let spend = notice("a", "消费", 6000)
        let refund = notice("b", "消费退款", 2000)
        try CardSpendProgressNoticeParser.syncParticipations(from: [spend, spend, refund], walletRepository: wallet, referenceDate: today)
        store.reload()
        try verify(store, wallet, total: 400_000, points: 200)
        try record(200_000, on: today.addingDays(-1), in: store)
        try verify(store, wallet, total: 600_000, points: 300)
        store.undoActiveToastIfAvailable()
        try verify(store, wallet, total: 400_000, points: 200)
    }

    func testUndoLeavesSeparateGrantAndUsageUntouched() throws {
        let (_, wallet, store) = try setup()
        _ = try wallet.recordRollingBatchGrant(entitlementId: "pool", label: "独立批次", quantity: .init(minorUnits: 200, unit: .points),
            availableFrom: today.addingDays(-15), expiresAt: grant, batchID: "manual", asOf: today)
        store.reload()
        _ = try store.deductSharedPool(entitlementId: "pool", minorUnits: 100)
        let before = try XCTUnwrap(wallet.fetchEntitlement(id: "pool"))
        try record(600_000, on: today, in: store)
        store.undoActiveToastIfAvailable()
        let after = try XCTUnwrap(wallet.fetchEntitlement(id: "pool"))
        XCTAssertEqual(after.buckets, before.buckets)
        XCTAssertEqual(after.logs.filter { $0.deletedAt == nil }, before.logs)
        XCTAssertEqual(after.expiresAt, before.expiresAt)
        XCTAssertEqual(after.resolvedRollingBatches(asOf: today).activeTotalMinorUnits, 100)
    }

    func testFailureToWritePoolRollsBackBothProgressAndUndo() throws {
        let (db, wallet, store) = try setup()
        func rejectGrants() throws {
            try db.writer.write { db in
                try db.execute(sql: "CREATE TRIGGER reject_grant BEFORE UPDATE ON entitlements BEGIN SELECT RAISE(ABORT, 'grant write failed'); END")
            }
        }
        try rejectGrants()
        XCTAssertThrowsError(try record(600_000, on: today, in: store))
        XCTAssertTrue(try XCTUnwrap(wallet.fetchParticipations(offerId: "plan").first).logs.isEmpty)
        try db.writer.write { try $0.execute(sql: "DROP TRIGGER reject_grant") }
        try record(600_000, on: today, in: store)
        let token = try XCTUnwrap(store.activeToast?.undoToken)
        try rejectGrants()
        XCTAssertFalse(store.performUndo(token))
        store.reload()
        try verify(store, wallet, total: 600_000, points: 300)
    }
}
