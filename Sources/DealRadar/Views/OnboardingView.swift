import SwiftUI

struct OnboardingView: View {
    @Bindable var store: DealStore
    @Environment(\.dismiss) private var dismiss

    @State private var step: Int = 0
    @State private var selectedEngine: AIEngineMode = .appleOnDevice
    @State private var apiKeyInput: String = ""
    @State private var loadedKeyProvider: CloudAPIProvider?
    @State private var testStatus: ConnectionTestStatus = .idle
    @State private var isDiscoveringOMLX: Bool = false

    private static let stepTitles = ["欢迎", "信息权限", "AI 引擎"]

    private enum ConnectionTestStatus: Equatable {
        case idle
        case testing
        case succeeded(String)
        case failed(String)

        var isTesting: Bool {
            if case .testing = self { return true }
            return false
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 6) {
                HStack(spacing: 8) {
                    ForEach(0..<3, id: \.self) { idx in
                        Capsule()
                            .fill(idx <= step ? Color.accentColor : Color.secondary.opacity(0.22))
                            .frame(height: 4)
                    }
                }
                HStack {
                    ForEach(0..<3, id: \.self) { idx in
                        Text("\(idx + 1). \(Self.stepTitles[idx])")
                            .font(.caption2.weight(idx == step ? .semibold : .regular))
                            .foregroundStyle(idx == step ? Color.accentColor : (idx < step ? .primary : .secondary))
                            .frame(maxWidth: .infinity, alignment: idx == 0 ? .leading : (idx == 2 ? .trailing : .center))
                    }
                }
            }
            .padding(.horizontal, 28)
            .padding(.top, 18)

            Group {
                switch step {
                case 0: welcomeStep
                case 1: permissionStep
                default: engineStep
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(28)

            Divider()

            GlassEffectContainer(spacing: 10) {
                HStack {
                    if step > 0 {
                        Button("上一步") {
                            withAnimation(.snappy) { step -= 1 }
                        }
                        .buttonStyle(.glass)
                        .keyboardShortcut(.cancelAction)
                    } else if store.settings.hasCompletedOnboarding {
                        Button("关闭") {
                            dismiss()
                        }
                        .buttonStyle(.glass)
                        .keyboardShortcut(.cancelAction)
                    }

                    Spacer()

                    if step == 0 {
                        Button("开始设置") {
                            withAnimation(.snappy) { step = 1 }
                        }
                        .buttonStyle(.glassProminent)
                        .keyboardShortcut(.defaultAction)
                    } else if step == 1 {
                        if store.permissionStatus == .authorized {
                            Button("下一步") {
                                withAnimation(.snappy) { step = 2 }
                            }
                            .buttonStyle(.glassProminent)
                            .keyboardShortcut(.defaultAction)
                        } else {
                            Button("暂不授权，先用粘贴录入") {
                                withAnimation(.snappy) { step = 2 }
                            }
                            .buttonStyle(.glassProminent)
                            .keyboardShortcut(.defaultAction)
                        }
                    } else {
                        Button("完成并进入") {
                            finishOnboarding()
                        }
                        .buttonStyle(.glassProminent)
                        .keyboardShortcut(.defaultAction)
                    }
                }
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 14)
        }
        .frame(minWidth: 600, idealWidth: 660, minHeight: 480, idealHeight: 540)
        .onAppear {
            store.refreshSystemStatus()
            selectedEngine = store.appleAIStatus.isAvailable ? .appleOnDevice : .cloudAPI
        }
        .onChange(of: step) { _, newStep in
            if newStep >= 2 && selectedEngine == .cloudAPI {
                loadAPIKeyIfNeeded(for: store.settings.cloudProvider)
            }
        }
        .onChange(of: selectedEngine) { _, newEngine in
            if step >= 2 && newEngine == .cloudAPI {
                loadAPIKeyIfNeeded(for: store.settings.cloudProvider)
            }
        }
    }

    private var welcomeStep: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 14) {
                Image(systemName: "tag.circle.fill")
                    .font(.system(size: 44))
                    .foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 4) {
                    Text("欢迎使用 Rewards Filter")
                        .font(.title2.weight(.bold))
                    Text("专注筛查银行、卡组织、各类支付平台及航司优惠活动，按机构自动归类。")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }

            VStack(alignment: .leading, spacing: 14) {
                featureRow(
                    icon: "message.badge.waveform",
                    title: "自动监听「信息」与微信会话",
                    detail: "覆盖 iMessage、iPhone 转发短信及已选微信群/订阅号，自动滤除验证码与垃圾推广。"
                )
                featureRow(
                    icon: "doc.on.clipboard",
                    title: "随时粘贴文字或海报截图",
                    detail: "微信群、小红书、浏览器看到的优惠，按 ⌘⇧V 或拖入即可自动结构化入库。"
                )
                featureRow(
                    icon: "apple.intelligence",
                    title: "隐私优先：本机 Apple AI 或本机 oMLX",
                    detail: "默认 100% 离线运行，也支持一键发现本机 oMLX 大模型或自定义 OpenAI 兼容 API。"
                )
            }
            .padding(.top, 6)

