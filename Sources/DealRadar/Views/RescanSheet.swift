import SwiftUI

struct RescanSheet: View {
    @Bindable var store: DealStore
    @Environment(\.dismiss) private var dismiss

    @State private var selectedScope: RescanSourceScope = .messages
    @State private var selectedRange: RescanTimeRange = .last7Days
    @State private var customStartDate: Date = Calendar.current.date(byAdding: .day, value: -7, to: Date()) ?? Date()
    @State private var customEndDate: Date = Date()
    @State private var selectedMode: RescanMode = .includeNotDeals
    @State private var selectedWeChatLimit: WeChatReplayLimit = .latest1000
    @State private var estimatedCount: Int = 0

    private enum WeChatReplayLimit: String, CaseIterable, Identifiable {
        case latest200 = "最近 200 条"
        case latest1000 = "最近 1000 条"
        case unlimited = "时间段内全部"

        var id: String { rawValue }
        var maxMessages: Int? {
            switch self {
            case .latest200: 200
            case .latest1000: 1000
            case .unlimited: nil
            }
        }
    }

    private var isWeChatReady: Bool {
        store.weChatConfig.hasValidDBKey && !store.weChatConfig.monitoredTargets.isEmpty
    }

    private var canStartScan: Bool {
        guard store.permissionStatus == .authorized, store.scanProgress == nil else { return false }
        switch selectedScope {
        case .messages: return estimatedCount > 0
        case .wechat: return isWeChatReady
        case .both: return estimatedCount > 0 || isWeChatReady
        }
    }

