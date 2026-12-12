import AppKit
import DealRadarCore
import SwiftUI

struct DealListView: View {
    @Bindable var store: DealStore

    private var showsEarningsStrip: Bool {
        (store.selectedDestination == .activeCampaigns || store.selectedDestination == .completed)
            && store.totalRecordedEarningsCNY > 0
    }

    private var hideCompletedEffective: Bool {
        store.hideCompletedInOverview && (store.selectedDestination == .allDeals || store.isIssuerDestination)
    }

    private var hasActiveListFilters: Bool {
        store.sourceFilter != nil
            || store.regionFilter.isActive
            || hideCompletedEffective
    }

    var body: some View {
        VStack(spacing: 0) {
            WorkspaceBannerStack(store: store)

            if showsEarningsStrip {
                HStack(spacing: 8) {
                    Image(systemName: "yensign.circle.fill")
                        .foregroundStyle(.green)
                        .font(.callout)
                    Text("历史累计实得收益")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    if store.completedCyclesCount > 0 {
                        Text("· \(store.completedCyclesCount) 期")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                            .monospacedDigit()
                    }
                    Spacer()
                    Text(String(format: "¥%.0f", store.totalRecordedEarningsCNY))
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(.green)
                        .monospacedDigit()
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color.green.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .padding(.horizontal, 12)
                .padding(.top, 8)
                .padding(.bottom, store.supportsOfferKindFilter ? 2 : 6)
            }

            if store.supportsOfferKindFilter {
                Picker("类型", selection: $store.offerKindFilter) {
                    Text("全部").tag(OfferKind?.none)
                    Text("活动").tag(OfferKind?.some(.campaign))
                    Text("奖励").tag(OfferKind?.some(.reward))
                }
                .pickerStyle(.segmented)
                .controlSize(.small)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            }

            if hasActiveListFilters {
                activeFilterStrip
            }

            Group {
                if store.dealSummaries.isEmpty {
                    emptyStateView
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List(selection: Binding(
                        get: { store.selectedDealID },
                        set: { store.selectDeal($0) }
                    )) {
                        ForEach(store.dealSummaries) { deal in
                            DealListRow(
                                deal: deal,
                                onMarkUsed: { store.markDealAsUsed(deal.id) },
                                onRestoreUnused: { store.restoreDealToActive(deal.id) },
                                onIgnore: { store.markDealAsIgnored(deal.id) },
                                onDelete: { store.deleteDeal(deal.id) },
                                onCopyCode: { code in
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(code, forType: .string)
                                    store.showToast("已复制：\(code)")
                                }
                            )
                            .tag(deal.id)
                        }
                    }
                    .listStyle(.inset)
                }
            }
        }
        .navigationTitle(store.selectedDestination.title)
        .searchable(text: $store.searchQuery, placement: .toolbar, prompt: "搜索机构、活动、奖励或券码")
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                regionFilterMenu

                Menu {
                    Picker("排序方式", selection: $store.sortOrder) {
                        ForEach(DealSortOrder.allCases) { order in
                            Text(order.displayName).tag(order)
                        }
                    }
                    Divider()
                    Picker("来源渠道", selection: $store.sourceFilter) {
                        Text("全部来源").tag(DealSourceFilter?.none)
                        ForEach(DealSourceFilter.allCases) { filter in
                            Text(filter.displayName).tag(DealSourceFilter?.some(filter))
                        }
                    }
                    if store.selectedDestination == .allDeals || store.isIssuerDestination {
                        Divider()
                        Toggle("隐藏已完成 / 已使用", isOn: $store.hideCompletedInOverview)
                    }
                } label: {
                    let hasActiveFilter = store.sourceFilter != nil || hideCompletedEffective
                    Label("筛选", systemImage: hasActiveFilter ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                }
                .help("排序与来源筛选")

                Button {
                    store.showRescanSheet = true
                } label: {
                    Label("重扫", systemImage: "arrow.clockwise")
                }
                .help("按时间范围重新扫描信息 (⌘R)")

                Button {
                    store.openBlankQuickImport()
                } label: {
                    Label("新建录入", systemImage: "plus")
                }
                .help("手动录入或拖入海报（按 ⌘⇧V 直接粘贴剪贴板）")
            }
        }
    }

