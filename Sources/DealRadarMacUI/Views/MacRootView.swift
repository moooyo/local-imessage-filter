import DealRadarAI
import DealRadarCore
import DealRadarMacEngine
import SwiftUI

/// Shared UI command bus between `.commands` menu shortcuts and `MacRootView`.
@MainActor
@Observable
public final class PreviewUIActions {
    public var showSettings = false
    public var settingsTab: SettingsTab = .operations
    public var showAIRecognize = false
    public var manualCreateKind: ManualCreateKind? = nil
    public var showMenuBarPopover = false
    public var focusSearchTrigger: Int = 0

    public init() {}

    public func openSettings(_ tab: SettingsTab) {
        settingsTab = tab
        showSettings = true
    }
}

/// Three-column adaptive single-Mac workspace shell wired directly to `WorkspaceStore` (`DealRadarCore` + `MacEngineRuntime`).
public struct MacRootView: View {
    @Bindable var store: WorkspaceStore
    @Bindable var ui: PreviewUIActions

    @State private var showPendingPopover = false
    @State private var showAirlinePopover = false
    @State private var expandedGroups: Set<String> = ["banks", "payments", "airlines"]
    @State private var editingHolding: IdentifiableHolding?
    @FocusState private var isSearchFocused: Bool

    public init(store: WorkspaceStore, ui: PreviewUIActions) {
        self.store = store
        self.ui = ui
    }

