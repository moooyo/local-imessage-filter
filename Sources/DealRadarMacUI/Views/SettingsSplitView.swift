import DealRadarAI
import DealRadarCore
import DealRadarMacEngine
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

    // Consumed messages inline error flagging state
    @State private var editingErrorSourceId: String?
    @State private var draftErrorCategory: SourceErrorCategory = .falseNegative
    @State private var draftErrorNote: String = ""
    @State private var showJSONLPreview = false
    @State private var jsonlExportScope: ConsumedSourceChannel? = nil

    // Export F5 state
    @State private var exportFormat: ExportFormat = .markdown
    @State private var showExportPreview = false

    // Trash multi-select & confirmation state
    @State private var selectedTrashOfferIds: Set<String> = []
    @State private var selectedTrashEntitlementIds: Set<String> = []
    @State private var confirmEmptyTrash = false
    @State private var purgeCandidate: PurgeCandidate?

    // Notification settings state
    @State private var quietHoursEnabled: Bool = true
    @State private var quietStartHour: Int = 23
    @State private var quietEndHour: Int = 8
    @State private var daytimeReminderHour: Int = 9

    // AI endpoint & temporary remote backfill config state
    @State private var aiPrefs: AIRuntimePreferences = .defaultLocal
    @State private var remoteAPIKeyInput: String = ""
    @State private var isStartingBackfill: Bool = false

    // wx-db WeChat pull API config & room selection state
    @State private var wxDBPrefs: WxDBRuntimePreferences = .defaultUnconfigured
    @State private var wxDBTokenInput: String = ""
    @State private var wxDBRoomSearch: String = ""
    @State private var wxDBRoomKindFilter: WxDBRoomKind? = nil
    @State private var isWxDBRoomPickerExpanded: Bool = true

    @State private var errorMessage: String?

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

        NavigationSplitView {
            List(SettingsTab.allCases, selection: sidebarSelection) { tab in
                Label(tab.title, systemImage: tab.systemImage)
                    .badge(tab == .consumed ? flaggedCount : 0)
                    .accessibilityIdentifier("settings.tab.\(tab.rawValue)")
                    .tag(tab)
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 168, ideal: 198, max: 240)
        } detail: {
            Form {
                switch activeTab {
                case .operations:
                    operationsPane
                case .consumed:
                    consumedMessagesPane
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
            .formStyle(.grouped)
            .scrollEdgeEffectStyle(.soft, for: .top)
            .contentMargins(.top, 0, for: .scrollContent)
            .id(activeTab)
            .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
            .safeAreaInset(edge: .top, spacing: 0) {
                Text(activeTab.title)
                    .font(DRFont.sheetTitle)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("settings.pane.title")
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 22)
                    .padding(.top, 4)
                    .padding(.bottom, 6)
                    .background(.background)
            }
        }
        .navigationTitle("")
        .frame(width: 760, height: 630)
        .onAppear {
            quietStartHour = store.userProfile.quietStartHour
            quietEndHour = store.userProfile.quietEndHour
            quietHoursEnabled = (quietStartHour != quietEndHour)
            daytimeReminderHour = store.userProfile.daytimeReminderHour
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
        }
        .onChange(of: store.runtime?.aiPreferences) { _, next in
            if let next { aiPrefs = next }
        }
        .onChange(of: store.consumedChannel) { editingErrorSourceId = nil }
        .onChange(of: store.consumedOutcomeFilter) { editingErrorSourceId = nil }
        .onChange(of: store.consumedFlaggedOnly) { editingErrorSourceId = nil }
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

    // MARK: - Tab 1: Operations & Health

    private var operationsPane: some View {
        let stats = store.sourceHealthStats
        let flags = store.flaggedErrorCounts()
        return Group {
            Section("运行状态") {
                LabeledContent("短信权限") {
                    if let runtime = store.runtime {
                        switch runtime.messagesPermission {
                        case .authorized:
                            SemanticTag("已授权", tone: .positive)
                        case .denied:
                            HStack(spacing: 6) {
                                SemanticTag("未授权", tone: .warning)
                                Button("打开系统设置") {
                                    runtime.openFullDiskAccessSettings()
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.mini)
                            }
                        case .unavailable(let reason):
                            SemanticTag(reason, tone: .neutral)
                        }
                    } else {
                        SemanticTag("合成预览", tone: .neutral)
                    }
                }
                LabeledContent("本机识别管线") {
                    if let runtime = store.runtime {
                        if runtime.isPaused {
                            SemanticTag("已暂停", tone: .warning)
                        } else {
                            switch runtime.aiHealth {
                            case .ready(let models):
                                SemanticTag("就绪 · \(models.count) 模型", tone: .positive)
                            case .modelMissing(let expected, _):
                                SemanticTag("缺少 \(expected)", tone: .warning)
                            case .offline:
                                SemanticTag("oMLX 未连接", tone: .warning)
                            }
                        }
                    } else {
                        SemanticTag(
                            store.isRecognitionPaused ? "已暂停" : "合成预览",
                            tone: store.isRecognitionPaused ? .warning : .neutral
                        )
                    }
                }
                LabeledContent("已采集来源总数", value: "\(stats.totalCount) 条")
                    .monospacedDigit()
                LabeledContent("Discover 队列", value: "完成 \(stats.discoverDone) · 待处理 \(stats.discoverPending) · 失败 \(stats.discoverFailed)")
                    .monospacedDigit()
                LabeledContent("Fact 回执队列", value: "完成 \(stats.factDone) · 待处理 \(stats.factPending) · 失败 \(stats.factFailed)")
                    .monospacedDigit()
                LabeledContent("待重试附件 (.icloud)", value: "\(stats.pendingAttachmentRetryCount) 条")
                    .monospacedDigit()
                LabeledContent("资料库位置", value: store.libraryRootURL?.path ?? "内存预览数据库")
            }

            Section("快捷操作") {
                ViewThatFits(in: .horizontal) {
                    HStack {
                        recognitionButton
                        if let runtime = store.runtime {
                            runtimeScanButtons(runtime)
                        }
                    }
                    VStack(alignment: .leading) {
                        recognitionButton
                        if let runtime = store.runtime {
                            runtimeScanButtons(runtime)
                        }
                    }
                }

                HStack(spacing: 8) {
                    Button("检查数据源与本机模型") { activeTab = .sources }
                        .buttonStyle(.bordered)

                    Button("重试失败项目（\(stats.failedCount)）") {
                        store.retryFailedSources()
                    }
                    .buttonStyle(.bordered)
                    .disabled(stats.failedCount == 0)
                }

                HStack(spacing: 8) {
                    Button("查看已消费信息（错例 \(flags.total)）") {
                        activeTab = .consumed
                    }
                    .buttonStyle(.bordered)

                    if let onOpenReprocess {
                        Button("按日期重新分析…", action: onOpenReprocess)
                            .buttonStyle(.bordered)
                    }
                }
            }
        }
    }

    private var recognitionButton: some View {
        Button(store.isRecognitionPaused ? "继续本机识别" : "暂停本机识别") {
            store.toggleRecognitionPaused()
        }
        .buttonStyle(.borderedProminent)
    }

    @ViewBuilder
    private func runtimeScanButtons(_ runtime: MacEngineRuntime) -> some View {
        Button(runtime.isScanningMessages ? "扫描中…" : "立即扫描短信") {
            Task { await store.triggerLiveMessageScan() }
        }
        .buttonStyle(.bordered)
        .disabled(runtime.isScanningMessages)

        if runtime.wxDBPreferences.enabled {
            Button(runtime.isSyncingWxDB ? "同步中…" : "同步微信") {
                Task { await store.triggerWxDBLiveSync() }
            }
            .buttonStyle(.bordered)
            .disabled(runtime.isSyncingWxDB)
        }

        if runtime.oneTimeBackfill.isRunning {
            Button("停止一次性回扫", role: .destructive) {
                store.cancelOneTimeInitialBackfill()
            }
            .buttonStyle(.bordered)
        } else if runtime.oneTimeBackfillCompletedAt == nil {
            Button("一次性全量回扫") {
                store.startOneTimeInitialBackfill()
            }
            .buttonStyle(.bordered)
        }

        Button("重新检测") {
            Task { await runtime.refreshDiagnostics() }
        }
        .buttonStyle(.bordered)
    }

    // MARK: - Tab 2: Consumed Messages (Strictly Separated SMS vs WeChat)

    private var consumedMessagesPane: some View {
        let counts = store.consumedChannelCounts()
        let flagCounts = store.flaggedErrorCounts()
        let channelFlagCount = store.consumedChannel == .sms ? flagCounts.sms : flagCounts.wechat
        let items = store.consumedSources()

        return Group {
            Section("消息筛选") {
                LabeledContent {
                    Picker("消息渠道", selection: $store.consumedChannel) {
                        Text("短信 · \(counts.sms)").tag(ConsumedSourceChannel.sms)
                        Text("微信 · \(counts.wechat)").tag(ConsumedSourceChannel.wechat)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                } label: {
                    Text("消息渠道")
                    Text(
                        store.consumedChannel == .sms
                            ? "macOS 信息（SMS / iMessage）· 本地只读"
                            : "wx-db API（已选微信群聊 / 公众号）"
                    )
                }

                Picker("识别结果", selection: consumedOutcomeSelection) {
                    Text("全部").tag(SourceConsumptionOutcome?.none)
                    Text("已入库").tag(SourceConsumptionOutcome.ingested)
                    Text("已过滤忽略").tag(SourceConsumptionOutcome.filteredOut)
                    Text("识别失败").tag(SourceConsumptionOutcome.failed)
                }
                .pickerStyle(.menu)

                Toggle("仅显示已标错例（\(channelFlagCount)）", isOn: consumedFlaggedSelection)
                    .toggleStyle(.switch)
            }

            Section("错例导出") {
                LabeledContent {
                    HStack {
                        if store.runtime != nil {
                            Button {
                                store.exportFlaggedErrorsToFile(channel: jsonlExportScope)
                            } label: {
                                Label("保存 .jsonl…", systemImage: "square.and.arrow.down")
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .disabled(flagCounts.total == 0)
                        }
                        Button {
                            jsonlExportScope = nil
                            showJSONLPreview.toggle()
                        } label: {
                            Label(showJSONLPreview ? "收起 JSONL" : "预览 JSONL", systemImage: "doc.text")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(flagCounts.total == 0)
                    }
                } label: {
                    Text("已标错例 \(flagCounts.total) 条")
                    Text("短信 \(flagCounts.sms) · 微信 \(flagCounts.wechat)")
                }
                .monospacedDigit()
            }

            if showJSONLPreview {
                jsonlPreviewSection
            }

            Section("消息") {
                if items.isEmpty {
                    ContentUnavailableView(
                        "当前筛选下没有消息",
                        systemImage: "tray",
                        description: Text("请切换「短信 / 微信」渠道或调整结果筛选。")
                    )
                    .frame(minHeight: 140)
                } else {
                    ForEach(items, id: \.source.id) { summary in
                        consumedMessageCard(summary)
                    }
                }
            }
        }
    }

    private var consumedOutcomeSelection: Binding<SourceConsumptionOutcome?> {
        Binding(
            get: { store.consumedOutcomeFilter },
            set: { outcome in
                store.consumedOutcomeFilter = outcome
                store.consumedFlaggedOnly = false
            }
        )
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

    private var jsonlPreviewSection: some View {
        let payload = store.exportFlaggedErrorCasesJSONL(channel: jsonlExportScope)
        return Section("错例 JSONL 预览（离线 Prompt / 管线调优）") {
            Picker("范围", selection: $jsonlExportScope) {
                Text("全部渠道").tag(ConsumedSourceChannel?.none)
                Text("仅短信").tag(ConsumedSourceChannel.sms)
                Text("仅微信").tag(ConsumedSourceChannel.wechat)
            }
            .pickerStyle(.menu)

            ScrollView {
                Text(payload.isEmpty ? "当前范围内暂无已标记错例。" : payload)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxHeight: 150)

            HStack {
                Button {
                    copyTextToPasteboard(payload)
                } label: {
                    Label("复制 JSONL", systemImage: "doc.on.doc")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(payload.isEmpty)
            }
        }
    }

    private func consumedMessageCard(_ summary: ConsumedSourceSummary) -> some View {
        let src = summary.source
        let outcome = sourceOutcomeDisplay(summary.outcome)
        let isEditing = editingErrorSourceId == src.id

        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 6) {
                Text(src.senderId ?? src.streamKey)
                    .font(.headline)
                SemanticTag(outcome.label, tone: outcome.tone)
                if src.errorFlag, let cat = src.errorCategory {
                    SemanticTag("错例 · \(sourceErrorCategoryDisplay(cat))", systemImage: "flag.fill", tone: .destructive)
                }
                Spacer()
                Text(String(src.receivedAt.prefix(16)).replacingOccurrences(of: "T", with: " "))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }

            Text(verdictSummaryLine(summary))

            if let fail = src.failureReason, !fail.isEmpty {
                Text("失败原因：\(fail)")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            if let note = src.errorNote, !note.isEmpty {
                Text("错例备注：\(note)")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            DisclosureGroup("查看原始消息") {
                Text(src.rawText)
                    .font(.footnote)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            HStack {
                if let firstOfferId = summary.linkedOfferIds.first {
                    Button("打开关联活动 →") {
                        onOpenOffer(firstOfferId)
                    }
                    .buttonStyle(.borderless)
                    .font(.caption)
                }
                Spacer()
                Button {
                    if isEditing {
                        editingErrorSourceId = nil
                    } else {
                        draftErrorCategory = src.errorCategory ?? .falseNegative
                        draftErrorNote = src.errorNote ?? ""
                        editingErrorSourceId = src.id
                    }
                } label: {
                    Label(
                        src.errorFlag ? "已标错例 · 编辑" : "标记消费错误",
                        systemImage: src.errorFlag ? "flag.fill" : "flag"
                    )
                    .font(.caption)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            if isEditing {
                Divider()
                VStack(alignment: .leading, spacing: 8) {
                    Picker("错误类型", selection: $draftErrorCategory) {
                        ForEach(SourceErrorCategory.allCases, id: \.self) { cat in
                            Text(sourceErrorCategoryDisplay(cat)).tag(cat)
                        }
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text("备注 / 预期结果（用于后续优化 Prompt）")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TextField("备注", text: $draftErrorNote, prompt: Text("输入预期提取或归属结果…"))
                            .labelsHidden()
                            .multilineTextAlignment(.leading)
                            .textFieldStyle(.roundedBorder)
                    }
                    HStack {
                        Button("保存错例") {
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
                            Button("取消标记", role: .destructive) {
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

                        Spacer()
                        Button("收起") { editingErrorSourceId = nil }
                            .buttonStyle(.borderless)
                            .font(.caption)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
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
                    Stepper("并发 \(aiPrefs.remoteConcurrency)", value: $aiPrefs.remoteConcurrency, in: 1...16)
                        .monospacedDigit()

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
                            Task { await runtime.clearRemoteAPIKey() }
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
                }
            }

            if let onOpenOnboarding {
                Section {
                    LabeledContent {
                        Button("打开引导…", action: onOpenOnboarding)
                            .buttonStyle(.bordered)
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
                        Task { await runtime.clearWxDBToken() }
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
                        TextField("搜索群聊或公众号名称…", text: $wxDBRoomSearch)
                            .textFieldStyle(.roundedBorder)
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
        } else if runtime.wxDBPreferences.enabled {
            Button("保存关闭状态") {
                Task {
                    await runtime.saveWxDBPreferences(wxDBPrefs, newAPIToken: nil)
                    store.showToast(runtime.lastRuntimeNote)
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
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
                            SemanticTag("系统通知已关闭", tone: .warning)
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

                if quietHoursEnabled {
                    Stepper("免打扰开始：\(String(format: "%02d:00", quietStartHour))", value: $quietStartHour, in: 0...23)
                        .monospacedDigit()
                    Stepper("免打扰结束：\(String(format: "%02d:00", quietEndHour))", value: $quietEndHour, in: 0...23)
                        .monospacedDigit()
                }
                Stepper("纯日期白天提醒时刻：\(String(format: "%02d:00", daytimeReminderHour))", value: $daytimeReminderHour, in: 6...21)
                    .monospacedDigit()

                HStack {
                    if let runtime = store.runtime {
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
                    Spacer()
                    Button("保存提醒设置") {
                        store.updateNotificationSettings(
                            quietStartHour: quietHoursEnabled ? quietStartHour : 0,
                            quietEndHour: quietHoursEnabled ? quietEndHour : 0,
                            daytimeReminderHour: daytimeReminderHour
                        )
                        store.scheduleNotificationReconcile()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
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

                Text("活动 \(store.activeOffers.count) · 跟踪 \(store.trackedCampaigns(filter: .all).count) · 卡片与账户 \(store.holdings.count)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()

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
                    ScrollView {
                        Text(exportedLibraryText())
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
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
                            Text(key)
                                .font(.footnote.monospaced())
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
                    if !store.trashedOffers.isEmpty {
                        Text("活动（\(store.trashedOffers.count)）")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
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
                                    Text("\(offer.issuer) · \(offer.benefit) · 30 天内可恢复").font(.caption2).foregroundStyle(.secondary)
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
                                .buttonStyle(.borderless)
                                .foregroundStyle(DRColor.danger)
                                .font(.caption)
                            }
                        }
                    }

                    if !store.trashedEntitlements.isEmpty {
                        Text("独立权益（\(store.trashedEntitlements.count)）")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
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
                                    Text("\(ent.issuer) · \(ent.valueDisplay) · 30 天内可恢复").font(.caption2).foregroundStyle(.secondary)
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
                                .buttonStyle(.borderless)
                                .foregroundStyle(DRColor.danger)
                                .font(.caption)
                            }
                        }
                    }

                    HStack {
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
                        .tint(.red)
                        .foregroundStyle(DRColor.danger)
                        .controlSize(.small)
                    }
                }
            }
        }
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
            return "JointGate / 规则预过滤 · 判为非优惠或营销广告"
        case .failed:
            return "识别失败 · 可在运行状态重新排队或标记错例"
        case .pending:
            return "待本机识别队列处理"
        }
    }
}