    private var regionFilterMenu: some View {
        Menu {
            Button {
                store.regionFilter = .all
            } label: {
                if store.regionFilter == .all {
                    Label("全部地区", systemImage: "checkmark")
                } else {
                    Text("全部地区")
                }
            }

            Button {
                store.regionFilter = .nationalOnly
            } label: {
                if store.regionFilter == .nationalOnly {
                    Label("仅全国通用", systemImage: "checkmark")
                } else {
                    Text("仅全国通用")
                }
            }

            if let activeName = store.regionFilter.selectedRegionName {
                Divider()
                Toggle("同时包含全国通用优惠", isOn: Binding(
                    get: { store.regionFilter.includesNational },
                    set: { includeNat in
                        store.regionFilter = .region(name: activeName, includeNational: includeNat)
                    }
                ))
            }

            if !store.availableRegionCounts.isEmpty {
                Divider()
                ForEach(store.availableRegionCounts) { item in
                    let isSelected = store.regionFilter.selectedRegionName == item.regionScope
                    let includeNat = store.regionFilter.includesNational
                    Button {
                        store.regionFilter = .region(name: item.regionScope, includeNational: includeNat)
                    } label: {
                        let label = "\(item.regionScope)（\(item.activeCount)）"
                        if isSelected {
                            Label(label, systemImage: "checkmark")
                        } else {
                            Text(label)
                        }
                    }
                }
            }
        } label: {
            Label(
                store.regionFilter.isActive ? store.regionFilter.displayLabel : "地区",
                systemImage: store.regionFilter.isActive ? "mappin.circle.fill" : "mappin.and.ellipse"
            )
        }
        .help("按适用地区筛选（未注明地区的优惠默认归为全国）")
    }

    private var activeFilterStrip: some View {
        HStack(spacing: 6) {
            FlowLayout(spacing: 5, lineSpacing: 4) {
                if let source = store.sourceFilter {
                    dismissibleChip(source.displayName, icon: source.symbolName, tint: .accentColor) {
                        store.sourceFilter = nil
                    }
                }
                if store.regionFilter.isActive {
                    dismissibleChip(store.regionFilter.displayLabel, icon: "mappin.and.ellipse", tint: .indigo) {
                        store.regionFilter = .all
                    }
                }
                if hideCompletedEffective {
                    dismissibleChip("仅未完成", icon: "eye.slash", tint: .secondary) {
                        store.hideCompletedInOverview = false
                    }
                }
            }
            Spacer(minLength: 4)
            Text("\(store.dealSummaries.count) 条")
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .monospacedDigit()
                .fixedSize()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Color.primary.opacity(0.03))
        .overlay(alignment: .bottom) {
            Divider().opacity(0.5)
        }
    }

    private func dismissibleChip(_ label: String, icon: String, tint: Color, onRemove: @escaping () -> Void) -> some View {
        Button(action: onRemove) {
            HStack(spacing: 3) {
                Image(systemName: icon)
                    .font(.system(size: 9, weight: .semibold))
                Text(label)
                    .lineLimit(1)
                Image(systemName: "xmark")
                    .font(.system(size: 8, weight: .bold))
                    .opacity(0.75)
            }
            .font(.caption2.weight(.medium))
            .foregroundStyle(tint)
            .padding(.horizontal, 7)
            .padding(.vertical, 2.5)
            .background(tint.opacity(0.12), in: Capsule())
        }
        .buttonStyle(.plain)
        .help("点击移除筛选")
    }

