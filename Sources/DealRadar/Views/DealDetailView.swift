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

    @State var showAIReasoning = false
    @State var showOCRText = false
    @State var showAssociatedSources = false
    @State var showProgressHistory = false
    @State var showAllPeriodEvents = false
    @State var editingCutoffEventID: UUID?
    @State var cutoffPickerDate: Date = Date()
    @State var showAutoMatchRulesEditor = false
    @State var ruleCardLast4Text = ""
    @State var ruleMinAmountText = ""
    @State var showCompletedCycles = false
    @State var pendingDeleteCycle: CampaignCycleRecord?
    @State var showNextPeriodPopover = false
    @State var cycleEarnedAmountText = ""
    @State var cycleEarnedSummaryText = ""
    @State var cycleNoteText = ""
    @State var selectedSnippet = ""
    @State var copiedEntryID: UUID?
    @State var qrPopoverEntryID: UUID?
    @State var lightboxImagePath: String?
    @State var showEditSheet = false
    @State var showManualProgressPopover = false
    @State var showProgressImportSheet = false
    @State var showReanalyzePopover = false
    @State var reanalyzeHint = ""
    @State var reanalyzeEngineOverride: AIEngineMode?

    @State var progressInputMode: Int = 0 // 0 = set exact, 1 = add delta
    @State var progressNumberText: String = ""
    @State var progressNoteText: String = ""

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

                if !deal.conditions.isEmpty || deal.effectiveRuleSpec.hasStructuredSummary {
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
        VStack(alignment: .leading, spacing: 14) {
            // Row 1: Calm two-side identity bar (institution left, status + offer-kind switcher right)
            HStack(alignment: .center, spacing: 10) {
                HStack(spacing: 7) {
                    IssuerBrandBadge(issuerName: deal.issuerName, domain: deal.domain, size: 24)

                    Text(deal.issuerName)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    Text("·")
                        .foregroundStyle(.tertiary)

                    Text(deal.domain.displayName)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                HStack(spacing: 6) {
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
                }
            }

            // Row 2: Focal title + framed benefit callout
            Text(deal.title)
                .font(.title2.weight(.bold))
                .lineSpacing(2)
                .textSelection(.enabled)

            if !deal.benefitSummary.isEmpty {
                HStack(spacing: 9) {
                    Image(systemName: deal.offerKind == .campaign ? "flag.fill" : "gift.fill")
                        .foregroundStyle(Color.accentColor)
                    Text(deal.benefitSummary)
                        .font(.headline)
                        .monospacedDigit()
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 13)
                .padding(.vertical, 10)
                .background(Color.accentColor.opacity(0.09), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .strokeBorder(Color.accentColor.opacity(0.20), lineWidth: 0.75)
                )
            }

            // Row 3: Compact metadata strip (region + channel source + timing)
            FlowLayout(spacing: 8, lineSpacing: 6) {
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

    // MARK: - Helpers

    private var expiryForegroundColor: Color {
        switch deal.expiryUrgency() {
        case .today: .red
        case .soon: .orange
        case .expired: .secondary
        default: .secondary
        }
    }

    func formattedDate(_ date: Date) -> String {
        Self.timestampFormatter.string(from: date)
    }

    func formatPlainNumber(_ val: Double) -> String {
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

    func copyToPasteboard(_ text: String, entryID: UUID) {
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
