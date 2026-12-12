import AppKit
import DealRadarCore
import SwiftUI
import UniformTypeIdentifiers

struct DealDetailView: View {
    private static let timestampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter
    }()

    @Bindable var store: DealStore
    let deal: DealItem

    @State private var showAIReasoning = false
    @State private var showOCRText = false
    @State private var showAssociatedSources = false
    @State private var showProgressHistory = false
    @State private var showAllPeriodEvents = false
    @State private var editingCutoffEventID: UUID?
    @State private var cutoffPickerDate: Date = Date()
    @State private var showAutoMatchRulesEditor = false
    @State private var ruleCardLast4Text = ""
    @State private var ruleMinAmountText = ""
    @State private var showCompletedCycles = false
    @State private var pendingDeleteCycle: CampaignCycleRecord?
    @State private var showNextPeriodPopover = false
    @State private var cycleEarnedAmountText = ""
    @State private var cycleEarnedSummaryText = ""
    @State private var cycleNoteText = ""
    @State private var selectedSnippet = ""
    @State private var copiedEntryID: UUID?
    @State private var qrPopoverEntryID: UUID?
    @State private var lightboxImagePath: String?
    @State private var showEditSheet = false
    @State private var showManualProgressPopover = false
    @State private var showProgressImportSheet = false
    @State private var showReanalyzePopover = false
    @State private var reanalyzeHint = ""
    @State private var reanalyzeEngineOverride: AIEngineMode?

    @State private var progressInputMode: Int = 0 // 0 = set exact, 1 = add delta
    @State private var progressNumberText: String = ""
    @State private var progressNoteText: String = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if let pendingUndo = store.pendingUndoDeal, pendingUndo.id == deal.id {
                    SystemStatusBanner(
                        tone: .info,
                        message: "已更新此条优惠的识别结果",
                        primaryActionTitle: "撤销",
                        primaryAction: { store.undoLastReanalysis() },
                        secondaryActionTitle: nil,
                        secondaryAction: nil,
                        onDismiss: { store.pendingUndoDeal = nil }
                    )
                }

                headerSection

                if deal.offerKind == .campaign {
                    campaignProgressSection
                    campaignRewardSection
                }

                redemptionSection

                if !deal.conditions.isEmpty {
                    conditionsSection
                }

                originalSourceSection
            }
            .padding(24)
            .frame(maxWidth: 780, alignment: .leading)
        }
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                if store.reanalyzingDealID == deal.id {
                    ProgressView()
                        .controlSize(.small)
                }

                Button {
                    if deal.isDone {
                        store.restoreDealToActive(deal.id)
                    } else {
                        store.markDealAsUsed(deal.id)
                    }
                } label: {
                    let label = deal.offerKind == .campaign
                        ? (deal.isDone ? "已完成" : "标为完成")
                        : (deal.isDone ? "已使用" : "标为已使用")
                    Label(label, systemImage: deal.isDone ? "checkmark.circle.fill" : "checkmark.circle")
                        .contentTransition(.symbolEffect(.replace))
                }
                .tint(deal.isDone ? .green : nil)
                .help(deal.isDone ? "点击恢复为待处理" : "标记完成并关闭后续提醒")

                Button {
                    showEditSheet = true
                } label: {
                    Label("编辑", systemImage: "pencil")
                }
                .help("手动编辑信息")

                Button {
                    reanalyzeHint = ""
                    reanalyzeEngineOverride = nil
                    showReanalyzePopover = true
                } label: {
                    Label("重新分析", systemImage: "sparkles")
                }
                .disabled(store.reanalyzingDealID == deal.id)
                .help("使用 AI 重新分析此条内容")
                .popover(isPresented: $showReanalyzePopover, arrowEdge: .bottom) {
                    reanalyzePopoverContent
                }

                Menu {
                    if deal.isIgnored {
                        Button("恢复为待处理", systemImage: "arrow.uturn.backward") {
                            store.restoreDealToActive(deal.id)
                        }
                    } else {
                        Button("忽略此条目", systemImage: "eye.slash") {
                            store.markDealAsIgnored(deal.id)
                        }
                    }
                    Divider()
                    Button("删除", systemImage: "trash", role: .destructive) {
                        store.deleteDeal(deal.id)
                    }
                } label: {
                    Label("更多", systemImage: "ellipsis.circle")
                }
                .help("更多操作（忽略 / 删除）")
            }
        }
        .sheet(isPresented: $showEditSheet) {
            DealEditSheet(deal: deal) { updated, editedCurrentValue in
                store.saveEditedDeal(updated, editedCurrentValue: editedCurrentValue)
            }
        }
        .sheet(isPresented: $showProgressImportSheet) {
            ProgressImportSheet(store: store, deal: deal)
        }
        .sheet(isPresented: Binding(
            get: { lightboxImagePath != nil },
            set: { if !$0 { lightboxImagePath = nil } }
        )) {
            if let path = lightboxImagePath {
                ImageLightboxSheet(imagePath: path)
            }
        }
        .alert(
            "确认删除「\(pendingDeleteCycle?.periodKey ?? "")」归档记录？",
            isPresented: Binding(
                get: { pendingDeleteCycle != nil },
                set: { if !$0 { pendingDeleteCycle = nil } }
            )
        ) {
            Button("删除", role: .destructive) {
                if let cycle = pendingDeleteCycle {
                    store.deleteCampaignCycleRecord(deal.id, cycleID: cycle.id)
                }
                pendingDeleteCycle = nil
            }
            Button("取消", role: .cancel) {
                pendingDeleteCycle = nil
            }
        } message: {
            Text("删除后该期达标记录及实得收益将从往期账本中移除。")
        }
    }

    // MARK: - Header

    private var headerSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            FlowLayout(spacing: 8, lineSpacing: 6) {
                Menu {
                    Button {
                        store.convertOfferKind(deal.id, to: .campaign)
                    } label: {
                        Label("活动（有周期与进度追踪）", systemImage: OfferKind.campaign.symbolName)
                    }
                    Button {
                        store.convertOfferKind(deal.id, to: .reward)
                    } label: {
                        Label("奖励（点击直接领取/使用）", systemImage: OfferKind.reward.symbolName)
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: deal.offerKind.symbolName)
                        Text(deal.offerKind.displayName)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.caption2)
                            .opacity(0.7)
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(deal.offerKind == .campaign ? Color.accentColor : .green)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(
                        (deal.offerKind == .campaign ? Color.accentColor : Color.green).opacity(0.14),
                        in: Capsule()
                    )
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("点击切换「活动 / 奖励」类型")

                HStack(spacing: 6) {
                    IssuerBrandBadge(issuerName: deal.issuerName, domain: deal.domain, size: 22)

                    Text(deal.issuerName)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)

                    Text("·")
                        .foregroundStyle(.tertiary)

                    Text(deal.domain.displayName)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .fixedSize()

                if deal.isDone {
                    Label(deal.offerKind == .campaign ? "已完成" : "已使用", systemImage: "checkmark.circle.fill")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.green)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.green.opacity(0.14), in: Capsule())
                        .fixedSize()
                } else if deal.needsReview {
                    Label("待核对", systemImage: "exclamationmark.circle.fill")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.orange)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.orange.opacity(0.14), in: Capsule())
                        .fixedSize()
                } else if deal.confidence < 0.70 {
                    Label("建议核对原文", systemImage: "questionmark.circle")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.orange)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.orange.opacity(0.12), in: Capsule())
                        .fixedSize()
                        .help("识别置信度 \(Int(deal.confidence * 100))%，建议核对下方原始信息")
                }

                RegionScopeBadge(regionScope: deal.regionScope)

                if !deal.associatedSources.isEmpty {
                    Button {
                        withAnimation(.snappy) {
                            showAssociatedSources = true
                        }
                    } label: {
                        SourceChannelPill(
                            channel: deal.sourceChannelKind,
                            sender: deal.displaySenderLabel,
                            extraCount: deal.associatedSources.count
                        )
                    }
                    .buttonStyle(.plain)
                    .help("点击展开下方关联的 \(deal.associatedSources.count) 条重复推送来源")
                } else {
                    SourceChannelPill(
                        channel: deal.sourceChannelKind,
                        sender: deal.displaySenderLabel
                    )
                }
            }

            Text(deal.title)
                .font(.title.weight(.bold))
                .textSelection(.enabled)

            if !deal.benefitSummary.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: deal.offerKind == .campaign ? "flag.fill" : "gift.fill")
                        .foregroundStyle(Color.accentColor)
                    Text(deal.benefitSummary)
                        .font(.headline)
                        .monospacedDigit()
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(Color.accentColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }

            FlowLayout(spacing: 14, lineSpacing: 6) {
                if deal.offerKind == .campaign, let c = deal.campaign, c.recurrence != .oneTime {
                    Label(
                        c.recurrenceNote.isEmpty ? "\(c.recurrence.displayName)循环 · \(c.periodKey)" : "\(c.recurrence.displayName)（\(c.recurrenceNote)）· \(c.periodKey)",
                        systemImage: "repeat"
                    )
                    .font(.callout)
                    .foregroundStyle(.secondary)
                }

                if let startTime = deal.startTime {
                    Label {
                        Text("开始：\(formattedDate(startTime))")
                            .monospacedDigit()
                    } icon: {
                        Image(systemName: "calendar.badge.clock")
                    }
                    .font(.callout)
                    .foregroundStyle(.secondary)
                }

                if let expireTime = deal.expireTime {
                    Label {
                        Text("截止：\(formattedDate(expireTime))（\(countdownText(to: expireTime))）")
                            .monospacedDigit()
                    } icon: {
                        Image(systemName: "clock")
                    }
                    .font(.callout.weight(.medium))
                    .foregroundStyle(expiryForegroundColor)
                } else {
                    Label(deal.rawTimeText.isEmpty ? "未注明截止时间" : deal.rawTimeText, systemImage: "clock")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }

            if !deal.aiReason.isEmpty {
                DisclosureGroup(isExpanded: $showAIReasoning) {
                    Text(deal.aiReason)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .padding(.top, 4)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "apple.intelligence")
                        Text("AI 判断理由")
                        Text("· 置信度 \(Int(deal.confidence * 100))%")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    .font(.caption.weight(.medium))
                }
                .padding(.top, 2)
            }
        }
    }

    // MARK: - Campaign Progress Tracking

    private var campaignProgressSection: some View {
        let campaign = deal.campaign ?? CampaignDetails(rewardDescription: deal.benefitSummary)

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("活动进度")
                    .font(.headline)
                Spacer()
                if campaign.recurrence != .oneTime {
                    Button {
                        cycleEarnedAmountText = ""
                        cycleEarnedSummaryText = campaign.rewardDescription
                        cycleNoteText = ""
                        showNextPeriodPopover = true
                    } label: {
                        Label("归档并开启下一期", systemImage: "arrow.trianglehead.2.clockwise")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .popover(isPresented: $showNextPeriodPopover, arrowEdge: .bottom) {
                        nextPeriodPopover(campaign: campaign)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 12) {
                let pendingTxns = store.pendingMatches(for: deal.id)
                if !pendingTxns.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Label("待确认动账（\(pendingTxns.count)）", systemImage: "creditcard.and.123")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.orange)
                        ForEach(pendingTxns, id: \.match.id) { item in
                            HStack(spacing: 8) {
                                VStack(alignment: .leading, spacing: 2) {
                                    let txn = item.transaction
                                    let deltaText = item.match.deltaValue >= 0
                                        ? "+\(item.match.unit.format(item.match.deltaValue, domain: deal.domain))"
                                        : "-\(item.match.unit.format(abs(item.match.deltaValue), domain: deal.domain))"
                                    Text("\(deltaText) · \(txn?.issuerName ?? deal.issuerName)\(txn?.cardLast4.map { " *\($0)" } ?? "")")
                                        .font(.caption.weight(.semibold))
                                        .monospacedDigit()
                                    if let txn {
                                        let detail = [
                                            txn.channel != .unknown ? txn.channel.displayName : nil,
                                            txn.merchantName
                                        ].compactMap { $0 }.joined(separator: " · ")
                                        if !detail.isEmpty {
                                            Text(detail)
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                        }
                                    }
                                }
                                Spacer()
                                Button("入账") {
                                    store.confirmTransactionMatch(item.match.id)
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.mini)
                                Button("忽略") {
                                    store.rejectTransactionMatch(item.match.id)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.mini)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                        }
                    }
                }

                let currentStage = deal.campaignLifecycle ?? .inProgress
                let derived = campaign.derivedProgress

                Picker("活动阶段", selection: Binding(
                    get: { currentStage },
                    set: { store.updateCampaignLifecycle(deal.id, lifecycle: $0) }
                )) {
                    ForEach(CampaignLifecycle.activeStages) { stage in
                        Text(stage.displayName).tag(stage)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)

                let hasNumericProgress = campaign.progressUnit != .checklist && campaign.effectiveTarget > 0

                if hasNumericProgress {
                    let fraction = deal.campaignProgressFraction
                    HStack(alignment: .firstTextBaseline) {
                        Text(deal.campaignProgressSummaryText)
                            .font(.title3.weight(.semibold))
                            .monospacedDigit()
                        Spacer()
                        Text("\(Int(fraction * 100))%")
                            .font(.callout.weight(.semibold))
                            .monospacedDigit()
                            .foregroundStyle(fraction >= 1.0 ? .green : Color.accentColor)
                    }

                    dualSegmentProgressBar(derived: derived, totalFraction: fraction)

                    if !campaign.progressEvents.isEmpty {
                        FlowLayout(spacing: 8, lineSpacing: 4) {
                            Text(derived.formattedBreakdown(unit: campaign.progressUnit, domain: deal.domain))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            if let asOf = derived.verifiedAsOf {
                                Text("· 截至 \(asOf.formatted(date: .abbreviated, time: .shortened))")
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                            }
                            if derived.activeCheckpointID != nil && derived.estimatedDelta > 0.005 {
                                HStack(spacing: 6) {
                                    HStack(spacing: 3) {
                                        Circle().fill(Color.accentColor).frame(width: 6, height: 6)
                                        Text("已核对")
                                    }
                                    HStack(spacing: 3) {
                                        Circle().fill(Color.orange.opacity(0.85)).frame(width: 6, height: 6)
                                        Text("估算增量")
                                    }
                                }
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .fixedSize()
                            }
                        }
                    }
                } else {
                    HStack(spacing: 8) {
                        Image(systemName: currentStage == .completed ? "checkmark.circle.fill" : "checklist")
                            .foregroundStyle(currentStage == .completed ? .green : Color.accentColor)
                        Text(
                            currentStage == .completed
                                ? "本活动已完成"
                                : "无固定数值门槛，可直接切换上方阶段，或粘贴\(deal.domain == .airline ? "航司" : "银行") App 截图自动识别具体门槛与进度。"
                        )
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    }
                }

                if !campaign.tiers.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(campaign.tiers) { tier in
                                let reached = campaign.currentValue >= tier.targetValue
                                Button {
                                    store.setCampaignProgress(
                                        deal.id,
                                        currentValue: tier.targetValue,
                                        note: "点击档位「\(campaign.progressUnit.format(tier.targetValue, domain: deal.domain))」",
                                        sourceLabel: "档位快捷更新"
                                    )
                                } label: {
                                    HStack(spacing: 4) {
                                        Image(systemName: reached ? "checkmark.circle.fill" : "circle")
                                            .foregroundStyle(reached ? .green : .secondary)
                                        Text("\(campaign.progressUnit.format(tier.targetValue, domain: deal.domain)) · \(tier.rewardDescription)")
                                            .lineLimit(1)
                                    }
                                    .font(.caption)
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 5)
                                    .background(
                                        reached ? Color.green.opacity(0.14) : Color.secondary.opacity(0.10),
                                        in: Capsule()
                                    )
                                }
                                .buttonStyle(.plain)
                                .help("点击直接将进度设为该档位")
                            }
                        }
                    }
                }

                FlowLayout(spacing: 8, lineSpacing: 8) {
                    if hasNumericProgress, deal.domain == .airline, campaign.progressUnit == .count {
                        Button {
                            store.addCampaignProgressDelta(
                                deal.id,
                                delta: 1,
                                note: "实飞 +1 航段"
                            )
                        } label: {
                            Label("+1 航段", systemImage: "airplane.departure")
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .fixedSize()
                    }

                    if hasNumericProgress {
                        Button {
                            progressInputMode = 0
                            progressNumberText = campaign.currentValue > 0 ? formatPlainNumber(campaign.currentValue) : ""
                            progressNoteText = ""
                            showManualProgressPopover = true
                        } label: {
                            Label("直接改 / 记一笔", systemImage: "plus.forwardslash.minus")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .fixedSize()
                        .popover(isPresented: $showManualProgressPopover, arrowEdge: .bottom) {
                            manualProgressPopover(campaign: campaign)
                        }
                    }

                    Button {
                        showProgressImportSheet = true
                    } label: {
                        Label("粘贴截图 / 文本更新进度", systemImage: "photo.badge.checkmark")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .fixedSize()

                    if currentStage != .awaitingPayout && currentStage != .completed {
                        Button {
                            let target = max(campaign.effectiveTarget, 1)
                            store.setCampaignProgress(
                                deal.id,
                                currentValue: target,
                                note: "手动标记已达标",
                                sourceLabel: "一键达标",
                                forceCompleted: true
                            )
                        } label: {
                            Label("一键达标", systemImage: "flag.checkered")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .fixedSize()
                    }
                }

                if hasNumericProgress {
                    let rules = campaign.autoMatchRules ?? CampaignAutoMatchRules()
                    DisclosureGroup(isExpanded: $showAutoMatchRulesEditor) {
                        VStack(alignment: .leading, spacing: 8) {
                            Toggle("启用本活动动账短信匹配（仅本地解析）", isOn: Binding(
                                get: { rules.enabled },
                                set: { newVal in
                                    var updated = rules
                                    updated.enabled = newVal
                                    store.updateCampaignAutoMatchRules(deal.id, rules: updated)
                                }
                            ))
                            .font(.caption)

                            if rules.enabled {
                                Toggle(
                                    rules.requiresManualConfirm
                                        ? "静默自动入账（已锁定：本活动限指定商户，需人工确认）"
                                        : "静默自动入账（适用于不限商户的普适消费活动）",
                                    isOn: Binding(
                                        get: { rules.autoApply && !rules.requiresManualConfirm },
                                        set: { newVal in
                                            var updated = rules
                                            updated.autoApply = newVal
                                            store.updateCampaignAutoMatchRules(deal.id, rules: updated)
                                        }
                                    )
                                )
                                .disabled(rules.requiresManualConfirm)
                                .font(.caption)

                                HStack(spacing: 8) {
                                    TextField("限定卡尾号（逗号分隔，如 8848）", text: $ruleCardLast4Text)
                                        .textFieldStyle(.roundedBorder)
                                        .font(.caption)
                                    TextField("单笔最低金额", text: $ruleMinAmountText)
                                        .textFieldStyle(.roundedBorder)
                                        .font(.caption)
                                        .frame(width: 110)
                                    Button("应用") {
                                        var updated = rules
                                        let cards = ruleCardLast4Text
                                            .split(whereSeparator: { $0 == "," || $0 == "，" || $0 == " " })
                                            .map { String($0).filter(\.isNumber) }
                                            .filter { $0.count == 4 }
                                        updated.allowedCardLast4s = Set(cards)
                                        let cleanedMin = ruleMinAmountText
                                            .replacingOccurrences(of: ",", with: "")
                                            .trimmingCharacters(in: .whitespaces)
                                        if let minVal = Double(cleanedMin), minVal > 0 {
                                            updated.minSingleAmount = minVal
                                        } else {
                                            updated.minSingleAmount = nil
                                        }
                                        ruleCardLast4Text = updated.allowedCardLast4s.sorted().joined(separator: ",")
                                        ruleMinAmountText = updated.minSingleAmount.map { formatPlainNumber($0) } ?? ""
                                        store.updateCampaignAutoMatchRules(deal.id, rules: updated)
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                }
                            }
                        }
                        .padding(.top, 6)
                        .onAppear {
                            ruleCardLast4Text = rules.allowedCardLast4s.sorted().joined(separator: ",")
                            ruleMinAmountText = rules.minSingleAmount.map { formatPlainNumber($0) } ?? ""
                        }
                        .onChange(of: deal.id) { _, _ in
                            ruleCardLast4Text = rules.allowedCardLast4s.sorted().joined(separator: ",")
                            ruleMinAmountText = rules.minSingleAmount.map { formatPlainNumber($0) } ?? ""
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "creditcard.viewfinder")
                                .font(.caption)
                            Text("动账规则")
                                .font(.caption.weight(.medium))
                            ForEach(rules.summaryTags.prefix(4), id: \.self) { tag in
                                Text(tag)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.secondary.opacity(0.10), in: Capsule())
                            }
                        }
                        .foregroundStyle(.secondary)
                    }
                }

                if !campaign.progressEvents.isEmpty {
                    let currentPeriodEvents = campaign.progressEvents.filter { $0.periodKey == campaign.periodKey }
                    let hasOtherPeriods = currentPeriodEvents.count < campaign.progressEvents.count
                    let visibleEvents = (showAllPeriodEvents || !hasOtherPeriods) ? campaign.progressEvents : currentPeriodEvents

                    DisclosureGroup(isExpanded: $showProgressHistory) {
                        VStack(alignment: .leading, spacing: 6) {
                            if hasOtherPeriods {
                                HStack {
                                    Text("当前周期：\(campaign.periodKey)")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                    Spacer()
                                    Button(showAllPeriodEvents ? "仅看本期（\(currentPeriodEvents.count)）" : "显示全部周期（\(campaign.progressEvents.count)）") {
                                        showAllPeriodEvents.toggle()
                                    }
                                    .buttonStyle(.plain)
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(Color.accentColor)
                                }
                                .padding(.bottom, 2)
                            }

                            ForEach(visibleEvents) { item in
                                let isSuperseded = derived.supersededDeltaIDs.contains(item.id)
                                let isActiveCheckpoint = derived.activeCheckpointID == item.id
                                HStack(spacing: 8) {
                                    Text(item.sourceLabel)
                                        .font(.caption2.weight(.medium))
                                        .foregroundStyle(.secondary)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Color.secondary.opacity(0.12), in: Capsule())

                                    if showAllPeriodEvents && item.periodKey != campaign.periodKey {
                                        Text(item.periodKey)
                                            .font(.caption2)
                                            .foregroundStyle(.tertiary)
                                            .monospacedDigit()
                                    }

                                    if item.kind == .checkpoint, let value = item.authoritativeValue {
                                        Text("核对 \(campaign.progressUnit.format(value, domain: deal.domain))")
                                            .font(.caption.weight(.semibold))
                                            .monospacedDigit()
                                            .strikethrough(item.isExcluded)
                                    } else if let delta = item.signedDelta {
                                        let prefix = delta >= 0 ? "+" : "-"
                                        Text("\(prefix)\(campaign.progressUnit.format(abs(delta), domain: deal.domain))")
                                            .font(.caption.weight(.semibold))
                                            .monospacedDigit()
                                            .foregroundStyle(delta < 0 ? .orange : .primary)
                                            .strikethrough(item.isExcluded)
                                    }

                                    if isActiveCheckpoint {
                                        Text("当前基准")
                                            .font(.caption2.weight(.semibold))
                                            .foregroundStyle(Color.accentColor)
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 1)
                                            .background(Color.accentColor.opacity(0.12), in: Capsule())
                                    } else if isSuperseded {
                                        Text("已包含于对账快照")
                                            .font(.caption2)
                                            .foregroundStyle(.tertiary)
                                    } else if item.isExcluded {
                                        Text("已排除")
                                            .font(.caption2)
                                            .foregroundStyle(.orange)
                                    } else if !item.note.isEmpty {
                                        Text(item.note)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }

                                    Spacer()

                                    Text(item.effectiveAt, format: .dateTime.month().day().hour().minute())
                                        .font(.caption2)
                                        .foregroundStyle(.tertiary)

                                    if item.kind == .checkpoint && !item.isExcluded {
                                        Button {
                                            cutoffPickerDate = item.asOf ?? item.effectiveAt
                                            editingCutoffEventID = item.id
                                        } label: {
                                            Image(systemName: "clock.arrow.trianglehead.counterclockwise.rotate.90")
                                                .font(.caption2)
                                        }
                                        .buttonStyle(.plain)
                                        .foregroundStyle(.secondary)
                                        .help("调整此对账快照的截止时间（如银行 T+1 滞后统计至昨日 23:59）")
                                        .popover(
                                            isPresented: Binding(
                                                get: { editingCutoffEventID == item.id },
                                                set: { if !$0 { editingCutoffEventID = nil } }
                                            ),
                                            arrowEdge: .trailing
                                        ) {
                                            checkpointCutoffPopover(event: item, timezoneID: campaign.timezoneID)
                                        }
                                    }

                                    Button {
                                        store.setCampaignProgressEventExcluded(
                                            deal.id,
                                            eventID: item.id,
                                            isExcluded: !item.isExcluded
                                        )
                                    } label: {
                                        Image(systemName: item.isExcluded ? "arrow.uturn.backward" : "minus.circle")
                                            .font(.caption2)
                                    }
                                    .buttonStyle(.plain)
                                    .foregroundStyle(.tertiary)
                                    .help(item.isExcluded ? "恢复计入此条记录" : "排除此条记录并重算进度")
                                }
                                .opacity(item.isExcluded || isSuperseded ? 0.55 : 1.0)
                                .contentShape(Rectangle())
                                .contextMenu {
                                    if item.kind == .checkpoint && !item.isExcluded {
                                        Button("调整快照截止时间", systemImage: "clock.arrow.trianglehead.counterclockwise.rotate.90") {
                                            cutoffPickerDate = item.asOf ?? item.effectiveAt
                                            editingCutoffEventID = item.id
                                        }
                                    }
                                    Button(
                                        item.isExcluded ? "恢复计入此条记录" : "排除此条记录",
                                        systemImage: item.isExcluded ? "arrow.uturn.backward" : "minus.circle"
                                    ) {
                                        store.setCampaignProgressEventExcluded(
                                            deal.id,
                                            eventID: item.id,
                                            isExcluded: !item.isExcluded
                                        )
                                    }
                                }
                            }
                        }
                        .padding(.top, 6)
                    } label: {
                        Text("进度事件账本（\(currentPeriodEvents.count)\(hasOtherPeriods ? " / 全部 \(campaign.progressEvents.count)" : "")）")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                    }
                }

                if !campaign.completedCycles.isEmpty {
                    DisclosureGroup(isExpanded: $showCompletedCycles) {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(campaign.completedCycles) { cycle in
                                HStack(spacing: 8) {
                                    Text(cycle.periodKey)
                                        .font(.caption2.weight(.semibold))
                                        .monospacedDigit()
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Color.accentColor.opacity(0.12), in: Capsule())

                                    Text(cycle.lifecycleAtClose.displayName)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)

                                    if let earned = cycle.earnedValueCNY, earned > 0 {
                                        Text(String(format: "+¥%.0f", earned))
                                            .font(.caption.weight(.semibold))
                                            .monospacedDigit()
                                            .foregroundStyle(.green)
                                    }

                                    if !cycle.earnedSummary.isEmpty {
                                        Text(cycle.earnedSummary)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }

                                    Spacer()

                                    Button(role: .destructive) {
                                        pendingDeleteCycle = cycle
                                    } label: {
                                        Image(systemName: "trash")
                                            .font(.caption2)
                                            .frame(width: 22, height: 22)
                                            .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .foregroundStyle(.tertiary)
                                    .help("删除此期归档记录")
                                    .accessibilityLabel("删除此期归档记录")
                                }
                                .contentShape(Rectangle())
                                .contextMenu {
                                    Button("删除此期归档记录", systemImage: "trash", role: .destructive) {
                                        pendingDeleteCycle = cycle
                                    }
                                }
                            }
                        }
                        .padding(.top, 6)
                    } label: {
                        let totalEarned = campaign.totalRecordedEarningsCNY
                        let earnedTag = totalEarned > 0 ? String(format: " · 累计收益 ¥%.0f", totalEarned) : ""
                        Text("往期周期与收益账本（\(campaign.completedCycles.count) 期\(earnedTag)）")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(14)
            .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75)
            )
        }
    }

    @ViewBuilder
    private func dualSegmentProgressBar(derived: DerivedCampaignProgress, totalFraction: Double) -> some View {
        GeometryReader { proxy in
            let width = max(0, proxy.size.width)
            let target = max(derived.effectiveTarget, 0.0001)
            let clampedTotal = min(1.0, max(0.0, totalFraction))
            let hasCheckpoint = derived.activeCheckpointID != nil
            let verifiedFraction = hasCheckpoint
                ? min(clampedTotal, max(0.0, derived.verifiedValue / target))
                : 0.0
            let estimatedFraction = max(0.0, clampedTotal - verifiedFraction)

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.secondary.opacity(0.16))

                if clampedTotal >= 1.0 {
                    Capsule()
                        .fill(Color.green)
                        .frame(width: width)
                } else {
                    HStack(spacing: 0) {
                        if verifiedFraction > 0 {
                            Rectangle()
                                .fill(Color.accentColor)
                                .frame(width: width * verifiedFraction)
                        }
                        if estimatedFraction > 0 {
                            Rectangle()
                                .fill(hasCheckpoint ? Color.orange.opacity(0.85) : Color.accentColor.opacity(0.75))
                                .frame(width: width * estimatedFraction)
                        }
                    }
                    .clipShape(Capsule())
                }
            }
        }
        .frame(height: 8)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("活动进度 \(Int(min(1, max(0, totalFraction)) * 100))%")
    }

    private func checkpointCutoffPopover(event: CampaignProgressEvent, timezoneID: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("调整对账快照截止时间")
                .font(.headline)

            Text("银行 App 进度常存在 T+1/T+2 统计延迟。将截止时间回调至统计日 23:59 后，之后的消费短信将自动累加。")
                .font(.caption)
                .foregroundStyle(.secondary)

            HStack(spacing: 6) {
                Button("昨日 23:59 (T+1)") {
                    let t1 = CampaignCalendar.endOfDay(daysAgo: 1, timeZoneID: timezoneID)
                    store.replaceCampaignCheckpointCutoff(deal.id, checkpointEventID: event.id, newAsOf: t1)
                    editingCutoffEventID = nil
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button("前日 23:59 (T+2)") {
                    let t2 = CampaignCalendar.endOfDay(daysAgo: 2, timeZoneID: timezoneID)
                    store.replaceCampaignCheckpointCutoff(deal.id, checkpointEventID: event.id, newAsOf: t2)
                    editingCutoffEventID = nil
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            DatePicker("自定义截止时间", selection: $cutoffPickerDate, displayedComponents: [.date, .hourAndMinute])
                .font(.caption)

            HStack {
                Spacer()
                Button("取消") {
                    editingCutoffEventID = nil
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .keyboardShortcut(.cancelAction)

                Button("应用") {
                    store.replaceCampaignCheckpointCutoff(deal.id, checkpointEventID: event.id, newAsOf: cutoffPickerDate)
                    editingCutoffEventID = nil
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(14)
        .frame(width: 310)
    }

    private func nextPeriodPopover(campaign: CampaignDetails) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("归档本期（\(campaign.periodKey)）并开启下一期")
                .font(.headline)

            Text("可选填写本期实际到手的现金/立减金价值，自动计入历史收益账本。")
                .font(.caption)
                .foregroundStyle(.secondary)

            TextField("本期实得金额（¥，可选）", text: $cycleEarnedAmountText)
                .textFieldStyle(.roundedBorder)

            TextField("实得奖励说明（如 50元立减金 / 500里程）", text: $cycleEarnedSummaryText)
                .textFieldStyle(.roundedBorder)

            TextField("备注（可选）", text: $cycleNoteText)
                .textFieldStyle(.roundedBorder)

            HStack {
                Spacer()
                Button("取消") {
                    showNextPeriodPopover = false
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .keyboardShortcut(.cancelAction)

                Button("归档并重置") {
                    let parsed = Double(cycleEarnedAmountText.replacingOccurrences(of: ",", with: "").trimmingCharacters(in: .whitespaces))
                    store.advanceCampaignToNextPeriod(
                        deal.id,
                        earnedValueCNY: parsed,
                        earnedSummary: cycleEarnedSummaryText,
                        note: cycleNoteText
                    )
                    showNextPeriodPopover = false
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(14)
        .frame(width: 290)
    }

    private func manualProgressPopover(campaign: CampaignDetails) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("更新活动进度")
                .font(.headline)

            Picker("方式", selection: $progressInputMode) {
                Text("直接设置当前值").tag(0)
                Text("+ 累加一笔").tag(1)
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            HStack {
                Text(progressInputMode == 0 ? "当前累计" : "本次新增")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField(campaign.progressUnit.displayName(for: deal.domain), text: $progressNumberText)
                    .textFieldStyle(.roundedBorder)
            }

            TextField(
                deal.domain == .airline ? "备注（可选，例如：CA1831 实飞航段）" : "备注（可选，例如：京东消费一笔）",
                text: $progressNoteText
            )
                .textFieldStyle(.roundedBorder)

            HStack {
                let parsedProgressValue = Double(
                    progressNumberText
                        .replacingOccurrences(of: ",", with: "")
                        .trimmingCharacters(in: .whitespaces)
                )
                Spacer()
                Button("取消") { showManualProgressPopover = false }
                    .buttonStyle(.bordered)
                    .keyboardShortcut(.cancelAction)
                Button("保存") {
                    if let val = parsedProgressValue {
                        if progressInputMode == 0 {
                            store.setCampaignProgress(deal.id, currentValue: val, note: progressNoteText, sourceLabel: "手动更新")
                        } else {
                            store.addCampaignProgressDelta(deal.id, delta: val, note: progressNoteText)
                        }
                        showManualProgressPopover = false
                    }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(parsedProgressValue == nil)
            }
        }
        .padding(16)
        .frame(width: 300)
    }

    private var campaignRewardSection: some View {
        let campaign = deal.campaign ?? CampaignDetails(rewardDescription: deal.benefitSummary)
        let linkedRewards = store.selectedDealDetail?.linkedRewards ?? []

        return VStack(alignment: .leading, spacing: 10) {
            Text("奖励与发放")
                .font(.headline)

            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "gift")
                        .foregroundStyle(Color.accentColor)
                        .frame(width: 18)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("达标奖励")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text(campaign.rewardDescription.isEmpty ? (deal.benefitSummary.isEmpty ? "未注明具体奖励" : deal.benefitSummary) : campaign.rewardDescription)
                            .font(.body.weight(.medium))
                    }
                    Spacer()
                    if deal.campaignLifecycle == .awaitingPayout {
                        Button("已到账 · 完成活动") {
                            store.updateCampaignLifecycle(deal.id, lifecycle: .completed)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.green)
                        .controlSize(.small)
                    }
                }

                Divider()

                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "calendar.badge.checkmark")
                        .foregroundStyle(.secondary)
                        .frame(width: 18)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("发放时间 / 领取说明")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text(campaign.payoutTiming.isEmpty ? "未注明发放时间，达标后请留意短信或银行 App 通知" : campaign.payoutTiming)
                            .font(.callout)
                            .foregroundStyle(campaign.payoutTiming.isEmpty ? .secondary : .primary)
                    }
                }

                if !linkedRewards.isEmpty {
                    Divider()
                    VStack(alignment: .leading, spacing: 6) {
                        Text("关联已收到的奖励")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        ForEach(linkedRewards) { reward in
                            Button {
                                store.navigateToDeal(reward)
                            } label: {
                                HStack {
                                    Image(systemName: "gift.fill")
                                        .foregroundStyle(.green)
                                    Text(reward.title)
                                        .font(.callout.weight(.medium))
                                    Spacer()
                                    Text("查看领奖 →")
                                        .font(.caption)
                                        .foregroundStyle(Color.accentColor)
                                }
                                .padding(8)
                                .background(Color.green.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .padding(14)
            .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75)
            )
        }
    }

    // MARK: - Redemption Entries

    private var normalizedDisplayEntries: [ActionEntry] {
        var result: [ActionEntry] = []
        var guideLines: [String] = []
        var coveredImagePaths = Set<String>()

        for entry in deal.actionEntries {
            if entry.kind == .steps {
                let text = entry.value.trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty && !guideLines.contains(text) {
                    guideLines.append(text)
                }
            } else {
                if let img = entry.imagePath {
                    coveredImagePaths.insert(img)
                }
                result.append(entry)
            }
        }

        for path in deal.imageFilePaths where !coveredImagePaths.contains(path) {
            result.append(ActionEntry(
                kind: .qrCode,
                label: "活动图片 / 二维码",
                value: "",
                imagePath: path
            ))
        }

        if !guideLines.isEmpty {
            result.append(ActionEntry(
                kind: .steps,
                label: "参与方式",
                value: guideLines.joined(separator: "；")
            ))
        }
        return result
    }

    private var redemptionSection: some View {
        let displayEntries = normalizedDisplayEntries
        let linkEntries = displayEntries.filter { $0.kind == .link }
        let hasVisualQROrPoster = displayEntries.contains { $0.kind == .qrCode && $0.imagePath != nil }
        let inlineQRLink: ActionEntry? = (linkEntries.count == 1 && !hasVisualQROrPoster) ? linkEntries.first : nil

        return VStack(alignment: .leading, spacing: 10) {
            Text(deal.offerKind == .campaign ? "报名与参与入口" : "领取与使用入口")
                .font(.headline)

            if displayEntries.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: "info.circle")
                        .foregroundStyle(.secondary)
                    Text("原文未提取到明确的优惠码、链接或图片，请查看下方原始信息。")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            } else {
                let entriesList = VStack(spacing: 0) {
                    ForEach(Array(displayEntries.enumerated()), id: \.element.id) { index, entry in
                        actionEntryRow(entry, hasInlineQR: inlineQRLink?.id == entry.id)
                        if index < displayEntries.count - 1 {
                            Divider()
                                .padding(.leading, 40)
                        }
                    }
                }

                Group {
                    if let qrTarget = inlineQRLink,
                       let qrImage = VisionOCRService.generateQRCodeImage(from: qrTarget.value, dimension: 220) {
                        ViewThatFits(in: .horizontal) {
                            HStack(alignment: .center, spacing: 0) {
                                entriesList
                                    .frame(minWidth: 380, maxWidth: .infinity)
                                Divider()
                                    .padding(.vertical, 10)
                                inlineQRButton(qrTarget: qrTarget, qrImage: qrImage)
                                    .fixedSize()
                            }

                            VStack(spacing: 0) {
                                entriesList
                                Divider()
                                HStack {
                                    Spacer()
                                    inlineQRButton(qrTarget: qrTarget, qrImage: qrImage)
                                    Spacer()
                                }
                            }
                        }
                    } else {
                        entriesList
                    }
                }
                .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75)
                )
            }
        }
    }

    private func inlineQRButton(qrTarget: ActionEntry, qrImage: NSImage) -> some View {
        Button {
            qrPopoverEntryID = qrTarget.id
        } label: {
            VStack(spacing: 5) {
                Image(nsImage: qrImage)
                    .interpolation(.none)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 88, height: 88)
                    .padding(6)
                    .background(Color.white, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                Text("手机扫码")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
        .buttonStyle(.plain)
        .help("直接手机扫码打开，或点击放大二维码")
        .popover(isPresented: Binding(
            get: { qrPopoverEntryID == qrTarget.id },
            set: { if !$0 && qrPopoverEntryID == qrTarget.id { qrPopoverEntryID = nil } }
        ), arrowEdge: .bottom) {
            qrPopoverView(for: qrTarget.value, title: qrTarget.displayHost ?? "活动链接")
        }
    }

    @ViewBuilder
    private func actionEntryRow(_ entry: ActionEntry, hasInlineQR: Bool = false) -> some View {
        HStack(alignment: .center, spacing: 12) {
            if entry.kind == .qrCode, let imagePath = entry.imagePath, let nsImage = NSImage(contentsOfFile: imagePath) {
                Button {
                    lightboxImagePath = imagePath
                } label: {
                    Image(nsImage: nsImage)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 58, height: 58)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.75)
                        )
                }
                .buttonStyle(.plain)
                .help("点击放大扫码")
            } else {
                Image(systemName: entry.kind.symbolName)
                    .font(.body)
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 20)
            }

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(entry.kind == .steps ? "参与方式" : entry.label)
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    if !entry.verifiedInSource {
                        Text("未在原文核对到，请确认")
                            .font(.caption2)
                            .foregroundStyle(.orange)
                    } else if entry.isShortURL {
                        Label("短链接 · 打开前请核对", systemImage: "exclamationmark.shield")
                            .font(.caption2)
                            .foregroundStyle(.orange)
                    }
                }

                if entry.kind == .couponCode || entry.kind == .passphrase {
                    Text(entry.value)
                        .font(.system(.body, design: .monospaced).weight(.semibold))
                        .textSelection(.enabled)
                } else if entry.kind == .link {
                    Text(entry.displayHost ?? entry.value)
                        .font(.body.weight(.medium))
                    Text(entry.value)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                } else if entry.kind == .qrCode {
                    if !entry.value.isEmpty {
                        Text(entry.displayHost ?? entry.value)
                            .font(.body.weight(.medium))
                            .lineLimit(1)
                        Text(entry.value)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    } else {
                        Text("可直接手机扫码，或点击查看大图")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Text(entry.value)
                        .font(.callout)
                        .textSelection(.enabled)
                }
            }

            Spacer(minLength: 8)

            switch entry.kind {
            case .couponCode, .passphrase:
                let isCopied = copiedEntryID == entry.id
                Button {
                    copyToPasteboard(entry.value, entryID: entry.id)
                } label: {
                    Label(isCopied ? "已复制" : "复制", systemImage: isCopied ? "checkmark" : "doc.on.doc")
                        .contentTransition(.symbolEffect(.replace))
                }
                .buttonStyle(.borderedProminent)
                .tint(isCopied ? .green : .accentColor)
                .controlSize(.small)
                .fixedSize()

            case .link:
                HStack(spacing: 6) {
                    if !hasInlineQR {
                        Button {
                            qrPopoverEntryID = entry.id
                        } label: {
                            Image(systemName: "qrcode")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .help("生成二维码供手机扫码")
                        .accessibilityLabel("生成二维码")
                        .popover(isPresented: Binding(
                            get: { qrPopoverEntryID == entry.id },
                            set: { if !$0 && qrPopoverEntryID == entry.id { qrPopoverEntryID = nil } }
                        ), arrowEdge: .bottom) {
                            qrPopoverView(for: entry.value, title: entry.displayHost ?? "活动链接")
                        }
                    }

                    Button {
                        copyToPasteboard(entry.value, entryID: entry.id)
                    } label: {
                        Image(systemName: copiedEntryID == entry.id ? "checkmark" : "doc.on.doc")
                            .contentTransition(.symbolEffect(.replace))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("复制链接")
                    .accessibilityLabel("复制链接")

                    if let url = entry.launchURL {
                        Button("打开链接") {
                            NSWorkspace.shared.open(url)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                }
                .fixedSize()

            case .qrCode:
                HStack(spacing: 6) {
                    if let imagePath = entry.imagePath {
                        Button("放大扫码") {
                            lightboxImagePath = imagePath
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    if !entry.value.isEmpty {
                        Button {
                            copyToPasteboard(entry.value, entryID: entry.id)
                        } label: {
                            Image(systemName: copiedEntryID == entry.id ? "checkmark" : "doc.on.doc")
                                .contentTransition(.symbolEffect(.replace))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .help("复制二维码内容")
                        .accessibilityLabel("复制二维码内容")
                    }
                    if let url = entry.launchURL {
                        Button("打开链接") {
                            NSWorkspace.shared.open(url)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                }
                .fixedSize()

            case .steps:
                EmptyView()
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .contentShape(Rectangle())
        .contextMenu {
            if !entry.value.isEmpty {
                Button("复制\(entry.kind.displayName)", systemImage: "doc.on.doc") {
                    copyToPasteboard(entry.value, entryID: entry.id)
                }
            }
            if let url = entry.launchURL {
                Button("打开链接", systemImage: "safari") {
                    NSWorkspace.shared.open(url)
                }
            }
            if let imagePath = entry.imagePath {
                Button("放大扫码", systemImage: "qrcode.viewfinder") {
                    lightboxImagePath = imagePath
                }
            }
        }
    }

    private func qrPopoverView(for text: String, title: String) -> some View {
        VStack(spacing: 10) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            if let qrImage = VisionOCRService.generateQRCodeImage(from: text, dimension: 180) {
                Image(nsImage: qrImage)
                    .interpolation(.none)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 170, height: 170)
                    .padding(10)
                    .background(Color.white, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            Text("手机扫码打开")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .padding(16)
        .frame(width: 220)
    }

    // MARK: - Conditions & Raw Source

    private var conditionsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("参与条件与限制")
                .font(.headline)

            VStack(alignment: .leading, spacing: 6) {
                ForEach(deal.conditions, id: \.self) { condition in
                    HStack(alignment: .top, spacing: 8) {
                        Text("•")
                            .foregroundStyle(.secondary)
                        Text(condition)
                            .font(.callout)
                            .foregroundStyle(.primary)
                            .textSelection(.enabled)
                    }
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75)
            )
        }
    }

    private var originalSourceSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Text("原始信息与溯源")
                    .font(.headline)
                Spacer()
                Image(systemName: deal.sourceChannelKind.symbolName)
                    .font(.caption)
                    .foregroundStyle(deal.sourceChannelKind.tintColor)
                Text("\(deal.sourceChannelKind.displayName)：\(deal.displaySenderLabel) · \(formattedDate(deal.discoveredAt))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            if !deal.imageFilePaths.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(deal.imageFilePaths, id: \.self) { path in
                            if let image = NSImage(contentsOfFile: path) {
                                Button {
                                    lightboxImagePath = path
                                } label: {
                                    Image(nsImage: image)
                                        .resizable()
                                        .scaledToFill()
                                        .frame(width: 120, height: 90)
                                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                                .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.75)
                                        )
                                }
                                .buttonStyle(.plain)
                                .help("点击查看大图")
                                .contextMenu {
                                    Button("放大查看", systemImage: "arrow.up.left.and.arrow.down.right") {
                                        lightboxImagePath = path
                                    }
                                    Button("复制图片", systemImage: "doc.on.doc") {
                                        NSPasteboard.general.clearContents()
                                        NSPasteboard.general.writeObjects([image])
                                        store.showToast("已复制海报图片")
                                    }
                                    Button("在访达中显示", systemImage: "folder") {
                                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
                                    }
                                }
                            }
                        }
                    }
                }

                if !deal.ocrText.isEmpty {
                    Toggle("查看图片 OCR 识别文字", isOn: $showOCRText)
                        .toggleStyle(.checkbox)
                        .font(.caption)
                }
            }

            let displayedText = showOCRText && !deal.ocrText.isEmpty ? deal.ocrText : deal.rawText
            if !displayedText.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    SelectableTextView(text: displayedText, selectedSnippet: $selectedSnippet)
                        .frame(minHeight: 56, maxHeight: 200)
                        .padding(10)
                        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75)
                        )

                    if !selectedSnippet.isEmpty {
                        GlassEffectContainer(spacing: 8) {
                            HStack(spacing: 8) {
                                Text("已选中 \(selectedSnippet.count) 字")
                                    .font(.caption.weight(.medium))
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 6)
                                    .glassEffect(.regular, in: Capsule())

                                Spacer()

                                Button {
                                    let snippet = selectedSnippet
                                    selectedSnippet = ""
                                    Task {
                                        await store.scanSelectedSnippet(snippet, from: deal)
                                    }
                                } label: {
                                    Label("仅扫描选中文本", systemImage: "text.viewfinder")
                                }
                                .buttonStyle(.glassProminent)
                                .controlSize(.small)
                            }
                        }
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                    }

                    Text("提示：用鼠标划选原文中的某一段，可单独提取为一条新活动或奖励。")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
                .animation(.smooth, value: selectedSnippet.isEmpty)
            }

            if !deal.associatedSources.isEmpty {
                DisclosureGroup(isExpanded: $showAssociatedSources) {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(deal.associatedSources) { src in
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 6) {
                                    Image(systemName: src.sourceChannelKind.symbolName)
                                        .foregroundStyle(src.sourceChannelKind.tintColor)
                                    Text(src.sourceChannelKind.displayName)
                                        .fontWeight(.medium)
                                        .foregroundStyle(src.sourceChannelKind.tintColor)
                                    Text(src.displaySenderLabel)
                                    Spacer()
                                    Text(formattedDate(src.receivedAt))
                                }
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                if !src.rawText.isEmpty {
                                    Text(src.rawText)
                                        .font(.caption)
                                        .lineLimit(3)
                                }
                            }
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
                        }
                    }
                    .padding(.top, 6)
                } label: {
                    Text("关联的重复推送（\(deal.associatedSources.count)）")
                        .font(.callout.weight(.medium))
                }
            }
        }
    }

    private var reanalyzePopoverContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("重新分析此条目")
                .font(.headline)

            Picker("临时切换引擎", selection: $reanalyzeEngineOverride) {
                Text("使用当前默认（\(store.activeEngineLabel)）").tag(AIEngineMode?.none)
                ForEach(AIEngineMode.allCases) { mode in
                    Text(mode.displayName).tag(AIEngineMode?.some(mode))
                }
            }
            .pickerStyle(.menu)

            VStack(alignment: .leading, spacing: 4) {
                Text("补充上下文提示（可选）")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField("例如：这是一个月月刷活动，目标是 20000 元", text: $reanalyzeHint)
                    .textFieldStyle(.roundedBorder)
            }

            HStack {
                Spacer()
                Button("取消") { showReanalyzePopover = false }
                    .buttonStyle(.bordered)
                    .keyboardShortcut(.cancelAction)
                Button("开始重新分析") {
                    let mode = reanalyzeEngineOverride
                    let hint = reanalyzeHint
                    showReanalyzePopover = false
                    Task {
                        await store.reanalyzeDeal(deal, overrideMode: mode, userHint: hint)
                    }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
        .frame(width: 320)
    }

    // MARK: - Helpers

    private var expiryForegroundColor: Color {
        switch deal.expiryUrgency() {
        case .today: .red
        case .soon: .orange
        case .expired: .secondary
        default: .secondary
        }
    }

    private func formattedDate(_ date: Date) -> String {
        Self.timestampFormatter.string(from: date)
    }

    private func formatPlainNumber(_ val: Double) -> String {
        val.truncatingRemainder(dividingBy: 1) == 0 ? String(format: "%.0f", val) : String(format: "%.2f", val)
    }

    private func countdownText(to date: Date) -> String {
        let delta = date.timeIntervalSinceNow
        if delta <= 0 { return "已截止" }
        let hours = Int(delta / 3600)
        if hours < 24 {
            return "剩 \(max(1, hours)) 小时"
        }
        let days = Int(ceil(delta / 86400))
        return "剩 \(days) 天"
    }

    private func copyToPasteboard(_ text: String, entryID: UUID) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        withAnimation(.snappy) {
            copiedEntryID = entryID
        }
        Task {
            try? await Task.sleep(for: .seconds(1.6))
            if copiedEntryID == entryID {
                withAnimation(.snappy) {
                    copiedEntryID = nil
                }
            }
        }
    }
}

