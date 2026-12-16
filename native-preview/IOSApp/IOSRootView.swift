import DealRadarCore
import SwiftUI

/// Three-tab iPhone preview shell wired to the shared `SyntheticWorkspaceStore`.
/// Cold-starts on Discovery and uses a bottom sheet for Pending actions (excluding Mac-only receipts).
struct IOSRootView: View {
    let store: SyntheticWorkspaceStore

    @State private var selectedTab: PrimarySpace = .discovery
    @State private var discoveryScope: DiscoveryScope = .discovery
    @State private var includeIneligible = false
    @State private var searchQuery = ""
    @State private var trackingFilter: TrackingStatusFilter = .all

    @State private var discoveryPath: [String] = []
    @State private var trackingPath: [String] = []
    @State private var walletPath: [WalletRoute] = []
    @State private var showPendingSheet = false

    struct WalletRoute: Hashable {
        let entitlementId: String
        let contextHoldingId: String?
    }

    var body: some View {
        TabView(selection: $selectedTab) {
            discoveryTab
                .tabItem {
                    Label(PrimarySpace.discovery.title, systemImage: PrimarySpace.discovery.systemImage)
                }
                .tag(PrimarySpace.discovery)

            trackingTab
                .tabItem {
                    Label(PrimarySpace.tracking.title, systemImage: PrimarySpace.tracking.systemImage)
                }
                .tag(PrimarySpace.tracking)

            walletTab
                .tabItem {
                    Label(PrimarySpace.wallet.title, systemImage: PrimarySpace.wallet.systemImage)
                }
                .tag(PrimarySpace.wallet)
        }
        .sheet(isPresented: $showPendingSheet) {
            PendingPanelView(
                store: store,
                onSelectOffer: { offerId in
                    showPendingSheet = false
                    selectedTab = .discovery
                    discoveryPath = [offerId]
                },
                onSelectEntitlement: { entitlementId in
                    showPendingSheet = false
                    selectedTab = .wallet
                    walletPath = [WalletRoute(entitlementId: entitlementId, contextHoldingId: nil)]
                },
                onClose: { showPendingSheet = false }
            )
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
        .overlay(alignment: .bottom) {
            if let toast = store.activeToast {
                TargetedUndoToastView(
                    toast: toast,
                    onUndo: { token in
                        store.performUndo(token)
                    },
                    onDismiss: {
                        store.dismissToast()
                    }
                )
                .padding(.horizontal, 12)
                .padding(.bottom, 64)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.easeInOut(duration: 0.2), value: store.activeToast?.id)
    }

    // MARK: - Discovery Tab

    private var discoveryTab: some View {
        let items = store.discoveryOffers(
            scope: discoveryScope,
            institutionKey: nil,
            includeIneligible: includeIneligible,
            searchQuery: searchQuery
        )

        return NavigationStack(path: $discoveryPath) {
            VStack(spacing: 0) {
                DiscoveryFilterHeaderView(
                    scope: $discoveryScope,
                    includeIneligible: $includeIneligible
                )
                if items.isEmpty {
                    ContentUnavailableView(
                        "暂无匹配活动",
                        systemImage: "magnifyingglass",
                        description: Text("请调整筛选条件或清空搜索关键词。")
                    )
                } else {
                    List(items) { summary in
                        NavigationLink(value: summary.id) {
                            DiscoveryOfferRowView(summary: summary)
                        }
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button {
                                store.toggleTracking(offerId: summary.id)
                            } label: {
                                Label(
                                    summary.isTracked ? "停止跟踪" : "跟踪",
                                    systemImage: summary.isTracked ? "checkmark.circle.fill" : "plus.circle"
                                )
                            }
                            .tint(.accentColor)

                            Button {
                                store.toggleFavorite(offerId: summary.id)
                            } label: {
                                Label(
                                    summary.offer.isFavorite ? "取消收藏" : "收藏",
                                    systemImage: summary.offer.isFavorite ? "star.slash" : "star"
                                )
                            }
                            .tint(.orange)
                        }
                    }
                    .listStyle(.insetGrouped)
                }
            }
            .navigationTitle("发现")
            .searchable(text: $searchQuery, prompt: "搜索银行、别名或活动")
            .toolbar { sharedPendingToolbar }
            .navigationDestination(for: String.self) { offerId in
                OfferDetailView(store: store, offerId: offerId)
            }
        }
    }

    // MARK: - Tracking Tab

    private var trackingTab: some View {
        let rows = store.trackedCampaigns(filter: trackingFilter)

        return NavigationStack(path: $trackingPath) {
            VStack(spacing: 0) {
                TrackingFilterBarView(filter: $trackingFilter)
                if rows.isEmpty {
                    ContentUnavailableView(
                        "当前筛选下无跟踪活动",
                        systemImage: "calendar.badge.checkmark",
                        description: Text("可在「发现」中一键加入跟踪。")
                    )
                } else {
                    List(rows) { row in
                        NavigationLink(value: row.id) {
                            TrackedCampaignRowView(row: row)
                        }
                    }
                    .listStyle(.insetGrouped)
                }
            }
            .navigationTitle("跟踪")
            .toolbar { sharedPendingToolbar }
            .navigationDestination(for: String.self) { offerId in
                TrackingDetailView(
                    store: store,
                    offerId: offerId,
                    onOpenOfferInDiscovery: { targetId in
                        selectedTab = .discovery
                        discoveryPath = [targetId]
                    }
                )
            }
        }
    }

    // MARK: - Wallet Tab

    private var walletTab: some View {
        let groups = store.walletCardGroups()
        let metrics = store.walletSummaryMetrics()

        return NavigationStack(path: $walletPath) {
            VStack(spacing: 0) {
                WalletSummaryHeaderView(metrics: metrics)
                List {
                    ForEach(groups) { group in
                        Section {
                            if group.rows.isEmpty {
                                Text("该卡片暂无已关联权益")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            } else {
                                ForEach(group.rows) { row in
                                    NavigationLink(
                                        value: WalletRoute(
                                            entitlementId: row.entitlement.id,
                                            contextHoldingId: row.contextHoldingId
                                        )
                                    ) {
                                        WalletEntitlementRowView(row: row)
                                    }
                                }
                            }
                        } header: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(group.title)
                                if !group.subtitle.isEmpty {
                                    Text(group.subtitle)
                                        .font(.caption2)
                                        .textCase(nil)
                                }
                            }
                        }
                    }
                }
                .listStyle(.insetGrouped)
            }
            .navigationTitle("卡包")
            .toolbar { sharedPendingToolbar }
            .navigationDestination(for: WalletRoute.self) { route in
                WalletDetailView(
                    store: store,
                    entitlementId: route.entitlementId,
                    contextHoldingId: route.contextHoldingId
                )
            }
        }
    }

    @ToolbarContentBuilder
    private var sharedPendingToolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Button {
                showPendingSheet = true
            } label: {
                let count = store.pendingProjection().totalCount
                HStack(spacing: 4) {
                    Image(systemName: "bell.badge")
                    if count > 0 {
                        Text("\(count)")
                            .font(.caption.weight(.semibold))
                            .monospacedDigit()
                    }
                }
                .frame(minWidth: 44, minHeight: 44)
            }
            .accessibilityLabel("查看 7 日内待办")
        }
    }
}