    public var body: some View {
        NavigationSplitView {
            sidebarView
        } content: {
            contentColumnView
                .navigationSplitViewColumnWidth(min: 330, ideal: 380, max: 480)
        } detail: {
            detailColumnView
        }
        .toolbar {
            ToolbarItemGroup(placement: .navigation) {
                Button {
                    store.navigateBack()
                } label: {
                    Image(systemName: "chevron.left")
                }
                .disabled(!store.canNavigateBack)
                .help(store.backButtonTitle)
                .accessibilityLabel(store.backButtonTitle)
            }

            ToolbarItemGroup(placement: .automatic) {
                if store.isSelectedInstitutionAirline {
                    Button {
                        showAirlinePopover.toggle()
                    } label: {
                        Label("会员账户", systemImage: "person.crop.circle")
                    }
                    .popover(isPresented: $showAirlinePopover, arrowEdge: .bottom) {
                        AirlineMemberPopoverView(
                            store: store,
                            institutionKey: store.selectedInstitutionKey,
                            onOpenInWallet: { entitlementId in
                                showAirlinePopover = false
                                store.openEntitlement(id: entitlementId, fromTitle: store.currentNavigationTitle())
                            }
                        )
                        .frame(width: 420, height: 500)
                    }
                }

                inlineSearchToolbarControl

                Button {
                    showPendingPopover.toggle()
                } label: {
                    let count = store.pendingBadgeCount
                    Label(count > 0 ? "待办 \(count)" : "待办", systemImage: "bell.badge")
                        .monospacedDigit()
                }
                .popover(isPresented: $showPendingPopover, arrowEdge: .bottom) {
                    PendingPanelView(
                        store: store,
                        onSelectOffer: { offerId in
                            store.openOffer(id: offerId, fromTitle: "待办")
                            showPendingPopover = false
                        },
                        onSelectEntitlement: { entitlementId in
                            store.openEntitlement(id: entitlementId, fromTitle: "待办")
                            showPendingPopover = false
                        },
                        onSelectTrackedOffer: { offerId in
                            store.openTrackedOffer(id: offerId, fromTitle: "待办")
                            showPendingPopover = false
                        },
                        onClose: { showPendingPopover = false }
                    )
                    .frame(width: 420, height: 520)
                }

                Menu {
                    Button {
                        ui.showAIRecognize = true
                    } label: {
                        Label("AI 识别（文本 / 截图 / 海报）", systemImage: "sparkles")
                    }
                    Divider()
                    ForEach(ManualCreateKind.allCases) { kind in
                        Button(kind.title) {
                            ui.manualCreateKind = kind
                        }
                    }
                } label: {
                    Label("新建", systemImage: "plus")
                }
                .help("新建或启动 AI 识别 (⌘N)")

                Menu {
                    Button {
                        ui.openSettings(.consumed)
                    } label: {
                        let count = store.flaggedErrorCounts().total
                        Label(count > 0 ? "已消费信息（错例 \(count)）" : "已消费信息", systemImage: "flag.badge.ellipsis")
                    }

                    Button {
                        ui.openSettings(.hiddenTrash)
                    } label: {
                        Label("不感兴趣与忽略系列", systemImage: "eye.slash")
                    }

                    Button {
                        ui.openSettings(.hiddenTrash)
                    } label: {
                        let count = store.trashedOffers.count + store.trashedEntitlements.count
                        Label(count > 0 ? "回收站（\(count)）" : "回收站", systemImage: "trash")
                    }

                    Button {
                        ui.openSettings(.walletExport)
                    } label: {
                        Label("导出 JSON / Markdown", systemImage: "square.and.arrow.up")
                    }

                    Divider()

                    Button {
                        ui.openSettings(.operations)
                    } label: {
                        Label("设置…", systemImage: "gearshape")
                    }

                    Button {
                        ui.showMenuBarPopover = true
                    } label: {
                        Label("菜单栏伴随窗口", systemImage: "menubar.rectangle")
                    }

                    Divider()

                    if store.isSyntheticPreview {
                        Button {
                            store.simulateNewArrival()
                        } label: {
                            Label("模拟新活动到达", systemImage: "sparkles")
                        }

                        Button {
                            store.resetSyntheticLibrary()
                        } label: {
                            Label("重置示例", systemImage: "arrow.counterclockwise")
                        }
                    } else {
                        Button {
                            Task { await store.triggerLiveMessageScan() }
                        } label: {
                            Label("立即扫描短信与队列", systemImage: "arrow.clockwise")
                        }

                        Button {
                            Task { await store.triggerHistoricalBackfillStep() }
                        } label: {
                            Label("回扫一批历史短信", systemImage: "clock.arrow.circlepath")
                        }
                    }
                } label: {
                    Label("更多", systemImage: "ellipsis.circle")
                }
                .popover(isPresented: $ui.showMenuBarPopover, arrowEdge: .bottom) {
                    MenuBarCompanionContentView(
                        store: store,
                        onOpenAI: {
                            ui.showMenuBarPopover = false
                            ui.showAIRecognize = true
                        },
                        onOpenSettings: { tab in
                            ui.showMenuBarPopover = false
                            ui.openSettings(tab)
                        },
                        onSelectOffer: { id in
                            ui.showMenuBarPopover = false
                            store.openOffer(id: id, fromTitle: "菜单栏")
                        },
                        onSelectEntitlement: { id in
                            ui.showMenuBarPopover = false
                            store.openEntitlement(id: id, fromTitle: "菜单栏")
                        }
                    )
                    .frame(width: 340)
                }
            }
        }
        .onChange(of: ui.focusSearchTrigger) { _, _ in
            isSearchFocused = true
        }
        .onKeyPress(.escape) {
            if store.isGlobalSearch {
                store.isGlobalSearch = false
                return .handled
            }
            return .ignored
        }
        .sheet(isPresented: $ui.showSettings) {
            SettingsSplitView(
                store: store,
                activeTab: $ui.settingsTab,
                onOpenOffer: { offerId in
                    store.openOffer(id: offerId, fromTitle: "已消费信息")
                }
            )
        }
        .sheet(isPresented: $ui.showAIRecognize) {
            AIRecognizeSheetView(
                store: store,
                onOpenSettingsTab: { tab in
                    ui.openSettings(tab)
                }
            )
        }
        .sheet(item: $ui.manualCreateKind) { kind in
            ManualCreateSheetView(store: store, kind: kind)
        }
        .sheet(item: $editingHolding) { wrapped in
            HoldingProfileEditorSheet(store: store, holding: wrapped.holding)
        }
        .overlay(alignment: .bottom) {
            if let toast = store.activeToast {
                TargetedUndoToastView(
                    toast: toast,
                    onUndo: { token in
                        _ = store.performUndo(token)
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

    // MARK: - Inline Search with In-Place Global Pill

    private var inlineSearchToolbarControl: some View {
        HStack(spacing: 4) {
            Image(systemName: "magnifyingglass")
                .font(.caption)
                .foregroundStyle(.secondary)

            TextField(
                store.isGlobalSearch ? "全局搜索（活动 / 跟踪 / 卡包）" : "搜索当前视图…",
                text: $store.searchQuery
            )
            .textFieldStyle(.plain)
            .font(.subheadline)
            .frame(minWidth: 150, idealWidth: 200, maxWidth: 240)
            .focused($isSearchFocused)

            if !store.searchQuery.isEmpty {
                Button {
                    store.searchQuery = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }

            Button {
                store.toggleGlobalSearch()
                if store.isGlobalSearch {
                    isSearchFocused = true
                }
            } label: {
                Text("全局")
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .foregroundStyle(store.isGlobalSearch ? Color.white : Color.secondary)
                    .background(
                        store.isGlobalSearch ? Color.accentColor : Color.secondary.opacity(0.14),
                        in: Capsule()
                    )
            }
            .buttonStyle(.plain)
            .help("原位切换全局搜索 (⌘K / Esc 退出)")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(
                    store.isGlobalSearch ? Color.accentColor.opacity(0.6) : Color.primary.opacity(0.12),
                    lineWidth: 1
                )
        )
    }

    // MARK: - Sidebar

    private var sidebarView: some View {
        List {
            Section("主空间") {
                ForEach(PrimarySpace.allCases) { space in
                    Button {
                        store.openSpace(space)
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
                        store.selectedSpace == space && store.selectedInstitutionKey == nil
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
                            store.openInstitution(item.key)
                        } label: {
                            HStack(spacing: 7) {
                                IssuerMarkView(issuer: item.key, size: 18)
                                Text(item.name)
                                    .font(.subheadline)
                                    .lineLimit(1)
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
                            store.selectedInstitutionKey == item.key
                                ? Color.accentColor.opacity(0.16)
                                : Color.clear
                        )
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom) {
            VStack(alignment: .leading, spacing: 0) {
                Divider()
                HStack(spacing: 8) {
                    Button {
                        ui.openSettings(.operations)
                    } label: {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(healthDotColor)
                                .frame(width: 7, height: 7)
                            Text(store.runtime?.sidebarHealthHeadline ?? store.healthStatus.label)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    .buttonStyle(.plain)
                    .help("打开 Mac 运行状态")

                    Spacer()

                    Button {
                        ui.openSettings(.operations)
                    } label: {
                        Label("设置", systemImage: "gearshape")
                            .font(.caption.weight(.medium))
                    }
                    .buttonStyle(.borderless)
                    .help("打开设置 (⌘,)")
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
            }
            .background(.bar)
        }
        .navigationSplitViewColumnWidth(min: 205, ideal: 225, max: 265)
    }

    private var healthDotColor: Color {
        if let runtime = store.runtime {
            if runtime.isPaused { return .secondary }
            return runtime.isHealthy ? .green : .orange
        }
        switch store.healthStatus {
        case .healthy: return .green
        case .paused: return .secondary
        case .warning: return .orange
        }
    }

    // MARK: - Content Column

    @ViewBuilder
    private var contentColumnView: some View {
        if store.isGlobalSearch {
            GlobalSearchResultsView(store: store)
                .navigationTitle("全局搜索")
        } else {
            VStack(spacing: 0) {
                if store.selectedInstitutionKey != nil {
                    InstitutionSpaceSwitcherView(store: store)
                    Divider()
                }
                switch store.activeSpace {
                case .discovery:
                    discoveryListColumn
                case .tracking:
                    trackingListColumn
                case .wallet:
                    walletListColumn
                }
            }
            .navigationTitle(store.currentNavigationTitle())
        }
    }

    private var discoveryListColumn: some View {
        let items = store.filteredDiscoveryOffers()
        return VStack(spacing: 0) {
            DiscoveryFilterHeaderView(store: store)
            Divider()
            if items.isEmpty {
                if !store.isSyntheticPreview && store.isEmptyLibrary && store.selectedInstitutionKey == nil && store.searchQuery.isEmpty {
                    emptyLibraryOnboardingView
                } else {
                    ContentUnavailableView(
                        "暂无匹配活动",
                        systemImage: "magnifyingglass",
                        description: Text("请调整筛选条件或清空搜索关键词。")
                    )
                }
            } else {
                List(items, selection: $store.selectedOfferId) { summary in
                    DiscoveryOfferRowView(summary: summary, store: store)
                        .tag(summary.id)
                }
                .listStyle(.inset)
            }
        }
    }

    private var emptyLibraryOnboardingView: some View {
        VStack(spacing: 14) {
            Image(systemName: "sparkles")
                .font(.system(size: 32))
                .foregroundStyle(.secondary)
            Text("还没有记录")
                .font(.title3.weight(.semibold))
            Text("配置本机数据源开始自动识别，或先手动录入第一张卡片 / 粘贴活动材料。")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 280)

            VStack(spacing: 8) {
                if let runtime = store.runtime, runtime.messagesPermission != .authorized {
                    Button {
                        runtime.openFullDiskAccessSettings()
                    } label: {
                        Label("开启完全磁盘访问（读取短信）", systemImage: "lock.shield")
                            .frame(maxWidth: 240)
                    }
                    .buttonStyle(.borderedProminent)
                } else {
                    Button {
                        Task { await store.triggerHistoricalBackfillStep() }
                    } label: {
                        Label("开始扫描本机短信", systemImage: "arrow.clockwise")
                            .frame(maxWidth: 240)
                    }
                    .buttonStyle(.borderedProminent)
                }

                HStack(spacing: 8) {
                    Button {
                        ui.showAIRecognize = true
                    } label: {
                        Label("AI 识别", systemImage: "sparkles")
                    }
                    .buttonStyle(.bordered)

                    Button {
                        ui.manualCreateKind = .card
                    } label: {
                        Label("添加卡片", systemImage: "creditcard")
                    }
                    .buttonStyle(.bordered)
                }
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var trackingListColumn: some View {
        let rows = store.filteredTrackedCampaigns()
        return VStack(spacing: 0) {
            TrackingHeaderControlsView(store: store)
            Divider()
            if store.trackingDisplayMode == .calendar {
                TrackingCalendarView(store: store)
            } else if rows.isEmpty {
                ContentUnavailableView(
                    "当前筛选下无跟踪活动",
                    systemImage: "calendar.badge.checkmark",
                    description: Text("可在「发现」中一键加入跟踪，默认关闭提醒。")
                )
            } else {
                List(rows, selection: $store.selectedTrackedOfferId) { row in
                    TrackedCampaignRowView(row: row, store: store)
                        .tag(row.id)
                }
                .listStyle(.inset)
            }
        }
    }

    private var walletListColumn: some View {
        let metrics = store.walletSummaryMetrics()
        return VStack(spacing: 0) {
            WalletSummaryHeaderView(metrics: metrics)
            WalletHeaderControlsView(store: store)
            Divider()

            if store.walletDisplayMode == .byExpiry {
                let expiryRows = store.walletExpiryRows()
                if expiryRows.isEmpty {
                    ContentUnavailableView(
                        "当前筛选下无明确到期项",
                        systemImage: "calendar.badge.clock",
                        description: Text("仅展示带有明确到期日或已核验航司有效期的权益。")
                    )
                } else {
                    List(expiryRows) { row in
                        Button {
                            store.selectedWalletRowId = "independent::\(row.entitlementID)"
                            for group in store.walletCardGroups(statusFilter: nil, institutionKey: nil) {
                                if let matched = group.rows.first(where: { $0.entitlement.id == row.entitlementID }) {
                                    store.selectedWalletRowId = matched.id
                                    break
                                }
                            }
                        } label: {
                            WalletExpiryRowView(row: row)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    .listStyle(.inset)
                }
            } else {
                let groups = store.filteredWalletCardGroups()
                if groups.isEmpty {
                    ContentUnavailableView(
                        "暂无匹配卡片或权益",
                        systemImage: "creditcard",
                        description: Text("请切换状态筛选或通过工具栏「+」录入卡片。")
                    )
                } else {
                    List(selection: $store.selectedWalletRowId) {
                        ForEach(groups) { group in
                            Section {
                                if group.rows.isEmpty {
                                    Text("该卡片暂无符合当前状态的权益")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                } else {
                                    ForEach(group.rows) { row in
                                        WalletEntitlementRowView(row: row, store: store)
                                            .tag(row.id)
                                    }
                                }
                            } header: {
                                HStack {
                                    if let holding = group.holding {
                                        IssuerMarkView(issuer: holding.institution, size: 18)
                                    }
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(group.title)
                                            .font(.subheadline.weight(.semibold))
                                        if !group.subtitle.isEmpty {
                                            Text(group.subtitle)
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                    Spacer()
                                }
                                .contextMenu {
                                    if let holding = group.holding {
                                        Button {
                                            editingHolding = IdentifiableHolding(holding: holding)
                                        } label: {
                                            Label("编辑卡片 / 账户资料…", systemImage: "pencil")
                                        }
                                    }
                                }
                            }
                        }
                    }
                    .listStyle(.inset)
                }
            }
        }
    }

    // MARK: - Detail Column

    @ViewBuilder
    private var detailColumnView: some View {
        switch store.activeSpace {
        case .discovery:
            if let offerId = store.selectedOfferId {
                OfferDetailView(store: store, offerId: offerId)
            } else if store.filteredDiscoveryOffers().isEmpty {
                Color.clear
            } else {
                Text("未选择项目")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

        case .tracking:
            if let offerId = store.selectedTrackedOfferId {
                TrackingDetailView(
                    store: store,
                    offerId: offerId,
                    onOpenOfferInDiscovery: { targetOfferId in
                        store.openOffer(id: targetOfferId, fromTitle: "跟踪")
                    }
                )
            } else if store.filteredTrackedCampaigns().isEmpty {
                Color.clear
            } else {
                Text("未选择项目")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

        case .wallet:
            if let rowId = store.selectedWalletRowId,
               let parsed = parseWalletSelection(rowId) {
                WalletDetailView(
                    store: store,
                    entitlementId: parsed.entitlementId,
                    contextHoldingId: parsed.contextHoldingId
                )
            } else if store.filteredWalletCardGroups().isEmpty && store.walletExpiryRows().isEmpty {
                Color.clear
            } else {
                Text("未选择项目")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private func parseWalletSelection(_ rawId: String) -> (contextHoldingId: String?, entitlementId: String)? {
        let parts = rawId.components(separatedBy: "::")
        guard parts.count == 2 else { return nil }
        let holdingId = parts[0] == "independent" ? nil : parts[0]
        return (holdingId, parts[1])
    }
}

/// Companion Menu Bar popover surface (used both in `MenuBarExtra` and in-app `更多 → 菜单栏伴随窗口`).
public struct MenuBarCompanionContentView: View {
    let store: WorkspaceStore
    let onOpenAI: () -> Void
    let onOpenSettings: (SettingsTab) -> Void
    let onSelectOffer: (String) -> Void
    let onSelectEntitlement: (String) -> Void

    public init(
        store: WorkspaceStore,
        onOpenAI: @escaping () -> Void,
        onOpenSettings: @escaping (SettingsTab) -> Void,
        onSelectOffer: @escaping (String) -> Void,
        onSelectEntitlement: @escaping (String) -> Void
    ) {
        self.store = store
        self.onOpenAI = onOpenAI
        self.onOpenSettings = onOpenSettings
        self.onSelectOffer = onSelectOffer
        self.onSelectEntitlement = onSelectEntitlement
    }

    public var body: some View {
        let pending = store.pendingProjection()
        let flags = store.flaggedErrorCounts()

        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image(systemName: "sparkles")
                    .foregroundStyle(Color.accentColor)
                Text("Rewards Filter · 伴随面板")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                SemanticTag(
                    store.healthStatus.label,
                    tone: store.healthStatus == .healthy ? .positive : .warning
                )
            }

            Divider()

            HStack(spacing: 8) {
                Button {
                    onOpenAI()
                } label: {
                    Label("AI 识别", systemImage: "sparkles")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)

                Button {
                    onOpenSettings(.consumed)
                } label: {
                    Label("已消费信息 (\(flags.total))", systemImage: "flag")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("7 日内待办")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("\(pending.badgeCount) 项行动")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }

                ForEach(Array(pending.deadlineItems.prefix(2))) { item in
                    Button {
                        if case .trackedDeadline(let oid) = item.kind {
                            onSelectOffer(oid)
                        }
                    } label: {
                        HStack {
                            Text(item.title)
                                .font(.caption)
                                .lineLimit(1)
                            Spacer()
                            Text(item.dueDisplay)
                                .font(.caption2)
                                .foregroundStyle(.orange)
                                .monospacedDigit()
                        }
                    }
                    .buttonStyle(.plain)
                }

                ForEach(Array(pending.expiryItems.prefix(2))) { item in
                    Button {
                        if case .expiringEntitlement(let eid) = item.kind {
                            onSelectEntitlement(eid)
                        }
                    } label: {
                        HStack {
                            Text(item.title)
                                .font(.caption)
                                .lineLimit(1)
                            Spacer()
                            Text(item.dueDisplay)
                                .font(.caption2)
                                .foregroundStyle(.orange)
                                .monospacedDigit()
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(14)
    }
}