/// Sheet for pasting a Bank/Payment/Airline App progress screenshot or text to let AI update campaign progress.
private struct ProgressImportSheet: View {
    @Bindable var store: DealStore
    let deal: DealItem
    @Environment(\.dismiss) private var dismiss

    @State private var inputText = ""
    @State private var imageURLs: [URL] = []
    @State private var isAnalyzing = false
    @State private var isDropTargeted = false
    @State private var parseTask: Task<Void, Never>?
    @State private var errorMessage: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("解析截图 / 文本更新进度")
                        .font(.headline)
                    Text("\(deal.issuerName) · \(deal.title)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)

            Divider()

            if isAnalyzing {
                VStack(spacing: 12) {
                    ProgressView().controlSize(.large)
                    Text("正在用 AI 解析当前活动进度…")
                        .font(.headline)
                    Button("取消") {
                        parseTask?.cancel()
                        parseTask = nil
                        isAnalyzing = false
                    }
                    .buttonStyle(.bordered)
                    .keyboardShortcut(.cancelAction)
                    .padding(.top, 4)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("粘贴银行 App 进度截图或进度文本")
                            .font(.subheadline.weight(.medium))
                        Spacer()
                        Button {
                            pasteFromClipboard()
                        } label: {
                            Label("读取剪贴板", systemImage: "doc.on.clipboard")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Button {
                            chooseImageFiles()
                        } label: {
                            Label("选择截图", systemImage: "photo")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        if !imageURLs.isEmpty {
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 8) {
                                    ForEach(imageURLs, id: \.self) { url in
                                        ZStack(alignment: .topTrailing) {
                                            if let img = NSImage(contentsOf: url) {
                                                Image(nsImage: img)
                                                    .resizable()
                                                    .scaledToFill()
                                                    .frame(width: 84, height: 84)
                                                    .clipShape(RoundedRectangle(cornerRadius: 8))
                                            }
                                            Button {
                                                imageURLs.removeAll(where: { $0 == url })
                                            } label: {
                                                Image(systemName: "xmark.circle.fill")
                                                    .symbolRenderingMode(.palette)
                                                    .foregroundStyle(.white, .black.opacity(0.65))
                                            }
                                            .buttonStyle(.plain)
                                            .offset(x: 4, y: -4)
                                        }
                                        .padding(.top, 4)
                                        .padding(.trailing, 6)
                                    }
                                }
                            }
                        }

                        ZStack(alignment: .topLeading) {
                            if inputText.isEmpty && imageURLs.isEmpty {
                                Text("例如粘贴“本月已累计消费 12,450 元 / 目标 20,000 元”，或直接拖入手机银行进度截图…")
                                    .font(.callout)
                                    .foregroundStyle(.tertiary)
                                    .padding(.top, 6)
                                    .padding(.leading, 4)
                                    .allowsHitTesting(false)
                            }
                            TextEditor(text: $inputText)
                                .font(.callout)
                                .scrollContentBackground(.hidden)
                                .frame(minHeight: imageURLs.isEmpty ? 130 : 70)
                        }
                    }
                    .padding(10)
                    .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10)
                            .strokeBorder(
                                isDropTargeted ? Color.accentColor : Color.primary.opacity(0.12),
                                lineWidth: isDropTargeted ? 2 : 1
                            )
                    )
                    .onDrop(of: [.fileURL, .image, .plainText], isTargeted: $isDropTargeted) { providers in
                        handleDrop(providers: providers)
                    }

