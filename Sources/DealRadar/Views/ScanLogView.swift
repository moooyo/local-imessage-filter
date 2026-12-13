import AppKit
import DealRadarCore
import SwiftUI

struct ScanLogListView: View {
    @Bindable var store: DealStore
    var failedOnly: Bool = false

    private var activeCounts: ScanLogChannelCounts {
        failedOnly ? store.failedScanLogChannelCounts : store.scanLogChannelCounts
    }

    private var displayedLogs: [ScanLogEntry] {
        failedOnly ? store.failedScanLogs : store.scanLogs
    }

    private var currentChannelTotalCount: Int {
        switch store.scanLogChannelFilter {
        case .all: activeCounts.all
        case .wechat: activeCounts.wechat
        case .messages: activeCounts.messages
        case .manual: activeCounts.manual
        }
    }

    private var hasActiveFilter: Bool {
        store.scanLogChannelFilter != .all
            || (!failedOnly && store.scanLogOutcomeFilter != nil)
            || store.scanLogSenderFilter != nil
            || !store.scanLogSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(spacing: 0) {
            WorkspaceBannerStack(store: store)

            VStack(spacing: 6) {
                Picker("渠道", selection: $store.scanLogChannelFilter) {
                    ForEach(ScanLogChannelFilter.allCases) { channel in
                        Text(channel.displayName).tag(channel)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)

                HStack(spacing: 8) {
                    if !failedOnly {
                        Menu {
                            Button("全部状态") { store.scanLogOutcomeFilter = nil }
                            Divider()
                            ForEach(ScanOutcome.allCases) { outcome in
                                Button {
                                    store.scanLogOutcomeFilter = outcome
                                } label: {
                                    if store.scanLogOutcomeFilter == outcome {
                                        Label(outcome.displayName, systemImage: "checkmark")
                                    } else {
                                        Text(outcome.displayName)
                                    }
                                }
                            }
                        } label: {
                            HStack(spacing: 3) {
                                Text(store.scanLogOutcomeFilter?.displayName ?? "全部状态")
                                Image(systemName: "chevron.down")
                                    .font(.system(size: 8, weight: .semibold))
                            }
                            .font(.caption)
                            .foregroundStyle(store.scanLogOutcomeFilter == nil ? .secondary : Color.accentColor)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(
                                (store.scanLogOutcomeFilter == nil ? Color.secondary : Color.accentColor).opacity(0.10),
                                in: Capsule()
                            )
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                    }

                    if !store.scanLogAvailableSenders.isEmpty {
                        Menu {
                            Button("全部来源") { store.scanLogSenderFilter = nil }
                            Divider()
                            ForEach(store.scanLogAvailableSenders, id: \.self) { sender in
                                Button {
                                    store.scanLogSenderFilter = sender
                                } label: {
                                    if store.scanLogSenderFilter == sender {
                                        Label(sender, systemImage: "checkmark")
                                    } else {
                                        Text(sender)
                                    }
                                }
                            }
                        } label: {
                            HStack(spacing: 3) {
                                Text(store.scanLogSenderFilter ?? "全部发件人")
                                    .lineLimit(1)
                                Image(systemName: "chevron.down")
                                    .font(.system(size: 8, weight: .semibold))
                            }
                            .font(.caption)
                            .foregroundStyle(store.scanLogSenderFilter == nil ? .secondary : Color.accentColor)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(
                                (store.scanLogSenderFilter == nil ? Color.secondary : Color.accentColor).opacity(0.10),
                                in: Capsule()
                            )
                            .frame(maxWidth: 145, alignment: .leading)
                        }
                        .menuStyle(.borderlessButton)
                    }

                    Spacer(minLength: 4)

                    Text(countCaption)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .monospacedDigit()
                        .lineLimit(1)
                        .fixedSize()
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            Divider()
                .opacity(0.5)

            Group {
                if displayedLogs.isEmpty {
                    if hasActiveFilter {
                        ContentUnavailableView {
                            Label("无匹配扫描记录", systemImage: "magnifyingglass")
                        } description: {
                            Text("当前筛选条件下没有记录，可切换渠道或清除筛选。")
                        } actions: {
                            Button("清除筛选") {
                                store.scanLogChannelFilter = .all
                                store.scanLogOutcomeFilter = nil
                                store.scanLogSenderFilter = nil
                                store.scanLogSearchQuery = ""
                            }
                            .buttonStyle(.bordered)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else if failedOnly {
                        ContentUnavailableView(
                            "没有识别失败的消息",
                            systemImage: "checkmark.shield",
                            description: Text("所有自动重试后仍失败的消息都会集中在这里，确保不会静默漏掉任何优惠。")
                        )
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        ContentUnavailableView(
                            "暂无扫描记录",
                            systemImage: "doc.text.magnifyingglass",
                            description: Text("AI 判定为非优惠或识别失败的消息会记录在这里，方便核对和一键捞回。")
                        )
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                } else {
                    List(selection: $store.selectedLogID) {
                        ForEach(displayedLogs) { entry in
                            ScanLogRow(entry: entry)
                                .tag(entry.id)
                                .contextMenu {
                                    Button("用当前引擎重新分析", systemImage: "sparkles") {
                                        Task {
                                            await store.reanalyzeLogEntry(entry, overrideMode: nil, userHint: nil)
                                        }
                                    }
                                    if entry.outcome != .archived {
                                        Button("手动捞回为优惠", systemImage: "tray.and.arrow.up") {
                                            store.recoverLogEntryAsDeal(entry)
                                        }
                                    }
                                    if entry.outcome == .failed {
                                        Button("标为已核对", systemImage: "checkmark.circle") {
                                            store.dismissFailedLog(entry)
                                        }
                                    }
                                    let textToCopy = entry.rawText.isEmpty ? entry.snippet : entry.rawText
                                    if !textToCopy.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                        Divider()
                                        Button("复制原始内容", systemImage: "doc.on.doc") {
                                            NSPasteboard.general.clearContents()
                                            NSPasteboard.general.setString(textToCopy, forType: .string)
                                            store.showToast("已复制扫描记录原文")
                                        }
                                    }
                                }
                        }
                    }
                    .listStyle(.inset)
                }
            }
        }
        .navigationTitle(failedOnly ? "识别失败" : "扫描记录")
        .searchable(text: $store.scanLogSearchQuery, placement: .toolbar, prompt: "搜索发件人、内容或判定说明")
        .onAppear {
            Task {
                await store.reloadScanLogsFromDisk()
                if failedOnly {
                    store.syncSelectionWithFilteredList()
                }
            }
        }
        .toolbar {
            if failedOnly {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        store.retryAllFailedLogs()
                    } label: {
                        Label("全部重试", systemImage: "arrow.clockwise")
                    }
                    .disabled(store.failedScanLogs.isEmpty || store.scanProgress != nil)
                    .help("用当前 AI 引擎重新扫描所有失败记录")
                }
            } else if store.failedScanLogsCount > 0 {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        store.retryAllFailedLogs()
                    } label: {
                        Label("重试失败项 (\(store.failedScanLogsCount))", systemImage: "arrow.clockwise")
                            .monospacedDigit()
                    }
                    .disabled(store.scanProgress != nil)
                    .help("用当前 AI 引擎重新扫描所有失败记录")
                }
            }
        }
    }

    private var countCaption: String {
        let shown = displayedLogs.count
        if store.scanLogOutcomeFilter == nil && store.scanLogSenderFilter == nil && store.scanLogSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if currentChannelTotalCount > shown {
                return "最近 \(shown) / \(currentChannelTotalCount) 条"
            }
            return "\(currentChannelTotalCount) 条"
        }
        return "\(shown) 条"
    }
}

private struct ScanLogRow: View {
    let entry: ScanLogEntry

