import DealRadarCore
import SwiftUI

/// Three-column adaptive Mac preview shell wired to `SyntheticWorkspaceStore`.
struct MacRootView: View {
    let store: SyntheticWorkspaceStore

    @State private var selectedSpace: PrimarySpace = .discovery
    @State private var selectedInstitutionKey: String?
    @State private var discoveryScope: DiscoveryScope = .discovery
    @State private var includeIneligible = false
    @State private var searchQuery = ""
    @State private var trackingFilter: TrackingStatusFilter = .all

    @State private var selectedOfferId: String? = SyntheticWorkspaceFixtures.OfferID.market
    @State private var selectedTrackedOfferId: String? = SyntheticWorkspaceFixtures.OfferID.market
    @State private var selectedWalletRowId: String? =
        "\(SyntheticWorkspaceFixtures.HoldingID.cmbClassic)::\(SyntheticWorkspaceFixtures.EntitlementID.sharedLoungePool)"

    @State private var showPendingPopover = false
    @State private var expandedGroups: Set<String> = ["banks", "payments", "airlines"]

    var body: some View {
        NavigationSplitView {
            sidebarView
        } content: {
            contentColumnView
                .navigationSplitViewColumnWidth(min: 310, ideal: 360, max: 460)
        } detail: {
            detailColumnView
        }
        .toolbar {
            ToolbarItemGroup(placement: .automatic) {
                Button {
                    showPendingPopover.toggle()
                } label: {
                    let count = store.pendingProjection().totalCount
                    Label(count > 0 ? "待办 \(count)" : "待办", systemImage: "bell.badge")
                        .monospacedDigit()
                }
                .popover(isPresented: $showPendingPopover, arrowEdge: .bottom) {
                    PendingPanelView(
                        store: store,
                        onSelectOffer: { offerId in
                            selectedSpace = .discovery
                            selectedInstitutionKey = nil
                            selectedOfferId = offerId
                            showPendingPopover = false
                        },
                        onSelectEntitlement: { entitlementId in
                            selectedSpace = .wallet
                            selectFirstWalletRow(matching: entitlementId)
                            showPendingPopover = false
                        },
                        onClose: { showPendingPopover = false }
                    )
                    .frame(width: 400, height: 480)
                }

                Button {
                    store.resetSyntheticLibrary()
                } label: {
                    Label("重置示例", systemImage: "arrow.counterclockwise")
                }
                .help("恢复初始合成数据")
            }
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
                .padding(.bottom, 16)
                .padding(.horizontal, 20)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.easeInOut(duration: 0.2), value: store.activeToast?.id)
    }

    // MARK: - Sidebar

