import DealRadarCore
import SwiftUI

/// macOS split-pane Settings sheet (~780×560) with 6 left-nav tabs backed by real `DealRadarCore` APIs.
public struct SettingsSplitView: View {
    @Bindable var store: SyntheticWorkspaceStore
    @Binding var activeTab: SettingsTab
    let onOpenOffer: (String) -> Void
    @Environment(\.dismiss) private var dismiss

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
    @State private var quietStartHour: Int = 23
    @State private var quietEndHour: Int = 8
    @State private var daytimeReminderHour: Int = 9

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

    public init(
        store: SyntheticWorkspaceStore,
        activeTab: Binding<SettingsTab>,
        onOpenOffer: @escaping (String) -> Void
    ) {
        self.store = store
        self._activeTab = activeTab
        self.onOpenOffer = onOpenOffer
    }

    public var body: some View {
        let flagCounts = store.flaggedErrorCounts()
        let trashCount = store.trashedOffers.count + store.trashedEntitlements.count

        VStack(spacing: 0) {
            HStack {
                Text("设置")
                    .font(.headline)
                Spacer()
                Button("完成") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(.bar)

            Divider()

            HStack(spacing: 0) {
                // Left navigation pane
                List(SettingsTab.allCases, selection: $activeTab) { tab in
                    HStack(spacing: 8) {
                        Image(systemName: tab.systemImage)
                            .frame(width: 18)
                            .foregroundStyle(activeTab == tab ? Color.accentColor : Color.secondary)
                        Text(tab.title)
                            .font(.subheadline)
                        Spacer()
                        if tab == .consumed && flagCounts.total > 0 {
                            Text("\(flagCounts.total)")
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1)
                                .background(Color.red.opacity(0.16), in: Capsule())
                                .foregroundStyle(.red)
                                .monospacedDigit()
                        } else if tab == .hiddenTrash && trashCount > 0 {
                            Text("\(trashCount)")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                    }
                    .tag(tab)
                }
                .listStyle(.sidebar)
                .frame(width: 196)

                Divider()

                // Right detail pane
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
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
                    .padding(18)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(width: 780, height: 560)
        .onAppear {
            quietStartHour = store.userProfile.quietStartHour
            quietEndHour = store.userProfile.quietEndHour
            daytimeReminderHour = store.userProfile.daytimeReminderHour
        }
        .confirmationDialog(
            "确定要清空回收站吗？",
            isPresented: $confirmEmptyTrash,
            titleVisibility: .visible
        ) {
            Button("清空全部（不可恢复）", role: .destructive) {
                try? store.emptyTrash()
                selectedTrashOfferIds.removeAll()
                selectedTrashEntitlementIds.removeAll()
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
                    switch item.kind {
                    case .offer:
                        try? store.purgeOffer(id: item.id)
                        selectedTrashOfferIds.remove(item.id)
                    case .entitlement:
                        try? store.purgeEntitlement(id: item.id)
                        selectedTrashEntitlementIds.remove(item.id)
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

    // MARK: - Tab 1: Operations & Health

    private var operationsPane: some View {
        let stats = store.sourceHealthStats
        let flags = store.flaggedErrorCounts()
        return VStack(alignment: .leading, spacing: 14) {
            Text("Mac 运行与状态")
                .font(.title3.weight(.semibold))

            QuietCard {
                LabeledContent("短信权限") {
                    SemanticTag("已授权（合成预览）", tone: .positive)
                }
                LabeledContent("本机识别管线") {
                    SemanticTag(
                        store.isRecognitionPaused ? "已暂停" : "就绪 · oMLX",
                        tone: store.isRecognitionPaused ? .warning : .positive
                    )
                }
                LabeledContent("已采集来源总数", value: "\(stats.totalCount) 条")
                    .monospacedDigit()
                LabeledContent("Discover 队列", value: "完成 \(stats.discoverDone) · 待处理 \(stats.discoverPending) · 失败 \(stats.discoverFailed)")
                    .monospacedDigit()
                LabeledContent("Fact 回执队列", value: "完成 \(stats.factDone) · 待处理 \(stats.factPending) · 失败 \(stats.factFailed)")
                    .monospacedDigit()
                LabeledContent("待重试附件 (.icloud)", value: "\(stats.pendingAttachmentRetryCount) 条")
                    .monospacedDigit()
                LabeledContent("资料库位置", value: "仅本机 SQLite（单 Mac 离线）")
            }

            QuietCard {
                Text("快捷操作")
                    .font(.subheadline.weight(.semibold))
                HStack(spacing: 10) {
                    Button(store.isRecognitionPaused ? "继续本机识别" : "暂停本机识别") {
                        store.toggleRecognitionPaused()
                    }
                    .buttonStyle(.borderedProminent)

                    Button("重试失败项目（\(stats.failedCount)）") {
                        store.retryFailedSources()
                    }
                    .buttonStyle(.bordered)
                    .disabled(stats.failedCount == 0)

                    Button("查看已消费信息（错例 \(flags.total)）") {
                        activeTab = .consumed
                    }
                    .buttonStyle(.bordered)
                }
            }
        }
    }

    // MARK: - Tab 2: Consumed Messages (Strictly Separated SMS vs WeChat)

    private var consumedMessagesPane: some View {
        let counts = store.consumedChannelCounts()
        let flagCounts = store.flaggedErrorCounts()
        let channelFlagCount = store.consumedChannel == .sms ? flagCounts.sms : flagCounts.wechat
        let items = store.consumedSources()

        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("已消费信息 · 错例标记")
                        .font(.title3.weight(.semibold))
                    Text("已标错例 \(flagCounts.total) 条（短信 \(flagCounts.sms) · 微信 \(flagCounts.wechat)）")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                Spacer()
                Button {
                    jsonlExportScope = nil
                    showJSONLPreview.toggle()
                } label: {
                    Label("导出错例 JSONL", systemImage: "square.and.arrow.up")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(flagCounts.total == 0)
            }

            // Strictly separated SMS vs WeChat tabs
            Picker("消息渠道", selection: $store.consumedChannel) {
                Text("短信 · \(counts.sms)").tag(ConsumedSourceChannel.sms)
                Text("微信 · \(counts.wechat)").tag(ConsumedSourceChannel.wechat)
            }
            .labelsHidden()
            .pickerStyle(.segmented)

            Text(
                store.consumedChannel == .sms
                    ? "来源：macOS 信息（SMS / iMessage）· 本地只读采集"
                    : "来源：wx-db API（已选微信群聊 / 公众号）· 与短信严格分栏"
            )
            .font(.caption)
            .foregroundStyle(.secondary)

            // Outcome & flagged filters
            HStack(spacing: 6) {
                consumedFilterChip("全部", isSelected: store.consumedOutcomeFilter == nil && !store.consumedFlaggedOnly) {
                    store.consumedOutcomeFilter = nil
                    store.consumedFlaggedOnly = false
                }
                consumedFilterChip("已入库", isSelected: store.consumedOutcomeFilter == .ingested && !store.consumedFlaggedOnly) {
                    store.consumedOutcomeFilter = .ingested
                    store.consumedFlaggedOnly = false
                }
                consumedFilterChip("已过滤忽略", isSelected: store.consumedOutcomeFilter == .filteredOut && !store.consumedFlaggedOnly) {
                    store.consumedOutcomeFilter = .filteredOut
                    store.consumedFlaggedOnly = false
                }
                consumedFilterChip("识别失败", isSelected: store.consumedOutcomeFilter == .failed && !store.consumedFlaggedOnly) {
                    store.consumedOutcomeFilter = .failed
                    store.consumedFlaggedOnly = false
                }
                consumedFilterChip("已标错例 (\(channelFlagCount))", isSelected: store.consumedFlaggedOnly) {
                    store.consumedOutcomeFilter = nil
                    store.consumedFlaggedOnly.toggle()
                }
            }

            // Export JSONL preview panel
            if showJSONLPreview {
                jsonlPreviewCard
            }

            if items.isEmpty {
                ContentUnavailableView(
                    "当前筛选下没有消息",
                    systemImage: "tray",
                    description: Text("请切换「短信 / 微信」渠道标签或调整结果筛选。")
                )
                .frame(minHeight: 160)
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(items.enumerated()), id: \.element.source.id) { index, summary in
                        consumedMessageCard(summary)
                        if index < items.count - 1 && !summary.source.errorFlag {
                            Divider()
                        }
                    }
                }
            }
        }
    }

    private func consumedFilterChip(_ label: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(label, action: action)
            .buttonStyle(.bordered)
            .controlSize(.small)
            .tint(isSelected ? .accentColor : .secondary)
    }

    private var jsonlPreviewCard: some View {
        let payload = store.exportFlaggedErrorCasesJSONL(channel: jsonlExportScope)
        return QuietCard {
            HStack {
                Text("错例 JSONL 预览（离线 Prompt / 管线调优）")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Picker("范围", selection: $jsonlExportScope) {
                    Text("全部渠道").tag(ConsumedSourceChannel?.none)
                    Text("仅短信").tag(ConsumedSourceChannel?.some(.sms))
                    Text("仅微信").tag(ConsumedSourceChannel?.some(.wechat))
                }
                .labelsHidden()
                .frame(width: 110)

                Button {
                    copyTextToPasteboard(payload)
                } label: {
                    Label("复制 JSONL", systemImage: "doc.on.doc")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(payload.isEmpty)

                Button("收起") { showJSONLPreview = false }
                    .buttonStyle(.borderless)
                    .font(.caption)
            }

            ScrollView(.horizontal) {
                Text(payload.isEmpty ? "当前范围内暂无已标记错例。" : payload)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .padding(8)
            }
            .frame(maxHeight: 130)
            .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
        }
    }

    private func consumedMessageCard(_ summary: ConsumedSourceSummary) -> some View {
        let src = summary.source
        let outcome = sourceOutcomeDisplay(summary.outcome)
        let isEditing = editingErrorSourceId == src.id

        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(src.senderId ?? src.streamKey)
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text(String(src.receivedAt.prefix(16)).replacingOccurrences(of: "T", with: " "))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }

            HStack(spacing: 6) {
                SemanticTag(outcome.label, tone: outcome.tone)
                if src.errorFlag, let cat = src.errorCategory {
                    SemanticTag("错例 · \(sourceErrorCategoryDisplay(cat))", systemImage: "flag.fill", tone: .destructive)
                }
                if !summary.linkedOfferIds.isEmpty {
                    SemanticTag("关联 \(summary.linkedOfferIds.count) 条活动", tone: .accent)
                }
            }

            if let fail = src.failureReason, !fail.isEmpty {
                Text("失败原因：\(fail)")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }

            if let note = src.errorNote, !note.isEmpty {
                Text("错例备注：\(note)")
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            DisclosureGroup("查看原始消息") {
                Text(src.rawText)
                    .font(.footnote)
                    .foregroundStyle(.primary)
                    .textSelection(.enabled)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            .font(.caption.weight(.medium))

            HStack {
                if let firstOfferId = summary.linkedOfferIds.first {
                    Button("打开关联活动 →") {
                        dismiss()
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
                .tint(src.errorFlag ? .red : .secondary)
            }

            if isEditing {
                VStack(alignment: .leading, spacing: 8) {
                    Picker("错误类型", selection: $draftErrorCategory) {
                        ForEach(SourceErrorCategory.allCases, id: \.self) { cat in
                            Text(sourceErrorCategoryDisplay(cat)).tag(cat)
                        }
                    }
                    TextField("备注 / 预期结果（用于后续优化 Prompt）", text: $draftErrorNote)
                        .textFieldStyle(.roundedBorder)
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
                .padding(10)
                .background(Color.secondary.opacity(0.065), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
        }
        .padding(.vertical, 12)
        .padding(.horizontal, src.errorFlag ? 10 : 2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            src.errorFlag ? Color.red.opacity(0.05) : Color.clear,
            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
        )
        .padding(.vertical, src.errorFlag ? 3 : 0)
    }

    // MARK: - Tab 3: Data Sources & Local Models

    private var sourcesPane: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("数据源与本机模型")
                .font(.title3.weight(.semibold))

            QuietCard {
                LabeledContent("信息（SMS / iMessage）") {
                    SemanticTag("全量覆盖 · 已授权", tone: .positive)
                }
                Text("通过 macOS 本地只读访问信息数据库，支持彩信海报附件 .icloud 延迟重试（最多 2 次）。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            QuietCard {
                LabeledContent("wx-db（微信数据源）") {
                    SemanticTag("API 拉取 · 已接入", tone: .accent)
                }
                Text("通过 wx-db 本地 API 按群聊 / 公众号白名单拉取，不直接接触微信进程或数据库。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            QuietCard {
                LabeledContent("oMLX 本机混合推理") {
                    SemanticTag("常驻本地 · 就绪", tone: .positive)
                }
                Text("常驻模型：d3-flash-oQ4e（Decision API，5.31 GB，Apache-2.0）+ Qwen3.5-4B-8bit（Vision / Discover，4.93 GB）。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("外部 OpenAI 兼容快速 API 仅可选用于一次性初次全量历史回扫，日常实时识别完全在本机运行。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - Tab 4: Notifications & Quiet Hours

    private var notificationsPane: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("提醒与免打扰")
                .font(.title3.weight(.semibold))

            QuietCard {
                LabeledContent("通知渠道", value: "Mac 本地系统通知（仅定时提醒）")
                HStack {
                    Stepper("免打扰开始：\(quietStartHour):00", value: $quietStartHour, in: 0...23)
                    Spacer()
                    Stepper("免打扰结束：\(quietEndHour):00", value: $quietEndHour, in: 0...23)
                }
                .monospacedDigit()
                Stepper("纯日期白天提醒时刻：\(daytimeReminderHour):00", value: $daytimeReminderHour, in: 6...21)
                    .monospacedDigit()

                HStack {
                    Spacer()
                    Button("保存提醒设置") {
                        store.updateNotificationSettings(
                            quietStartHour: quietStartHour,
                            quietEndHour: quietEndHour,
                            daytimeReminderHour: daytimeReminderHour
                        )
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
            }

            QuietCard {
                Text("规则摘要")
                    .font(.subheadline.weight(.semibold))
                Text("• 卡包权益到期与已核验航司事件：提前 7 天与 1 天自动提醒（航司同日定级里程与航段合并提醒，可兑换里程到期独立安排）。\n• 跟踪活动默认关闭提醒；开启后截止前 1 天 / 1 小时提醒，定时抢购开抢前 10 分钟提醒，仅定时抢购支持「必抢」穿透免打扰。\n• 个人定时提醒与官方规则独立叠加，纯日期不安排小时提醒。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - Tab 5: Wallet & F5 Local Export

    private var walletExportPane: some View {
        let exportedText = exportFormat == .markdown ? store.exportLibraryMarkdown() : store.exportLibraryJSON()
        return VStack(alignment: .leading, spacing: 14) {
            Text("卡包资料与本地导出（F5）")
                .font(.title3.weight(.semibold))

            QuietCard {
                Toggle(
                    "初始持卡录入已完成（用于判断「不适用」与「待定」）",
                    isOn: Binding(
                        get: { store.userProfile.catalogInitialized },
                        set: { store.setCatalogInitialized($0) }
                    )
                )
                .font(.subheadline)

                Text("已录入 \(store.holdings.count) 张卡片与账户；无权益卡片同样参与资格判断。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            QuietCard {
                HStack {
                    Text("导出个人资料库（只读可读导出，非整库备份）")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    Picker("格式", selection: $exportFormat) {
                        ForEach(ExportFormat.allCases) { f in
                            Text(f.rawValue).tag(f)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(width: 170)
                }

                HStack(spacing: 8) {
                    Button(showExportPreview ? "收起预览" : "生成预览") {
                        showExportPreview.toggle()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Button {
                        copyTextToPasteboard(exportedText)
                    } label: {
                        Label("复制 \(exportFormat.rawValue)", systemImage: "doc.on.doc")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }

                if showExportPreview {
                    ScrollView {
                        Text(exportedText)
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(8)
                    }
                    .frame(height: 180)
                    .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
                }
            }
        }
    }

    // MARK: - Tab 6: Hidden, Ignored Series & Full 30-Day Trash

    private var hiddenAndTrashPane: some View {
        let totalPicked = selectedTrashOfferIds.count + selectedTrashEntitlementIds.count
        let trashEmpty = store.trashedOffers.isEmpty && store.trashedEntitlements.isEmpty

        return VStack(alignment: .leading, spacing: 14) {
            Text("隐藏、忽略系列与 30 天回收站")
                .font(.title3.weight(.semibold))

            // 1. Dismissed offers
            QuietCard {
                HStack {
                    Text("不感兴趣（单条隐藏）")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    Text("\(store.dismissedOffers.count) 条")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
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
                                _ = try? store.setOfferDismissed(offerId: offer.id, dismissed: false)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }
                }
            }

            // 2. Permanently ignored series
            QuietCard {
                HStack {
                    Text("永久忽略系列")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    Text("\(store.ignoredSeriesKeys.count) 个")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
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
                                try? store.unignoreSeries(key: key)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }
                }
            }

            // 3. Full 30-day Trash (Offers + Entitlements)
            QuietCard {
                HStack {
                    Text("回收站 · 保留 30 天")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    Text("活动 \(store.trashedOffers.count) · 权益 \(store.trashedEntitlements.count)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }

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
                                Toggle("", isOn: Binding(
                                    get: { selectedTrashOfferIds.contains(offer.id) },
                                    set: { on in
                                        if on { selectedTrashOfferIds.insert(offer.id) } else { selectedTrashOfferIds.remove(offer.id) }
                                    }
                                ))
                                .labelsHidden()
                                IssuerMarkView(issuer: offer.issuer, size: 20)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(offer.title).font(.footnote.weight(.medium))
                                    Text("\(offer.issuer) · \(offer.benefit)").font(.caption2).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button("恢复") {
                                    try? store.restoreOffers(ids: [offer.id])
                                    selectedTrashOfferIds.remove(offer.id)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)

                                Button("彻底删除", role: .destructive) {
                                    purgeCandidate = PurgeCandidate(kind: .offer, id: offer.id, title: offer.title)
                                }
                                .buttonStyle(.borderless)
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
                                Toggle("", isOn: Binding(
                                    get: { selectedTrashEntitlementIds.contains(ent.id) },
                                    set: { on in
                                        if on { selectedTrashEntitlementIds.insert(ent.id) } else { selectedTrashEntitlementIds.remove(ent.id) }
                                    }
                                ))
                                .labelsHidden()
                                IssuerMarkView(issuer: ent.issuer, size: 20)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(ent.title).font(.footnote.weight(.medium))
                                    Text("\(ent.issuer) · \(ent.valueDisplay)").font(.caption2).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button("恢复") {
                                    try? store.restoreEntitlements(ids: [ent.id])
                                    selectedTrashEntitlementIds.remove(ent.id)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)

                                Button("彻底删除", role: .destructive) {
                                    purgeCandidate = PurgeCandidate(kind: .entitlement, id: ent.id, title: ent.title)
                                }
                                .buttonStyle(.borderless)
                                .font(.caption)
                            }
                        }
                    }

                    Divider()

                    HStack {
                        Button("批量恢复所选（\(totalPicked)）") {
                            if !selectedTrashOfferIds.isEmpty {
                                try? store.restoreOffers(ids: Array(selectedTrashOfferIds))
                                selectedTrashOfferIds.removeAll()
                            }
                            if !selectedTrashEntitlementIds.isEmpty {
                                try? store.restoreEntitlements(ids: Array(selectedTrashEntitlementIds))
                                selectedTrashEntitlementIds.removeAll()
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
}
