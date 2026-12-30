import DealRadarAI
import DealRadarCore
import DealRadarMacEngine
import SwiftUI
#if canImport(AppKit)
import AppKit
#endif

/// Detail toolbar action dispatched from `MacRootView` toolbar into the active detail view.
public enum WorkspaceDetailAction: Equatable, Sendable {
    case editOffer(String)
    case offerNotes(String)
    case offerSummary(String)
    case offerMergeSplit(String)
    case offerIgnoreSeries(String)
    case offerDelete(String)
    case trackingReminder(String)
    case trackingProgress(String)
    case walletCalibrate(String)
    case walletDeduct(String)
    case walletCredential(String)
    case walletMarkUsed(String)
    case walletDelivery(String)
    case walletClaim(String)
    case walletDelete(String)
    case openAirlineAccount(String, AirlineEventIdentity?)
    case refreshAirline(String)
    case reauthenticateAirline(String)
    case connectAirline(String?)
}

/// Shared UI command bus between `.commands` menu shortcuts, toolbar actions, and `MacRootView`.
@MainActor
@Observable
public final class PreviewUIActions {
    var settingsTab: SettingsTab = .operations
    public var showAIRecognize = false
    enum ToolbarPanel { case pending, add, more }
    var toolbarPanel: ToolbarPanel?
    public var manualCreateKind: ManualCreateKind? = nil
    public var showReprocessSheet = false
    public var showWalletManageSheet = false
    public var showOnboardingSheet = false
    public var focusSearchTrigger: Int = 0
    public var pendingDetailAction: WorkspaceDetailAction? = nil
    public var detailActionTrigger: Int = 0

    public init() {}

    public func triggerDetailAction(_ action: WorkspaceDetailAction) {
        pendingDetailAction = action
        detailActionTrigger += 1
    }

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

/// Three-column adaptive single-Mac workspace shell using native macOS 26/27 Liquid Glass navigation chrome.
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

    @State private var columnVisibility: NavigationSplitViewVisibility = .all
    @State private var showAirlinePopover = false
    @State private var airlinePopoverAccountId: String?
    @State private var airlinePopoverFocus: AirlineEventIdentity?
    @State private var airlineLoginTarget: AirlineLoginTarget?
    @State private var showAirlineConnectPicker = false
    @State private var expandedGroups: Set<String> = ["banks", "payments", "airlines"]
    @State private var editingHolding: IdentifiableHolding?
    @State private var travelImportRequest: TravelImportSheetRequest?
    @State private var reminderOfferId: IdentifiableID?
    @State private var progressOfferId: IdentifiableID?
    @State private var editOfferId: IdentifiableID?
    @State private var confirmIgnoreOfferId: String?
    @State private var confirmDeleteOfferId: String?
    @State private var rowActionErrorMessage: String?
    @State private var selectedWalletExpiryRowId: String?
    private struct WorkspaceWidthClass: Equatable {
        let isCompact: Bool
        let isTightToolbar: Bool
    }

    @State private var warningBannerDismissed = false
    @State private var isCompactWorkspace = false
    @State private var isTightToolbar = false
    @State private var isSearchPresented = false
    @State private var userMiddleColumnWidth: CGFloat = 388
    @State private var dragStartMiddleWidth: CGFloat?
    @FocusState private var isSearchFieldFocused: Bool
    @State private var searchController = SearchDebounceController()

    public init(store: WorkspaceStore, ui: PreviewUIActions) {
        self.store = store
        self.ui = ui
    }

    private var isCalendarWideMode: Bool {
        !store.isGlobalSearch && store.activeSpace == .tracking && store.trackingDisplayMode == .calendar
    }

    private var activeMiddleColumnWidth: CGFloat {
        if isCalendarWideMode {
            return isCompactWorkspace ? 380 : 680
        }
        return isCompactWorkspace ? 300 : userMiddleColumnWidth
    }

    public var body: some View {
        HStack(spacing: 0) {
            if columnVisibility != .detailOnly {
                MacIsolatedView {
                    sidebarView
                }
                .frame(width: 248)
                .overlay(alignment: .topTrailing) {
                    SidebarCollapseButton {
                        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) {
                            columnVisibility = .detailOnly
                        }
                    }
                    .padding(.top, 12)
                    .padding(.trailing, 18)
                }
                .zIndex(2)
                .transition(.move(edge: .leading).combined(with: .opacity))
            }

            VStack(spacing: 0) {
                MacIsolatedView {
                    workspaceTopToolbar
                }
                .zIndex(1)

                HStack(spacing: 0) {
                    MacIsolatedView {
                        contentColumnView
                    }
                    .frame(width: activeMiddleColumnWidth)
                    .frame(maxHeight: .infinity)

                    middleColumnDivider

                    MacIsolatedView {
                        detailColumnView
                            .adaptiveDetailLayout()
                            .background(DRColor.paper)
                            .overlay(alignment: .bottom) {
                                DetailToastOverlayView(
                                    store: store,
                                    onOpenReminder: { offerId in
                                        reminderOfferId = IdentifiableID(id: offerId)
                                    }
                                )
                            }
                    }
                    .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
                    .clipped()
                }
                .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
            .ignoresSafeArea(.container, edges: .top)
        }
        .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea(.container, edges: .top)
        .background(DRColor.paper, ignoresSafeAreaEdges: .all)
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .background {
            #if canImport(AppKit)
            WindowTitlebarChromeConfigurator(
                ensureUnifiedToolbar: true,
                clearInitialFirstResponder: true
            )
            #endif
        }
        .onChange(of: ui.detailActionTrigger) { _, _ in
            switch ui.pendingDetailAction {
            case .openAirlineAccount(let entitlementId, let focus):
                ui.pendingDetailAction = nil
                openAirlineAccount(entitlementId, focus: focus)
            case .refreshAirline(let entitlementId):
                ui.pendingDetailAction = nil
                triggerAirlineRefresh(entitlementId)
            case .reauthenticateAirline(let entitlementId):
                ui.pendingDetailAction = nil
                openAirlineLogin(entitlementId)
            case .connectAirline(let issuerName):
                ui.pendingDetailAction = nil
                if let issuerName, !issuerName.isEmpty {
                    openAirlineOnboarding(issuerName: issuerName)
                } else {
                    showAirlineConnectPicker = true
                }
            default:
                break
            }
        }
        .onChange(of: ui.focusSearchTrigger) { _, _ in
            ui.toolbarPanel = nil
            isSearchPresented = true
            isSearchFieldFocused = true
            if store.globalSearchQuery == nil {
                store.globalSearchQuery = ""
            }
        }
        .onChange(of: isSearchFieldFocused) { _, focused in
            if focused {
                ui.toolbarPanel = nil
                isSearchPresented = true
                if store.globalSearchQuery == nil {
                    store.globalSearchQuery = ""
                }
            } else if store.globalSearchQuery?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true {
                searchController.reset()
                isSearchPresented = false
                store.endGlobalSearch()
            }
        }
        .onChange(of: isSearchPresented) { _, presented in
            if presented {
                ui.toolbarPanel = nil
                if store.globalSearchQuery == nil {
                    store.globalSearchQuery = ""
                }
            } else if store.globalSearchQuery != nil {
                searchController.reset()
                isSearchFieldFocused = false
                store.endGlobalSearch()
            }
        }
        .onChange(of: store.globalSearchQuery) { _, next in
            if next == nil {
                searchController.reset()
                if isSearchPresented {
                    isSearchPresented = false
                }
                if isSearchFieldFocused {
                    isSearchFieldFocused = false
                }
            } else if let next, !next.isEmpty, !isSearchPresented {
                isSearchPresented = true
            }
        }
        .onGeometryChange(
            for: WorkspaceWidthClass.self,
            of: { WorkspaceWidthClass(isCompact: $0.size.width < 950, isTightToolbar: $0.size.width < 1180) }
        ) { next in
            if isCompactWorkspace != next.isCompact { isCompactWorkspace = next.isCompact }
            if isTightToolbar != next.isTightToolbar { isTightToolbar = next.isTightToolbar }
        }
        .navigationTitle("")
        .toolbar(removing: .title)
        .onKeyPress(.escape) {
            if ui.toolbarPanel != nil {
                ui.toolbarPanel = nil
                return .handled
            }
            if store.isGlobalSearch || isSearchFieldFocused {
                isSearchFieldFocused = false
                isSearchPresented = false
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
        .sheet(item: $airlineLoginTarget) { target in
            AirlineWebLoginSheet(store: store, target: target)
        }
        .sheet(isPresented: $showAirlineConnectPicker) {
            AirlineConnectPickerSheet(
                store: store,
                onSelectPreset: { preset, existing in
                    if let existing {
                        if existing.entitlement.airlineMetadata.sessionNeedsReauth || !store.hasSavedAirlineCredential(existing.id) {
                            openAirlineLogin(existing.id)
                        } else {
                            store.openAirlineInWallet(entitlementId: existing.id)
                        }
                    } else {
                        openAirlineOnboarding(issuerName: preset.issuerName)
                    }
                },
                onManualFallback: {
                    ui.manualCreateKind = .account
                }
            )
        }
        .sheet(item: $travelImportRequest) { req in
            TravelBenefitImportSheet(store: store, initialKind: req.kind, existingProgram: req.existingProgram)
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
            OnboardingSetupSheet(
                store: store,
                onOpenSettingsTab: { tab in
                    showSettings(tab)
                },
                onOpenAddCard: {
                    ui.manualCreateKind = .card
                }
            )
        }
    }

    private func showSettings(_ tab: SettingsTab) {
        ui.settingsTab = tab
        openSettings()
    }

    // MARK: - Open 56pt Liquid Glass Workspace Toolbar (Design Spec 1:1)

    private var workspaceTopToolbar: some View {
        let useFixedMiddleToolbarWidth = !isCompactWorkspace && (!isTightToolbar || isCalendarWideMode)
        return HStack(spacing: 0) {
            if useFixedMiddleToolbarWidth {
                middleToolbarSegment
                    .frame(width: activeMiddleColumnWidth, height: 56, alignment: .leading)
                    .clipped()
            } else {
                middleToolbarSegment
                    .frame(height: 56, alignment: .leading)
            }

            detailToolbarSegment
                .frame(maxWidth: .infinity, maxHeight: 56, alignment: .leading)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 56)
        .background {
            HStack(spacing: 0) {
                DRColor.listBackground
                    .frame(width: activeMiddleColumnWidth)
                DRColor.paper
            }
            #if canImport(AppKit)
            DRWindowDragArea()
            #endif
        }
    }

    private var middleColumnDivider: some View {
        Rectangle()
            .fill(DRColor.line)
            .frame(width: 1)
            .overlay {
                if !isCalendarWideMode && !isCompactWorkspace {
                    Color.clear
                        .frame(width: 8)
                        .contentShape(Rectangle())
                        .onHover { hovering in
                            #if canImport(AppKit)
                            if hovering {
                                NSCursor.resizeLeftRight.push()
                            } else {
                                NSCursor.pop()
                            }
                            #endif
                        }
                        .gesture(
                            DragGesture(minimumDistance: 1, coordinateSpace: .global)
                                .onChanged { value in
                                    let base = dragStartMiddleWidth ?? userMiddleColumnWidth
                                    if dragStartMiddleWidth == nil {
                                        dragStartMiddleWidth = base
                                    }
                                    userMiddleColumnWidth = min(480, max(320, base + value.translation.width))
                                }
                                .onEnded { _ in
                                    dragStartMiddleWidth = nil
                                }
                        )
                }
            }
    }

    private var middleToolbarSegment: some View {
        HStack(spacing: 0) {
            if columnVisibility == .detailOnly {
                Spacer().frame(width: 76)
                Button {
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) {
                        columnVisibility = .all
                    }
                } label: {
                    Image(systemName: "sidebar.left")
                        .font(.system(size: 13.5, weight: .medium))
                }
                .buttonStyle(DRGlassToolbarButtonStyle(horizontalPadding: 11))
                .help("显示边栏")
                .accessibilityLabel("显示边栏")
                Spacer().frame(width: 10)
            }

            if store.isGlobalSearch {
                Button {
                    isSearchFieldFocused = false
                    isSearchPresented = false
                    store.endGlobalSearch()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "xmark")
                            .font(.system(size: 11, weight: .semibold))
                        Text("退出搜索")
                    }
                }
                .buttonStyle(DRGlassToolbarButtonStyle(horizontalPadding: 13))
                .accessibilityIdentifier("workspace.search.exit")
                .padding(.leading, columnVisibility == .detailOnly ? 0 : 8)

                VStack(alignment: .leading, spacing: 1) {
                    Text("搜索结果")
                        .accessibilityIdentifier("workspace.toolbar.title")
                        .font(DRFont.toolbarTitle)
                        .foregroundStyle(DRColor.ink)
                    Text("\(store.globalSearchResults.totalCount) 项")
                        .font(DRFont.caption)
                        .foregroundStyle(DRColor.dim)
                        .monospacedDigit()
                }
                .padding(.leading, 12)

                if !isCompactWorkspace && !isTightToolbar {
                    Spacer(minLength: 0)
                }
            } else {
                let isPlainPrimarySpace = store.selectedInstitutionKey == nil
                    && !store.canNavigateBack
                    && columnVisibility != .detailOnly
                    && !isCompactWorkspace
                    && !isTightToolbar

                if store.canNavigateBack {
                    Button {
                        store.navigateBack()
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 12.5, weight: .semibold))
                    }
                    .buttonStyle(DRGlassToolbarButtonStyle(horizontalPadding: 12))
                    .help(store.backButtonTitle)
                    .accessibilityLabel(store.backButtonTitle)
                    .padding(.leading, columnVisibility == .detailOnly ? 0 : 8)
                    .padding(.trailing, 8)
                }

