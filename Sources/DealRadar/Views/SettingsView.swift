import AppKit
import DealRadarCore
import DealRadarSync
import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @Bindable var store: DealStore

    var body: some View {
        TabView {
            Tab("信息来源", systemImage: "message") {
                SourcesSettingsTab(store: store)
            }

            Tab("微信监听", systemImage: "ellipsis.message") {
                WeChatSettingsTab(store: store)
            }

            Tab("AI 引擎", systemImage: "sparkles") {
                AIEngineSettingsTab(store: store)
            }

            Tab("关注偏好", systemImage: "slider.horizontal.3") {
                PreferencesSettingsTab(store: store)
            }

            Tab("我的卡包", systemImage: "creditcard") {
                WalletSettingsTab(store: store)
            }

            Tab("通知与数据", systemImage: "bell.badge") {
                NotificationsAndDataSettingsTab(store: store)
            }
        }
        .frame(minWidth: 660, idealWidth: 740, minHeight: 540, idealHeight: 620)
        .overlay(alignment: .bottom) {
            Group {
                if let toast = store.toast {
                    Text(toast.message)
                        .font(.callout.weight(.medium))
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                        .glassEffect(.regular, in: Capsule())
                        .padding(.bottom, 16)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .allowsHitTesting(false)
            .animation(.smooth, value: store.toast)
        }
    }
}

private struct SourcesSettingsTab: View {
    @Bindable var store: DealStore

    private let mileageRefreshIntervals = [3, 6, 12, 24]

    var body: some View {
        Form {
            Section("macOS 信息（iMessage 与转发短信）") {
                Toggle("启用后台自动监控", isOn: Binding(
                    get: { store.settings.messagesMonitoringEnabled },
                    set: { newValue in store.updateSettings { $0.messagesMonitoringEnabled = newValue } }
                ))

                LabeledContent("完全磁盘访问权限（FDA）") {
                    HStack(spacing: 8) {
                        Text(permissionLabel)
                            .foregroundStyle(store.permissionStatus == .authorized ? .green : .orange)
                        Button("打开隐私与安全性") {
                            MessagesReaderService.openFullDiskAccessSettings()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .help("打开「隐私与安全性」后，请向下点进「完全磁盘访问权限」勾选 Rewards Filter")
                        Button("重新检测") {
                            store.refreshSystemStatus()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }

                Text("将扫描「信息」App 中收到的全部信息，用于识别优惠活动；接收普通手机短信需在 iPhone 的「设置 → 信息 → 信息转发」中开启本台 Mac。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("航司里程定时自动刷新") {
                Toggle("定时刷新已绑定直连 API 的航司里程", isOn: Binding(
                    get: { store.settings.mileageAutoRefreshEnabled },
                    set: { enabled in
                        store.setMileageAutoRefresh(enabled: enabled)
                    }
                ))

                Picker("自动刷新间隔", selection: Binding(
                    get: { nearestIntervalOption(store.settings.clampedMileageAutoRefreshIntervalHours) },
                    set: { hours in
                        store.setMileageAutoRefresh(
                            enabled: store.settings.mileageAutoRefreshEnabled,
                            intervalHours: hours
                        )
                    }
                )) {
                    ForEach(mileageRefreshIntervals, id: \.self) { hours in
                        Text("每 \(hours) 小时").tag(hours)
                    }
                }
                .disabled(!store.settings.mileageAutoRefreshEnabled)

                Text("当前已绑定 \(store.linkedMileageAccountCount) 家航司直连 API 凭证；开启后将在后台按间隔自动检查并同步余额与定级航段。")
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }

            Section("应用行为") {
                Toggle("开机自动启动", isOn: Binding(
                    get: { store.settings.launchAtLogin },
                    set: { newValue in store.setLaunchAtLogin(newValue) }
                ))
            }
        }
        .formStyle(.grouped)
    }

    private func nearestIntervalOption(_ hours: Int) -> Int {
        if mileageRefreshIntervals.contains(hours) {
            return hours
        }
        return mileageRefreshIntervals.min(by: { abs($0 - hours) < abs($1 - hours) }) ?? 6
    }

    private var permissionLabel: String {
        switch store.permissionStatus {
        case .authorized: "已授权"
        case .denied: "未授权"
        case .unavailable(let reason): reason
        }
    }
}

private struct AIEngineSettingsTab: View {
    @Bindable var store: DealStore

    @State private var selectedMode: AIEngineMode = .appleOnDevice
    @State private var apiKeyInput: String = ""
    @State private var savedAPIKey: String = ""
    @State private var loadedKeyProvider: CloudAPIProvider?
    @State private var testStatusMessage: String?
    @State private var testSucceeded = false
    @State private var isTesting = false
    @State private var showCloudPrivacyAlert = false
    @State private var offendingRuleHotspots: [(ruleID: String, count: Int)] = []
    @State private var cascadeDisagreementCount: Int = 0
    @State private var recentCascadeDisagreements: [CascadeDisagreementRecord] = []
    @State private var discoveredModels: [String] = []
    @State private var isDiscoveringModels = false
    @State private var discoveryStatusMessage: String?
    @State private var discoverySucceeded = false

    private enum OMLXPreset: String, CaseIterable, Identifiable {
        case flagship35B
        case lightweight4B
        case cascade3BToOMLX

        var id: String { rawValue }

        var title: String {
            switch self {
            case .flagship35B: "主力满血 · 35B"
            case .lightweight4B: "轻量省内存 · 4B"
            case .cascade3BToOMLX: "分级省电 · 3B→oMLX"
            }
        }

        var subtitle: String {
            switch self {
            case .flagship35B: "Qwen4-35B-A3B · 128/128 全满分"
            case .lightweight4B: "Qwen3.5-4B-8bit · 128/128 低显存"
            case .cascade3BToOMLX: "常规离线 3B，灰区/多卡自动升 oMLX"
            }
        }

        var defaultModelID: String {
            switch self {
            case .flagship35B, .cascade3BToOMLX: "Qwen4-35B-A3B-Uncensored-MLX-oQ4e-MTP"
            case .lightweight4B: "Qwen3.5-4B-8bit"
            }
        }

        var enableCascade: Bool {
            self == .cascade3BToOMLX
        }

        func resolveModelID(from available: [String]) -> String {
            switch self {
            case .flagship35B:
                return available.first(where: { $0.localizedCaseInsensitiveContains("Qwen4-35B") })
                    ?? available.first(where: { $0.localizedCaseInsensitiveContains("35B") })
                    ?? available.first
                    ?? defaultModelID
            case .lightweight4B:
                return available.first(where: { $0.localizedCaseInsensitiveContains("Qwen3.5-4B-8bit") })
                    ?? available.first(where: { $0.localizedCaseInsensitiveContains("4B-8bit") })
                    ?? available.first(where: { $0.localizedCaseInsensitiveContains("4B") })
                    ?? available.first
                    ?? defaultModelID
            case .cascade3BToOMLX:
                return available.first(where: { $0.localizedCaseInsensitiveContains("Qwen4-35B") })
                    ?? available.first(where: { $0.localizedCaseInsensitiveContains("Qwen3.5-4B-8bit") })
                    ?? available.first
                    ?? defaultModelID
            }
        }
    }

    private static let defaultOMLXBaseURL = "http://127.0.0.1:8000/v1"

    var body: some View {
        Form {
            Section("识别引擎模式") {
                Picker("引擎", selection: $selectedMode) {
                    Text("本机 Apple AI（默认 · 完全离线）").tag(AIEngineMode.appleOnDevice)
                    Text("Apple 私有云计算（需联网）").tag(AIEngineMode.applePCC)
                    Text("用户自配云端 AI API").tag(AIEngineMode.cloudAPI)
                }
                .pickerStyle(.radioGroup)
                .onChange(of: selectedMode) { _, newValue in
                    if newValue == .cloudAPI && !store.settings.cloudPrivacyAcknowledged && !store.settings.isLocalOrLANEndpoint {
                        showCloudPrivacyAlert = true
                    } else {
                        store.updateSettings { $0.aiEngineMode = newValue }
                        if newValue == .cloudAPI {
                            loadAPIKeyIfNeeded(for: store.settings.cloudProvider)
                        }
                    }
                }

                if selectedMode == .appleOnDevice {
                    LabeledContent("本机模型状态") {
                        switch store.appleAIStatus {
                        case .available(let modelName, let supportsVision, let contextSize):
                            Text("已就绪 · \(modelName)\(supportsVision ? "（支持读图）" : "") · \(contextSize) 上下文")
                                .font(.caption)
                                .monospacedDigit()
                                .foregroundStyle(.green)
                        case .unavailable(let reason):
                            Text(reason)
                                .font(.caption)
                                .foregroundStyle(.orange)
                        }
                    }
                } else if selectedMode == .applePCC {
                    LabeledContent("私有云状态") {
                        Text(store.applePCCAvailable ? "可用（受系统配额限制）" : "当前不可用")
                            .font(.caption)
                            .foregroundStyle(store.applePCCAvailable ? .green : .orange)
                    }
                }
            }

            Section("本机 oMLX 一键预设") {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Button {
                            discoverLocalOMLX(switchToCloudMode: true)
                        } label: {
                            Label(isDiscoveringModels ? "正在扫描本机 oMLX…" : "发现本机 oMLX", systemImage: "magnifyingglass.circle")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(isDiscoveringModels)

                        if let msg = discoveryStatusMessage {
                            Text(msg)
                                .font(.caption)
                                .foregroundStyle(discoverySucceeded ? .green : .orange)
                                .lineLimit(2)
                        }
                    }

                    HStack(spacing: 8) {
                        ForEach(OMLXPreset.allCases) { preset in
                            let isActive = isPresetActive(preset)
                            Button {
                                applyOMLXPreset(preset)
                            } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 4) {
                                        Text(preset.title)
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(isActive ? Color.accentColor : .primary)
                                            .lineLimit(1)
                                        Spacer(minLength: 2)
                                        if isActive {
                                            Image(systemName: "checkmark.circle.fill")
                                                .font(.caption)
                                                .foregroundStyle(Color.accentColor)
                                        }
                                    }
                                    Text(preset.subtitle)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.vertical, 6)
                                .padding(.horizontal, 8)
                                .background(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(isActive ? Color.accentColor.opacity(0.10) : Color.primary.opacity(0.03))
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .strokeBorder(
                                            isActive ? Color.accentColor.opacity(0.55) : Color.primary.opacity(0.10),
                                            lineWidth: isActive ? 1.2 : 0.75
                                        )
                                )
                            }
                            .buttonStyle(.plain)
                            .disabled(isDiscoveringModels || (preset.enableCascade && !store.appleAIStatus.isAvailable))
                        }
                    }
                }
                .padding(.vertical, 2)
            }

            if selectedMode == .cloudAPI {
                Section {
                    if store.settings.isLocalOrLANEndpoint {
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: "network.badge.shield.half.filled")
                                .foregroundStyle(.green)
                                .font(.title3)
                            VStack(alignment: .leading, spacing: 4) {
                                Text("局域网 / 本机 API 接口")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.green)
                                Text("当前 Base URL 位于本机或局域网内，数据仅在内网流转；批量扫描支持自定义每批条数与高并发满速执行。")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 4)
                    } else {
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: "exclamationmark.shield.fill")
                                .foregroundStyle(.red)
                                .font(.title3)
                            VStack(alignment: .leading, spacing: 4) {
                                Text("隐私泄露风险提醒")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.red)
                                Text("启用公网云端 AI API 后，系统监控到的全部信息内容与你粘贴的图文都会发送至所配置的第三方服务器，其中可能包含个人对话、隐私信息或验证码，存在数据泄露风险。如需完全离线，请切回「本机 Apple AI」或改用局域网接口。")
                                    .font(.caption)
                                    .foregroundStyle(.primary)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }

                Section("API 配置（高并发批量快筛 + 失败自动回退）") {
                    Picker("服务商预设", selection: Binding(
                        get: { store.settings.cloudProvider },
                        set: { provider in
                            let oldProvider = store.settings.cloudProvider
                            if loadedKeyProvider == oldProvider && apiKeyInput != savedAPIKey {
                                try? KeychainService.saveAPIKey(apiKeyInput, for: oldProvider)
                            }
                            store.updateSettings {
                                $0.cloudProvider = provider
                                $0.cloudBaseURL = provider.defaultBaseURL
                                $0.cloudModel = provider.defaultModel
                            }
                            loadAPIKeyIfNeeded(for: provider, force: true)
                        }
                    )) {
                        ForEach(CloudAPIProvider.allCases) { provider in
                            Text(provider.displayName).tag(provider)
                        }
                    }

                    TextField("Base URL", text: Binding(
                        get: { store.settings.cloudBaseURL },
                        set: { value in store.updateSettings { $0.cloudBaseURL = value } }
                    ))

                    HStack(spacing: 8) {
                        TextField("Model ID", text: Binding(
                            get: { store.settings.cloudModel },
                            set: { value in store.updateSettings { $0.cloudModel = value } }
                        ))

                        if store.settings.cloudProvider == .openAICompatible {
                            Button {
                                refreshModelsFromCurrentEndpoint()
                            } label: {
                                Text(isDiscoveringModels ? "拉取中…" : "拉取模型")
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(isDiscoveringModels)
                        }
                    }

                    if store.settings.cloudProvider == .openAICompatible && !discoveredModels.isEmpty {
                        let hasCurrentModelInList = discoveredModels.contains(store.settings.cloudModel)
                        Picker("已发现模型", selection: Binding(
                            get: {
                                hasCurrentModelInList ? store.settings.cloudModel : ""
                            },
                            set: { value in
                                guard !value.isEmpty else { return }
                                store.updateSettings { $0.cloudModel = value }
                            }
                        )) {
                            if !hasCurrentModelInList {
                                Text(store.settings.cloudModel.isEmpty ? "请选择模型…" : "自定义（\(store.settings.cloudModel)）")
                                    .tag("")
                            }
                            ForEach(discoveredModels, id: \.self) { modelID in
                                Text(modelID).tag(modelID)
                            }
                        }
                    }

                    HStack(spacing: 8) {
                        SecureField(
                            "API Key",
                            text: $apiKeyInput,
                            prompt: Text(store.settings.isLocalOrLANEndpoint ? "本机 / 局域网接口可留空" : "安全存储于 macOS 钥匙串")
                        )
                        .onSubmit {
                            persistAPIKey(showFeedback: true)
                        }

                        Button("保存") {
                            persistAPIKey(showFeedback: true)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(apiKeyInput == savedAPIKey)
                    }

                    Stepper(
                        value: Binding(
                            get: { store.settings.clampedCloudConcurrency },
                            set: { val in store.updateSettings { $0.cloudConcurrency = val } }
                        ),
                        in: 1...32
                    ) {
                        LabeledContent("批量扫描并发数") {
                            Text("\(store.settings.clampedCloudConcurrency) 路")
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                    }

                    Picker(
                        "图片消息处理方式",
                        selection: Binding(
                            get: { store.settings.cloudVisionStrategy },
                            set: { val in store.updateSettings { $0.cloudVisionStrategy = val } }
                        )
                    ) {
                        ForEach(CloudVisionStrategy.allCases) { strategy in
                            Text(strategy.displayName).tag(strategy)
                        }
                    }

                    Stepper(
                        value: Binding(
                            get: { store.settings.clampedCloudBatchSize },
                            set: { val in store.updateSettings { $0.cloudBatchSize = val } }
                        ),
                        in: 1...24
                    ) {
                        LabeledContent("快筛每批条数") {
                            Text("\(store.settings.clampedCloudBatchSize) 条/批")
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                    }

                    HStack(spacing: 10) {
                        Button {
                            testConnection()
                        } label: {
                            ZStack {
                                Text("测试连接")
                                    .opacity(isTesting ? 0 : 1)
                                if isTesting {
                                    ProgressView()
                                        .controlSize(.small)
                                }
                            }
                        }
                        .buttonStyle(.bordered)
                        .disabled(isTesting)

                        if let msg = testStatusMessage {
                            Text(msg)
                                .font(.caption)
                                .foregroundStyle(testSucceeded ? .green : .red)
                                .lineLimit(2)
                        }
                    }

                    Toggle(isOn: Binding(
                        get: { store.settings.enableCascadeRouting },
                        set: { val in store.updateSettings { $0.enableCascadeRouting = val } }
                    )) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("分级路由（优先本机 Apple AI）")
                            Text("常规短信先由本机 3B 离线处理；仅在灰区置信度、需人工复核或复杂多区海报时自动升级到当前 API 模型，节省算力并降低外发。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .disabled(!store.appleAIStatus.isAvailable)

                    if store.settings.cloudProvider == .openAICompatible && store.settings.isLocalOrLANEndpoint {
                        Picker("本地分阶段思考", selection: Binding(
                            get: { store.settings.localExtractionThinkingMode },
                            set: { mode in store.updateSettings { $0.localExtractionThinkingMode = mode } }
                        )) {
                            ForEach(LocalExtractionThinkingMode.allCases) { mode in
                                Text(mode.displayName).tag(mode)
                            }
                        }
                        Text("开启「智能分阶段」后，Stage-1 批量初筛与状态路由始终锁定关闭思考 + 严格 JSON；仅 Stage-2 深度抽取启用轻思考（Qwen4 用 low，Qwen3.5 用 budget 1024），遇到 JSON 截断时自动回退关闭思考重抽。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Section("分级路由分歧统计") {
                if cascadeDisagreementCount == 0 {
                    Text("暂无本机 3B 与云端/局域网模型的分级路由分歧记录。开启「分级路由」后，升级复核产生的分歧会自动写入 SQLite 并在此展示。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    LabeledContent("累计升级分歧") {
                        HStack(spacing: 10) {
                            Text("\(cascadeDisagreementCount) 条")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.orange)
                            Button("清空记录", role: .destructive) {
                                Task {
                                    await store.clearCascadeDisagreements()
                                    cascadeDisagreementCount = 0
                                    recentCascadeDisagreements = []
                                }
                            }
                            .buttonStyle(.borderless)
                            .font(.caption)
                        }
                    }
                    ForEach(Array(recentCascadeDisagreements.enumerated()), id: \.offset) { _, rec in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                Text("\(Self.actionLabel(rec.tier1Action)) \(Int((rec.tier1Confidence * 100).rounded()))% → \(Self.actionLabel(rec.tier2Action)) \(Int((rec.tier2Confidence * 100).rounded()))%")
                                    .font(.caption.weight(.medium))
                                    .monospacedDigit()
                                    .foregroundStyle(.orange)
                                Spacer()
                                Text(Self.escalationReasonLabel(rec.escalationReason))
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1.5)
                                    .background(Color.secondary.opacity(0.10), in: Capsule())
                                    .lineLimit(1)
                            }
                            Text(rec.sourceSnippet)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                        .padding(.vertical, 2)
                    }
                }
            }

            Section("漏召回反馈诊断") {
                if offendingRuleHotspots.isEmpty {
                    Text("暂无被手动捞回的高频拦截规则。你在扫描日志中点击「捞回」后，系统会自动注入快筛召回纠偏并在此统计对应规则。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(offendingRuleHotspots, id: \.ruleID) { item in
                        LabeledContent {
                            Text("捞回 \(item.count) 次")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.orange)
                        } label: {
                            Text(item.ruleID)
                                .font(.caption.monospaced())
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .task {
            offendingRuleHotspots = await store.loadOffendingRuleHotspots(minCount: 1)
            let cascadeSummary = await store.loadCascadeDisagreementsSummary(limit: 5)
            cascadeDisagreementCount = cascadeSummary.totalCount
            recentCascadeDisagreements = cascadeSummary.recent
            if store.settings.cloudProvider == .openAICompatible && store.settings.isLocalOrLANEndpoint {
                refreshModelsFromCurrentEndpoint(silent: true)
            }
        }
        .onAppear {
            selectedMode = store.settings.aiEngineMode
            if selectedMode == .cloudAPI {
                loadAPIKeyIfNeeded(for: store.settings.cloudProvider)
            }
        }
        .onChange(of: store.settings.aiEngineMode) { _, newValue in
            if selectedMode != newValue {
                selectedMode = newValue
            }
            if newValue == .cloudAPI {
                loadAPIKeyIfNeeded(for: store.settings.cloudProvider)
            }
        }
        .onDisappear {
            if loadedKeyProvider == store.settings.cloudProvider && apiKeyInput != savedAPIKey {
                persistAPIKey(showFeedback: false)
            }
        }
        .alert("确认启用云端 AI API？", isPresented: $showCloudPrivacyAlert) {
            Button("继续启用云端 API", role: .destructive) {
                store.updateSettings {
                    $0.cloudPrivacyAcknowledged = true
                    $0.aiEngineMode = .cloudAPI
                }
                loadAPIKeyIfNeeded(for: store.settings.cloudProvider)
            }
            Button("取消", role: .cancel) {
                selectedMode = store.settings.aiEngineMode
            }
        } message: {
            Text("开启后，本应用扫描到的全部信息文本与图片将发送至你配置的第三方 AI 服务商，可能包含个人隐私与验证码。请确认你信任所配置的 API 服务商。")
        }
    }

    private func isPresetActive(_ preset: OMLXPreset) -> Bool {
        guard store.settings.aiEngineMode == .cloudAPI,
              store.settings.cloudProvider == .openAICompatible,
              store.settings.isLocalOrLANEndpoint else {
            return false
        }
        if preset.enableCascade {
            return store.settings.enableCascadeRouting
        }
        guard !store.settings.enableCascadeRouting else { return false }
        let model = store.settings.cloudModel
        switch preset {
        case .flagship35B:
            return model.localizedCaseInsensitiveContains("35B")
        case .lightweight4B:
            return model.localizedCaseInsensitiveContains("4B")
        case .cascade3BToOMLX:
            return false
        }
    }

    private static func actionLabel(_ action: OfferDecisionActionKind) -> String {
        switch action {
        case .reject: "拒绝"
        case .createNew: "新建"
        case .mergeInto: "合并补充"
        case .progressUpdate: "进度更新"
        case .completeAndReward: "达标发奖"
        }
    }

    private static func escalationReasonLabel(_ raw: String) -> String {
        if raw.hasPrefix("tier1_gray_confidence") { return "灰区置信度" }
        if raw.hasPrefix("tier1_needs_review") { return "需人工复核" }
        if raw.hasPrefix("tier1_guard_downgraded") { return "护栏降级复核" }
        if raw.hasPrefix("tier1_state_machine_active_deals_margin") { return "状态机边际复核" }
        if raw.hasPrefix("multi_region") || raw.hasPrefix("long_text") { return "复杂多区/长文" }
        return raw
    }

    private func discoverLocalOMLX(switchToCloudMode: Bool) {
        isDiscoveringModels = true
        discoveryStatusMessage = nil
        Task {
            do {
                let models = try await store.fetchCloudModels(baseURL: Self.defaultOMLXBaseURL, apiKey: "")
                discoveredModels = models
                discoverySucceeded = true
                discoveryStatusMessage = models.isEmpty
                    ? "已连接本机 oMLX，但当前未加载模型"
                    : "已发现本机 oMLX（\(models.count) 个模型）"
                if switchToCloudMode {
                    let preferred = models.contains(store.settings.cloudModel)
                        ? store.settings.cloudModel
                        : OMLXPreset.flagship35B.resolveModelID(from: models)
                    store.updateSettings {
                        $0.aiEngineMode = .cloudAPI
                        $0.cloudProvider = .openAICompatible
                        $0.cloudBaseURL = Self.defaultOMLXBaseURL
                        $0.cloudModel = preferred
                        $0.cloudVisionStrategy = .ocrTextOnlyToCloud
                        $0.cloudConcurrency = min($0.clampedCloudConcurrency, 4)
                    }
                    selectedMode = .cloudAPI
                    loadAPIKeyIfNeeded(for: .openAICompatible)
                }
            } catch {
                discoverySucceeded = false
                discoveryStatusMessage = "未检测到本机 oMLX（127.0.0.1:8000）：\(error.localizedDescription)"
            }
            isDiscoveringModels = false
        }
    }

    private func refreshModelsFromCurrentEndpoint(silent: Bool = false) {
        let baseURL = store.settings.cloudBaseURL
        let key = apiKeyInput
        isDiscoveringModels = true
        if !silent {
            discoveryStatusMessage = nil
        }
        Task {
            do {
                let models = try await store.fetchCloudModels(baseURL: baseURL, apiKey: key)
                discoveredModels = models
                if !silent {
                    discoverySucceeded = true
                    discoveryStatusMessage = "已拉取 \(models.count) 个可用模型"
                }
            } catch {
                if !silent {
                    discoverySucceeded = false
                    discoveryStatusMessage = "拉取模型失败：\(error.localizedDescription)"
                }
            }
            isDiscoveringModels = false
        }
    }

    private func applyOMLXPreset(_ preset: OMLXPreset) {
        isDiscoveringModels = true
        discoveryStatusMessage = nil
        Task {
            let liveModels = (try? await store.fetchCloudModels(baseURL: Self.defaultOMLXBaseURL, apiKey: "")) ?? discoveredModels
            if !liveModels.isEmpty {
                discoveredModels = liveModels
            }
            let chosenModel = preset.resolveModelID(from: liveModels)
            store.updateSettings {
                $0.aiEngineMode = .cloudAPI
                $0.cloudProvider = .openAICompatible
                $0.cloudBaseURL = Self.defaultOMLXBaseURL
                $0.cloudModel = chosenModel
                $0.cloudConcurrency = 2
                $0.cloudBatchSize = 12
                $0.cloudVisionStrategy = .ocrTextOnlyToCloud
                $0.enableCascadeRouting = preset.enableCascade && store.appleAIStatus.isAvailable
            }
            selectedMode = .cloudAPI
            loadAPIKeyIfNeeded(for: .openAICompatible)
            discoverySucceeded = !liveModels.isEmpty
            discoveryStatusMessage = liveModels.isEmpty
                ? "已套用「\(preset.title)」预设（请确认本机 oMLX 已启动）"
                : "已套用「\(preset.title)」→ \(chosenModel)"
            isDiscoveringModels = false
            store.showToast("已切换至 \(preset.title)")
        }
    }

    private func loadAPIKeyIfNeeded(for provider: CloudAPIProvider, force: Bool = false) {
        guard force || loadedKeyProvider != provider else { return }
        loadedKeyProvider = nil
        apiKeyInput = ""
        savedAPIKey = ""
        Task {
            let loaded = await Task.detached(priority: .userInitiated) {
                KeychainService.loadAPIKey(for: provider)
            }.value
            guard store.settings.cloudProvider == provider else { return }
            if apiKeyInput.isEmpty {
                apiKeyInput = loaded
            }
            savedAPIKey = loaded
            loadedKeyProvider = provider
        }
    }

    private func persistAPIKey(showFeedback: Bool) {
        let provider = store.settings.cloudProvider
        do {
            try KeychainService.saveAPIKey(apiKeyInput, for: provider)
            savedAPIKey = apiKeyInput
            loadedKeyProvider = provider
            if showFeedback {
                store.showToast("API Key 已保存到钥匙串")
            }
        } catch {
            if showFeedback {
                store.showToast("保存 API Key 失败：\(error.localizedDescription)")
            }
        }
    }

    private func testConnection() {
        if apiKeyInput != savedAPIKey {
            persistAPIKey(showFeedback: false)
        }
        isTesting = true
        testStatusMessage = nil
        let currentSettings = store.settings
        let key = apiKeyInput
        Task {
            do {
                let message = try await store.testCloudConnection(settings: currentSettings, apiKey: key)
                testSucceeded = true
                testStatusMessage = message
            } catch {
                testSucceeded = false
                testStatusMessage = error.localizedDescription
            }
            isTesting = false
        }
    }
}

private struct PreferencesSettingsTab: View {
    @Bindable var store: DealStore
    @State private var excludedInput: String = ""

    var body: some View {
        Form {
            Section("关注机构范围（左侧 Tab 按命中机构动态生成）") {
                ForEach(DealDomain.allCases) { domain in
                    let isSelected = store.settings.enabledDomains.contains(domain)
                    Toggle(isOn: Binding(
                        get: { isSelected },
                        set: { enabled in
                            store.updateSettings {
                                if enabled {
                                    $0.enabledDomains.insert(domain)
                                } else {
                                    $0.enabledDomains.remove(domain)
                                }
                            }
                        }
                    )) {
                        VStack(alignment: .leading, spacing: 2) {
                            Label(domain.displayName, systemImage: domain.symbolName)
                            Text(domainSubtitle(domain))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }

            Section {
                TextEditor(text: Binding(
                    get: { store.settings.userPreferencePrompt },
                    set: { value in store.updateSettings { $0.userPreferencePrompt = value } }
                ))
                .font(.callout)
                .frame(height: 84)
                .padding(6)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.75)
                )
                Text("示例：重点关注招行/建行/云闪付立减和国航/东航里程加赠，忽略分期与贷款推广。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } header: {
                HStack {
                    Text("自然语言关注偏好")
                    Spacer()
                    if !store.settings.userPreferencePrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Button("清空") {
                            store.updateSettings { $0.userPreferencePrompt = "" }
                        }
                        .buttonStyle(.borderless)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                }
            }

            Section("不想看的关键字（逗号分隔）") {
                TextField(
                    "屏蔽关键词",
                    text: $excludedInput,
                    prompt: Text("例如：贷款, 备用金, 医美, 刷单")
                )
                    .onChange(of: excludedInput) { _, newValue in
                        let tokens = newValue
                            .replacingOccurrences(of: "，", with: ",")
                            .components(separatedBy: ",")
                            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                            .filter { !$0.isEmpty }
                        store.updateSettings { $0.excludedKeywords = tokens }
                    }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            excludedInput = store.settings.excludedKeywords.joined(separator: ", ")
        }
    }

    private func domainSubtitle(_ domain: DealDomain) -> String {
        switch domain {
        case .bank: "各大银行信用卡与借记卡立减、返现、达标活动"
        case .cardNetwork: "美国运通、Visa、万事达、JCB、银联等卡组织专属活动"
        case .payment: "微信支付、支付宝、云闪付、京东支付、美团支付、抖音支付等所有支付渠道"
        case .airline: "各大航空公司机票券、会员日与里程加赠活动"
        }
    }
}

private struct NotificationsAndDataSettingsTab: View {
    @Bindable var store: DealStore
    @State private var showClearExpiredConfirm = false
    @State private var showResetConfirm = false
    @State private var dbFileSizeBytes: Int64 = 0

    @State private var webDAVURLInput: String = ""
    @State private var webDAVUserInput: String = ""
    @State private var webDAVPasswordInput: String = ""
    @State private var webDAVPassphraseInput: String = ""
    @State private var isTestingWebDAV: Bool = false
    @State private var webDAVTestMessage: String?
    @State private var webDAVTestSucceeded: Bool = false
    @State private var showBackupCloudKitSection: Bool = false

    private var isWebDAVSyncing: Bool {
        if case .syncing = store.webDAVSyncStatus { return true }
        return false
    }

    private var isSyncing: Bool {
        if case .syncing = store.cloudKitSyncStatus { return true }
        return false
    }

    private var hasAnyLocalDataToReset: Bool {
        store.bucketCounts.allDeals > 0
            || !store.userCards.isEmpty
            || !store.mileageAccounts.isEmpty
            || !store.scanLogs.isEmpty
            || store.failedScanLogsCount > 0
            || store.syncHealth.attachmentCount > 0
    }

    var body: some View {
        Form {
            Section("系统通知") {
                Toggle("发现新优惠时发送通知", isOn: Binding(
                    get: { store.settings.notifyNewDeals },
                    set: { value in store.updateSettings { $0.notifyNewDeals = value } }
                ))

                Picker("临期提醒提前时间", selection: Binding(
                    get: { store.settings.expiryReminderLeadTime },
                    set: { value in store.updateSettings { $0.expiryReminderLeadTime = value } }
                )) {
                    ForEach(ExpiryReminderLeadTime.allCases) { option in
                        Text(option.displayName).tag(option)
                    }
                }
            }

            Section("NAS WebDAV 加密同步（Mac ↔ iPhone）") {
                Toggle("启用 NAS WebDAV 增量同步", isOn: Binding(
                    get: { store.settings.webDAVSyncEnabled },
                    set: { enabled in
                        store.saveWebDAVConfig(
                            baseURL: webDAVURLInput,
                            username: webDAVUserInput,
                            password: webDAVPasswordInput,
                            passphrase: webDAVPassphraseInput
                        )
                        store.setWebDAVSyncEnabled(enabled)
                    }
                ))

                TextField(
                    "目录地址",
                    text: $webDAVURLInput,
                    prompt: Text("https://nas.local:5006/RewardsFilterSync")
                )
                TextField(
                    "用户名",
                    text: $webDAVUserInput,
                    prompt: Text("NAS WebDAV 账号")
                )
                SecureField(
                    "密码",
                    text: $webDAVPasswordInput,
                    prompt: Text("安全存储于系统钥匙串")
                )
                SecureField(
                    "加密口令",
                    text: $webDAVPassphraseInput,
                    prompt: Text("推荐 · 两端填相同口令，NAS 仅存密文")
                )

                LabeledContent("同步状态") {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(webDAVStatusDotColor)
                            .frame(width: 7, height: 7)
                        Text(webDAVStatusText)
                            .font(.caption)
                            .monospacedDigit()
                            .foregroundStyle(webDAVStatusColor)
                            .lineLimit(2)
                            .multilineTextAlignment(.trailing)
                    }
                }

                HStack(spacing: 8) {
                    Button(isTestingWebDAV ? "测试中…" : "保存并测试连接") {
                        saveAndTestWebDAV()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(isTestingWebDAV || webDAVURLInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                    if store.settings.webDAVSyncEnabled {
                        Button(isWebDAVSyncing ? "同步中…" : "立即同步") {
                            store.saveWebDAVConfig(
                                baseURL: webDAVURLInput,
                                username: webDAVUserInput,
                                password: webDAVPasswordInput,
                                passphrase: webDAVPassphraseInput
                            )
                            Task { await store.triggerWebDAVSyncNow() }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(isWebDAVSyncing)
                    }

                    Spacer()
                }

                if let testMsg = webDAVTestMessage {
                    Label(testMsg, systemImage: webDAVTestSucceeded ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(webDAVTestSucceeded ? .green : .orange)
                }

                LabeledContent("待同步本地变更") {
                    Text(store.syncHealth.totalDirtyCount == 0 ? "全部已同步" : "\(store.syncHealth.totalDirtyCount) 条待上传")
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(store.syncHealth.totalDirtyCount == 0 ? .secondary : Color.accentColor)
                }

                Label(
                    "支持群晖/飞牛/威联通/Alist 等标准 WebDAV。填入加密口令后，所有优惠、券码、里程与图片均在离机前以 AES-256-GCM 加密；银行卡包、动账短信与 AI Key 永不上传。",
                    systemImage: "lock.shield.fill"
                )
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            Section {
                DisclosureGroup("备用：iCloud 私有同步（当前默认关闭）", isExpanded: $showBackupCloudKitSection) {
                    Toggle("启用 CloudKit 私有库同步", isOn: Binding(
                        get: { store.settings.cloudKitSyncEnabled },
                        set: { enabled in store.setCloudKitSyncEnabled(enabled) }
                    ))

                    LabeledContent("同步状态") {
                        HStack(spacing: 8) {
                            HStack(spacing: 5) {
                                Circle()
                                    .fill(cloudKitStatusDotColor)
                                    .frame(width: 7, height: 7)
                                Text(cloudKitStatusText)
                                    .font(.caption)
                                    .monospacedDigit()
                                    .foregroundStyle(cloudKitStatusColor)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.trailing)
                            }
                            if store.settings.cloudKitSyncEnabled {
                                Button(isSyncing ? "同步中…" : "立即同步") {
                                    Task { await store.triggerCloudKitSyncNow() }
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .disabled(isSyncing)
                            }
                        }
                    }

                    Text("需在 Apple Developer 后台注册 iCloud 容器（\(CloudKitSyncCoordinator.defaultContainerIdentifier)）并嵌入 Provisioning Profile 后启用；若已使用 NAS WebDAV 同步，保持关闭即可。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section("本地数据管理") {
                LabeledContent("本地数据库体积") {
                    Text(ByteCountFormatter.string(fromByteCount: dbFileSizeBytes, countStyle: .file))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }

                LabeledContent("本地附件缓存") {
                    HStack(spacing: 8) {
                        Text("\(store.syncHealth.attachmentCount) 张 · \(ByteCountFormatter.string(fromByteCount: store.syncHealth.attachmentBytes, countStyle: .file))")
                            .font(.caption)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                        Button("清理孤立缓存") {
                            store.runAttachmentGarbageCollection()
                            scheduleDBSizeRefresh()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(store.syncHealth.attachmentCount == 0)
                    }
                }

                HStack(spacing: 10) {
                    Button("导出 JSON") { exportData(asJSON: true) }
                        .buttonStyle(.bordered)
                        .disabled(store.bucketCounts.allDeals == 0)
                    Button("导出 Markdown") { exportData(asJSON: false) }
                        .buttonStyle(.bordered)
                        .disabled(store.bucketCounts.allDeals == 0)
                    Button(store.bucketCounts.expired > 0 ? "清空已过期 (\(store.bucketCounts.expired))" : "清空已过期") {
                        showClearExpiredConfirm = true
                    }
                    .buttonStyle(.bordered)
                    .monospacedDigit()
                    .disabled(store.bucketCounts.expired == 0)
                    Spacer()
                    Button("重置全部数据", role: .destructive) {
                        showResetConfirm = true
                    }
                    .buttonStyle(.bordered)
                    .disabled(!hasAnyLocalDataToReset)
                }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            refreshDBSize()
            webDAVURLInput = store.settings.webDAVBaseURL
            webDAVUserInput = store.settings.webDAVUsername
            webDAVPasswordInput = KeychainService.loadWebDAVPassword()
            webDAVPassphraseInput = KeychainService.loadWebDAVPassphrase()
            showBackupCloudKitSection = store.settings.cloudKitSyncEnabled
        }
        .onChange(of: store.syncHealth) { _, _ in
            refreshDBSize()
        }
        .onChange(of: store.bucketCounts) { _, _ in
            refreshDBSize()
        }
        .alert("确认清空所有已过期优惠？", isPresented: $showClearExpiredConfirm) {
            Button("清空已过期", role: .destructive) {
                store.clearExpiredDeals()
                scheduleDBSizeRefresh()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将删除所有已超过截止时间的优惠条目，并同步清理 iCloud 上的对应记录。")
        }
        .alert("确认重置全部本地数据？", isPresented: $showResetConfirm) {
            Button("全部清空", role: .destructive) {
                store.resetAllLocalData()
                scheduleDBSizeRefresh()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将删除本地保存的全部优惠归档、扫描记录、我的卡包、航司里程账户与流水，以及本机 Keychain 航司凭证，此操作不可撤销（不会影响你的原始短信）。")
        }
    }

    private func refreshDBSize() {
        dbFileSizeBytes = store.repository.fileSizeBytes
    }

    private func scheduleDBSizeRefresh() {
        Task {
            try? await Task.sleep(for: .milliseconds(350))
            refreshDBSize()
        }
    }

    private func saveAndTestWebDAV() {
        store.saveWebDAVConfig(
            baseURL: webDAVURLInput,
            username: webDAVUserInput,
            password: webDAVPasswordInput,
            passphrase: webDAVPassphraseInput
        )
        isTestingWebDAV = true
        webDAVTestMessage = nil
        let url = webDAVURLInput
        let user = webDAVUserInput
        let pwd = webDAVPasswordInput
        let pass = webDAVPassphraseInput
        Task {
            defer { isTestingWebDAV = false }
            do {
                let message = try await store.testWebDAVConnection(
                    baseURL: url,
                    username: user,
                    password: pwd,
                    passphrase: pass
                )
                webDAVTestSucceeded = true
                webDAVTestMessage = message
            } catch {
                webDAVTestSucceeded = false
                webDAVTestMessage = error.localizedDescription
            }
        }
    }

    private var webDAVStatusText: String {
        guard store.settings.webDAVSyncEnabled else { return "未开启" }
        switch store.webDAVSyncStatus {
        case .idle: return "就绪"
        case .syncing: return "同步中…"
        case .succeeded(let date): return "已同步 · \(date.formatted(date: .omitted, time: .shortened))"
        case .unavailable(let reason): return reason
        case .failed(let reason): return "失败：\(reason)"
        }
    }

    private var webDAVStatusColor: Color {
        guard store.settings.webDAVSyncEnabled else { return .secondary }
        switch store.webDAVSyncStatus {
        case .succeeded: return .green
        case .syncing, .idle: return .secondary
        case .unavailable, .failed: return .orange
        }
    }

    private var webDAVStatusDotColor: Color {
        guard store.settings.webDAVSyncEnabled else { return .secondary }
        switch store.webDAVSyncStatus {
        case .succeeded: return .green
        case .syncing: return .blue
        case .idle: return .secondary
        case .unavailable, .failed: return .orange
        }
    }

    private var cloudKitStatusText: String {
        guard store.settings.cloudKitSyncEnabled else { return "未开启" }
        switch store.cloudKitSyncStatus {
        case .idle:
            return "就绪"
        case .syncing:
            return "正在同步…"
        case .succeeded(let date):
            return "已同步 · \(date.formatted(date: .omitted, time: .shortened))"
        case .unavailable(let reason):
            return reason
        case .failed(let reason):
            return "同步失败：\(reason)"
        }
    }

    private var cloudKitStatusColor: Color {
        guard store.settings.cloudKitSyncEnabled else { return .secondary }
        switch store.cloudKitSyncStatus {
        case .succeeded: return .green
        case .syncing, .idle: return .secondary
        case .unavailable, .failed: return .orange
        }
    }

    private var cloudKitStatusDotColor: Color {
        guard store.settings.cloudKitSyncEnabled else { return .secondary }
        switch store.cloudKitSyncStatus {
        case .succeeded: return .green
        case .syncing: return .blue
        case .idle: return .secondary
        case .unavailable, .failed: return .orange
        }
    }

    private func exportData(asJSON: Bool) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = asJSON ? "RewardsFilter-Export.json" : "RewardsFilter-Export.md"
        panel.allowedContentTypes = [asJSON ? .json : .plainText]
        guard panel.runModal() == .OK, let url = panel.url else { return }

        Task {
            do {
                let allDeals = try await store.repository.loadAllDeals()
                if asJSON {
                    let data = try store.repository.exportDealsJSON(allDeals)
                    try data.write(to: url)
                } else {
                    let md = store.repository.exportDealsMarkdown(allDeals)
                    try md.write(to: url, atomically: true, encoding: .utf8)
                }
                store.showToast("已导出至 \(url.lastPathComponent)")
            } catch {
                store.showToast("导出失败：\(error.localizedDescription)", duration: 4.5)
            }
        }
    }
}

private struct WalletSettingsTab: View {
    @Bindable var store: DealStore

    @State private var issuerInput: String = ""
    @State private var last4Input: String = ""
    @State private var cardKind: CardKind = .credit
    @State private var networkInput: String = "银联"
    @State private var productNameInput: String = ""
    @State private var cardPendingDeletion: UserCard?

    private let networkOptions = ["银联", "Visa", "Mastercard", "美国运通", "JCB", "其他"]

    private var cleanLast4: String {
        last4Input.filter(\.isNumber)
    }

    private var hasLast4ValidationWarning: Bool {
        let trimmed = last4Input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        return cleanLast4.count != 4 || trimmed.count != cleanLast4.count
    }

    var body: some View {
        Form {
            Section("动账自动进度") {
                Picker(
                    "匹配入账策略",
                    selection: Binding(
                        get: { store.settings.transactionAutoProgressMode },
                        set: { store.setTransactionAutoProgressMode($0) }
                    )
                ) {
                    Text("默认待确认（推荐 · 人工审核后入账）").tag(AutoProgressMode.pendingConfirm)
                    Text("高置信度自动入账（同卡同渠道且无歧义时直接计入）").tag(AutoProgressMode.autoApply)
                }
                .pickerStyle(.radioGroup)

                Text("当短信缺少卡种、或同银行登记了多张卡而短信未携带尾号时，无论模式设置均自动降级为待确认。")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                HStack(spacing: 10) {
                    Button {
                        store.backfillTransactionsFromMessages(days: 30)
                    } label: {
                        Label("回扫近 30 天消费短信", systemImage: "clock.arrow.circlepath")
                    }
                    .disabled(store.isBackfillingTransactions || store.permissionStatus != .authorized)

                    Button {
                        store.reEvaluateRecentTransactions(days: 30)
                    } label: {
                        Label("重算近期动账匹配", systemImage: "arrow.trianglehead.2.clockwise")
                    }
                    .disabled(store.isBackfillingTransactions)

                    if store.isBackfillingTransactions {
                        ProgressView()
                            .controlSize(.small)
                    }
                }

                if let summary = store.lastTransactionBackfillSummary {
                    Text(summary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }

            Section("本地卡包（用于动账进度区分多卡与卡组织）") {
                Text("卡片信息与动账短信仅保存在本机 SQLite 中，永不发送至云端 AI，也永不同步至 iCloud。")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                if store.userCards.isEmpty {
                    Text("尚未登记卡片。添加常用卡尾号后，动账短信可精准匹配对应银行与卡组织活动。")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                } else {
                    ForEach(store.userCards) { card in
                        HStack(spacing: 10) {
                            IssuerBrandBadge(issuerName: card.issuerName, domain: .bank, size: 22)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(card.issuerName) · *\(card.cardLast4)\(card.productName.isEmpty ? "" : "（\(card.productName)）")")
                                    .font(.callout.weight(.medium))
                                    .monospacedDigit()
                                Text([card.cardKind.displayName, card.network].compactMap { $0 }.joined(separator: " · "))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button(role: .destructive) {
                                cardPendingDeletion = card
                            } label: {
                                Image(systemName: "trash")
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(.secondary)
                            .help("移除此卡片")
                            .accessibilityLabel("移除 \(card.issuerName) 尾号 \(card.cardLast4)")
                        }
                    }
                }
            }

            Section("添加新卡片") {
                HStack(spacing: 8) {
                    TextField("发卡银行（如 招商银行）", text: $issuerInput)
                    TextField("尾号 4 位", text: $last4Input)
                        .monospacedDigit()
                        .frame(width: 96)
                }

                if hasLast4ValidationWarning {
                    Label(
                        "请输入 4 位纯数字卡尾号（当前已输入 \(cleanLast4.count)/4 位数字）",
                        systemImage: "exclamationmark.circle"
                    )
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.orange)
                }

                HStack(spacing: 8) {
                    Picker("卡种", selection: $cardKind) {
                        Text("信用卡").tag(CardKind.credit)
                        Text("借记卡").tag(CardKind.debit)
                    }
                    .frame(width: 160)

                    Picker("卡组织", selection: $networkInput) {
                        ForEach(networkOptions, id: \.self) { net in
                            Text(net).tag(net)
                        }
                    }
                    .frame(width: 170)

                    TextField("备注（如 经典白）", text: $productNameInput)
                }

                HStack {
                    Spacer()
                    Button("添加卡片") {
                        let cleanIssuer = issuerInput.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !cleanIssuer.isEmpty, cleanLast4.count == 4, last4Input.trimmingCharacters(in: .whitespacesAndNewlines) == cleanLast4 else {
                            return
                        }
                        let card = UserCard(
                            issuerName: cleanIssuer,
                            cardLast4: cleanLast4,
                            cardKind: cardKind,
                            network: networkInput == "其他" ? nil : networkInput,
                            productName: productNameInput.trimmingCharacters(in: .whitespacesAndNewlines)
                        )
                        store.saveUserCard(card)
                        issuerInput = ""
                        last4Input = ""
                        productNameInput = ""
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(
                        issuerInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            || cleanLast4.count != 4
                            || last4Input.trimmingCharacters(in: .whitespacesAndNewlines) != cleanLast4
                    )
                }
            }
        }
        .formStyle(.grouped)
        .alert(
            "确认移除此卡片？",
            isPresented: Binding(
                get: { cardPendingDeletion != nil },
                set: { if !$0 { cardPendingDeletion = nil } }
            ),
            presenting: cardPendingDeletion
        ) { card in
            Button("移除卡片", role: .destructive) {
                store.deleteUserCard(card.id)
                cardPendingDeletion = nil
            }
            Button("取消", role: .cancel) {
                cardPendingDeletion = nil
            }
        } message: { card in
            Text("将从本地卡包移除「\(card.issuerName) · *\(card.cardLast4)」，后续动账短信将不再按此尾号自动匹配。")
        }
    }
}