                    if let errorMessage {
                        Text(errorMessage)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }

                    Spacer()

                    HStack {
                        Spacer()
                        Button("取消") { dismiss() }
                            .buttonStyle(.bordered)
                            .keyboardShortcut(.cancelAction)
                        Button("解析并更新进度") {
                            runProgressParse()
                        }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                        .disabled(inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && imageURLs.isEmpty)
                    }
                }
                .padding(20)
            }
        }
        .frame(minWidth: 460, idealWidth: 500, minHeight: 380, idealHeight: 430)
        .onAppear {
            // Only preload clipboard if it explicitly contains a screenshot image; avoid dumping unrelated clipboard text.
            let pasteboard = NSPasteboard.general
            if let image = NSImage(pasteboard: pasteboard), let url = store.persistTempImage(image) {
                imageURLs.append(url)
            }
        }
        .onDisappear {
            parseTask?.cancel()
            parseTask = nil
        }
    }

    private func runProgressParse() {
        parseTask?.cancel()
        isAnalyzing = true
        errorMessage = nil
        let text = inputText
        let urls = imageURLs
        parseTask = Task {
            let result = await store.updateCampaignProgressFromInput(deal.id, text: text, imageURLs: urls)
            guard !Task.isCancelled else { return }
            isAnalyzing = false
            parseTask = nil
            switch result {
            case .success:
                dismiss()
            case .failure(let err):
                errorMessage = err.localizedDescription
            }
        }
    }

    private func pasteFromClipboard() {
        let pasteboard = NSPasteboard.general
        var pastedAny = false
        if let image = NSImage(pasteboard: pasteboard), let url = store.persistTempImage(image) {
            if !imageURLs.contains(url) { imageURLs.append(url) }
            pastedAny = true
        }
        if let str = pasteboard.string(forType: .string), !str.isEmpty {
            inputText = inputText.isEmpty ? str : "\(inputText)\n\(str)"
            pastedAny = true
        }
        errorMessage = pastedAny ? nil : "剪贴板中没有可用的图片或文本。"
    }

    private func chooseImageFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.image]
        if panel.runModal() == .OK {
            imageURLs.append(contentsOf: panel.urls)
        }
    }

    private func handleDrop(providers: [NSItemProvider]) -> Bool {
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                    guard let data = item as? Data,
                          let url = URL(dataRepresentation: data, relativeTo: nil) else { return }
                    Task { @MainActor in
                        let ext = url.pathExtension.lowercased()
                        if ["png", "jpg", "jpeg", "heic", "webp", "tiff", "gif"].contains(ext) {
                            if !imageURLs.contains(url) { imageURLs.append(url) }
                        } else if ["txt", "md"].contains(ext), let text = try? String(contentsOf: url, encoding: .utf8) {
                            inputText = inputText.isEmpty ? text : "\(inputText)\n\(text)"
                        }
                    }
                }
            } else if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in
                    guard let data else { return }
                    Task { @MainActor in
                        if let image = NSImage(data: data), let url = store.persistTempImage(image) {
                            if !imageURLs.contains(url) { imageURLs.append(url) }
                        }
                    }
                }
            } else if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
                provider.loadItem(forTypeIdentifier: UTType.plainText.identifier, options: nil) { item, _ in
                    let resolvedText: String?
                    if let text = item as? String {
                        resolvedText = text
                    } else if let data = item as? Data {
                        resolvedText = String(data: data, encoding: .utf8)
                    } else {
                        resolvedText = nil
                    }
                    guard let resolvedText, !resolvedText.isEmpty else { return }
                    Task { @MainActor in
                        inputText = inputText.isEmpty ? resolvedText : "\(inputText)\n\(resolvedText)"
                    }
                }
            }
        }
        return true
    }
}