    var body: some View {
        let now = Date()
        let safeStart = min(customStartDate, now)

        VStack(spacing: 0) {
            HStack {
                Text("重新扫描信息")
                    .font(.headline)
                Spacer()
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("关闭 (Esc)")
                .accessibilityLabel("关闭窗口")
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)

            Divider()

            Form {
                Section("信息来源") {
                    Picker("扫描渠道", selection: $selectedScope) {
                        ForEach(RescanSourceScope.allCases) { scope in
                            Text(scope.displayName).tag(scope)
                        }
                    }
                    .pickerStyle(.segmented)

                    LabeledContent("完全磁盘访问") {
                        HStack(spacing: 8) {
                            Text(store.permissionStatus == .authorized ? "已授权" : "未授权")
                                .foregroundStyle(store.permissionStatus == .authorized ? .green : .orange)
                            if store.permissionStatus != .authorized {
                                Button("打开系统设置") {
                                    MessagesReaderService.openFullDiskAccessSettings()
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)

                                Button("重新检测") {
                                    store.refreshSystemStatus()
                                    refreshEstimate()
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                        }
                    }

                    if selectedScope != .messages {
                        LabeledContent("微信监听配置") {
                            if isWeChatReady {
                                Text("已配置密钥 · \(store.weChatConfig.monitoredTargets.count) 个已选群/订阅号")
                                    .font(.caption)
                                    .monospacedDigit()
                                    .foregroundStyle(.green)
                            } else {
                                Text("请先在「设置 → 微信监听」填写密钥并勾选群/订阅号")
                                    .font(.caption)
                                    .foregroundStyle(.orange)
                            }
                        }

                        Picker("微信消息条数上限", selection: $selectedWeChatLimit) {
                            ForEach(WeChatReplayLimit.allCases) { opt in
                                Text(opt.rawValue).tag(opt)
                            }
                        }
                        .pickerStyle(.menu)
                        .monospacedDigit()
                    }
                }

                Section("时间范围") {
                    Picker("时间区间", selection: $selectedRange) {
                        ForEach(RescanTimeRange.allCases) { range in
                            Text(range.displayName).tag(range)
                        }
                    }
                    .pickerStyle(.menu)
                    .monospacedDigit()

                    if selectedRange == .custom {
                        DatePicker(
                            "开始时间",
                            selection: $customStartDate,
                            in: ...now,
                            displayedComponents: [.date, .hourAndMinute]
                        )
                        .monospacedDigit()
                        DatePicker(
                            "结束时间",
                            selection: $customEndDate,
                            in: safeStart...now,
                            displayedComponents: [.date, .hourAndMinute]
                        )
                        .monospacedDigit()
                    }
                }

                Section("扫描模式") {
                    Picker("范围", selection: $selectedMode) {
                        ForEach(RescanMode.allCases) { mode in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(mode.displayName)
                                Text(mode.subtitle)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .tag(mode)
                        }
                    }
                    .pickerStyle(.radioGroup)
                }

                Section {
                    VStack(alignment: .leading, spacing: 5) {
                        if store.permissionStatus != .authorized {
                            Text("授予「完全磁盘访问权限」后可统计并扫描历史信息与微信消息")
                                .font(.callout.weight(.medium))
                                .foregroundStyle(.secondary)
                        } else if selectedScope == .wechat {
                            Text(isWeChatReady
                                ? "将回放 \(store.weChatConfig.monitoredTargets.count) 个已选微信群 / 订阅号在所选时间内的消息（自动跨源去重）"
                                : "请先在「设置 → 微信监听」配置密钥并勾选监听会话")
                                .font(.callout.weight(.medium))
                                .monospacedDigit()
                                .foregroundStyle(isWeChatReady ? Color.primary : Color.orange)
                        } else {
                            Text("所选时间内约有 \(estimatedCount) 条收到的信息\(selectedScope == .both && isWeChatReady ? " + \(store.weChatConfig.monitoredTargets.count) 个微信会话" : "")")
                                .font(.callout.weight(.medium))
                                .monospacedDigit()
                            if estimatedCount > 0 {
                                Text(estimatedDurationText)
                                    .font(.caption)
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                            }
                        }
                        if store.scanProgress != nil {
                            Label("当前已有扫描任务正在运行，请等待完成或取消后再启动新的重扫。", systemImage: "hourglass")
                                .font(.caption)
                                .foregroundStyle(.orange)
                        }
                        if store.settings.aiEngineMode == .cloudAPI {
                            if store.settings.isLocalOrLANEndpoint {
                                Label(
                                    "当前使用 \(store.activeEngineLabel)（\(store.settings.clampedCloudBatchSize) 条/批 · \(store.settings.clampedCloudConcurrency) 路并发），数据不出本机/内网。",
                                    systemImage: "lock.shield.fill"
                                )
                                .font(.caption)
                                .monospacedDigit()
                                .foregroundStyle(.green)
                            } else {
                                Label(
                                    "当前使用云端 API（\(store.settings.cloudProvider.displayName) · \(store.settings.clampedCloudBatchSize) 条/批 · \(store.settings.clampedCloudConcurrency) 路并发），批量扫描将把消息发往第三方服务器并消耗额度。",
                                    systemImage: "cloud"
                                )
                                .font(.caption)
                                .monospacedDigit()
                                .foregroundStyle(.orange)
                            }
                        } else if store.settings.aiEngineMode == .appleOnDevice {
                            Label("当前使用本机 Apple AI，100% 离线处理，数据不离机。", systemImage: "lock.shield.fill")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .formStyle(.grouped)

            Divider()

            HStack {
                if store.scanProgress != nil {
                    Text("扫描进行中…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("取消") { dismiss() }
                    .buttonStyle(.bordered)
                    .keyboardShortcut(.cancelAction)
                Button("开始扫描") {
                    let (start, end) = resolvedDateRange
                    store.startCombinedRescan(
                        from: start,
                        to: end,
                        mode: selectedMode,
                        scope: selectedScope,
                        maxWeChatMessages: selectedWeChatLimit.maxMessages
                    )
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(!canStartScan)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
        .frame(minWidth: 480, idealWidth: 520, minHeight: 460, idealHeight: 540, maxHeight: 700)
        .onAppear {
            clampCustomDates()
            refreshEstimate()
        }
        .onChange(of: selectedRange) { refreshEstimate() }
        .onChange(of: customStartDate) {
            clampCustomDates()
            refreshEstimate()
        }
        .onChange(of: customEndDate) {
            clampCustomDates()
            refreshEstimate()
        }
    }

    private func clampCustomDates() {
        let now = Date()
        if customStartDate > now {
            customStartDate = now
        }
        let clampedEnd = max(customStartDate, min(customEndDate, now))
        if customEndDate != clampedEnd {
            customEndDate = clampedEnd
        }
    }

    private var estimatedDurationText: String {
        let secondsPerMsg: Double = switch store.settings.aiEngineMode {
        case .appleOnDevice:
            // Dense 6-item batch triage + 2-way concurrency (~0.25s/msg average).
            0.25
        case .applePCC:
            0.60
        case .cloudAPI:
            // Scaled by configured concurrency & batch size (~0.08s/msg at 16-20x LAN concurrency).
            max(0.05, 1.5 / Double(max(1, store.settings.clampedCloudConcurrency)))
        }
        let seconds = max(1, Int(Double(estimatedCount) * secondsPerMsg))
        let engineName = store.activeEngineLabel
        if seconds < 60 {
            return "\(engineName)预计耗时约 \(seconds) 秒，可随时暂停或后台继续使用。"
        }
        let minutes = Int(ceil(Double(seconds) / 60.0))
        return "\(engineName)预计耗时约 \(minutes) 分钟，支持随时暂停/取消，已扫记录会自动断点保存。"
    }

    private var resolvedDateRange: (Date, Date) {
        let now = Date()
        switch selectedRange {
        case .last24Hours:
            return (Calendar.current.date(byAdding: .hour, value: -24, to: now) ?? now, now)
        case .last7Days:
            return (Calendar.current.date(byAdding: .day, value: -7, to: now) ?? now, now)
        case .last30Days:
            return (Calendar.current.date(byAdding: .day, value: -30, to: now) ?? now, now)
        case .last90Days:
            return (Calendar.current.date(byAdding: .day, value: -90, to: now) ?? now, now)
        case .last1Year:
            return (Calendar.current.date(byAdding: .year, value: -1, to: now) ?? now, now)
        case .allTime:
            return (.distantPast, now)
        case .custom:
            let start = min(customStartDate, now)
            let end = max(start, min(customEndDate, now))
            return (start, end)
        }
    }

    private func refreshEstimate() {
        let (start, end) = resolvedDateRange
        estimatedCount = store.estimateMessageCount(from: start, to: end)
    }
}
