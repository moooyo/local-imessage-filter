import DealRadarCore
@testable import DealRadarMacUI
import XCTest

@MainActor
final class TrackingSlotDetailTests: XCTestCase {
    func testIndependentSignupStatesAndExactNavigation() throws {
        let store = try makeMultiSlotTrackingStore()
        let row = try XCTUnwrap(store.trackedCampaign(offerId: "weekly-signup"))
        let current = store.trackingSlots(for: row, periodKey: nil, focus: nil)
        XCTAssertEqual(current.map(\.id.slotKey), ["2026-12-18@12:00", "2026-12-25@12:00"])
        let first = try XCTUnwrap(current.first?.id)
        let second = try XCTUnwrap(current.last?.id)
        XCTAssertNotEqual(first, second)
        XCTAssertTrue(current.allSatisfy { $0.canSkip && !$0.canRestore })

        let calendarSlot = try XCTUnwrap(store.calendarEvents(year: 2026, month: 12).first {
            $0.identity == .trackedOccurrence(second)
        })
        guard case .trackedOccurrence(let focus) = calendarSlot.identity else {
            return XCTFail("Expected the specific second occurrence")
        }
        store.openTrackedOffer(id: row.id, fromTitle: "待办汇总", occurrence: focus)
        XCTAssertEqual(store.trackingPeriodKey, "2026-12")
        store.openOffer(id: row.id, fromTitle: "跟踪")
        store.navigateBack()
        XCTAssertEqual(store.trackingOccurrence, second)

        _ = try store.confirmOpenOccurrence(identity: first)
        try store.skipOccurrence(identity: second)
        let changed = store.trackingSlots(for: row, periodKey: nil, focus: second)
        XCTAssertEqual(changed.map(\.state), [.enrolled, .skipped])
        XCTAssertFalse(changed[0].canSkip)
        XCTAssertTrue(changed[1].canRestore)

        try store.restoreSkippedOccurrence(identity: second)
        XCTAssertEqual(store.trackingSlots(for: row, periodKey: nil, focus: second).map(\.state), [.enrolled, .pending])
        XCTAssertThrowsError(try store.restoreSkippedOccurrence(identity: first))
        store.selectTrackingDetail(row.id)
        XCTAssertNil(store.trackingOccurrence)
    }

    func testEarlierUnrecordedSignupOnlyAppearsWhenFocusedAndCannotBeChanged() throws {
        let store = try makeMultiSlotTrackingStore()
        let row = try XCTUnwrap(store.trackedCampaign(offerId: "weekly-signup"))
        let earlier = OccurrenceIdentity(participationID: row.currentParticipation.id, offerID: row.id,
                                         periodKey: "2026-12", kind: .enrollmentWindow, slotKey: "2026-12-17")
        let focused = store.trackingSlots(for: row, periodKey: "2026-12", focus: earlier)
        let expired = try XCTUnwrap(focused.first { $0.id == earlier })
        XCTAssertEqual(expired.state, .expired)
        XCTAssertFalse(expired.canSkip)
        XCTAssertFalse(expired.canRestore)
    }
}

@MainActor
func makeMultiSlotTrackingStore() throws -> WorkspaceStore {
    let db = try DatabaseContainer(inMemory: true)
    let offer = try OfferRepository(container: db).insertOffer(OfferRecord(
        id: "weekly-signup", issuer: "交通银行", title: "超市周末返现", benefit: "满 ¥200 返 ¥20",
        category: .timedDrop, cadence: "每周 1 次", deadline: "2026-12-31", fitOverride: .eligible,
        planningRules: OfferPlanningRules(enrollmentMode: .manual, enrollmentDeadline: "2026-12-17",
                                         additionalEnrollmentDeadlines: ["2026-12-18T12:00:00+08:00", "2026-12-25T12:00:00+08:00"],
                                         periodQuota: PeriodQuota(count: 1, period: .weekly)),
        publishedAt: "2026-12-16T00:00:00Z"
    ))
    try WalletRepository(container: db).enableTrackingAndReminders(offerId: offer.id, periodKey: "2026-12",
        now: "2026-12-16T00:00:00Z")
    return WorkspaceStore(container: db, fixedReferenceDate: CivilDate(year: 2026, month: 12, day: 18))
}