    private var sidebarView: some View {
        List {
            Section("主空间") {
                ForEach(PrimarySpace.allCases) { space in
                    Button {
                        selectedSpace = space
                        if space != .discovery {
                            selectedInstitutionKey = nil
                        }
                    } label: {
                        HStack {
                            Label(space.title, systemImage: space.systemImage)
                            Spacer()
                            if space == .tracking {
                                let count = store.trackedCampaigns(filter: .all).count
                                if count > 0 {
                                    Text("\(count)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .monospacedDigit()
                                }
                            }
                        }
                        .padding(.vertical, 2)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .listRowBackground(
                        selectedSpace == space && selectedInstitutionKey == nil
                            ? Color.accentColor.opacity(0.16)
                            : Color.clear
                    )
                }
            }

            ForEach(store.institutionGroups()) { group in
                DisclosureGroup(
                    group.title,
                    isExpanded: Binding(
                        get: { expandedGroups.contains(group.id) },
                        set: { expanded in
                            if expanded {
                                expandedGroups.insert(group.id)
                            } else {
                                expandedGroups.remove(group.id)
                            }
                        }
                    )
                ) {
                    ForEach(group.items) { item in
                        Button {
                            selectedSpace = .discovery
                            discoveryScope = .discovery
                            selectedInstitutionKey = item.key
                            if let first = store.discoveryOffers(
                                scope: .discovery,
                                institutionKey: item.key,
                                includeIneligible: includeIneligible,
                                searchQuery: searchQuery
                            ).first {
                                selectedOfferId = first.id
                            }
                        } label: {
                            HStack {
                                Text(item.name)
                                    .font(.subheadline)
                                Spacer()
                                if item.offerCount > 0 {
                                    Text("\(item.offerCount)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .monospacedDigit()
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .listRowBackground(
                            selectedSpace == .discovery && selectedInstitutionKey == item.key
                                ? Color.accentColor.opacity(0.16)
                                : Color.clear
                        )
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom) {
            VStack(alignment: .leading, spacing: 4) {
                Divider()
                HStack(spacing: 6) {
                    Circle()
                        .fill(Color.green)
                        .frame(width: 7, height: 7)
                    Text("合成数据预览 · 离线本地")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            }
        }
        .navigationSplitViewColumnWidth(min: 195, ideal: 220, max: 260)
    }

    // MARK: - Content Column

    @ViewBuilder
    private var contentColumnView: some View {
        switch selectedSpace {
        case .discovery:
            discoveryListColumn
        case .tracking:
            trackingListColumn
        case .wallet:
            walletListColumn
        }
    }

    private var discoveryListColumn: some View {
        let items = store.discoveryOffers(
            scope: discoveryScope,
            institutionKey: selectedInstitutionKey,
            includeIneligible: includeIneligible,
            searchQuery: searchQuery
        )
        let activeInstitutionName = selectedInstitutionKey.flatMap { key in
            IssuerRegistry.allIssuers.first(where: { $0.key == key })?.canonicalName
        }

        return VStack(spacing: 0) {
            DiscoveryFilterHeaderView(
                scope: $discoveryScope,
                includeIneligible: $includeIneligible,
                institutionName: activeInstitutionName,
                onClearInstitution: { selectedInstitutionKey = nil }
            )
            Divider()
            if items.isEmpty {
                ContentUnavailableView(
                    "暂无匹配活动",
                    systemImage: "magnifyingglass",
                    description: Text("请调整筛选条件或清空搜索关键词。")
                )
            } else {
                List(items, selection: $selectedOfferId) { summary in
                    DiscoveryOfferRowView(summary: summary)
                        .tag(summary.id)
                }
                .listStyle(.inset)
            }
        }
        .searchable(text: $searchQuery, prompt: "搜索银行、别名或活动")
        .navigationTitle(activeInstitutionName ?? discoveryScope.title)
    }

    private var trackingListColumn: some View {
        let rows = store.trackedCampaigns(filter: trackingFilter)
        return VStack(spacing: 0) {
            TrackingFilterBarView(filter: $trackingFilter)
            Divider()
            if rows.isEmpty {
                ContentUnavailableView(
                    "当前筛选下无跟踪活动",
                    systemImage: "calendar.badge.checkmark",
                    description: Text("可在「发现」中一键加入跟踪，默认关闭提醒。")
                )
            } else {
                List(rows, selection: $selectedTrackedOfferId) { row in
                    TrackedCampaignRowView(row: row)
                        .tag(row.id)
                }
                .listStyle(.inset)
            }
        }
        .navigationTitle("跟踪")
    }

    private var walletListColumn: some View {
        let groups = store.walletCardGroups()
        let metrics = store.walletSummaryMetrics()

        return VStack(spacing: 0) {
            WalletSummaryHeaderView(metrics: metrics)
            List(selection: $selectedWalletRowId) {
                ForEach(groups) { group in
                    Section {
                        if group.rows.isEmpty {
                            Text("该卡片暂无已关联权益")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else {
                            ForEach(group.rows) { row in
                                WalletEntitlementRowView(row: row)
                                    .tag(row.id)
                            }
                        }
                    } header: {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(group.title)
                                .font(.subheadline.weight(.semibold))
                            if !group.subtitle.isEmpty {
                                Text(group.subtitle)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            .listStyle(.inset)
        }
        .navigationTitle("卡包")
    }

    // MARK: - Detail Column

    @ViewBuilder
    private var detailColumnView: some View {
        switch selectedSpace {
        case .discovery:
            if let offerId = selectedOfferId {
                OfferDetailView(store: store, offerId: offerId)
            } else {
                ContentUnavailableView("请选择活动", systemImage: "sparkles")
            }

        case .tracking:
            if let offerId = selectedTrackedOfferId {
                TrackingDetailView(
                    store: store,
                    offerId: offerId,
                    onOpenOfferInDiscovery: { targetOfferId in
                        selectedSpace = .discovery
                        selectedInstitutionKey = nil
                        selectedOfferId = targetOfferId
                    }
                )
            } else {
                ContentUnavailableView("请选择跟踪活动", systemImage: "calendar.badge.checkmark")
            }

        case .wallet:
            if let rowId = selectedWalletRowId,
               let parsed = parseWalletSelection(rowId) {
                WalletDetailView(
                    store: store,
                    entitlementId: parsed.entitlementId,
                    contextHoldingId: parsed.contextHoldingId
                )
            } else {
                ContentUnavailableView("请选择权益", systemImage: "creditcard")
            }
        }
    }

    private func parseWalletSelection(_ rawId: String) -> (contextHoldingId: String?, entitlementId: String)? {
        let parts = rawId.components(separatedBy: "::")
        guard parts.count == 2 else { return nil }
        let holdingId = parts[0] == "independent" ? nil : parts[0]
        return (holdingId, parts[1])
    }

    private func selectFirstWalletRow(matching entitlementId: String) {
        for group in store.walletCardGroups() {
            if let match = group.rows.first(where: { $0.entitlement.id == entitlementId }) {
                selectedWalletRowId = match.id
                return
            }
        }
    }
}