                HStack(spacing: 8) {
                    if let key = store.selectedInstitutionKey {
                        IssuerMarkView(issuer: key, size: 24, cornerRadius: 6)
                    }
                    Text(store.currentNavigationTitle())
                        .accessibilityIdentifier("workspace.toolbar.title")
                        .font(DRFont.toolbarTitle)
                        .foregroundStyle(DRColor.ink)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .layoutPriority(store.selectedInstitutionKey != nil ? -1 : 0)
                .padding(.leading, (store.canNavigateBack || columnVisibility == .detailOnly) ? 0 : 8.5)
                .frame(width: isPlainPrimarySpace ? 92 : nil, alignment: .leading)

                let embedInstitutionControlsInList = store.selectedInstitutionKey != nil && (isCompactWorkspace || isTightToolbar)

                if store.isSelectedInstitutionAirline && !embedInstitutionControlsInList {
                    airlineAccountButton(inToolbar: true)
                        .padding(.leading, 12)
                }

                if !isCompactWorkspace && !embedInstitutionControlsInList && (store.selectedInstitutionKey != nil || store.activeSpace != .cardApply) {
                    workspaceModePickerView
                        .padding(.leading, isPlainPrimarySpace ? 0 : 12)
                }

                if !isCompactWorkspace && (!isTightToolbar || isCalendarWideMode) {
                    Spacer(minLength: 0)
                }

                if isCalendarWideMode && !isCompactWorkspace {
                    DRToolbarGlassGroup {
                        Button {
                            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) {
                                store.shiftCalendarMonth(by: -1)
                                syncCalendarSelectionToVisibleMonth()
                            }
                        } label: {
                            Image(systemName: "chevron.left")
                                .font(.system(size: 11.5, weight: .semibold))
                        }
                        .buttonStyle(DRToolbarGroupSegmentButtonStyle(leadingPadding: 13, trailingPadding: 10))
                        .help("上个月")
                        .accessibilityLabel("上个月")

                        Button {
                            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) {
                                store.jumpCalendarToToday()
                                syncCalendarSelectionToVisibleMonth()
                            }
                        } label: {
                            Text("今天")
                        }
                        .buttonStyle(DRToolbarGroupSegmentButtonStyle(leadingPadding: 11, trailingPadding: 11))

                        Button {
                            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) {
                                store.shiftCalendarMonth(by: 1)
                                syncCalendarSelectionToVisibleMonth()
                            }
                        } label: {
                            Image(systemName: "chevron.right")
                                .font(.system(size: 11.5, weight: .semibold))
                        }
                        .buttonStyle(DRToolbarGroupSegmentButtonStyle(leadingPadding: 10, trailingPadding: 13))
                        .help("下个月")
                        .accessibilityLabel("下个月")
                    }
                    .padding(.trailing, 14)
                }
            }
        }
    }

    private var detailToolbarSegment: some View {
        let itemSpacing: CGFloat = isCompactWorkspace ? 6 : (isTightToolbar ? 8 : 10)
        let leadingInset: CGFloat = isCompactWorkspace ? 8 : (isTightToolbar ? 10 : 24)
        let trailingInset: CGFloat = isCompactWorkspace ? 10 : (isTightToolbar ? 12 : 14)
        let searchWidth: CGFloat = isCompactWorkspace ? 84 : (isTightToolbar ? 96 : 250)

        return HStack(spacing: itemSpacing) {
            MacIsolatedView {
                detailActionBarItems
            }

            Spacer(minLength: itemSpacing)

            DRToolbarGlassGroup {
                pendingToolbarButton
                DRToolbarPillDivider()
                addToolbarMenu
            }

            DRToolbarSearchField(
                text: nativeSearchTextBinding,
                prompt: (isCompactWorkspace || isTightToolbar) ? "搜索…" : "搜索活动、卡包与权益",
                width: searchWidth,
                minWidth: searchWidth,
                showShortcutHint: !isCompactWorkspace && !isTightToolbar,
                focusBinding: $isSearchFieldFocused,
                onClear: {
                    searchController.reset()
                    store.endGlobalSearch()
                    isSearchPresented = false
                    isSearchFieldFocused = false
                }
            )
        }
        .padding(.leading, leadingInset)
        .padding(.trailing, trailingInset)
    }

    private func syncCalendarSelectionToVisibleMonth() {
        let day = store.selectedCalendarDay
        let dayEvents = store.calendarEvents().filter { $0.localDate == day }
        if let first = dayEvents.first,
           case .trackedOccurrence(let occ) = first.identity {
            store.selectTrackingDetail(occ.offerID, periodKey: occ.periodKey, occurrence: occ)
        }
    }

    @ViewBuilder
    private var workspaceModePickerView: some View {
        if store.selectedInstitutionKey != nil {
            let spaces: [PrimarySpace] = store.isSelectedInstitutionAirline
                ? [.discovery, .tracking]
                : [.discovery, .tracking, .wallet, .benefits]
            DRToolbarSegmentedControl(
                accessibilityLabel: "机构内容",
                options: spaces,
                selection: $store.institutionSpace,
                title: \.institutionTabTitle
            )
        } else if store.activeSpace == .discovery {
            DRToolbarSegmentedControl(
                accessibilityLabel: "发现范围",
                options: DiscoveryScope.allCases,
                selection: $store.discoveryScope,
                title: \.title
            )
        } else if store.activeSpace == .tracking {
            DRToolbarSegmentedControl(
                accessibilityLabel: "跟踪视图",
                options: TrackingDisplayMode.allCases,
                selection: $store.trackingDisplayMode,
                title: \.title
            )
        } else if store.activeSpace == .wallet {
            DRToolbarSegmentedControl(
                accessibilityLabel: "卡包视图",
                options: WalletDisplayMode.allCases,
                selection: $store.walletDisplayMode,
                title: \.title
            )
        } else if store.activeSpace == .benefits {
            DRToolbarSegmentedControl(
                accessibilityLabel: "权益券视图",
                options: BenefitsDisplayMode.allCases,
                selection: $store.benefitsDisplayMode,
                title: \.title
            )
        }
    }

    @ViewBuilder
    private var detailActionBarItems: some View {
        if store.isGlobalSearch {
            if let target = store.effectiveGlobalSearchPreviewTarget {
                switch target {
                case .entitlement(let id, let holdingId):
                    Button(holdingId != nil ? "在卡包中打开" : "在权益券中打开") {
                        store.openEntitlement(id: id, holdingId: holdingId, fromTitle: "全局搜索")
                    }
                    .buttonStyle(DRGlassToolbarButtonStyle())
                case .offer(let id):
                    Button("在发现中打开") {
                        store.openOffer(id: id, fromTitle: "全局搜索")
                    }
                    .buttonStyle(DRGlassToolbarButtonStyle())
                case .tracking(let offerId, let periodKey):
                    Button("在跟踪中打开") {
                        store.openTrackedOffer(id: offerId, fromTitle: "全局搜索", periodKey: periodKey)
                    }
                    .buttonStyle(DRGlassToolbarButtonStyle())
                case .holding(let id):
                    if let holding = store.holdings.first(where: { $0.id == id }) {
                        DRToolbarGlassGroup {
                            Button("编辑资料") {
                                editingHolding = IdentifiableHolding(holding: holding)
                            }
                            .buttonStyle(DRToolbarGroupSegmentButtonStyle(leadingPadding: 14, trailingPadding: 12))
                            DRToolbarPillDivider()
                            Button("在卡包中打开") {
                                store.openHolding(id: id, fromTitle: "全局搜索")
                            }
                            .buttonStyle(DRToolbarGroupSegmentButtonStyle(leadingPadding: 12, trailingPadding: 14))
                        }
                    }
                }
            }
        } else {
            switch store.activeSpace {
            case .discovery, .cardApply:
                if let offerId = store.selectedOfferId,
                   let toolbarState = store.offerToolbarState(offerId: offerId) {
                    let isMorePresented = toolbarPanelBinding(.more)
                    DRToolbarGlassGroup {
                        Button {
                            _ = store.toggleFavorite(offerId: toolbarState.id)
                        } label: {
                            if toolbarState.isFavorite {
                                Image(systemName: "star.fill")
                                    .font(.system(size: 13, weight: .medium))
                                    .foregroundStyle(DRColor.gold)
                            } else {
                                Image(systemName: "star")
                                    .font(.system(size: 13, weight: .medium))
                                    .foregroundStyle(DRColor.ink)
                            }
                        }
                        .buttonStyle(DRToolbarGroupSegmentButtonStyle(leadingPadding: 15, trailingPadding: 13))
                        .help(toolbarState.isFavorite ? "取消收藏" : "收藏")
                        .accessibilityLabel(toolbarState.isFavorite ? "取消收藏" : "收藏")

                        DRToolbarPillDivider()

                        Button {
                            isMorePresented.wrappedValue.toggle()
                        } label: {
                            Image(systemName: "ellipsis")
                                .font(.system(size: 13, weight: .medium))
                        }
                        .buttonStyle(DRToolbarGroupSegmentButtonStyle(leadingPadding: 13, trailingPadding: 15))
                        .help("更多操作")
                        .accessibilityLabel("更多操作")
                        .popover(isPresented: isMorePresented, arrowEdge: .bottom) {
                            VStack(alignment: .leading, spacing: 1) {
                                AddMenuRow(title: "编辑字段…", systemImage: "pencil") {
                                    ui.toolbarPanel = nil
                                    ui.triggerDetailAction(.editOffer(toolbarState.id))
                                }
                                AddMenuRow(title: "我的笔记…", systemImage: "note.text") {
                                    ui.toolbarPanel = nil
                                    ui.triggerDetailAction(.offerNotes(toolbarState.id))
                                }
                                if store.runtime != nil || toolbarState.hasAISummary {
                                    AddMenuRow(title: "AI 总结", systemImage: "sparkles") {
                                        ui.toolbarPanel = nil
                                        ui.triggerDetailAction(.offerSummary(toolbarState.id))
                                    }
                                }
                                menuPopoverDivider
                                AddMenuRow(title: "合并 / 拆分来源…", systemImage: "arrow.triangle.merge") {
                                    ui.toolbarPanel = nil
                                    ui.triggerDetailAction(.offerMergeSplit(toolbarState.id))
                                }
                                AddMenuRow(title: "重新分析原始来源", systemImage: "arrow.clockwise") {
                                    ui.toolbarPanel = nil
                                    store.requeueOfferSources(offerId: toolbarState.id)
                                }
                                menuPopoverDivider
                                AddMenuRow(title: "不感兴趣（隐藏单条）", systemImage: "eye.slash") {
                                    ui.toolbarPanel = nil
                                    _ = try? store.setOfferDismissed(offerId: toolbarState.id, dismissed: true)
                                }
                                AddMenuRow(title: "永久忽略此系列…", systemImage: "nosign") {
                                    ui.toolbarPanel = nil
                                    ui.triggerDetailAction(.offerIgnoreSeries(toolbarState.id))
                                }
                                menuPopoverDivider
                                AddMenuRow(title: "移入回收站…", systemImage: "trash", isDestructive: true) {
                                    ui.toolbarPanel = nil
                                    ui.triggerDetailAction(.offerDelete(toolbarState.id))
                                }
                            }
                            .padding(6)
                            .frame(width: 212)
                            .background(DRColor.sheetBackground)
                            .presentationBackground(DRColor.sheetBackground)
                        }
                    }

                    if toolbarState.isTracked {
                        Button {
                            _ = store.toggleTracking(offerId: toolbarState.id)
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "checklist")
                                    .font(.system(size: 12, weight: .medium))
                                Text("已跟踪")
                            }
                        }
                        .buttonStyle(DRGlassToolbarButtonStyle(horizontalPadding: 15))
                    } else {
                        Button {
                            _ = store.toggleTracking(offerId: toolbarState.id)
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "checklist")
                                    .font(.system(size: 12, weight: .semibold))
                                Text("跟踪")
                            }
                        }
                        .buttonStyle(DRProminentToolbarButtonStyle())
                    }
                }

            case .tracking:
                if store.trackingDisplayMode == .list,
                   let offerId = store.selectedTrackedOfferId,
                   let row = store.trackedCampaign(offerId: offerId) {
                    let remLevel = row.currentParticipation.reminderLevel
                    let remOn = remLevel != .off
                    let remLabel = remLevel == .mustGrab ? "必抢提醒" : (remOn ? "提醒 · 开" : "提醒 · 关")
                    let isMorePresented = toolbarPanelBinding(.more)
                    DRToolbarGlassGroup {
                        if !row.isStopped {
                            Button {
                                ui.triggerDetailAction(.trackingReminder(row.id))
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: remLevel == .mustGrab ? "bell.badge" : "bell")
                                        .font(.system(size: 12.5, weight: .medium))
                                        .foregroundStyle(remOn ? DRColor.accent : DRColor.ink)
                                    Text(remLabel)
                                }
                            }
                            .buttonStyle(DRToolbarGroupSegmentButtonStyle(leadingPadding: 14, trailingPadding: 12))

                            DRToolbarPillDivider()
                        }

                        Button {
                            isMorePresented.wrappedValue.toggle()
                        } label: {
                            Image(systemName: "ellipsis")
                                .font(.system(size: 13, weight: .medium))
                                .frame(width: row.isStopped ? 36 : nil, height: 36)
                        }
                        .buttonStyle(DRToolbarGroupSegmentButtonStyle(
                            leadingPadding: row.isStopped ? 0 : 12,
                            trailingPadding: row.isStopped ? 0 : 14
                        ))
                        .help("更多操作")
                        .accessibilityLabel("更多操作")
                        .popover(isPresented: isMorePresented, arrowEdge: .bottom) {
                            VStack(alignment: .leading, spacing: 1) {
                                if !row.isStopped && row.offer.category == .taskCampaign {
                                    AddMenuRow(title: "记录进度…", systemImage: "chart.bar.doc.horizontal") {
                                        ui.toolbarPanel = nil
                                        ui.triggerDetailAction(.trackingProgress(row.id))
                                    }
                                }
                                if !row.isStopped {
                                    AddMenuRow(title: "提醒设置…", systemImage: "bell") {
                                        ui.toolbarPanel = nil
                                        ui.triggerDetailAction(.trackingReminder(row.id))
                                    }
                                    menuPopoverDivider
                                }
                                AddMenuRow(
                                    title: row.isStopped ? "恢复跟踪" : "停止后续跟踪",
                                    systemImage: row.isStopped ? "arrow.uturn.backward" : "stop.circle",
                                    isDestructive: !row.isStopped
                                ) {
                                    ui.toolbarPanel = nil
                                    _ = store.toggleTracking(offerId: row.id)
                                }
                            }
                            .padding(6)
                            .frame(width: 176)
                            .background(DRColor.sheetBackground)
                            .presentationBackground(DRColor.sheetBackground)
                        }
                    }

                    Button("查看原活动") {
                        store.openOffer(id: row.id, fromTitle: "跟踪")
                    }
                    .buttonStyle(DRGlassToolbarButtonStyle(horizontalPadding: 14))
                }

            case .wallet:
                if store.walletDisplayMode == .travelLookup {
                    Button {
                        travelImportRequest = TravelImportSheetRequest(kind: store.travelLookupKind, existingProgram: nil)
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "square.and.arrow.down")
                                .font(.system(size: 12, weight: .semibold))
                            Text("导入规则")
                        }
                    }
                    .buttonStyle(DRProminentToolbarButtonStyle())
                } else if store.walletDisplayMode == .airlines {
                    if let entitlementId = store.selectedAirlineEntitlementId {
                        walletSelectionActionBarItems(.entitlement(contextHoldingId: nil, entitlementId: entitlementId))
                    } else {
                        Button {
                            showAirlineConnectPicker = true
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "airplane")
                                    .font(.system(size: 12, weight: .semibold))
                                Text("连接航司")
                            }
                        }
                        .buttonStyle(DRProminentToolbarButtonStyle())
                    }
                } else if let rowId = store.selectedWalletRowId,
                          let selection = parseWalletSelection(rowId) {
                    walletSelectionActionBarItems(selection)
                }

            case .benefits:
                if let rowId = store.selectedBenefitRowId,
                   let selection = parseWalletSelection(rowId) {
                    walletSelectionActionBarItems(selection)
                }
            }
        }
    }

    @ViewBuilder
    private func walletSelectionActionBarItems(_ selection: WalletSelection) -> some View {
        switch selection {
        case .card(let holdingId):
            if let holding = store.holdings.first(where: { $0.id == holdingId && $0.active }) {
                Button("编辑资料") {
                    editingHolding = IdentifiableHolding(holding: holding)
                }
                .buttonStyle(DRGlassToolbarButtonStyle(horizontalPadding: 14))
            }

        case .entitlement(let contextHoldingId, let entitlementId):
            if let detail = store.entitlementDetail(entitlementId: entitlementId, contextHoldingId: contextHoldingId) {
                let ent = detail.entitlement
                switch ent.family {
                case .allowancePool:
                    DRToolbarGlassGroup {
                        if !ent.usesRollingBatches {
                            Button("校准余额") {
                                ui.triggerDetailAction(.walletCalibrate(ent.id))
                            }
                            .buttonStyle(DRToolbarGroupSegmentButtonStyle(leadingPadding: 15, trailingPadding: 12))
                            DRToolbarPillDivider()
                        }
                        walletToolbarMoreMenu(ent, standalone: ent.usesRollingBatches)
                    }
                    if let balance = detail.remainingBalance, balance.minorUnits > 0 {
                        Button("记录使用") {
                            ui.triggerDetailAction(.walletDeduct(ent.id))
                        }
                        .buttonStyle(DRProminentToolbarButtonStyle())
                    }

                case .voucherInstance where canMarkWalletVoucherUsed(ent):
                    DRToolbarGlassGroup {
                        Button("标记已用…") {
                            ui.triggerDetailAction(.walletMarkUsed(ent.id))
                        }
                        .buttonStyle(DRToolbarGroupSegmentButtonStyle(leadingPadding: 15, trailingPadding: 12))
                        DRToolbarPillDivider()
                        walletToolbarMoreMenu(ent)
                    }
                    if ent.credentialCode != nil {
                        Button {
                            ui.triggerDetailAction(.walletCredential(ent.id))
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "qrcode")
                                    .font(.system(size: 12, weight: .semibold))
                                Text("查看券码")
                            }
                        }
                        .buttonStyle(DRProminentToolbarButtonStyle())
                    }

                case .pointsMilesAccount:
                    if store.runtime != nil {
                        let isRefreshing = store.isAirlineRefreshing(ent.id)
                        let hasCred = store.hasSavedAirlineCredential(ent.id)
                        let isStale = ent.airlineMetadata.sessionNeedsReauth
                        DRToolbarGlassGroup {
                            Button("校准里程") {
                                ui.triggerDetailAction(.walletCalibrate(ent.id))
                            }
                            .buttonStyle(DRToolbarGroupSegmentButtonStyle(leadingPadding: 15, trailingPadding: 12))
                            DRToolbarPillDivider()
                            walletToolbarMoreMenu(ent)
                        }
                        if hasCred && !isStale {
                            Button(isRefreshing ? "同步中…" : "立即刷新") {
                                triggerAirlineRefresh(ent.id)
                            }
                            .buttonStyle(DRProminentToolbarButtonStyle())
                            .disabled(isRefreshing)
                        } else {
                            Button(isStale ? "重新登录…" : "官网登录…") {
                                openAirlineLogin(ent.id)
                            }
                            .buttonStyle(DRProminentToolbarButtonStyle())
                        }
                    } else {
                        DRToolbarGlassGroup {
                            walletToolbarMoreMenu(ent, standalone: true)
                        }
                        Button("校准里程") {
                            ui.triggerDetailAction(.walletCalibrate(ent.id))
                        }
                        .buttonStyle(DRProminentToolbarButtonStyle())
                    }

                default:
                    DRToolbarGlassGroup {
                        walletToolbarMoreMenu(ent, standalone: true)
                    }
                    if ent.state == .claimable {
                        Button("我已领取") {
                            ui.triggerDetailAction(.walletClaim(ent.id))
                        }
                        .buttonStyle(DRProminentToolbarButtonStyle())
                    } else if ent.state == .promised {
                        Button("确认已到账") {
                            ui.triggerDetailAction(.walletDelivery(ent.id))
                        }
                        .buttonStyle(DRProminentToolbarButtonStyle())
                    }
                }
            }
        }
    }

    private var menuPopoverDivider: some View {
        Rectangle()
            .fill(DRColor.line)
            .frame(height: 1)
            .padding(.vertical, 5)
            .padding(.horizontal, 8)
    }

    private func walletToolbarMoreMenu(_ ent: EntitlementRecord, standalone: Bool = false) -> some View {
        let isMorePresented = toolbarPanelBinding(.more)
        return Button {
            isMorePresented.wrappedValue.toggle()
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 13, weight: .medium))
                .frame(width: standalone ? 36 : nil, height: 36)
        }
        .buttonStyle(DRToolbarGroupSegmentButtonStyle(
            leadingPadding: standalone ? 0 : 12,
            trailingPadding: standalone ? 0 : 14
        ))
        .help("更多操作")
        .accessibilityLabel("更多操作")
        .popover(isPresented: isMorePresented, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 1) {
                if canToggleWalletMute(ent) {
                    AddMenuRow(
                        title: ent.muted ? "开启到期提醒" : "关闭到期提醒",
                        systemImage: ent.muted ? "bell" : "bell.slash"
                    ) {
                        ui.toolbarPanel = nil
                        try? store.toggleEntitlementMute(id: ent.id)
                        store.scheduleNotificationReconcile()
                    }
                }
                if ent.family == .pointsMilesAccount {
                    AddMenuRow(title: "会员账户速览", systemImage: "person") {
                        ui.toolbarPanel = nil
                        openAirlineAccount(ent.id)
                    }
                    if store.runtime != nil {
                        AddMenuRow(title: "官网登录 / 续签…", systemImage: "key.horizontal") {
                            ui.toolbarPanel = nil
                            openAirlineLogin(ent.id)
                        }
                        if store.hasSavedAirlineCredential(ent.id) {
                            AddMenuRow(title: "直连刷新余额", systemImage: "arrow.clockwise") {
                                ui.toolbarPanel = nil
                                triggerAirlineRefresh(ent.id)
                            }
                        }
                        if AirlineMileageCatalog.preset(for: ent.issuer) != nil {
                            AddMenuRow(title: "连接同航司另一账号…", systemImage: "person.badge.plus") {
                                ui.toolbarPanel = nil
                                openAirlineOnboarding(issuerName: ent.issuer)
                            }
                        }
                    }
                    menuPopoverDivider
                    AddMenuRow(title: "移入回收站…", systemImage: "trash", isDestructive: true) {
                        ui.toolbarPanel = nil
                        ui.triggerDetailAction(.walletDelete(ent.id))
                    }
                } else {
                    if canToggleWalletMute(ent) {
                        menuPopoverDivider
                    }
                    AddMenuRow(title: "移入回收站…", systemImage: "trash", isDestructive: true) {
                        ui.toolbarPanel = nil
                        ui.triggerDetailAction(.walletDelete(ent.id))
                    }
                }
            }
            .padding(6)
            .frame(width: 172)
            .background(DRColor.sheetBackground)
            .presentationBackground(DRColor.sheetBackground)
        }
    }

    private func toolbarPanelBinding(_ panel: PreviewUIActions.ToolbarPanel) -> Binding<Bool> {
        Binding(
            get: { ui.toolbarPanel == panel },
            set: { ui.setToolbarPanel(panel, presented: $0) }
        )
    }

    /// Unified `+` toolbar popover matching `NewMenu.dc.html` (`AI 识别… ⌘I` pinned at top).
    private var addToolbarMenu: some View {
        let isPresented = toolbarPanelBinding(.add)
        return Button {
            isPresented.wrappedValue.toggle()
        } label: {
            Image(systemName: "plus")
                .font(.system(size: 13.5, weight: .medium))
        }
        .buttonStyle(DRToolbarGroupSegmentButtonStyle(leadingPadding: 13, trailingPadding: 14))
        .accessibilityLabel("新建")
        .accessibilityIdentifier("workspace.add")
        .accessibilityAddTraits(isPresented.wrappedValue ? .isSelected : [])
        .help("新建或 AI 识别 (⌘N / ⌘I)")
        .popover(isPresented: isPresented, arrowEdge: .bottom) {
            addNewPopoverContent
        }
    }

    private var pendingToolbarButton: some View {
        PendingToolbarButtonView(
            store: store,
            isPresented: toolbarPanelBinding(.pending),
            onOpenAirlineAccount: { entitlementID, focus in
                openAirlineAccount(entitlementID, focus: focus)
            }
        )
    }

    // MARK: - Airline Account Action

    @ViewBuilder
    private func airlineAccountButton(inToolbar: Bool) -> some View {
        let accounts = store.airlineAccounts(forInstitutionKey: store.selectedInstitutionKey)
        let profiles = store.holdings.filter { holding in
            (holding.kind == .account || holding.kind == .membership)
                && IssuerRegistry.canonicalKey(for: holding.institution) == store.selectedInstitutionKey
        }
        let selectedPreset = store.selectedInstitutionName.flatMap { AirlineMileageCatalog.preset(for: $0) }
        if accounts.isEmpty && !profiles.isEmpty {
            let menu = Menu {
                ForEach(profiles, id: \.id) { holding in
                    Button("官网登录并同步「\(holding.name)」…") {
                        openAirlineOnboarding(issuerName: holding.institution, existingHoldingId: holding.id)
                    }
                    Button("编辑「\(holding.name)」资料") { editingHolding = IdentifiableHolding(holding: holding) }
                }
                Divider()
                if let selectedPreset {
                    Button("连接新账号（官网登录）…") {
                        openAirlineOnboarding(issuerName: selectedPreset.issuerName)
                    }
                } else {
                    Button("手动添加会籍") { ui.manualCreateKind = .account }
                }
            } label: {
                Label("会员账户", systemImage: "person")
                    .labelStyle(.titleAndIcon)
            }
            if inToolbar {
                menu
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .focusEffectDisabled()
                    .fixedSize()
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(DRColor.ink)
                    .padding(.horizontal, 13)
                    .frame(height: 32)
                    .modifier(DRGlassToolbarSurface(cornerRadius: 16))
            } else {
                menu
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .font(DRFont.footnoteStrong)
                    .foregroundStyle(DRColor.ink)
                    .padding(.horizontal, 10)
                    .frame(minHeight: 26)
                    .background(DRColor.hover, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .padding(.vertical, 6)
            }
        } else if accounts.isEmpty {
            let btn = Button {
                if let selectedPreset {
                    openAirlineOnboarding(issuerName: selectedPreset.issuerName)
                } else {
                    ui.manualCreateKind = .account
                }
            } label: {
                Label(selectedPreset != nil ? "官网登录…" : "添加会籍", systemImage: selectedPreset != nil ? "airplane" : "plus")
                    .labelStyle(.titleAndIcon)
            }
            if inToolbar {
                btn
                    .buttonStyle(DRGlassToolbarButtonStyle(horizontalPadding: 11, height: 32))
            } else {
                btn
                    .buttonStyle(.drFlatChip)
                    .fixedSize()
                    .padding(.vertical, 6)
            }
        } else {
            let btn = Button {
                airlinePopoverAccountId = nil
                airlinePopoverFocus = nil
                showAirlinePopover.toggle()
            } label: {
                if showAirlinePopover {
                    Label("会员账户", systemImage: "person")
                        .labelStyle(.titleAndIcon)
                        .foregroundStyle(DRColor.accent)
                } else {
                    Label("会员账户", systemImage: "person")
                        .labelStyle(.titleAndIcon)
                }
            }
            .tint(showAirlinePopover ? DRColor.accent : nil)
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
                    onRefresh: store.runtime != nil ? { account in
                        triggerAirlineRefresh(account.id)
                    } : nil,
                    onReauthenticate: store.runtime != nil ? { account in
                        showAirlinePopover = false
                        openAirlineLogin(account.id)
                    } : nil,
                    onClose: { showAirlinePopover = false }
                )
                .frame(width: 372)
                .frame(minHeight: 260, idealHeight: 336, maxHeight: 520)
            }
            if inToolbar {
                btn
                    .buttonStyle(DRGlassToolbarButtonStyle(horizontalPadding: 11, height: 32))
            } else if showAirlinePopover {
                btn
                    .buttonStyle(.drFlatChipAccent)
                    .fixedSize()
                    .padding(.vertical, 6)
            } else {
                btn
                    .buttonStyle(.drFlatChip)
                    .fixedSize()
                    .padding(.vertical, 6)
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

    private func openAirlineLogin(_ entitlementId: String, initialNotice: String? = nil) {
        guard let detail = store.entitlementDetail(entitlementId: entitlementId, contextHoldingId: nil) else { return }
        showAirlinePopover = false
        airlineLoginTarget = .existing(
            entitlementId: detail.entitlement.id,
            issuerName: detail.entitlement.issuer,
            accountTitle: detail.entitlement.title,
            initialNotice: initialNotice
        )
    }

    private func openAirlineOnboarding(issuerName: String, existingHoldingId: String? = nil) {
        showAirlinePopover = false
        showAirlineConnectPicker = false
        airlineLoginTarget = .onboarding(
            issuerName: issuerName,
            existingHoldingId: existingHoldingId
        )
    }

    private func triggerAirlineRefresh(_ entitlementId: String) {
        Task {
            let outcome = await store.refreshAirlineAccount(entitlementId: entitlementId)
            switch outcome {
            case .needsWebLogin(let reason), .tokenExpired(let reason):
                openAirlineLogin(entitlementId, initialNotice: reason)
            case .success, .failed:
                break
            }
        }
    }

    // MARK: - Global Search (Native .searchable)

    private var nativeSearchTextBinding: Binding<String> {
        Binding(
            get: {
                if searchController.isPending {
                    return searchController.draftText
                }
                return store.globalSearchQuery ?? ""
            },
            set: { next in
                searchController.schedule(
                    next: next,
                    isSearchPresented: isSearchPresented,
                    commit: { [store] value in
                        store.globalSearchQuery = value
                    }
                )
            }
        )
    }

    // MARK: - Unified `+` New Popover Content (retained for snapshot tests & ⌘N)

    var addNewPopoverContent: some View {
        VStack(alignment: .leading, spacing: 1) {
            Button {
                ui.toolbarPanel = nil
                ui.showAIRecognize = true
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.white)
                        .frame(width: 15)
                    Text("AI 识别…")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                    Spacer()
                    Text("⌘I")
                        .font(.system(size: 12, weight: .regular))
                        .foregroundStyle(.white.opacity(0.85))
                }
                .padding(.horizontal, 10)
                .frame(height: 32)
                .background(DRColor.solid, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            }
            .buttonStyle(.plain)
            .focusEffectDisabled()
            .accessibilityIdentifier("workspace.create.ai")

            Rectangle()
                .fill(DRColor.line)
                .frame(height: 1)
                .padding(.vertical, 5)
                .padding(.horizontal, 8)

            AddMenuRow(title: "新建活动…") {
                ui.toolbarPanel = nil
                ui.manualCreateKind = .offer
            }
            AddMenuRow(title: "新建跟踪…") {
                ui.toolbarPanel = nil
                ui.manualCreateKind = .tracking
            }
            AddMenuRow(title: "新建权益…") {
                ui.toolbarPanel = nil
                ui.manualCreateKind = .entitlement
            }

            Rectangle()
                .fill(DRColor.line)
                .frame(height: 1)
                .padding(.vertical, 5)
                .padding(.horizontal, 8)

            AddMenuRow(title: "添加卡片…") {
                ui.toolbarPanel = nil
                ui.manualCreateKind = .card
            }
            AddMenuRow(title: "连接航司官网…") {
                ui.toolbarPanel = nil
                showAirlineConnectPicker = true
            }
            AddMenuRow(title: "手动添加其他会籍…") {
                ui.toolbarPanel = nil
                ui.manualCreateKind = .account
            }
        }
        .padding(6)
        .frame(width: 216)
        .background(DRColor.sheetBackground)
        .presentationBackground(DRColor.sheetBackground)
    }

    // MARK: - Native Liquid Glass Sidebar (Sidebar.dc.html & Handoff §5.1)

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
                    store.openInstitution(key, fromSidebar: true)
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
        DRFloatingGlassSidebar(topClearance: 36) {
            EmptyView()
        } content: {
            ScrollView(.vertical, showsIndicators: false) {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(PrimarySpace.allCases) { space in
                        let count = store.sidebarBadgeCount(for: space)
                        let isSelected = store.selectedInstitutionKey == nil && store.selectedSpace == space
                        DRSidebarRow(
                            title: space.title,
                            isSelected: isSelected,
                            action: { store.openSpace(space) }
                        ) {
                            Image(systemName: space.systemImage)
                                .font(.system(size: 14, weight: .medium))
                                .foregroundStyle(DRColor.accent)
                                .frame(width: 18)
                        } trailing: {
                            if count > 0 {
                                Text(count.formatted(.number.grouping(.automatic)))
                                    .font(isSelected ? DRFont.footnoteStrong : DRFont.footnote)
                                    .foregroundStyle(DRColor.dim)
                                    .monospacedDigit()
                            }
                        }
                        .accessibilityIdentifier("workspace.sidebar.\(space.rawValue)")
                    }

                    ForEach(store.institutionGroups()) { group in
                        let isExpanded = expandedGroups.contains(group.id)
                        Button {
                            groupExpandedBinding(for: group.id).wrappedValue.toggle()
                        } label: {
                            HStack {
                                Text(group.title)
                                    .font(DRFont.captionStrong)
                                    .foregroundStyle(DRColor.dim)
                                Spacer(minLength: 4)
                                Image(systemName: "chevron.down")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(DRColor.dim)
                                    .rotationEffect(.degrees(isExpanded ? 0 : -90))
                            }
                            .padding(.horizontal, 10)
                            .padding(.top, 14)
                            .padding(.bottom, 4)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        if isExpanded {
                            ForEach(group.items) { item in
                                let isSelected = store.selectedInstitutionKey == item.key
                                DRSidebarRow(
                                    title: item.name,
                                    isSelected: isSelected,
                                    action: { store.openInstitution(item.key, fromSidebar: true) }
                                ) {
                                    IssuerMarkView(issuer: item.key, size: 18, cornerRadius: 5)
                                } trailing: {
                                    if let countText = store.sidebarCardCountBadge(forInstitutionKey: item.key) {
                                        Text(countText)
                                            .font(isSelected ? DRFont.footnoteStrong : DRFont.footnote)
                                            .foregroundStyle(DRColor.dim)
                                            .monospacedDigit()
                                    }
                                }
                                .accessibilityLabel(item.name)
                            }
                        }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.top, 12)
                .padding(.bottom, 10)
            }
            .scrollEdgeEffectStyle(.soft, for: .top)
            .scrollEdgeEffectStyle(.soft, for: .bottom)
            .clipped()

            Rectangle()
                .fill(DRColor.line)
                .frame(height: 1)
                .padding(.horizontal, 14)

            sidebarHealthFooter
        }
        .padding(.leading, 8)
        .padding(.top, 8)
        .padding(.bottom, 8)
        .padding(.trailing, 8)
        .frame(width: 248)
        .ignoresSafeArea(.container, edges: .top)
        .background(DRColor.paper, ignoresSafeAreaEdges: .all)
    }

    /// Plain status footer row isolated into its own View so hover & stats ticks never invalidate `MacRootView.body`.
    private var sidebarHealthFooter: some View {
        SidebarHealthFooterView(store: store) {
            showSettings(.operations)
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
                    return "需要“完全磁盘访问权限”"
                }
                if case .offline = runtime.aiHealth {
                    return "本机 oMLX 未连接"
                }
                if case .modelMissing(let m, _) = runtime.aiHealth {
                    return "本机 oMLX 缺少模型 \(m)"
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
                .font(DRFont.footnoteStrong)
                .foregroundStyle(DRColor.gold)
                .lineLimit(2)
            Spacer(minLength: 6)
            Button("查看") {
                showSettings(.operations)
            }
            .buttonStyle(.drFlatChipCompact)

            Button {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) {
                    warningBannerDismissed = true
                }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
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
        .padding(.horizontal, 12)
        .padding(.top, 6)
        .transition(reduceMotion ? .identity : .opacity)
    }

    // MARK: - Content Column

    private var contentColumnView: some View {
        VStack(spacing: 0) {
            discoveryWarningBanner

            if (isCompactWorkspace || isTightToolbar) && store.selectedInstitutionKey != nil {
                let spaces: [PrimarySpace] = store.isSelectedInstitutionAirline
                    ? [.discovery, .tracking]
                    : [.discovery, .tracking, .wallet, .benefits]
                HStack(spacing: 8) {
                    CompactCapsuleSegmentedControl(
                        accessibilityLabel: "机构子空间",
                        options: spaces,
                        selection: $store.institutionSpace,
                        title: \.institutionTabTitle
                    )
                    if store.isSelectedInstitutionAirline {
                        airlineAccountButton(inToolbar: false)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, store.isSelectedInstitutionAirline ? 0 : 6)
            } else if isCompactWorkspace && store.selectedInstitutionKey == nil {
                switch store.activeSpace {
                case .discovery:
                    CompactCapsuleSegmentedControl(
                        accessibilityLabel: "发现范围",
                        options: DiscoveryScope.allCases,
                        selection: $store.discoveryScope,
                        title: \.title
                    )
                    .padding(.horizontal, 16)
                    .padding(.vertical, 6)
                case .tracking:
                    CompactCapsuleSegmentedControl(
                        accessibilityLabel: "跟踪视图",
                        options: TrackingDisplayMode.allCases,
                        selection: $store.trackingDisplayMode,
                        title: \.title
                    )
                    .padding(.horizontal, 16)
                    .padding(.vertical, 6)
                case .wallet:
                    CompactCapsuleSegmentedControl(
                        accessibilityLabel: "卡包视图",
                        options: WalletDisplayMode.allCases,
                        selection: $store.walletDisplayMode,
                        title: \.title
                    )
                    .padding(.horizontal, 16)
                    .padding(.vertical, 6)
                case .benefits:
                    CompactCapsuleSegmentedControl(
                        accessibilityLabel: "权益券视图",
                        options: BenefitsDisplayMode.allCases,
                        selection: $store.benefitsDisplayMode,
                        title: \.title
                    )
                    .padding(.horizontal, 16)
                    .padding(.vertical, 6)
                case .cardApply:
                    EmptyView()
                }
            }

            if store.isGlobalSearch {
                GlobalSearchResultsView(store: store) { holding in
                    editingHolding = IdentifiableHolding(holding: holding)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(DRColor.listBackground)
            } else {
                switch store.activeSpace {
                case .discovery, .cardApply:
                    discoveryListColumn
                case .tracking:
                    trackingListColumn
                case .wallet:
                    walletListColumn
                case .benefits:
                    benefitsListColumn
                }
            }
        }
        .background(DRColor.listBackground)
    }

    var discoveryListColumn: some View {
        let isInstitutionView = store.selectedInstitutionKey != nil
        let flatRows = store.isInitialLoading ? [] : store.flatDiscoveryRows(isInstitutionView: isInstitutionView)
        let hasFilters = store.hasActiveDiscoveryFilters

        let showEmptyOnboarding = !store.isInitialLoading && flatRows.isEmpty && !store.isSyntheticPreview && store.isEmptyLibrary && store.selectedInstitutionKey == nil && !hasFilters

        return VStack(spacing: 0) {
            if !isInstitutionView && !showEmptyOnboarding && !store.isInitialLoading {
                DiscoveryFilterHeaderView(store: store)
            }

            if store.isInitialLoading {
                VStack(spacing: 10) {
                    ProgressView()
                        .controlSize(.small)
                    Text("正在载入本地资料库…")
                        .font(DRFont.footnote)
                        .foregroundStyle(DRColor.dim)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if flatRows.isEmpty {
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
                } else if store.activeSpace == .cardApply {
                    WorkspaceEmptyStateView(
                        title: "暂无开卡礼活动",
                        message: "新办卡、新开户或新注册会员活动会归类在这里。",
                        systemImage: "gift"
                    )
                } else if store.discoveryScope == .favorites {
                    WorkspaceEmptyStateView(
                        title: "暂无收藏",
                        message: "在工具栏点星标，即可在这里回看。",
                        systemImage: "star"
                    )
                } else {
                    let prefix = store.selectedInstitutionName.map { "\($0) · " } ?? ""
                    WorkspaceEmptyStateView(
                        title: "\(prefix)暂无相关活动",
                        message: "有新记录时会显示在这里。",
                        systemImage: "safari",
                        actionTitle: "AI 识别",
                        action: { ui.showAIRecognize = true }
                    )
                }
            } else {
                let scrollContextId = isInstitutionView
                    ? "inst:\(store.selectedInstitutionKey ?? "")"
                    : "space:\(store.activeSpace.rawValue):\(store.discoveryScope.rawValue):\(store.sortOrder.rawValue)"
                let showDateInMeta = store.sortOrder == .byInstitution
                let instKey = store.selectedInstitutionKey
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            ForEach(flatRows) { row in
                                switch row {
                                case .header(_, let title):
                                    Text(title)
                                        .font(DRFont.captionStrong)
                                        .foregroundStyle(DRColor.dim)
                                        .monospacedDigit()
                                        .padding(.horizontal, 20)
                                        .padding(.top, 14)
                                        .padding(.bottom, 6)
                                case .offer(let summary):
                                    DiscoveryOfferRowCell(
                                        summary: summary,
                                        store: store,
                                        showDateInMeta: showDateInMeta,
                                        hideIssuerLogo: isInstitutionView && instKey != WorkspaceBankGrouping.otherBankKey,
                                        institutionContextKey: instKey,
                                        onSelect: { store.selectedOfferId = summary.id },
                                        onEdit: { editOfferId = IdentifiableID(id: summary.id) },
                                        onRequestIgnoreSeries: { confirmIgnoreOfferId = summary.id },
                                        onRequestDelete: { confirmDeleteOfferId = summary.id },
                                        onActionError: { rowActionErrorMessage = $0 }
                                    )
                                    .padding(.horizontal, 8)
                                }
                            }
                        }
                        .padding(.bottom, 20)
                        .drStableLegacyScrollbar()
                    }
                    .drStableLegacyScrollViewport(trailingContentMargin: Self.listScrollbarGutter)
                    .scrollEdgeEffectStyle(.soft, for: .top)
                    .clipped()
                    .contentMargins(.trailing, Self.listScrollbarGutter, for: .scrollContent)
                    .id(scrollContextId)
                    .background {
                        MacIsolatedView {
                            Color.clear
                                .onChange(of: store.offerProgrammaticScrollNonce) { _, _ in
                                    if let newId = store.selectedOfferId {
                                        proxy.scrollTo(newId, anchor: .center)
                                    }
                                }
                        }
                    }
                }
            }
        }
        .confirmationDialog(
            "永久忽略此系列？",
            isPresented: Binding(
                get: { confirmIgnoreOfferId != nil },
                set: { if !$0 { confirmIgnoreOfferId = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let offerId = confirmIgnoreOfferId {
                Button("永久忽略系列", role: .destructive) {
                    confirmIgnoreOfferId = nil
                    do { _ = try store.ignoreSeries(for: offerId) }
                    catch { rowActionErrorMessage = error.localizedDescription }
                }
            }
        } message: {
            Text("后续同系列活动将不再出现在发现中，可在设置恢复。")
        }
        .confirmationDialog(
            "移入回收站？",
            isPresented: Binding(
                get: { confirmDeleteOfferId != nil },
                set: { if !$0 { confirmDeleteOfferId = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let offerId = confirmDeleteOfferId {
                Button("移入回收站", role: .destructive) {
                    confirmDeleteOfferId = nil
                    do { _ = try store.softDeleteOffer(id: offerId) }
                    catch { rowActionErrorMessage = error.localizedDescription }
                }
            }
        } message: {
            Text("30 天内可在回收站恢复。")
        }
        .alert(
            "操作未完成",
            isPresented: Binding(
                get: { rowActionErrorMessage != nil },
                set: { if !$0 { rowActionErrorMessage = nil } }
            )
        ) {
            Button("确定", role: .cancel) { rowActionErrorMessage = nil }
        } message: {
            Text(rowActionErrorMessage ?? "")
        }
    }

    private var emptyLibraryOnboardingView: some View {
        VStack(spacing: 12) {
            AppIconMarkView(size: 64)
                .padding(.bottom, 2)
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
                .buttonStyle(.drPrimary)

                HStack(spacing: 8) {
                    Button("AI 识别") {
                        ui.showAIRecognize = true
                    }
                    .buttonStyle(.drNeutral)

                    Button("添加卡片") {
                        ui.manualCreateKind = .card
                    }
                    .buttonStyle(.drNeutral)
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
            if store.trackingDisplayMode == .calendar {
                TrackingCalendarView(
                    store: store,
                    showsCompactCells: isCompactWorkspace,
                    showsEmbeddedMonthControls: isCompactWorkspace
                )
            } else {
                TrackingHeaderControlsView(store: store)
                if rows.isEmpty {
                    if hasFilter {
                        WorkspaceEmptyStateView(
                            title: "没有匹配结果",
                            message: "试试调整筛选条件。",
                            systemImage: "magnifyingglass",
                            actionTitle: "清除筛选",
                            action: { store.selectedTrackingPhases.removeAll() }
                        )
                    } else {
                        let prefix = store.selectedInstitutionName.map { "\($0) · " } ?? ""
                        WorkspaceEmptyStateView(
                            title: "\(prefix)暂无跟踪记录",
                            message: "在活动详情点「跟踪」，或手动记录。",
                            systemImage: "checklist",
                            actionTitle: "新建跟踪",
                            action: { ui.manualCreateKind = .tracking }
                        )
                    }
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 4) {
                            ForEach(rows) { row in
                                MacIsolatedView {
                                    let isSelected = store.selectedTrackedOfferId == row.id
                                    TrackedCampaignRowView(
                                        row: row,
                                        store: store,
                                        isSelected: isSelected,
                                        onSelect: { store.selectTrackingDetail(row.id) },
                                        onOpenReminder: { reminderOfferId = IdentifiableID(id: row.id) },
                                        onOpenProgress: { progressOfferId = IdentifiableID(id: row.id) },
                                        onOpenPriorPeriod: {
                                            store.selectTrackingDetail(row.id, periodKey: row.priorPeriodNote?.periodKey)
                                        }
                                    )
                                }
                                .padding(.horizontal, 8)
                            }
                        }
                        .padding(.bottom, 20)
                        .drStableLegacyScrollbar()
                    }
                    .drStableLegacyScrollViewport(trailingContentMargin: Self.listScrollbarGutter)
                    .scrollEdgeEffectStyle(.soft, for: .top)
                    .clipped()
                    .contentMargins(.trailing, Self.listScrollbarGutter, for: .scrollContent)
                    .id("tracking:\(store.selectedInstitutionKey ?? "all")")
                }
            }
        }
    }

    var walletListColumn: some View {
        VStack(spacing: 0) {
            WalletHeaderControlsView(store: store)

            if store.walletDisplayMode == .travelLookup {
                TravelLookupListColumnView(
                    store: store,
                    scrollbarGutter: Self.listScrollbarGutter,
                    onOpenImport: { kind, existing in
                        travelImportRequest = TravelImportSheetRequest(kind: kind, existingProgram: existing)
                    }
                )
            } else if store.walletDisplayMode == .airlines {
                AirlineMembershipsListColumnView(
                    store: store,
                    scrollbarGutter: Self.listScrollbarGutter,
                    onStartOnboarding: { issuerName in
                        openAirlineOnboarding(issuerName: issuerName)
                    },
                    onOpenConnectPicker: {
                        showAirlineConnectPicker = true
                    },
                    onOpenManualCreate: {
                        ui.manualCreateKind = .account
                    },
                    onRefreshAccount: store.runtime != nil ? { triggerAirlineRefresh($0) } : nil,
                    onReauthenticateAccount: store.runtime != nil ? { openAirlineLogin($0) } : nil
                )
            } else {
                let groups = store.filteredWalletCardGroups()
                if groups.isEmpty {
                    walletEmptyState()
                } else {
                    WalletCardGroupsScrollListView(
                        groups: groups,
                        store: store,
                        ui: ui,
                        scrollbarGutter: Self.listScrollbarGutter,
                        onClearExpirySelection: { selectedWalletExpiryRowId = nil },
                        onEditHolding: { holding in
                            editingHolding = IdentifiableHolding(holding: holding)
                        },
                        onOpenAirlineMember: { entitlementId in
                            openAirlineAccount(entitlementId)
                        }
                    )
                }
            }
        }
    }

    var benefitsListColumn: some View {
        let hasFilter = store.selectedWalletStatus != .current

        return VStack(spacing: 0) {
            BenefitsHeaderControlsView(store: store)

            if store.benefitsDisplayMode == .byExpiry {
                let buckets = store.walletExpiryBuckets()
                if buckets.isEmpty {
                    benefitsEmptyState(hasFilter: false, isExpiryMode: true)
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            ForEach(buckets) { bucket in
                                let firstDate = bucket.rows.first?.localDate
                                let dateHeading = firstDate.map { formatExpiryDateHeading($0, referenceYear: store.referenceDate.year) } ?? bucket.title
                                let remaining = firstDate.map { expiryBucketRemaining($0, today: store.referenceDate) }

                                HStack(alignment: .firstTextBaseline, spacing: 8) {
                                    Text(verbatim: dateHeading)
                                        .font(DRFont.footnoteStrong)
                                        .foregroundStyle(DRColor.ink)
                                        .monospacedDigit()
                                    if let remaining {
                                        Text(verbatim: remaining.text)
                                            .font(DRFont.captionStrong)
                                            .foregroundStyle(remaining.isSoon ? DRColor.gold : DRColor.dim)
                                            .monospacedDigit()
                                    }
                                }
                                .padding(.horizontal, 20)
                                .padding(.top, 14)
                                .padding(.bottom, 6)

                                ForEach(bucket.rows) { row in
                                    MacIsolatedView {
                                        let isSelected: Bool = {
                                            if selectedWalletExpiryRowId == row.id { return true }
                                            guard selectedWalletExpiryRowId == nil else { return false }
                                            switch row.source {
                                            case .cardAnnualFee(let holding, _), .cardRepayment(let holding, _):
                                                return store.selectedBenefitRowId == "card::\(holding.id)"
                                            case .entitlement, .airlineValidity:
                                                return store.selectedBenefitRowId?.hasSuffix("::\(row.entitlementID)") == true
                                            }
                                        }()
                                        WalletExpiryRowView(
                                            row: row,
                                            store: store,
                                            isSelected: isSelected,
                                            onSelect: {
                                                selectedWalletExpiryRowId = row.id
                                                switch row.source {
                                                case .cardAnnualFee(let holding, _), .cardRepayment(let holding, _):
                                                    store.selectedBenefitRowId = "card::\(holding.id)"
                                                case .entitlement, .airlineValidity:
                                                    store.selectedBenefitRowId = "benefit::\(row.entitlementID)"
                                                }
                                            },
                                            onOpenAirlineMember: { event in
                                                openAirlineAccount(event.entitlementID, focus: event)
                                            },
                                            onEditHolding: { holding in
                                                editingHolding = IdentifiableHolding(holding: holding)
                                            }
                                        )
                                    }
                                    .padding(.horizontal, 8)
                                }
                            }
                        }
                        .padding(.bottom, 20)
                        .drStableLegacyScrollbar()
                    }
                    .drStableLegacyScrollViewport(trailingContentMargin: Self.listScrollbarGutter)
                    .scrollEdgeEffectStyle(.soft, for: .top)
                    .clipped()
                    .contentMargins(.trailing, Self.listScrollbarGutter, for: .scrollContent)
                    .id("benefits-expiry:\(store.selectedInstitutionKey ?? "all")")
                }
            } else {
                let groups = store.filteredBenefitGroups()
                if groups.isEmpty {
                    benefitsEmptyState(hasFilter: hasFilter, isExpiryMode: false)
                } else {
                    BenefitsIssuerGroupsScrollListView(
                        groups: groups,
                        store: store,
                        scrollbarGutter: Self.listScrollbarGutter,
                        onClearExpirySelection: { selectedWalletExpiryRowId = nil },
                        onOpenAirlineMember: { entitlementId in
                            openAirlineAccount(entitlementId)
                        }
                    )
                }
            }
        }
    }

    private func formatExpiryDateHeading(_ day: CivilDate, referenceYear: Int) -> String {
        let cal = DRCalendar.gmt
        let weekdays = ["", "周日", "周一", "周二", "周三", "周四", "周五", "周六"]
        let yearPrefix = day.year == referenceYear ? "" : "\(day.year)年"
        if let date = cal.date(from: DateComponents(year: day.year, month: day.month, day: day.day)) {
            let wd = cal.component(.weekday, from: date)
            return "\(yearPrefix)\(day.month)月\(day.day)日 \(weekdays[wd])"
        }
        return "\(yearPrefix)\(day.month)月\(day.day)日"
    }

    private func expiryBucketRemaining(_ target: CivilDate, today: CivilDate) -> (text: String, isSoon: Bool) {
        let diff = DRCalendar.dayDistance(from: today, to: target)
        if diff <= 0 { return ("今天到期", true) }
        if diff <= 7 { return ("还剩 \(diff) 天", true) }
        if diff <= 14 { return ("还剩 \(diff) 天", false) }
        return ("\(diff) 天后", false)
    }

    @ViewBuilder
    private func walletEmptyState() -> some View {
        if store.walletUnwaivedAnnualFeeOnly {
            WorkspaceEmptyStateView(
                title: "暂无未免年费卡片",
                message: "当前轮次所有已设年费的卡片均已免除，或尚未设置年费。",
                systemImage: "checkmark.seal",
                actionTitle: "显示全部卡片",
                action: {
                    store.walletUnwaivedAnnualFeeOnly = false
                }
            )
        } else if store.walletIncompleteTasksOnly {
            WorkspaceEmptyStateView(
                title: "暂无待完成卡片",
                message: "当前没有需要消费达标或待报名的跟踪任务。",
                systemImage: "checkmark.circle",
                actionTitle: "显示全部卡片",
                action: {
                    store.walletIncompleteTasksOnly = false
                }
            )
        } else if store.walletTodoOnly {
            WorkspaceEmptyStateView(
                title: "本月暂无待办卡片",
                message: "当前所有卡片本月都没有待领取权益、月刷任务或即将清零额度。",
                systemImage: "checkmark.circle",
                actionTitle: "显示全部卡片",
                action: {
                    store.walletTodoOnly = false
                }
            )
        } else {
            let prefix = store.selectedInstitutionName.map { "\($0) · " } ?? ""
            WorkspaceEmptyStateView(
                title: "\(prefix)尚未添加卡片",
                message: "添加你持有的银行卡或会员账户，即可集中管理月度刷卡任务、卡面权益与出行速查。",
                systemImage: "creditcard",
                actionTitle: "添加卡片",
                action: { ui.manualCreateKind = .card }
            )
        }
    }

    @ViewBuilder
    private func benefitsEmptyState(hasFilter: Bool, isExpiryMode: Bool) -> some View {
        if hasFilter {
            WorkspaceEmptyStateView(
                title: "该状态下暂无权益券",
                message: "切换上方状态标签，或返回查看全部当前权益。",
                systemImage: "ticket",
                actionTitle: "显示全部当前",
                action: { store.selectedWalletStatus = .current }
            )
        } else {
            let prefix = store.selectedInstitutionName.map { "\($0) · " } ?? ""
            WorkspaceEmptyStateView(
                title: isExpiryMode ? "\(prefix)暂无带到期日的权益" : "\(prefix)暂无权益券",
                message: isExpiryMode
                    ? "当有带截止日期的待领取权益、可用券或未免年费卡片时，会按时间线排列在这里。"
                    : "短信、群聊中识别出的待领取权益、立减金与优惠券会自动汇集到这里。",
                systemImage: "ticket",
                actionTitle: "手动添加权益",
                action: { ui.manualCreateKind = .entitlement }
            )
        }
    }

    // MARK: - Detail Column

    @ViewBuilder
    private var detailColumnView: some View {
        if store.isInitialLoading {
            Color.clear
        } else if store.isGlobalSearch {
            switch store.effectiveGlobalSearchPreviewTarget {
            case .entitlement(let id, let holdingId):
                WalletDetailView(
                    store: store,
                    entitlementId: id,
                    contextHoldingId: holdingId,
                    onEditHolding: { holding in
                        editingHolding = IdentifiableHolding(holding: holding)
                    },
                    onOpenAirlineMember: { openAirlineAccount($0) },
                    onRefreshAirline: store.runtime != nil ? { triggerAirlineRefresh($0) } : nil,
                    onReauthenticateAirline: store.runtime != nil ? { openAirlineLogin($0) } : nil,
                    ui: ui
                )
            case .offer(let id):
                OfferDetailView(store: store, offerId: id, ui: ui)
            case .tracking(let offerId, let periodKey):
                TrackingDetailView(
                    store: store,
                    offerId: offerId,
                    focusedPeriodKey: periodKey,
                    focusedOccurrence: nil,
                    onOpenOfferInDiscovery: { targetOfferId in
                        store.openOffer(id: targetOfferId, fromTitle: "全局搜索")
                    },
                    ui: ui
                )
            case .holding(let holdingId):
                if let group = store.walletCardGroups(statusFilter: nil, institutionKey: nil).first(where: { $0.holding?.id == holdingId }),
                   let firstRow = group.rows.first {
                    WalletDetailView(
                        store: store,
                        entitlementId: firstRow.entitlement.id,
                        contextHoldingId: holdingId,
                        onEditHolding: { holding in
                            editingHolding = IdentifiableHolding(holding: holding)
                        },
                        onOpenAirlineMember: { openAirlineAccount($0) },
                        onRefreshAirline: store.runtime != nil ? { triggerAirlineRefresh($0) } : nil,
                        onReauthenticateAirline: store.runtime != nil ? { openAirlineLogin($0) } : nil,
                        ui: ui
                    )
                } else if let holding = store.holdings.first(where: { $0.id == holdingId }) {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 18) {
                            RecordIdentityHeaderView(
                                issuer: holding.institution,
                                subtitle: holding.kind == .card ? "个人卡片" : "会员与账户",
                                onTapIssuer: {
                                    store.openInstitution(IssuerRegistry.canonicalKey(for: holding.institution))
                                }
                            )
                            Text(holding.last4.map { "\(holding.name) ··\($0)" } ?? holding.name)
                                .font(DRFont.detailTitle)
                                .foregroundStyle(DRColor.ink)
                            VStack(spacing: 0) {
                                EditorialKVRow("机构", value: IssuerRegistry.canonicalName(for: holding.institution))
                                if let net = holding.network {
                                    let localizedNet: String = switch net {
                                    case .unionpay: "银联"
                                    case .visa: "Visa"
                                    case .mastercard: "Mastercard"
                                    case .amex: "Amex"
                                    case .jcb: "JCB"
                                    }
                                    EditorialKVRow("卡组织", value: localizedNet)
                                }
                                if let region = holding.region, !region.isEmpty {
                                    EditorialKVRow("发行地区", value: region)
                                }
                                EditorialKVRow("关联权益", value: "暂无权益", showBottomDivider: false)
                            }
                            .padding(.horizontal, 16)
                            .drElevatedCard(cornerRadius: 14)
                        }
                        .padding(.horizontal, 28)
                        .padding(.vertical, 24)
                        .drStableLegacyScrollbar()
                    }
                    .drStableLegacyScrollViewport()
                    .clipped()
                    .id("search-holding:\(holdingId)")
                } else {
                    DRColor.paper
                }
            case nil:
                DRColor.paper
            }
        } else {
            normalDetailColumnView
        }
    }

    @ViewBuilder
    private var normalDetailColumnView: some View {
        switch store.activeSpace {
        case .discovery, .cardApply:
            if let offerId = store.selectedOfferId {
                OfferDetailView(store: store, offerId: offerId, ui: ui)
            } else if store.filteredDiscoveryOffers().isEmpty {
                DRColor.paper
            } else {
                Text("未选择项目")
                    .font(DRFont.body)
                    .foregroundStyle(DRColor.dim)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

        case .tracking:
            if store.trackingDisplayMode == .calendar {
                TrackingCalendarDayAgendaView(store: store) { offerId in
                    reminderOfferId = IdentifiableID(id: offerId)
                }
            } else if let offerId = store.selectedTrackedOfferId {
                TrackingDetailView(
                    store: store,
                    offerId: offerId,
                    focusedPeriodKey: store.trackingPeriodKey,
                    focusedOccurrence: store.trackingOccurrence,
                    onOpenOfferInDiscovery: { targetOfferId in
                        store.openOffer(id: targetOfferId, fromTitle: "跟踪")
                    },
                    ui: ui
                )
            } else if store.filteredTrackedCampaigns().isEmpty {
                DRColor.paper
            } else {
                Text("未选择项目")
                    .font(DRFont.body)
                    .foregroundStyle(DRColor.dim)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

        case .wallet:
            if store.walletDisplayMode == .travelLookup {
                if let entryId = store.selectedTravelEntryId {
                    TravelLookupDetailView(
                        store: store,
                        entryId: entryId,
                        onOpenImport: { kind, existing in
                            travelImportRequest = TravelImportSheetRequest(kind: kind, existingProgram: existing)
                        },
                        onSelectEntry: { nextId in
                            store.selectedTravelEntryId = nextId
                        }
                    )
                } else if store.filteredTravelLookupGroups().isEmpty {
                    DRColor.paper
                } else {
                    Text("未选择项目")
                        .font(DRFont.body)
                        .foregroundStyle(DRColor.dim)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else if store.walletDisplayMode == .airlines {
                if let entitlementId = store.selectedAirlineEntitlementId,
                   store.entitlementDetail(entitlementId: entitlementId, contextHoldingId: nil) != nil {
                    WalletDetailView(
                        store: store,
                        entitlementId: entitlementId,
                        contextHoldingId: nil,
                        onEditHolding: { holding in
                            editingHolding = IdentifiableHolding(holding: holding)
                        },
                        onOpenAirlineMember: { openAirlineAccount($0) },
                        onRefreshAirline: store.runtime != nil ? { triggerAirlineRefresh($0) } : nil,
                        onReauthenticateAirline: store.runtime != nil ? { openAirlineLogin($0) } : nil,
                        ui: ui
                    )
                } else if store.airlineAccounts(forInstitutionKey: store.selectedInstitutionKey).isEmpty {
                    WorkspaceEmptyStateView(
                        title: "尚未连接航司会籍",
                        message: "在左侧选择任一航司登录官网，自动拉取等级、可用里程与分批到期时间线。",
                        systemImage: "airplane",
                        actionTitle: "连接航司官网…",
                        action: { showAirlineConnectPicker = true }
                    )
                } else {
                    Text("未选择航司账户")
                        .font(DRFont.body)
                        .foregroundStyle(DRColor.dim)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else if let rowId = store.selectedWalletRowId,
               let selection = parseWalletSelection(rowId) {
                switch selection {
                case .card(let holdingId):
                    WalletCardDetailView(
                        store: store,
                        holdingId: holdingId,
                        onEditHolding: { holding in
                            editingHolding = IdentifiableHolding(holding: holding)
                        },
                        onSelectEntitlement: { holdingId, entitlementId in
                            selectedWalletExpiryRowId = nil
                            store.selectedWalletRowId = "\(holdingId)::\(entitlementId)"
                        },
                        onOpenProgress: { offerId in
                            progressOfferId = IdentifiableID(id: offerId)
                        },
                        onOpenTrackedOffer: { offerId in
                            store.openTrackedOffer(id: offerId, fromTitle: "卡包")
                        }
                    )
                case .entitlement(let contextHoldingId, let entitlementId):
                    WalletDetailView(
                        store: store,
                        entitlementId: entitlementId,
                        contextHoldingId: contextHoldingId,
                        onEditHolding: { holding in
                            editingHolding = IdentifiableHolding(holding: holding)
                        },
                        onOpenAirlineMember: { openAirlineAccount($0) },
                        onRefreshAirline: store.runtime != nil ? { triggerAirlineRefresh($0) } : nil,
                        onReauthenticateAirline: store.runtime != nil ? { openAirlineLogin($0) } : nil,
                        onReturnToCard: contextHoldingId.flatMap { cid in
                            guard store.holdings.contains(where: { $0.id == cid && $0.kind == .card }) else { return nil }
                            return {
                                selectedWalletExpiryRowId = nil
                                store.selectedWalletRowId = "card::\(cid)"
                            }
                        },
                        ui: ui
                    )
                }
            } else if store.filteredWalletCardGroups().isEmpty {
                DRColor.paper
            } else {
                Text("未选择项目")
                    .font(DRFont.body)
                    .foregroundStyle(DRColor.dim)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

        case .benefits:
            if let rowId = store.selectedBenefitRowId,
               let selection = parseWalletSelection(rowId) {
                switch selection {
                case .card(let holdingId):
                    WalletCardDetailView(
                        store: store,
                        holdingId: holdingId,
                        onEditHolding: { holding in
                            editingHolding = IdentifiableHolding(holding: holding)
                        },
                        onSelectEntitlement: { _, entitlementId in
                            selectedWalletExpiryRowId = nil
                            store.selectedBenefitRowId = "benefit::\(entitlementId)"
                        },
                        onOpenProgress: { offerId in
                            progressOfferId = IdentifiableID(id: offerId)
                        },
                        onOpenTrackedOffer: { offerId in
                            store.openTrackedOffer(id: offerId, fromTitle: "权益券")
                        }
                    )
                case .entitlement(let contextHoldingId, let entitlementId):
                    WalletDetailView(
                        store: store,
                        entitlementId: entitlementId,
                        contextHoldingId: contextHoldingId,
                        onEditHolding: { holding in
                            editingHolding = IdentifiableHolding(holding: holding)
                        },
                        onOpenAirlineMember: { openAirlineAccount($0) },
                        onRefreshAirline: store.runtime != nil ? { triggerAirlineRefresh($0) } : nil,
                        onReauthenticateAirline: store.runtime != nil ? { openAirlineLogin($0) } : nil,
                        ui: ui
                    )
                }
            } else if store.filteredBenefitGroups().isEmpty && store.walletExpiryRows().isEmpty {
                DRColor.paper
            } else {
                Text("未选择项目")
                    .font(DRFont.body)
                    .foregroundStyle(DRColor.dim)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private enum WalletSelection {
        case card(holdingId: String)
        case entitlement(contextHoldingId: String?, entitlementId: String)
    }

    private func parseWalletSelection(_ rawId: String) -> WalletSelection? {
        let parts = rawId.components(separatedBy: "::")
        guard parts.count == 2 else { return nil }
        if parts[0] == "card" {
            return .card(holdingId: parts[1])
        }
        let holdingId = (parts[0] == "independent" || parts[0] == "benefit") ? nil : parts[0]
        return .entitlement(contextHoldingId: holdingId, entitlementId: parts[1])
    }
}

// MARK: - Private Shell Helper Views

private struct IdentifiableHolding: Identifiable {
    let holding: HoldingRecord
    var id: String { holding.id }
}

private struct TravelImportSheetRequest: Identifiable {
    let id = UUID()
    let kind: TravelBenefitKind
    let existingProgram: TravelProgramRecord?
}

private struct IdentifiableID: Identifiable {
    let id: String
}

private struct AddMenuRow: View {
    let title: String
    let systemImage: String?
    let isDestructive: Bool
    let action: () -> Void
    @State private var isHovered = false

    init(title: String, systemImage: String? = nil, isDestructive: Bool = false, action: @escaping () -> Void) {
        self.title = title
        self.systemImage = systemImage
        self.isDestructive = isDestructive
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: 13, weight: .regular))
                        .foregroundStyle(isDestructive ? DRColor.danger : DRColor.dim)
                        .frame(width: 15)
                } else {
                    Color.clear.frame(width: 15, height: 1)
                }
                Text(title)
                    .font(.system(size: 13, weight: .regular))
                    .foregroundStyle(isDestructive ? DRColor.danger : DRColor.ink)
                Spacer()
            }
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background(
                isHovered ? (isDestructive ? DRColor.danger.opacity(0.12) : DRColor.hover) : .clear,
                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .onHover { isHovered = $0 }
    }
}

private struct WalletCardGroupHeaderBar: View {
    let holding: HoldingRecord
    let title: String
    let subtitle: String
    let freeFeeBadge: Bool
    let actionLabel: String
    let isFoldable: Bool
    let isCollapsed: Bool
    let onToggleFold: () -> Void
    let onAction: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Button(action: onToggleFold) {
                HStack(spacing: 10) {
                    IssuerMarkView(issuer: holding.institution, size: 24, cornerRadius: 6)
                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 6) {
                            Text(title)
                                .font(DRFont.bodyStrong)
                                .foregroundStyle(DRColor.ink)
                                .lineLimit(1)
                            if freeFeeBadge {
                                SemanticTag("免年费", tone: .positive)
                            }
                        }
                        Text(subtitle)
                            .font(DRFont.caption)
                            .foregroundStyle(DRColor.dim)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button(actionLabel, action: onAction)
                .buttonStyle(.drFlatChipCompact)
        }
    }
}

/// Date-range batch reanalysis sheet (opaque surface).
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

            Text("对选定日期范围内已采集的原始来源重新排队解析，已手动锁定的字段保持不变。")
                .font(DRFont.footnote)
                .foregroundStyle(DRColor.dim)

            VStack(alignment: .leading, spacing: 10) {
                DatePicker("开始日期", selection: $startDate, displayedComponents: .date)
                DatePicker("结束日期", selection: $endDate, displayedComponents: .date)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(DRColor.popoverCard, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(DRColor.line, lineWidth: 0.5)
                    .allowsHitTesting(false)
            }

            if let errorMessage {
                Text(errorMessage)
                    .font(DRFont.caption)
                    .foregroundStyle(DRColor.danger)
            }

            SheetFooterBar {
                Button("取消") { dismiss() }
                    .buttonStyle(.drNeutral)
                    .keyboardShortcut(.cancelAction)
                Button("重新排队分析") {
                    Task {
                        do {
                            let count = try await store.requeueSourcesInDateRangeAsync(from: startDate, to: endDate)
                            store.showToast(count > 0 ? "已将 \(count) 条来源加入重新分析队列" : "该日期范围内暂无可重排来源")
                            dismiss()
                        } catch {
                            errorMessage = error.localizedDescription
                        }
                    }
                }
                .buttonStyle(.drPrimary)
                .keyboardShortcut(.defaultAction)
                .disabled(Calendar.current.compare(startDate, to: endDate, toGranularity: .day) == .orderedDescending)
            }
        }
        .padding(22)
        .frame(width: 400)
        .frame(maxHeight: .infinity, alignment: .top)
        .drOpaqueSheetSurface()
    }
}

/// Unified Wallet management sheet (opaque surface).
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
                "已完成初始持卡录入",
                isOn: Binding(
                    get: { store.userProfile.catalogInitialized },
                    set: { store.setCatalogInitialized($0) }
                )
            )
            .font(DRFont.callout)
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(DRColor.popoverCard, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(DRColor.line, lineWidth: 0.5)
                    .allowsHitTesting(false)
            }

            VStack(spacing: 2) {
                AddMenuRow(title: "AI 识别银行卡 / 权益截图", systemImage: "sparkles") { onOpenAI() }
                AddMenuRow(title: "添加银行卡…", systemImage: "creditcard") { onOpenCreate(.card) }
                AddMenuRow(title: "添加账户 / 会籍…", systemImage: "person.crop.circle") { onOpenCreate(.account) }
                AddMenuRow(title: "新建权益…", systemImage: "wallet.bifold") { onOpenCreate(.entitlement) }
                AddMenuRow(title: "导出本地资料库…", systemImage: "square.and.arrow.up") { onOpenExport() }
            }

            SheetFooterBar {
                Button("完成") { dismiss() }
                    .buttonStyle(.drPrimary)
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(22)
        .frame(width: 400)
        .frame(maxHeight: .infinity, alignment: .top)
        .drOpaqueSheetSurface()
    }
}

/// Four-step Onboarding window/sheet matching `Onboarding.dc.html` & Handoff §5.10.
public struct OnboardingSetupSheet: View {
    let store: WorkspaceStore
    let onOpenSettingsTab: ((SettingsTab) -> Void)?
    let onOpenAddCard: (() -> Void)?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var step: Int
    @State private var selectedRoomIds: Set<String> = []
    @State private var hasEditedRoomSelection = false
    @State private var showRoomSearch = false
    @State private var roomSearchQuery = ""
    @State private var showWxDBConfig = false
    @State private var wxDBURLDraft = ""
    @State private var isConnectingWxDB = false

    private let steps: [(title: String, subtitle: String)] = [
        ("本地资料库", "已创建"),
        ("信息来源", "短信 · 微信"),
        ("本机模型", "oMLX 混合推理"),
        ("卡片与提醒", "可跳过")
    ]

    init(
        store: WorkspaceStore,
        step: Int = 2,
        onOpenSettingsTab: ((SettingsTab) -> Void)? = nil,
        onOpenAddCard: (() -> Void)? = nil
    ) {
        self.store = store
        self.onOpenSettingsTab = onOpenSettingsTab
        self.onOpenAddCard = onOpenAddCard
        _step = State(initialValue: max(1, min(4, step)))
        let preselected = Set(store.runtime?.wxDBPreferences.selectedRooms.map(\.roomId) ?? [])
        _selectedRoomIds = State(initialValue: preselected)
        _wxDBURLDraft = State(initialValue: store.runtime?.wxDBPreferences.baseURLString
                              ?? WxDBRuntimePreferences.defaultUnconfigured.baseURLString)
    }

    public var body: some View {
        HStack(spacing: 0) {
            onboardingSidebar

            // Right opaque step content
            VStack(alignment: .leading, spacing: 20) {
                switch step {
                case 1:
                    onboardingStep1Intro
                case 2:
                    onboardingStep2Sources
                case 3:
                    onboardingStep3LocalModel
                default:
                    onboardingStep4CardsAndReminders
                }

                Spacer(minLength: 0)

                HStack(spacing: 10) {
                    if step > 1 {
                        Button {
                            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) {
                                step -= 1
                            }
                        } label: {
                            Text("返回")
                                .font(DRFont.calloutStrong)
                                .foregroundStyle(DRColor.dim)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 6)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    Spacer()
                    Button("稍后设置") { dismiss() }
                        .buttonStyle(.drNeutral)
                        .keyboardShortcut(.cancelAction)
                    Button(step < 4 ? "继续" : "开始使用") {
                        if step == 2 {
                            persistSelectedRoomsIfNeeded()
                        }
                        if step < 4 {
                            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) {
                                step += 1
                            }
                        } else {
                            persistSelectedRoomsIfNeeded()
                            dismiss()
                        }
                    }
                    .buttonStyle(.drPrimary)
                    .keyboardShortcut(.defaultAction)
                }
            }
            .padding(.top, 36)
            .padding(.horizontal, 40)
            .padding(.bottom, 26)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .background(DRColor.paper)
        .presentationBackground(DRColor.paper)
        .background {
            #if canImport(AppKit)
            DRSheetInitialFocusResetter(resetToken: step)
            #endif
        }
        .frame(width: 960, height: 640)
        .task {
            guard let runtime = store.runtime else { return }
            await runtime.refreshDiagnostics()
            if runtime.wxDBPreferences.enabled && runtime.wxDBStatus.isAvailable && runtime.availableWxDBRooms.isEmpty {
                await runtime.loadWxDBRooms()
            }
            if !hasEditedRoomSelection {
                selectedRoomIds = Set(runtime.wxDBPreferences.selectedRooms.map(\.roomId))
            }
        }
        #if canImport(AppKit)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await store.runtime?.refreshDiagnostics() }
        }
        #endif
    }

    private var onboardingSidebar: some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        return VStack(alignment: .leading, spacing: 0) {
            VStack(spacing: 8) {
                AppIconMarkView(size: 76)
                Text("设置 Rewards Filter")
                    .font(DRFont.toolbarTitle)
                    .foregroundStyle(DRColor.ink)
                Text("全部数据只保存在这台 Mac")
                    .font(DRFont.footnote)
                    .foregroundStyle(DRColor.dim)
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 16)
            .padding(.bottom, 22)

            VStack(spacing: 2) {
                ForEach(Array(steps.enumerated()), id: \.offset) { idx, item in
                    let stepNumber = idx + 1
                    let isDone = stepNumber < step
                    let isCurrent = stepNumber == step

                    let stepRow = HStack(spacing: 10) {
                        ZStack {
                            if isDone {
                                Circle()
                                    .fill(colorScheme == .dark
                                          ? Color(red: 0.141, green: 0.541, blue: 0.239)
                                          : DRColor.good)
                                Image(systemName: "checkmark")
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundStyle(.white)
                            } else if isCurrent {
                                Circle()
                                    .fill(DRColor.solid.opacity(0.22))
                                    .frame(width: 22, height: 22)
                                Circle()
                                    .fill(DRColor.solid)
                                    .frame(width: 14, height: 14)
                            } else {
                                Circle().strokeBorder(DRColor.dim.opacity(0.45), lineWidth: 1.5)
                            }
                        }
                        .frame(width: 22, height: 22)

                        VStack(alignment: .leading, spacing: 1) {
                            Text(item.title)
                                .font(DRFont.body.weight(isCurrent ? .bold : .medium))
                                .foregroundStyle(DRColor.ink)
                            Text(item.subtitle)
                                .font(DRFont.caption)
                                .foregroundStyle(DRColor.dim)
                        }
                        Spacer()
                    }
                    .padding(.horizontal, 10)
                    .frame(height: 40)
                    .background(isCurrent ? DRColor.hover : .clear, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                    if isDone {
                        Button {
                            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) {
                                step = stepNumber
                            }
                        } label: {
                            stepRow
                        }
                        .buttonStyle(.plain)
                    } else {
                        stepRow
                    }
                }
            }

            Spacer()
        }
        .padding(12)
        .frame(width: 240)
        .background {
            if reduceTransparency {
                shape.fill(DRColor.page)
            } else if colorScheme == .dark {
                shape.fill(Color(red: 0.153, green: 0.153, blue: 0.173))
            } else {
                shape.fill(Color(red: 0.961, green: 0.965, blue: 0.980))
            }
        }
        .clipShape(shape)
        .overlay {
            ZStack {
                shape
                    .strokeBorder(
                        colorScheme == .dark ? Color.black.opacity(0.60) : Color.black.opacity(0.10),
                        lineWidth: 0.5
                    )
                shape
                    .inset(by: 0.5)
                    .strokeBorder(
                        LinearGradient(
                            colors: [
                                Color.white.opacity(colorScheme == .dark ? 0.14 : 0.92),
                                Color.clear
                            ],
                            startPoint: .top,
                            endPoint: UnitPoint(x: 0.5, y: 0.10)
                        ),
                        lineWidth: 1
                    )
            }
            .allowsHitTesting(false)
        }
        .shadow(
            color: Color.black.opacity(colorScheme == .dark ? 0.30 : 0.065),
            radius: 8,
            y: 2
        )
        .padding(10)
    }

    private func onboardingStepHeader(title: String, subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(DRFont.detailTitle)
                .foregroundStyle(DRColor.ink)
            Text(subtitle)
                .font(.system(size: 14))
                .foregroundStyle(DRColor.dim)
        }
    }

    @ViewBuilder
    private var onboardingStep1Intro: some View {
        onboardingStepHeader(
            title: "开始使用 Rewards Filter",
            subtitle: "全部数据与识别都在这台 Mac 本机运行。"
        )

        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(systemName: "externaldrive.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 36, height: 36)
                    .background(DRColor.good, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text("本地资料库")
                        .font(DRFont.rowTitle.weight(.bold))
                        .foregroundStyle(DRColor.ink)
                    Text("SQLite 资料库与本地搜索索引已在这台 Mac 上创建完成")
                        .font(DRFont.footnote)
                        .foregroundStyle(DRColor.dim)
                }
                Spacer()
                SemanticTag("已创建", tone: .positive)
            }

            Rectangle().fill(DRColor.line).frame(height: 1)

            VStack(alignment: .leading, spacing: 12) {
                onboardingFeatureRow(
                    icon: "lock.shield",
                    title: "本地只读短信与已勾选微信会话",
                    subtitle: "仅在授权后只读采集，不修改原消息数据库，也不上传云端。"
                )
                onboardingFeatureRow(
                    icon: "cpu",
                    title: "本机混合模型自动整理优惠、跟踪与卡包",
                    subtitle: "通过本机 oMLX 识别活动条款、到期时间与个人用卡回执。"
                )
                onboardingFeatureRow(
                    icon: "tray.full",
                    title: "完全本地掌控，随时暂停或导出",
                    subtitle: "支持随时暂停识别、修正字段锁定，以及导出 Markdown / JSON。"
                )
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .drElevatedCard(cornerRadius: 16)
    }

    private func onboardingFeatureRow(icon: String, title: String, subtitle: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(DRColor.accent)
                .frame(width: 22, height: 22)
                .background(DRColor.tint, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(DRFont.bodyStrong)
                    .foregroundStyle(DRColor.ink)
                Text(subtitle)
                    .font(DRFont.footnote)
                    .foregroundStyle(DRColor.dim)
            }
        }
    }

    @ViewBuilder
    private var onboardingStep2Sources: some View {
        onboardingStepHeader(
            title: "选择要读取的信息来源",
            subtitle: "两类来源分别授权，都可以稍后设置。"
        )

        // Card 1: SMS & iMessage
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Image(systemName: "message")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 36, height: 36)
                    .background(Color(red: 0.204, green: 0.780, blue: 0.349),
                                in: RoundedRectangle(cornerRadius: 10, style: .continuous))

                VStack(alignment: .leading, spacing: 2) {
                    Text("短信与 iMessage")
                        .font(DRFont.rowTitle.weight(.bold))
                        .foregroundStyle(DRColor.ink)
                    Text("只读本机“信息”数据库，用于银行与航司官方短信")
                        .font(DRFont.footnote)
                        .foregroundStyle(DRColor.dim)
                }

                Spacer()

                let isAuthorized = store.runtime?.messagesPermission == .authorized
                SemanticTag(isAuthorized ? "已授权" : "未授权", tone: isAuthorized ? .positive : .warning)
            }

            Rectangle().fill(DRColor.line).frame(height: 1)

            let isAuthorized = store.runtime?.messagesPermission == .authorized
            HStack(spacing: 8) {
                Text(isAuthorized ? "完全磁盘访问权限已开启" : "需要“完全磁盘访问权限”")
                    .font(DRFont.footnote)
                    .foregroundStyle(DRColor.dim)
                Spacer()
                if isAuthorized {
                    Button("重新检查") {
                        Task { await store.runtime?.refreshDiagnostics() }
                    }
                    .buttonStyle(.drCompactNeutral)
                } else {
                    if store.runtime != nil {
                        Button("重新检查") {
                            Task { await store.runtime?.refreshDiagnostics() }
                        }
                        .buttonStyle(.drCompactNeutral)
                    }
                    Button("打开系统设置…") {
                        store.runtime?.openFullDiskAccessSettings()
                    }
                    .buttonStyle(.drCompactPrimary)
                }
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 16)
        .drElevatedCard(cornerRadius: 16)

        // Card 2: WeChat via wx-db
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Image(systemName: "bubble.left.and.bubble.right")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 36, height: 36)
                    .background(Color(red: 0.102, green: 0.678, blue: 0.098),
                                in: RoundedRectangle(cornerRadius: 10, style: .continuous))

                VStack(alignment: .leading, spacing: 2) {
                    Text("微信群聊与公众号（经 wx-db）")
                        .font(DRFont.rowTitle.weight(.bold))
                        .foregroundStyle(DRColor.ink)
                    Text("只通过 wx-db 接口读取你勾选的会话，不直接读取微信")
                        .font(DRFont.footnote)
                        .foregroundStyle(DRColor.dim)
                }

                Spacer()

                let connected = store.runtime?.wxDBStatus.isAvailable == true
                if connected {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(DRColor.good)
                            .frame(width: 7, height: 7)
                        Text("已连接")
                            .font(DRFont.footnoteStrong)
                            .foregroundStyle(DRColor.good)
                    }
                } else {
                    SemanticTag("未连接", tone: .neutral)
                }
            }

            if let rooms = store.runtime?.availableWxDBRooms, !rooms.isEmpty {
                Rectangle().fill(DRColor.line).frame(height: 1)

                if showRoomSearch {
                    TextField("搜索群聊或公众号名称…", text: $roomSearchQuery)
                        .textFieldStyle(.roundedBorder)
                }

                let trimmedQuery = roomSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
                let visibleRooms: [WxDBRoomSummary] = {
                    if trimmedQuery.isEmpty {
                        return Array(rooms.prefix(6))
                    }
                    return Array(rooms.filter { room in
                        room.title.localizedCaseInsensitiveContains(trimmedQuery)
                            || room.roomId.localizedCaseInsensitiveContains(trimmedQuery)
                    }.prefix(10))
                }()

                if visibleRooms.isEmpty {
                    Text("未找到匹配的会话")
                        .font(DRFont.footnote)
                        .foregroundStyle(DRColor.dim)
                } else {
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], alignment: .leading, spacing: 8) {
                        ForEach(visibleRooms) { room in
                            let checked = selectedRoomIds.contains(room.roomId)
                            let rawName = room.title.isEmpty ? room.roomId : room.title
                            let formattedName = room.roomKind == .biz ? "公众号「\(rawName)」" : "群聊「\(rawName)」"
                            Toggle(isOn: Binding(
                                get: { checked },
                                set: { on in
                                    hasEditedRoomSelection = true
                                    if on { selectedRoomIds.insert(room.roomId) } else { selectedRoomIds.remove(room.roomId) }
                                }
                            )) {
                                HStack(spacing: 6) {
                                    Text(formattedName)
                                        .font(DRFont.body)
                                        .foregroundStyle(DRColor.ink)
                                        .lineLimit(1)
                                    Spacer(minLength: 4)
                                    Text(room.roomKind == .biz ? "官方" : "\(room.messageCount) 条")
                                        .font(DRFont.caption)
                                        .foregroundStyle(DRColor.dim)
                                        .monospacedDigit()
                                }
                            }
                            .toggleStyle(.drCheckbox)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(DRColor.chipSurface, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                            .overlay {
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .strokeBorder(DRColor.line, lineWidth: 0.5)
                                    .allowsHitTesting(false)
                            }
                        }
                    }
                }

                HStack {
                    Text("已选 \(selectedRoomIds.count) 个")
                        .font(DRFont.footnote)
                        .foregroundStyle(DRColor.dim)
                        .monospacedDigit()
                    Spacer()
                    Button(showRoomSearch ? "收起搜索" : "搜索全部 \(rooms.count) 个会话…") {
                        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.14)) {
                            showRoomSearch.toggle()
                            if !showRoomSearch {
                                roomSearchQuery = ""
                            }
                        }
                    }
                    .buttonStyle(.drCompactNeutral)
                }
            } else {
                Rectangle().fill(DRColor.line).frame(height: 1)
                HStack(spacing: 8) {
                    Text(showWxDBConfig
                         ? "输入本机 wx-db 服务地址即可直接连接并勾选会话"
                         : "在「设置 › 数据源与模型」或此处配置 wx-db 服务地址并勾选会话")
                        .font(DRFont.footnote)
                        .foregroundStyle(DRColor.dim)
                    Spacer()
                    Button(showWxDBConfig ? "收起" : "配置 wx-db 连接…") {
                        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.14)) {
                            showWxDBConfig.toggle()
                        }
                    }
                    .buttonStyle(.drCompactNeutral)
                }

                if showWxDBConfig {
                    HStack(spacing: 8) {
                        TextField(WxDBRuntimePreferences.defaultUnconfigured.baseURLString, text: $wxDBURLDraft)
                            .textFieldStyle(.roundedBorder)
                        Button(isConnectingWxDB ? "连接中…" : "连接") {
                            guard let runtime = store.runtime else { return }
                            isConnectingWxDB = true
                            var next = runtime.wxDBPreferences
                            next.enabled = true
                            next.baseURLString = wxDBURLDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                            let updated = next
                            Task {
                                await runtime.saveWxDBPreferences(updated, newAPIToken: nil)
                                if runtime.wxDBStatus.isAvailable {
                                    await runtime.loadWxDBRooms()
                                } else {
                                    let reason = runtime.lastRuntimeNote.trimmingCharacters(in: .whitespacesAndNewlines)
                                    store.showToast(reason.isEmpty ? "无法连接 wx-db，请检查服务地址或点击“高级配置…”" : reason)
                                }
                                isConnectingWxDB = false
                            }
                        }
                        .buttonStyle(.drCompactPrimary)
                        .disabled(isConnectingWxDB || wxDBURLDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        if let onOpenSettingsTab {
                            Button("高级配置…") {
                                dismiss()
                                onOpenSettingsTab(.sources)
                            }
                            .buttonStyle(.drCompactNeutral)
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 16)
        .drElevatedCard(cornerRadius: 16)
    }

    @ViewBuilder
    private var onboardingStep3LocalModel: some View {
        let aiReady = store.runtime?.aiHealth.isReady ?? false
        let decisionReady = store.runtime?.localDecisionHealth.isReady ?? false
        let decisionModel = store.runtime?.aiPreferences.localDecisionModel ?? "d3-flash-oQ4e"
        let chatModel = store.runtime?.aiPreferences.localChatModel ?? "Qwen3.5-4B-8bit"

        onboardingStepHeader(
            title: "本机混合推理模型",
            subtitle: "短信筛选、活动提取与海报识别均由本机 oMLX 服务完成，数据不离开这台 Mac。"
        )

        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(systemName: "cpu.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 36, height: 36)
                    .background(DRColor.solid, in: RoundedRectangle(cornerRadius: 10, style: .continuous))

                VStack(alignment: .leading, spacing: 2) {
                    Text("oMLX 本机推理引擎")
                        .font(DRFont.rowTitle.weight(.bold))
                        .foregroundStyle(DRColor.ink)
                    Text("混合双模型：\(decisionModel) + \(chatModel)")
                        .font(DRFont.footnote)
                        .foregroundStyle(DRColor.dim)
                }

                Spacer()

                SemanticTag(
                    aiReady ? "已就绪" : (store.runtime == nil ? "待连接" : "未连接"),
                    tone: aiReady ? .positive : .warning
                )
            }

            Rectangle().fill(DRColor.line).frame(height: 1)

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("高速筛选模型（Decision API）")
                        .font(DRFont.body)
                        .foregroundStyle(DRColor.ink)
                    Spacer()
                    Text("\(decisionModel) · \(decisionReady ? "已就绪" : "自动回退")")
                        .font(DRFont.footnote)
                        .foregroundStyle(DRColor.dim)
                }
                HStack {
                    Text("主抽取与视觉模型")
                        .font(DRFont.body)
                        .foregroundStyle(DRColor.ink)
                    Spacer()
                    Text("\(chatModel) · \(aiReady ? "已就绪" : "待启动")")
                        .font(DRFont.footnote)
                        .foregroundStyle(DRColor.dim)
                }
            }

            Rectangle().fill(DRColor.line).frame(height: 1)

            HStack(spacing: 8) {
                Text("未启动本机模型时，来源会暂存在本地队列中，启动后自动继续。")
                    .font(DRFont.footnote)
                    .foregroundStyle(DRColor.dim)
                Spacer()
                if store.runtime != nil {
                    Button("重新检测") {
                        Task { await store.runtime?.refreshDiagnostics() }
                    }
                    .buttonStyle(.drCompactNeutral)
                }
                if let onOpenSettingsTab {
                    Button("打开运行与状态检查") {
                        dismiss()
                        onOpenSettingsTab(.operations)
                    }
                    .buttonStyle(.drCompactNeutral)
                }
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 16)
        .drElevatedCard(cornerRadius: 16)
    }

    @ViewBuilder
    private var onboardingStep4CardsAndReminders: some View {
        let activeHoldingCount = store.holdings.filter(\.active).count

        onboardingStepHeader(
            title: "卡片与到期提醒",
            subtitle: "录入你持有的卡片与常旅客会籍后，可自动筛选「适用」活动并汇总临期权益。"
        )

        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(systemName: "creditcard.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 36, height: 36)
                    .background(DRColor.solid, in: RoundedRectangle(cornerRadius: 10, style: .continuous))

                VStack(alignment: .leading, spacing: 2) {
                    Text("个人持卡与会籍目录")
                        .font(DRFont.rowTitle.weight(.bold))
                        .foregroundStyle(DRColor.ink)
                    Text(activeHoldingCount > 0
                         ? "已录入 \(activeHoldingCount) 张卡片 / 账户，可随时在卡包补充"
                         : "尚未录入卡片，可先跳过或现在添加第一张")
                        .font(DRFont.footnote)
                        .foregroundStyle(DRColor.dim)
                }

                Spacer()

                if let onOpenAddCard {
                    Button(activeHoldingCount > 0 ? "添加卡片…" : "添加第一张卡片…") {
                        dismiss()
                        onOpenAddCard()
                    }
                    .buttonStyle(.drCompactNeutral)
                }
            }

            Rectangle().fill(DRColor.line).frame(height: 1)

            HStack(spacing: 12) {
                Image(systemName: "bell.badge.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 36, height: 36)
                    .background(Color(red: 1.0, green: 0.584, blue: 0.0), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

                VStack(alignment: .leading, spacing: 2) {
                    Text("仅按计划提醒")
                        .font(DRFont.rowTitle.weight(.bold))
                        .foregroundStyle(DRColor.ink)
                    Text("加入「跟踪」的活动默认静默，只对开启提醒的场次与未来 7 天临期权益发通知。")
                        .font(DRFont.footnote)
                        .foregroundStyle(DRColor.dim)
                }

                Spacer()

                if let runtime = store.runtime {
                    Button("授权通知") {
                        Task { _ = await runtime.requestNotificationAuthorization() }
                    }
                    .buttonStyle(.drCompactNeutral)
                }
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 16)
        .drElevatedCard(cornerRadius: 16)
    }

    private func persistSelectedRoomsIfNeeded() {
        guard let runtime = store.runtime, hasEditedRoomSelection, !runtime.availableWxDBRooms.isEmpty else { return }
        var prefs = runtime.wxDBPreferences
        let chosen: [WxDBRoomSelection] = runtime.availableWxDBRooms.compactMap { room in
            guard selectedRoomIds.contains(room.roomId), let kind = room.roomKind else { return nil }
            return WxDBRoomSelection(roomId: room.roomId, title: room.title, kind: kind)
        }
        prefs.selectedRooms = chosen
        let updated = prefs
        hasEditedRoomSelection = false
        Task { await runtime.saveWxDBPreferences(updated, newAPIToken: nil) }
    }
}

/// Content of the system menu bar companion window matching `MenuBar.dc.html` & Handoff §5.8 (width 380).
public struct MenuBarCompanionContentView: View {
    let store: WorkspaceStore
    let onOpenAI: () -> Void
    let onOpenSettings: (SettingsTab) -> Void
    let onSelectOffer: (String) -> Void
    let onSelectTrackedOffer: ((String, String?, OccurrenceIdentity?) -> Void)?
    let onSelectEntitlement: (String) -> Void
    let onSelectHolding: ((String) -> Void)?
    let onSelectAirlineValidity: ((AirlineEventIdentity) -> Void)?
    let onOpenPending: (() -> Void)?
    let onOpenMainWindow: (() -> Void)?

    @State private var isViewAllHovered = false
    @State private var isAIHovered = false

    public init(
        store: WorkspaceStore,
        onOpenAI: @escaping () -> Void,
        onOpenSettings: @escaping (SettingsTab) -> Void,
        onSelectOffer: @escaping (String) -> Void,
        onSelectTrackedOffer: ((String, String?, OccurrenceIdentity?) -> Void)? = nil,
        onSelectEntitlement: @escaping (String) -> Void,
        onSelectHolding: ((String) -> Void)? = nil,
        onSelectAirlineValidity: ((AirlineEventIdentity) -> Void)? = nil,
        onOpenPending: (() -> Void)? = nil,
        onOpenMainWindow: (() -> Void)? = nil
    ) {
        self.store = store
        self.onOpenAI = onOpenAI
        self.onOpenSettings = onOpenSettings
        self.onSelectOffer = onSelectOffer
        self.onSelectTrackedOffer = onSelectTrackedOffer
        self.onSelectEntitlement = onSelectEntitlement
        self.onSelectHolding = onSelectHolding
        self.onSelectAirlineValidity = onSelectAirlineValidity
        self.onOpenPending = onOpenPending
        self.onOpenMainWindow = onOpenMainWindow
    }

    private struct MenuBarPendingEntry: Identifiable {
        let id: String
        let dot: Color
        let title: String
        let trailing: String
        let trailingColor: Color
        let action: () -> Void
    }

    private var statusDotColor: Color {
        if let runtime = store.runtime {
            if runtime.isPaused { return DRColor.gold }
            return runtime.isHealthy ? DRColor.good : DRColor.gold
        }
        switch store.healthStatus {
        case .healthy: return DRColor.good
        case .paused, .warning: return DRColor.gold
        }
    }

    private func topPendingEntries(from pending: PendingProjection) -> [MenuBarPendingEntry] {
        var entries: [MenuBarPendingEntry] = []
        let openPendingAction: () -> Void = {
            if let onOpenPending {
                onOpenPending()
            } else {
                onOpenMainWindow?()
            }
        }
        for receipt in pending.receipts {
            if entries.count >= 3 { break }
            entries.append(MenuBarPendingEntry(
                id: "receipt:\(receipt.id)",
                dot: DRColor.accent,
                title: receipt.headline,
                trailing: "核对",
                trailingColor: DRColor.accent,
                action: openPendingAction
            ))
        }
        for item in pending.deadlineItems {
            if entries.count >= 3 { break }
            let tint = item.isUrgent ? DRColor.gold : DRColor.dim
            let shortTrailing = String(item.dueDisplay.split(separator: " ").first ?? Substring(item.dueDisplay))
            entries.append(MenuBarPendingEntry(
                id: "deadline:\(item.id)",
                dot: tint,
                title: item.title,
                trailing: shortTrailing,
                trailingColor: tint,
                action: {
                    if case .trackedOccurrence(let occ) = item.eventIdentity,
                       let onSelectTrackedOffer {
                        onSelectTrackedOffer(occ.offerID, occ.periodKey, occ)
                    } else {
                        onSelectOffer(item.eventIdentity.targetRecordID)
                    }
                }
            ))
        }
        for item in pending.expiryItems {
            if entries.count >= 3 { break }
            let tint = item.isUrgent ? DRColor.gold : DRColor.dim
            let shortTrailing = item.dueDisplay.components(separatedBy: " · ").first ?? item.dueDisplay
            let displayTitle: String = {
                switch item.kind {
                case .cardAnnualFee, .cardRepayment:
                    return item.title
                default:
                    return item.title.contains("到期") ? item.title : "\(item.title) · 到期"
                }
            }()
            entries.append(MenuBarPendingEntry(
                id: "expiry:\(item.id)",
                dot: tint,
                title: displayTitle,
                trailing: shortTrailing,
                trailingColor: tint,
                action: {
                    switch item.kind {
                    case .airlineValidity(let air):
                        if let onSelectAirlineValidity {
                            onSelectAirlineValidity(air)
                        } else {
                            onSelectEntitlement(air.entitlementID)
                        }
                    case .cardAnnualFee(let holdingId, _), .cardRepayment(let holdingId, _):
                        if let onSelectHolding {
                            onSelectHolding(holdingId)
                        } else {
                            store.openHolding(id: holdingId, fromTitle: "菜单栏")
                        }
                    default:
                        onSelectEntitlement(item.eventIdentity.targetRecordID)
                    }
                }
            ))
        }
        return entries
    }

    public var body: some View {
        let pending = store.pendingProjection()
        let topEntries = topPendingEntries(from: pending)

        VStack(alignment: .leading, spacing: 10) {
            // 1. App Status Header (no explanatory copy per Handoff §6)
            HStack(spacing: 10) {
                AppIconMarkView(size: 38)

                VStack(alignment: .leading, spacing: 2) {
                    Text("Rewards Filter")
                        .font(DRFont.rowTitle.weight(.bold))
                        .foregroundStyle(DRColor.ink)
                    HStack(spacing: 6) {
                        Circle()
                            .fill(statusDotColor)
                            .frame(width: 7, height: 7)
                        Text(store.runtime?.sidebarHealthHeadline ?? store.healthStatus.label)
                            .font(DRFont.footnote)
                            .foregroundStyle(DRColor.dim)
                            .lineLimit(1)
                    }
                }

                Spacer()

                Button(store.isRecognitionPaused ? "继续" : "暂停") {
                    store.toggleRecognitionPaused()
                }
                .buttonStyle(.drCompactNeutral)
            }
            .padding(.horizontal, 4)

            // 2. Elevated Pending Summary Card (top 3 urgent items overall + 查看全部)
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text("待办")
                        .font(DRFont.captionStrong)
                        .foregroundStyle(DRColor.dim)
                    Spacer()
                    Text("\(pending.badgeCount) 项")
                        .font(DRFont.captionStrong)
                        .foregroundStyle(DRColor.dim)
                        .monospacedDigit()
                }
                .padding(.horizontal, 14)
                .padding(.top, 9)
                .padding(.bottom, 4)

                if topEntries.isEmpty {
                    Text("未来 7 天暂无待办")
                        .font(DRFont.footnote)
                        .foregroundStyle(DRColor.dim)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                } else {
                    ForEach(topEntries) { entry in
                        MenuBarPendingRow(
                            dot: entry.dot,
                            title: entry.title,
                            trailing: entry.trailing,
                            trailingColor: entry.trailingColor,
                            action: entry.action
                        )
                    }
                }

                if !pending.isEmpty {
                    Rectangle().fill(DRColor.line).frame(height: 1)

                    Button {
                        if let onOpenPending {
                            onOpenPending()
                        } else {
                            onOpenMainWindow?()
                        }
                    } label: {
                        Text("查看全部")
                            .font(DRFont.footnoteStrong)
                            .underline(false)
                            .foregroundStyle(DRColor.accent)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 9)
                            .background(isViewAllHovered ? DRColor.hover : .clear)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .onHover { isViewAllHovered = $0 }
                }
            }
            .background(DRColor.popoverCard, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(DRColor.line, lineWidth: 0.5)
                    .allowsHitTesting(false)
            }

            // 3. Prominent Soft-Blue AI Recognize Button
            Button(action: onOpenAI) {
                HStack(spacing: 8) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 14, weight: .semibold))
                    Text("AI 识别…")
                        .font(DRFont.bodyStrong)
                    Spacer()
                    Text("⌘I")
                        .font(DRFont.footnote)
                }
                .foregroundStyle(DRColor.accent)
                .padding(.horizontal, 12)
                .frame(height: 36)
                .background(
                    isAIHovered ? DRColor.accent.opacity(0.18) : DRColor.tint,
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                )
                .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .buttonStyle(.plain)
            .onHover { isAIHovered = $0 }

            // 4. Menu Action Rows
            VStack(spacing: 0) {
                MenuBarActionRow(title: "打开主窗口", shortcut: "⌘0") {
                    if let onOpenMainWindow { onOpenMainWindow() }
                }
                MenuBarActionRow(title: "设置…", shortcut: "⌘,") {
                    onOpenSettings(.operations)
                }
                Rectangle()
                    .fill(DRColor.line)
                    .frame(height: 1)
                    .padding(.vertical, 5)
                    .padding(.horizontal, 12)
                MenuBarActionRow(title: "退出 Rewards Filter", shortcut: "⌘Q") {
                    #if canImport(AppKit)
                    NSApp.terminate(nil)
                    #endif
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .top)
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct MenuBarPendingRow: View {
    let dot: Color
    let title: String
    let trailing: String
    let trailingColor: Color
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Circle().fill(dot).frame(width: 6, height: 6)
                Text(title)
                    .font(DRFont.body)
                    .foregroundStyle(DRColor.ink)
                    .lineLimit(1)
                Spacer(minLength: 6)
                Text(trailing)
                    .font(DRFont.footnoteStrong)
                    .foregroundStyle(trailingColor)
                    .monospacedDigit()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(isHovered ? DRColor.hover : .clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
    }
}

private struct MenuBarActionRow: View {
    let title: String
    let shortcut: String
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack {
                Text(title)
                    .font(DRFont.body)
                    .foregroundStyle(DRColor.ink)
                Spacer()
                Text(shortcut)
                    .font(DRFont.footnote)
                    .foregroundStyle(DRColor.dim)
            }
            .padding(.horizontal, 12)
            .frame(height: 30)
            .background(isHovered ? DRColor.hover : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
    }
}

/// Isolated toast overlay so showing/dismissing `store.activeToast` never invalidates `MacRootView.body`.
private struct DetailToastOverlayView: View {
    let store: WorkspaceStore
    let onOpenReminder: (String) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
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
                            onOpenReminder(offerId)
                        }
                    },
                    onDismiss: { store.dismissToast() }
                )
                .padding(.bottom, 22)
                .transition(reduceMotion ? .identity : .move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: store.activeToast?.id)
    }
}

