import DealRadarAI
import DealRadarCore
import DealRadarMacEngine
import SwiftUI

/// Shared UI command bus between `.commands` menu shortcuts and `MacRootView`.
@MainActor
@Observable
public final class PreviewUIActions {
    var settingsTab: SettingsTab = .operations
    public var showAIRecognize = false
    enum ToolbarPanel { case pending, add }
    var toolbarPanel: ToolbarPanel?
    public var manualCreateKind: ManualCreateKind? = nil
    public var showReprocessSheet = false
    public var showWalletManageSheet = false
    public var showOnboardingSheet = false
    public var focusSearchTrigger: Int = 0

    public init() {}

    func setToolbarPanel(_ panel: ToolbarPanel, presented: Bool) {
        if presented {
            toolbarPanel = panel
        } else if toolbarPanel == panel {
            toolbarPanel = nil
        }
    }

    public func closeAllModals() {
        showAIRecognize = false
        toolbarPanel = nil
        manualCreateKind = nil
        showReprocessSheet = false
        showWalletManageSheet = false
        showOnboardingSheet = false
    }
}

/// Three-column adaptive single-Mac workspace shell using native macOS 26 Liquid Glass chrome (D1A).
public struct MacRootView: View {
    private static let listScrollbarGutter: CGFloat = 8

    private enum SidebarDestination: Hashable {
        case space(PrimarySpace)
        case institution(String)
    }

    @Bindable var store: WorkspaceStore
    @Bindable var ui: PreviewUIActions
    @Environment(\.openSettings) private var openSettings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @State private var showAirlinePopover = false
    @State private var airlinePopoverAccountId: String?
    @State private var airlinePopoverFocus: AirlineEventIdentity?
    @State private var expandedGroups: Set<String> = ["banks", "payments", "airlines"]
    @State private var collapsedCardIds: Set<String> = []
    @State private var editingHolding: IdentifiableHolding?
    @State private var reminderOfferId: IdentifiableID?
    @State private var progressOfferId: IdentifiableID?
    @State private var editOfferId: IdentifiableID?
    @State private var selectedWalletExpiryRowId: String?
    @State private var warningBannerDismissed = false
    @State private var isCompactWorkspace = false

    public init(store: WorkspaceStore, ui: PreviewUIActions) {
        self.store = store
        self.ui = ui
    }

    private var isCalendarWideMode: Bool {
        store.activeSpace == .tracking && store.trackingDisplayMode == .calendar
    }