private struct DealEditSheet: View {
    @Environment(\.dismiss) private var dismiss
    private let originalDeal: DealItem
    @State private var draft: DealItem
    @State private var hasExpireTime: Bool
    @State private var expireDate: Date
    @State private var conditionsText: String
    @State private var campaignRecurrence: CampaignRecurrence
    @State private var campaignUnit: ProgressUnit
    @State private var currentValText: String
    @State private var targetValText: String
    @State private var rewardDesc: String
    @State private var payoutTiming: String

    let onSave: (DealItem, Double?) -> Void

    init(deal: DealItem, onSave: @escaping (DealItem, Double?) -> Void) {
        self.originalDeal = deal
        _draft = State(initialValue: deal)
        _hasExpireTime = State(initialValue: deal.expireTime != nil)
        _expireDate = State(initialValue: deal.expireTime ?? Date().addingTimeInterval(24 * 3600))
        _conditionsText = State(initialValue: deal.conditions.joined(separator: "\n"))

        let c = deal.campaign ?? CampaignDetails(rewardDescription: deal.benefitSummary)
        _campaignRecurrence = State(initialValue: c.recurrence)
        _campaignUnit = State(initialValue: c.progressUnit)
        _currentValText = State(initialValue: c.currentValue > 0 ? Self.formatPlainNumber(c.currentValue) : "")
        _targetValText = State(initialValue: c.targetValue > 0 ? Self.formatPlainNumber(c.targetValue) : "")
        _rewardDesc = State(initialValue: c.rewardDescription)
        _payoutTiming = State(initialValue: c.payoutTiming)
        self.onSave = onSave
    }

