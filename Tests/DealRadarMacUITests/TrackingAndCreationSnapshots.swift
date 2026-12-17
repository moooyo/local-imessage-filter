import DealRadarCore
@testable import DealRadarMacUI
import Foundation
import SwiftUI
import XCTest

extension OffscreenSnapshotTests {
    func makeTrackingAndCreationSnapshots(_ fixtures: WorkspaceSnapshotFixtures) throws -> [Snapshot] {
        let store = fixtures.store
        let offer = fixtures.offer
        let tracked = try XCTUnwrap(store.trackedCampaign(offerId: offer.id))
        XCTAssertTrue(tracked.currentParticipation.trackingEnabled)
        XCTAssertNotNil(tracked.headlineProgress)

        let calendarStore = fixtures.makeStore()
        let enrollment = try XCTUnwrap(calendarStore.calendarEvents().first { event in
            guard case .trackedOccurrence(let occurrence) = event.identity else { return false }
            return occurrence.offerID == offer.id && occurrence.kind == .enrollmentWindow
        })
        calendarStore.selectedCalendarDay = enrollment.localDate
        calendarStore.trackingDisplayMode = .calendar
        let date = try XCTUnwrap(ISO8601Timestamp.date(from: fixtures.timestamp))
        let reminderDate = date.addingTimeInterval(7200)

        let trackedIDs = Set(store.trackedCampaigns(filter: .all).map(\.id))
        XCTAssertTrue(store.activeOffers.contains { !trackedIDs.contains($0.id) })

        let multiSlotStore = try makeMultiSlotTrackingStore()
        let multiSlotRow = try XCTUnwrap(multiSlotStore.trackedCampaign(offerId: "weekly-signup"))
        let laterSlot = try XCTUnwrap(multiSlotStore.trackingSlots(for: multiSlotRow, periodKey: nil, focus: nil).last)
        try multiSlotStore.skipOccurrence(identity: laterSlot.id)

        return [
            Snapshot("tracking-detail-multiple-slots", width: 610, height: 500) {
                TrackingDetailView(store: multiSlotStore, offerId: multiSlotRow.id,
                                   focusedPeriodKey: laterSlot.id.periodKey, focusedOccurrence: laterSlot.id)
            },
            Snapshot("tracking-detail", width: 610, height: 560) {
                TrackingDetailView(store: store, offerId: offer.id, focusedPeriodKey: tracked.currentParticipation.periodKey)
            },
            Snapshot("tracking-calendar-agenda", width: 550, height: 570) {
                VStack(spacing: 0) {
                    TrackingHeaderControlsView(store: calendarStore)
                    TrackingCalendarView(store: calendarStore)
                }
                .background(DRColor.listBackground)
            },
            Snapshot("tracking-progress-sheet", width: 410, height: 280) {
                ManualProgressEditorSheet(store: store, offerId: offer.id, offerTitle: offer.title, cutoffDate: date)
            },
            Snapshot("tracking-reminder-sheet", width: 450, height: 400) {
                TrackingReminderSheet(store: store, offerId: offer.id, personalFireDate: reminderDate, showsPersonalPicker: true)
            },
            Snapshot("manual-create-tracking-existing", width: 450, height: 470) {
                ManualCreateSheetView(store: store, kind: .tracking, tracksExistingOffer: true)
            },
            Snapshot("manual-create-entitlement-pool", width: 450, height: 500) {
                ManualCreateSheetView(store: store, kind: .entitlement, tracksExistingOffer: false, entitlementFamily: .allowancePool)
            },
            Snapshot("manual-create-entitlement-miles", width: 450, height: 500) {
                ManualCreateSheetView(store: store, kind: .entitlement, tracksExistingOffer: false, entitlementFamily: .pointsMilesAccount)
            },
            Snapshot("manual-create-entitlement-claim", width: 450, height: 500) {
                ManualCreateSheetView(store: store, kind: .entitlement, tracksExistingOffer: false, entitlementFamily: .recurringClaimRight)
            },
        ] + ManualCreateKind.allCases.map { kind in
            Snapshot("manual-create-\(kind.rawValue)", width: 450, height: 500) {
                ManualCreateSheetView(store: store, kind: kind)
            }
        }
    }
}