/// Isolated toolbar pending button so `pendingBadgeCount` observation stays scoped to this leaf view.
private struct PendingToolbarButtonView: View {
    let store: WorkspaceStore
    @Binding var isPresented: Bool
    let onOpenAirlineAccount: (String, AirlineEventIdentity?) -> Void

    var body: some View {
        let count = store.pendingBadgeCount
        Button {
            isPresented.toggle()
        } label: {
            HStack(spacing: 7) {
                Image(systemName: "tray")
                    .font(.system(size: 13.5, weight: .medium))
                if count > 0 {
                    Text(count > 99 ? "99+" : "\(count)")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.white)
                        .monospacedDigit()
                        .padding(.horizontal, 5)
                        .frame(minWidth: 18, minHeight: 18)
                        .background(DRColor.badgeRed, in: Capsule())
                }
            }
        }
        .buttonStyle(DRToolbarGroupSegmentButtonStyle(leadingPadding: 15, trailingPadding: 10))
        .help("待办汇总（未来 7 天）")
        .accessibilityLabel("待办汇总")
        .accessibilityValue(count > 0 ? "\(count) 项" : "暂无待办")
        .accessibilityIdentifier("workspace.pending")
        .accessibilityAddTraits(isPresented ? .isSelected : [])
        .popover(isPresented: $isPresented, arrowEdge: .bottom) {
            PendingPanelView(
                store: store,
                onSelectOffer: { offerId in
                    isPresented = false
                    store.openOffer(id: offerId, fromTitle: "待办汇总")
                },
                onSelectTrackedOffer: { offerId, periodKey, occurrence in
                    isPresented = false
                    store.openTrackedOffer(id: offerId, fromTitle: "待办汇总", periodKey: periodKey, occurrence: occurrence)
                },
                onSelectEntitlement: { entId in
                    isPresented = false
                    store.openEntitlement(id: entId, fromTitle: "待办汇总")
                },
                onSelectHolding: { holdingId in
                    isPresented = false
                    store.openHolding(id: holdingId, fromTitle: "待办汇总")
                },
                onSelectAirlineValidity: { event in
                    isPresented = false
                    onOpenAirlineAccount(event.entitlementID, event)
                },
                onClose: { isPresented = false }
            )
            .frame(width: 444)
            .frame(minHeight: 300, idealHeight: 620, maxHeight: 680)
        }
    }
}

