import SwiftUI

struct OnboardingView: View {
    @Bindable var store: DealStore
    @Environment(\.dismiss) private var dismiss

    @State private var step: Int = 0
    @State private var selectedEngine: AIEngineMode = .appleOnDevice
    @State private var apiKeyInput: String = ""
    @State private var testMessage: String?
    @State private var isTesting = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                ForEach(0..<3, id: \.self) { idx in
                    Capsule()
                        .fill(idx <= step ? Color.accentColor : Color.secondary.opacity(0.22))
                        .frame(height: 4)
                }
            }
            .padding(.horizontal, 28)
            .padding(.top, 20)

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

            HStack {
                if step > 0 {
                    Button("上一步") {
                        withAnimation(.snappy) { step -= 1 }
                    }
                    .buttonStyle(.glass)
                }

                Spacer()

                if step == 0 {
                    Button("开始设置") {
                        withAnimation(.snappy) { step = 1 }
                    }
                    .buttonStyle(.glassProminent)
                } else if step == 1 {
                    if store.permissionStatus == .authorized {
                        Button("下一步") {
                            withAnimation(.snappy) { step = 2 }
                        }
                        .buttonStyle(.glassProminent)
                    } else {
                        Button("暂不授权，先用粘贴录入") {
                            withAnimation(.snappy) { step = 2 }
                        }
                        .buttonStyle(.glassProminent)
                    }
                } else {
                    Button("完成并进入") {
                        finishOnboarding()
                    }
                    .buttonStyle(.glassProminent)
                }
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 14)
        }
        .frame(width: 640, height: 470)
        .onAppear {
            store.refreshSystemStatus()
            selectedEngine = store.appleAIStatus.isAvailable ? .appleOnDevice : .cloudAPI
            apiKeyInput = KeychainService.loadAPIKey(for: store.settings.cloudProvider)
        }
    }

    private var welcomeStep: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 14) {
                Image(systemName: "tag.circle.fill")
                    .font(.system(size: 44))
                    .foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 4) {
                    Text("欢迎使用 DealRadar")
                        .font(.title2.weight(.bold))
                    Text("专注筛查银行、卡组织、各类支付平台及航司优惠活动，按机构自动归类。")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }

            VStack(alignment: .leading, spacing: 14) {
                featureRow(
                    icon: "message.badge.waveform",
                    title: "自动监听 macOS「信息」",
                    detail: "覆盖 iMessage 与 iPhone 转发短信，自动滤除验证码与垃圾推广。"
                )
                featureRow(
                    icon: "doc.on.clipboard",
                    title: "随时粘贴文字或海报截图",
                    detail: "微信群、小红书、浏览器看到的优惠，按 ⌘⇧V 或拖入即可自动结构化入库。"
                )
                featureRow(
                    icon: "apple.intelligence",
                    title: "默认使用本机 Apple AI",
                    detail: "开箱即用、100% 离线隐私不离机；也支持自由切换为你自配的云端 AI API。"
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
                stepBadge(number: 1, text: "点击下方「打开系统设置」跳转至「隐私与安全性 → 完全磁盘访问权限」。")
                stepBadge(number: 2, text: "点击列表下方的「+」或打开 DealRadar 旁的开关。")
                stepBadge(number: 3, text: "返回本窗口点击「重新检测」确认授权状态。")
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

            HStack(spacing: 10) {
                Button("打开系统设置") {
                    MessagesReaderService.openFullDiskAccessSettings()
                }
                .buttonStyle(.glassProminent)

                Button("重新检测") {
                    store.refreshSystemStatus()
                }
                .buttonStyle(.glass)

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
                    Text("本机 Apple AI（免费 · 离线 · 推荐）").tag(AIEngineMode.appleOnDevice)
                    Text("自定义云端 AI API").tag(AIEngineMode.cloudAPI)
                }
                .pickerStyle(.segmented)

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
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "exclamationmark.shield.fill")
                                .foregroundStyle(.red)
                            Text("隐私提醒：启用云端 API 后，监控到的全部信息与粘贴图文将发往所配置的第三方服务器，可能包含个人隐私或验证码，存在数据泄露风险。")
                                .font(.caption)
                                .foregroundStyle(.primary)
                        }
                        .padding(10)
                        .background(Color.red.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))

                        Picker("服务商", selection: Binding(
                            get: { store.settings.cloudProvider },
                            set: { provider in
                                try? KeychainService.saveAPIKey(apiKeyInput, for: store.settings.cloudProvider)
                                store.updateSettings {
                                    $0.cloudProvider = provider
                                    $0.cloudBaseURL = provider.defaultBaseURL
                                    $0.cloudModel = provider.defaultModel
                                }
                                apiKeyInput = KeychainService.loadAPIKey(for: provider)
                            }
                        )) {
                            ForEach(CloudAPIProvider.allCases) { p in
                                Text(p.displayName).tag(p)
                            }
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

                            Button(isTesting ? "测试中…" : "测试连接") {
                                try? KeychainService.saveAPIKey(apiKeyInput, for: store.settings.cloudProvider)
                                isTesting = true
                                testMessage = nil
                                let cfg = store.settings
                                let key = apiKeyInput
                                Task {
                                    do {
                                        testMessage = try await store.aiAnalyzer.testCloudConnection(settings: cfg, apiKey: key)
                                    } catch {
                                        testMessage = error.localizedDescription
                                    }
                                    isTesting = false
                                }
                            }
                            .buttonStyle(.glass)
                            .disabled(isTesting)
                        }

                        if let testMessage {
                            Text(testMessage)
                                .font(.caption)
                                .foregroundStyle(testMessage.contains("成功") ? .green : .red)
                                .lineLimit(2)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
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
                .foregroundStyle(.white)
                .frame(width: 20, height: 20)
                .background(Color.accentColor, in: Circle())
            Text(text)
                .font(.callout)
        }
    }

    private func finishOnboarding() {
        if selectedEngine == .cloudAPI {
            try? KeychainService.saveAPIKey(apiKeyInput, for: store.settings.cloudProvider)
        }
        store.updateSettings {
            $0.aiEngineMode = selectedEngine
            if selectedEngine == .cloudAPI {
                $0.cloudPrivacyAcknowledged = true
            }
        }
        store.completeOnboarding()
        dismiss()
    }
}