            Spacer()
        }
    }

    private var permissionStep: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("连接 macOS「信息」")
                .font(.title2.weight(.bold))
            Text("macOS 要求手动授予「完全磁盘访问权限（FDA）」才能只读访问「信息」数据库。本应用将全量扫描收到的信息以筛选优惠。")
                .font(.callout)
                .foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 10) {
                stepBadge(number: 1, text: "点击下方「打开隐私与安全性」，在新版 macOS 中请向下滚动手动点进「完全磁盘访问权限」。")
                stepBadge(number: 2, text: "在列表中打开 Rewards Filter 旁的开关（若未出现，点击左下角「+」添加 Rewards Filter.app）。")
                stepBadge(number: 3, text: "返回本窗口点击「重新检测」确认授权状态。")
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

            HStack(spacing: 10) {
                Button("打开隐私与安全性") {
                    MessagesReaderService.openFullDiskAccessSettings()
                }
                .buttonStyle(.borderedProminent)

                Button("重新检测") {
                    store.refreshSystemStatus()
                }
                .buttonStyle(.bordered)

                Spacer()

                Label(
                    store.permissionStatus == .authorized ? "已授权" : "未授权",
                    systemImage: store.permissionStatus == .authorized ? "checkmark.circle.fill" : "exclamationmark.circle"
                )
                .font(.callout.weight(.medium))
                .foregroundStyle(store.permissionStatus == .authorized ? .green : .orange)
            }

            Spacer()
        }
    }

    private var engineStep: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("确认 AI 识别引擎")
                    .font(.title2.weight(.bold))

                Picker("引擎", selection: $selectedEngine) {
                    Text("本机 Apple AI（免费 · 离线）").tag(AIEngineMode.appleOnDevice)
                    Text("本机 oMLX / 云端 API").tag(AIEngineMode.cloudAPI)
                }
                .pickerStyle(.segmented)
                .labelsHidden()

                if selectedEngine == .appleOnDevice {
                    HStack(spacing: 12) {
                        Image(systemName: store.appleAIStatus.isAvailable ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                            .font(.title2)
                            .foregroundStyle(store.appleAIStatus.isAvailable ? .green : .orange)
                        VStack(alignment: .leading, spacing: 4) {
                            switch store.appleAIStatus {
                            case .available(let modelName, let supportsVision, _):
                                Text("本机 Apple AI 已就绪（\(modelName)）")
                                    .font(.headline)
                                Text("100% 离线运行，数据永不离开你的 Mac\(supportsVision ? "，并原生支持海报读图" : "")。")
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                            case .unavailable(let reason):
                                Text("本机 Apple AI 暂不可用")
                                    .font(.headline)
                                Text(reason)
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                } else {
                    VStack(alignment: .leading, spacing: 10) {
                        if store.settings.isLocalOrLANEndpoint {
                            HStack(alignment: .top, spacing: 8) {
                                Image(systemName: "network.badge.shield.half.filled")
                                    .foregroundStyle(.green)
                                Text("局域网 / 本机接口：当前 Base URL 位于本机或内网，扫描内容与图文仅在局域网内流转，不会上传至公网第三方服务器。")
                                    .font(.caption)
                                    .foregroundStyle(.primary)
                            }
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.green.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))
                        } else {
                            HStack(alignment: .top, spacing: 8) {
                                Image(systemName: "exclamationmark.shield.fill")
                                    .foregroundStyle(.red)
                                Text("公网隐私提醒：启用公网云端 API 后，监控到的全部信息与粘贴图文将发往所配置的第三方服务器，可能包含个人隐私或验证码。如需数据不出内网，请改用本机 Apple AI 或局域网接口。")
                                    .font(.caption)
                                    .foregroundStyle(.primary)
                            }
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.red.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))
                        }

                        HStack(spacing: 8) {
                            Picker("服务商", selection: Binding(
                                get: { store.settings.cloudProvider },
                                set: { provider in
                                    let oldProvider = store.settings.cloudProvider
                                    if loadedKeyProvider == oldProvider || !apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                        try? KeychainService.saveAPIKey(apiKeyInput, for: oldProvider)
                                    }
                                    store.updateSettings {
                                        $0.cloudProvider = provider
                                        $0.cloudBaseURL = provider.defaultBaseURL
                                        $0.cloudModel = provider.defaultModel
                                    }
                                    loadAPIKeyIfNeeded(for: provider, force: true)
                                    testStatus = .idle
                                }
                            )) {
                                ForEach(CloudAPIProvider.allCases) { p in
                                    Text(p.displayName).tag(p)
                                }
                            }

                            Button {
                                discoverLocalOMLX()
                            } label: {
                                HStack(spacing: 4) {
                                    if isDiscoveringOMLX {
                                        ProgressView()
                                            .controlSize(.mini)
                                    } else {
                                        Image(systemName: "bolt.horizontal.circle")
                                    }
                                    Text(isDiscoveringOMLX ? "探测中…" : "发现本机 oMLX")
                                }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(isDiscoveringOMLX || testStatus.isTesting)
                            .help("自动探测本机 http://127.0.0.1:8000/v1 上运行的 oMLX 模型")
                        }

                        TextField("Base URL", text: Binding(
                            get: { store.settings.cloudBaseURL },
                            set: { val in store.updateSettings { $0.cloudBaseURL = val } }
                        ))
                        .textFieldStyle(.roundedBorder)

                        TextField("Model ID", text: Binding(
                            get: { store.settings.cloudModel },
                            set: { val in store.updateSettings { $0.cloudModel = val } }
                        ))
                        .textFieldStyle(.roundedBorder)

                        HStack {
                            SecureField(
                                store.settings.isLocalOrLANEndpoint ? "API Key（局域网接口可留空）" : "API Key",
                                text: $apiKeyInput
                            )
                            .textFieldStyle(.roundedBorder)
                            .onSubmit {
                                try? KeychainService.saveAPIKey(apiKeyInput, for: store.settings.cloudProvider)
                            }

                            Button {
                                runCloudConnectionTest()
                            } label: {
                                ZStack {
                                    Text("测试连接")
                                        .opacity(testStatus.isTesting ? 0 : 1)
                                    if testStatus.isTesting {
                                        ProgressView()
                                            .controlSize(.small)
                                    }
                                }
                            }
                            .buttonStyle(.bordered)
                            .disabled(testStatus.isTesting)
                        }

                        switch testStatus {
                        case .idle, .testing:
                            EmptyView()
                        case .succeeded(let message):
                            Label(message, systemImage: "checkmark.circle.fill")
                                .font(.caption)
                                .foregroundStyle(.green)
                                .lineLimit(2)
                        case .failed(let message):
                            Label(message, systemImage: "xmark.circle.fill")
                                .font(.caption)
                                .foregroundStyle(.red)
                                .lineLimit(2)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func discoverLocalOMLX() {
        isDiscoveringOMLX = true
        testStatus = .idle
        let defaultURL = "http://127.0.0.1:8000/v1"
        Task {
            defer { isDiscoveringOMLX = false }
            do {
                let models = try await store.fetchCloudModels(baseURL: defaultURL, apiKey: "")
                let oldProvider = store.settings.cloudProvider
                if oldProvider != .openAICompatible,
                   loadedKeyProvider == oldProvider || !apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    try? KeychainService.saveAPIKey(apiKeyInput, for: oldProvider)
                }
                store.updateSettings {
                    $0.cloudProvider = .openAICompatible
                    $0.cloudBaseURL = defaultURL
                    if let first = models.first {
                        $0.cloudModel = first
                    } else if oldProvider != .openAICompatible {
                        $0.cloudModel = ""
                    }
                }
                if oldProvider != .openAICompatible {
                    loadAPIKeyIfNeeded(for: .openAICompatible, force: true)
                }
                if let first = models.first {
                    testStatus = .succeeded("已连接本机 oMLX（发现 \(models.count) 个模型，已选 \(first)）")
                } else {
                    testStatus = .succeeded("已连接本机 oMLX，但当前未加载模型")
                }
            } catch {
                testStatus = .failed("未检测到本机 oMLX（\(defaultURL)），请确认服务已启动")
            }
        }
    }

    private func runCloudConnectionTest() {
        try? KeychainService.saveAPIKey(apiKeyInput, for: store.settings.cloudProvider)
        testStatus = .testing
        let cfg = store.settings
        let key = apiKeyInput
        Task {
            do {
                let message = try await store.testCloudConnection(settings: cfg, apiKey: key)
                testStatus = .succeeded(message)
            } catch {
                testStatus = .failed(error.localizedDescription)
            }
        }
    }

    private func featureRow(icon: String, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon)
                .font(.title3)
                .foregroundStyle(Color.accentColor)
                .frame(width: 26)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(detail).font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    private func stepBadge(number: Int, text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text("\(number)")
                .font(.caption.weight(.bold))
                .monospacedDigit()
                .foregroundStyle(.white)
                .frame(width: 20, height: 20)
                .background(Color.accentColor, in: Circle())
            Text(text)
                .font(.callout)
        }
    }

    private func loadAPIKeyIfNeeded(for provider: CloudAPIProvider, force: Bool = false) {
        guard force || loadedKeyProvider != provider else { return }
        loadedKeyProvider = nil
        apiKeyInput = ""
        Task {
            let loaded = await Task.detached(priority: .userInitiated) {
                KeychainService.loadAPIKey(for: provider)
            }.value
            guard store.settings.cloudProvider == provider else { return }
            if apiKeyInput.isEmpty {
                apiKeyInput = loaded
            }
            loadedKeyProvider = provider
        }
    }

    private func finishOnboarding() {
        if selectedEngine == .cloudAPI,
           loadedKeyProvider == store.settings.cloudProvider || !apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            try? KeychainService.saveAPIKey(apiKeyInput, for: store.settings.cloudProvider)
        }
        store.updateSettings {
            $0.aiEngineMode = selectedEngine
            if selectedEngine == .cloudAPI && !$0.isLocalOrLANEndpoint {
                $0.cloudPrivacyAcknowledged = true
            }
        }
        store.completeOnboarding()
        dismiss()
    }
}
