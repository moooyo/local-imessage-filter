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
    let onOpenReprocess: (() -> Void)?
    let onOpenOnboarding: (() -> Void)?
    let onOpenAI: (() -> Void)?
    let onOpenManualCreate: ((ManualCreateKind) -> Void)?

    // Consumed messages inline error flagging & selection state
    @State private var selectedConsumedSourceId: String?
    @State private var editingErrorSourceId: String?
    @State private var draftErrorCategory: SourceErrorCategory = .falseNegative
    @State private var draftErrorNote: String = ""
    @State private var showJSONLPreview = false
    @State private var jsonlExportScope: ConsumedSourceChannel? = nil
    @State private var launchAtLogin: Bool = false
    @State private var isSyncingLaunchAtLogin: Bool = false

    // Export F5 state
    @State private var exportFormat: ExportFormat = .markdown
    @State private var showExportPreview = false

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

    // AI endpoint & temporary remote backfill config state
    @State private var aiPrefs: AIRuntimePreferences = .defaultLocal
    @State private var remoteAPIKeyInput: String = ""
    @State private var isStartingBackfill: Bool = false
    @State private var confirmClearRemoteKey: Bool = false

    // wx-db WeChat pull API config & room selection state
    @State private var wxDBPrefs: WxDBRuntimePreferences = .defaultUnconfigured
    @State private var wxDBTokenInput: String = ""
    @State private var wxDBRoomSearch: String = ""
    @State private var wxDBRoomKindFilter: WxDBRoomKind? = nil
    @State private var isWxDBRoomPickerExpanded: Bool = true
    @State private var confirmClearWxDBToken: Bool = false

    @State private var errorMessage: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public enum ExportFormat: String, CaseIterable, Identifiable {
        case markdown = "Markdown"
        case json = "JSON"
        public var id: String { rawValue }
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
        case remoteBackfill(AIRuntimePreferences)
    }

    public init(
        store: WorkspaceStore,
        activeTab: Binding<SettingsTab>,
        onOpenOffer: @escaping (String) -> Void,
        onOpenReprocess: (() -> Void)? = nil,
        onOpenOnboarding: (() -> Void)? = nil,
        onOpenAI: (() -> Void)? = nil,
        onOpenManualCreate: ((ManualCreateKind) -> Void)? = nil
    ) {
        self.init(store: store, activeTab: activeTab, initialState: .overview, onOpenOffer: onOpenOffer,
                  onOpenReprocess: onOpenReprocess, onOpenOnboarding: onOpenOnboarding,
                  onOpenAI: onOpenAI, onOpenManualCreate: onOpenManualCreate)
    }

    init(
        store: WorkspaceStore,
        activeTab: Binding<SettingsTab>,
        initialState: InitialState,
        onOpenOffer: @escaping (String) -> Void,
        onOpenReprocess: (() -> Void)? = nil,
        onOpenOnboarding: (() -> Void)? = nil,
        onOpenAI: (() -> Void)? = nil,
        onOpenManualCreate: ((ManualCreateKind) -> Void)? = nil
    ) {
        self.store = store
        self._activeTab = activeTab
        self.onOpenOffer = onOpenOffer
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
        case .remoteBackfill(let preferences):
            _aiPrefs = State(initialValue: preferences)
        }
    }

    public var body: some View {
        let flaggedCount = store.flaggedErrorCounts().total
        let attentionCount = operationsAttentionCount

        NavigationSplitView {
            List(SettingsTab.allCases, selection: sidebarSelection) { tab in
                HStack(spacing: 10) {
                    Image(systemName: tab.systemImage)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 22, height: 22)
                        .background(tabIconColor(tab), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    Text(tab.title)
                        .font(DRFont.body)
                        .lineLimit(1)
                }
                .badge(tab == .operations ? attentionCount : (tab == .consumed ? flaggedCount : 0))
                .accessibilityIdentifier("settings.tab.\(tab.rawValue)")
                .tag(tab)
            }
            .listStyle(.sidebar)
            .scrollEdgeEffectStyle(.soft, for: .top)
            .toolbar(removing: .sidebarToggle)
            .navigationSplitViewColumnWidth(min: 200, ideal: 232, max: 260)
        } detail: {
            Group {
                if activeTab == .operations {
                    ScrollView {
                        operationsDashboardPane
                            .padding(.top, 22)
                            .padding(.horizontal, 30)
                            .padding(.bottom, 24)
                    }
                    .scrollEdgeEffectStyle(.soft, for: .top)
                    .background(DRColor.paper)
                } else if activeTab == .consumed {
                    ScrollView {
                        consumedDashboardPane
                            .padding(.top, 22)
                            .padding(.horizontal, 30)
                            .padding(.bottom, 24)
                    }
                    .scrollEdgeEffectStyle(.soft, for: .top)
                    .background(DRColor.paper)
                } else {
                    Form {
                        Section {
                            EmptyView()
                        } header: {
                            Text(activeTab.title)
                                .font(DRFont.metric)
                                .foregroundStyle(DRColor.ink)
                                .textCase(nil)
                                .accessibilityAddTraits(.isHeader)
                                .accessibilityIdentifier("settings.pane.title")
                                .padding(.top, 4)
                                .padding(.bottom, 2)
                        }

                        switch activeTab {
                        case .sources:
                            sourcesPane
                        case .notifications:
                            notificationsPane
                        case .walletExport:
                            walletExportPane
                        case .hiddenTrash:
                            hiddenAndTrashPane
                        case .operations, .consumed:
                            EmptyView()
                        }
                    }
                    .formStyle(.grouped)
                    .scrollEdgeEffectStyle(.soft, for: .top)
                }
            }
            .id(activeTab)
            .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
        }
        .navigationTitle("")
        .toolbar(removing: .title)
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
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
        .onChange(of: store.consumedChannel) { editingErrorSourceId = nil }
        .onChange(of: store.consumedOutcomeFilter) { editingErrorSourceId = nil }
        .onChange(of: store.consumedFlaggedOnly) { editingErrorSourceId = nil }
        .confirmationDialog("确定清除已保存的远程 API Key？", isPresented: $confirmClearRemoteKey, titleVisibility: .visible) {
            Button("清除 Key", role: .destructive) {
                if let runtime = store.runtime {
                    Task {
                        await runtime.clearRemoteAPIKey()
                        store.showToast("已清除远程 API Key")
                    }
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将从本机钥匙串移除远程回扫 API Key。")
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
        case .operations: return Color(red: 0.0, green: 0.478, blue: 1.0)
        case .consumed: return Color(red: 0.188, green: 0.643, blue: 0.424)
        case .sources: return Color(red: 0.478, green: 0.353, blue: 0.973)
        case .notifications: return Color(red: 0.898, green: 0.282, blue: 0.302)
        case .walletExport: return Color(red: 0.910, green: 0.475, blue: 0.047)
        case .hiddenTrash: return Color(red: 0.420, green: 0.447, blue: 0.502)
        }
    }

    private var operationsAttentionCount: Int {
        var count = 0
        if store.runtime?.messagesPermission == .denied { count += 1 }
        if store.sourceHealthStats.failedCount > 0 { count += 1 }
        if store.sourceHealthStats.pendingAttachmentRetryCount > 0 { count += 1 }
        let staleAirlines = store.airlineAccounts(forInstitutionKey: nil).filter { $0.entitlement.airlineMetadata.sessionNeedsReauth }
        count += staleAirlines.count
        return count
    }

    // MARK: - Tab 1: Operations & Health (Settings.dc.html)

    private var operationsDashboardPane: some View {
        let stats = store.sourceHealthStats
        let staleAirlines = store.airlineAccounts(forInstitutionKey: nil).filter { $0.entitlement.airlineMetadata.sessionNeedsReauth }

        return VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 10) {
                Text("运行与状态")
                    .font(DRFont.metric)
                    .foregroundStyle(DRColor.ink)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("settings.pane.title")
                Spacer()
                Button(store.isRecognitionPaused ? "继续全部识别" : "暂停全部识别") {
                    store.toggleRecognitionPaused()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            // 1. 实时识别
            VStack(alignment: .leading, spacing: 8) {
                Text("实时识别")
                    .font(DRFont.footnoteStrong)
                    .foregroundStyle(DRColor.dim)
                    .padding(.leading, 4)

                VStack(spacing: 0) {
                    let paused = store.isRecognitionPaused
                    let smsOK = !paused && (store.runtime == nil || store.runtime?.messagesPermission == .authorized)
                    let smsCountText = store.consumedChannelCounts().sms.formatted(.number.grouping(.automatic))
                    statusRow(
                        title: "短信与 iMessage",
                        subtitle: paused ? "已手动暂停 · 已采集 \(smsCountText) 条" : (smsOK ? "实时监听 · 已采集 \(smsCountText) 条" : "需要“完全磁盘访问权限”"),
                        status: paused ? "已暂停" : (smsOK ? "正常" : "暂停"),
                        isHealthy: smsOK
                    )
                    Rectangle().fill(DRColor.line).frame(height: 1)

                    let wxConnected = store.runtime?.wxDBStatus.isAvailable ?? true
                    let wxRooms = store.runtime?.wxDBPreferences.selectedRooms.count ?? 0
                    let wxCountText = store.consumedChannelCounts().wechat.formatted(.number.grouping(.automatic))
                    statusRow(
                        title: "微信（wx-db）",
                        subtitle: wxRooms > 0 ? "\(wxRooms) 个已选会话 · 已拉取 \(wxCountText) 条" : "经 wx-db API 拉取已选群聊与公众号",
                        status: paused ? "已暂停" : (wxConnected ? "正常" : "未连接"),
                        isHealthy: !paused && wxConnected
                    )
                    Rectangle().fill(DRColor.line).frame(height: 1)

                    let aiReady = store.runtime?.aiHealth.isReady ?? true
                    statusRow(
                        title: "本机推理 oMLX",
                        subtitle: "\(aiPrefs.localDecisionModel) 判定 · \(aiPrefs.localChatModel) 抽取与看图",
                        status: aiReady ? "就绪" : "离线",
                        isHealthy: aiReady
                    )
                    Rectangle().fill(DRColor.line).frame(height: 1)

                    let pendingTotal = stats.discoverPending + stats.factPending
                    let doneTotal = stats.discoverDone + stats.factDone
                    statusRow(
                        title: "AI 识别队列",
                        subtitle: "\(pendingTotal.formatted(.number.grouping(.automatic))) 项排队 · 已处理 \(doneTotal.formatted(.number.grouping(.automatic))) 条",
                        status: paused ? "已暂停" : (pendingTotal == 0 ? "空闲" : "处理中"),
                        isHealthy: !paused
                    )
                }
                .drElevatedCard(cornerRadius: 14)
            }

            // 2. 历史回扫
            VStack(alignment: .leading, spacing: 8) {
                Text("历史回扫")
                    .font(DRFont.footnoteStrong)
                    .foregroundStyle(DRColor.dim)
                    .padding(.leading, 4)

                VStack(spacing: 0) {
                    let bf = store.runtime?.oneTimeBackfill
                    let pct = bf.map { Int(($0.progressFraction * 100).rounded()) } ?? (store.runtime?.oneTimeBackfillCompletedAt != nil ? 100 : 0)
                    HStack(spacing: 14) {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text("短信与 iMessage")
                                    .font(DRFont.bodyStrong)
                                    .foregroundStyle(DRColor.ink)
                                Spacer()
                                Text(bf?.isRunning == true
                                     ? "\(bf!.processedCount.formatted(.number.grouping(.automatic))) / \(max(bf!.totalPendingAtStart, bf!.processedCount).formatted(.number.grouping(.automatic))) 条 · \(pct)%"
                                     : (store.runtime?.oneTimeBackfillCompletedAt != nil ? "已完成 · \(stats.totalCount.formatted(.number.grouping(.automatic))) 条" : "待回扫"))
                                    .font(DRFont.footnote)
                                    .foregroundStyle(DRColor.dim)
                                    .monospacedDigit()
                            }
                            GeometryReader { geo in
                                ZStack(alignment: .leading) {
                                    Capsule().fill(DRColor.line).frame(height: 6)
                                    Capsule()
                                        .fill(DRColor.solid)
                                        .frame(width: max(0, geo.size.width * CGFloat(pct) / 100.0), height: 6)
                                        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: pct)
                                }
                            }
                            .frame(height: 6)
                        }

                        if let runtime = store.runtime {
                            if runtime.oneTimeBackfill.isRunning {
                                Button("暂停") { store.cancelOneTimeInitialBackfill() }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                            } else {
                                Button(runtime.oneTimeBackfillCompletedAt != nil ? "重新回扫" : "开始回扫") {
                                    store.startOneTimeInitialBackfill()
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                        } else {
                            Button(store.isRecognitionPaused ? "继续" : "暂停") { store.toggleRecognitionPaused() }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)

                    Rectangle().fill(DRColor.line).frame(height: 1)

                    HStack(spacing: 14) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("微信（wx-db）")
                                .font(DRFont.bodyStrong)
                                .foregroundStyle(DRColor.ink)
                            Text("共 \(store.consumedChannelCounts().wechat.formatted(.number.grouping(.automatic))) 条已消费")
                                .font(DRFont.footnote)
                                .foregroundStyle(DRColor.dim)
                                .monospacedDigit()
                        }
                        Spacer()
                        if let onOpenReprocess {
                            Button("按日期重新分析…", action: onOpenReprocess)
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                }
                .drElevatedCard(cornerRadius: 14)
            }

            // 3. 需要处理
            if operationsAttentionCount > 0 {
                VStack(alignment: .leading, spacing: 8) {
                    Text("需要处理 · \(operationsAttentionCount)")
                        .font(DRFont.footnoteStrong)
                        .foregroundStyle(DRColor.dim)
                        .monospacedDigit()
                        .padding(.leading, 4)

                    VStack(spacing: 0) {
                        let permissionDenied = store.runtime?.messagesPermission == .denied

                        if let runtime = store.runtime, permissionDenied {
                            attentionRow(
                                icon: "exclamationmark.triangle",
                                title: "短信来源已暂停",
                                subtitle: "需要“完全磁盘访问权限”"
                            ) {
                                Button("打开系统设置…") { runtime.openFullDiskAccessSettings() }
                                    .buttonStyle(.borderedProminent)
                                    .controlSize(.small)
                            }
                        }

                        ForEach(Array(staleAirlines.enumerated()), id: \.element.id) { idx, acc in
                            if permissionDenied || idx > 0 { Rectangle().fill(DRColor.line).frame(height: 1) }
                            attentionRow(
                                icon: "exclamationmark.triangle",
                                title: "\(acc.entitlement.issuer)需要重新登录",
                                subtitle: acc.entitlement.airlineMetadata.lastRefreshedAt.map { "余额停在 \(String($0.prefix(10)))" } ?? "历史快照"
                            ) {
                                Button("查看账户") {
                                    store.openEntitlement(id: acc.entitlement.id, fromTitle: "设置")
                                    store.showToast("可在卡包或航司「会员账户」中重新登录或手动校准")
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                            }
                        }

                        if stats.pendingAttachmentRetryCount > 0 {
                            if !staleAirlines.isEmpty || permissionDenied {
                                Rectangle().fill(DRColor.line).frame(height: 1)
                            }
                            attentionRow(
                                icon: "photo",
                                title: "\(stats.pendingAttachmentRetryCount) 张附件待重试",
                                subtitle: "等待 iCloud 图片附件就绪后自动重扫"
                            ) {
                                Button("立即重试") { store.retryFailedSources() }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                            }
                        }

                        if stats.failedCount > 0 {
                            let failedWx = store.consumedSources(channel: .wechat).first(where: { $0.outcome == .failed })
                            if !staleAirlines.isEmpty || permissionDenied || stats.pendingAttachmentRetryCount > 0 {
                                Rectangle().fill(DRColor.line).frame(height: 1)
                            }
                            attentionRow(
                                icon: "exclamationmark.triangle",
                                title: "\(stats.failedCount) 条识别失败",
                                subtitle: failedWx.map { "\($0.source.senderId ?? $0.source.streamKey) · 可重试或核对" } ?? "可在重试后自动恢复"
                            ) {
                                HStack(spacing: 8) {
                                    if let wxSrc = failedWx, store.isWxDBSource(id: wxSrc.source.id) {
                                        Button {
                                            Task { await store.openWxDBContextInBrowser(sourceId: wxSrc.source.id) }
                                        } label: {
                                            HStack(spacing: 4) {
                                                Text("在 wx-db 中查看")
                                                Image(systemName: "arrow.up.right")
                                                    .font(.system(size: 10, weight: .bold))
                                            }
                                        }
                                        .buttonStyle(.bordered)
                                        .controlSize(.small)
                                        .tint(DRColor.accent)
                                        .help("在浏览器中打开 wx-db 查看上下文")
                                    }
                                    Button("重试") { store.retryFailedSources() }
                                        .buttonStyle(.bordered)
                                        .controlSize(.small)
                                }
                            }
                        }
                    }
                    .drElevatedCard(cornerRadius: 14)
                }
            }

            // 4. 登录时启动
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("登录时启动")
                        .font(DRFont.body)
                        .foregroundStyle(DRColor.ink)
                    Text("随 macOS 登录自动在后台监听新短信与微信消息")
                        .font(DRFont.footnote)
                        .foregroundStyle(DRColor.dim)
                }
                Spacer()
                Toggle("", isOn: $launchAtLogin)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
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
            .padding(.vertical, 12)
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
        .padding(.vertical, 12)
    }

    // MARK: - Tab 2: Consumed Messages (SettingsConsumed.dc.html)

    private var consumedDashboardPane: some View {
        let counts = store.consumedChannelCounts()
        let flagCounts = store.flaggedErrorCounts()
        let items = store.consumedSources()
        let activeSelection = items.first(where: { $0.source.id == selectedConsumedSourceId }) ?? items.first

        return VStack(alignment: .leading, spacing: 14) {
            // Header
            HStack(spacing: 10) {
                Text("已消费信息")
                    .font(DRFont.metric)
                    .foregroundStyle(DRColor.ink)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("settings.pane.title")
                Spacer()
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
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(flagCounts.total == 0 && !showJSONLPreview)
            }

            // Filter bar
            HStack(spacing: 10) {
                Picker("渠道", selection: $store.consumedChannel) {
                    Text("短信 · \(counts.sms.formatted(.number.grouping(.automatic)))").tag(ConsumedSourceChannel.sms)
                    Text("微信 · \(counts.wechat.formatted(.number.grouping(.automatic)))").tag(ConsumedSourceChannel.wechat)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()

                Picker("结果", selection: $store.consumedOutcomeFilter) {
                    Text("结果：全部").tag(SourceConsumptionOutcome?.none)
                    Text("结果：入库").tag(SourceConsumptionOutcome?.some(.ingested))
                    Text("结果：已过滤").tag(SourceConsumptionOutcome?.some(.filteredOut))
                    Text("结果：失败").tag(SourceConsumptionOutcome?.some(.failed))
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .controlSize(.small)
                .fixedSize()

                Spacer()

                HStack(spacing: 8) {
                    Text("只看已标错例")
                        .font(DRFont.footnote)
                        .foregroundStyle(DRColor.dim)
                    Toggle("", isOn: consumedFlaggedSelection)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                }
            }

            if showJSONLPreview {
                jsonlPreviewCard
            }

            // 4-Column Consumed Log Table (SettingsConsumed.dc.html)
            if items.isEmpty {
                WorkspaceEmptyStateView(
                    title: "当前筛选下没有消息",
                    message: "切换渠道或调整结果筛选。",
                    systemImage: "tray"
                )
                .frame(minHeight: 160)
                .drElevatedCard(cornerRadius: 14)
            } else {
                VStack(spacing: 0) {
                    HStack(spacing: 10) {
                        Text("接收时间").frame(width: 92, alignment: .leading)
                        Text(store.consumedChannel == .wechat ? "会话" : "发送方").frame(width: 150, alignment: .leading)
                        Text("结果").frame(width: 72, alignment: .leading)
                        Text("处理摘要").frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .font(DRFont.captionStrong)
                    .foregroundStyle(DRColor.dim)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)

                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(items, id: \.source.id) { summary in
                                let src = summary.source
                                let isSelected = activeSelection?.source.id == src.id
                                let outcome = src.errorFlag ? (label: "已标错例", tone: SemanticTag.Tone.destructive) : sourceOutcomeDisplay(summary.outcome)

                                Rectangle().fill(DRColor.line).frame(height: 1)

                                Button {
                                    selectedConsumedSourceId = src.id
                                    if editingErrorSourceId != src.id {
                                        editingErrorSourceId = nil
                                    }
                                } label: {
                                    HStack(spacing: 10) {
                                        Text(shortConsumedTimestamp(src.receivedAt))
                                            .foregroundStyle(DRColor.dim)
                                            .monospacedDigit()
                                            .lineLimit(1)
                                            .frame(width: 92, alignment: .leading)
                                        Text(src.senderId ?? src.streamKey)
                                            .foregroundStyle(DRColor.ink)
                                            .lineLimit(1)
                                            .frame(width: 150, alignment: .leading)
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
                                    .padding(.vertical, 9)
                                    .background(isSelected ? DRColor.tint : .clear)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .frame(minHeight: min(CGFloat(items.count) * 38, 160), maxHeight: 280)
                }
                .drElevatedCard(cornerRadius: 14)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))

                // Bottom Selected Message Inspector & Quick Error Tagging Card
                if let selected = activeSelection {
                    consumedInspectorCard(selected)
                }
            }
        }
    }

    private func consumedInspectorCard(_ summary: ConsumedSourceSummary) -> some View {
        let src = summary.source
        let isEditingNote = editingErrorSourceId == src.id

        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Text("\(src.senderId ?? src.streamKey) · \(shortConsumedTimestamp(src.receivedAt))")
                    .font(DRFont.bodyStrong)
                    .foregroundStyle(DRColor.ink)
                    .monospacedDigit()
                    .lineLimit(1)
                Spacer(minLength: 4)

                if let firstOfferId = summary.linkedOfferIds.first {
                    Button("打开活动") { onOpenOffer(firstOfferId) }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }

                // WeChat sources only: open in browser via wx-db (Handoff §8)
                if store.consumedChannel == .wechat && store.isWxDBSource(id: src.id) {
                    Button {
                        Task { await store.openWxDBContextInBrowser(sourceId: src.id) }
                    } label: {
                        HStack(spacing: 5) {
                            Text("在 wx-db 中查看")
                            Image(systemName: "arrow.up.right")
                                .font(.system(size: 10, weight: .bold))
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .tint(DRColor.accent)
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
                HStack(spacing: 6) {
                    Text("标记错误：")
                        .font(DRFont.footnote)
                        .foregroundStyle(DRColor.dim)

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(SourceErrorCategory.allCases, id: \.self) { cat in
                                let isActive = src.errorFlag && src.errorCategory == cat
                                errorCategoryPill(cat: cat, src: src, isActive: isActive)
                            }
                        }
                    }
                }

                if isEditingNote {
                    HStack(spacing: 8) {
                        TextField("备注", text: $draftErrorNote, prompt: Text("补充预期提取或归属结果（选填）…"))
                            .labelsHidden()
                            .textFieldStyle(.roundedBorder)
                            .onSubmit {
                                do {
                                    _ = try store.flagSourceError(id: src.id, category: draftErrorCategory, note: draftErrorNote)
                                    editingErrorSourceId = nil
                                } catch {
                                    errorMessage = error.localizedDescription
                                }
                            }

                        Button("保存") {
                            do {
                                _ = try store.flagSourceError(id: src.id, category: draftErrorCategory, note: draftErrorNote)
                                editingErrorSourceId = nil
                            } catch {
                                errorMessage = error.localizedDescription
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)

                        if src.errorFlag {
                            Button("取消标记") {
                                do {
                                    _ = try store.clearSourceError(id: src.id)
                                    editingErrorSourceId = nil
                                } catch {
                                    errorMessage = error.localizedDescription
                                }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }
                } else if let note = src.errorNote, !note.isEmpty {
                    Text("错例备注：\(note)")
                        .font(DRFont.footnote)
                        .foregroundStyle(DRColor.dim)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .drElevatedCard(cornerRadius: 14)
    }

    @ViewBuilder
    private func errorCategoryPill(cat: SourceErrorCategory, src: SourceRecord, isActive: Bool) -> some View {
        let btn = Button {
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
            .fixedSize()
        }
        .buttonBorderShape(.capsule)
        .controlSize(.small)
        .accessibilityAddTraits(isActive ? .isSelected : [])

        if isActive {
            btn.buttonStyle(.borderedProminent).tint(DRColor.danger)
        } else {
            btn.buttonStyle(.bordered)
        }
    }

    private var jsonlPreviewCard: some View {
        let payload = store.exportFlaggedErrorCasesJSONL(channel: jsonlExportScope)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("错例 JSONL 预览")
                    .font(DRFont.bodyStrong)
                Spacer()
                Picker("范围", selection: $jsonlExportScope) {
                    Text("全部渠道").tag(ConsumedSourceChannel?.none)
                    Text("仅短信").tag(ConsumedSourceChannel.sms)
                    Text("仅微信").tag(ConsumedSourceChannel.wechat)
                }
                .labelsHidden()
                .controlSize(.small)
                .fixedSize()

                if store.runtime != nil {
                    Button("保存文件…") {
                        store.exportFlaggedErrorsToFile(channel: jsonlExportScope)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(payload.isEmpty)
                }

                Button("复制 JSONL") {
                    copyTextToPasteboard(payload)
                    store.showToast("已复制 JSONL 到剪贴板")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(payload.isEmpty)

                Button {
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) {
                        showJSONLPreview = false
                    }
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("关闭预览")
            }

            ScrollView {
                Text(payload.isEmpty ? "当前范围内暂无已标记错例。" : payload)
                    .font(DRFont.monoFootnote)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 130)
            .padding(10)
            .background(DRColor.paper, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(DRColor.line, lineWidth: 0.5)
                    .allowsHitTesting(false)
            }
        }
        .padding(14)
        .drElevatedCard(cornerRadius: 14)
    }

    private func consumedOutcomeLabel(_ filter: SourceConsumptionOutcome?) -> String {
        switch filter {
        case .none: return "全部"
        case .ingested: return "入库"
        case .filteredOut: return "已过滤"
        case .failed: return "失败"
        case .pending: return "待处理"
        }
    }

    private func shortConsumedTimestamp(_ iso: String) -> String {
        guard iso.count >= 16 else { return iso }
        let start = iso.index(iso.startIndex, offsetBy: 5)
        let end = iso.index(iso.startIndex, offsetBy: 16)
        return String(iso[start..<end]).replacingOccurrences(of: "-", with: "/").replacingOccurrences(of: "T", with: " ")
    }

    private var consumedFlaggedSelection: Binding<Bool> {
        Binding(
            get: { store.consumedFlaggedOnly },
            set: { isOn in
                store.consumedOutcomeFilter = nil
                store.consumedFlaggedOnly = isOn
            }
        )
    }

    // MARK: - Tab 3: Data Sources & Local Models

    private var sourcesPane: some View {
        Group {
            Section("数据源") {
                LabeledContent {
                    if let runtime = store.runtime {
                        switch runtime.messagesPermission {
                        case .authorized:
                            SemanticTag("已授权", tone: .positive)
                        case .denied:
                            Button("前往开启完全磁盘访问") {
                                runtime.openFullDiskAccessSettings()
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        case .unavailable(let reason):
                            SemanticTag(reason, tone: .neutral)
                        }
                    } else {
                        SemanticTag("合成预览", tone: .neutral)
                    }
                } label: {
                    Text("信息（SMS / iMessage）")
                    Text("只读 ~/Library/Messages/chat.db，支持附件延迟重试")
                }

                LabeledContent {
                    if let runtime = store.runtime {
                        wxDBStatusTag(runtime.wxDBStatus)
                    } else {
                        SemanticTag("API 拉取 · 预览", tone: .accent)
                    }
                } label: {
                    Text("wx-db（微信数据源）")
                    Text("仅通过 API 拉取所选群聊与公众号，不读取微信数据库")
                }

                if let runtime = store.runtime {
                    wxDBConfigControls(runtime)
                }
            }

            Section("oMLX 本机混合推理") {
                LabeledContent("连接状态") {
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

                TextField("本机端点 URL", text: $aiPrefs.localBaseURLString)
                TextField("决策模型 (Decision API)", text: $aiPrefs.localDecisionModel)
                TextField("提取 / 视觉模型", text: $aiPrefs.localChatModel)
            }

            Section("一次性全量历史回扫") {
                Toggle("临时启用高速远程 API", isOn: $aiPrefs.remoteBackfillEnabled)
                    .toggleStyle(.switch)

                if aiPrefs.remoteBackfillEnabled {
                    TextField("远程 OpenAI 兼容 Base URL", text: $aiPrefs.remoteBaseURLString)
                    TextField("远程模型 ID", text: $aiPrefs.remoteModel)
                    LabeledContent("并发提取数") {
                        Stepper("\(aiPrefs.remoteConcurrency)", value: $aiPrefs.remoteConcurrency, in: 1...16)
                            .monospacedDigit()
                            .fixedSize()
                    }

                    SecureField(
                        "API Key",
                        text: $remoteAPIKeyInput,
                        prompt: Text(store.runtime?.hasStoredRemoteAPIKey == true ? "已存入钥匙串（留空保持不变）" : "存入本机钥匙串")
                    )

                    if store.runtime != nil {
                        LabeledContent("加速模式") {
                            SemanticTag("远程批量 20 条初筛 + 并发 \(aiPrefs.remoteConcurrency) 提取", tone: .positive)
                        }
                    }

                    if let runtime = store.runtime, runtime.hasStoredRemoteAPIKey {
                        Button("清除 Key", role: .destructive) {
                            confirmClearRemoteKey = true
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }

                if let runtime = store.runtime {
                    oneTimeBackfillControls(runtime)
                }
            }

            if let runtime = store.runtime {
                Section {
                    Button("保存并检测连接") {
                        let nextKey = remoteAPIKeyInput.trimmingCharacters(in: .whitespacesAndNewlines)
                        Task {
                            await runtime.saveAIPreferences(
                                aiPrefs,
                                newRemoteAPIKey: nextKey.isEmpty ? nil : nextKey
                            )
                            remoteAPIKeyInput = ""
                            store.showToast(runtime.lastRuntimeNote)
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
            }

            if let onOpenOnboarding {
                Section {
                    LabeledContent {
                        Button("打开引导…", action: onOpenOnboarding)
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                    } label: {
                        Text("首次使用引导")
                        Text("初始化数据源与扫描流程")
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func oneTimeBackfillControls(_ runtime: MacEngineRuntime) -> some View {
        let bf = runtime.oneTimeBackfill

        LabeledContent("回扫范围") {
            Text(
                runtime.wxDBPreferences.enabled && !runtime.wxDBPreferences.selectedRooms.isEmpty
                    ? "全部历史短信 + 近 60 天群聊 / 近一年公众号（\(runtime.wxDBPreferences.selectedRooms.count) 个会话）"
                    : "全部历史短信（未勾选微信会话）"
            )
            .font(.footnote)
            .foregroundStyle(.secondary)
        }

        if let completedAt = runtime.oneTimeBackfillCompletedAt, !bf.isRunning {
            LabeledContent("回扫状态") {
                SemanticTag(
                    "已完成 · \(String(completedAt.prefix(16)).replacingOccurrences(of: "T", with: " "))",
                    tone: .positive
                )
            }
            Text("一次性历史回扫已完成并自动切回本机模型，后续仅增量监听新消息。")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }

        if bf.phase != .idle {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(oneTimeBackfillPhaseTitle(bf.phase))
                        .font(.footnote.weight(.medium))
                    Spacer()
                    if !bf.activeChatEndpointLabel.isEmpty {
                        Text(bf.activeChatEndpointLabel)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                if bf.phase == .processingAI && bf.totalPendingAtStart > 0 {
                    ProgressView(value: bf.progressFraction)
                } else if bf.isRunning {
                    ProgressView()
                        .controlSize(.small)
                }

                Text("已拉取：短信 \(bf.smsCaptured) 条 · 微信 \(bf.weChatCaptured) 条 | 已识别 \(bf.processedCount) / \(max(bf.totalPendingAtStart, bf.processedCount))（活动 \(bf.offersDiscovered) · 权益 \(bf.factsApplied)\(bf.failedCount > 0 ? " · 失败 \(bf.failedCount)" : "")）")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()

                if let err = bf.errorMessage, !err.isEmpty {
                    Text(err)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }
            .padding(.vertical, 2)
        }

        HStack(spacing: 8) {
            if bf.isRunning {
                Button("停止回扫", role: .destructive) {
                    store.cancelOneTimeInitialBackfill()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            } else if runtime.oneTimeBackfillCompletedAt == nil {
                Button {
                    guard !isStartingBackfill else { return }
                    isStartingBackfill = true
                    let nextKey = remoteAPIKeyInput.trimmingCharacters(in: .whitespacesAndNewlines)
                    Task {
                        defer { isStartingBackfill = false }
                        await runtime.saveAIPreferences(
                            aiPrefs,
                            newRemoteAPIKey: nextKey.isEmpty ? nil : nextKey
                        )
                        remoteAPIKeyInput = ""
                        store.startOneTimeInitialBackfill()
                    }
                } label: {
                    if isStartingBackfill {
                        HStack(spacing: 6) {
                            ProgressView()
                                .controlSize(.small)
                            Text("正在启动回扫…")
                        }
                    } else {
                        Text(bf.phase == .cancelled ? "继续一次性全量回扫" : "开始一次性全量回扫")
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(isStartingBackfill)
            }
        }
    }

    private func oneTimeBackfillPhaseTitle(_ phase: OneTimeBackfillPhase) -> String {
        switch phase {
        case .idle: return "未开始"
        case .preparing: return "正在检查模型与数据源连接…"
        case .capturingSMS: return "第 1/3 步：拉取全部历史短信…"
        case .capturingWeChat: return "第 2/3 步：拉取近 60 天群聊与近一年公众号…"
        case .processingAI: return "第 3/3 步：并发 AI 识别历史消息…"
        case .completed: return "一次性全量回扫已完成"
        case .cancelled: return "已暂停（保留断点）"
        case .failed: return "回扫中断"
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
        Toggle("启用 wx-db 微信数据源", isOn: $wxDBPrefs.enabled)
            .toggleStyle(.switch)
            .onChange(of: wxDBPrefs.enabled) { _, enabled in
                if !enabled && runtime.wxDBPreferences.enabled {
                    let nextPrefs = wxDBPrefs
                    Task {
                        await runtime.saveWxDBPreferences(nextPrefs, newAPIToken: nil)
                        store.showToast("已关闭 wx-db 微信数据源")
                    }
                }
            }

        if wxDBPrefs.enabled {
            TextField("wx-db 服务地址", text: $wxDBPrefs.baseURLString, prompt: Text("http://127.0.0.1:8787"))

            SecureField(
                "API Token",
                text: $wxDBTokenInput,
                prompt: Text(runtime.hasStoredWxDBToken ? "已存入钥匙串（留空保持不变）" : "WX_DB_API_TOKEN（留空则无鉴权）")
            )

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
                .buttonStyle(.borderedProminent)
                .controlSize(.small)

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
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(runtime.isLoadingWxDBRooms)

                if runtime.hasStoredWxDBToken {
                    Button("清除 Token", role: .destructive) {
                        confirmClearWxDBToken = true
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }

            if !wxDBPrefs.selectedRooms.isEmpty {
                LabeledContent("已选监听会话") {
                    HStack(spacing: 8) {
                        Text("\(wxDBPrefs.selectedRooms.count) 个")
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                        Button(runtime.isSyncingWxDB ? "同步中…" : "立即同步微信") {
                            Task { await store.triggerWxDBLiveSync() }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(runtime.isSyncingWxDB)
                    }
                }
            }

            if !runtime.availableWxDBRooms.isEmpty {
                let query = wxDBRoomSearch.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                let filtered = runtime.availableWxDBRooms.filter { room in
                    let kindOK = wxDBRoomKindFilter == nil || room.roomKind == wxDBRoomKindFilter
                    let queryOK = query.isEmpty
                        || room.title.lowercased().contains(query)
                        || room.roomId.lowercased().contains(query)
                    return kindOK && queryOK
                }

                DisclosureGroup(
                    "选择监听的群聊与公众号（已选 \(wxDBPrefs.selectedRooms.count) / 共 \(runtime.availableWxDBRooms.count)）",
                    isExpanded: $isWxDBRoomPickerExpanded
                ) {
                    HStack(spacing: 8) {
                        HStack(spacing: 6) {
                            Image(systemName: "magnifyingglass")
                                .font(DRFont.footnote)
                                .foregroundStyle(.secondary)
                            TextField("搜索群聊或公众号名称…", text: $wxDBRoomSearch)
                                .textFieldStyle(.plain)
                            if !wxDBRoomSearch.isEmpty {
                                Button {
                                    wxDBRoomSearch = ""
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(DRFont.footnote)
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.borderless)
                                .accessibilityLabel("清除搜索")
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(DRColor.hover, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        Picker("类型", selection: $wxDBRoomKindFilter) {
                            Text("全部").tag(WxDBRoomKind?.none)
                            Text("群聊").tag(WxDBRoomKind?.some(.group))
                            Text("公众号").tag(WxDBRoomKind?.some(.biz))
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .frame(width: 165)
                    }

                    ScrollView {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(filtered.prefix(150)) { room in
                                if let roomKind = room.roomKind {
                                    let isSelected = wxDBPrefs.selectedRooms.contains(where: { $0.roomId == room.roomId })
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
                                                .font(.footnote.weight(.medium))
                                                .lineLimit(1)
                                            SemanticTag(roomKind.displayTitle, tone: roomKind == .biz ? .accent : .neutral)
                                            Spacer()
                                            Text("\(room.messageCount) 条")
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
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
            } else if runtime.wxDBStatus.isAvailable {
                Text("点击「刷新群聊与公众号」以勾选要监听的微信群或公众号。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - Tab 4: Notifications & Quiet Hours

    private var notificationsPane: some View {
        Group {
            Section("通知") {
                LabeledContent("通知渠道") {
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
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                #endif
                            }
                        default:
                            Button("开启系统通知") {
                                Task {
                                    let granted = await runtime.requestNotificationAuthorization()
                                    store.showToast(granted ? "已开启 Mac 本地定时通知" : "未获得系统通知权限")
                                }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    } else {
                        Text("Mac 本地系统通知（仅定时提醒）")
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Section("提醒时间") {
                Toggle("开启免打扰时段", isOn: $quietHoursEnabled)
                    .toggleStyle(.switch)

                Stepper("免打扰开始：\(String(format: "%02d:00", quietStartHour))", value: $quietStartHour, in: 0...23)
                    .monospacedDigit()
                    .disabled(!quietHoursEnabled)
                Stepper("免打扰结束：\(String(format: "%02d:00", quietEndHour))", value: $quietEndHour, in: 0...23)
                    .monospacedDigit()
                    .disabled(!quietHoursEnabled)
                Stepper("纯日期白天提醒时刻：\(String(format: "%02d:00", daytimeReminderHour))", value: $daytimeReminderHour, in: 6...21)
                    .monospacedDigit()

                if let runtime = store.runtime {
                    HStack {
                        Text("更改后自动保存并同步系统定时提醒")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("立即同步系统提醒") {
                            Task {
                                if let sum = await runtime.reconcileNotifications() {
                                    store.showToast("提醒队列已同步（计划 \(sum.desiredCount) 条 · 新增 \(sum.addedCount) · 清理 \(sum.removedCount)）")
                                }
                            }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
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

            Section("默认提醒") {
                LabeledContent("卡包与航司到期", value: "提前 7 天、1 天")
                LabeledContent("跟踪截止", value: "提前 1 天、1 小时")
                LabeledContent("定时开抢", value: "提前 10 分钟")
                LabeledContent("未发复查", value: "逾期次日及第 8 天")
            }
        }
    }

    // MARK: - Tab 5: Wallet & F5 Local Export

    private var walletExportPane: some View {
        Group {
            Section("个人卡包") {
                Toggle(
                    "初始持卡录入已完成（用于判断「不适用」与「待定」）",
                    isOn: Binding(
                        get: { store.userProfile.catalogInitialized },
                        set: { store.setCatalogInitialized($0) }
                    )
                )
                .toggleStyle(.switch)

                LabeledContent("当前资料库") {
                    Text("活动 \(store.activeOffers.count.formatted(.number.grouping(.automatic))) · 跟踪 \(store.trackedCampaigns(filter: .all).count.formatted(.number.grouping(.automatic))) · 卡片与账户 \(store.holdings.count.formatted(.number.grouping(.automatic)))")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }

                if onOpenManualCreate != nil || onOpenAI != nil {
                    HStack(spacing: 8) {
                        if let onOpenManualCreate {
                            Button("新增卡片 / 账户") { onOpenManualCreate(.card) }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                        }
                        if let onOpenAI {
                            Button("AI 识别银行卡截图", action: onOpenAI)
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                        }
                    }
                }
            }

            Section("导出个人资料库") {
                Picker("导出格式", selection: $exportFormat) {
                    ForEach(ExportFormat.allCases) { format in
                        Text(format.rawValue).tag(format)
                    }
                }
                .pickerStyle(.segmented)

                HStack(spacing: 8) {
                    if store.runtime != nil {
                        Button {
                            store.exportLibraryToFile(asJSON: exportFormat == .json)
                        } label: {
                            Label("保存 \(exportFormat.rawValue) 文件…", systemImage: "square.and.arrow.down")
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }

                    Button {
                        copyTextToPasteboard(exportedLibraryText())
                        store.showToast("已复制 \(exportFormat.rawValue) 到剪贴板")
                    } label: {
                        Label("复制 \(exportFormat.rawValue)", systemImage: "doc.on.doc")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Button(showExportPreview ? "收起预览" : "生成预览") {
                        showExportPreview.toggle()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

            }

            if showExportPreview {
                Section("\(exportFormat.rawValue) 预览") {
                    ScrollView(showsIndicators: true) {
                        Text(exportedLibraryText())
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 4)
                    }
                    .frame(height: 180)
                }
            }
        }
    }

    private func exportedLibraryText() -> String {
        exportFormat == .markdown ? store.exportLibraryMarkdown() : store.exportLibraryJSON()
    }

    // MARK: - Tab 6: Hidden, Ignored Series & Full 30-Day Trash

    private var hiddenAndTrashPane: some View {
        let totalPicked = selectedTrashOfferIds.count + selectedTrashEntitlementIds.count
        let trashEmpty = store.trashedOffers.isEmpty && store.trashedEntitlements.isEmpty

        return Group {
            Section("不感兴趣（单条隐藏） · \(store.dismissedOffers.count) 条") {
                if store.dismissedOffers.isEmpty {
                    Text("暂无单条隐藏的活动。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(store.dismissedOffers, id: \.id) { offer in
                        HStack {
                            IssuerMarkView(issuer: offer.issuer, size: 20)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(offer.title).font(.footnote.weight(.medium))
                                Text(offer.benefit).font(.caption2).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("恢复") {
                                performSettingsChange { _ = try store.setOfferDismissed(offerId: offer.id, dismissed: false) }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }
                }
            }

            Section("永久忽略系列 · \(store.ignoredSeriesKeys.count) 个") {
                if store.ignoredSeriesKeys.isEmpty {
                    Text("暂无永久忽略的系列。可在活动右键菜单选择「永久忽略此系列」。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(store.ignoredSeriesKeys, id: \.self) { key in
                        HStack {
                            Image(systemName: "nosign")
                                .foregroundStyle(.secondary)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(friendlySeriesDisplayName(key))
                                    .font(.footnote.weight(.medium))
                                Text(key)
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("恢复系列") {
                                performSettingsChange { try store.unignoreSeries(key: key) }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }
                }
            }

            Section("回收站 · 保留 30 天") {
                if trashEmpty {
                    Text("回收站为空。已删除的活动与独立权益会在这里保留 30 天。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    let totalTrashCount = store.trashedOffers.count + store.trashedEntitlements.count
                    let allSelected = totalTrashCount > 0 && totalPicked == totalTrashCount

                    if !store.trashedOffers.isEmpty {
                        ForEach(store.trashedOffers, id: \.id) { offer in
                            HStack(spacing: 8) {
                                Toggle("选择\(offer.title)", isOn: Binding(
                                    get: { selectedTrashOfferIds.contains(offer.id) },
                                    set: { on in
                                        if on { selectedTrashOfferIds.insert(offer.id) } else { selectedTrashOfferIds.remove(offer.id) }
                                    }
                                ))
                                .labelsHidden()
                                .toggleStyle(.checkbox)
                                IssuerMarkView(issuer: offer.issuer, size: 20)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(offer.title).font(.footnote.weight(.medium))
                                    Text("活动 · \(offer.issuer) · \(offer.benefit) · \(trashRetentionText(deletedAt: offer.deletedAt))")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button("恢复") {
                                    performSettingsChange {
                                        try store.restoreOffers(ids: [offer.id])
                                        selectedTrashOfferIds.remove(offer.id)
                                    }
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)

                                Button("彻底删除", role: .destructive) {
                                    purgeCandidate = PurgeCandidate(kind: .offer, id: offer.id, title: offer.title)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                        }
                    }

                    if !store.trashedEntitlements.isEmpty {
                        ForEach(store.trashedEntitlements, id: \.id) { ent in
                            HStack(spacing: 8) {
                                Toggle("选择\(ent.title)", isOn: Binding(
                                    get: { selectedTrashEntitlementIds.contains(ent.id) },
                                    set: { on in
                                        if on { selectedTrashEntitlementIds.insert(ent.id) } else { selectedTrashEntitlementIds.remove(ent.id) }
                                    }
                                ))
                                .labelsHidden()
                                .toggleStyle(.checkbox)
                                IssuerMarkView(issuer: ent.issuer, size: 20)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(ent.title).font(.footnote.weight(.medium))
                                    Text("独立权益 · \(ent.issuer) · \(ent.valueDisplay) · \(trashRetentionText(deletedAt: ent.deletedAt))")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button("恢复") {
                                    performSettingsChange {
                                        try store.restoreEntitlements(ids: [ent.id])
                                        selectedTrashEntitlementIds.remove(ent.id)
                                    }
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)

                                Button("彻底删除", role: .destructive) {
                                    purgeCandidate = PurgeCandidate(kind: .entitlement, id: ent.id, title: ent.title)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                        }
                    }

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
                        .buttonStyle(.bordered)
                        .controlSize(.small)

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
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(totalPicked == 0)

                        Spacer()

                        Button("清空回收站", role: .destructive) {
                            confirmEmptyTrash = true
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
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
        let parts = key.split(separator: "-", omittingEmptySubsequences: true).map(String.init)
        guard let first = parts.first else { return key }
        let issuerName = IssuerRegistry.matchKnownIssuer(rawIssuer: first)?.canonicalName
        let rest = parts.dropFirst().joined(separator: " ")
        if let issuerName, !rest.isEmpty {
            return "\(issuerName) · \(rest)"
        }
        return issuerName ?? key
    }

    private func trashRetentionText(deletedAt: String?) -> String {
        guard let deletedAt, let deletedDate = ISO8601Timestamp.date(from: deletedAt) else {
            return "30 天内可恢复"
        }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = .current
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
               let title = store.offerDetail(offerId: firstID)?.offer.title {
                return "已提取并入库 · \(title)"
            }
            if !summary.linkedReceiptFactIds.isEmpty {
                return "已提取个人回执事实（\(summary.linkedReceiptFactIds.count) 条）"
            }
            return "已完成识别并入库"
        case .filteredOut:
            return "本地规则预过滤 · 判为非优惠或营销广告"
        case .failed:
            return "识别失败 · 可在运行状态重新排队或标记错例"
        case .pending:
            return "待本机识别队列处理"
        }
    }
}