    var body: some View {
        let channel = entry.sourceChannelKind
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
                Image(systemName: channel.symbolName)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(channel.tintColor)
                Text(entry.displaySenderLabel)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                outcomeBadge(entry.outcome)
            }
            Text(entry.snippet)
                .font(.callout)
                .lineLimit(2)
            if !entry.aiReason.isEmpty {
                Text(entry.aiReason)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            } else if let err = entry.errorMessage {
                Text(err)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .lineLimit(1)
            }
            HStack(spacing: 5) {
                Text(channel.shortLabel)
                Text("·")
                Text(entry.effectiveMessageDate, format: .dateTime.month().day().hour().minute())
                    .monospacedDigit()
                if let action = entry.stateAction {
                    Text("·")
                    Text(Self.stateActionShortLabel(action))
                        .foregroundStyle(.secondary)
                }
                if let tier = entry.routingTier {
                    Text(Self.routingTierShortLabel(tier))
                        .font(.system(size: 9, weight: .semibold, design: .monospaced))
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(Color.secondary.opacity(0.12), in: Capsule())
                }
                if !entry.validationTrace.isEmpty {
                    Text("\(entry.validationTrace.count)规则")
                        .font(.system(size: 9, weight: .medium))
                        .foregroundStyle(.orange)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(Color.orange.opacity(0.12), in: Capsule())
                }
            }
            .font(.caption2)
            .foregroundStyle(.tertiary)
        }
        .padding(.vertical, 4)
    }

    static func stateActionShortLabel(_ action: OfferDecisionActionKind) -> String {
        switch action {
        case .reject: "拦截"
        case .createNew: "新建"
        case .mergeInto: "合并"
        case .progressUpdate: "进度"
        case .completeAndReward: "达标发奖"
        }
    }

    static func routingTierShortLabel(_ tier: RoutingTier) -> String {
        switch tier {
        case .tier0Deterministic: "T0"
        case .tier1Edge: "T1"
        case .tier2Cloud: "T2"
        }
    }

    private func outcomeBadge(_ outcome: ScanOutcome) -> some View {
        let color: Color = switch outcome {
        case .archived: .green
        case .notDeal: .secondary
        case .failed: .red
        }
        return Text(outcome.displayName)
            .font(.caption2.weight(.medium))
            .foregroundStyle(color)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.14), in: Capsule())
            .fixedSize()
    }
}