/// Top-right sidebar collapse toggle overlaid cleanly above the floating sidebar header.
private struct SidebarCollapseButton: View {
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "sidebar.left")
                .font(.system(size: 13.5, weight: .regular))
                .foregroundStyle(isHovered ? DRColor.ink : DRColor.dim)
                .frame(width: 28, height: 28)
                .background(
                    isHovered ? DRColor.hover : Color.primary.opacity(0.001),
                    in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help("隐藏边栏")
        .accessibilityLabel("隐藏边栏")
        .accessibilityIdentifier("sidebar.left")
    }
}

/// Isolated sidebar health footer so hover and `sourceHealthStats` ticks never invalidate `MacRootView.body`.
private struct SidebarHealthFooterView: View {
    let store: WorkspaceStore
    let onOpenOperations: () -> Void
    @State private var isHovered = false

    private static let localCalendar: Calendar = {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = .current
        return cal
    }()

    private func formattedLatestCapturedTime(_ iso: String?) -> String? {
        guard let iso, let date = ISO8601Timestamp.date(from: iso) else { return nil }
        let comps = Self.localCalendar.dateComponents([.hour, .minute], from: date)
        guard let h = comps.hour, let m = comps.minute else { return nil }
        return String(format: "%02d:%02d", h, m)
    }

