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

        let listDB = try DatabaseContainer(inMemory: true)
        let listOffers = OfferRepository(container: listDB)
        let listWallet = WalletRepository(container: listDB)
        let titles = ["最红星期五 · 超市返现", "月度出行达标礼", "冬日咖啡礼"]
        let ids = ["snapshot-tracking-market", "snapshot-tracking-travel", "snapshot-tracking-coffee"]
        for (index, id) in ids.enumerated() {
            var sample = offer
            sample.id = id
            sample.title = titles[index]
            let time = "2026-12-18T02:00:0\(3 - index)Z"
            _ = try listOffers.insertOffer(sample)
            try listWallet.enableTrackingAndReminders(offerId: id, periodKey: "2026-12", now: time)
            if index == 2 {
                try listWallet.confirmEnrollment(offerId: id, periodKey: "2026-12", now: time)
            }
            if index == 1 {
                let participation = try listWallet.confirmEnrollment(offerId: id, periodKey: "2026-12", now: time)
                try listWallet.recordManualProgress(
                    ProgressSnapshot(label: "手动记录 · 已完成 2 / 5 笔", value: ScaledQuantity(minorUnits: 200, unit: .count),
                                     cutoffDate: fixtures.day, origin: .manualMac, createdAt: time),
                    basedOn: participation, now: time
                )
            }
        }
        _ = try listWallet.grantEntitlements([
            EntitlementRecord(id: "snapshot-tracking-coffee-right", family: .recurringClaimRight,
                              issuer: "招商银行", title: "咖啡券领取资格", valueDisplay: "¥25 咖啡券",
                              linkedOfferId: ids[2], periodKey: "2026-12", state: .claimable,
                              createdAt: fixtures.timestamp)
        ], now: fixtures.timestamp)
        let catalog = WorkspaceDisplayCatalog(priorPeriodNotes: [ids[1]: PriorPeriodInlineNote(
            periodKey: "2026-11", label: "上期（11 月期）· 2 次接送机资格",
            statusText: "待发放 · 预计 12/20 到账（最晚 12/25）"
        )])
        func trackingList(selected: String) -> some View {
            let workspace = WorkspaceStore(container: listDB, fixedReferenceDate: fixtures.day, catalog: catalog,
                                           initialSelection: (nil, selected, nil))
            workspace.openSpace(.tracking)
            let rows = workspace.filteredTrackedCampaigns()
            XCTAssertEqual(rows.map(\.id), ids)
            XCTAssertEqual(rows.map { row in
                row.listStatus(fitStatus: workspace.offerDetail(offerId: row.id)?.fitStatus,
                               currentAwards: workspace.linkedEntitlements(offerId: row.id, periodKey: row.currentParticipation.periodKey))
            }, ["未报名 · 2026-12-24", "待完成 · 已完成 2 / 5 笔", "待领取"])
            return MacRootView(store: workspace, ui: PreviewUIActions()).trackingListColumn
                .background(DRColor.listBackground)
        }

        return [
            Snapshot("tracking-list-select-first", width: 330, height: 410) {
                trackingList(selected: ids[0])
            },
            Snapshot("tracking-list-select-middle", width: 330, height: 410) {
                trackingList(selected: ids[1])
            },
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