struct ScanLogDetailView: View {
    @Bindable var store: DealStore
    let entry: ScanLogEntry

    @State private var isReanalyzing = false
    @State private var overrideMode: AIEngineMode?
    @State private var hintText = ""
    @State private var lightboxImagePath: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 6) {
                        FlowLayout(spacing: 6, lineSpacing: 4) {
                            SourceChannelPill(
                                channel: entry.sourceChannelKind,
                                sender: entry.displaySenderLabel
                            )
                            if !entry.providerName.isEmpty {
                                Text(entry.providerName)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 3)
                                    .background(Color.secondary.opacity(0.10), in: Capsule())
                            }
                            if let action = entry.stateAction {
                                Text("动作：\(ScanLogRow.stateActionShortLabel(action))")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(Color.accentColor)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 3)
                                    .background(Color.accentColor.opacity(0.10), in: Capsule())
                            }
                            if let tier = entry.routingTier {
                                Text("路由：\(ScanLogRow.routingTierShortLabel(tier))")
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 3)
                                    .background(Color.secondary.opacity(0.10), in: Capsule())
                            }
                        }
                        HStack(spacing: 10) {
                            if let msgDate = entry.messageDate {
                                Text("消息时间：\(msgDate.formatted(date: .abbreviated, time: .shortened))")
                                Text("·")
                                Text("扫描于 \(entry.timestamp.formatted(date: .abbreviated, time: .shortened))")
                            } else {
                                Text("扫描时间：\(entry.timestamp.formatted(date: .abbreviated, time: .shortened))")
                            }
                        }
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if let linkedID = entry.linkedDealID {
                        Button {
                            store.openDealByID(linkedID)
                        } label: {
                            Label("查看已收录优惠", systemImage: "arrow.up.right.square")
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                }

                if let err = entry.errorMessage, !err.isEmpty {
                    SystemStatusBanner(
                        tone: .error,
                        message: err,
                        primaryActionTitle: nil,
                        primaryAction: nil,
                        secondaryActionTitle: nil,
                        secondaryAction: nil,
                        onDismiss: nil
                    )
                }

                if !entry.aiReason.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("AI 判定说明")
                            .font(.headline)
                        Text(entry.aiReason)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }

                if !entry.validationTrace.isEmpty {
                    DisclosureGroup("校验审计轨迹（\(entry.validationTrace.count) 条规则介入）") {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(Array(entry.validationTrace.enumerated()), id: \.offset) { _, event in
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 6) {
                                        Text(Self.stageDisplayName(event.stage))
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(.primary)
                                        Text(event.ruleID)
                                            .font(.caption2.monospaced())
                                            .foregroundStyle(.secondary)
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 1)
                                            .background(Color.secondary.opacity(0.10), in: Capsule())
                                            .lineLimit(1)
                                        Spacer()
                                        Text(Self.actionDisplayName(event.action))
                                            .font(.caption2.weight(.semibold))
                                            .foregroundStyle(Self.actionTint(event.action))
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 1.5)
                                            .background(Self.actionTint(event.action).opacity(0.12), in: Capsule())
                                    }
                                    if !event.before.isEmpty || !event.after.isEmpty {
                                        Text("\(event.field): \(event.before) → \(event.after)")
                                            .font(.caption2.monospaced())
                                            .foregroundStyle(.secondary)
                                    }
                                    if !event.note.isEmpty {
                                        Text(event.note)
                                            .font(.caption2)
                                            .foregroundStyle(.tertiary)
                                    }
                                }
                                .padding(8)
                                .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            }
                        }
                        .padding(.top, 6)
                    }
                    .font(.subheadline.weight(.medium))
                }

                if !entry.imageFilePaths.isEmpty {
                    let validPaths = entry.imageFilePaths.filter { FileManager.default.fileExists(atPath: $0) }
                    if !validPaths.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("附带图片（\(validPaths.count)）")
                                .font(.headline)
                                .monospacedDigit()
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 10) {
                                    ForEach(validPaths, id: \.self) { path in
                                        if let nsImage = NSImage(contentsOfFile: path) {
                                            Button {
                                                lightboxImagePath = path
                                            } label: {
                                                Image(nsImage: nsImage)
                                                    .resizable()
                                                    .scaledToFill()
                                                    .frame(width: 112, height: 84)
                                                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                                    .overlay(
                                                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                                                            .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.75)
                                                    )
                                            }
                                            .buttonStyle(.plain)
                                            .help("点击查看大图")
                                            .accessibilityLabel("查看附带图片大图")
                                            .contextMenu {
                                                Button("放大查看", systemImage: "arrow.up.left.and.arrow.down.right") {
                                                    lightboxImagePath = path
                                                }
                                                Button("复制图片", systemImage: "doc.on.doc") {
                                                    NSPasteboard.general.clearContents()
                                                    NSPasteboard.general.writeObjects([nsImage])
                                                    store.showToast("已复制图片")
                                                }
                                                Button("在访达中显示", systemImage: "folder") {
                                                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("原始内容")
                        .font(.headline)
                    Text(entry.rawText.isEmpty ? "[纯图片消息]" : entry.rawText)
                        .font(.callout)
                        .textSelection(.enabled)
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
                }

                GroupBox("重新分析选项") {
                    VStack(alignment: .leading, spacing: 10) {
                        Picker("使用引擎", selection: $overrideMode) {
                            Text("当前默认（\(store.activeEngineLabel)）").tag(AIEngineMode?.none)
                            ForEach(AIEngineMode.allCases) { mode in
                                Text(mode.displayName).tag(AIEngineMode?.some(mode))
                            }
                        }
                        TextField("补充一句提示词（可选），例如：这是会员续费优惠", text: $hintText)
                            .textFieldStyle(.roundedBorder)
                        HStack {
                            Spacer()
                            if isReanalyzing {
                                ProgressView()
                                    .controlSize(.small)
                            }
                            Button("重新分析") {
                                runReanalyze()
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .disabled(isReanalyzing)
                        }
                    }
                    .padding(.top, 4)
                }
            }
            .padding(24)
            .frame(maxWidth: 740, alignment: .leading)
        }
        .sheet(isPresented: Binding(
            get: { lightboxImagePath != nil },
            set: { if !$0 { lightboxImagePath = nil } }
        )) {
            if let path = lightboxImagePath {
                ImageLightboxSheet(imagePath: path)
            }
        }
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                if isReanalyzing {
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityLabel("正在重新分析")
                }

                if entry.outcome == .failed {
                    Button("标为已核对") {
                        store.dismissFailedLog(entry)
                    }
                    .help("人工核对确认为非目标优惠后移出失败列表")
                }

                if entry.outcome != .archived {
                    Button("捞回为优惠") {
                        store.recoverLogEntryAsDeal(entry)
                    }
                    .help("将此条记录手动捞回为待核对优惠")
                }
            }
        }
    }

    private func runReanalyze() {
        isReanalyzing = true
        let mode = overrideMode
        let hint = hintText
        Task {
            await store.reanalyzeLogEntry(entry, overrideMode: mode, userHint: hint)
            isReanalyzing = false
        }
    }

    private static func stageDisplayName(_ stage: OfferValidationStage) -> String {
        switch stage {
        case .issuerAttribution: "阶段1 · 机构归属"
        case .safetyAndSemanticGate: "阶段2 · 安全与语义闸门"
        case .actionVerification: "阶段3 · 链接与券码核验"
        case .temporalGrounding: "阶段4 · 日期与截止锚定"
        case .offerKindAndCampaign: "阶段5 · 活动与阶梯规范化"
        case .stateTransitionGuard: "阶段6 · 状态机护栏"
        }
    }

    private static func actionDisplayName(_ action: RuleAuditEvent.Action) -> String {
        switch action {
        case .rejected: "已拦截"
        case .overrodeField: "已修正"
        case .backfilled: "已补全"
        case .droppedUnverified: "已移除未验证项"
        }
    }

    private static func actionTint(_ action: RuleAuditEvent.Action) -> Color {
        switch action {
        case .rejected: .red
        case .overrodeField: .orange
        case .backfilled: .green
        case .droppedUnverified: .secondary
        }
    }
}
