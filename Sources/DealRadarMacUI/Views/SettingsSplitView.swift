import DealRadarAI
import DealRadarCore
import DealRadarMacEngine
#if canImport(ServiceManagement)
import ServiceManagement
#endif
#if canImport(AppKit)
import AppKit
#endif
import SwiftUI
import UserNotifications

/// Native macOS settings navigation and forms for the shared workspace.
public struct SettingsSplitView: View {
    @Bindable var store: WorkspaceStore
    @Binding var activeTab: SettingsTab
    let onOpenOffer: (String) -> Void
    let onOpenEntitlement: ((String) -> Void)?
    let onReauthenticateAirline: ((String) -> Void)?
    let onConnectAirline: ((String?) -> Void)?
    let onOpenReprocess: (() -> Void)?
    let onOpenOnboarding: (() -> Void)?
    let onOpenAI: (() -> Void)?
    let onOpenManualCreate: ((ManualCreateKind) -> Void)?

    // Consumed messages inline error flagging, async query cache & selection state
    @State private var selectedConsumedSourceId: String?
    @State private var editingErrorSourceId: String?
    @State private var draftErrorCategory: SourceErrorCategory = .falseNegative
    @State private var draftErrorNote: String = ""
    @State private var consumedTableVisibleLimit: Int = 6
    @State private var cachedConsumedItems: [ConsumedSourceSummary] = []
    @State private var cachedJSONLPayload: String = ""
    @State private var cachedFailedWeChatSample: ConsumedSourceSummary?
    @State private var showJSONLPreview = false
    @State private var jsonlExportScope: ConsumedSourceChannel? = nil
    @State private var launchAtLogin: Bool = false
    @State private var isSyncingLaunchAtLogin: Bool = false

    // Export F5 state
    @State private var exportFormat: ExportFormat = .markdown
    @State private var showExportPreview = false
    @State private var cachedExportPreviewText: String = ""

    // Trash multi-select & confirmation state
    @State private var selectedTrashOfferIds: Set<String> = []
    @State private var selectedTrashEntitlementIds: Set<String> = []
    @State private var confirmEmptyTrash = false
    @State private var purgeCandidate: PurgeCandidate?

    // Notification settings state
    @State private var hasLoadedNotificationPrefs: Bool = false
    @State private var quietHoursEnabled: Bool = true
    @State private var quietStartHour: Int = 23
    @State private var quietEndHour: Int = 8
    @State private var daytimeReminderHour: Int = 9

    // AI endpoint config state
    @State private var aiPrefs: AIRuntimePreferences = .defaultLocal

    // wx-db WeChat pull API config & room selection state
    @State private var wxDBPrefs: WxDBRuntimePreferences = .defaultUnconfigured
    @State private var wxDBTokenInput: String = ""
    @State private var wxDBRoomSearch: String = ""
    @State private var wxDBRoomKindFilter: WxDBRoomKind? = nil
    @State private var isWxDBRoomPickerExpanded: Bool = true
    @State private var confirmClearWxDBToken: Bool = false

    @State private var errorMessage: String?
    @State private var isRunningLibraryCleanup: Bool = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public enum ExportFormat: String, CaseIterable, Identifiable {
        case markdown = "Markdown"
        case json = "JSON"
        public var id: String { rawValue }
    }

    private struct ConsumedLoadTrigger: Equatable {
        let tab: SettingsTab
        let channel: ConsumedSourceChannel
        let outcome: SourceConsumptionOutcome?
        let flaggedOnly: Bool
        let stateVersion: Int
        let sourcesStateVersion: Int
    }

    private struct JSONLLoadTrigger: Equatable {
        let visible: Bool
        let scope: ConsumedSourceChannel?
        let stateVersion: Int
        let sourcesStateVersion: Int
    }

    private struct PurgeCandidate: Identifiable {
        enum Kind { case offer, entitlement }
        let kind: Kind
        let id: String
        let title: String
    }

    enum InitialState {
        case overview
        case flaggedJSONL
        case editingSourceError(SourceRecord)
        case exportPreview(ExportFormat)
    }

    public init(
        store: WorkspaceStore,
        activeTab: Binding<SettingsTab>,
        onOpenOffer: @escaping (String) -> Void,
        onOpenEntitlement: ((String) -> Void)? = nil,
        onReauthenticateAirline: ((String) -> Void)? = nil,
        onConnectAirline: ((String?) -> Void)? = nil,
        onOpenReprocess: (() -> Void)? = nil,
        onOpenOnboarding: (() -> Void)? = nil,
        onOpenAI: (() -> Void)? = nil,
        onOpenManualCreate: ((ManualCreateKind) -> Void)? = nil
    ) {
        self.init(store: store, activeTab: activeTab, initialState: .overview, onOpenOffer: onOpenOffer,
                  onOpenEntitlement: onOpenEntitlement,
                  onReauthenticateAirline: onReauthenticateAirline,
                  onConnectAirline: onConnectAirline,
                  onOpenReprocess: onOpenReprocess, onOpenOnboarding: onOpenOnboarding,
                  onOpenAI: onOpenAI, onOpenManualCreate: onOpenManualCreate)
    }

    init(
        store: WorkspaceStore,
        activeTab: Binding<SettingsTab>,
        initialState: InitialState,
        onOpenOffer: @escaping (String) -> Void,
        onOpenEntitlement: ((String) -> Void)? = nil,
        onReauthenticateAirline: ((String) -> Void)? = nil,
        onConnectAirline: ((String?) -> Void)? = nil,
        onOpenReprocess: (() -> Void)? = nil,
        onOpenOnboarding: (() -> Void)? = nil,
        onOpenAI: (() -> Void)? = nil,
        onOpenManualCreate: ((ManualCreateKind) -> Void)? = nil
    ) {
        self.store = store
        self._activeTab = activeTab
        self.onOpenOffer = onOpenOffer
        self.onOpenEntitlement = onOpenEntitlement
        self.onReauthenticateAirline = onReauthenticateAirline
        self.onConnectAirline = onConnectAirline
        self.onOpenReprocess = onOpenReprocess
        self.onOpenOnboarding = onOpenOnboarding
        self.onOpenAI = onOpenAI
        self.onOpenManualCreate = onOpenManualCreate

        switch initialState {
        case .overview:
            break
        case .flaggedJSONL:
            _showJSONLPreview = State(initialValue: true)
        case .editingSourceError(let source):
            _selectedConsumedSourceId = State(initialValue: source.id)
            _editingErrorSourceId = State(initialValue: source.id)
            _draftErrorCategory = State(initialValue: source.errorCategory ?? .falseNegative)
            _draftErrorNote = State(initialValue: source.errorNote ?? "")
        case .exportPreview(let format):
            _exportFormat = State(initialValue: format)
            _showExportPreview = State(initialValue: true)
            _cachedExportPreviewText = State(
                initialValue: format == .markdown ? store.exportLibraryMarkdown() : store.exportLibraryJSON()
            )
        }
    }

