import DealRadarCore
import SwiftUI

/// Inline institution sub-space switcher (`优惠 / 跟踪 / 卡片权益`, or `优惠 / 跟踪` for airlines).
public struct InstitutionSpaceSwitcherView: View {
    @Bindable var store: WorkspaceStore

    public init(store: WorkspaceStore) {
        self.store = store
    }

    public var body: some View {
        let tabs: [PrimarySpace] = store.isSelectedInstitutionAirline
            ? [.discovery, .tracking]
            : [.discovery, .tracking, .wallet]

        HStack(spacing: 8) {
            if let key = store.selectedInstitutionKey, let name = store.selectedInstitutionName {
                IssuerMarkView(issuer: key, size: 20)
                Text(name)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            Picker("机构视图", selection: $store.institutionSpace) {
                ForEach(tabs) { tab in
                    Text(tab.institutionTabTitle).tag(tab)
                }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .frame(maxWidth: store.isSelectedInstitutionAirline ? 140 : 210)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color.secondary.opacity(0.05))
    }
}

/// Three-line Discovery offer row led by concrete benefit, with changeHistory pill & right-click context menu.
public struct DiscoveryOfferRowView: View {
    let summary: OfferSummary
    let store: WorkspaceStore?
    let onEdit: (() -> Void)?

    public init(
        summary: OfferSummary,
        store: WorkspaceStore? = nil,
        onEdit: (() -> Void)? = nil
    ) {
        self.summary = summary
        self.store = store
        self.onEdit = onEdit
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            // Line 1: Institution + discreet saved/tracked marks + eligibility status
            HStack(spacing: 6) {
                IssuerMarkView(issuer: summary.offer.issuer, size: 22)
                Text(summary.offer.issuer)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                if summary.offer.isFavorite {
                    Image(systemName: "star.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .accessibilityLabel("已收藏")
                }
                if summary.isTracked {
                    SemanticTag("跟踪中", tone: .accent)
                }
                if summary.offer.isManual {
                    SemanticTag("手动", tone: .neutral)
                }

                Spacer(minLength: 4)
                FitStatusBadge(status: summary.fitStatus)
            }

            // Line 2: Concrete value including caps/limits (benefit-first hierarchy)
            Text(summary.offer.benefit)
                .font(.headline)
                .foregroundStyle(.primary)
                .monospacedDigit()
                .fixedSize(horizontal: false, vertical: true)

            // Line 3: Critical condition + change annotation + imminent action deadline
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(summary.conditionSummary.isEmpty ? summary.offer.title : summary.conditionSummary)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if let latestChange = summary.offer.changeHistory.last {
                    SemanticTag(offerFieldChangeLabel(latestChange), systemImage: "arrow.triangle.2.circlepath", tone: .accent)
                }
                Spacer(minLength: 4)
                Text(summary.deadlineDisplay)
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(summary.openOccurrence?.canConfirmNow == true ? Color.orange : Color.secondary)
                    .monospacedDigit()
            }
        }
        .padding(.vertical, 4)
        .contextMenu {
            if let store {
                Button {
                    _ = store.toggleFavorite(offerId: summary.id)
                } label: {
                    Label(summary.offer.isFavorite ? "取消收藏" : "收藏", systemImage: summary.offer.isFavorite ? "star.slash" : "star")
                }

                Button {
                    _ = store.toggleTracking(offerId: summary.id)
                } label: {
                    Label(summary.isTracked ? "停止跟踪" : "加入跟踪", systemImage: summary.isTracked ? "xmark.circle" : "calendar.badge.plus")
                }

                if let onEdit {
                    Button {
                        onEdit()
                    } label: {
                        Label("编辑字段…", systemImage: "pencil")
                    }
                }

                Menu("调整资格判断") {
                    Button("恢复自动判断") { try? store.setFitOverride(offerId: summary.id, override: nil) }
                    Button("手动标为适用") { try? store.setFitOverride(offerId: summary.id, override: .eligible) }
                    Button("手动标为不适用") { try? store.setFitOverride(offerId: summary.id, override: .ineligible) }
                }

                Divider()

                Button {
                    _ = try? store.setOfferDismissed(offerId: summary.id, dismissed: true)
                } label: {
                    Label("不感兴趣（隐藏单条）", systemImage: "eye.slash")
                }

                Button {
                    _ = try? store.ignoreSeries(for: summary.id)
                } label: {
                    Label("永久忽略此系列", systemImage: "nosign")
                }

                Divider()

                Button(role: .destructive) {
                    _ = try? store.softDeleteOffer(id: summary.id)
                } label: {
                    Label("移入回收站", systemImage: "trash")
                }
            }
        }
    }
}

/// Discovery list controls: scope switcher, sort order, 4-dimension filter popover, active tokens, and non-jumping arrival banner.
public struct DiscoveryFilterHeaderView: View {
    @Bindable var store: WorkspaceStore
    @State private var showFilterPopover = false