    private var presentation: (dotColor: Color, headline: String, subline: String) {
        if let runtime = store.runtime {
            if runtime.isPaused {
                return (DRColor.gold, "本机识别已暂停", "点击查看运行与状态")
            }
            if runtime.messagesPermission == .denied {
                return (DRColor.gold, "短信来源已暂停", "需要“完全磁盘访问权限”")
            }
            if !runtime.isHealthy {
                return (DRColor.gold, runtime.sidebarHealthHeadline, runtime.lastRuntimeNote)
            }
            if let recent = formattedLatestCapturedTime(store.sourceHealthStats.latestCapturedAt) {
                return (DRColor.good, "本地识别正常", "最近 \(recent)")
            }
            let groupedCount = store.sourceHealthStats.totalCount.formatted(.number.grouping(.automatic))
            return (DRColor.good, "本地识别正常", "已采集 \(groupedCount) 条")
        }
        switch store.healthStatus {
        case .healthy:
            if let recent = formattedLatestCapturedTime(store.sourceHealthStats.latestCapturedAt) {
                return (DRColor.good, "本地识别正常", "最近 \(recent)")
            }
            return (DRColor.good, "本地识别正常", "本地只读")
        case .paused:
            return (DRColor.gold, "本机识别已暂停", "点击恢复")
        case .warning(let failed):
            return (DRColor.gold, "需要处理", "\(failed) 条待处理异常")
        }
    }

