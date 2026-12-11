import AppKit
import DealRadarCore
import DealRadarSync
import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @Bindable var store: DealStore

    var body: some View {
        TabView {
            SourcesSettingsTab(store: store)
                .tabItem {
                    Label("信息来源", systemImage: "message")
                }

            WeChatSettingsTab(store: store)
                .tabItem {
                    Label("微信监听", systemImage: "ellipsis.message")
                }

            AIEngineSettingsTab(store: store)
                .tabItem {
                    Label("AI 引擎", systemImage: "sparkles")
                }

            PreferencesSettingsTab(store: store)
                .tabItem {
                    Label("关注偏好", systemImage: "slider.horizontal.3")
                }

            WalletSettingsTab(store: store)
                .tabItem {
                    Label("我的卡包", systemImage: "creditcard")
                }

            NotificationsAndDataSettingsTab(store: store)
                .tabItem {
                    Label("通知与数据", systemImage: "bell.badge")
                }
        }
        .frame(width: 720, height: 580)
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
                        Button("打开系统设置") {
                            MessagesReaderService.openFullDiskAccessSettings()
                        }
                        .buttonStyle(.glass)
                        .controlSize(.small)
                        Button("重新检测") {
                            store.refreshSystemStatus()
                        }
                        .buttonStyle(.glass)
                        .controlSize(.small)
                    }
                }

                Text("将扫描「信息」App 中收到的全部信息，用于识别优惠活动；接收普通手机短信需在 iPhone 的「设置 → 信息 → 信息转发」中开启本台 Mac。")
                    .font(.caption)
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
        .padding()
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
    @State private var testStatusMessage: String?
    @State private var testSucceeded = false
    @State private var isTesting = false
    @State private var showCloudPrivacyAlert = false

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
                    if newValue == .cloudAPI && !store.settings.cloudPrivacyAcknowledged {
                        showCloudPrivacyAlert = true
                    } else {
                        store.updateSettings { $0.aiEngineMode = newValue }
                    }
                }

                if selectedMode == .appleOnDevice {
                    LabeledContent("本机模型状态") {
                        switch store.appleAIStatus {
                        case .available(let modelName, let supportsVision, let contextSize):
                            Text("已就绪 · \(modelName)\(supportsVision ? "（支持读图）" : "") · \(contextSize) 上下文")
                                .font(.caption)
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
                            if apiKeyInput != savedAPIKey {
                                try? KeychainService.saveAPIKey(apiKeyInput, for: oldProvider)
                            }
                            store.updateSettings {
                                $0.cloudProvider = provider
                                $0.cloudBaseURL = provider.defaultBaseURL
                                $0.cloudModel = provider.defaultModel
                            }
                            let loaded = KeychainService.loadAPIKey(for: provider)
                            apiKeyInput = loaded
                            savedAPIKey = loaded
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

                    TextField("Model ID", text: Binding(
                        get: { store.settings.cloudModel },
                        set: { value in store.updateSettings { $0.cloudModel = value } }
                    ))

                    HStack(spacing: 8) {
                        SecureField(
                            store.settings.isLocalOrLANEndpoint ? "API Key（局域网接口可留空）" : "API Key（安全存储于 macOS 钥匙串）",
                            text: $apiKeyInput
                        )
                        .onSubmit {
                            persistAPIKey(showFeedback: true)
                        }

                        Button("保存") {
                            persistAPIKey(showFeedback: true)
                        }
                        .buttonStyle(.glass)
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

                    HStack {
                        Button {
                            testConnection()
                        } label: {
                            if isTesting {
                                ProgressView().controlSize(.small)
                            } else {
                                Text("测试连接")
                            }
                        }
                        .buttonStyle(.glass)
                        .disabled(isTesting)

                        if let msg = testStatusMessage {
                            Text(msg)
                                .font(.caption)
                                .foregroundStyle(testSucceeded ? .green : .red)
                                .lineLimit(2)
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .padding()
        .onAppear {
            selectedMode = store.settings.aiEngineMode
            let loaded = KeychainService.loadAPIKey(for: store.settings.cloudProvider)
            apiKeyInput = loaded
            savedAPIKey = loaded
        }
        .onChange(of: store.settings.aiEngineMode) { _, newValue in
            if selectedMode != newValue {
                selectedMode = newValue
            }
        }
        .onDisappear {
            if apiKeyInput != savedAPIKey {
                persistAPIKey(showFeedback: false)
            }
        }
        .alert("确认启用云端 AI API？", isPresented: $showCloudPrivacyAlert) {
            Button("继续启用云端 API", role: .destructive) {
                store.updateSettings {
                    $0.cloudPrivacyAcknowledged = true
                    $0.aiEngineMode = .cloudAPI
                }
            }
            Button("取消", role: .cancel) {
                selectedMode = store.settings.aiEngineMode
            }
        } message: {
            Text("开启后，本应用扫描到的全部信息文本与图片将发送至你配置的第三方 AI 服务商，可能包含个人隐私与验证码。请确认你信任所配置的 API 服务商。")
        }
    }

    private func persistAPIKey(showFeedback: Bool) {
        do {
            try KeychainService.saveAPIKey(apiKeyInput, for: store.settings.cloudProvider)
            savedAPIKey = apiKeyInput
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
                let message = try await store.aiAnalyzer.testCloudConnection(settings: currentSettings, apiKey: key)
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

            Section("自然语言关注偏好") {
                TextEditor(text: Binding(
                    get: { store.settings.userPreferencePrompt },
                    set: { value in store.updateSettings { $0.userPreferencePrompt = value } }
                ))
                .frame(height: 80)
                Text("示例：重点关注招行/建行/云闪付立减和国航/东航里程加赠，忽略分期与贷款推广。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("不想看的关键字（逗号分隔）") {
                TextField("例如：贷款, 备用金, 医美, 刷单", text: $excludedInput)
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
        .padding()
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

    private var isSyncing: Bool {
        if case .syncing = store.cloudKitSyncStatus { return true }
        return false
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

            Section("iCloud 私有同步（Mac ↔ iPhone）") {
                Toggle("启用 CloudKit 私有库同步", isOn: Binding(
                    get: { store.settings.cloudKitSyncEnabled },
                    set: { enabled in store.setCloudKitSyncEnabled(enabled) }
                ))

                LabeledContent("同步状态") {
                    HStack(spacing: 8) {
                        Text(cloudKitStatusText)
                            .font(.caption)
                            .foregroundStyle(cloudKitStatusColor)
                            .lineLimit(2)
                            .multilineTextAlignment(.trailing)
                        if store.settings.cloudKitSyncEnabled {
                            Button(isSyncing ? "同步中…" : "立即同步") {
                                Task { await store.triggerCloudKitSyncNow() }
                            }
                            .buttonStyle(.glass)
                            .controlSize(.small)
                            .disabled(isSyncing)
                        }
                    }
                }

                LabeledContent("待同步本地变更") {
                    Text(store.syncHealth.totalDirtyCount == 0 ? "全部已同步" : "\(store.syncHealth.totalDirtyCount) 条待上传")
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(store.syncHealth.totalDirtyCount == 0 ? .secondary : Color.accentColor)
                }

                if store.syncHealth.activeOutboxCount > 0 {
                    LabeledContent("跨端队列") {
                        Text("\(store.syncHealth.pendingOutboxCount) 条待上传 · \(store.syncHealth.failedOutboxCount) 条失败")
                            .font(.caption)
                            .monospacedDigit()
                            .foregroundStyle(store.syncHealth.failedOutboxCount > 0 ? .orange : .secondary)
                    }
                }

                Text("数据仅同步至你本人 Apple ID 下的私有 iCloud 容器（\(CloudKitSyncCoordinator.defaultContainerIdentifier)），零自建服务器；在 iPhone 标为已使用后会自动取消 Mac 端提醒。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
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
                        .buttonStyle(.glass)
                        .controlSize(.small)
                    }
                }

                HStack(spacing: 10) {
                    Button("导出 JSON") { exportData(asJSON: true) }
                        .buttonStyle(.glass)
                    Button("导出 Markdown") { exportData(asJSON: false) }
                        .buttonStyle(.glass)
                    Button("清空已过期") { showClearExpiredConfirm = true }
                        .buttonStyle(.glass)
                    Spacer()
                    Button("重置全部数据", role: .destructive) {
                        showResetConfirm = true
                    }
                    .buttonStyle(.glass)
                }
            }
        }
        .formStyle(.grouped)
        .padding()
        .onAppear {
            refreshDBSize()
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

    private func exportData(asJSON: Bool) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = asJSON ? "DealRadar-Export.json" : "DealRadar-Export.md"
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

    private let networkOptions = ["银联", "Visa", "Mastercard", "美国运通", "JCB", "其他"]

    var body: some View {
        Form {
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
                                Text([card.cardKind.displayName, card.network].compactMap { $0 }.joined(separator: " · "))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button(role: .destructive) {
                                store.deleteUserCard(card.id)
                            } label: {
                                Image(systemName: "trash")
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(.secondary)
                            .help("移除此卡片")
                        }
                    }
                }
            }

            Section("添加新卡片") {
                HStack(spacing: 8) {
                    TextField("发卡银行（如 招商银行）", text: $issuerInput)
                    TextField("尾号 4 位", text: $last4Input)
                        .frame(width: 90)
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
                        let cleanLast4 = last4Input.filter(\.isNumber)
                        let cleanIssuer = issuerInput.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !cleanIssuer.isEmpty, cleanLast4.count == 4 else { return }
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
                    .buttonStyle(.glassProminent)
                    .disabled(issuerInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || last4Input.filter(\.isNumber).count != 4)
                }
            }
        }
        .formStyle(.grouped)
        .padding()
    }
}