    public init(store: WorkspaceStore) {
        self.store = store
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if store.selectedInstitutionKey == nil {
                Picker("范围", selection: $store.discoveryScope) {
                    ForEach(DiscoveryScope.allCases) { item in
                        Text(item.title).tag(item)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
            }

            HStack(spacing: 8) {
                Menu {
                    ForEach(DiscoverySortOrder.allCases) { order in
                        Button {
                            store.sortOrder = order
                        } label: {
                            if store.sortOrder == order {
                                Label(order.title, systemImage: "checkmark")
                            } else {
                                Text(order.title)
                            }
                        }
                    }
                } label: {
                    Label(store.sortOrder.title, systemImage: "arrow.up.arrow.down")
                        .font(.caption)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()

                Spacer(minLength: 4)

                Button {
                    showFilterPopover.toggle()
                } label: {
                    Label(
                        store.hasActiveDiscoveryFilters ? "筛选（已启用）" : "筛选",
                        systemImage: store.hasActiveDiscoveryFilters ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle"
                    )
                    .font(.caption.weight(.medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .tint(store.hasActiveDiscoveryFilters ? .accentColor : .secondary)
                .popover(isPresented: $showFilterPopover, arrowEdge: .bottom) {
                    DiscoveryFourDimFilterPopover(store: store, onClose: { showFilterPopover = false })
                        .frame(width: 340)
                }
            }

            if store.hasActiveDiscoveryFilters {
                activeFilterTokensBar
            }

            if store.pendingNewArrivalOfferId != nil {
                HStack(spacing: 8) {
                    Image(systemName: "sparkles")
                        .foregroundStyle(Color.accentColor)
                    Text("有新活动到达")
                        .font(.caption.weight(.medium))
                    Spacer()
                    Button("查看新活动") {
                        store.acknowledgeNewArrival(jumpToOffer: true)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.mini)
                    Button {
                        store.acknowledgeNewArrival(jumpToOffer: false)
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption2)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color.accentColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private var activeFilterTokensBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                if let fit = store.selectedFitFilter {
                    filterToken("资格：\(fit.rawValue)") { store.selectedFitFilter = nil }
                }
                if store.includeIneligible && store.selectedFitFilter != .ineligible {
                    filterToken("含不适用") { store.includeIneligible = false }
                }
                if let issuerKey = store.selectedIssuerFilter {
                    let name = IssuerRegistry.allIssuers.first(where: { $0.key == issuerKey })?.canonicalName ?? issuerKey
                    filterToken("机构：\(name)") { store.selectedIssuerFilter = nil }
                }
                if let cat = store.selectedCategoryFilter {
                    filterToken("类别：\(offerCategoryDisplay(cat))") { store.selectedCategoryFilter = nil }
                }
                if store.favoriteOnlyFilter {
                    filterToken("仅看收藏") { store.favoriteOnlyFilter = false }
                }
                Button("重置") {
                    store.resetDiscoveryFilters()
                }
                .font(.caption2)
                .buttonStyle(.borderless)
            }
        }
    }

    private func filterToken(_ text: String, onRemove: @escaping () -> Void) -> some View {
        HStack(spacing: 4) {
            Text(text)
                .font(.caption2.weight(.medium))
            Button(action: onRemove) {
                Image(systemName: "xmark.circle.fill")
                    .font(.caption2)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(Color.accentColor.opacity(0.12), in: Capsule())
    }
}

/// 4-Dimension Filter Popover (Eligibility, Institution, 5 Categories, Favorites-only).
private struct DiscoveryFourDimFilterPopover: View {
    @Bindable var store: WorkspaceStore
    let onClose: () -> Void

    private let filterIssuers = ["cmb", "bocom", "ccb", "icbc", "wechatpay", "cathaypacific"]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("筛选发现（4 维组合）")
                    .font(.headline)
                Spacer()
                Button("重置") {
                    store.resetDiscoveryFilters()
                }
                .buttonStyle(.borderless)
                .font(.caption)
            }

            // 1. Fit status
            VStack(alignment: .leading, spacing: 6) {
                Text("资格")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                HStack(spacing: 6) {
                    fitChip("默认", isSelected: store.selectedFitFilter == nil && !store.includeIneligible) {
                        store.selectedFitFilter = nil
                        store.includeIneligible = false
                    }
                    fitChip("适用", isSelected: store.selectedFitFilter == .eligible) {
                        store.selectedFitFilter = .eligible
                        store.includeIneligible = false
                    }
                    fitChip("待定", isSelected: store.selectedFitFilter == .pending) {
                        store.selectedFitFilter = .pending
                        store.includeIneligible = false
                    }
                    fitChip("不适用", isSelected: store.selectedFitFilter == .ineligible) {
                        store.selectedFitFilter = .ineligible
                        store.includeIneligible = true
                    }
                }
                Toggle("默认流同时显示不适用活动", isOn: $store.includeIneligible)
                    .font(.caption)
                    .controlSize(.small)
            }

            // 2. Institution
            VStack(alignment: .leading, spacing: 6) {
                Text("机构")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 84), spacing: 6)], spacing: 6) {
                    ForEach(filterIssuers, id: \.self) { key in
                        let name = IssuerRegistry.allIssuers.first(where: { $0.key == key })?.canonicalName ?? key
                        Button {
                            store.selectedIssuerFilter = (store.selectedIssuerFilter == key) ? nil : key
                        } label: {
                            Text(name)
                                .font(.caption)
                                .lineLimit(1)
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .tint(store.selectedIssuerFilter == key ? .accentColor : .secondary)
                    }
                }
            }

            // 3. 5 Categories
            VStack(alignment: .leading, spacing: 6) {
                Text("类别")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 84), spacing: 6)], spacing: 6) {
                    ForEach(OfferCategory.allCases, id: \.self) { cat in
                        Button {
                            store.selectedCategoryFilter = (store.selectedCategoryFilter == cat) ? nil : cat
                        } label: {
                            Text(offerCategoryDisplay(cat))
                                .font(.caption)
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .tint(store.selectedCategoryFilter == cat ? .accentColor : .secondary)
                    }
                }
            }

            // 4. Favorites only
            Toggle("仅看收藏（保留已收藏不适用，隐藏已过期）", isOn: $store.favoriteOnlyFilter)
                .font(.caption)
                .controlSize(.small)

            Divider()

            HStack {
                Text("匹配 \(store.filteredDiscoveryOffers().count) 条活动")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                Spacer()
                Button("完成") {
                    onClose()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
        }
        .padding(14)
    }

    private func fitChip(_ label: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(label, action: action)
            .buttonStyle(.bordered)
            .controlSize(.small)
            .tint(isSelected ? .accentColor : .secondary)
    }
}

/// Offer Detail reading view with non-occluding bottom action footer, clickable evidence highlighting,
/// poster zoom sheet, field editing with non-reverting AI unlock, notes, fit override, merge/split, and reprocess.
public struct OfferDetailView: View {
    let store: WorkspaceStore
    let offerId: String