    var body: some View {
        let state = presentation
        Button(action: onOpenOperations) {
            HStack(spacing: 10) {
                Circle()
                    .fill(state.dotColor)
                    .frame(width: 8, height: 8)
                    .background {
                        Circle()
                            .fill(state.dotColor.opacity(0.22))
                            .frame(width: 18, height: 18)
                    }

                VStack(alignment: .leading, spacing: 1) {
                    Text(state.headline)
                        .font(DRFont.subheadlineStrong)
                        .foregroundStyle(DRColor.ink)
                        .lineLimit(1)
                    Text(state.subline)
                        .font(DRFont.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(isHovered ? DRColor.hover : .clear, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help("打开设置 › 运行与状态 (⌘,)")
    }
}

/// Scopes SwiftUI `@Observable` dependency tracking to the enclosed subtree so mutations
/// (such as row selection or toolbar state) never invalidate sibling columns or `MacRootView.body`.
private struct MacIsolatedView<Content: View>: View {
    let content: () -> Content

    init(@ViewBuilder content: @escaping () -> Content) {
        self.content = content
    }

    var body: some View {
        content()
    }
}

/// Non-`@Observable` search debounce controller kept out of `@State` value mutation so individual
/// keystrokes during the 120ms debounce window never invalidate `MacRootView.body`.
@MainActor
private final class SearchDebounceController {
    var draftText: String = ""
    private var task: Task<Void, Never>?

    var isPending: Bool { task != nil }

    func schedule(next: String, isSearchPresented: Bool, commit: @escaping (String?) -> Void) {
        draftText = next
        task?.cancel()
        if next.isEmpty {
            task = nil
            commit(isSearchPresented ? "" : nil)
        } else {
            task = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(120))
                guard !Task.isCancelled, let self else { return }
                self.task = nil
                commit(next)
            }
        }
    }

    func reset() {
        task?.cancel()
        task = nil
        draftText = ""
    }
}

/// Master card-only list (`1B`) for `卡包 → 我的卡片`: grouped by bank with 1 compact row per card,
/// showing monthly todo badges only and opening full card details in the right pane on tap.
private struct WalletCardGroupsScrollListView: View {
    let groups: [WalletHoldingGroup]
    let store: WorkspaceStore
    let ui: PreviewUIActions
    let scrollbarGutter: CGFloat
    let onClearExpirySelection: () -> Void
    let onEditHolding: (HoldingRecord) -> Void
    let onOpenAirlineMember: (String) -> Void

    private struct BankSection: Identifiable {
        let id: String
        let title: String
        let items: [WalletHoldingGroup]
    }

    private var sections: [BankSection] {
        // When `查年费`, `查还款`, `待完成`, or single-bank filter is active, keep flat priority order.
        if store.walletUnwaivedAnnualFeeOnly
            || store.walletRepaymentMode
            || store.walletIncompleteTasksOnly
            || store.selectedInstitutionKey != nil {
            return [BankSection(id: "flat", title: "", items: groups)]
        }

        var bankOrder: [String] = []
        var bankMap: [String: (title: String, items: [WalletHoldingGroup])] = [:]
        var accounts: [WalletHoldingGroup] = []

        for group in groups {
            guard let holding = group.holding else { continue }
            if holding.kind != .card {
                accounts.append(group)
                continue
            }
            let key = IssuerRegistry.canonicalKey(for: holding.institution)
            let name = IssuerRegistry.canonicalName(for: holding.institution)
            if bankMap[key] == nil {
                bankOrder.append(key)
                bankMap[key] = (name, [group])
            } else {
                bankMap[key]?.items.append(group)
            }
        }

        var result = bankOrder.compactMap { key -> BankSection? in
            guard let entry = bankMap[key] else { return nil }
            return BankSection(id: "bank:\(key)", title: entry.title, items: entry.items)
        }
        if !accounts.isEmpty {
            result.append(BankSection(id: "accounts", title: "会员与账户", items: accounts))
        }
        return result
    }

    var body: some View {
        let feeMode = store.walletUnwaivedAnnualFeeOnly
        let repayMode = store.walletRepaymentMode
        let incompleteMode = store.walletIncompleteTasksOnly && !feeMode && !repayMode
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
                ForEach(Array(sections.enumerated()), id: \.element.id) { secIdx, section in
                    if !section.title.isEmpty {
                        HStack {
                            Text(section.title)
                                .font(DRFont.captionStrong)
                                .foregroundStyle(DRColor.dim)
                            Spacer()
                            Text(verbatim: section.id == "accounts" ? "\(section.items.count) 项" : "\(section.items.count) 张")
                                .font(DRFont.caption)
                                .foregroundStyle(DRColor.dim)
                                .monospacedDigit()
                        }
                        .padding(.horizontal, 18)
                        .padding(.top, secIdx == 0 ? 8 : 16)
                        .padding(.bottom, 4)
                    }

                    ForEach(section.items) { group in
                        if let holding = group.holding {
                            MacIsolatedView {
                                let todo = store.walletCardTodoSummary(for: holding.id, linkedRows: group.rows)
                                let isSelected: Bool = {
                                    guard let sel = store.selectedWalletRowId else { return false }
                                    return sel == "card::\(holding.id)" || sel.hasPrefix("\(holding.id)::")
                                }()
                                WalletCardListRowView(
                                    group: group,
                                    holding: holding,
                                    todo: todo,
                                    store: store,
                                    isSelected: isSelected,
                                    showAnnualFeeMode: feeMode,
                                    showRepaymentMode: repayMode,
                                    showIncompleteTasksMode: incompleteMode,
                                    onSelect: {
                                        onClearExpirySelection()
                                        if holding.kind == .card {
                                            store.selectedWalletRowId = "card::\(holding.id)"
                                        } else if let firstRow = group.rows.first {
                                            store.selectedWalletRowId = "\(holding.id)::\(firstRow.entitlement.id)"
                                        } else {
                                            onEditHolding(holding)
                                        }
                                    },
                                    onEditHolding: onEditHolding
                                )
                            }
                            .padding(.horizontal, 8)
                        }
                    }
                }
            }
            .padding(.bottom, 24)
            .drStableLegacyScrollbar()
        }
        .drStableLegacyScrollViewport(trailingContentMargin: scrollbarGutter)
        .scrollEdgeEffectStyle(.soft, for: .top)
        .clipped()
        .contentMargins(.trailing, scrollbarGutter, for: .scrollContent)
        .id("wallet-cards:\(store.selectedInstitutionKey ?? "all"):\(store.walletTodoOnly):\(store.walletIncompleteTasksOnly):\(store.walletRepaymentMode):\(store.walletUnwaivedAnnualFeeOnly)")
    }
}

/// Issuer-grouped scrollable list for `权益券 → 按状态`.
private struct BenefitsIssuerGroupsScrollListView: View {
    let groups: [BenefitIssuerGroup]
    let store: WorkspaceStore
    let scrollbarGutter: CGFloat
    let onClearExpirySelection: () -> Void
    let onOpenAirlineMember: (String) -> Void

