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
    public var showAddPopover = false
    public var manualCreateKind: ManualCreateKind? = nil
    public var showMenuBarPopover = false
    public var showReprocessSheet = false
    public var showWalletManageSheet = false
    public var showOnboardingSheet = false
    public var focusSearchTrigger: Int = 0

    public init() {}

    public func openSettings(_ tab: SettingsTab) {
        settingsTab = tab
        showSettings = true
    }

    public func closeAllModals() {
        showSettings = false
        showAIRecognize = false
        showAddPopover = false
        manualCreateKind = nil
        showMenuBarPopover = false
        showReprocessSheet = false
        showWalletManageSheet = false
        showOnboardingSheet = false
    }
}

/// Three-column adaptive single-Mac workspace shell aligned 1:1 with `docs/design/index.html`.
public struct MacRootView: View {
    @Bindable var store: WorkspaceStore
    @Bindable var ui: PreviewUIActions

    @State private var showPendingPopover = false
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
    @State private var focusedTrackingPeriodKey: String?
    @State private var warningBannerDismissed = false
    @FocusState private var isSearchFocused: Bool

    public init(store: WorkspaceStore, ui: PreviewUIActions) {
        self.store = store
        self.ui = ui
    }

    private var isCalendarWideMode: Bool {
        !store.isGlobalSearch && store.activeSpace == .tracking && store.trackingDisplayMode == .calendar
    }

    public var body: some View {
        NavigationSplitView {
            sidebarView
        } content: {
            contentColumnView
                .overlay(alignment: .top) { workspaceHeaderSeparator }
                .navigationSplitViewColumnWidth(
                    min: isCalendarWideMode ? 430 : 330,
                    ideal: isCalendarWideMode ? 500 : 400,
                    max: isCalendarWideMode ? 600 : 490
                )
        } detail: {
            detailColumnView
                .background(DRColor.paper)
                .overlay(alignment: .top) { workspaceHeaderSeparator }
        }
        .navigationTitle("")
        .toolbar { workspaceToolbar }
        .onChange(of: ui.focusSearchTrigger) { _, _ in
            isSearchFocused = true
        }
        .onKeyPress(.escape) {
            if store.isGlobalSearch {
                store.isGlobalSearch = false
                isSearchFocused = false
                return .handled
            }
            if isSearchFocused && !store.searchQuery.isEmpty {
                store.searchQuery = ""
                return .handled
            }
            if store.canNavigateBack {
                store.navigateBack()
                return .handled
            }
            return .ignored
        }
        .sheet(isPresented: $ui.showSettings) {
            SettingsSplitView(
                store: store,
                activeTab: $ui.settingsTab,
                onOpenOffer: { offerId in
                    ui.showSettings = false
                    store.openOffer(id: offerId, fromTitle: "设置")
                },
                onOpenReprocess: {
                    ui.showSettings = false
                    ui.showReprocessSheet = true
                },
                onOpenOnboarding: {
                    ui.showSettings = false
                    ui.showOnboardingSheet = true
                },
                onOpenAI: {
                    ui.showSettings = false
                    ui.showAIRecognize = true
                },
                onOpenManualCreate: { kind in
                    ui.showSettings = false
                    ui.manualCreateKind = kind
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
                    ui.openSettings(.walletExport)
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
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.easeInOut(duration: 0.18), value: store.activeToast?.id)
    }

    private var workspaceHeaderSeparator: some View {
        Rectangle().fill(DRColor.line).frame(height: 1).allowsHitTesting(false)
    }

    @ToolbarContentBuilder
    private var workspaceToolbar: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            workspaceToolbarTitle
                .padding(.leading, 14)
        }
        .sharedBackgroundVisibility(.hidden)

        ToolbarItem(placement: .automatic) {
            workspaceToolbarControls(focus: $isSearchFocused, pendingIsPresented: $showPendingPopover)
                .padding(.trailing, 14)
        }
        .sharedBackgroundVisibility(.hidden)
    }

    func workspaceToolbarControls(focus: FocusState<Bool>.Binding, pendingIsPresented: Binding<Bool>) -> some View {
        HStack(spacing: 12) {
            inlineSearchToolbarControl(focus: focus)
            toolbarActions(pendingIsPresented: pendingIsPresented)
        }
    }