    public var body: some View {
        HStack(spacing: 0) {
            SettingsSidebarListView(
                store: store,
                selection: $activeTab,
                iconColor: tabIconColor
            )
            .frame(width: 248)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    switch activeTab {
                    case .operations:
                        operationsDashboardPane
                    case .consumed:
                        consumedDashboardPane
                    case .sources:
                        sourcesPane
                    case .notifications:
                        notificationsPane
                    case .walletExport:
                        walletExportPane
                    case .hiddenTrash:
                        hiddenAndTrashPane
                    }
                }
                .frame(maxWidth: 780, alignment: .leading)
                .padding(.leading, 22)
                .padding(.trailing, 30)
                .padding(.top, 18)
                .padding(.bottom, 24)
                .frame(maxWidth: .infinity, alignment: .leading)
                .drStableLegacyScrollbar()
            }
            .drStableLegacyScrollViewport()
            .scrollEdgeEffectStyle(.soft, for: .top)
            .ignoresSafeArea(.container, edges: .top)
            .background(DRColor.paper, ignoresSafeAreaEdges: .all)
            .id(activeTab)
            .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(DRColor.paper, ignoresSafeAreaEdges: .all)
        .navigationTitle("")
        .toolbar(removing: .title)
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .background {
            #if canImport(AppKit)
            WindowTitlebarChromeConfigurator(
                ensureUnifiedToolbar: true,
                clearInitialFirstResponder: true,
                firstResponderResetToken: activeTab.hashValue
            )
            #endif
        }
        .frame(minWidth: 760, idealWidth: 1080, minHeight: 630, idealHeight: 760)
        .onAppear {
            hasLoadedNotificationPrefs = false
            let storedStart = store.userProfile.quietStartHour
            let storedEnd = store.userProfile.quietEndHour
            quietHoursEnabled = (storedStart != storedEnd)
            quietStartHour = quietHoursEnabled ? storedStart : 23
            quietEndHour = quietHoursEnabled ? storedEnd : 8
            daytimeReminderHour = store.userProfile.daytimeReminderHour
            #if canImport(ServiceManagement)
            if store.runtime != nil {
                isSyncingLaunchAtLogin = true
                launchAtLogin = (SMAppService.mainApp.status == .enabled)
                isSyncingLaunchAtLogin = false
            }
            #endif
            if let runtime = store.runtime {
                aiPrefs = runtime.aiPreferences
                wxDBPrefs = runtime.wxDBPreferences
                Task {
                    await runtime.refreshDiagnostics()
                    if runtime.wxDBPreferences.enabled && runtime.wxDBStatus.isAvailable && runtime.availableWxDBRooms.isEmpty {
                        await runtime.loadWxDBRooms()
                    }
                }
            }
            if showExportPreview && cachedExportPreviewText.isEmpty {
                refreshExportPreviewAsync()
            }
            DispatchQueue.main.async {
                hasLoadedNotificationPrefs = true
            }
        }
        .onChange(of: store.runtime?.aiPreferences) { _, next in
            if let next { aiPrefs = next }
        }
        .onChange(of: store.runtime?.wxDBPreferences) { _, next in
            if let next { wxDBPrefs = next }
        }
        .onChange(of: store.consumedChannel) {
            editingErrorSourceId = nil
            consumedTableVisibleLimit = 6
        }
        .onChange(of: store.consumedOutcomeFilter) {
            editingErrorSourceId = nil
            consumedTableVisibleLimit = 6
        }
        .onDisappear {
            // Release up to 1,000 cached WeChat room summaries when Settings closes.
            store.runtime?.clearCachedWxDBRooms()
        }
        .onChange(of: store.consumedFlaggedOnly) {
            editingErrorSourceId = nil
            consumedTableVisibleLimit = 6
        }
        .task(id: ConsumedLoadTrigger(
            tab: activeTab,
            channel: store.consumedChannel,
            outcome: store.consumedOutcomeFilter,
            flaggedOnly: store.consumedFlaggedOnly,
            stateVersion: store.stateVersion,
            sourcesStateVersion: store.sourcesStateVersion
        )) {
            if activeTab == .consumed {
                cachedConsumedItems = await store.consumedSourcesAsync()
            } else if activeTab == .operations {
                if store.sourceHealthStats.failedCount > 0 {
                    let failedWx = await store.consumedSourcesAsync(
                        channel: .wechat,
                        outcome: .failed,
                        flaggedOnly: false,
                        limit: 1
                    )
                    cachedFailedWeChatSample = failedWx.first
                } else {
                    cachedFailedWeChatSample = nil
                }
            }
        }
        .task(id: JSONLLoadTrigger(
            visible: activeTab == .consumed && showJSONLPreview,
            scope: jsonlExportScope,
            stateVersion: store.stateVersion,
            sourcesStateVersion: store.sourcesStateVersion
        )) {
            guard activeTab == .consumed && showJSONLPreview else { return }
            cachedJSONLPayload = await store.exportFlaggedErrorCasesJSONLAsync(channel: jsonlExportScope)
        }
        .confirmationDialog("确定清除已保存的 wx-db Token？", isPresented: $confirmClearWxDBToken, titleVisibility: .visible) {
            Button("清除 Token", role: .destructive) {
                if let runtime = store.runtime {
                    Task {
                        await runtime.clearWxDBToken()
                        store.showToast("已清除 wx-db API Token")
                    }
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将从本机钥匙串移除 wx-db 鉴权 Token。")
        }
        .confirmationDialog(
            "确定要清空回收站吗？",
            isPresented: $confirmEmptyTrash,
            titleVisibility: .visible
        ) {
            Button("清空全部（不可恢复）", role: .destructive) {
                performSettingsChange {
                    try store.emptyTrash()
                    selectedTrashOfferIds.removeAll()
                    selectedTrashEntitlementIds.removeAll()
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将永久删除回收站内全部活动与权益；活跃卡包中的独立权益不受影响。")
        }
        .alert(item: $purgeCandidate) { item in
            Alert(
                title: Text("提前彻底删除「\(item.title)」？"),
                message: Text("彻底删除后将无法再从回收站恢复。"),
                primaryButton: .destructive(Text("彻底删除")) {
                    performSettingsChange {
                        switch item.kind {
                        case .offer:
                            try store.purgeOffer(id: item.id)
                            selectedTrashOfferIds.remove(item.id)
                        case .entitlement:
                            try store.purgeEntitlement(id: item.id)
                            selectedTrashEntitlementIds.remove(item.id)
                        }
                    }
                },
                secondaryButton: .cancel(Text("取消"))
            )
        }
        .alert("操作提示", isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("确定", role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private var sidebarSelection: Binding<SettingsTab?> {
        Binding(
            get: { activeTab },
            set: { if let tab = $0 { activeTab = tab } }
        )
    }

    private func tabIconColor(_ tab: SettingsTab) -> Color {
        switch tab {
        case .operations: return Color(red: 0.557, green: 0.557, blue: 0.576)
        case .consumed: return Color(red: 0.188, green: 0.643, blue: 0.424)
        case .sources: return Color(red: 0.478, green: 0.353, blue: 0.973)
        case .notifications: return Color(red: 0.898, green: 0.282, blue: 0.302)
        case .walletExport: return Color(red: 0.910, green: 0.475, blue: 0.047)
        case .hiddenTrash: return Color(red: 0.420, green: 0.447, blue: 0.502)
        }
    }

    // MARK: - Shared Settings Layout Helpers

    private func settingsPageHeader<Trailing: View>(
        _ title: String,
        @ViewBuilder trailing: () -> Trailing = { EmptyView() }
    ) -> some View {
        HStack(spacing: 10) {
            Text(title)
                .font(DRFont.metric)
                .foregroundStyle(DRColor.ink)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("settings.pane.title")
            Spacer()
            trailing()
        }
        .frame(minHeight: 28)
    }

    private func settingsSection<Content: View>(
        _ title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(DRFont.footnoteStrong)
                .foregroundStyle(DRColor.dim)
                .monospacedDigit()
                .padding(.leading, 4)

            VStack(alignment: .leading, spacing: 0) {
                content()
            }
            .drElevatedCard(cornerRadius: 14)
        }
    }

    private func settingsLazySection<Content: View>(
        _ title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(DRFont.footnoteStrong)
                .foregroundStyle(DRColor.dim)
                .monospacedDigit()
                .padding(.leading, 4)

            LazyVStack(alignment: .leading, spacing: 0) {
                content()
            }
            .drElevatedCard(cornerRadius: 14)
        }
    }

    private var settingsCardDivider: some View {
        Rectangle().fill(DRColor.line).frame(height: 1)
    }

    private func settingsRow<Trailing: View>(
        _ title: String,
        subtitle: String? = nil,
        @ViewBuilder trailing: () -> Trailing
    ) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(DRFont.bodyStrong)
                    .foregroundStyle(DRColor.ink)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(DRFont.footnote)
                        .foregroundStyle(DRColor.dim)
                        .monospacedDigit()
                }
            }
            Spacer(minLength: 10)
            trailing()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
    }

    private func settingsFieldRow<Field: View>(
        _ label: String,
        @ViewBuilder field: () -> Field
    ) -> some View {
        HStack(spacing: 12) {
            Text(label)
                .font(DRFont.bodyStrong)
                .foregroundStyle(DRColor.ink)
                .frame(width: 184, alignment: .leading)
            field()
                .labelsHidden()
                .textFieldStyle(.plain)
                .font(DRFont.body)
                .padding(.horizontal, 10)
                .frame(minHeight: 28)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(DRColor.paper, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(DRColor.line, lineWidth: 0.75)
                        .allowsHitTesting(false)
                }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private func formattedTimeHHmm(_ iso: String) -> String? {
        if let date = ISO8601Timestamp.date(from: iso) {
            let comps = Calendar.current.dateComponents([.hour, .minute], from: date)
            if let hour = comps.hour, let minute = comps.minute {
                return String(format: "%02d:%02d", hour, minute)
            }
        }
        guard iso.count >= 16 else { return nil }
        let start = iso.index(iso.startIndex, offsetBy: 11)
        let end = iso.index(iso.startIndex, offsetBy: 16)
        return String(iso[start..<end])
    }

    private func chineseShortDate(_ iso: String) -> String {
        if let date = ISO8601Timestamp.date(from: iso) {
            let comps = Calendar.current.dateComponents([.month, .day], from: date)
            if let month = comps.month, let day = comps.day {
                return "\(month)月\(day)日"
            }
        }
        if let civil = CivilDate(isoString: String(iso.prefix(10))) {
            return "\(civil.month)月\(civil.day)日"
        }
        return String(iso.prefix(10))
    }

    private func chineseConsumedTimestamp(_ iso: String) -> String {
        if let date = ISO8601Timestamp.date(from: iso) {
            let comps = Calendar.current.dateComponents([.month, .day, .hour, .minute], from: date)
            if let month = comps.month, let day = comps.day, let hour = comps.hour, let minute = comps.minute {
                return String(format: "%d月%d日 %02d:%02d", month, day, hour, minute)
            }
        }
        if iso.count >= 16, let civil = CivilDate(isoString: String(iso.prefix(10))) {
            let timeStart = iso.index(iso.startIndex, offsetBy: 11)
            let timeEnd = iso.index(iso.startIndex, offsetBy: 16)
            return "\(civil.month)月\(civil.day)日 \(iso[timeStart..<timeEnd])"
        }
        return iso
    }

    // MARK: - Tab 1: Operations & Health (Settings.dc.html)

    private var operationsDashboardPane: some View {
        let stats = store.sourceHealthStats
        let staleAirlines = store.airlineAccounts(forInstitutionKey: nil).filter { $0.entitlement.airlineMetadata.sessionNeedsReauth }
        let channelCounts = store.consumedChannelCounts()
        let paused = store.isRecognitionPaused

        // Live SMS subtitle: "实时监听 · 最近一条 HH:mm" when timestamp exists, falling back to count
        let smsOK = !paused && (store.runtime == nil || store.runtime?.messagesPermission == .authorized)
        let smsCountText = channelCounts.sms.formatted(.number.grouping(.automatic))
        let latestSMSTime = (stats.latestSMSReceivedAt ?? (channelCounts.sms > 0 ? stats.latestCapturedAt : nil))
            .flatMap(formattedTimeHHmm)
        let smsSubtitle: String = {
            if paused {
                return "已手动暂停 · 已采集 \(smsCountText) 条"
            }
            if !smsOK {
                return "需要“完全磁盘访问权限”"
            }
            if let latestSMSTime {
                return "实时监听 · 最近一条 \(latestSMSTime)"
            }
            return "实时监听 · 已采集 \(smsCountText) 条"
        }()

        // Live WeChat subtitle: distinguish group vs official account count + latest pull time (HH:mm)
        let wxConnected = store.runtime?.wxDBStatus.isAvailable ?? true
        let wxCountText = channelCounts.wechat.formatted(.number.grouping(.automatic))
        let latestWxTime = stats.latestWeChatReceivedAt.flatMap(formattedTimeHHmm)
        let selectedWxRooms = store.runtime?.wxDBPreferences.selectedRooms ?? []
        let configuredGroups = selectedWxRooms.filter { $0.kind == .group }.count
        let configuredBiz = selectedWxRooms.filter { $0.kind == .biz }.count
        let groupCount = configuredGroups > 0 || configuredBiz > 0
            ? configuredGroups
            : stats.wechatGroupStreamCount
        let bizCount = configuredGroups > 0 || configuredBiz > 0
            ? configuredBiz
            : stats.wechatOfficialStreamCount
        let wxSubtitle: String = {
            var roomParts: [String] = []
            if groupCount > 0 { roomParts.append("\(groupCount) 个群聊") }
            if bizCount > 0 { roomParts.append("\(bizCount) 个公众号") }
            var parts: [String] = []
            if !roomParts.isEmpty {
                parts.append(roomParts.joined(separator: "、"))
            }
            if let latestWxTime {
                parts.append("\(latestWxTime) 拉取")
            } else if !parts.isEmpty {
                parts.append("已拉取 \(wxCountText) 条")
            }
            return parts.isEmpty ? "经 wx-db API 拉取已选群聊与公众号" : parts.joined(separator: " · ")
        }()

        // Queue subtitle: pending count + today's processed count (SQL-aggregated in SourceHealthStats)
        let pendingTotal = max(stats.discoverPending, stats.factPending)
        let doneTotal = max(stats.discoverDone, stats.factDone)
        let todayProcessedCount = stats.todayProcessedCount
        let queueSubtitle: String = {
            let pendingText = "\(pendingTotal.formatted(.number.grouping(.automatic))) 项排队"
            if todayProcessedCount > 0 {
                return "\(pendingText) · 今天处理 \(todayProcessedCount.formatted(.number.grouping(.automatic))) 条"
            }
            if doneTotal > 0 {
                return "\(pendingText) · 累计处理 \(doneTotal.formatted(.number.grouping(.automatic))) 条"
            }
            return "\(pendingText) · 今天处理 0 条"
        }()

        return Group {
            settingsPageHeader("运行与状态") {
                Button(store.isRecognitionPaused ? "继续全部识别" : "暂停全部识别") {
                    store.toggleRecognitionPaused()
                }
                .buttonStyle(.drCompactNeutral)
            }

            // 1. 实时识别
            settingsSection("实时识别") {
                statusRow(
                    title: "短信与 iMessage",
                    subtitle: smsSubtitle,
                    status: paused ? "已暂停" : (smsOK ? "正常" : "暂停"),
                    isHealthy: smsOK
                )
                settingsCardDivider

                statusRow(
                    title: "微信 (wx-db)",
                    subtitle: wxSubtitle,
                    status: paused ? "已暂停" : (wxConnected ? "正常" : "未连接"),
                    isHealthy: !paused && wxConnected
                )
                settingsCardDivider

                let aiReady = store.runtime?.aiHealth.isReady ?? true
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("本机推理 oMLX")
                            .font(DRFont.bodyStrong)
                            .foregroundStyle(DRColor.ink)
                        Text("\(aiPrefs.localDecisionModel) 判定 · \(aiPrefs.localChatModel) 抽取与看图")
                            .font(DRFont.footnote)
                            .foregroundStyle(DRColor.dim)
                            .monospacedDigit()
                    }
                    Spacer(minLength: 8)
                    if !aiReady {
                        Button("检查配置…") {
                            activeTab = .sources
                        }
                        .buttonStyle(.drCompactNeutral)
                    }
                    HStack(spacing: 5) {
                        Circle()
                            .fill(aiReady ? DRColor.good : DRColor.gold)
                            .frame(width: 7, height: 7)
                        Text(aiReady ? "就绪" : "离线")
                            .font(DRFont.footnoteStrong)
                            .foregroundStyle(aiReady ? DRColor.good : DRColor.gold)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 11)
                settingsCardDivider

                statusRow(
                    title: "AI 识别队列",
                    subtitle: queueSubtitle,
                    status: paused ? "已暂停" : (pendingTotal == 0 ? "空闲" : "处理中"),
                    isHealthy: !paused
                )

                settingsCardDivider
                let allAirlines = store.airlineAccounts(forInstitutionKey: nil)
                let staleAirlines = allAirlines.filter(\.entitlement.airlineMetadata.sessionNeedsReauth).count
                let airlineSummarySubtitle: String = if allAirlines.isEmpty {
                    "尚未连接航司官网 · 可前往「数据源与模型」直接登录添加"
                } else if staleAirlines > 0 {
                    "已连接 \(allAirlines.count) 家航司 · \(staleAirlines) 家需重新登录"
                } else {
                    "已连接 \(allAirlines.count) 家航司 · 登录凭证正常"
                }
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("航司官网直连")
                            .font(DRFont.bodyStrong)
                            .foregroundStyle(DRColor.ink)
                        Text(airlineSummarySubtitle)
                            .font(DRFont.footnote)
                            .foregroundStyle(DRColor.dim)
                            .monospacedDigit()
                    }
                    Spacer(minLength: 8)
                    HStack(spacing: 5) {
                        let dotColor: Color = allAirlines.isEmpty ? DRColor.dim : (staleAirlines > 0 ? DRColor.gold : DRColor.good)
                        let stateLabel: String = allAirlines.isEmpty ? "未连接" : (staleAirlines > 0 ? "需续签" : "正常")
                        Circle()
                            .fill(dotColor)
                            .frame(width: 7, height: 7)
                        Text(stateLabel)
                            .font(DRFont.footnoteStrong)
                            .foregroundStyle(dotColor)
                    }
                    Button("管理…") {
                        activeTab = .sources
                    }
                    .buttonStyle(.drCompactNeutral)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 11)
            }

            // 2. 数据维护
            settingsSection("数据维护") {
                if let onOpenReprocess {
                    HStack(spacing: 14) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("按日期重新分析")
                                .font(DRFont.bodyStrong)
                                .foregroundStyle(DRColor.ink)
                            Text("将指定日期范围内已采集的消息重新送入本机模型识别")
                                .font(DRFont.footnote)
                                .foregroundStyle(DRColor.dim)
                        }
                        Spacer()
                        Button("按日期重新分析…", action: onOpenReprocess)
                            .buttonStyle(.drCompactNeutral)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 11)

                    settingsCardDivider
                }

                HStack(spacing: 14) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("资料库整理与去重")
                            .font(DRFont.bodyStrong)
                            .foregroundStyle(DRColor.ink)
                        Text("合并重复活动、修正分类与截止日期，并将噪声移入回收站（30 天可恢复）")
                            .font(DRFont.footnote)
                            .foregroundStyle(DRColor.dim)
                    }
                    Spacer()
                    if isRunningLibraryCleanup {
                        ProgressView()
                            .controlSize(.small)
                    }
                    Button(isRunningLibraryCleanup ? "整理中…" : "一键整理去重") {
                        guard !isRunningLibraryCleanup else { return }
                        isRunningLibraryCleanup = true
                        Task {
                            defer { isRunningLibraryCleanup = false }
                            do {
                                let report = try await store.runLibraryCleanup()
                                let changed = report.mergedDuplicateOffers
                                    + report.softDeletedNoiseOffers
                                    + report.normalizedCategories
                                    + report.normalizedDeadlines
                                    + report.normalizedIssuers
                                    + report.softDeletedFalseClaimEntitlements
                                if changed == 0 {
                                    store.showToast("资料库已很整洁，暂无可合并或清理项")
                                } else {
                                    store.showToast(
                                        "整理完成：合并重复 \(report.mergedDuplicateOffers) 条 · 移入回收站 \(report.softDeletedNoiseOffers) 条 · 修正分类 \(report.normalizedCategories) 条"
                                    )
                                }
                            } catch {
                                errorMessage = error.localizedDescription
                            }
                        }
                    }
                    .buttonStyle(.drCompactNeutral)
                    .disabled(isRunningLibraryCleanup)
                    .accessibilityIdentifier("settings.operations.libraryCleanup")
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 11)
            }

            // 3. 需要处理
            let attentionCount = (store.runtime?.messagesPermission == .denied ? 1 : 0)
                + (stats.failedCount > 0 ? 1 : 0)
                + (stats.pendingAttachmentRetryCount > 0 ? 1 : 0)
                + staleAirlines.count
            if attentionCount > 0 {
                settingsSection("需要处理 · \(attentionCount)") {
                    let permissionDenied = store.runtime?.messagesPermission == .denied

                    if let runtime = store.runtime, permissionDenied {
                        attentionRow(
                            icon: "exclamationmark.triangle",
                            title: "短信来源已暂停",
                            subtitle: "需要“完全磁盘访问权限”"
                        ) {
                            Button("打开系统设置…") { runtime.openFullDiskAccessSettings() }
                                .buttonStyle(.drCompactPrimary)
                        }
                    }

                    ForEach(Array(staleAirlines.enumerated()), id: \.element.id) { idx, acc in
                        if permissionDenied || idx > 0 { settingsCardDivider }
                        attentionRow(
                            icon: "exclamationmark.triangle",
                            title: "\(acc.entitlement.issuer)需要重新登录",
                            subtitle: acc.entitlement.airlineMetadata.lastRefreshedAt.map { "余额停在 \(chineseShortDate($0))" } ?? "历史快照"
                        ) {
                            Button("重新登录…") {
                                if let onReauthenticateAirline {
                                    onReauthenticateAirline(acc.entitlement.id)
                                } else if let onOpenEntitlement {
                                    onOpenEntitlement(acc.entitlement.id)
                                } else {
                                    store.openEntitlement(id: acc.entitlement.id, fromTitle: "设置")
                                }
                            }
                            .buttonStyle(.drCompactPrimary)
                        }
                    }

                    if stats.pendingAttachmentRetryCount > 0 {
                        if !staleAirlines.isEmpty || permissionDenied {
                            settingsCardDivider
                        }
                        attentionRow(
                            icon: "photo",
                            title: "\(stats.pendingAttachmentRetryCount) 张附件待重试",
                            subtitle: "等待 iCloud 图片附件就绪后自动重扫"
                        ) {
                            Button("立即重试") { store.retryPendingAttachments() }
                                .buttonStyle(.drCompactNeutral)
                        }
                    }

                    if stats.failedCount > 0 {
                        let failedWx = cachedFailedWeChatSample
                        if !staleAirlines.isEmpty || permissionDenied || stats.pendingAttachmentRetryCount > 0 {
                            settingsCardDivider
                        }
                        attentionRow(
                            icon: "exclamationmark.triangle",
                            title: "\(stats.failedCount) 条识别失败",
                            subtitle: failedWx.map { "\(displaySender(for: $0.source)) · 可重试或核对" } ?? "可在重试后自动恢复"
                        ) {
                            HStack(spacing: 8) {
                                if let wxSrc = failedWx, store.isWxDBSource(wxSrc.source) {
                                    Button {
                                        Task { await store.openWxDBContextInBrowser(sourceId: wxSrc.source.id) }
                                    } label: {
                                        HStack(spacing: 4) {
                                            Text("在 wx-db 中查看")
                                            Image(systemName: "arrow.up.right")
                                                .font(.system(size: 10, weight: .bold))
                                        }
                                    }
                                    .buttonStyle(.drCompactSecondary)
                                    .help("在浏览器中打开 wx-db 查看上下文")
                                }
                                Button("重试") { store.retryFailedSources() }
                                    .buttonStyle(.drCompactNeutral)
                            }
                        }
                    }
                }
            }

            // 4. 登录时启动
            HStack(spacing: 12) {
                Text("登录时启动")
                    .font(DRFont.bodyStrong)
                    .foregroundStyle(DRColor.ink)
                Spacer()
                Toggle("", isOn: $launchAtLogin)
                    .labelsHidden()
                    .toggleStyle(.drGreenSwitch)
                    .onChange(of: launchAtLogin) { _, enabled in
                        guard !isSyncingLaunchAtLogin, store.runtime != nil else { return }
                        #if canImport(ServiceManagement)
                        do {
                            if enabled {
                                try SMAppService.mainApp.register()
                                store.showToast("已开启登录时自动启动")
                            } else {
                                try SMAppService.mainApp.unregister()
                                store.showToast("已关闭登录时自动启动")
                            }
                        } catch {
                            isSyncingLaunchAtLogin = true
                            launchAtLogin = (SMAppService.mainApp.status == .enabled)
                            isSyncingLaunchAtLogin = false
                            errorMessage = "无法更新登录项设置：\(error.localizedDescription)"
                        }
                        #endif
                    }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 11)
            .drElevatedCard(cornerRadius: 14)
        }
    }

    private func statusRow(title: String, subtitle: String, status: String, isHealthy: Bool) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(DRFont.bodyStrong)
                    .foregroundStyle(DRColor.ink)
                Text(subtitle)
                    .font(DRFont.footnote)
                    .foregroundStyle(DRColor.dim)
                    .monospacedDigit()
            }
            Spacer()
            HStack(spacing: 5) {
                Circle()
                    .fill(isHealthy ? DRColor.good : DRColor.gold)
                    .frame(width: 7, height: 7)
                Text(status)
                    .font(DRFont.footnoteStrong)
                    .foregroundStyle(isHealthy ? DRColor.good : DRColor.gold)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
    }

    private func attentionRow<Action: View>(
        icon: String, title: String, subtitle: String, @ViewBuilder action: () -> Action
    ) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(DRColor.gold)
                .frame(width: 28, height: 28)
                .background(DRColor.sand, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(DRFont.bodyStrong)
                    .foregroundStyle(DRColor.ink)
                Text(subtitle)
                    .font(DRFont.footnote)
                    .foregroundStyle(DRColor.dim)
            }
            Spacer(minLength: 8)
            action()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
    }

    // MARK: - Tab 2: Consumed Messages (SettingsConsumed.dc.html)

    private var consumedDashboardPane: some View {
        let counts = store.consumedChannelCounts()
        let flagCounts = store.flaggedErrorCounts()
        let items = cachedConsumedItems
        let activeSelection = items.first(where: { $0.source.id == selectedConsumedSourceId }) ?? items.first
        let selectedIndex = activeSelection.flatMap { sel in items.firstIndex(where: { $0.source.id == sel.source.id }) } ?? 0
        let visibleCount = min(items.count, max(consumedTableVisibleLimit, selectedIndex + 1))
        let visibleItems = Array(items.prefix(visibleCount))

        return Group {
            // Header
            settingsPageHeader("已消费信息") {
                Button {
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) {
                        showJSONLPreview.toggle()
                    }
                } label: {
                    Label(
                        showJSONLPreview ? "收起 JSONL 预览" : "导出错例 JSONL · \(flagCounts.total)",
                        systemImage: showJSONLPreview ? "chevron.up" : "arrow.down.to.line"
                    )
                    .monospacedDigit()
                }
                .buttonStyle(.drCompactNeutral)
                .disabled(flagCounts.total == 0 && !showJSONLPreview)
            }

            // Filter bar
            HStack(spacing: 10) {
                // Crisp capsule segmented channel switcher
                let manualCount = max(0, store.sourceHealthStats.totalCount - counts.sms - counts.wechat)
                HStack(spacing: 2) {
                    consumedChannelSegment(
                        title: "短信 · \(counts.sms.formatted(.number.grouping(.automatic)))",
                        channel: .sms
                    )
                    consumedChannelSegment(
                        title: "微信 · \(counts.wechat.formatted(.number.grouping(.automatic)))",
                        channel: .wechat
                    )
                    if manualCount > 0 || store.consumedChannel == .manualImport {
                        consumedChannelSegment(
                            title: "手动 · \(manualCount.formatted(.number.grouping(.automatic)))",
                            channel: .manualImport
                        )
                    }
                }
                .padding(2)
                .background(DRColor.hover, in: Capsule())

                // Flat capsule outcome filter menu with single downward chevron
                Menu {
                    Button {
                        store.consumedOutcomeFilter = nil
                    } label: {
                        if store.consumedOutcomeFilter == nil {
                            Label("全部", systemImage: "checkmark")
                        } else {
                            Text("全部")
                        }
                    }
                    ForEach([SourceConsumptionOutcome.ingested, .merged, .filteredOut, .failed], id: \.self) { outcome in
                        Button {
                            store.consumedOutcomeFilter = outcome
                        } label: {
                            if store.consumedOutcomeFilter == outcome {
                                Label(consumedOutcomeLabel(outcome), systemImage: "checkmark")
                            } else {
                                Text(consumedOutcomeLabel(outcome))
                            }
                        }
                    }
                } label: {
                    Text("结果：\(consumedOutcomeLabel(store.consumedOutcomeFilter))")
                        .font(DRFont.footnoteStrong)
                        .foregroundStyle(DRColor.ink)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .focusEffectDisabled()
                .fixedSize()
                .padding(.leading, 12)
                .padding(.trailing, 24)
                .frame(minHeight: 32)
                .overlay(alignment: .trailing) {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(DRColor.dim)
                        .padding(.trailing, 10)
                        .allowsHitTesting(false)
                }
                .background(DRColor.hover, in: Capsule())

                Spacer()

                HStack(spacing: 8) {
                    Text("只看已标错例")
                        .font(DRFont.footnote)
                        .foregroundStyle(DRColor.dim)
                    Toggle("", isOn: consumedFlaggedSelection)
                        .labelsHidden()
                        .toggleStyle(.drGreenSwitch)
                }
            }

            if showJSONLPreview {
                jsonlPreviewCard
            }

            // 4-Column Consumed Log Table (no nested vertical ScrollView conflict)
            if items.isEmpty {
                WorkspaceEmptyStateView(
                    title: "当前筛选下没有消息",
                    message: "切换渠道或调整结果筛选。",
                    systemImage: "tray"
                )
                .frame(minHeight: 160)
                .drElevatedCard(cornerRadius: 14)
            } else {
                LazyVStack(spacing: 0) {
                    HStack(spacing: 10) {
                        Text("接收时间").frame(width: 92, alignment: .leading)
                        Text(store.consumedChannel == .wechat ? "会话" : "发送方").frame(width: 168, alignment: .leading)
                        Text("结果").frame(width: 72, alignment: .leading)
                        Text("处理摘要").frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .font(DRFont.captionStrong)
                    .foregroundStyle(DRColor.dim)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(DRColor.page)

                    ForEach(visibleItems, id: \.source.id) { summary in
                        let src = summary.source
                        let isSelected = activeSelection?.source.id == src.id
                        let outcome = src.errorFlag ? (label: "已标错例", tone: SemanticTag.Tone.destructive) : sourceOutcomeDisplay(summary.outcome)

                        settingsCardDivider

                        Button {
                            selectedConsumedSourceId = src.id
                            if src.errorFlag {
                                draftErrorCategory = src.errorCategory ?? .falseNegative
                                draftErrorNote = src.errorNote ?? ""
                                editingErrorSourceId = src.id
                            } else if editingErrorSourceId != src.id {
                                editingErrorSourceId = nil
                            }
                        } label: {
                            HStack(spacing: 10) {
                                Text(shortConsumedTimestamp(src.receivedAt))
                                    .foregroundStyle(DRColor.dim)
                                    .monospacedDigit()
                                    .lineLimit(1)
                                    .frame(width: 92, alignment: .leading)
                                Text(formattedSenderWithAuthor(for: src))
                                    .foregroundStyle(DRColor.ink)
                                    .lineLimit(1)
                                    .frame(width: 168, alignment: .leading)
                                SemanticTag(outcome.label, tone: outcome.tone)
                                    .frame(width: 72, alignment: .leading)
                                Text(verdictSummaryLine(summary))
                                    .font(isSelected ? DRFont.bodyStrong : DRFont.body)
                                    .foregroundStyle(summary.outcome == .filteredOut || summary.outcome == .failed ? DRColor.dim : DRColor.ink)
                                    .lineLimit(1)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .font(DRFont.body)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10.5)
                            .background(isSelected ? DRColor.tint : .clear)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }

                    if visibleCount < items.count {
                        settingsCardDivider
                        HStack {
                            Spacer()
                            Button("显示更多（还有 \(items.count - visibleCount) 条）") {
                                consumedTableVisibleLimit += 20
                            }
                            .buttonStyle(.drCompactNeutral)
                            Spacer()
                        }
                        .padding(.vertical, 10)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .drElevatedCard(cornerRadius: 14)

                // Bottom Selected Message Inspector & Quick Error Tagging Card
                if let selected = activeSelection {
                    consumedInspectorCard(selected)
                }
            }
        }
    }

    private func consumedChannelSegment(title: String, channel: ConsumedSourceChannel) -> some View {
        let isSelected = store.consumedChannel == channel
        return Button {
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.14)) {
                store.consumedChannel = channel
            }
        } label: {
            Text(title)
                .font(isSelected ? DRFont.footnoteStrong : DRFont.footnote)
                .foregroundStyle(isSelected ? DRColor.ink : DRColor.dim)
                .monospacedDigit()
                .padding(.horizontal, 12)
                .frame(height: 28)
                .background {
                    if isSelected {
                        Capsule()
                            .fill(DRColor.chipSurface)
                            .shadow(color: Color.black.opacity(0.08), radius: 2, y: 1)
                    }
                }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func displaySender(for src: SourceRecord) -> String {
        if let sender = src.senderId?.trimmingCharacters(in: .whitespacesAndNewlines), !sender.isEmpty {
            return sender
        }
        if let author = src.blocks.first?.author.trimmingCharacters(in: .whitespacesAndNewlines),
           !author.isEmpty, author != "issuer" {
            return author
        }
        switch src.kind {
        case .messages: return "本机短信"
        case .wxGroup: return "微信群聊"
        case .wxOfficial: return "微信公众号"
        case .manual, .poster: return "手动导入"
        }
    }

    private func formattedSenderWithAuthor(for src: SourceRecord) -> String {
        let primarySender = displaySender(for: src)
        guard let raw = src.blocks.first?.author.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty,
              raw != primarySender,
              raw != "issuer",
              raw != "手动导入" else {
            return primarySender
        }
        return "\(primarySender) · \(raw)"
    }

    private func consumedInspectorCard(_ summary: ConsumedSourceSummary) -> some View {
        let src = summary.source
        let isEditingNote = editingErrorSourceId == src.id || src.errorFlag
        let headerTitle = "\(formattedSenderWithAuthor(for: src)) · \(chineseConsumedTimestamp(src.receivedAt))"

        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Text(headerTitle)
                    .font(DRFont.bodyStrong)
                    .foregroundStyle(DRColor.ink)
                    .monospacedDigit()
                    .lineLimit(1)
                Spacer(minLength: 4)

                if let firstOfferId = summary.linkedOfferIds.first {
                    Button("打开活动") { onOpenOffer(firstOfferId) }
                        .buttonStyle(.drCompactNeutral)
                }

                // WeChat sources only: open in browser via wx-db (Handoff §8)
                if store.consumedChannel == .wechat && store.isWxDBSource(src) {
                    Button {
                        Task { await store.openWxDBContextInBrowser(sourceId: src.id) }
                    } label: {
                        HStack(spacing: 5) {
                            Text("在 wx-db 中查看")
                            Image(systemName: "arrow.up.right")
                                .font(.system(size: 10, weight: .bold))
                        }
                    }
                    .buttonStyle(.drCompactSecondary)
                    .help("在浏览器中打开 wx-db 查看上下文")
                }
            }

            // Raw message white quote box
            Text(src.rawText)
                .font(DRFont.body)
                .foregroundStyle(DRColor.ink)
                .lineSpacing(3)
                .textSelection(.enabled)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(DRColor.paper, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(DRColor.line, lineWidth: 0.5)
                        .allowsHitTesting(false)
                }

            // 6 Quick Error Tagging Pills (SettingsConsumed.dc.html)
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .top, spacing: 6) {
                    Text("标记错误：")
                        .font(DRFont.footnote)
                        .foregroundStyle(DRColor.dim)
                        .padding(.top, 5)

                    DRFlowLayout(spacing: 6, lineSpacing: 6) {
                        ForEach(SourceErrorCategory.allCases, id: \.self) { cat in
                            let isActive = src.errorFlag && src.errorCategory == cat
                            errorCategoryPill(cat: cat, src: src, isActive: isActive)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                if isEditingNote {
                    let noteBinding = Binding<String>(
                        get: {
                            editingErrorSourceId == src.id ? draftErrorNote : (src.errorNote ?? "")
                        },
                        set: { next in
                            if editingErrorSourceId != src.id {
                                editingErrorSourceId = src.id
                                draftErrorCategory = src.errorCategory ?? .falseNegative
                            }
                            draftErrorNote = next
                        }
                    )
                    let activeCategory = editingErrorSourceId == src.id
                        ? draftErrorCategory
                        : (src.errorCategory ?? .falseNegative)
                    HStack(spacing: 8) {
                        Text("备注（可选）：")
                            .font(DRFont.footnote)
                            .foregroundStyle(DRColor.dim)

                        TextField("备注", text: noteBinding, prompt: Text("补充预期提取或归属结果（选填）…"))
                            .labelsHidden()
                            .textFieldStyle(.plain)
                            .font(DRFont.body)
                            .padding(.horizontal, 10)
                            .frame(minHeight: 28)
                            .background(DRColor.paper, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay {
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(DRColor.line, lineWidth: 0.75)
                                    .allowsHitTesting(false)
                            }
                            .onSubmit {
                                do {
                                    _ = try store.flagSourceError(id: src.id, category: activeCategory, note: noteBinding.wrappedValue)
                                    editingErrorSourceId = nil
                                } catch {
                                    errorMessage = error.localizedDescription
                                }
                            }

                        Button("保存") {
                            do {
                                _ = try store.flagSourceError(id: src.id, category: activeCategory, note: noteBinding.wrappedValue)
                                editingErrorSourceId = nil
                            } catch {
                                errorMessage = error.localizedDescription
                            }
                        }
                        .buttonStyle(.drCompactPrimary)

                        if src.errorFlag {
                            Button("取消标记") {
                                do {
                                    _ = try store.clearSourceError(id: src.id)
                                    editingErrorSourceId = nil
                                } catch {
                                    errorMessage = error.localizedDescription
                                }
                            }
                            .buttonStyle(.drCompactNeutral)
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .drElevatedCard(cornerRadius: 14)
    }

    private func errorCategoryPill(cat: SourceErrorCategory, src: SourceRecord, isActive: Bool) -> some View {
        Button {
            if isActive {
                do {
                    _ = try store.clearSourceError(id: src.id)
                    if editingErrorSourceId == src.id { editingErrorSourceId = nil }
                } catch {
                    errorMessage = error.localizedDescription
                }
            } else {
                if editingErrorSourceId != src.id {
                    draftErrorNote = src.errorNote ?? ""
                }
                draftErrorCategory = cat
                editingErrorSourceId = src.id
                do {
                    _ = try store.flagSourceError(id: src.id, category: cat, note: draftErrorNote)
                } catch {
                    errorMessage = error.localizedDescription
                }
            }
        } label: {
            HStack(spacing: 4) {
                if isActive {
                    Image(systemName: "checkmark")
                        .font(.system(size: 10, weight: .bold))
                }
                Text(sourceErrorCategoryShortDisplay(cat))
            }
            .font(isActive ? DRFont.footnoteStrong : DRFont.footnote)
            .foregroundStyle(isActive ? Color.white : DRColor.ink)
            .fixedSize()
            .padding(.horizontal, 11)
            .frame(height: 26)
            .background(isActive ? DRColor.dangerSolid : DRColor.chipSurface, in: Capsule())
            .overlay {
                if !isActive {
                    Capsule()
                        .strokeBorder(DRColor.line, lineWidth: 0.5)
                        .allowsHitTesting(false)
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }

    private func jsonlScopeLabel(_ scope: ConsumedSourceChannel?) -> String {
        switch scope {
        case .none: return "全部渠道"
        case .sms: return "仅短信"
        case .wechat: return "仅微信"
        case .manualImport: return "仅手动导入"
        }
    }

    private var jsonlPreviewCard: some View {
        let payload = cachedJSONLPayload
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("错例 JSONL 预览")
                    .font(DRFont.bodyStrong)
                    .foregroundStyle(DRColor.ink)
                Spacer()

                Menu {
                    Button {
                        jsonlExportScope = nil
                    } label: {
                        if jsonlExportScope == nil {
                            Label("全部渠道", systemImage: "checkmark")
                        } else {
                            Text("全部渠道")
                        }
                    }
                    Button {
                        jsonlExportScope = .sms
                    } label: {
                        if jsonlExportScope == .sms {
                            Label("仅短信", systemImage: "checkmark")
                        } else {
                            Text("仅短信")
                        }
                    }
                    Button {
                        jsonlExportScope = .wechat
                    } label: {
                        if jsonlExportScope == .wechat {
                            Label("仅微信", systemImage: "checkmark")
                        } else {
                            Text("仅微信")
                        }
                    }
                    Button {
                        jsonlExportScope = .manualImport
                    } label: {
                        if jsonlExportScope == .manualImport {
                            Label("仅手动导入", systemImage: "checkmark")
                        } else {
                            Text("仅手动导入")
                        }
                    }
                } label: {
                    Text(jsonlScopeLabel(jsonlExportScope))
                        .font(DRFont.footnoteStrong)
                        .foregroundStyle(DRColor.ink)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .focusEffectDisabled()
                .fixedSize()
                .padding(.leading, 12)
                .padding(.trailing, 24)
                .frame(minHeight: 28)
                .overlay(alignment: .trailing) {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(DRColor.dim)
                        .padding(.trailing, 10)
                        .allowsHitTesting(false)
                }
                .background(DRColor.hover, in: Capsule())

                if store.runtime != nil {
                    Button("保存文件…") {
                        store.exportFlaggedErrorsToFile(channel: jsonlExportScope)
                    }
                    .buttonStyle(.drCompactNeutral)
                    .disabled(payload.isEmpty)
                }

                Button("复制 JSONL") {
                    copyTextToPasteboard(payload)
                    store.showToast("已复制 JSONL 到剪贴板")
                }
                .buttonStyle(.drCompactPrimary)
                .disabled(payload.isEmpty)
            }

            ScrollView {
                Text(payload.isEmpty ? "当前范围内暂无已标记错例。" : payload)
                    .font(DRFont.monoFootnote)
                    .foregroundStyle(DRColor.ink)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
            }
            .frame(height: 130)
            .background(DRColor.paper, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(DRColor.line, lineWidth: 0.5)
                    .allowsHitTesting(false)
            }
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .padding(14)
        .drElevatedCard(cornerRadius: 14)
    }

    private func consumedOutcomeLabel(_ filter: SourceConsumptionOutcome?) -> String {
        switch filter {
        case .none: return "全部"
        case .ingested: return "入库"
        case .merged: return "合并"
        case .filteredOut: return "已过滤"
        case .failed: return "失败"
        case .pending: return "待处理"
        }
    }

    private func shortConsumedTimestamp(_ iso: String) -> String {
        if let date = ISO8601Timestamp.date(from: iso) {
            let comps = Calendar.current.dateComponents([.month, .day, .hour, .minute], from: date)
            if let month = comps.month, let day = comps.day, let hour = comps.hour, let minute = comps.minute {
                return String(format: "%02d/%02d %02d:%02d", month, day, hour, minute)
            }
        }
        guard iso.count >= 16 else { return iso }
        let start = iso.index(iso.startIndex, offsetBy: 5)
        let end = iso.index(iso.startIndex, offsetBy: 16)
        return String(iso[start..<end]).replacingOccurrences(of: "-", with: "/").replacingOccurrences(of: "T", with: " ")
    }

    private var consumedFlaggedSelection: Binding<Bool> {
        Binding(
            get: { store.consumedFlaggedOnly },
            set: { isOn in
                store.consumedFlaggedOnly = isOn
            }
        )
    }

    // MARK: - Tab 3: Data Sources & Local Models

    private var sourcesPane: some View {
        Group {
            settingsPageHeader("数据源与模型")

            settingsSection("数据源") {
                settingsRow(
                    "信息（SMS / iMessage）",
                    subtitle: "只读 ~/Library/Messages/chat.db，支持附件延迟重试"
                ) {
                    if let runtime = store.runtime {
                        switch runtime.messagesPermission {
                        case .authorized:
                            SemanticTag("已授权", tone: .positive)
                        case .denied:
                            Button("前往开启完全磁盘访问") {
                                runtime.openFullDiskAccessSettings()
                            }
                            .buttonStyle(.drCompactNeutral)
                        case .unavailable(let reason):
                            SemanticTag(reason, tone: .neutral)
                        }
                    } else {
                        SemanticTag("合成预览", tone: .neutral)
                    }
                }

                settingsCardDivider

                settingsRow(
                    "wx-db（微信数据源）",
                    subtitle: "仅通过 API 拉取所选群聊与公众号，不读取微信数据库"
                ) {
                    if let runtime = store.runtime {
                        wxDBStatusTag(runtime.wxDBStatus)
                    } else {
                        SemanticTag("API 拉取 · 预览", tone: .accent)
                    }
                }

                if let runtime = store.runtime {
                    settingsCardDivider
                    wxDBConfigControls(runtime)
                }

                settingsCardDivider
                airlineDirectSourceSection
            }

            settingsSection("oMLX 本机混合推理") {
                settingsRow("连接状态") {
                    if let runtime = store.runtime {
                        switch runtime.aiHealth {
                        case .ready:
                            SemanticTag("已连接", tone: .positive)
                        case .modelMissing(let expected, _):
                            SemanticTag("缺少 \(expected)", tone: .warning)
                        case .offline:
                            SemanticTag("未连接", tone: .warning)
                        }
                    } else {
                        SemanticTag("合成预览", tone: .neutral)
                    }
                }

                settingsCardDivider
                settingsFieldRow("本机端点 URL") {
                    TextField("本机端点 URL", text: $aiPrefs.localBaseURLString)
                }

                settingsCardDivider
                settingsFieldRow("决策模型 (Decision API)") {
                    TextField("决策模型 (Decision API)", text: $aiPrefs.localDecisionModel)
                }

                settingsCardDivider
                settingsFieldRow("提取 / 视觉模型") {
                    TextField("提取 / 视觉模型", text: $aiPrefs.localChatModel)
                }
            }

            if let runtime = store.runtime {
                HStack {
                    Button("保存并检测连接") {
                        Task {
                            await runtime.saveAIPreferences(aiPrefs)
                            store.showToast(runtime.lastRuntimeNote)
                        }
                    }
                    .buttonStyle(.drCompactPrimary)
                    Spacer()
                }
            }

            if let onOpenOnboarding {
                settingsRow(
                    "首次使用引导",
                    subtitle: "初始化数据源与本机模型配置"
                ) {
                    Button("打开引导…", action: onOpenOnboarding)
                        .buttonStyle(.drCompactNeutral)
                }
                .drElevatedCard(cornerRadius: 14)
            }
        }
    }

    @ViewBuilder
    private var airlineDirectSourceSection: some View {
        let allAirlines = store.airlineAccounts(forInstitutionKey: nil)
        let runtime = store.runtime
        let loggedInCount = runtime.map { rt in
            allAirlines.filter { rt.hasSavedAirlineCredential(entitlementId: $0.id) }.count
        } ?? 0
        let staleCount = allAirlines.filter(\.entitlement.airlineMetadata.sessionNeedsReauth).count
        let autoEnabled = runtime?.airlineAutoRefreshEnabled ?? true
        let intervalHours = runtime?.airlineAutoRefreshIntervalHours ?? 12

        let subtitle: String = if allAirlines.isEmpty {
            "内置支持 \(AirlineMileageCatalog.pickerPresets.count) 家航司常旅客官网直连，凭证仅保存在本机钥匙串"
        } else if staleCount > 0 {
            "已连接 \(allAirlines.count) 家（\(staleCount) 家需续签）· \(autoEnabled ? "每 \(intervalHours) 小时自动刷新" : "已关闭自动刷新")"
        } else {
            "已连接 \(allAirlines.count) 家航司 · \(autoEnabled ? "每 \(intervalHours) 小时自动刷新" : "已关闭自动刷新")"
        }

        VStack(spacing: 0) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("航司官网直连同步")
                        .font(DRFont.bodyStrong)
                        .foregroundStyle(DRColor.ink)
                    Text(subtitle)
                        .font(DRFont.footnote)
                        .foregroundStyle(DRColor.dim)
                        .monospacedDigit()
                }
                Spacer(minLength: 8)

                if let runtime, !allAirlines.isEmpty {
                    Menu {
                        Toggle(
                            "开启定时自动同步",
                            isOn: Binding(
                                get: { runtime.airlineAutoRefreshEnabled },
                                set: { runtime.saveAirlineAutoRefreshPreferences(enabled: $0, intervalHours: runtime.airlineAutoRefreshIntervalHours) }
                            )
                        )
                        Divider()
                        ForEach([6, 12, 24], id: \.self) { hours in
                            Button("每 \(hours) 小时同步\(hours == intervalHours && autoEnabled ? " ✓" : "")") {
                                runtime.saveAirlineAutoRefreshPreferences(enabled: true, intervalHours: hours)
                            }
                        }
                    } label: {
                        Text(autoEnabled ? "每 \(intervalHours) 小时" : "自动同步已关")
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()

                    Button(runtime.isRefreshingAllAirlines ? "同步中…" : "全部同步") {
                        Task { await store.refreshAllAirlineAccounts() }
                    }
                    .buttonStyle(.drCompactNeutral)
                    .disabled(runtime.isRefreshingAllAirlines || loggedInCount == 0)
                }

                if let onConnectAirline {
                    Button {
                        onConnectAirline(nil)
                    } label: {
                        Label("连接航司…", systemImage: "plus")
                            .labelStyle(.titleAndIcon)
                    }
                    .buttonStyle(.drCompactPrimary)
                } else if allAirlines.isEmpty {
                    SemanticTag("未连接", tone: .neutral)
                } else if staleCount > 0 {
                    SemanticTag("\(staleCount) 家需续签", tone: .warning)
                } else {
                    SemanticTag("已连接 \(allAirlines.count) 家", tone: .positive)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 11)

            if !allAirlines.isEmpty {
                ForEach(allAirlines) { acc in
                    settingsCardDivider
                    let canonical = IssuerRegistry.canonicalName(for: acc.entitlement.issuer)
                    let displayTitle = AirlineMileageCatalog.displayName(for: canonical)
                    let presetSub = AirlineMileageCatalog.preset(for: canonical)?.displaySubtitle
                    let meta = acc.entitlement.airlineMetadata
                    let hasCred = store.hasSavedAirlineCredential(acc.id)
                    let leadingSub = (presetSub != nil && presetSub != displayTitle)
                        ? presetSub
                        : (meta.programName != displayTitle ? meta.programName : nil)
                    let detailBits = [leadingSub, meta.eliteTier, meta.memberNumber]
                        .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { !$0.isEmpty }
                        .joined(separator: " · ")

                    HStack(spacing: 10) {
                        IssuerMarkView(issuer: canonical, size: 22, cornerRadius: 5)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(displayTitle)
                                .font(DRFont.footnoteStrong)
                                .foregroundStyle(DRColor.ink)
                            if !detailBits.isEmpty {
                                Text(detailBits)
                                    .font(DRFont.caption)
                                    .foregroundStyle(DRColor.dim)
                                    .lineLimit(1)
                            }
                        }
                        Spacer(minLength: 8)
                        if meta.sessionNeedsReauth {
                            SemanticTag("需重新登录", tone: .warning)
                        } else if hasCred {
                            SemanticTag("直连正常", tone: .positive)
                        } else {
                            SemanticTag("未登录", tone: .neutral)
                        }
                        if let onReauthenticateAirline, meta.sessionNeedsReauth || !hasCred {
                            Button(meta.sessionNeedsReauth ? "重新登录…" : "登录…") {
                                onReauthenticateAirline(acc.id)
                            }
                            .buttonStyle(.drCompactNeutral)
                        } else if let onOpenEntitlement {
                            Button("查看") {
                                onOpenEntitlement(acc.id)
                            }
                            .buttonStyle(.drCompactNeutral)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 9)
                }
            }
        }
    }

    @ViewBuilder
    private func wxDBStatusTag(_ status: WxDBAvailability) -> some View {
        switch status {
        case .available(_, let messages, let articles):
            SemanticTag("已连接 · \(messages) 消息 / \(articles) 文章", tone: .positive)
        case .unauthorized:
            SemanticTag("Token 无效", tone: .warning)
        case .unconfigured:
            SemanticTag("未启用", tone: .neutral)
        case .unavailable:
            SemanticTag("未连接", tone: .warning)
        }
    }

    @ViewBuilder
    private func wxDBConfigControls(_ runtime: MacEngineRuntime) -> some View {
        settingsRow("启用 wx-db 微信数据源") {
            Toggle("", isOn: $wxDBPrefs.enabled)
                .labelsHidden()
                .toggleStyle(.drGreenSwitch)
                .onChange(of: wxDBPrefs.enabled) { _, enabled in
                    if !enabled && runtime.wxDBPreferences.enabled {
                        let nextPrefs = wxDBPrefs
                        Task {
                            await runtime.saveWxDBPreferences(nextPrefs, newAPIToken: nil)
                            store.showToast("已关闭 wx-db 微信数据源")
                        }
                    }
                }
        }

        if wxDBPrefs.enabled {
            settingsCardDivider
            settingsFieldRow("wx-db 服务地址") {
                TextField("wx-db 服务地址", text: $wxDBPrefs.baseURLString, prompt: Text("http://127.0.0.1:8787"))
            }

            settingsCardDivider
            settingsFieldRow("API Token") {
                SecureField(
                    "API Token",
                    text: $wxDBTokenInput,
                    prompt: Text(runtime.hasStoredWxDBToken ? "已存入钥匙串（留空保持不变）" : "WX_DB_API_TOKEN（留空则无鉴权）")
                )
            }

            settingsCardDivider
            HStack(spacing: 8) {
                Button("保存并连接") {
                    let nextToken = wxDBTokenInput.trimmingCharacters(in: .whitespacesAndNewlines)
                    Task {
                        await runtime.saveWxDBPreferences(
                            wxDBPrefs,
                            newAPIToken: nextToken.isEmpty ? nil : nextToken
                        )
                        wxDBTokenInput = ""
                        if runtime.wxDBStatus.isAvailable {
                            await runtime.loadWxDBRooms()
                            isWxDBRoomPickerExpanded = true
                        }
                        store.showToast(runtime.lastRuntimeNote)
                    }
                }
                .buttonStyle(.drCompactPrimary)

                Button(runtime.isLoadingWxDBRooms ? "刷新中…" : "刷新群聊与公众号") {
                    let nextToken = wxDBTokenInput.trimmingCharacters(in: .whitespacesAndNewlines)
                    Task {
                        await runtime.saveWxDBPreferences(
                            wxDBPrefs,
                            newAPIToken: nextToken.isEmpty ? nil : nextToken
                        )
                        wxDBTokenInput = ""
                        await runtime.loadWxDBRooms()
                        isWxDBRoomPickerExpanded = true
                        store.showToast(runtime.lastRuntimeNote)
                    }
                }
                .buttonStyle(.drCompactNeutral)
                .disabled(runtime.isLoadingWxDBRooms)

                if runtime.hasStoredWxDBToken {
                    Button("清除 Token", role: .destructive) {
                        confirmClearWxDBToken = true
                    }
                    .buttonStyle(DRPillButtonStyle(.destructive, compact: true))
                }
                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            if !wxDBPrefs.selectedRooms.isEmpty {
                settingsCardDivider
                settingsRow("已选监听会话") {
                    HStack(spacing: 8) {
                        Text("\(wxDBPrefs.selectedRooms.count) 个")
                            .font(DRFont.footnote)
                            .foregroundStyle(DRColor.dim)
                            .monospacedDigit()
                        Button(runtime.isSyncingWxDB ? "同步中…" : "立即同步微信") {
                            Task { await store.triggerWxDBLiveSync() }
                        }
                        .buttonStyle(.drCompactNeutral)
                        .disabled(runtime.isSyncingWxDB)
                    }
                }
            }

            if !runtime.availableWxDBRooms.isEmpty {
                let query = wxDBRoomSearch.trimmingCharacters(in: .whitespacesAndNewlines)
                let filtered = runtime.availableWxDBRooms.filter { room in
                    let kindOK = wxDBRoomKindFilter == nil || room.roomKind == wxDBRoomKindFilter
                    let queryOK = query.isEmpty
                        || room.title.localizedCaseInsensitiveContains(query)
                        || room.roomId.localizedCaseInsensitiveContains(query)
                    return kindOK && queryOK
                }

                settingsCardDivider
                DisclosureGroup(
                    "选择监听的群聊与公众号（已选 \(wxDBPrefs.selectedRooms.count) / 共 \(runtime.availableWxDBRooms.count)）",
                    isExpanded: $isWxDBRoomPickerExpanded
                ) {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            HStack(spacing: 6) {
                                Image(systemName: "magnifyingglass")
                                    .font(DRFont.footnote)
                                    .foregroundStyle(DRColor.dim)
                                TextField("搜索群聊或公众号名称…", text: $wxDBRoomSearch)
                                    .textFieldStyle(.plain)
                                if !wxDBRoomSearch.isEmpty {
                                    Button {
                                        wxDBRoomSearch = ""
                                    } label: {
                                        Image(systemName: "xmark.circle.fill")
                                            .font(DRFont.footnote)
                                            .foregroundStyle(DRColor.dim)
                                    }
                                    .buttonStyle(.borderless)
                                    .accessibilityLabel("清除搜索")
                                }
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(DRColor.hover, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                            CompactCapsuleSegmentedControl(
                                accessibilityLabel: "类型",
                                options: [WxDBRoomKind?.none, .some(.group), .some(.biz)],
                                selection: $wxDBRoomKindFilter
                            ) { kind in
                                switch kind {
                                case .none: "全部"
                                case .some(.group): "群聊"
                                case .some(.biz): "公众号"
                                }
                            }
                            .frame(width: 176)
                        }

                        let selectedRoomIDs = Set(wxDBPrefs.selectedRooms.map(\.roomId))
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 6) {
                                ForEach(filtered.prefix(150)) { room in
                                    if let roomKind = room.roomKind {
                                        let isSelected = selectedRoomIDs.contains(room.roomId)
                                        Toggle(isOn: Binding(
                                            get: { isSelected },
                                            set: { checked in
                                                if checked {
                                                    if !wxDBPrefs.selectedRooms.contains(where: { $0.roomId == room.roomId }) {
                                                        wxDBPrefs.selectedRooms.append(WxDBRoomSelection(
                                                            roomId: room.roomId,
                                                            title: room.title,
                                                            kind: roomKind
                                                        ))
                                                    }
                                                } else {
                                                    wxDBPrefs.selectedRooms.removeAll(where: { $0.roomId == room.roomId })
                                                }
                                                Task {
                                                    await runtime.saveWxDBPreferences(wxDBPrefs, newAPIToken: nil)
                                                }
                                            }
                                        )) {
                                            HStack(spacing: 6) {
                                                Text(room.title.isEmpty ? room.roomId : room.title)
                                                    .font(DRFont.footnoteStrong)
                                                    .foregroundStyle(DRColor.ink)
                                                    .lineLimit(1)
                                                SemanticTag(roomKind.displayTitle, tone: roomKind == .biz ? .accent : .neutral)
                                                Spacer()
                                                Text("\(room.messageCount) 条")
                                                    .font(DRFont.caption)
                                                    .foregroundStyle(DRColor.dim)
                                                    .monospacedDigit()
                                            }
                                        }
                                        .toggleStyle(.checkbox)
                                    }
                                }
                            }
                            .padding(.vertical, 4)
                        }
                        .frame(maxHeight: 220)
                    }
                    .padding(.top, 8)
                }
                .font(DRFont.bodyStrong)
                .foregroundStyle(DRColor.ink)
                .padding(.horizontal, 16)
                .padding(.vertical, 11)
            } else if runtime.wxDBStatus.isAvailable {
                settingsCardDivider
                Text("点击「刷新群聊与公众号」以勾选要监听的微信群或公众号。")
                    .font(DRFont.footnote)
                    .foregroundStyle(DRColor.dim)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
            }
        }
    }

    // MARK: - Tab 4: Notifications & Quiet Hours

    private var notificationsPane: some View {
        Group {
            settingsPageHeader("提醒与勿扰")

            settingsSection("通知") {
                settingsRow("通知渠道") {
                    if let runtime = store.runtime {
                        switch runtime.notificationAuthStatus {
                        case .authorized, .provisional:
                            SemanticTag("Mac 系统通知 · 已授权", tone: .positive)
                        case .denied:
                            HStack(spacing: 8) {
                                SemanticTag("系统通知已关闭", tone: .warning)
                                #if canImport(AppKit)
                                Button("打开通知设置…") {
                                    if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
                                        NSWorkspace.shared.open(url)
                                    }
                                }
                                .buttonStyle(.drCompactNeutral)
                                #endif
                            }
                        default:
                            Button("开启系统通知") {
                                Task {
                                    let granted = await runtime.requestNotificationAuthorization()
                                    store.showToast(granted ? "已开启 Mac 本地定时通知" : "未获得系统通知权限")
                                }
                            }
                            .buttonStyle(.drCompactNeutral)
                        }
                    } else {
                        Text("Mac 本地系统通知（仅定时提醒）")
                            .font(DRFont.footnote)
                            .foregroundStyle(DRColor.dim)
                    }
                }
            }

            settingsSection("提醒时间") {
                settingsRow("开启免打扰时段") {
                    Toggle("", isOn: $quietHoursEnabled)
                        .labelsHidden()
                        .toggleStyle(.drGreenSwitch)
                }

                settingsCardDivider
                settingsRow("免打扰开始") {
                    Stepper(String(format: "%02d:00", quietStartHour), value: $quietStartHour, in: 0...23)
                        .font(DRFont.body)
                        .foregroundStyle(quietHoursEnabled ? DRColor.ink : DRColor.dim)
                        .monospacedDigit()
                        .fixedSize()
                        .disabled(!quietHoursEnabled)
                }

                settingsCardDivider
                settingsRow("免打扰结束") {
                    Stepper(String(format: "%02d:00", quietEndHour), value: $quietEndHour, in: 0...23)
                        .font(DRFont.body)
                        .foregroundStyle(quietHoursEnabled ? DRColor.ink : DRColor.dim)
                        .monospacedDigit()
                        .fixedSize()
                        .disabled(!quietHoursEnabled)
                }

                settingsCardDivider
                settingsRow("纯日期白天提醒时刻") {
                    Stepper(String(format: "%02d:00", daytimeReminderHour), value: $daytimeReminderHour, in: 6...21)
                        .font(DRFont.body)
                        .foregroundStyle(DRColor.ink)
                        .monospacedDigit()
                        .fixedSize()
                }

                if let runtime = store.runtime {
                    settingsCardDivider
                    HStack {
                        Text("更改后自动保存并同步系统定时提醒")
                            .font(DRFont.footnote)
                            .foregroundStyle(DRColor.dim)
                        Spacer()
                        Button("立即同步系统提醒") {
                            Task {
                                if let sum = await runtime.reconcileNotifications() {
                                    store.showToast("提醒队列已同步（计划 \(sum.desiredCount) 条 · 新增 \(sum.addedCount) · 清理 \(sum.removedCount)）")
                                }
                            }
                        }
                        .buttonStyle(.drCompactNeutral)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                }
            }
            .onChange(of: quietHoursEnabled) { _, enabled in
                guard hasLoadedNotificationPrefs else { return }
                if enabled && quietStartHour == quietEndHour {
                    quietStartHour = 23
                    quietEndHour = 8
                }
                persistNotificationSettings()
            }
            .onChange(of: quietStartHour) { _, _ in
                guard hasLoadedNotificationPrefs, quietHoursEnabled else { return }
                persistNotificationSettings()
            }
            .onChange(of: quietEndHour) { _, _ in
                guard hasLoadedNotificationPrefs, quietHoursEnabled else { return }
                persistNotificationSettings()
            }
            .onChange(of: daytimeReminderHour) { _, _ in
                guard hasLoadedNotificationPrefs else { return }
                persistNotificationSettings()
            }

            settingsSection("默认提醒") {
                settingsRow("卡包与航司到期") {
                    Text("提前 7 天、1 天")
                        .font(DRFont.footnote)
                        .foregroundStyle(DRColor.dim)
                        .monospacedDigit()
                }
                settingsCardDivider
                settingsRow("跟踪截止") {
                    Text("提前 1 天、1 小时")
                        .font(DRFont.footnote)
                        .foregroundStyle(DRColor.dim)
                        .monospacedDigit()
                }
                settingsCardDivider
                settingsRow("定时开抢") {
                    Text("提前 10 分钟")
                        .font(DRFont.footnote)
                        .foregroundStyle(DRColor.dim)
                        .monospacedDigit()
                }
                settingsCardDivider
                settingsRow("未发复查") {
                    Text("逾期次日及第 8 天")
                        .font(DRFont.footnote)
                        .foregroundStyle(DRColor.dim)
                        .monospacedDigit()
                }
            }
        }
    }

    // MARK: - Tab 5: Wallet & F5 Local Export

    private var walletExportPane: some View {
        Group {
            settingsPageHeader("卡包与导出")

            settingsSection("个人卡包") {
                settingsRow(
                    "初始持卡录入已完成",
                    subtitle: "用于判断「不适用」与「待定」"
                ) {
                    Toggle(
                        "",
                        isOn: Binding(
                            get: { store.userProfile.catalogInitialized },
                            set: { store.setCatalogInitialized($0) }
                        )
                    )
                    .labelsHidden()
                    .toggleStyle(.drGreenSwitch)
                }

                settingsCardDivider
                settingsRow("当前资料库") {
                    Text("活动 \(store.activeOffers.count.formatted(.number.grouping(.automatic))) · 跟踪 \(store.trackedCampaigns(filter: .all).count.formatted(.number.grouping(.automatic))) · 卡片与账户 \(store.holdings.count.formatted(.number.grouping(.automatic)))")
                        .font(DRFont.footnote)
                        .foregroundStyle(DRColor.dim)
                        .monospacedDigit()
                }

                if onOpenManualCreate != nil || onOpenAI != nil {
                    settingsCardDivider
                    HStack(spacing: 8) {
                        if let onOpenManualCreate {
                            Button("新增卡片 / 账户") { onOpenManualCreate(.card) }
                                .buttonStyle(.drCompactNeutral)
                        }
                        if let onOpenAI {
                            Button("AI 识别银行卡截图", action: onOpenAI)
                                .buttonStyle(.drCompactNeutral)
                        }
                        Spacer()
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                }
            }

            settingsSection("导出个人资料库") {
                settingsRow("导出格式") {
                    HStack(spacing: 2) {
                        ForEach(ExportFormat.allCases) { format in
                            exportFormatSegment(format)
                        }
                    }
                    .padding(2)
                    .background(DRColor.hover, in: Capsule())
                }

                settingsCardDivider
                HStack(spacing: 8) {
                    if store.runtime != nil {
                        Button {
                            store.exportLibraryToFile(asJSON: exportFormat == .json)
                        } label: {
                            Label("保存 \(exportFormat.rawValue) 文件…", systemImage: "square.and.arrow.down")
                        }
                        .buttonStyle(.drCompactPrimary)
                    }

                    Button {
                        let format = exportFormat
                        Task {
                            let full = await store.exportLibraryAsync(asJSON: format == .json)
                            copyTextToPasteboard(full)
                            store.showToast("已复制 \(format.rawValue) 到剪贴板")
                        }
                    } label: {
                        Label("复制 \(exportFormat.rawValue)", systemImage: "doc.on.doc")
                    }
                    .buttonStyle(.drCompactNeutral)

                    Button(showExportPreview ? "收起预览" : "生成预览") {
                        showExportPreview.toggle()
                        if showExportPreview {
                            refreshExportPreviewAsync()
                        }
                    }
                    .buttonStyle(.drCompactNeutral)

                    Spacer()
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            }

            if showExportPreview {
                settingsSection("\(exportFormat.rawValue) 预览") {
                    ScrollView(showsIndicators: true) {
                        Text(cachedExportPreviewText)
                            .font(DRFont.monoFootnote)
                            .foregroundStyle(DRColor.ink)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(10)
                    }
                    .frame(height: 170)
                    .background(DRColor.paper, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(DRColor.line, lineWidth: 0.5)
                            .allowsHitTesting(false)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .padding(12)
                }
            }
        }
    }

    private func exportFormatSegment(_ format: ExportFormat) -> some View {
        let isSelected = exportFormat == format
        return Button {
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.14)) {
                exportFormat = format
                if showExportPreview {
                    refreshExportPreviewAsync(for: format)
                } else {
                    cachedExportPreviewText = ""
                }
            }
        } label: {
            Text(format.rawValue)
                .font(isSelected ? DRFont.footnoteStrong : DRFont.footnote)
                .foregroundStyle(isSelected ? DRColor.ink : DRColor.dim)
                .padding(.horizontal, 12)
                .frame(height: 24)
                .background {
                    if isSelected {
                        Capsule()
                            .fill(DRColor.chipSurface)
                            .shadow(color: Color.black.opacity(0.08), radius: 2, y: 1)
                    }
                }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private static let maxInlineExportPreviewChars = 32_000

    private func refreshExportPreviewAsync(for format: ExportFormat? = nil) {
        let targetFormat = format ?? exportFormat
        Task {
            let full = await store.exportLibraryAsync(asJSON: targetFormat == .json)
            guard exportFormat == targetFormat else { return }
            if full.count > Self.maxInlineExportPreviewChars {
                let prefix = String(full.prefix(Self.maxInlineExportPreviewChars))
                cachedExportPreviewText = prefix + "\n\n…（预览已截断，完整内容共 \(full.count) 字符，请使用「保存文件」或「复制」获取全量）"
            } else {
                cachedExportPreviewText = full
            }
        }
    }

    // MARK: - Tab 6: Hidden, Ignored Series & Full 30-Day Trash

    private var hiddenAndTrashPane: some View {
        let totalPicked = selectedTrashOfferIds.count + selectedTrashEntitlementIds.count
        let trashEmpty = store.trashedOffers.isEmpty && store.trashedEntitlements.isEmpty
        let dismissedOffers = store.dismissedOffers

        return Group {
            settingsPageHeader("隐藏与回收站")

            settingsLazySection("不感兴趣（单条隐藏） · \(dismissedOffers.count) 条") {
                if dismissedOffers.isEmpty {
                    Text("暂无单条隐藏的活动。")
                        .font(DRFont.footnote)
                        .foregroundStyle(DRColor.dim)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 14)
                } else {
                    ForEach(Array(dismissedOffers.enumerated()), id: \.element.id) { idx, offer in
                        if idx > 0 { settingsCardDivider }
                        HStack(spacing: 10) {
                            IssuerMarkView(issuer: offer.issuer, size: 22)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(offer.title)
                                    .font(DRFont.bodyStrong)
                                    .foregroundStyle(DRColor.ink)
                                Text(offer.benefit)
                                    .font(DRFont.footnote)
                                    .foregroundStyle(DRColor.dim)
                            }
                            Spacer()
                            Button("恢复") {
                                performSettingsChange { _ = try store.setOfferDismissed(offerId: offer.id, dismissed: false) }
                            }
                            .buttonStyle(.drCompactNeutral)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 11)
                    }
                }
            }

            settingsLazySection("永久忽略系列 · \(store.ignoredSeriesKeys.count) 个") {
                if store.ignoredSeriesKeys.isEmpty {
                    Text("暂无永久忽略的系列。可在活动右键菜单选择「永久忽略此系列」。")
                        .font(DRFont.footnote)
                        .foregroundStyle(DRColor.dim)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 14)
                } else {
                    ForEach(Array(store.ignoredSeriesKeys.enumerated()), id: \.element) { idx, key in
                        if idx > 0 { settingsCardDivider }
                        HStack(spacing: 10) {
                            Image(systemName: "nosign")
                                .font(.system(size: 15, weight: .medium))
                                .foregroundStyle(DRColor.dim)
                                .frame(width: 22, height: 22)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(friendlySeriesDisplayName(key))
                                    .font(DRFont.bodyStrong)
                                    .foregroundStyle(DRColor.ink)
                                Text("已永久忽略 · 后续同系列活动自动隐藏")
                                    .font(DRFont.footnote)
                                    .foregroundStyle(DRColor.dim)
                            }
                            Spacer()
                            Button("恢复系列") {
                                performSettingsChange { try store.unignoreSeries(key: key) }
                            }
                            .buttonStyle(.drCompactNeutral)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 11)
                    }
                }
            }

            settingsLazySection("回收站 · 保留 30 天") {
                if trashEmpty {
                    Text("回收站为空。已删除的活动与独立权益会在这里保留 30 天。")
                        .font(DRFont.footnote)
                        .foregroundStyle(DRColor.dim)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 14)
                } else {
                    let totalTrashCount = store.trashedOffers.count + store.trashedEntitlements.count
                    let allSelected = totalTrashCount > 0 && totalPicked == totalTrashCount

                    if !store.trashedOffers.isEmpty {
                        ForEach(Array(store.trashedOffers.enumerated()), id: \.element.id) { idx, offer in
                            if idx > 0 { settingsCardDivider }
                            HStack(spacing: 10) {
                                Toggle("选择\(offer.title)", isOn: Binding(
                                    get: { selectedTrashOfferIds.contains(offer.id) },
                                    set: { on in
                                        if on { selectedTrashOfferIds.insert(offer.id) } else { selectedTrashOfferIds.remove(offer.id) }
                                    }
                                ))
                                .labelsHidden()
                                .toggleStyle(.drCheckbox)
                                IssuerMarkView(issuer: offer.issuer, size: 22)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(offer.title)
                                        .font(DRFont.bodyStrong)
                                        .foregroundStyle(DRColor.ink)
                                    Text("活动 · \(offer.issuer) · \(offer.benefit) · \(trashRetentionText(deletedAt: offer.deletedAt))")
                                        .font(DRFont.footnote)
                                        .foregroundStyle(DRColor.dim)
                                }
                                Spacer()
                                Button("恢复") {
                                    performSettingsChange {
                                        try store.restoreOffers(ids: [offer.id])
                                        selectedTrashOfferIds.remove(offer.id)
                                    }
                                }
                                .buttonStyle(.drCompactNeutral)

                                Button("彻底删除", role: .destructive) {
                                    purgeCandidate = PurgeCandidate(kind: .offer, id: offer.id, title: offer.title)
                                }
                                .buttonStyle(DRPillButtonStyle(.destructive, compact: true))
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 11)
                        }
                    }

                    if !store.trashedEntitlements.isEmpty {
                        ForEach(Array(store.trashedEntitlements.enumerated()), id: \.element.id) { idx, ent in
                            if idx > 0 || !store.trashedOffers.isEmpty { settingsCardDivider }
                            HStack(spacing: 10) {
                                Toggle("选择\(ent.title)", isOn: Binding(
                                    get: { selectedTrashEntitlementIds.contains(ent.id) },
                                    set: { on in
                                        if on { selectedTrashEntitlementIds.insert(ent.id) } else { selectedTrashEntitlementIds.remove(ent.id) }
                                    }
                                ))
                                .labelsHidden()
                                .toggleStyle(.drCheckbox)
                                IssuerMarkView(issuer: ent.issuer, size: 22)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(ent.title)
                                        .font(DRFont.bodyStrong)
                                        .foregroundStyle(DRColor.ink)
                                    Text("独立权益 · \(ent.issuer) · \(ent.valueDisplay) · \(trashRetentionText(deletedAt: ent.deletedAt))")
                                        .font(DRFont.footnote)
                                        .foregroundStyle(DRColor.dim)
                                }
                                Spacer()
                                Button("恢复") {
                                    performSettingsChange {
                                        try store.restoreEntitlements(ids: [ent.id])
                                        selectedTrashEntitlementIds.remove(ent.id)
                                    }
                                }
                                .buttonStyle(.drCompactNeutral)

                                Button("彻底删除", role: .destructive) {
                                    purgeCandidate = PurgeCandidate(kind: .entitlement, id: ent.id, title: ent.title)
                                }
                                .buttonStyle(DRPillButtonStyle(.destructive, compact: true))
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 11)
                        }
                    }

                    settingsCardDivider
                    HStack(spacing: 8) {
                        Button(allSelected ? "取消全选" : "全选（\(totalTrashCount)）") {
                            if allSelected {
                                selectedTrashOfferIds.removeAll()
                                selectedTrashEntitlementIds.removeAll()
                            } else {
                                selectedTrashOfferIds = Set(store.trashedOffers.map(\.id))
                                selectedTrashEntitlementIds = Set(store.trashedEntitlements.map(\.id))
                            }
                        }
                        .buttonStyle(.drCompactNeutral)

                        Button("批量恢复所选（\(totalPicked)）") {
                            performSettingsChange {
                                if !selectedTrashOfferIds.isEmpty {
                                    try store.restoreOffers(ids: selectedTrashOfferIds.sorted())
                                    selectedTrashOfferIds.removeAll()
                                }
                                if !selectedTrashEntitlementIds.isEmpty {
                                    try store.restoreEntitlements(ids: selectedTrashEntitlementIds.sorted())
                                    selectedTrashEntitlementIds.removeAll()
                                }
                            }
                        }
                        .buttonStyle(.drCompactPrimary)
                        .disabled(totalPicked == 0)

                        Spacer()

                        Button("清空回收站", role: .destructive) {
                            confirmEmptyTrash = true
                        }
                        .buttonStyle(DRPillButtonStyle(.destructive, compact: true))
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                }
            }
        }
    }

    private func persistNotificationSettings() {
        store.updateNotificationSettings(
            quietStartHour: quietHoursEnabled ? quietStartHour : 0,
            quietEndHour: quietHoursEnabled ? quietEndHour : 0,
            daytimeReminderHour: daytimeReminderHour
        )
        store.scheduleNotificationReconcile()
    }

    private func friendlySeriesDisplayName(_ key: String) -> String {
        store.seriesDisplayName(for: key)
    }

    private func trashRetentionText(deletedAt: String?) -> String {
        guard let deletedAt, let deletedDate = ISO8601Timestamp.date(from: deletedAt) else {
            return "30 天内可恢复"
        }
        let cal = DRCalendar.local()
        let refComps = DateComponents(year: store.referenceDate.year, month: store.referenceDate.month, day: store.referenceDate.day)
        let refDate = cal.date(from: refComps) ?? Date()
        let elapsedDays = cal.dateComponents([.day], from: cal.startOfDay(for: deletedDate), to: refDate).day ?? 0
        let remaining = max(0, 30 - max(0, elapsedDays))
        return remaining == 0 ? "今天到期清理" : "剩余 \(remaining) 天可恢复"
    }

    private func performSettingsChange(_ action: () throws -> Void) {
        do {
            try action()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func verdictSummaryLine(_ summary: ConsumedSourceSummary) -> String {
        switch summary.outcome {
        case .ingested:
            if let firstID = summary.linkedOfferIds.first,
               let title = store.offerTitle(id: firstID) {
                return "已提取并入库 · \(title)"
            }
            if !summary.linkedReceiptFactIds.isEmpty {
                return "已提取个人回执事实（\(summary.linkedReceiptFactIds.count) 条）"
            }
            return "已完成识别并入库"
        case .merged:
            if let firstID = summary.linkedOfferIds.first,
               let title = store.offerTitle(id: firstID) {
                return "已合并至已有活动 · \(title)"
            }
            return "已合并补充至已有活动"
        case .filteredOut:
            return "本地规则预过滤 · 判为非优惠或营销广告"
        case .failed:
            return "识别失败 · 可在运行状态重新排队或标记错例"
        case .pending:
            return "待本机识别队列处理"
        }
    }
}

/// Isolated Settings sidebar list so typing or toggling inside any Settings detail pane
/// never recomputes `operationsAttentionCount` / `airlineAccounts` or invalidates the sidebar.
private struct SettingsSidebarListView: View {
    let store: WorkspaceStore
    @Binding var selection: SettingsTab
    let iconColor: (SettingsTab) -> Color

    private var operationsAttentionCount: Int {
        var count = 0
        if store.runtime?.messagesPermission == .denied { count += 1 }
        if store.sourceHealthStats.failedCount > 0 { count += 1 }
        if store.sourceHealthStats.pendingAttachmentRetryCount > 0 { count += 1 }
        let staleAirlines = store.airlineAccounts(forInstitutionKey: nil).filter {
            $0.entitlement.airlineMetadata.sessionNeedsReauth
        }
        count += staleAirlines.count
        return count
    }

    var body: some View {
        let attentionCount = operationsAttentionCount
        DRFloatingGlassSidebar(topClearance: 36) {
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(SettingsTab.allCases, id: \.self) { tab in
                        let isSelected = selection == tab
                        DRSidebarRow(
                            title: tab.title,
                            isSelected: isSelected,
                            action: { selection = tab }
                        ) {
                            Image(systemName: tab.systemImage)
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(width: 22, height: 22)
                                .background(iconColor(tab), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        } trailing: {
                            if tab == .operations && attentionCount > 0 {
                                Text("\(attentionCount)")
                                    .font(isSelected ? DRFont.footnoteStrong : DRFont.footnote)
                                    .foregroundStyle(DRColor.dim)
                                    .monospacedDigit()
                            }
                        }
                        .accessibilityIdentifier("settings.tab.\(tab.rawValue)")
                    }
                }
                .padding(.horizontal, 8)
                .padding(.top, 4)
                .padding(.bottom, 12)
            }
            .scrollEdgeEffectStyle(.soft, for: .top)
            .clipped()
        }
        .padding(.leading, 8)
        .padding(.top, 8)
        .padding(.bottom, 8)
        .padding(.trailing, 8)
        .ignoresSafeArea(.container, edges: .top)
    }
}