    @State private var collapsedGroupIds: Set<String> = []
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
                ForEach(Array(groups.enumerated()), id: \.element.id) { index, group in
                    let isCollapsed = collapsedGroupIds.contains(group.id)
                    let topGap: CGFloat = index == 0 ? 10 : 18

                    Button {
                        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) {
                            if isCollapsed {
                                collapsedGroupIds.remove(group.id)
                            } else {
                                collapsedGroupIds.insert(group.id)
                            }
                        }
                    } label: {
                        HStack(spacing: 8) {
                            if let key = group.issuerKey {
                                IssuerMarkView(issuer: key, size: 22, cornerRadius: 6)
                            } else {
                                Image(systemName: "ticket")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(DRColor.dim)
                                    .frame(width: 22, height: 22)
                                    .background(DRColor.hover, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                            }

                            VStack(alignment: .leading, spacing: 1) {
                                Text(group.title)
                                    .font(DRFont.bodyStrong)
                                    .foregroundStyle(DRColor.ink)
                                    .lineLimit(1)
                                Text(group.subtitle)
                                    .font(DRFont.caption)
                                    .foregroundStyle(DRColor.dim)
                                    .lineLimit(1)
                            }

                            Spacer(minLength: 6)

                            Text(verbatim: "\(group.rows.count)")
                                .font(DRFont.captionStrong)
                                .foregroundStyle(DRColor.dim)
                                .monospacedDigit()

                            Image(systemName: "chevron.down")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(DRColor.dim)
                                .rotationEffect(.degrees(isCollapsed ? -90 : 0))
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal, 20)
                    .padding(.top, topGap)
                    .padding(.bottom, 6)

                    if !isCollapsed {
                        ForEach(group.rows) { row in
                            MacIsolatedView {
                                let rowKey = "benefit::\(row.entitlement.id)"
                                let isSelected = store.selectedBenefitRowId == rowKey
                                let linkedLast4 = row.contextHoldingId.flatMap { hid in
                                    store.holdings.first(where: { $0.id == hid })?.last4
                                }
                                WalletEntitlementRowView(
                                    row: row,
                                    store: store,
                                    isSelected: isSelected,
                                    onSelect: {
                                        onClearExpirySelection()
                                        store.selectedBenefitRowId = rowKey
                                    },
                                    onOpenAirlineMember: onOpenAirlineMember,
                                    primaryCardLast4: linkedLast4
                                )
                            }
                            .padding(.horizontal, 8)
                        }
                    }
                }
            }
            .padding(.bottom, 24)
            .drStableLegacyScrollbar()
        }
        .drStableLegacyScrollViewport(trailingContentMargin: scrollbarGutter)
        .scrollEdgeEffectStyle(.soft, for: .top)
        .clipped()
        .contentMargins(.trailing, scrollbarGutter, for: .scrollContent)
        .id("benefits-status:\(store.selectedInstitutionKey ?? "all"):\(store.selectedWalletStatus.rawValue)")
    }
}

/// Typed leaf wrapper for Discovery list rows that isolates `store.selectedOfferId` observation
/// while exposing real stored layout flags (`hideIssuerLogo`, `institutionContextKey`, `showDateInMeta`)
/// so SwiftUI always diffs row chrome accurately across Discovery and Institution switches.
private struct DiscoveryOfferRowCell: View {
    let summary: OfferSummary
    let store: WorkspaceStore
    let showDateInMeta: Bool
    let hideIssuerLogo: Bool
    let institutionContextKey: String?
    let onSelect: () -> Void
    let onEdit: () -> Void
    let onRequestIgnoreSeries: () -> Void
    let onRequestDelete: () -> Void
    let onActionError: (String) -> Void

    var body: some View {
        DiscoveryOfferRowView(
            summary: summary,
            store: store,
            isSelected: store.selectedOfferId == summary.id,
            showDateInMeta: showDateInMeta,
            hideIssuerLogo: hideIssuerLogo,
            institutionContextKey: institutionContextKey,
            onSelect: onSelect,
            onEdit: onEdit,
            onRequestIgnoreSeries: onRequestIgnoreSeries,
            onRequestDelete: onRequestDelete,
            onActionError: onActionError
        )
        .equatable()
    }
}