    var workspaceToolbarTitle: some View {
        HStack(spacing: 12) {
            if store.canNavigateBack {
                Button {
                    store.navigateBack()
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(DRColor.dim)
                        .frame(width: 28, height: 28)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help(store.backButtonTitle)
                .accessibilityLabel(store.backButtonTitle)
            }

            Text(store.currentNavigationTitle())
                .accessibilityIdentifier("workspace.toolbar.title")
                .font(.system(size: 19, weight: .semibold))
                .tracking(-0.4)
                .foregroundStyle(DRColor.ink)
                .lineLimit(1)

            if store.isSelectedInstitutionAirline {
                airlineToolbarButton
            }
        }
    }

    func toolbarActions(pendingIsPresented: Binding<Bool>) -> some View {
        HStack(spacing: 2) {
            pendingToolbarButton(isPresented: pendingIsPresented)

            // Unified `+` New Popover (`AI 识别` + 5 manual entry types)
            Button {
                ui.showAddPopover.toggle()
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 14.5, weight: .semibold))
                    .foregroundStyle(DRColor.ink)
                    .frame(width: 30, height: 30)
            }
            .buttonStyle(.plain)
            .help("新建或 AI 识别 (⌘N / ⌘I)")
            .popover(isPresented: $ui.showAddPopover, arrowEdge: .bottom) {
                addNewPopoverContent
            }

            moreToolbarMenu
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 2)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(DRColor.line, lineWidth: 1))
    }

    private func pendingToolbarButton(isPresented: Binding<Bool>) -> some View {
        // Pending Actions popover trigger (checklist + floating counter badge)
        Button {
            isPresented.wrappedValue.toggle()
        } label: {
            ZStack(alignment: .topTrailing) {
                Image(systemName: "checklist")
                    .font(.system(size: 14.5, weight: .medium))
                    .foregroundStyle(DRColor.ink)
                    .frame(width: 30, height: 30)
                if store.pendingBadgeCount > 0 {
                    Text("\(store.pendingBadgeCount)")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.white)
                        .monospacedDigit()
                        .padding(.horizontal, 4)
                        .frame(minWidth: 16, minHeight: 16)
                        .background(DRColor.solid, in: Capsule())
                        .overlay(Capsule().strokeBorder(DRColor.paper, lineWidth: 1))
                        .offset(x: 4, y: -2)
                }
            }
        }
        .buttonStyle(.plain)
        .help("待办汇总（未来 7 天）")
        .accessibilityLabel("待办汇总")
        .accessibilityIdentifier("workspace.pending")
        .popover(isPresented: isPresented, arrowEdge: .bottom) {
            PendingPanelView(
                store: store,
                onSelectOffer: { offerId in
                    isPresented.wrappedValue = false
                    store.openOffer(id: offerId, fromTitle: "待办汇总")
                },
                onSelectTrackedOffer: { offerId, periodKey in
                    isPresented.wrappedValue = false
                    focusedTrackingPeriodKey = periodKey
                    store.openTrackedOffer(id: offerId, fromTitle: "待办汇总")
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
            .frame(width: 400, height: 520)
        }

    }

    private var moreToolbarMenu: some View {
        // `···` More menu
        Menu {
            Button {
                ui.openSettings(.consumed)
            } label: {
                let count = store.flaggedErrorCounts().total
                Label(count > 0 ? "已消费信息 · \(count) 错例" : "已消费信息", systemImage: "flag")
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
                Label("导出数据", systemImage: "square.and.arrow.up")
            }

            Button {
                ui.showReprocessSheet = true
            } label: {
                Label("按日期重新分析…", systemImage: "arrow.trianglehead.2.counterclockwise")
            }

            Divider()

            Button {
                ui.showMenuBarPopover = true
            } label: {
                Label("菜单栏伴随窗口", systemImage: "menubar.rectangle")
            }

            if store.isSyntheticPreview {
                Divider()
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
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(DRColor.ink)
                .frame(width: 30, height: 30)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .help("更多")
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

    // MARK: - Airline Toolbar Pill (`会员账户 ⌄` or `+ 添加会籍`)

    @ViewBuilder
    private var airlineToolbarButton: some View {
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
            .menuStyle(.borderlessButton)
        } else if accounts.isEmpty {
            Button {
                ui.manualCreateKind = .account
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "plus")
                        .font(.system(size: 11, weight: .semibold))
                    Text("添加会籍")
                        .font(.system(size: 12.5, weight: .medium))
                }
                .foregroundStyle(DRColor.accent)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(DRColor.tint, in: Capsule())
            }
            .buttonStyle(.plain)
        } else {
            Button {
                airlinePopoverAccountId = nil
                airlinePopoverFocus = nil
                showAirlinePopover.toggle()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "person.crop.circle")
                        .font(.system(size: 13.5, weight: .medium))
                    Text("会员账户")
                        .font(.system(size: 12.5, weight: .medium))
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9.5, weight: .semibold))
                }
                .foregroundStyle(DRColor.accent)
                .padding(.horizontal, 11)
                .padding(.vertical, 5)
                .background(showAirlinePopover ? DRColor.tint : DRColor.hover, in: Capsule())
            }
            .buttonStyle(.plain)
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
                .frame(width: 404, height: 500)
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

    // MARK: - Inline Search Capsule + In-Place Global Pill

    func inlineSearchToolbarControl(focus: FocusState<Bool>.Binding) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(store.isGlobalSearch ? DRColor.accent : DRColor.dim)

            TextField(
                store.isGlobalSearch ? "全局搜索 发现 / 跟踪 / 卡包…" : "筛选\(store.currentNavigationTitle())…",
                text: $store.searchQuery
            )
            .textFieldStyle(.plain)
            .font(.system(size: 13))
            .focused(focus)
            .accessibilityIdentifier("workspace.search.field")
            .frame(maxWidth: .infinity)

            if !store.searchQuery.isEmpty {
                Button {
                    store.searchQuery = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(DRColor.dim)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清空搜索")
            }

            Button {
                store.toggleGlobalSearch()
                if store.isGlobalSearch {
                    focus.wrappedValue = true
                }
            } label: {
                Text("全局")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(store.isGlobalSearch ? .white : DRColor.accent)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 3.5)
                    .background(store.isGlobalSearch ? DRColor.solid : DRColor.tint, in: Capsule())
            }
            .buttonStyle(.plain)
            .help("原位切换全局搜索 (⌘K / Esc 退出)")
        }
        .padding(.leading, 11)
        .padding(.trailing, 5)
        .frame(width: 236, height: 36)
        .background {
            Capsule().fill(store.isGlobalSearch || focus.wrappedValue ? DRColor.paper : DRColor.hover)
                .overlay {
                    if store.isGlobalSearch { Capsule().fill(DRColor.tint.opacity(0.58)) }
                }
        }
        .overlay(
            Capsule()
                .strokeBorder(
                    store.isGlobalSearch || focus.wrappedValue ? DRColor.accent : DRColor.line,
                    lineWidth: 1
                )
        )
        .shadow(color: store.isGlobalSearch ? DRColor.accent.opacity(0.16) : .clear, radius: 4)
    }

    // MARK: - Unified `+` New Popover

    var addNewPopoverContent: some View {
        VStack(alignment: .leading, spacing: 3) {
            Button {
                ui.showAddPopover = false
                ui.showAIRecognize = true
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(DRColor.accent)
                        .frame(width: 24)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("AI 识别")
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(DRColor.ink)
                        Text("粘贴文字、链接或活动截图")
                            .font(.system(size: 11.5))
                            .foregroundStyle(DRColor.dim)
                    }
                    Spacer()
                    Text("⌘I")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(DRColor.dim)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(DRColor.tint.opacity(0.55), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("workspace.create.ai")

            Divider().padding(.vertical, 4)

            ForEach(ManualCreateKind.allCases) { kind in
                AddMenuRow(title: kind.shortMenuTitle, systemImage: kind.systemImage) {
                    ui.showAddPopover = false
                    ui.manualCreateKind = kind
                }
            }
        }
        .padding(10)
        .frame(width: 246)
    }

    // MARK: - Sidebar (Clean Design-Parity Layout)

    private var sidebarView: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    // Primary spaces (NO section header, NO counts, accent icons, 11pt rounded active pill)
                    ForEach(PrimarySpace.allCases) { space in
                        let isSelected = store.selectedSpace == space && store.selectedInstitutionKey == nil
                        SidebarNavButton(
                            isSelected: isSelected,
                            height: 36
                        ) {
                            store.openSpace(space)
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: space.systemImage)
                                    .font(.system(size: 16, weight: .medium))
                                    .foregroundStyle(DRColor.accent)
                                    .frame(width: 20)
                                Text(space.title)
                                    .font(.system(size: 14, weight: isSelected ? .semibold : .medium))
                                    .foregroundStyle(isSelected ? DRColor.accent : DRColor.ink)
                                Spacer()
                            }
                        }
                    }

                    // Collapsible institution groups (right-aligned chevron, 19pt logos, NO counts)
                    ForEach(store.institutionGroups()) { group in
                        let isExpanded = expandedGroups.contains(group.id)
                        Button {
                            withAnimation(.easeInOut(duration: 0.14)) {
                                if isExpanded {
                                    expandedGroups.remove(group.id)
                                } else {
                                    expandedGroups.insert(group.id)
                                }
                            }
                        } label: {
                            HStack {
                                Text(group.title)
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(DRColor.dim)
                                Spacer()
                                Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundStyle(DRColor.dim)
                            }
                            .padding(.horizontal, 11)
                            .padding(.top, 16)
                            .padding(.bottom, 5)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        if isExpanded {
                            ForEach(group.items) { item in
                                let isSelected = store.selectedInstitutionKey == item.key
                                SidebarNavButton(
                                    isSelected: isSelected,
                                    height: 32
                                ) {
                                    store.openInstitution(item.key)
                                } label: {
                                    HStack(spacing: 9) {
                                        IssuerMarkView(issuer: item.key, size: 19)
                                        Text(item.name)
                                            .font(.system(size: 13.5, weight: isSelected ? .semibold : .regular))
                                            .foregroundStyle(isSelected ? DRColor.accent : DRColor.ink)
                                            .lineLimit(1)
                                        Spacer()
                                    }
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 10)
            }

            // Vertical .sidefoot: full-width Settings row + hairline + full-width Health status row
            VStack(spacing: 0) {
                SidebarNavButton(isSelected: false, height: 35) {
                    ui.openSettings(.operations)
                } label: {
                    HStack(spacing: 9) {
                        Image(systemName: "gearshape")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(DRColor.accent)
                            .frame(width: 20)
                        Text("设置")
                            .font(.system(size: 13.5, weight: .medium))
                            .foregroundStyle(DRColor.ink)
                        Spacer()
                    }
                }
                .help("打开设置 (⌘,)")

                Rectangle()
                    .fill(DRColor.line)
                    .frame(height: 1)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)

                SidebarNavButton(isSelected: false, height: 33) {
                    ui.openSettings(.operations)
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: healthSymbolName)
                            .font(.system(size: 13.5, weight: .medium))
                            .foregroundStyle(healthSymbolColor)
                            .frame(width: 20)
                        Text(store.runtime?.sidebarHealthHeadline ?? store.healthStatus.label)
                            .font(.system(size: 12))
                            .foregroundStyle(DRColor.dim)
                            .lineLimit(1)
                        Spacer()
                    }
                }
                .help("查看 Mac 运行状态")
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 10)
            .padding(.top, 4)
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
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 13))
                .foregroundStyle(DRColor.gold)
            Text(message)
                .font(.system(size: 12.5))
                .foregroundStyle(DRColor.gold)
                .lineLimit(1)
            Spacer()
            Button("查看") {
                ui.openSettings(.operations)
            }
            .font(.system(size: 12.5, weight: .semibold))
            .foregroundStyle(DRColor.gold)
            .buttonStyle(.plain)

            Button {
                warningBannerDismissed = true
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(DRColor.gold)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(DRColor.sand)
    }

    // MARK: - Content Column

    @ViewBuilder
    private var contentColumnView: some View {
        if store.isGlobalSearch {
            GlobalSearchResultsView(
                store: store,
                onEditHolding: { holding in
                    editingHolding = IdentifiableHolding(holding: holding)
                }
            )
        } else {
            VStack(spacing: 0) {
                discoveryWarningBanner

                if store.selectedInstitutionKey != nil {
                    InstitutionSpaceSwitcherView(store: store)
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
        }
    }

    private var discoveryListColumn: some View {
        let groups = store.groupedDiscoveryOffers()
        let extraCount = store.additionalDiscoveryMatchesCount()
        let hasFilters = store.hasActiveDiscoveryFilters || !store.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        return VStack(spacing: 0) {
            DiscoveryFilterHeaderView(store: store)

            ZStack(alignment: .top) {
                if groups.isEmpty {
                    if !store.isSyntheticPreview && store.isEmptyLibrary && store.selectedInstitutionKey == nil && !hasFilters {
                        emptyLibraryOnboardingView
                    } else if hasFilters {
                        WorkspaceEmptyStateView(
                            title: "没有匹配结果",
                            message: "试试调整搜索范围或筛选条件。",
                            systemImage: "magnifyingglass",
                            actionTitle: "清除筛选",
                            action: {
                                store.searchQuery = ""
                                store.resetDiscoveryFilters()
                            }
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
                            actionTitle: "新建",
                            action: { ui.showAddPopover = true }
                        )
                    }
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            if extraCount > 0 {
                                Button {
                                    store.discoverySearchExpanded = true
                                } label: {
                                    Text("发现里另有 \(extraCount) 条匹配 · 展开")
                                        .font(.system(size: 12.5, weight: .semibold))
                                        .foregroundStyle(DRColor.accent)
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 9)
                                        .background(DRColor.tint, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                                }
                                .buttonStyle(.plain)
                                .padding(.horizontal, 12)
                                .padding(.bottom, 8)
                            } else if store.discoverySearchExpanded {
                                Button {
                                    store.discoverySearchExpanded = false
                                } label: {
                                    Text("已扩展到发现 · 返回收藏")
                                        .font(.system(size: 12.5, weight: .semibold))
                                        .foregroundStyle(DRColor.accent)
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 9)
                                        .background(DRColor.tint, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                                }
                                .buttonStyle(.plain)
                                .padding(.horizontal, 12)
                                .padding(.bottom, 8)
                            }

                            ForEach(groups) { group in
                                Text(group.title)
                                    .font(.system(size: 12.5, weight: .semibold))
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

                                    if idx < group.items.count - 1 && !isSelected && !nextSelected {
                                        Rectangle()
                                            .fill(DRColor.line)
                                            .frame(height: 1)
                                            .padding(.leading, 62)
                                            .padding(.trailing, 18)
                                    }
                                }
                            }
                        }
                        .padding(.bottom, 24)
                    }
                }

                // Floating new-arrival pill (does not displace scroll position!)
                if let arrivalId = store.pendingNewArrivalOfferId {
                    Button {
                        store.acknowledgeNewArrival()
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "arrow.up")
                                .font(.system(size: 12, weight: .bold))
                            Text("1 条新活动")
                                .font(.system(size: 12.5, weight: .semibold))
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .background(DRColor.solid, in: Capsule())
                        .shadow(color: DRColor.solid.opacity(0.32), radius: 10, y: 4)
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 8)
                    .id(arrivalId)
                }
            }
        }
    }

    private var emptyLibraryOnboardingView: some View {
        VStack(spacing: 12) {
            Image(systemName: "square.stack.3d.up")
                .font(.system(size: 28, weight: .light))
                .foregroundStyle(DRColor.dim)
            Text("还没有记录")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(DRColor.ink)
            Text("从本机设置数据源，或先手动记录。")
                .font(.system(size: 13))
                .foregroundStyle(DRColor.dim)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 260)

            VStack(spacing: 8) {
                Button("配置来源并开始扫描") {
                    ui.showOnboardingSheet = true
                }
                .buttonStyle(.drPrimary)

                HStack(spacing: 8) {
                    Button("AI 识别") {
                        ui.showAIRecognize = true
                    }
                    .buttonStyle(.drSecondary)

                    Button("添加卡片") {
                        ui.manualCreateKind = .card
                    }
                    .buttonStyle(.drSecondary)
                }
            }
            .padding(.top, 4)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var trackingListColumn: some View {
        let rows = store.filteredTrackedCampaigns()
        let hasFilter = !store.selectedTrackingPhases.isEmpty || !store.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        return VStack(spacing: 0) {
            TrackingHeaderControlsView(store: store)
            if store.trackingDisplayMode == .calendar {
                TrackingCalendarView(
                    store: store,
                    onSelectEventOffer: { offerId, periodKey in
                        store.selectedTrackedOfferId = offerId
                        focusedTrackingPeriodKey = periodKey
                    }
                )
            } else if rows.isEmpty {
                if hasFilter {
                    WorkspaceEmptyStateView(
                        title: "没有匹配结果",
                        message: "试试调整搜索范围或筛选条件。",
                        systemImage: "magnifyingglass",
                        actionTitle: "清除筛选",
                        action: {
                            store.searchQuery = ""
                            store.selectedTrackingPhases.removeAll()
                        }
                    )
                } else {
                    let prefix = store.selectedInstitutionName.map { "\($0) · " } ?? ""
                    WorkspaceEmptyStateView(
                        title: "\(prefix)暂无跟踪记录",
                        message: "在优惠详情中加入跟踪，或手动记录。",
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
                                    store.selectedTrackedOfferId = row.id
                                    focusedTrackingPeriodKey = nil
                                },
                                onOpenReminder: { reminderOfferId = IdentifiableID(id: row.id) },
                                onOpenProgress: { progressOfferId = IdentifiableID(id: row.id) },
                                onOpenPriorPeriod: {
                                    store.selectedTrackedOfferId = row.id
                                    focusedTrackingPeriodKey = row.priorPeriodNote?.periodKey
                                }
                            )
                            .padding(.horizontal, 8)

                            if idx < rows.count - 1 && !isSelected && !nextSelected {
                                Rectangle()
                                    .fill(DRColor.line)
                                    .frame(height: 1)
                                    .padding(.leading, 56)
                                    .padding(.trailing, 18)
                            }
                        }
                    }
                    .padding(.vertical, 6)
                    .padding(.bottom, 20)
                }
            }
        }
    }

    private var walletListColumn: some View {
        let hasFilter = store.selectedWalletStatus != .current || !store.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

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
                                    .font(.system(size: 12.5, weight: .semibold))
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
                                .font(.system(size: 12))
                                .foregroundStyle(DRColor.dim)
                                .padding(.horizontal, 18)
                                .padding(.top, 12)
                                .padding(.bottom, 20)
                        }
                    }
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
                                    .padding(.horizontal, 10)
                                    .padding(.top, 6)
                                } else {
                                    Text(group.title)
                                        .font(.system(size: 12.5, weight: .semibold))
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
                    store.searchQuery = ""
                    store.selectedWalletStatus = .current
                }
            )
        } else {
            let prefix = store.selectedInstitutionName.map { "\($0) · " } ?? ""
            WorkspaceEmptyStateView(
                title: "\(prefix)暂无卡片或权益",
                message: "有新记录时会显示在这里。",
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
            } else if store.filteredDiscoveryOffers().isEmpty {
                DRColor.paper
            } else {
                Text("未选择项目")
                    .font(.system(size: 14))
                    .foregroundStyle(DRColor.dim)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

        case .tracking:
            if let offerId = store.selectedTrackedOfferId {
                TrackingDetailView(
                    store: store,
                    offerId: offerId,
                    focusedPeriodKey: focusedTrackingPeriodKey,
                    onOpenOfferInDiscovery: { targetOfferId in
                        store.openOffer(id: targetOfferId, fromTitle: "跟踪")
                    }
                )
            } else if store.filteredTrackedCampaigns().isEmpty {
                DRColor.paper
            } else {
                Text("未选择项目")
                    .font(.system(size: 14))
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
            } else if store.filteredWalletCardGroups().isEmpty && store.walletExpiryRows().isEmpty {
                DRColor.paper
            } else {
                Text("未选择项目")
                    .font(.system(size: 14))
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

private struct SidebarNavButton<Label: View>: View {
    let isSelected: Bool
    let height: CGFloat
    let action: () -> Void
    let label: Label
    @State private var isHovered = false

    init(isSelected: Bool, height: CGFloat, action: @escaping () -> Void, @ViewBuilder label: () -> Label) {
        self.isSelected = isSelected
        self.height = height
        self.action = action
        self.label = label()
    }

    var body: some View {
        Button(action: action) {
            label
                .padding(.horizontal, 11)
                .frame(maxWidth: .infinity, minHeight: height, alignment: .leading)
                .background(
                    isSelected ? DRColor.tint : (isHovered ? DRColor.hover : .clear),
                    in: RoundedRectangle(cornerRadius: 11, style: .continuous)
                )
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
                    .font(.system(size: 14))
                    .foregroundStyle(DRColor.dim)
                    .frame(width: 24)
                Text(title)
                    .font(.system(size: 13.5))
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
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(DRColor.ink)
                            .lineLimit(1)
                        Text(subtitle)
                            .font(.system(size: 11.5))
                            .foregroundStyle(DRColor.dim)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    if hasRows {
                        Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(DRColor.dim)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button("资料", action: onEditProfile)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(DRColor.accent)
                .buttonStyle(.plain)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 8)
        .background(isHovered ? DRColor.line : DRColor.hover, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
        .onHover { isHovered = $0 }
    }
}

/// Date-range batch reanalysis sheet matching `reprocess` in `docs/design/panels.js`.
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
            HStack {
                Text("按日期重新分析")
                    .font(.system(size: 17, weight: .semibold))
                Spacer()
                CircularIconButton(systemImage: "xmark", help: "关闭") { dismiss() }
            }

            Text("对选定日期范围内已采集的原始来源重新排队解析，已手动锁定的字段将保持不变。")
                .font(.system(size: 12.5))
                .foregroundStyle(DRColor.dim)

            VStack(spacing: 10) {
                DatePicker("开始日期", selection: $startDate, displayedComponents: .date)
                DatePicker("结束日期", selection: $endDate, displayedComponents: .date)
            }
            .padding(12)
            .background(DRColor.page, in: RoundedRectangle(cornerRadius: 12, style: .continuous))

            if let errorMessage {
                Text(errorMessage)
                    .font(.system(size: 12))
                    .foregroundStyle(DRColor.danger)
            }

            HStack {
                Button("取消") { dismiss() }
                    .buttonStyle(.drNeutral)
                Spacer()
                Button("重新排队分析") {
                    do {
                        let count = try store.requeueSourcesInDateRange(from: startDate, to: endDate)
                        store.showToast(count > 0 ? "已将 \(count) 条来源加入重新分析队列" : "该日期范围内暂无可重排来源")
                        dismiss()
                    } catch {
                        errorMessage = error.localizedDescription
                    }
                }
                .buttonStyle(.drPrimary)
                .disabled(Calendar.current.compare(startDate, to: endDate, toGranularity: .day) == .orderedDescending)
            }
        }
        .padding(20)
        .frame(width: 400)
        .background(DRColor.paper)
    }
}

/// Unified Wallet management sheet matching `manage` in `docs/design/panels.js`.
public struct WalletManageSheet: View {
    @Bindable var store: WorkspaceStore
    let onOpenCreate: (ManualCreateKind) -> Void
    let onOpenAI: () -> Void
    let onOpenExport: () -> Void
    @Environment(\.dismiss) private var dismiss

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("管理卡包")
                    .font(.system(size: 17, weight: .semibold))
                Spacer()
                CircularIconButton(systemImage: "xmark", help: "关闭") { dismiss() }
            }

            Toggle(
                "已完成初始持卡录入（用于自动判断「不适用」与「待定」）",
                isOn: Binding(
                    get: { store.userProfile.catalogInitialized },
                    set: { store.setCatalogInitialized($0) }
                )
            )
            .font(.system(size: 13))
            .padding(12)
            .background(DRColor.page, in: RoundedRectangle(cornerRadius: 12, style: .continuous))

            VStack(spacing: 4) {
                AddMenuRow(title: "AI 识别银行卡 / 权益截图", systemImage: "sparkles") { onOpenAI() }
                AddMenuRow(title: "手动添加银行卡", systemImage: "creditcard") { onOpenCreate(.card) }
                AddMenuRow(title: "手动添加航司 / 会员账户", systemImage: "person.crop.circle") { onOpenCreate(.account) }
                AddMenuRow(title: "手动添加独立权益 / 券码", systemImage: "wallet.bifold") { onOpenCreate(.entitlement) }
                AddMenuRow(title: "导出本地资料库（JSON / Markdown）", systemImage: "square.and.arrow.up") { onOpenExport() }
            }
        }
        .padding(20)
        .frame(width: 390)
        .background(DRColor.paper)
    }
}