    @ViewBuilder
    private var emptyStateView: some View {
        if !store.searchQuery.isEmpty || store.sourceFilter != nil || store.regionFilter.isActive || (store.supportsOfferKindFilter && store.offerKindFilter != nil) || hideCompletedEffective {
            ContentUnavailableView {
                Label("无匹配结果", systemImage: "magnifyingglass")
            } description: {
                Text("尝试更换关键词，或清除当前的筛选条件。")
            } actions: {
                Button("清除筛选") {
                    store.searchQuery = ""
                    store.sourceFilter = nil
                    store.regionFilter = .all
                    store.offerKindFilter = nil
                    store.hideCompletedInOverview = false
                }
                .buttonStyle(.glass)
            }
        } else if store.selectedDestination == .completed {
            ContentUnavailableView(
                "暂无已完成 / 已使用记录",
                systemImage: "checkmark.circle",
                description: Text("标为「已完成」的活动和「已使用」的奖励会归档在这里，不再提醒打扰。")
            )
        } else if store.selectedDestination == .expired {
            ContentUnavailableView(
                "暂无已过期优惠",
                systemImage: "archivebox",
                description: Text("已超过截止时间的历史优惠会自动归类到这里，可在设置中一键清空。")
            )
        } else if store.selectedDestination == .activeCampaigns {
            ContentUnavailableView(
                "暂无进行中活动",
                systemImage: "flag.2.crossed",
                description: Text("需要刷卡达标、周期参与的活动会整理在这里，方便追踪进度与奖励发放。")
            )
        } else if store.selectedDestination == .expiringSoon {
            ContentUnavailableView(
                "近期无临期优惠",
                systemImage: "clock",
                description: Text("48 小时内到期的待领奖励和活动会显示在这里。")
            )
        } else if !store.hasAnyDeals {
            ContentUnavailableView {
                Label("暂无识别到的优惠", systemImage: "building.columns")
            } description: {
                Text("当前专注银行、卡组织、各类支付平台及航司的活动与奖励。可回扫历史信息，或按 ⌘⇧V 粘贴文案与海报。")
            } actions: {
                if store.permissionStatus == .authorized {
                    Button("扫描最近 7 天信息") {
                        let now = Date()
                        let start = Calendar.current.date(byAdding: .day, value: -7, to: now) ?? now
                        store.startManualRescan(from: start, to: now, mode: .unscannedAndFailed)
                    }
                    .buttonStyle(.glassProminent)
                }
                Button("粘贴文本或海报") {
                    store.openQuickImportFromClipboard()
                }
                .buttonStyle(.glass)
            }
        } else {
            ContentUnavailableView(
                "当前视图暂无内容",
                systemImage: "tray",
                description: Text("已开启后台监控，命中新活动或奖励会自动整理到这里。")
            )
        }
    }
}

private struct DealListRow: View {
    let deal: DealSummaryRow
    let onMarkUsed: () -> Void
    let onRestoreUnused: () -> Void
    let onIgnore: () -> Void
    let onDelete: () -> Void
    let onCopyCode: (String) -> Void

    @State private var isHovered = false

