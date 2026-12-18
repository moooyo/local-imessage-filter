import DealRadarCore
@testable import DealRadarMacUI
import Foundation
import SwiftUI
import XCTest

@MainActor
struct WorkspaceSnapshotFixtures {
    let timestamp = "2026-12-18T02:00:00Z"
    let day = CivilDate(year: 2026, month: 12, day: 18)
    let posterURL = URL(filePath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: "docs/design/assets/poster.png")
    let container: DatabaseContainer
    let offer: OfferRecord
    let store: WorkspaceStore
    let detail: OfferDetailProjection

    init() throws {
        let db = try DatabaseContainer(inMemory: true)
        container = db
        let offers = OfferRepository(container: db)
        let wallet = WalletRepository(container: db)
        let campaign = try offers.insertOffer(OfferRecord(
            id: "snapshot-workspace-offer", issuer: "招商银行", title: "周末餐饮消费奖励",
            benefit: "单笔满 ¥100 减 ¥20", category: .taskCampaign, audience: .all,
            deadline: "2026-12-24", path: "掌上生活 App 报名",
            planningRules: OfferPlanningRules(enrollmentMode: .manual, enrollmentCycle: .monthly,
                                              enrollmentDeadline: "2026-12-20",
                                              periodQuota: PeriodQuota(count: 2, period: .monthly)),
            entries: [OfferEntry(label: "打开报名页", kind: .url, value: "https://example.invalid/enroll", purpose: .enrollment)],
            evidence: [OfferEvidence(sourceId: "snapshot-official", kind: .official,
                                     note: "12 月周末单笔满 100 元立减 20 元，每月限 2 次。", observedAt: timestamp)],
            isFavorite: true, publishedAt: timestamp, createdAt: timestamp
        ))
        offer = campaign
        _ = try offers.insertOffer(OfferRecord(
            id: "snapshot-workspace-second-offer", issuer: "微信支付", title: "冬日商超加赠",
            benefit: "满 ¥60 减 ¥10", category: .directDiscount, audience: .all,
            path: "微信支付活动页", publishedAt: "2026-12-17T02:00:00Z", createdAt: timestamp
        ))
        _ = try offers.insertOffer(OfferRecord(
            id: "snapshot-workspace-third-offer", issuer: "支付宝", title: "出行周末奖励",
            benefit: "乘车返积分", category: .pointsBonus, audience: .all,
            publishedAt: "2026-12-17T01:00:00Z", createdAt: timestamp
        ))
        let participation = try wallet.enableTrackingAndReminders(
            offerId: campaign.id, periodKey: "2026-12", reminderLevel: .normal, now: timestamp
        )
        try wallet.recordManualProgress(
            ProgressSnapshot(label: "已累计消费 ¥80", value: ScaledQuantity(minorUnits: 8_000, unit: .cny),
                             cutoffDate: day, origin: .manualMac, createdAt: timestamp),
            basedOn: participation, now: timestamp
        )
        let card = try wallet.saveHolding(HoldingRecord(
            id: "snapshot-workspace-card", kind: .card, institution: "招商银行", name: "经典白金卡",
            network: .unionpay, cardType: .credit, last4: "1234", createdAt: timestamp, updatedAt: timestamp
        ), now: timestamp)
        try wallet.saveHolding(HoldingRecord(
            id: "snapshot-workspace-airline", kind: .membership, institution: "中国国航", name: "凤凰知音",
            createdAt: timestamp, updatedAt: timestamp
        ), now: timestamp)
        try wallet.updateUserProfile(catalogInitialized: true, now: timestamp)
        _ = try wallet.grantEntitlements([
            EntitlementRecord(id: "snapshot-workspace-voucher", family: .voucherInstance,
                              issuer: "招商银行", title: "餐饮立减券", valueDisplay: "¥20", credentialCode: "DEMO-1234",
                              linkedHoldingIds: [card.id], expiresAt: "2026-12-22", createdAt: timestamp),
            EntitlementRecord(id: "snapshot-workspace-pool", family: .allowancePool,
                              issuer: "招商银行", title: "机场贵宾厅", valueDisplay: "6 点", linkedHoldingIds: [card.id],
                              logs: [EntitlementLogEntry(kind: .balanceCheckpoint, deltaMinorUnits: 600, unit: .points,
                                                         effectiveAt: timestamp, origin: .official, createdAt: timestamp)],
                              createdAt: timestamp)
        ], now: timestamp)
        let workspace = Self.makeStore(db, day: day, offerId: campaign.id)
        store = workspace
        detail = try XCTUnwrap(workspace.offerDetail(offerId: campaign.id))
    }

    func makeStore() -> WorkspaceStore {
        Self.makeStore(container, day: day, offerId: offer.id)
    }

