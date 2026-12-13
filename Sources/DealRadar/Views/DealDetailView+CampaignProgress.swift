import AppKit
import DealRadarCore
import SwiftUI

extension DealDetailView {
    // MARK: - Campaign Progress Tracking

    var campaignProgressSection: some View {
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

    var campaignRewardSection: some View {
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
}