/// Two-step progressive onboarding setup sheet matching `setup` / `setupNext` in `docs/design/panels.js`.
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
            HStack {
                Text(step == 1 ? "开始使用 Rewards Filter" : "配置本机数据源与模型")
                    .font(.system(size: 17, weight: .semibold))
                Spacer()
                CircularIconButton(systemImage: "xmark", help: "关闭") { dismiss() }
            }

            if step == 1 {
                Text("所有数据与识别均在你的 Mac 本机运行。可立即授权短信全量扫描，或先进入工作区手动录入卡片与活动。")
                    .font(.system(size: 13))
                    .foregroundStyle(DRColor.dim)

                HStack(spacing: 10) {
                    Button("先进入工作区") { dismiss() }
                        .buttonStyle(.drNeutral)
                    Spacer()
                    Button("配置数据源并扫描") { step = 2 }
                        .buttonStyle(.drPrimary)
                }
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("macOS 信息（SMS / iMessage）")
                                .font(.system(size: 13.5, weight: .semibold))
                            Text("本地只读 ~/Library/Messages/chat.db")
                                .font(.system(size: 12))
                                .foregroundStyle(DRColor.dim)
                        }
                        Spacer()
                        if let runtime = store.runtime, runtime.messagesPermission != .authorized {
                            Button("打开系统设置") {
                                runtime.openFullDiskAccessSettings()
                            }
                            .buttonStyle(.drCompactSecondary)
                        } else {
                            SemanticTag("已授权", tone: .positive)
                        }
                    }
                    .padding(12)
                    .background(DRColor.page, in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("本机 oMLX 混合模型")
                                .font(.system(size: 13.5, weight: .semibold))
                            Text("d3-flash-oQ4e + Qwen3.5-4B-8bit · 可在设置中临时配置高速远程回扫")
                                .font(.system(size: 12))
                                .foregroundStyle(DRColor.dim)
                        }
                        Spacer()
                        if let runtime = store.runtime {
                            SemanticTag(runtime.aiHealth.isReady ? "已就绪" : "未连接", tone: runtime.aiHealth.isReady ? .positive : .warning)
                        }
                    }
                    .padding(12)
                    .background(DRColor.page, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }

                HStack(spacing: 10) {
                    Button("上一步") { step = 1 }
                        .buttonStyle(.drNeutral)
                    Spacer()
                    Button("开始扫描") {
                        Task { await store.triggerHistoricalBackfillStep() }
                        dismiss()
                    }
                    .buttonStyle(.drPrimary)
                }
            }
        }
        .padding(20)
        .frame(width: 440)
        .background(DRColor.paper)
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
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Rewards Filter")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(DRColor.ink)
                    Text("关闭主窗口后仍在后台运行")
                        .font(.system(size: 11.5))
                        .foregroundStyle(DRColor.dim)
                }
                Spacer()
                Button(store.isRecognitionPaused ? "继续" : "暂停") {
                    store.toggleRecognitionPaused()
                }
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(DRColor.accent)
                .buttonStyle(.plain)
            }

            HStack(spacing: 8) {
                Button {
                    onOpenAI()
                } label: {
                    Label("AI 识别", systemImage: "sparkles")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.drPrimary)

                Button {
                    onOpenSettings(.consumed)
                } label: {
                    Label(flags.total > 0 ? "错例 \(flags.total)" : "已消费", systemImage: "flag")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.drSecondary)
            }

            Rectangle().fill(DRColor.line).frame(height: 1)

            if pending.isEmpty {
                Text("未来 7 天暂无待办行动项。")
                    .font(.system(size: 12.5))
                    .foregroundStyle(DRColor.dim)
                    .padding(.vertical, 6)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("近期行动")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(DRColor.dim)
                        Spacer()
                        Text("\(pending.badgeCount) 项")
                            .font(.system(size: 11.5))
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
                                    .font(.system(size: 12.5, weight: .medium))
                                    .foregroundStyle(DRColor.ink)
                                    .lineLimit(1)
                                Spacer()
                                Text(item.dueDisplay)
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(DRColor.gold)
                                    .monospacedDigit()
                            }
                            .padding(.vertical, 3)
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
                                    .font(.system(size: 12.5, weight: .medium))
                                    .foregroundStyle(DRColor.ink)
                                    .lineLimit(1)
                                Spacer()
                                Text(item.dueDisplay)
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(DRColor.accent)
                                    .monospacedDigit()
                            }
                            .padding(.vertical, 3)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            Rectangle().fill(DRColor.line).frame(height: 1)

            HStack {
                Button("运行状态") { onOpenSettings(.operations) }
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(DRColor.dim)
                    .buttonStyle(.plain)
                Spacer()
                Button("设置…") { onOpenSettings(.operations) }
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(DRColor.accent)
                    .buttonStyle(.plain)
            }
        }
        .padding(14)
    }
}