    private static func makeStore(_ db: DatabaseContainer, day: CivilDate, offerId: String) -> WorkspaceStore {
        WorkspaceStore(container: db, fixedReferenceDate: day,
                       initialSelection: (offerId, offerId, "snapshot-workspace-card::snapshot-workspace-voucher"))
    }
}

extension OffscreenSnapshotTests {
    func makeWorkspaceSnapshots() throws -> [Snapshot] {
        let fixtures = try WorkspaceSnapshotFixtures()
        let emptyDB = try DatabaseContainer(inMemory: true)
        func emptyWorkspace() -> WorkspaceStore { WorkspaceStore(container: emptyDB, fixedReferenceDate: fixtures.day) }
        let emptyStore = emptyWorkspace()
        let root = MacRootView(store: fixtures.store, ui: PreviewUIActions())
        let narrowDiscovery = WorkspaceStore(
            container: fixtures.container, fixedReferenceDate: fixtures.day,
            catalog: WorkspaceDisplayCatalog(offerMeta: [fixtures.offer.id: OfferDisplayMeta(
                conditionSummary: "周末 · 上海指定连锁门店 · 经典白金主卡 · 每人每期最多两次",
                deadlineDisplay: "2026-12-24", periodKey: "2026-12", periodDisplay: "12 月",
                matchedHoldingsSummary: "经典白金卡", eligibilityExplanation: "请核对参与门店。"
            )]),
            initialSelection: (fixtures.offer.id, nil, nil)
        )
        let pendingUI = PreviewUIActions()
        pendingUI.toolbarPanel = .pending
        let addUI = PreviewUIActions()
        addUI.toolbarPanel = .add
        let trackingStore = fixtures.makeStore()
        trackingStore.openSpace(.tracking)
        let trackingRoot = MacRootView(store: trackingStore, ui: PreviewUIActions())
        let walletStore = fixtures.makeStore()
        walletStore.openSpace(.wallet)
        let expiryStore = fixtures.makeStore()
        expiryStore.openSpace(.wallet)
        expiryStore.walletDisplayMode = .byExpiry
        let airlineStore = fixtures.makeStore()
        airlineStore.openInstitution("airchina")
        let airlineRoot = MacRootView(store: airlineStore, ui: PreviewUIActions())
        let search = fixtures.makeStore()
        search.globalSearchQuery = "招商银行"
        let results = search.globalSearchResults
        XCTAssertFalse(results.offers.isEmpty)
        XCTAssertFalse(results.tracking.isEmpty)
        XCTAssertFalse(results.entitlements.isEmpty)
        XCTAssertFalse(results.holdings.isEmpty)
        let emptySearch = fixtures.makeStore()
        emptySearch.globalSearchQuery = "未收录的演示关键词"
        XCTAssertTrue(emptySearch.globalSearchResults.isEmpty)
        let end = try XCTUnwrap(fixtures.day.date(in: "UTC"))
        let start = try XCTUnwrap(fixtures.day.addingDays(-7).date(in: "UTC"))
        let toast = WorkspaceToast(
            message: "已加入跟踪",
            undoToken: TargetedUndoToken(kind: .favoriteToggle(offerId: fixtures.offer.id, previousValue: false)),
            secondaryAction: .openReminder(offerId: fixtures.offer.id)
        )

        let roots = [
            workspaceSnapshot("workspace-discovery", store: fixtures.makeStore()),
            workspaceSnapshot("workspace-favorites", store: fixtures.makeStore()) { $0.discoveryScope = .favorites },
            workspaceSnapshot("workspace-institution", store: fixtures.makeStore()) { $0.openInstitution("cmb") },
            workspaceSnapshot("workspace-tracking", store: fixtures.makeStore()) { $0.openSpace(.tracking) },
            workspaceSnapshot("workspace-calendar", store: fixtures.makeStore()) {
                $0.openSpace(.tracking)
                $0.trackingDisplayMode = .calendar
            },
            workspaceSnapshot("workspace-wallet", store: fixtures.makeStore()) { $0.openSpace(.wallet) },
            workspaceSnapshot("workspace-wallet-expiry", store: fixtures.makeStore()) {
                $0.openSpace(.wallet)
                $0.walletDisplayMode = .byExpiry
            },
            workspaceSnapshot("workspace-onboarding", store: emptyStore),
            workspaceSnapshot("workspace-tracking-empty", store: emptyWorkspace()) { $0.openSpace(.tracking) },
            workspaceSnapshot("workspace-wallet-empty", store: emptyWorkspace()) { $0.openSpace(.wallet) },
            workspaceSnapshot("workspace-global-search", store: search),
        ]
        let attachment = try Data(contentsOf: fixtures.posterURL)
        let panels = [
            Snapshot("discovery-scroll-gutter", width: 330, height: 245) {
                MacRootView(store: narrowDiscovery, ui: PreviewUIActions()).discoveryListColumn
                    .background(DRColor.listBackground)
            },
            Snapshot("tracking-scroll-gutter", width: 330, height: 280) {
                trackingRoot.trackingListColumn.background(DRColor.listBackground)
            },
            Snapshot("wallet-scroll-gutter", width: 330, height: 350) {
                MacRootView(store: walletStore, ui: PreviewUIActions()).walletListColumn
                    .background(DRColor.listBackground)
            },
            Snapshot("wallet-expiry-scroll-gutter", width: 330, height: 300) {
                MacRootView(store: expiryStore, ui: PreviewUIActions()).walletListColumn
                    .background(DRColor.listBackground)
            },
            Snapshot("toolbar-controls", width: 580, height: 80) {
                ToolbarContentSnapshot(root: root, showsActions: true)
            },
            Snapshot("toolbar-pending-open", width: 580, height: 80) {
                ToolbarContentSnapshot(root: MacRootView(store: fixtures.store, ui: pendingUI), showsActions: true)
            },
            Snapshot("toolbar-add-open", width: 580, height: 80) {
                ToolbarContentSnapshot(root: MacRootView(store: fixtures.store, ui: addUI), showsActions: true)
            },
            Snapshot("toolbar-tracking", width: 580, height: 80) {
                ToolbarContentSnapshot(root: trackingRoot, showsActions: true)
            },
            Snapshot("toolbar-airline", width: 580, height: 80) {
                ToolbarContentSnapshot(root: airlineRoot, showsActions: false)
            },
            Snapshot("discovery-warning", width: 470, height: 64) {
                root.discoveryWarningContent(message: "本机 oMLX 服务未连接，新来源将暂存待识别队列。")
            },
            Snapshot("search-results", width: 440, height: 630) {
                GlobalSearchResultsView(store: search, onEditHolding: { _ in })
            },
            Snapshot("search-empty", width: 440, height: 390) {
                GlobalSearchResultsView(store: emptySearch, onEditHolding: { _ in })
            },
            Snapshot("popover-create", width: 246, height: 286) {
                root.addNewPopoverContent
            },
            Snapshot("panel-reanalysis", width: 400, height: 270) {
                ReprocessDateRangeSheet(store: fixtures.store, startDate: start, endDate: end)
            },
            Snapshot("panel-wallet-manage", width: 390, height: 370) {
                WalletManageSheet(store: fixtures.store, onOpenCreate: { _ in }, onOpenAI: {}, onOpenExport: {})
            },
            Snapshot("onboarding-intro", width: 440, height: 184) {
                OnboardingSetupSheet(store: emptyStore)
            },
            Snapshot("onboarding-sources", width: 440, height: 306) {
                OnboardingSetupSheet(store: emptyStore, step: 2)
            },
            Snapshot("menu-bar-companion", width: 340, height: 300) {
                MenuBarCompanionContentView(store: fixtures.store, onOpenAI: {}, onOpenSettings: { _ in },
                                            onSelectOffer: { _ in }, onSelectEntitlement: { _ in })
            },
            Snapshot("toast-undo", width: 440, height: 100) {
                TargetedUndoToastView(toast: toast, onUndo: { _ in }, onSecondaryAction: { _ in }, onDismiss: {})
            },
            Snapshot("ai-recognize-attachment", width: 560, height: 540) {
                AIRecognizeSheetView(store: fixtures.store,
                                     draft: AIRecognitionDraft(imageData: attachment, imageName: "活动海报.png"),
                                     onOpenSettingsTab: { _ in })
            },
        ]
        return try roots + panels
            + makeDiscoverySurfaceSnapshots(fixtures)
            + makeWalletSurfaceSnapshots(fixtures)
            + makeTrackingAndCreationSnapshots(fixtures)
            + makeSettingsAndPendingSnapshots(fixtures)
    }

    private func workspaceSnapshot(_ name: String, store: WorkspaceStore, configure: (WorkspaceStore) -> Void = { _ in }) -> Snapshot {
        configure(store)
        return Snapshot(name, width: 1172, height: 798) {
            MacRootView(store: store, ui: PreviewUIActions())
        }
    }
}

private struct ToolbarContentSnapshot: View {
    let root: MacRootView
    let showsActions: Bool

    var body: some View {
        HStack {
            root.workspaceToolbarTitle
            Spacer()
            if showsActions {
                root.workspaceToolbarControls
            } else {
                root.inlineSearchToolbarControl
            }
        }
        .padding(12)
    }
}