    @State private var showOfficialEvidence = true
    @State private var highlightedEvidenceKeys: Set<String> = []
    @State private var entryPreviewAlert: OfferEntry?
    @State private var errorMessage: String?

    @State private var showEditSheet = false
    @State private var showNotesSheet = false
    @State private var showMergeSplitSheet = false
    @State private var showPosterSheet = false
    @State private var showReminderSheet = false

    public init(store: WorkspaceStore, offerId: String) {
        self.store = store
        self.offerId = offerId
    }

    public var body: some View {
        Group {
            if let detail = store.offerDetail(offerId: offerId) {
                VStack(spacing: 0) {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 14) {
                            headerSection(detail)
                            if let occurrence = detail.openOccurrence {
                                openOccurrenceCard(occurrence)
                            }
                            eligibilitySection(detail)
                            if let summary = detail.offer.aiSummaryMarkdown, !summary.isEmpty {
                                QuietCard {
                                    HStack(spacing: 6) {
                                        Image(systemName: "sparkles")
                                            .font(.caption)
                                            .foregroundStyle(Color.accentColor)
                                        Text("本机 AI 总结")
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(.secondary)
                                    }
                                    Text(summary)
                                        .font(.footnote)
                                        .foregroundStyle(.primary)
                                        .textSelection(.enabled)
                                }
                            }
                            if let notes = detail.userNotes, !notes.isEmpty {
                                notesCard(notes)
                            }
                            rulesAndEntriesSection(detail)
                            posterPreviewCard(detail)
                            evidenceSection(detail)
                        }
                        .padding(16)
                    }

                    Divider()

                    // Fixed non-occluding bottom action bar
                    bottomActionFooter(detail)
                }
                .navigationTitle(detail.offer.title)
                .sheet(isPresented: $showEditSheet) {
                    OfferEditWithLockSheet(store: store, detail: detail)
                }
                .sheet(isPresented: $showNotesSheet) {
                    OfferNotesSheet(store: store, detail: detail)
                }
                .sheet(isPresented: $showMergeSplitSheet) {
                    OfferMergeSplitSheet(store: store, detail: detail)
                }
                .sheet(isPresented: $showPosterSheet) {
                    OfferPosterZoomSheet(detail: detail, posterURL: store.posterImageURL(for: detail.offer))
                }
                .sheet(isPresented: $showReminderSheet) {
                    TrackingReminderSheet(store: store, offerId: detail.offer.id)
                }
            } else {
                ContentUnavailableView(
                    "请选择活动",
                    systemImage: "sparkles",
                    description: Text("在列表中点选一项活动以查看资格、细则与跟踪操作。")
                )
            }
        }
        .sheet(isPresented: Binding(
            get: { entryPreviewAlert != nil },
            set: { if !$0 { entryPreviewAlert = nil } }
        )) {
            if let entry = entryPreviewAlert {
                EntryLinkSheet(entry: entry, campaignTitle: store.offerDetail(offerId: offerId)?.offer.title)
            }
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

    private func headerSection(_ detail: OfferDetailProjection) -> some View {
        QuietCard {
            HStack(spacing: 8) {
                IssuerMarkView(issuer: detail.offer.issuer, size: 28)
                Text(detail.offer.issuer)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
                SemanticTag(offerCategoryDisplay(detail.offer.category), tone: .neutral)
                if !detail.lockedFieldKeys.isEmpty {
                    SemanticTag("已锁定 \(detail.lockedFieldKeys.count) 项", systemImage: "lock.fill", tone: .accent)
                }
                Spacer()
                FitStatusBadge(status: detail.fitStatus)
            }

            Text(detail.offer.benefit)
                .font(.title3.weight(.semibold))
                .monospacedDigit()

            Text(detail.offer.title)
                .font(.subheadline)
                .foregroundStyle(.secondary)

            HStack(spacing: 12) {
                Label(detail.periodDisplay, systemImage: "calendar")
                Label(detail.deadlineDisplay, systemImage: "clock")
                if detail.isTracked {
                    Label(reminderLevelDisplay(detail.reminderLevel), systemImage: "bell")
                }
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
            .monospacedDigit()

            if !detail.changeHistory.isEmpty {
                Divider()
                VStack(alignment: .leading, spacing: 4) {
                    Text("条款变更记录")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.accentColor)
                    ForEach(detail.changeHistory, id: \.self) { change in
                        HStack(spacing: 6) {
                            Image(systemName: "arrow.triangle.2.circlepath")
                                .font(.caption2)
                                .foregroundStyle(Color.accentColor)
                            Text(offerFieldChangeLabel(change))
                                .font(.caption)
                                .monospacedDigit()
                            Spacer()
                            Text(String(change.changedAt.prefix(10)))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                    }
                }
            }
        }
    }

    private func openOccurrenceCard(_ occurrence: OpenOccurrenceSummary) -> some View {
        QuietCard {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("本期场次：\(occurrence.periodLabel)")
                        .font(.subheadline.weight(.semibold))
                    Text(
                        occurrence.canConfirmNow
                            ? "已跟踪且开放报名（\(occurrence.deadlineLabel)）"
                            : "已记录本期报名，后续场次保持独立"
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                Spacer()
                if occurrence.canConfirmNow {
                    Button("记录本期报名") {
                        do {
                            _ = try store.confirmOpenOccurrence(identity: occurrence.identity)
                        } catch {
                            errorMessage = error.localizedDescription
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.green)
                } else {
                    SemanticTag("已报名", systemImage: "checkmark", tone: .positive)
                }
            }
        }
    }

    private func eligibilitySection(_ detail: OfferDetailProjection) -> some View {
        QuietCard {
            HStack {
                Text("资格判断")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Menu("调整资格") {
                    Button("恢复自动判断") { try? store.setFitOverride(offerId: detail.id, override: nil) }
                    Button("手动标为适用") { try? store.setFitOverride(offerId: detail.id, override: .eligible) }
                    Button("手动标为不适用") { try? store.setFitOverride(offerId: detail.id, override: .ineligible) }
                }
                .menuStyle(.borderlessButton)
                .font(.caption)
            }
            LabeledContent("匹配卡片", value: detail.matchedHoldingsSummary)
                .font(.subheadline)
            Text(detail.eligibilityExplanation)
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private func notesCard(_ notes: String) -> some View {
        QuietCard {
            HStack {
                Label("个人备注", systemImage: "note.text")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Button("编辑") { showNotesSheet = true }
                    .buttonStyle(.borderless)
                    .font(.caption)
            }
            Text(notes)
                .font(.footnote)
                .foregroundStyle(.primary)
        }
    }

    private func rulesAndEntriesSection(_ detail: OfferDetailProjection) -> some View {
        QuietCard {
            Text("规则与入口")
                .font(.subheadline.weight(.semibold))

            if !detail.conditionSummary.isEmpty {
                LabeledContent("关键条件", value: detail.conditionSummary)
                    .font(.footnote)
            }
            if let cadence = detail.offer.cadence {
                LabeledContent("参与频次", value: cadence)
                    .font(.footnote)
            }
            if let path = detail.offer.path {
                LabeledContent("参与路径", value: path)
                    .font(.footnote)
            }

            if !detail.offer.entries.isEmpty {
                Divider()
                ForEach(detail.offer.entries, id: \.self) { entry in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            EntrySplitActionControl(
                                entry: entry,
                                prominent: false,
                                compact: false,
                                onCopied: { message, url in
                                    store.showToast(message, openURL: url)
                                },
                                onOpenPoster: { showPosterSheet = true }
                            )
                            Spacer()
                            Button("详情") {
                                entryPreviewAlert = entry
                            }
                            .buttonStyle(.borderless)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }
                        Text(entry.value)
                            .font(.system(.caption2, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                }
            }
        }
    }

    private func posterPreviewCard(_ detail: OfferDetailProjection) -> some View {
        QuietCard {
            HStack(spacing: 12) {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [Color.accentColor.opacity(0.18), Color.orange.opacity(0.16)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(width: 68, height: 48)
                    .overlay {
                        VStack(spacing: 2) {
                            IssuerMarkView(issuer: detail.offer.issuer, size: 20)
                            Text("海报")
                                .font(.system(size: 9, weight: .medium))
                                .foregroundStyle(.secondary)
                        }
                    }

                VStack(alignment: .leading, spacing: 3) {
                    Text("活动海报 / 原图缩略")
                        .font(.subheadline.weight(.medium))
                    Text("点击查看大图、关键字段标注与原始文字摘录")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Button("放大查看") {
                    showPosterSheet = true
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
    }

    private func evidenceSection(_ detail: OfferDetailProjection) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if !detail.officialEvidence.isEmpty {
                QuietCard {
                    DisclosureGroup("官方原文（点击段落高亮核对 · \(detail.officialEvidence.count) 条）", isExpanded: $showOfficialEvidence) {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(detail.officialEvidence, id: \.dedupKey) { item in
                                let isHighlighted = highlightedEvidenceKeys.contains(item.dedupKey)
                                Button {
                                    if isHighlighted {
                                        highlightedEvidenceKeys.remove(item.dedupKey)
                                    } else {
                                        highlightedEvidenceKeys.insert(item.dedupKey)
                                    }
                                } label: {
                                    VStack(alignment: .leading, spacing: 4) {
                                        HStack {
                                            Text(item.blockId ?? "B1")
                                                .font(.caption2.monospaced().weight(.semibold))
                                                .foregroundStyle(isHighlighted ? Color.accentColor : .secondary)
                                            Text(String(item.observedAt.prefix(10)))
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                                .monospacedDigit()
                                            Spacer()
                                            if isHighlighted {
                                                SemanticTag("已高亮", tone: .accent)
                                            }
                                        }
                                        Text(item.note)
                                            .font(.footnote)
                                            .foregroundStyle(.primary)
                                            .multilineTextAlignment(.leading)
                                    }
                                    .padding(8)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(
                                        isHighlighted ? Color.accentColor.opacity(0.12) : Color.secondary.opacity(0.05),
                                        in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.top, 6)
                    }
                    .font(.subheadline.weight(.medium))
                }
            }

            if !detail.communityEvidence.isEmpty {
                QuietCard {
                    HStack(spacing: 6) {
                        Image(systemName: "bubble.left.and.bubble.right")
                            .foregroundStyle(.orange)
                        Text("社区反馈 · 非官方")
                            .font(.subheadline.weight(.semibold))
                    }
                    ForEach(detail.communityEvidence, id: \.dedupKey) { item in
                        VStack(alignment: .leading, spacing: 2) {
                            if let speaker = item.speaker {
                                Text(speaker)
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(.secondary)
                            }
                            Text(item.note)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }

    private func bottomActionFooter(_ detail: OfferDetailProjection) -> some View {
        HStack(spacing: 10) {
            if let primaryEntry = detail.offer.entries.first {
                EntrySplitActionControl(
                    entry: primaryEntry,
                    prominent: true,
                    compact: false,
                    onCopied: { message, url in
                        store.showToast(message, openURL: url)
                    },
                    onOpenPoster: { showPosterSheet = true }
                )
            }

            Button {
                _ = store.toggleTracking(offerId: detail.offer.id)
            } label: {
                Label(
                    detail.isTracked ? "停止跟踪" : "加入跟踪",
                    systemImage: detail.isTracked ? "checkmark.circle.fill" : "plus.circle"
                )
            }
            .buttonStyle(.bordered)
            .tint(detail.isTracked ? .secondary : .accentColor)

            Button {
                _ = store.toggleFavorite(offerId: detail.offer.id)
            } label: {
                Label(
                    detail.offer.isFavorite ? "已收藏" : "收藏",
                    systemImage: detail.offer.isFavorite ? "star.fill" : "star"
                )
            }
            .buttonStyle(.bordered)

            if detail.isTracked {
                Button {
                    showReminderSheet = true
                } label: {
                    Label("提醒", systemImage: "bell")
                }
                .buttonStyle(.bordered)
            }

            Spacer()

            Button {
                showNotesSheet = true
            } label: {
                Label("备注", systemImage: "note.text")
            }
            .buttonStyle(.bordered)

            Button {
                showEditSheet = true
            } label: {
                Label("编辑", systemImage: "pencil")
            }
            .buttonStyle(.bordered)

            Menu {
                if store.runtime != nil {
                    Button("生成本机 AI 总结") {
                        Task {
                            do {
                                _ = try await store.generateRealAISummary(for: detail.id)
                            } catch {
                                errorMessage = error.localizedDescription
                            }
                        }
                    }
                }
                Button("合并 / 拆分来源…") { showMergeSplitSheet = true }
                Button("重新分析原始来源") { store.requeueOfferSources(offerId: detail.id) }
                Divider()
                Button("不感兴趣（隐藏单条）") {
                    _ = try? store.setOfferDismissed(offerId: detail.id, dismissed: true)
                }
                Button("永久忽略此系列") {
                    _ = try? store.ignoreSeries(for: detail.id)
                }
                Divider()
                Button("移入回收站", role: .destructive) {
                    _ = try? store.softDeleteOffer(id: detail.id)
                }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.bar)
    }
}

// MARK: - Offer Detail Sheets

private struct OfferEditWithLockSheet: View {
    let store: WorkspaceStore
    let detail: OfferDetailProjection
    @Environment(\.dismiss) private var dismiss

    @State private var title: String
    @State private var benefit: String
    @State private var deadline: String
    @State private var cadence: String
    @State private var path: String
    @State private var errorMessage: String?

    init(store: WorkspaceStore, detail: OfferDetailProjection) {
        self.store = store
        self.detail = detail
        _title = State(initialValue: detail.offer.title)
        _benefit = State(initialValue: detail.offer.benefit)
        _deadline = State(initialValue: detail.offer.deadline ?? "")
        _cadence = State(initialValue: detail.offer.cadence ?? "")
        _path = State(initialValue: detail.offer.path ?? "")
    }

    var body: some View {
        let liveDetail = store.offerDetail(offerId: detail.id) ?? detail
        VStack(alignment: .leading, spacing: 14) {
            Text("编辑活动字段与 AI 锁定")
                .font(.headline)

            Text("修改后将锁定该字段。")
                .font(.caption)
                .foregroundStyle(.secondary)

            Form {
                lockableField("活动名称", key: "title", locked: liveDetail.lockedFieldKeys.contains("title"), text: $title)
                lockableField("优惠收益", key: "benefit", locked: liveDetail.lockedFieldKeys.contains("benefit"), text: $benefit)
                lockableField("截止日期", key: "deadline", locked: liveDetail.lockedFieldKeys.contains("deadline"), text: $deadline)
                lockableField("参与频次", key: "cadence", locked: liveDetail.lockedFieldKeys.contains("cadence"), text: $cadence)
                lockableField("参与路径", key: "path", locked: liveDetail.lockedFieldKeys.contains("path"), text: $path)
            }
            .formStyle(.grouped)

            if let errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            HStack {
                Spacer()
                Button("取消") { dismiss() }
                Button("保存修改") {
                    var patch = OfferFieldPatch()
                    if title != liveDetail.offer.title { patch.title = title }
                    if benefit != liveDetail.offer.benefit { patch.benefit = benefit }
                    let normDeadline = deadline.trimmingCharacters(in: .whitespacesAndNewlines)
                    if (normDeadline.isEmpty ? nil : normDeadline) != liveDetail.offer.deadline {
                        patch.deadline = .some(normDeadline.isEmpty ? nil : normDeadline)
                    }
                    let normCadence = cadence.trimmingCharacters(in: .whitespacesAndNewlines)
                    if (normCadence.isEmpty ? nil : normCadence) != liveDetail.offer.cadence {
                        patch.cadence = .some(normCadence.isEmpty ? nil : normCadence)
                    }
                    let normPath = path.trimmingCharacters(in: .whitespacesAndNewlines)
                    if (normPath.isEmpty ? nil : normPath) != liveDetail.offer.path {
                        patch.path = .some(normPath.isEmpty ? nil : normPath)
                    }
                    do {
                        try store.updateOfferFields(offerId: liveDetail.id, patch: patch)
                        dismiss()
                    } catch {
                        errorMessage = error.localizedDescription
                    }
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(18)
        .frame(width: 480)
    }

    private func lockableField(_ label: String, key: String, locked: Bool, text: Binding<String>) -> some View {
        HStack(spacing: 8) {
            TextField(label, text: text)
            if locked {
                Button {
                    do {
                        try store.unlockOfferField(offerId: detail.id, fieldKey: key)
                    } catch {
                        errorMessage = error.localizedDescription
                    }
                } label: {
                    Label("解锁", systemImage: "lock.open")
                        .font(.caption)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("解除锁定后保留当前值，允许后续分析更新")
            }
        }
    }
}

private struct OfferNotesSheet: View {
    let store: WorkspaceStore
    let detail: OfferDetailProjection
    @Environment(\.dismiss) private var dismiss
    @State private var notes: String

    init(store: WorkspaceStore, detail: OfferDetailProjection) {
        self.store = store
        self.detail = detail
        _notes = State(initialValue: detail.userNotes ?? "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("个人备注 · \(detail.offer.title)")
                .font(.headline)
            TextEditor(text: $notes)
                .font(.body)
                .scrollContentBackground(.hidden)
                .frame(minHeight: 120)
                .padding(8)
                .background(Color.secondary.opacity(0.065), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            HStack {
                Spacer()
                Button("取消") { dismiss() }
                Button("保存") {
                    try? store.updateUserNotes(offerId: detail.id, notes: notes)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(18)
        .frame(width: 420)
    }
}

private struct OfferMergeSplitSheet: View {
    let store: WorkspaceStore
    let detail: OfferDetailProjection
    @Environment(\.dismiss) private var dismiss

    @State private var mergeTargetId: String = ""
    @State private var selectedSplitSourceIds: Set<String> = []
    @State private var splitTitle: String = ""
    @State private var errorMessage: String?

    var body: some View {
        let mergeCandidates = store.activeOffers.filter { $0.id != detail.id }
        let distinctSourceIds = Array(Set(detail.offer.evidence.map(\.sourceId))).sorted()

        VStack(alignment: .leading, spacing: 14) {
            Text("合并重复活动 / 拆分来源")
                .font(.headline)

            QuietCard {
                Text("吸收合并到另一条活动")
                    .font(.subheadline.weight(.semibold))
                Picker("合并目标", selection: $mergeTargetId) {
                    Text("选择目标活动…").tag("")
                    ForEach(mergeCandidates, id: \.id) { cand in
                        Text("\(cand.issuer) · \(cand.title)").tag(cand.id)
                    }
                }
                Button("将当前活动合并到目标") {
                    do {
                        try store.mergeOffer(sourceOfferId: detail.id, into: mergeTargetId)
                        dismiss()
                    } catch {
                        errorMessage = error.localizedDescription
                    }
                }
                .disabled(mergeTargetId.isEmpty)
                .buttonStyle(.bordered)
            }

            QuietCard {
                Text("从当前活动拆分部分来源")
                    .font(.subheadline.weight(.semibold))
                if distinctSourceIds.count < 2 {
                    Text("当前活动仅包含 1 条来源，无法拆分。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text("勾选需要拆出成为独立活动的来源（至少保留 1 条在原活动）：")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    ForEach(distinctSourceIds, id: \.self) { sid in
                        let note = detail.offer.evidence.first(where: { $0.sourceId == sid })?.note ?? sid
                        Toggle(isOn: Binding(
                            get: { selectedSplitSourceIds.contains(sid) },
                            set: { on in
                                if on { selectedSplitSourceIds.insert(sid) } else { selectedSplitSourceIds.remove(sid) }
                            }
                        )) {
                            Text("\(sid)：\(note)")
                                .font(.caption)
                                .lineLimit(2)
                        }
                    }
                    TextField("拆出后的新活动标题（选填）", text: $splitTitle)
                        .textFieldStyle(.roundedBorder)
                    Button("拆分为独立活动") {
                        do {
                            _ = try store.splitOfferEvidence(
                                offerId: detail.id,
                                sourceIds: selectedSplitSourceIds,
                                newTitle: splitTitle,
                                newBenefit: nil
                            )
                            dismiss()
                        } catch {
                            errorMessage = error.localizedDescription
                        }
                    }
                    .disabled(selectedSplitSourceIds.isEmpty || selectedSplitSourceIds.count >= distinctSourceIds.count)
                    .buttonStyle(.borderedProminent)
                }
            }

            if let errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            HStack {
                Spacer()
                Button("关闭") { dismiss() }
            }
        }
        .padding(18)
        .frame(width: 480)
    }
}

private struct OfferPosterZoomSheet: View {
    let detail: OfferDetailProjection
    let posterURL: URL?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                IssuerMarkView(issuer: detail.offer.issuer, size: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text(detail.offer.title)
                        .font(.headline)
                    Text("\(detail.offer.issuer) · 本地海报预览")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("关闭") { dismiss() }
            }

            #if canImport(AppKit)
            if let posterURL, let nsImage = NSImage(contentsOf: posterURL) {
                ScrollView([.horizontal, .vertical]) {
                    Image(nsImage: nsImage)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: 460, maxHeight: 420)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .frame(maxHeight: 420)
            } else {
                fallbackPosterCard
            }
            #else
            fallbackPosterCard
            #endif

            if let firstOfficial = detail.officialEvidence.first {
                Text("原文摘录：\(firstOfficial.note)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(20)
        .frame(width: 500)
    }

    private var fallbackPosterCard: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [Color.accentColor.opacity(0.14), Color.orange.opacity(0.14)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .frame(height: 260)

            VStack(spacing: 12) {
                IssuerMarkView(issuer: detail.offer.issuer, size: 48)
                Text(detail.offer.benefit)
                    .font(.title2.weight(.bold))
                    .multilineTextAlignment(.center)
                Text(detail.conditionSummary)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                SemanticTag(detail.deadlineDisplay, systemImage: "clock", tone: .warning)
            }
            .padding(24)
        }
    }
}