    public var body: some View {
        NavigationSplitView {
            sidebarView
        } content: {
            contentColumnView
                .navigationSplitViewColumnWidth(
                    min: isCalendarWideMode ? (isCompactWorkspace ? 310 : 430) : (isCompactWorkspace ? 260 : 330),
                    ideal: isCalendarWideMode ? (isCompactWorkspace ? 330 : 500) : (isCompactWorkspace ? 280 : 400),
                    max: isCalendarWideMode ? 600 : 490
                )
        } detail: {
            detailColumnView
                .adaptiveDetailLayout()
                .background(DRColor.paper)
        }
        .onGeometryChange(for: Bool.self, of: { $0.size.width < 950 }) {
            isCompactWorkspace = $0
        }
        .navigationTitle("")
        .toolbar { workspaceToolbar }
        .onKeyPress(.escape) {
            if ui.toolbarPanel != nil {
                ui.toolbarPanel = nil
                return .handled
            }
            if store.isGlobalSearch {
                store.endGlobalSearch()
                return .handled
            }
            if store.canNavigateBack {
                store.navigateBack()
                return .handled
            }
            return .ignored
        }
        .sheet(isPresented: $ui.showAIRecognize) {
            AIRecognizeSheetView(
                store: store,
                onOpenSettingsTab: { tab in
                    showSettings(tab)
                }
            )
        }
        .sheet(item: $ui.manualCreateKind) { kind in
            ManualCreateSheetView(store: store, kind: kind)
        }
        .sheet(item: $editingHolding) { item in
            HoldingProfileEditorSheet(store: store, holding: item.holding)
        }
        .sheet(item: $reminderOfferId) { item in
            TrackingReminderSheet(store: store, offerId: item.id)
        }
        .sheet(item: $progressOfferId) { item in
            if let offer = store.offerDetail(offerId: item.id)?.offer {
                ManualProgressEditorSheet(store: store, offerId: offer.id, offerTitle: offer.title)
            }
        }
        .sheet(item: $editOfferId) { item in
            if let detail = store.offerDetail(offerId: item.id) {
                OfferEditWithLockSheet(store: store, detail: detail)
            }
        }
        .sheet(isPresented: $ui.showReprocessSheet) {
            ReprocessDateRangeSheet(store: store)
        }
        .sheet(isPresented: $ui.showWalletManageSheet) {
            WalletManageSheet(
                store: store,
                onOpenCreate: { kind in
                    ui.showWalletManageSheet = false
                    ui.manualCreateKind = kind
                },
                onOpenAI: {
                    ui.showWalletManageSheet = false
                    ui.showAIRecognize = true
                },
                onOpenExport: {
                    ui.showWalletManageSheet = false
                    showSettings(.walletExport)
                }
            )
        }
        .sheet(isPresented: $ui.showOnboardingSheet) {
            OnboardingSetupSheet(store: store)
        }
        .overlay(alignment: .bottom) {
            if let toast = store.activeToast {
                TargetedUndoToastView(
                    toast: toast,
                    onUndo: { token in
                        if !store.performUndo(token) {
                            store.showToast("这项操作已无法撤销")
                        }
                    },
                    onSecondaryAction: { action in
                        switch action {
                        case .openReminder(let offerId):
                            reminderOfferId = IdentifiableID(id: offerId)
                        }
                    },
                    onDismiss: { store.dismissToast() }
                )
                .padding(.bottom, 74)
                .transition(reduceMotion ? .identity : .move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: store.activeToast?.id)
    }

    private func showSettings(_ tab: SettingsTab) {
        ui.settingsTab = tab
        openSettings()
    }

    @ToolbarContentBuilder
    private var workspaceToolbar: some ToolbarContent {
        if store.canNavigateBack && !store.isGlobalSearch {
            ToolbarItem(placement: .navigation) {
                Button {
                    store.navigateBack()
                } label: {
                    Label(store.backButtonTitle, systemImage: "chevron.left")
                        .labelStyle(.iconOnly)
                }
                .help(store.backButtonTitle)
                .accessibilityLabel(store.backButtonTitle)
            }
        }

        ToolbarItem(placement: .navigation) {
            Text(store.currentNavigationTitle())
                .accessibilityIdentifier("workspace.toolbar.title")
                .font(DRFont.sheetTitle)
                .foregroundStyle(DRColor.ink)
                .lineLimit(1)
                .padding(.leading, isCompactWorkspace ? 0 : 8)
        }
        .sharedBackgroundVisibility(.hidden)

        if store.isSelectedInstitutionAirline && !isCompactWorkspace {
            ToolbarItem(placement: .navigation) {
                airlineAccountButton
            }
        }

        ToolbarItemGroup(placement: .primaryAction) {
            pendingToolbarButton
            addToolbarButton
        }

        ToolbarItem(placement: .primaryAction) {
            inlineSearchToolbarControl
        }
        .sharedBackgroundVisibility(.hidden)
    }

    private func toolbarPanelBinding(_ panel: PreviewUIActions.ToolbarPanel) -> Binding<Bool> {
        Binding(
            get: { ui.toolbarPanel == panel },
            set: { ui.setToolbarPanel(panel, presented: $0) }
        )
    }

    private var addToolbarButton: some View {
        let isPresented = toolbarPanelBinding(.add)
        return Button {
            isPresented.wrappedValue.toggle()
        } label: {
            Label("新建", systemImage: "plus")
                .labelStyle(.iconOnly)
        }
        .accessibilityIdentifier("workspace.add")
        .accessibilityAddTraits(isPresented.wrappedValue ? .isSelected : [])
        .help("新建或 AI 识别 (⌘N / ⌘I)")
        .popover(isPresented: isPresented, arrowEdge: .bottom) {
            addNewPopoverContent
        }
    }

    private var pendingToolbarButton: some View {
        let isPresented = toolbarPanelBinding(.pending)
        let count = store.pendingBadgeCount
        return Button {
            isPresented.wrappedValue.toggle()
        } label: {
            Label("待办汇总", systemImage: "checklist")
                .labelStyle(.iconOnly)
                .overlay(alignment: .topTrailing) {
                    if count > 0 {
                        Text("\(count)")
                            .font(DRFont.micro.weight(.bold))
                            .foregroundStyle(.white)
                            .monospacedDigit()
                            .padding(.horizontal, 4)
                            .frame(minWidth: 16, minHeight: 16)
                            .background(DRColor.solid, in: Capsule())
                            .offset(x: 3, y: -2)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
        }
        .help("待办汇总（未来 7 天）")
        .accessibilityLabel("待办汇总")
        .accessibilityValue(count > 0 ? "\(count) 项" : "暂无待办")
        .accessibilityIdentifier("workspace.pending")
        .accessibilityAddTraits(isPresented.wrappedValue ? .isSelected : [])
        .popover(isPresented: isPresented, arrowEdge: .bottom) {
            PendingPanelView(
                store: store,
                onSelectOffer: { offerId in
                    isPresented.wrappedValue = false
                    store.openOffer(id: offerId, fromTitle: "待办汇总")
                },
                onSelectTrackedOffer: { offerId, periodKey, occurrence in
                    isPresented.wrappedValue = false
                    store.openTrackedOffer(id: offerId, fromTitle: "待办汇总", periodKey: periodKey, occurrence: occurrence)
                },
                onSelectEntitlement: { entId in
                    isPresented.wrappedValue = false
                    store.openEntitlement(id: entId, fromTitle: "待办汇总")
                },
                onSelectAirlineValidity: { event in
                    isPresented.wrappedValue = false
                    openAirlineAccount(event.entitlementID, focus: event)
                },
                onClose: { isPresented.wrappedValue = false }
            )
            .frame(width: 400)
            .frame(minHeight: 220, idealHeight: 420, maxHeight: 520)
        }
    }

    // MARK: - Airline Account Action

    @ViewBuilder
    private var airlineAccountButton: some View {
        let accounts = store.airlineAccounts(forInstitutionKey: store.selectedInstitutionKey)
        let profiles = store.holdings.filter { holding in
            (holding.kind == .account || holding.kind == .membership)
                && IssuerRegistry.canonicalKey(for: holding.institution) == store.selectedInstitutionKey
        }
        if accounts.isEmpty && !profiles.isEmpty {
            Menu("会员账户", systemImage: "person.crop.circle") {
                ForEach(profiles, id: \.id) { holding in
                    Button(holding.name) { editingHolding = IdentifiableHolding(holding: holding) }
                }
                Divider()
                Button("添加会籍") { ui.manualCreateKind = .account }
            }
            .controlSize(.regular)
        } else if accounts.isEmpty {
            Button {
                ui.manualCreateKind = .account
            } label: {
                Label("添加会籍", systemImage: "plus")
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
            .controlSize(.small)
        } else {
            Button {
                airlinePopoverAccountId = nil
                airlinePopoverFocus = nil
                showAirlinePopover.toggle()
            } label: {
                Label("会员账户", systemImage: "person.crop.circle")
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
            .controlSize(.small)
            .accessibilityLabel("会员账户")
            .help("会员账户")
            .popover(isPresented: $showAirlinePopover, arrowEdge: .bottom) {
                AirlineMemberPopoverView(
                    store: store,
                    institutionKey: store.selectedInstitutionKey,
                    accountId: airlinePopoverAccountId,
                    initialFocus: airlinePopoverFocus,
                    onOpenInWallet: { entitlementId in
                        showAirlinePopover = false
                        store.openEntitlement(id: entitlementId, fromTitle: store.currentNavigationTitle())
                    },
                    onEditHolding: { holding in
                        showAirlinePopover = false
                        editingHolding = IdentifiableHolding(holding: holding)
                    },
                    onClose: { showAirlinePopover = false }
                )
                .frame(width: 404)
                .frame(minHeight: 280, idealHeight: 430, maxHeight: 520)
            }
        }
    }

    private func openAirlineAccount(_ entitlementId: String, focus: AirlineEventIdentity? = nil) {
        guard let account = store.entitlementDetail(entitlementId: entitlementId, contextHoldingId: nil) else { return }
        store.openInstitution(IssuerRegistry.canonicalKey(for: account.entitlement.issuer))
        airlinePopoverAccountId = entitlementId
        airlinePopoverFocus = focus
        showAirlinePopover = true
    }

    // MARK: - Global Search

    private var inlineSearchToolbarControl: some View {
        WorkspaceToolbarSearch(query: $store.globalSearchQuery, focusRequest: ui.focusSearchTrigger,
                               isToolbarPanelPresented: ui.toolbarPanel != nil, isCompact: isCompactWorkspace) {
            ui.toolbarPanel = nil
        }
    }

    // MARK: - Unified `+` New Popover

    var addNewPopoverContent: some View {
        VStack(alignment: .leading, spacing: 3) {
            Button {
                ui.toolbarPanel = nil
                ui.showAIRecognize = true
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "sparkles")
                        .font(DRFont.bodyStrong)
                        .foregroundStyle(DRColor.accent)
                        .frame(width: 24)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("AI 识别")
                            .font(DRFont.calloutStrong)
                            .foregroundStyle(DRColor.ink)
                        Text("粘贴文字、链接或截图")
                            .font(DRFont.caption)
                            .foregroundStyle(DRColor.dim)
                            .lineLimit(1)
                    }
                    Spacer()
                    Text("⌘I")
                        .font(DRFont.caption.weight(.medium))
                        .foregroundStyle(DRColor.dim)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(DRColor.tint.opacity(0.6), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("workspace.create.ai")

            Divider().padding(.vertical, 4)

            ForEach(ManualCreateKind.allCases) { kind in
                AddMenuRow(title: kind.shortMenuTitle, systemImage: kind.systemImage) {
                    ui.toolbarPanel = nil
                    ui.manualCreateKind = kind
                }
            }
        }
        .padding(10)
        .frame(width: 268)
    }

    // MARK: - Native Liquid Glass Sidebar (D1A)

    private var sidebarSelection: Binding<SidebarDestination?> {
        Binding(
            get: {
                if let key = store.selectedInstitutionKey {
                    return .institution(key)
                }
                return .space(store.selectedSpace)
            },
            set: { next in
                guard let next else { return }
                switch next {
                case .space(let space):
                    store.openSpace(space)
                case .institution(let key):
                    store.openInstitution(key)
                }
            }
        )
    }

    private func groupExpandedBinding(for id: String) -> Binding<Bool> {
        Binding(
            get: { expandedGroups.contains(id) },
            set: { isExpanded in
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.14)) {
                    if isExpanded {
                        expandedGroups.insert(id)
                    } else {
                        expandedGroups.remove(id)
                    }
                }
            }
        )
    }

    private var sidebarView: some View {
        List(selection: sidebarSelection) {
            ForEach(PrimarySpace.allCases) { space in
                Label(space.title, systemImage: space.systemImage)
                    .tag(SidebarDestination.space(space))
                    .accessibilityIdentifier("workspace.sidebar.\(space.rawValue)")
            }

            ForEach(store.institutionGroups()) { group in
                Section(isExpanded: groupExpandedBinding(for: group.id)) {
                    ForEach(group.items) { item in
                        HStack(spacing: 8) {
                            IssuerMarkView(issuer: item.key, size: 18)
                            Text(item.name)
                                .lineLimit(1)
                        }
                        .tag(SidebarDestination.institution(item.key))
                        .accessibilityLabel(item.name)
                    }
                } header: {
                    Text(group.title)
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 2) {
                SidebarFooterButton {
                    showSettings(.operations)
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "gearshape")
                            .font(DRFont.callout.weight(.medium))
                            .foregroundStyle(DRColor.accent)
                            .frame(width: 18)
                        Text("设置")
                            .font(DRFont.callout.weight(.medium))
                            .foregroundStyle(DRColor.ink)
                        Spacer()
                    }
                }
                .help("打开设置 (⌘,)")

                SidebarFooterButton {
                    showSettings(.operations)
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: healthSymbolName)
                            .font(DRFont.footnote.weight(.medium))
                            .foregroundStyle(healthSymbolColor)
                            .frame(width: 18)
                        Text(store.runtime?.sidebarHealthHeadline ?? store.healthStatus.label)
                            .font(DRFont.caption)
                            .foregroundStyle(DRColor.dim)
                            .lineLimit(1)
                        Spacer()
                    }
                }
                .help("查看 Mac 运行状态")
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.regularMaterial)
            .overlay(alignment: .top) {
                Divider().opacity(0.6)
            }
        }
        .navigationSplitViewColumnWidth(min: 200, ideal: 214, max: 250)
    }

    private var healthSymbolName: String {
        if let runtime = store.runtime {
            if runtime.isPaused { return "pause.circle" }
            return runtime.isHealthy ? "checkmark.circle" : "exclamationmark.triangle"
        }
        switch store.healthStatus {
        case .healthy: return "checkmark.circle"
        case .paused: return "pause.circle"
        case .warning: return "exclamationmark.triangle"
        }
    }

    private var healthSymbolColor: Color {
        if let runtime = store.runtime {
            if runtime.isPaused { return DRColor.dim }
            return runtime.isHealthy ? DRColor.good : DRColor.gold
        }
        switch store.healthStatus {
        case .healthy: return DRColor.good
        case .paused: return DRColor.dim
        case .warning: return DRColor.gold
        }
    }

    // MARK: - Top Dismissible Warning Banner (Discovery)

    @ViewBuilder
    private var discoveryWarningBanner: some View {
        if !warningBannerDismissed,
           store.activeSpace == .discovery,
           let runtime = store.runtime,
           !runtime.isHealthy && !runtime.isPaused {
            let message: String = {
                if runtime.messagesPermission == .denied {
                    return "尚未授予完全磁盘访问权限，自动短信采集未开启。"
                }
                if case .offline = runtime.aiHealth {
                    return "本机 oMLX 服务未连接，新来源将暂存待识别队列。"
                }
                if case .modelMissing(let m, _) = runtime.aiHealth {
                    return "本机 oMLX 缺少模型 \(m)。"
                }
                return runtime.lastRuntimeNote
            }()

            discoveryWarningContent(message: message)
        }
    }

    func discoveryWarningContent(message: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(DRFont.footnote)
                .foregroundStyle(DRColor.gold)
            Text(message)
                .font(DRFont.footnote)
                .foregroundStyle(DRColor.gold)
                .lineLimit(2)
            Spacer(minLength: 6)
            Button("查看") {
                showSettings(.operations)
            }
            .buttonStyle(.bordered)
            .controlSize(.mini)

            Button {
                warningBannerDismissed = true
            } label: {
                Image(systemName: "xmark")
                    .font(DRFont.micro.weight(.bold))
                    .foregroundStyle(DRColor.gold)
                    .frame(width: 22, height: 22)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("关闭提示")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(DRColor.sand, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(DRColor.gold.opacity(0.25), lineWidth: 0.75)
                .allowsHitTesting(false)
        }
        .padding(.horizontal, 12)
        .padding(.top, 8)
    }

    // MARK: - Content Column

    private var contentColumnView: some View {
        VStack(spacing: 0) {
            discoveryWarningBanner

            if store.selectedInstitutionKey != nil {
                HStack(spacing: 8) {
                    InstitutionSpaceSwitcherView(store: store)
                    if store.isSelectedInstitutionAirline && isCompactWorkspace {
                        airlineAccountButton
                            .padding(.trailing, 14)
                            .padding(.top, 10)
                    }
                }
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
        .background(DRColor.listBackground)
        .allowsHitTesting(!store.isGlobalSearch)
        .accessibilityHidden(store.isGlobalSearch)
        .overlay {
            ZStack {
                if store.isGlobalSearch {
                    GlobalSearchResultsView(store: store) { holding in
                        editingHolding = IdentifiableHolding(holding: holding)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(DRColor.listBackground)
                    .transition(.opacity)
                }
            }
            .allowsHitTesting(store.isGlobalSearch)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: store.isGlobalSearch)
        }
    }

    private func listRowSeparator(leadingInset: CGFloat, isVisible: Bool) -> some View {
        Rectangle()
            .fill(DRColor.line)
            .frame(height: 1)
            .padding(.leading, leadingInset)
            .padding(.trailing, 18)
            .opacity(isVisible ? 1 : 0)
            .allowsHitTesting(false)
    }

    var discoveryListColumn: some View {
        let groups = store.groupedDiscoveryOffers()
        let hasFilters = store.hasActiveDiscoveryFilters

        return VStack(spacing: 0) {
            DiscoveryFilterHeaderView(store: store)

            ZStack(alignment: .top) {
                if groups.isEmpty {
                    if !store.isSyntheticPreview && store.isEmptyLibrary && store.selectedInstitutionKey == nil && !hasFilters {
                        emptyLibraryOnboardingView
                    } else if hasFilters {
                        WorkspaceEmptyStateView(
                            title: "没有匹配结果",
                            message: "试试调整筛选条件。",
                            systemImage: "line.3.horizontal.decrease",
                            actionTitle: "清除筛选",
                            action: store.resetDiscoveryFilters
                        )
                    } else if store.discoveryScope == .cardApply {
                        let prefix = store.selectedInstitutionName.map { "\($0) · " } ?? ""
                        WorkspaceEmptyStateView(
                            title: "\(prefix)暂无开卡礼活动",
                            message: "新办卡、新开户或新注册会员可参与的活动会单独归类在这里。",
                            systemImage: "creditcard.and.123"
                        )
                    } else if store.discoveryScope == .favorites {
                        WorkspaceEmptyStateView(
                            title: "暂无收藏",
                            message: "在活动详情点星标，即可在这里回看。",
                            systemImage: "star"
                        )
                    } else {
                        let prefix = store.selectedInstitutionName.map { "\($0) · " } ?? ""
                        WorkspaceEmptyStateView(
                            title: "\(prefix)暂无相关优惠",
                            message: "有新记录时会显示在这里。",
                            systemImage: "sparkles",
                            actionTitle: "新建",
                            action: { ui.toolbarPanel = .add }
                        )
                    }
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(groups) { group in
                                Text(group.title)
                                    .font(DRFont.footnoteStrong)
                                    .foregroundStyle(DRColor.dim)
                                    .padding(.horizontal, 18)
                                    .padding(.top, 12)
                                    .padding(.bottom, 5)

                                ForEach(Array(group.items.enumerated()), id: \.element.id) { idx, summary in
                                    let isSelected = store.selectedOfferId == summary.id
                                    let nextSelected = idx + 1 < group.items.count && store.selectedOfferId == group.items[idx + 1].id

                                    DiscoveryOfferRowView(
                                        summary: summary,
                                        store: store,
                                        isSelected: isSelected,
                                        showDateInMeta: store.sortOrder == .byInstitution,
                                        onSelect: { store.selectedOfferId = summary.id },
                                        onEdit: { editOfferId = IdentifiableID(id: summary.id) }
                                    )
                                    .padding(.horizontal, 8)

                                    if idx < group.items.count - 1 {
                                        listRowSeparator(leadingInset: 62, isVisible: !isSelected && !nextSelected)
                                    }
                                }
                            }
                        }
                        .padding(.bottom, 24)
                    }
                    .scrollEdgeEffectStyle(.soft, for: .top)
                    // Reserve space for the system's overlay scrollbar even when it is hidden.
                    .contentMargins(.trailing, Self.listScrollbarGutter, for: .scrollContent)
                }

                // Floating Liquid Glass new-arrival pill (F1, does not displace scroll position)
                if let arrivalId = store.pendingNewArrivalOfferId {
                    let pill = Button {
                        store.acknowledgeNewArrival()
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "arrow.up")
                                .font(DRFont.captionStrong)
                            Text("1 条新活动")
                                .font(DRFont.footnoteStrong)
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)

                    Group {
                        if reduceTransparency {
                            pill
                                .background(DRColor.solid, in: Capsule())
                                .shadow(color: DRColor.solid.opacity(0.30), radius: 10, y: 4)
                        } else {
                            pill
                                .glassEffect(.regular.tint(DRColor.solid).interactive(), in: .capsule)
                        }
                    }
                    .padding(.top, 8)
                    .id(arrivalId)
                }
            }
        }
    }

    private var emptyLibraryOnboardingView: some View {
        VStack(spacing: 12) {
            Image(systemName: "square.stack.3d.up")
                .font(.largeTitle.weight(.light))
                .foregroundStyle(DRColor.dim)
            Text("还没有记录")
                .font(DRFont.sheetTitle)
                .foregroundStyle(DRColor.ink)
            Text("从本机设置数据源，或先手动记录。")
                .font(DRFont.callout)
                .foregroundStyle(DRColor.dim)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 260)

            VStack(spacing: 8) {
                Button("配置来源并开始扫描") {
                    ui.showOnboardingSheet = true
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)

                HStack(spacing: 8) {
                    Button("AI 识别") {
                        ui.showAIRecognize = true
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.regular)

                    Button("添加卡片") {
                        ui.manualCreateKind = .card
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.regular)
                }
            }
            .padding(.top, 4)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    var trackingListColumn: some View {
        let rows = store.filteredTrackedCampaigns()
        let hasFilter = !store.selectedTrackingPhases.isEmpty

        return VStack(spacing: 0) {
            TrackingHeaderControlsView(store: store)
            if store.trackingDisplayMode == .calendar {
                TrackingCalendarView(store: store, showsCompactCells: isCompactWorkspace)
            } else if rows.isEmpty {
                if hasFilter {
                    WorkspaceEmptyStateView(
                        title: "没有匹配结果",
                        message: "试试调整搜索范围或筛选条件。",
                        systemImage: "magnifyingglass",
                        actionTitle: "清除筛选",
                        action: {
                            store.selectedTrackingPhases.removeAll()
                        }
                    )
                } else {
                    let prefix = store.selectedInstitutionName.map { "\($0) · " } ?? ""
                    WorkspaceEmptyStateView(
                        title: "\(prefix)暂无跟踪记录",
                        message: "在优惠详情中加入跟踪，或手动记录。",
                        systemImage: "calendar.badge.checkmark",
                        actionTitle: "新建",
                        action: { ui.manualCreateKind = .tracking }
                    )
                }
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(rows.enumerated()), id: \.element.id) { idx, row in
                            let isSelected = store.selectedTrackedOfferId == row.id
                            let nextSelected = idx + 1 < rows.count && store.selectedTrackedOfferId == rows[idx + 1].id

                            TrackedCampaignRowView(
                                row: row,
                                store: store,
                                isSelected: isSelected,
                                onSelect: {
                                    store.selectTrackingDetail(row.id)
                                },
                                onOpenReminder: { reminderOfferId = IdentifiableID(id: row.id) },
                                onOpenProgress: { progressOfferId = IdentifiableID(id: row.id) },
                                onOpenPriorPeriod: {
                                    store.selectTrackingDetail(row.id, periodKey: row.priorPeriodNote?.periodKey)
                                }
                            )
                            .padding(.horizontal, 8)

                            if idx < rows.count - 1 {
                                listRowSeparator(leadingInset: 56, isVisible: !isSelected && !nextSelected)
                            }
                        }
                    }
                    .padding(.vertical, 6)
                    .padding(.bottom, 20)
                }
                .scrollEdgeEffectStyle(.soft, for: .top)
                .contentMargins(.trailing, Self.listScrollbarGutter, for: .scrollContent)
            }
        }
    }

    var walletListColumn: some View {
        let hasFilter = store.selectedWalletStatus != .current

        return VStack(spacing: 0) {
            WalletHeaderControlsView(
                store: store,
                onOpenManage: { ui.showWalletManageSheet = true }
            )

            if store.walletDisplayMode == .byExpiry {
                let buckets = store.walletExpiryBuckets()
                if buckets.isEmpty {
                    walletEmptyState(hasFilter: hasFilter)
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            ForEach(buckets) { bucket in
                                Text(bucket.title)
                                    .font(DRFont.footnoteStrong)
                                    .foregroundStyle(DRColor.dim)
                                    .padding(.horizontal, 18)
                                    .padding(.top, 12)
                                    .padding(.bottom, 4)

                                ForEach(bucket.rows) { row in
                                    let isSelected = selectedWalletExpiryRowId == row.id || (selectedWalletExpiryRowId == nil && store.selectedWalletRowId?.hasSuffix("::\(row.entitlementID)") == true)
                                    WalletExpiryRowView(
                                        row: row,
                                        store: store,
                                        isSelected: isSelected,
                                        onSelect: {
                                            selectedWalletExpiryRowId = row.id
                                            let holdingId = store.entitlementDetail(entitlementId: row.entitlementID, contextHoldingId: nil)?.linkedHoldings.first?.id ?? "independent"
                                            store.selectedWalletRowId = "\(holdingId)::\(row.entitlementID)"
                                        },
                                        onOpenAirlineMember: { event in
                                            openAirlineAccount(event.entitlementID, focus: event)
                                        }
                                    )
                                    .padding(.horizontal, 8)
                                }
                            }

                            Text("仅列有明确日期的权益与已核实航司日程。随卡有效、待核实日期及登录失效快照请在「按卡片 / 账户」查看。")
                                .font(DRFont.caption)
                                .foregroundStyle(DRColor.dim)
                                .padding(.horizontal, 18)
                                .padding(.top, 12)
                                .padding(.bottom, 20)
                        }
                    }
                    .scrollEdgeEffectStyle(.soft, for: .top)
                    .contentMargins(.trailing, Self.listScrollbarGutter, for: .scrollContent)
                }
            } else {
                let groups = store.filteredWalletCardGroups()
                if groups.isEmpty {
                    walletEmptyState(hasFilter: hasFilter)
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 4) {
                            ForEach(groups) { group in
                                let isCollapsed = collapsedCardIds.contains(group.id)
                                if let holding = group.holding {
                                    WalletCardGroupHeaderBar(
                                        holding: holding,
                                        title: group.title,
                                        subtitle: group.rows.isEmpty ? "\(holding.institution) · 暂无已记录权益" : group.subtitle,
                                        hasRows: !group.rows.isEmpty,
                                        isCollapsed: isCollapsed,
                                        onToggleFold: {
                                            if group.rows.isEmpty {
                                                editingHolding = IdentifiableHolding(holding: holding)
                                            } else if isCollapsed {
                                                collapsedCardIds.remove(group.id)
                                            } else {
                                                collapsedCardIds.insert(group.id)
                                            }
                                        },
                                        onEditProfile: {
                                            editingHolding = IdentifiableHolding(holding: holding)
                                        }
                                    )
                                    .padding(.leading, 10)
                                    .padding(.trailing, 8)
                                    .padding(.top, 6)
                                } else {
                                    Text(group.title)
                                        .font(DRFont.footnoteStrong)
                                        .foregroundStyle(DRColor.dim)
                                        .padding(.horizontal, 18)
                                        .padding(.top, 12)
                                        .padding(.bottom, 4)
                                }

                                if !isCollapsed {
                                    ForEach(group.rows) { row in
                                        let rowKey = "\(group.id)::\(row.entitlement.id)"
                                        let isSelected = store.selectedWalletRowId == rowKey
                                        WalletEntitlementRowView(
                                            row: row,
                                            store: store,
                                            isSelected: isSelected,
                                            onSelect: {
                                                selectedWalletExpiryRowId = nil
                                                store.selectedWalletRowId = rowKey
                                            },
                                            onOpenAirlineMember: { entitlementId in
                                                openAirlineAccount(entitlementId)
                                            }
                                        )
                                        .padding(.horizontal, 8)
                                    }
                                }
                            }
                        }
                        .padding(.top, 4)
                        .padding(.bottom, 24)
                    }
                    .scrollEdgeEffectStyle(.soft, for: .top)
                    .contentMargins(.trailing, Self.listScrollbarGutter, for: .scrollContent)
                }
            }
        }
    }

    @ViewBuilder
    private func walletEmptyState(hasFilter: Bool) -> some View {
        if hasFilter {
            WorkspaceEmptyStateView(
                title: "没有匹配结果",
                message: "试试调整搜索范围或筛选条件。",
                systemImage: "magnifyingglass",
                actionTitle: "清除筛选",
                action: {
                    store.selectedWalletStatus = .current
                }
            )
        } else {
            let prefix = store.selectedInstitutionName.map { "\($0) · " } ?? ""
            WorkspaceEmptyStateView(
                title: "\(prefix)暂无卡片或权益",
                message: "有新记录时会显示在这里。",
                systemImage: "creditcard",
                actionTitle: "新建",
                action: { ui.manualCreateKind = .card }
            )
        }
    }

    // MARK: - Detail Column

    @ViewBuilder
    private var detailColumnView: some View {
        switch store.activeSpace {
        case .discovery:
            if let offerId = store.selectedOfferId {
                OfferDetailView(store: store, offerId: offerId)
                    .id(offerId)
            } else if store.filteredDiscoveryOffers().isEmpty {
                DRColor.paper
            } else {
                Text("未选择项目")
                    .font(DRFont.body)
                    .foregroundStyle(DRColor.dim)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

        case .tracking:
            if let offerId = store.selectedTrackedOfferId {
                TrackingDetailView(
                    store: store,
                    offerId: offerId,
                    focusedPeriodKey: store.trackingPeriodKey,
                    focusedOccurrence: store.trackingOccurrence,
                    onOpenOfferInDiscovery: { targetOfferId in
                        store.openOffer(id: targetOfferId, fromTitle: "跟踪")
                    }
                )
                .id(offerId)
            } else if store.filteredTrackedCampaigns().isEmpty {
                DRColor.paper
            } else {
                Text("未选择项目")
                    .font(DRFont.body)
                    .foregroundStyle(DRColor.dim)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

        case .wallet:
            if let rowId = store.selectedWalletRowId,
               let parsed = parseWalletSelection(rowId) {
                WalletDetailView(
                    store: store,
                    entitlementId: parsed.entitlementId,
                    contextHoldingId: parsed.contextHoldingId,
                    onEditHolding: { holding in
                        editingHolding = IdentifiableHolding(holding: holding)
                    },
                    onOpenAirlineMember: { openAirlineAccount($0) }
                )
                .id(rowId)
            } else if store.filteredWalletCardGroups().isEmpty && store.walletExpiryRows().isEmpty {
                DRColor.paper
            } else {
                Text("未选择项目")
                    .font(DRFont.body)
                    .foregroundStyle(DRColor.dim)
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

// MARK: - Private Shell Helper Views

private struct IdentifiableHolding: Identifiable {
    let holding: HoldingRecord
    var id: String { holding.id }
}

private struct IdentifiableID: Identifiable {
    let id: String
}

private struct SidebarFooterButton<Label: View>: View {
    let action: () -> Void
    let label: Label
    @State private var isHovered = false

    init(action: @escaping () -> Void, @ViewBuilder label: () -> Label) {
        self.action = action
        self.label = label()
    }

    var body: some View {
        Button(action: action) {
            label
                .padding(.horizontal, 10)
                .frame(maxWidth: .infinity, minHeight: 30, alignment: .leading)
                .background(isHovered ? DRColor.hover : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
    }
}

private struct AddMenuRow: View {
    let title: String
    let systemImage: String
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: systemImage)
                    .font(DRFont.callout)
                    .foregroundStyle(DRColor.dim)
                    .frame(width: 24)
                Text(title)
                    .font(DRFont.callout)
                    .foregroundStyle(DRColor.ink)
                Spacer()
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(isHovered ? DRColor.hover : .clear, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
    }
}

private struct WalletCardGroupHeaderBar: View {
    let holding: HoldingRecord
    let title: String
    let subtitle: String
    let hasRows: Bool
    let isCollapsed: Bool
    let onToggleFold: () -> Void
    let onEditProfile: () -> Void
    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 8) {
            Button(action: onToggleFold) {
                HStack(spacing: 9) {
                    IssuerMarkView(issuer: holding.institution, size: 26)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(title)
                            .font(DRFont.calloutStrong)
                            .foregroundStyle(DRColor.ink)
                            .lineLimit(1)
                        Text(subtitle)
                            .font(DRFont.caption)
                            .foregroundStyle(DRColor.dim)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    if hasRows {
                        Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                            .font(DRFont.captionStrong)
                            .foregroundStyle(DRColor.dim)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button("资料", action: onEditProfile)
                .buttonStyle(.bordered)
                .controlSize(.mini)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 8)
        .background(isHovered ? DRColor.line : DRColor.hover, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .onHover { isHovered = $0 }
    }
}

/// Date-range batch reanalysis sheet (D4A, F13).
public struct ReprocessDateRangeSheet: View {
    let store: WorkspaceStore
    @Environment(\.dismiss) private var dismiss

    @State private var startDate: Date
    @State private var endDate: Date
    @State private var errorMessage: String?

    public init(store: WorkspaceStore) {
        let end = Date()
        self.init(store: store, startDate: Calendar.current.date(byAdding: .day, value: -7, to: end) ?? end, endDate: end)
    }

    init(store: WorkspaceStore, startDate: Date, endDate: Date) {
        self.store = store
        _startDate = State(initialValue: startDate)
        _endDate = State(initialValue: endDate)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("按日期重新分析")
                .font(DRFont.sheetTitle)

            Text("对选定日期范围内已采集的原始来源重新排队解析，已手动锁定的字段将保持不变。")
                .font(DRFont.footnote)
                .foregroundStyle(DRColor.dim)

            VStack(alignment: .leading, spacing: 10) {
                DatePicker("开始日期", selection: $startDate, displayedComponents: .date)
                DatePicker("结束日期", selection: $endDate, displayedComponents: .date)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .drElevatedCard(cornerRadius: 12)

            if let errorMessage {
                Text(errorMessage)
                    .font(DRFont.caption)
                    .foregroundStyle(DRColor.danger)
            }

            SheetFooterBar {
                Button("取消") { dismiss() }
                    .buttonStyle(.bordered)
                    .keyboardShortcut(.cancelAction)
                Button("重新排队分析") {
                    do {
                        let count = try store.requeueSourcesInDateRange(from: startDate, to: endDate)
                        store.showToast(count > 0 ? "已将 \(count) 条来源加入重新分析队列" : "该日期范围内暂无可重排来源")
                        dismiss()
                    } catch {
                        errorMessage = error.localizedDescription
                    }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(Calendar.current.compare(startDate, to: endDate, toGranularity: .day) == .orderedDescending)
            }
        }
        .padding(20)
        .frame(width: 400)
    }
}

/// Unified Wallet management sheet (D4A, F16).
public struct WalletManageSheet: View {
    @Bindable var store: WorkspaceStore
    let onOpenCreate: (ManualCreateKind) -> Void
    let onOpenAI: () -> Void
    let onOpenExport: () -> Void
    @Environment(\.dismiss) private var dismiss

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("管理卡包")
                .font(DRFont.sheetTitle)

            Toggle(
                "已完成初始持卡录入（用于判断「不适用」与「待定」）",
                isOn: Binding(
                    get: { store.userProfile.catalogInitialized },
                    set: { store.setCatalogInitialized($0) }
                )
            )
            .font(DRFont.callout)
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .drElevatedCard(cornerRadius: 12)

            VStack(spacing: 4) {
                AddMenuRow(title: "AI 识别银行卡 / 权益截图", systemImage: "sparkles") { onOpenAI() }
                AddMenuRow(title: "手动添加银行卡", systemImage: "creditcard") { onOpenCreate(.card) }
                AddMenuRow(title: "手动添加航司 / 会员账户", systemImage: "person.crop.circle") { onOpenCreate(.account) }
                AddMenuRow(title: "手动添加独立权益 / 券码", systemImage: "wallet.bifold") { onOpenCreate(.entitlement) }
                AddMenuRow(title: "导出本地资料库（JSON / Markdown）", systemImage: "square.and.arrow.up") { onOpenExport() }
            }

            SheetFooterBar {
                Button("完成") { dismiss() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 400)
    }
}

/// Two-step progressive onboarding setup sheet (D4A, F16).
public struct OnboardingSetupSheet: View {
    let store: WorkspaceStore
    @Environment(\.dismiss) private var dismiss
    @State private var step: Int

    init(store: WorkspaceStore, step: Int = 1) {
        self.store = store
        _step = State(initialValue: step)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(step == 1 ? "开始使用 Rewards Filter" : "配置本机数据源与模型")
                .font(DRFont.sheetTitle)

            if step == 1 {
                Text("所有数据与识别均在你的 Mac 本机运行。可立即授权短信全量扫描，或先进入工作区手动录入卡片与活动。")
                    .font(DRFont.callout)
                    .foregroundStyle(DRColor.dim)

                SheetFooterBar {
                    Button("先进入工作区") { dismiss() }
                        .buttonStyle(.bordered)
                        .keyboardShortcut(.cancelAction)
                    Button("配置数据源并扫描") { step = 2 }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                }
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("macOS 信息（SMS / iMessage）")
                                .font(DRFont.calloutStrong)
                            Text("本地只读 ~/Library/Messages/chat.db")
                                .font(DRFont.caption)
                                .foregroundStyle(DRColor.dim)
                        }
                        Spacer()
                        if let runtime = store.runtime, runtime.messagesPermission != .authorized {
                            Button("打开系统设置") {
                                runtime.openFullDiskAccessSettings()
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        } else {
                            SemanticTag("已授权", tone: .positive)
                        }
                    }
                    .padding(12)
                    .drElevatedCard(cornerRadius: 12)

                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("本机 oMLX 混合模型")
                                .font(DRFont.calloutStrong)
                            Text("d3-flash-oQ4e + Qwen3.5-4B-8bit · 可在设置启用高速回扫")
                                .font(DRFont.caption)
                                .foregroundStyle(DRColor.dim)
                        }
                        Spacer()
                        if let runtime = store.runtime {
                            SemanticTag(runtime.aiHealth.isReady ? "已就绪" : "未连接", tone: runtime.aiHealth.isReady ? .positive : .warning)
                        }
                    }
                    .padding(12)
                    .drElevatedCard(cornerRadius: 12)
                }

                SheetFooterBar(leading: {
                    Button("取消") { dismiss() }
                        .buttonStyle(.bordered)
                        .keyboardShortcut(.cancelAction)
                }) {
                    Button("上一步") { step = 1 }
                        .buttonStyle(.bordered)
                    Button("开始扫描") {
                        store.startOneTimeInitialBackfill()
                        dismiss()
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(20)
        .frame(width: 460)
    }
}

/// Content of the system menu bar companion window (F13, F16).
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

    private var healthSymbolName: String {
        if let runtime = store.runtime {
            if runtime.isPaused { return "pause.circle" }
            return runtime.isHealthy ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
        }
        switch store.healthStatus {
        case .healthy: return "checkmark.circle.fill"
        case .paused: return "pause.circle"
        case .warning: return "exclamationmark.triangle.fill"
        }
    }

    private var healthSymbolColor: Color {
        if let runtime = store.runtime {
            if runtime.isPaused { return DRColor.dim }
            return runtime.isHealthy ? DRColor.good : DRColor.gold
        }
        switch store.healthStatus {
        case .healthy: return DRColor.good
        case .paused: return DRColor.dim
        case .warning: return DRColor.gold
        }
    }

    public var body: some View {
        let pending = store.pendingProjection()
        let flags = store.flaggedErrorCounts()

        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Rewards Filter")
                        .font(DRFont.subheadlineStrong)
                        .foregroundStyle(DRColor.ink)
                    Text("关闭主窗口后仍在后台运行")
                        .font(DRFont.caption)
                        .foregroundStyle(DRColor.dim)
                }
                Spacer()
                Button(store.isRecognitionPaused ? "继续" : "暂停") {
                    store.toggleRecognitionPaused()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            HStack(spacing: 8) {
                Button {
                    onOpenAI()
                } label: {
                    Label("AI 识别", systemImage: "sparkles")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)

                Button {
                    onOpenSettings(.consumed)
                } label: {
                    Label(flags.total > 0 ? "错例 \(flags.total)" : "已消费", systemImage: "flag")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)
            }

            Divider()

            if pending.isEmpty {
                Text("未来 7 天暂无待办行动项。")
                    .font(DRFont.footnote)
                    .foregroundStyle(DRColor.dim)
                    .padding(.vertical, 4)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("近期行动")
                            .font(DRFont.captionStrong)
                            .foregroundStyle(DRColor.dim)
                        Spacer()
                        Text("\(pending.badgeCount) 项")
                            .font(DRFont.caption)
                            .foregroundStyle(DRColor.dim)
                            .monospacedDigit()
                    }
                    ForEach(pending.expiryItems.prefix(2)) { item in
                        Button {
                            onSelectEntitlement(item.eventIdentity.targetRecordID)
                        } label: {
                            HStack(spacing: 8) {
                                IssuerMarkView(issuer: item.issuer, size: 20)
                                Text(item.title)
                                    .font(DRFont.footnote.weight(.medium))
                                    .foregroundStyle(DRColor.ink)
                                    .lineLimit(1)
                                Spacer()
                                Text(item.dueDisplay)
                                    .font(DRFont.caption)
                                    .foregroundStyle(DRColor.gold)
                                    .monospacedDigit()
                            }
                            .padding(.vertical, 3)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    ForEach(pending.deadlineItems.prefix(2)) { item in
                        Button {
                            onSelectOffer(item.eventIdentity.targetRecordID)
                        } label: {
                            HStack(spacing: 8) {
                                IssuerMarkView(issuer: item.issuer, size: 20)
                                Text(item.title)
                                    .font(DRFont.footnote.weight(.medium))
                                    .foregroundStyle(DRColor.ink)
                                    .lineLimit(1)
                                Spacer()
                                Text(item.dueDisplay)
                                    .font(DRFont.caption)
                                    .foregroundStyle(DRColor.accent)
                                    .monospacedDigit()
                            }
                            .padding(.vertical, 3)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            Divider()

            HStack {
                Button {
                    onOpenSettings(.operations)
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: healthSymbolName)
                            .font(DRFont.caption)
                            .foregroundStyle(healthSymbolColor)
                        Text(store.runtime?.sidebarHealthHeadline ?? store.healthStatus.label)
                            .font(DRFont.caption.weight(.medium))
                            .foregroundStyle(DRColor.dim)
                            .lineLimit(1)
                    }
                }
                .buttonStyle(.plain)
                Spacer()
                Button("设置…") { onOpenSettings(.operations) }
                    .font(DRFont.captionStrong)
                    .foregroundStyle(DRColor.accent)
                    .buttonStyle(.plain)
            }
        }
        .padding(14)
    }
}
