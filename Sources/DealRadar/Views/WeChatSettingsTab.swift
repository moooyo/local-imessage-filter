import DealRadarCore
import SwiftUI

struct WeChatSettingsTab: View {
    @Bindable var store: DealStore

    @State private var draftConfig: WeChatSyncConfig = WeChatSyncConfig()
    @State private var showDBKey = false
    @State private var showImageKey = false
    @State private var searchQuery = ""
    @State private var pickerFilter: PickerFilter = .all
    @State private var connectionStatusText: String?
    @State private var connectionStatusIsError = false
    @State private var previewSession: WeChatSessionSummary?
    @State private var previewMessages: [WeChatDecodedMessage] = []
    @State private var previewError: String?
    @State private var isLoadingPreview = false
    @State private var showClearCacheConfirm = false

    private var hasUnsavedCredentialChanges: Bool {
        let accountChanged = !store.weChatConfig.accountID.isEmpty
            && draftConfig.accountID != store.weChatConfig.accountID
        return accountChanged
            || draftConfig.dbKeyHex != store.weChatConfig.dbKeyHex
            || draftConfig.imageV2Key != store.weChatConfig.imageV2Key
            || draftConfig.imageXorKeyHex != store.weChatConfig.imageXorKeyHex
    }

    private enum PickerFilter: String, CaseIterable, Identifiable {
        case all = "全部"
        case groups = "微信群"
        case subscriptions = "订阅号 / 服务号"
        case selected = "已勾选"

        var id: String { rawValue }
    }

    private var monitoredUsernames: Set<String> {
        Set(draftConfig.monitoredTargets.map(\.username))
    }

    private var filteredSessions: [WeChatSessionSummary] {
        let trimmed = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let base: [WeChatSessionSummary] = switch pickerFilter {
        case .all:
            store.weChatSessions.filter { $0.category == .group || $0.category == .subscription || monitoredUsernames.contains($0.username) }
        case .groups:
            store.weChatSessions.filter { $0.category == .group }
        case .subscriptions:
            store.weChatSessions.filter { $0.category == .subscription }
        case .selected:
            store.weChatSessions.filter { monitoredUsernames.contains($0.username) }
        }
        guard !trimmed.isEmpty else { return base }
        return base.filter { s in
            s.displayName.lowercased().contains(trimmed)
                || s.remark.lowercased().contains(trimmed)
                || s.nickName.lowercased().contains(trimmed)
                || s.alias.lowercased().contains(trimmed)
                || s.lastSummary.lowercased().contains(trimmed)
                || s.username.lowercased().contains(trimmed)
        }
    }