    var body: some View {
        let isActive = deal.isActionable && !deal.isEffectivelyExpired()
        let hasCampaignStage = deal.offerKind == .campaign && deal.campaignLifecycle != nil
        let showReviewPill = !hasCampaignStage && deal.needsReview && isActive
        let showPendingMatches = deal.pendingMatchCount > 0
        let hasSecondaryPills = hasCampaignStage || showReviewPill || showPendingMatches

        VStack(alignment: .leading, spacing: 5) {
            // Row 1: Clean issuer header + expiry badge or hover actions (never crushed at 300pt width)
            HStack(alignment: .center, spacing: 6) {
                if !deal.isRead && isActive {
                    Circle()
                        .fill(Color.accentColor)
                        .frame(width: 6, height: 6)
                }

                IssuerBrandBadge(issuerName: deal.issuerName, domain: deal.domain, size: 18)

                Text(deal.issuerName)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                Spacer(minLength: 4)

                if isHovered && isActive {
                    HStack(spacing: 6) {
                        Button(action: onMarkUsed) {
                            Label(deal.offerKind == .campaign ? "完成" : "已使用", systemImage: "checkmark.circle.fill")
                                .font(.caption2.weight(.medium))
                        }
                        .buttonStyle(.borderless)
                        .foregroundStyle(.green)
                        .help(deal.offerKind == .campaign ? "标为已完成，不再提醒" : "标为已使用，不再提醒")

                        Button(action: onIgnore) {
                            Image(systemName: "eye.slash")
                                .font(.caption)
                        }
                        .buttonStyle(.borderless)
                        .foregroundStyle(.secondary)
                        .help("忽略")
                    }
                    .fixedSize()
                } else if deal.isDone {
                    Label(deal.offerKind == .campaign ? "已完成" : "已使用", systemImage: "checkmark.circle.fill")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.green)
                        .fixedSize()
                } else {
                    ExpiryBadge(urgency: deal.expiryUrgency(), rawTimeText: deal.rawTimeText)
                        .fixedSize()
                }
            }
            .frame(height: 18)

            Text(deal.title)
                .font(.headline)
                .foregroundStyle(isActive ? .primary : .secondary)
                .strikethrough(deal.isDone, color: .secondary.opacity(0.6))
                .lineLimit(2)

            // Secondary pills in their own compact wrapping row so Row 1 stays spacious
            if hasSecondaryPills {
                FlowLayout(spacing: 5, lineSpacing: 4) {
                    if deal.offerKind == .campaign, let stage = deal.campaignLifecycle {
                        let rec = deal.recurrence ?? .oneTime
                        Text(rec == .oneTime ? stage.displayName : "\(rec.displayName) · \(stage.displayName)")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(stageColor(stage))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(stageColor(stage).opacity(0.14), in: Capsule())
                            .lineLimit(1)
                    }
                    if showReviewPill {
                        Text("待核对")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.orange)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(Color.orange.opacity(0.14), in: Capsule())
                            .lineLimit(1)
                    }
                    if showPendingMatches {
                        Text("\(deal.pendingMatchCount) 笔待确认")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.orange)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(Color.orange.opacity(0.14), in: Capsule())
                            .lineLimit(1)
                    }
                }
            }

            if deal.offerKind == .campaign, deal.effectiveTarget > 0, (deal.progressUnit ?? .checklist) != .checklist {
                HStack(spacing: 8) {
                    ProgressView(value: deal.progressFraction)
                        .progressViewStyle(.linear)
                        .controlSize(.mini)
                    Text(deal.progressSummaryText)
                        .font(.caption2)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            } else if let subtitle = summaryLine {
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            HStack(spacing: 5) {
                let channel = deal.sourceChannelKind
                Image(systemName: channel.symbolName)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(channel.tintColor)
                Text(deal.displaySenderLabel)
                    .lineLimit(1)
                    .foregroundStyle(.secondary)
                if deal.associatedSourceCount > 0 {
                    Text("+\(deal.associatedSourceCount)")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 0.5)
                        .background(Color.secondary.opacity(0.12), in: Capsule())
                        .monospacedDigit()
                        .fixedSize()
                }
                if deal.isRegionalScope {
                    RegionScopeBadge(regionScope: deal.regionScope, compact: true)
                }
                Spacer(minLength: 4)
                Text(deal.discoveredAt, format: .relative(presentation: .named))
                    .lineLimit(1)
                    .fixedSize()
            }
            .font(.caption2)
            .foregroundStyle(.tertiary)
        }
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, minHeight: 72, alignment: .topLeading)
        .fixedSize(horizontal: false, vertical: true)
        .contentShape(Rectangle())
        .onHover { hovering in
            isHovered = hovering
        }
        .contextMenu {
            if let code = deal.primaryCodeValue, !code.isEmpty {
                Button("复制券码", systemImage: "doc.on.doc") {
                    onCopyCode(code)
                }
            }
            if let url = deal.primaryLaunchURL {
                Button("打开链接", systemImage: "safari") {
                    NSWorkspace.shared.open(url)
                }
            }
            if deal.primaryCodeValue != nil || deal.primaryLaunchURL != nil {
                Divider()
            }
            if isActive {
                Button(deal.offerKind == .campaign ? "标为已完成" : "标为已使用", systemImage: "checkmark.circle.fill", action: onMarkUsed)
                Button("忽略", systemImage: "eye.slash", action: onIgnore)
            } else {
                Button("恢复为待处理", systemImage: "arrow.uturn.backward.circle", action: onRestoreUnused)
            }
            Divider()
            Button("删除", systemImage: "trash", role: .destructive, action: onDelete)
        }
    }

    private var summaryLine: String? {
        if !deal.benefitSummary.isEmpty {
            return deal.benefitSummary
        }
        return deal.firstCondition.isEmpty ? nil : deal.firstCondition
    }

    private func stageColor(_ stage: CampaignLifecycle) -> Color {
        switch stage {
        case .pendingEnrollment: .orange
        case .inProgress: .accentColor
        case .awaitingPayout: .purple
        case .completed: .green
        case .ignored: .secondary
        }
    }
}