    private var canSave: Bool {
        !draft.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !draft.issuerName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("编辑优惠")
                    .font(.headline)
                Spacer()
            }
            .padding()

            Divider()

            Form {
                Picker("形态类型", selection: $draft.offerKind) {
                    ForEach(OfferKind.allCases) { kind in
                        Text(kind.displayName).tag(kind)
                    }
                }
                .pickerStyle(.segmented)

                TextField("机构名称", text: $draft.issuerName)
                Picker("所属分类", selection: $draft.domain) {
                    ForEach(DealDomain.allCases) { domain in
                        Text(domain.displayName).tag(domain)
                    }
                }
                TextField("标题", text: $draft.title)
                TextField("优惠力度摘要", text: $draft.benefitSummary)
                VStack(alignment: .leading, spacing: 6) {
                    TextField("适用地区（留空默认全国，如 安徽 / 苏州 / 香港 / 境外）", text: $draft.regionScope)
                    FlowLayout(spacing: 5, lineSpacing: 4) {
                        ForEach(["全国", "北京", "上海", "广东", "深圳", "广州", "江苏", "苏州", "浙江", "香港", "境外"], id: \.self) { preset in
                            let isSelected = RegionExtractor.normalize(draft.regionScope) == preset
                            Button(preset) {
                                draft.regionScope = preset
                            }
                            .buttonStyle(.plain)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(isSelected ? .white : .secondary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(isSelected ? Color.indigo : Color.secondary.opacity(0.12), in: Capsule())
                        }
                    }
                }

                if draft.offerKind == .campaign {
                    Section("活动周期与进度") {
                        Picker("活动周期", selection: $campaignRecurrence) {
                            ForEach(CampaignRecurrence.allCases) { r in
                                Text(r.displayName).tag(r)
                            }
                        }
                        Picker("进度单位", selection: $campaignUnit) {
                            ForEach(ProgressUnit.allCases) { u in
                                Text(u.displayName(for: draft.domain)).tag(u)
                            }
                        }
                        if campaignUnit != .checklist {
                            TextField("当前进度数值", text: $currentValText)
                            TextField("目标达标数值", text: $targetValText)
                        }
                        TextField("达标奖励内容", text: $rewardDesc)
                        TextField("奖励发放时间 / 规则", text: $payoutTiming)
                    }
                }

                Section("入口与券码") {
                    if draft.actionEntries.isEmpty {
                        Text("暂无核销入口或券码，可点击下方添加。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach($draft.actionEntries) { $entry in
                            VStack(alignment: .leading, spacing: 6) {
                                HStack(spacing: 8) {
                                    Picker("类型", selection: $entry.kind) {
                                        ForEach(ActionEntryKind.allCases, id: \.self) { kind in
                                            Text(kind.displayName).tag(kind)
                                        }
                                    }
                                    .labelsHidden()
                                    .frame(width: 120)

                                    TextField("标签（如 优惠码 / 报名链接）", text: $entry.label)
                                        .textFieldStyle(.roundedBorder)

                                    Button(role: .destructive) {
                                        let idToRemove = entry.id
                                        draft.actionEntries.removeAll { $0.id == idToRemove }
                                    } label: {
                                        Image(systemName: "trash")
                                    }
                                    .buttonStyle(.borderless)
                                    .foregroundStyle(.secondary)
                                    .help("删除此入口")
                                }

                                TextField("内容（券码、口令、链接或步骤）", text: $entry.value)
                                    .textFieldStyle(.roundedBorder)
                            }
                            .padding(.vertical, 3)
                        }
                    }

                    Button {
                        draft.actionEntries.append(ActionEntry(
                            kind: .couponCode,
                            label: "优惠码",
                            value: "",
                            verifiedInSource: true
                        ))
                    } label: {
                        Label("添加入口 / 券码", systemImage: "plus.circle")
                    }
                    .buttonStyle(.borderless)
                }

                Toggle("设置截止时间", isOn: $hasExpireTime)
                if hasExpireTime {
                    DatePicker("截止时间", selection: $expireDate)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("参与条件（每行一条）")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextEditor(text: $conditionsText)
                        .frame(height: 76)
                }
            }
            .formStyle(.grouped)

            Divider()

            HStack {
                if !canSave {
                    Text("请填写机构名称和标题")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
                Spacer()
                Button("取消") { dismiss() }
                    .buttonStyle(.bordered)
                    .keyboardShortcut(.cancelAction)
                Button("保存") {
                    draft.issuerName = draft.issuerName.trimmingCharacters(in: .whitespacesAndNewlines)
                    draft.title = draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
                    draft.regionScope = RegionExtractor.normalize(draft.regionScope)
                    draft.expireTime = hasExpireTime ? expireDate : nil
                    draft.conditions = conditionsText
                        .components(separatedBy: .newlines)
                        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { !$0.isEmpty }
                    draft.actionEntries = draft.actionEntries.compactMap { entry in
                        var cleaned = entry
                        cleaned.label = entry.label.trimmingCharacters(in: .whitespacesAndNewlines)
                        cleaned.value = entry.value.trimmingCharacters(in: .whitespacesAndNewlines)
                        if cleaned.label.isEmpty {
                            cleaned.label = cleaned.kind.displayName
                        }
                        if cleaned.value.isEmpty && cleaned.imagePath == nil {
                            return nil
                        }
                        return cleaned
                    }
                    draft.needsReview = false
                    if draft.offerKind != originalDeal.offerKind {
                        if draft.offerKind == .campaign {
                            draft.lifecycle = .campaign(draft.isDone ? .completed : (draft.isIgnored ? .ignored : .inProgress))
                        } else {
                            draft.lifecycle = .reward(draft.isDone ? .redeemed : (draft.isIgnored ? .ignored : .available))
                        }
                    }

                    var editedCurrentValue: Double?
                    if draft.offerKind == .campaign {
                        var c = draft.campaign ?? CampaignDetails()
                        c.recurrence = campaignRecurrence
                        c.progressUnit = campaignUnit
                        if campaignUnit != .checklist {
                            let curClean = currentValText.replacingOccurrences(of: ",", with: "").trimmingCharacters(in: .whitespaces)
                            let tgtClean = targetValText.replacingOccurrences(of: ",", with: "").trimmingCharacters(in: .whitespaces)
                            if let parsedCur = Double(curClean) {
                                let clampedCur = max(0, parsedCur)
                                let previousVal = originalDeal.campaign?.currentValue ?? 0
                                let hasLedger = originalDeal.campaign?.progressEvents.isEmpty == false
                                if hasLedger && abs(clampedCur - previousVal) > 0.0001 {
                                    editedCurrentValue = clampedCur
                                }
                                c.currentValue = clampedCur
                            }
                            if let parsedTgt = Double(tgtClean) {
                                c.targetValue = max(0, parsedTgt)
                            }
                        }
                        c.rewardDescription = rewardDesc
                        c.payoutTiming = payoutTiming
                        draft.campaign = c
                    } else {
                        draft.campaign = nil
                    }
                    onSave(draft, editedCurrentValue)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(!canSave)
            }
            .padding()
        }
        .frame(minWidth: 500, idealWidth: 520, minHeight: 540, idealHeight: 620)
    }

    private static func formatPlainNumber(_ val: Double) -> String {
        val.truncatingRemainder(dividingBy: 1) == 0 ? String(format: "%.0f", val) : String(format: "%.2f", val)
    }
}