    private var cleanedDBKeyHex: String {
        draftConfig.dbKeyHex.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var dbKeyValidationHint: String? {
        guard !cleanedDBKeyHex.isEmpty, !draftConfig.hasValidDBKey else { return nil }
        let hasInvalidChars = !cleanedDBKeyHex.allSatisfy(\.isHexDigit)
        if hasInvalidChars {
            return "数据库密钥需为 64 位十六进制字符（0-9、a-f），当前 \(cleanedDBKeyHex.count)/64 位且包含非十六进制字符"
        }
        return "数据库密钥需为 64 位十六进制字符（当前 \(cleanedDBKeyHex.count)/64 位）"
    }

    var body: some View {
        Form {
            Section("微信监听状态") {
                Toggle("启用微信群 / 订阅号实时监听（含空档自动补拉）", isOn: Binding(
                    get: { draftConfig.monitoringEnabled },
                    set: { enabled in
                        draftConfig.monitoringEnabled = enabled
                        store.saveWeChatConfig(draftConfig, showSavedToast: false)
                    }
                ))
                .disabled(!draftConfig.hasValidDBKey || draftConfig.monitoredTargets.isEmpty)

                HStack(spacing: 10) {
                    let groupCount = draftConfig.monitoredTargets.filter { $0.category == .group }.count
                    let subCount = draftConfig.monitoredTargets.filter { $0.category == .subscription }.count
                    Text("已选 \(groupCount) 个群 · \(subCount) 个订阅号（勾选即自动保存）")
                        .font(.caption.weight(.medium))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    if let summary = store.lastWeChatSyncSummary {
                        Text("· \(summary)")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                    }
                    Spacer()
                    Button {
                        Task {
                            await store.pollWeChatIncremental(forceGapLookback: true, notifyUser: true)
                        }
                    } label: {
                        HStack(spacing: 4) {
                            if store.isWeChatPollingNow {
                                ProgressView().controlSize(.mini)
                            } else {
                                Image(systemName: "arrow.clockwise")
                            }
                            Text(store.isWeChatPollingNow ? "同步中…" : "立即同步")
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(store.isWeChatPollingNow || !store.weChatConfig.hasValidDBKey || store.weChatConfig.monitoredTargets.isEmpty)

                    Button("历史回放…") {
                        store.showRescanSheet = true
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                Text("支持检测微信退出重登后的离线补拉与本应用重启空档：每次恢复会自动对已选会话做 72 小时安全回看，并通过确定性消息 ID 与跨源判重避免与短信/手动录入重复。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("账号与解密密钥（本机 Keychain + iCloud 端到端加密同步）") {
                HStack {
                    if store.weChatAccountCandidates.isEmpty {
                        Text("未检测到微信 4.x 目录")
                            .font(.callout)
                            .foregroundStyle(.orange)
                    } else {
                        Picker("微信账号", selection: Binding(
                            get: { draftConfig.accountID },
                            set: { newAcc in draftConfig.applyCredentialsForAccount(newAcc) }
                        )) {
                            ForEach(store.weChatAccountCandidates) { acc in
                                Text("\(acc.baseWxid)\(acc.isMostRecent ? "（最近活跃）" : "")")
                                    .tag(acc.id)
                            }
                        }
                    }
                    Spacer()
                    Button("重新检测") {
                        store.refreshWeChatAccounts()
                        if draftConfig.accountID.isEmpty, let first = store.weChatAccountCandidates.first {
                            draftConfig.accountID = first.id
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                LabeledContent("数据库密钥 (64位Hex)") {
                    HStack(spacing: 6) {
                        Group {
                            if showDBKey {
                                TextField("64 位十六进制 raw_key", text: $draftConfig.dbKeyHex)
                            } else {
                                SecureField("64 位十六进制 raw_key", text: $draftConfig.dbKeyHex)
                            }
                        }
                        .textFieldStyle(.roundedBorder)
                        .font(.system(.caption, design: .monospaced))
                        Button {
                            showDBKey.toggle()
                        } label: {
                            Image(systemName: showDBKey ? "eye.slash" : "eye")
                        }
                        .buttonStyle(.borderless)
                        .help(showDBKey ? "隐藏数据库密钥" : "显示数据库密钥")
                        .accessibilityLabel(showDBKey ? "隐藏数据库密钥" : "显示数据库密钥")
                    }
                }

                if let hint = dbKeyValidationHint {
                    Label(hint, systemImage: "exclamationmark.circle")
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.orange)
                }

                LabeledContent("图片 V2 密钥 (可选)") {
                    HStack(spacing: 6) {
                        Group {
                            if showImageKey {
                                TextField("16字符或32位Hex（留空自动推算）", text: $draftConfig.imageV2Key)
                            } else {
                                SecureField("16字符或32位Hex（留空自动推算）", text: $draftConfig.imageV2Key)
                            }
                        }
                        .textFieldStyle(.roundedBorder)
                        .font(.system(.caption, design: .monospaced))
                        Button {
                            showImageKey.toggle()
                        } label: {
                            Image(systemName: showImageKey ? "eye.slash" : "eye")
                        }
                        .buttonStyle(.borderless)
                        .help(showImageKey ? "隐藏图片 V2 密钥" : "显示图片 V2 密钥")
                        .accessibilityLabel(showImageKey ? "隐藏图片 V2 密钥" : "显示图片 V2 密钥")
                    }
                }

                LabeledContent("图片 XOR 密钥 (可选)") {
                    TextField("2位Hex，如 5a（留空自动识别）", text: $draftConfig.imageXorKeyHex)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(.caption, design: .monospaced))
                        .frame(maxWidth: 220)
                }

                HStack(spacing: 8) {
                    Button {
                        Task { await runConnectionTest() }
                    } label: {
                        HStack(spacing: 5) {
                            if store.isLoadingWeChatSessions {
                                ProgressView().controlSize(.mini)
                            } else {
                                Image(systemName: "checkmark.shield")
                            }
                            Text(store.isLoadingWeChatSessions ? "解密测试中…" : "测试密钥并加载群/订阅号")
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(!draftConfig.hasValidDBKey || store.isLoadingWeChatSessions)

                    Button("保存并同步到 iCloud") {
                        store.saveWeChatConfig(draftConfig)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)

                    if hasUnsavedCredentialChanges {
                        Label("有未保存的密钥修改", systemImage: "exclamationmark.circle.fill")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.orange)
                    }

                    Spacer()

                    Button("清理密钥/图片缓存") {
                        showClearCacheConfirm = true
                    }
                    .buttonStyle(.borderless)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }

                if let status = connectionStatusText {
                    Text(status)
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(connectionStatusIsError ? .red : .green)
                }
            }

            Section("选择要监听的微信群与订阅号") {
                if store.weChatSessions.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        if !draftConfig.monitoredTargets.isEmpty {
                            Text("已从本地 / iCloud 恢复 \(draftConfig.monitoredTargets.count) 个已勾选监听会话：")
                                .font(.caption.weight(.medium))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                            FlowLayout(spacing: 6) {
                                ForEach(draftConfig.monitoredTargets) { target in
                                    HStack(spacing: 4) {
                                        Image(systemName: target.category.symbolName)
                                        Text(target.displayName)
                                        Button {
                                            draftConfig.monitoredTargets.removeAll { $0.username == target.username }
                                            store.saveWeChatConfig(draftConfig, showSavedToast: false)
                                        } label: {
                                            Image(systemName: "xmark.circle.fill")
                                                .foregroundStyle(.secondary)
                                        }
                                        .buttonStyle(.plain)
                                        .help("移除「\(target.displayName)」")
                                        .accessibilityLabel("移除监听会话 \(target.displayName)")
                                    }
                                    .font(.caption2)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(.quaternary.opacity(0.45), in: Capsule())
                                }
                            }
                        }
                        ContentUnavailableView(
                            "尚未加载微信会话列表",
                            systemImage: "ellipsis.message",
                            description: Text("填写 64 位数据库密钥并点击「测试密钥并加载群/订阅号」后，即可在此搜索并勾选微信群和订阅号。")
                        )
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                    }
                } else {
                    HStack(spacing: 8) {
                        Picker("", selection: $pickerFilter) {
                            ForEach(PickerFilter.allCases) { f in
                                let label = f == .selected && !draftConfig.monitoredTargets.isEmpty
                                    ? "已勾选 (\(draftConfig.monitoredTargets.count))"
                                    : f.rawValue
                                Text(label).tag(f)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .monospacedDigit()

                        HStack(spacing: 4) {
                            TextField("搜索群名 / 订阅号…", text: $searchQuery)
                                .textFieldStyle(.roundedBorder)
                            if !searchQuery.isEmpty {
                                Button {
                                    searchQuery = ""
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                                .help("清空搜索")
                                .accessibilityLabel("清空搜索")
                            }
                        }
                        .frame(width: 185)
                    }

                    if filteredSessions.isEmpty {
                        ContentUnavailableView {
                            Label("无匹配微信会话", systemImage: "magnifyingglass")
                        } description: {
                            Text("当前筛选或搜索条件下没有找到群或订阅号。")
                        } actions: {
                            Button("清除筛选") {
                                pickerFilter = .all
                                searchQuery = ""
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                        .frame(maxWidth: .infinity, minHeight: 160)
                    } else {
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 4) {
                                ForEach(filteredSessions.prefix(200)) { session in
                                    let isSelected = monitoredUsernames.contains(session.username)
                                    HStack(spacing: 8) {
                                        Toggle("", isOn: Binding(
                                            get: { isSelected },
                                            set: { checked in toggleTarget(session, checked: checked) }
                                        ))
                                        .labelsHidden()
                                        .toggleStyle(.checkbox)

                                        Button {
                                            toggleTarget(session, checked: !isSelected)
                                        } label: {
                                            HStack(spacing: 8) {
                                                Image(systemName: session.category.symbolName)
                                                    .foregroundStyle(session.category == .subscription ? .orange : .accentColor)
                                                    .frame(width: 16)

                                                VStack(alignment: .leading, spacing: 2) {
                                                    HStack(spacing: 6) {
                                                        Text(session.displayName)
                                                            .font(.callout.weight(.medium))
                                                            .lineLimit(1)
                                                        Text(session.category.displayName)
                                                            .font(.caption2)
                                                            .foregroundStyle(.secondary)
                                                            .padding(.horizontal, 5)
                                                            .padding(.vertical, 1)
                                                            .background(.quaternary.opacity(0.45), in: Capsule())
                                                    }
                                                    if !session.lastSummary.isEmpty {
                                                        Text(session.lastSummary)
                                                            .font(.caption2)
                                                            .foregroundStyle(.tertiary)
                                                            .lineLimit(1)
                                                    }
                                                }

                                                Spacer(minLength: 6)

                                                if let ts = session.lastActivityAt {
                                                    Text(ts, format: .relative(presentation: .named))
                                                        .font(.caption2)
                                                        .monospacedDigit()
                                                        .foregroundStyle(.tertiary)
                                                }
                                            }
                                            .contentShape(Rectangle())
                                        }
                                        .buttonStyle(.plain)

                                        Button("预览") {
                                            previewSession = session
                                            Task { await loadPreview(for: session) }
                                        }
                                        .buttonStyle(.borderless)
                                        .font(.caption2)
                                        .foregroundStyle(Color.accentColor)
                                        .help("预览该会话最近消息")
                                    }
                                    .padding(.vertical, 4)
                                    .padding(.horizontal, 4)
                                    .contentShape(Rectangle())
                                    .contextMenu {
                                        Button(
                                            isSelected ? "取消监听此会话" : "监听此会话",
                                            systemImage: isSelected ? "checkmark.circle.badge.xmark" : "checkmark.circle"
                                        ) {
                                            toggleTarget(session, checked: !isSelected)
                                        }
                                        Button("预览最近消息", systemImage: "eye") {
                                            previewSession = session
                                            Task { await loadPreview(for: session) }
                                        }
                                    }
                                }
                            }
                        }
                        .frame(minHeight: 160, maxHeight: 240)
                    }

                    Text("新勾选的群或订阅号默认从当前最新消息开始增量监听；如需扫描之前几天的消息，请点击上方「历史回放…」。")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            draftConfig = store.weChatConfig
            store.refreshWeChatAccounts()
            if draftConfig.accountID.isEmpty, let first = store.weChatAccountCandidates.first {
                draftConfig.accountID = first.id
            }
        }
        .onChange(of: store.weChatConfig) { _, updated in
            draftConfig = updated
        }
        .alert("确认清理微信本地缓存？", isPresented: $showClearCacheConfirm) {
            Button("清理缓存", role: .destructive) {
                store.clearWeChatLocalCache()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将清理已解密的微信图片临时缓存与本地会话缓存，不会删除已入库的优惠记录或你的数据库密钥。")
        }
        .sheet(item: $previewSession) { session in
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Image(systemName: session.category.symbolName)
                    Text("最近消息预览 · \(session.displayName)")
                        .font(.headline)
                        .lineLimit(1)
                    Spacer()
                    Button("关闭") { previewSession = nil }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .keyboardShortcut(.cancelAction)
                }
                Divider()
                if isLoadingPreview {
                    ProgressView("正在解密读取…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let previewError {
                    ContentUnavailableView(
                        "预览读取失败",
                        systemImage: "exclamationmark.triangle",
                        description: Text(previewError)
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if previewMessages.isEmpty {
                    ContentUnavailableView(
                        "暂无可解析消息",
                        systemImage: "text.bubble",
                        description: Text("该会话暂无可解析的文本、图片或卡片消息。")
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 10) {
                            ForEach(previewMessages) { msg in
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack {
                                        Text(msg.senderDisplayName)
                                            .font(.caption.weight(.semibold))
                                        Spacer()
                                        Text(msg.createTime.formatted(date: .abbreviated, time: .shortened))
                                            .font(.caption2)
                                            .monospacedDigit()
                                            .foregroundStyle(.tertiary)
                                    }
                                    Text(msg.formattedForAI)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .textSelection(.enabled)
                                }
                                .padding(10)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 8))
                            }
                        }
                    }
                }
            }
            .padding(16)
            .frame(minWidth: 440, idealWidth: 520, minHeight: 320, idealHeight: 420)
        }
    }

    private func toggleTarget(_ session: WeChatSessionSummary, checked: Bool) {
        if checked {
            if !draftConfig.monitoredTargets.contains(where: { $0.username == session.username }) {
                draftConfig.monitoredTargets.append(WeChatMonitoredTarget(
                    username: session.username,
                    displayName: session.displayName,
                    category: session.category
                ))
            }
        } else {
            draftConfig.monitoredTargets.removeAll { $0.username == session.username }
        }
        // Auto-save target selection immediately so closing Settings never drops checked groups/subscriptions!
        store.saveWeChatConfig(draftConfig, showSavedToast: false)
    }

    private func runConnectionTest() async {
        connectionStatusText = nil
        let result = await store.testWeChatConnectionAndLoadSessions(using: draftConfig)
        switch result {
        case .success(let summary):
            connectionStatusIsError = false
            connectionStatusText = "连接成功（账号 \(summary.accountID)）：已加载 \(summary.groupCount) 个微信群、\(summary.subscriptionCount) 个订阅号/服务号（\(summary.messageShardCount) 个消息分片）。"
            store.saveWeChatConfig(draftConfig, showSavedToast: false)
        case .failure(let error):
            connectionStatusIsError = true
            connectionStatusText = "连接失败：\(error.localizedDescription)"
        }
    }

    private func loadPreview(for session: WeChatSessionSummary) async {
        isLoadingPreview = true
        previewError = nil
        previewMessages = []
        defer { isLoadingPreview = false }
        let res = await store.previewWeChatMessages(for: session, config: draftConfig)
        switch res {
        case .success(let msgs): previewMessages = msgs
        case .failure(let err): previewError = err.localizedDescription
        }
    }
}
