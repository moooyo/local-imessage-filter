import DealRadarCore
import SwiftUI
#if canImport(AppKit)
import AppKit
#endif

/// Full-width institution sub-space switcher (`优惠 | 跟踪 | 卡片权益`, or `优惠 | 跟踪` for airlines).
public struct InstitutionSpaceSwitcherView: View {
    @Bindable var store: WorkspaceStore

    public init(store: WorkspaceStore) {
        self.store = store
    }

    public var body: some View {
        let spaces: [PrimarySpace] = store.isSelectedInstitutionAirline
            ? [.discovery, .tracking]
            : [.discovery, .tracking, .wallet]

        DRSegmentedControl(selection: $store.institutionSpace, options: spaces, fillsWidth: true) {
            $0.institutionTabTitle
        }
        .accessibilityLabel("机构子空间")
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 2)
    }
}

/// Clean 3-line benefit-led Discovery row (no inline hover action clutter; actions live in context menu & detail).
public struct DiscoveryOfferRowView: View {
    let summary: OfferSummary
    let store: WorkspaceStore?
    let isSelected: Bool
    let showDateInMeta: Bool
    let onSelect: (() -> Void)?
    let onEdit: (() -> Void)?

    @State private var isHovered = false
    @State private var confirmIgnoreSeries = false
    @State private var confirmDelete = false
    @State private var errorMessage: String?

    public init(
        summary: OfferSummary,
        store: WorkspaceStore? = nil,
        isSelected: Bool = false,
        showDateInMeta: Bool = false,
        onSelect: (() -> Void)? = nil,
        onEdit: (() -> Void)? = nil
    ) {
        self.summary = summary
        self.store = store
        self.isSelected = isSelected
        self.showDateInMeta = showDateInMeta
        self.onSelect = onSelect
        self.onEdit = onEdit
    }

    public var body: some View {
        HStack(alignment: .top, spacing: 11) {
            IssuerMarkView(issuer: summary.offer.issuer, size: 31)
                .padding(.top, 2)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(IssuerRegistry.canonicalName(for: summary.offer.issuer))
                        .font(DRFont.footnote)
                        .foregroundStyle(DRColor.dim)
                        .lineLimit(1)

                    Spacer(minLength: 4)

                    if showDateInMeta {
                        Text(shortDate(summary.offer.publishedAt))
                            .font(DRFont.caption)
                            .foregroundStyle(DRColor.dim)
                            .monospacedDigit()
                    }

                    if summary.offer.isFavorite {
                        Image(systemName: "star.fill")
                            .font(DRFont.caption)
                            .foregroundStyle(DRColor.accent)
                            .accessibilityLabel("已收藏")
                    }

                    if summary.isTracked {
                        Image(systemName: "calendar.badge.checkmark")
                            .font(DRFont.caption)
                            .foregroundStyle(DRColor.accent)
                            .accessibilityLabel("已跟踪")
                    }
                }

                Text(summary.offer.benefit)
                    .font(DRFont.rowTitle)
                    .foregroundStyle(DRColor.ink)
                    .lineLimit(2)
                    .monospacedDigit()

                HStack(spacing: 0) {
                    if summary.fitStatus != .eligible {
                        Text("\(summary.fitStatus.rawValue) · ")
                            .foregroundStyle(DRColor.gold)
                            .fontWeight(.medium)
                            .layoutPriority(1)
                    }
                    Text(summary.conditionSummary.isEmpty ? summary.offer.title : summary.conditionSummary)
                        .foregroundStyle(DRColor.dim)
                    if !summary.deadlineDisplay.isEmpty && summary.deadlineDisplay != "长期有效" {
                        Text(" · \(summary.deadlineDisplay)")
                            .foregroundStyle(DRColor.dim)
                            .layoutPriority(1)
                    }
                }
                .font(DRFont.footnote)
                .lineLimit(1)

                if let latestChange = summary.offer.changeHistory.last {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.triangle.2.circlepath")
                            .font(DRFont.micro)
                        Text(offerFieldChangeLabel(latestChange))
                            .lineLimit(1)
                    }
                    .font(DRFont.caption.weight(.medium))
                    .foregroundStyle(DRColor.plum)
                    .padding(.top, 2)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(
            isSelected ? DRColor.tint : (isHovered ? DRColor.hover : .clear),
            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(isSelected ? DRColor.accent.opacity(0.24) : .clear, lineWidth: 1)
        )
        .contentShape(Rectangle())
        .onTapGesture {
            onSelect?()
        }
        .onHover { isHovered = $0 }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("discovery.offer.\(summary.id)")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .contextMenu {
            if let store {
                Button {
                    _ = store.toggleFavorite(offerId: summary.id)
                } label: {
                    Label(summary.offer.isFavorite ? "取消收藏" : "收藏活动", systemImage: summary.offer.isFavorite ? "star.slash" : "star")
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
                    Button("恢复自动判断") { perform { try store.setFitOverride(offerId: summary.id, override: nil) } }
                    Button("手动标为适用") { perform { try store.setFitOverride(offerId: summary.id, override: .eligible) } }
                    Button("手动标为不适用") { perform { try store.setFitOverride(offerId: summary.id, override: .ineligible) } }
                }

                Divider()

                Button {
                    perform { _ = try store.setOfferDismissed(offerId: summary.id, dismissed: true) }
                } label: {
                    Label("不感兴趣（隐藏单条）", systemImage: "eye.slash")
                }

                Button {
                    confirmIgnoreSeries = true
                } label: {
                    Label("永久忽略此系列", systemImage: "nosign")
                }

                Divider()

                Button(role: .destructive) {
                    confirmDelete = true
                } label: {
                    Label("移入回收站", systemImage: "trash")
                }
            }
        }
        .confirmationDialog("永久忽略此系列？", isPresented: $confirmIgnoreSeries, titleVisibility: .visible) {
            if let store {
                Button("永久忽略系列", role: .destructive) {
                    perform { _ = try store.ignoreSeries(for: summary.id) }
                }
            }
        } message: {
            Text("后续同系列活动将不再出现在发现中，可在设置恢复。")
        }
        .confirmationDialog("移入回收站？", isPresented: $confirmDelete, titleVisibility: .visible) {
            if let store {
                Button("移入回收站", role: .destructive) {
                    perform { _ = try store.softDeleteOffer(id: summary.id) }
                }
            }
        } message: {
            Text("30 天内可在回收站恢复。")
        }
        .alert("操作未完成", isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("确定", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private func perform(_ action: () throws -> Void) {
        do { try action() } catch { errorMessage = error.localizedDescription }
    }

    private func shortDate(_ iso: String) -> String {
        guard iso.count >= 10 else { return iso }
        let start = iso.index(iso.startIndex, offsetBy: 5)
        let end = iso.index(iso.startIndex, offsetBy: 10)
        return String(iso[start..<end]).replacingOccurrences(of: "-", with: "/")
    }
}

/// Discovery list header: native segmented scope (collapses to a compact Favorites toggle inside Institution view to avoid stacked segmented bars, F15).
public struct DiscoveryFilterHeaderView: View {
    @Bindable var store: WorkspaceStore
    @State private var showFilterSheet = false

    public init(store: WorkspaceStore) {
        self.store = store
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                if store.activeSpace == .cardApply {
                    Text("新办卡 · 新开户 · 新注册会员")
                        .font(DRFont.caption)
                        .foregroundStyle(DRColor.dim)
                        .lineLimit(1)
                } else if store.selectedInstitutionKey == nil {
                    DRSegmentedControl(selection: $store.discoveryScope, options: DiscoveryScope.allCases) {
                        $0.title
                    }
                    .fixedSize()
                    .accessibilityLabel("发现范围")
                } else {
                    let isFav = store.discoveryScope == .favorites
                    Button {
                        store.discoveryScope = isFav ? .discovery : .favorites
                    } label: {
                        Label("仅看收藏", systemImage: isFav ? "star.fill" : "star")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .tint(isFav ? DRColor.accent : nil)
                    .accessibilityAddTraits(isFav ? .isSelected : [])
                }

                Spacer()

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
                    Label(store.sortOrder.title, systemImage: store.sortOrder == .byTime ? "clock" : "building.columns")
                        .font(DRFont.footnote.weight(.medium))
                }
                .controlSize(.small)

                CircularIconButton(
                    systemImage: "slider.horizontal.3",
                    isActive: store.hasActiveDiscoveryFilters,
                    help: "4 维筛选（资格、机构、类别、收藏）",
                    size: 28
                ) {
                    showFilterSheet = true
                }
                .sheet(isPresented: $showFilterSheet) {
                    DiscoveryFilterSheetView(store: store)
                }
            }

            if store.hasActiveDiscoveryFilters {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        if store.discoveryFitMode != .defaultRelevant {
                            activeFilterToken(store.discoveryFitMode.title) { store.discoveryFitMode = .defaultRelevant }
                        }
                        ForEach(Array(store.selectedIssuerFilters).sorted(), id: \.self) { key in
                            let label = key == WorkspacePaymentGrouping.otherPaymentPlatformKey
                                ? "其他支付平台"
                                : (IssuerRegistry.allIssuers.first(where: { $0.key == key })?.canonicalName ?? key)
                            activeFilterToken(label) { store.selectedIssuerFilters.remove(key) }
                        }
                        ForEach(Array(store.selectedCategoryFilters).sorted(by: { $0.rawValue < $1.rawValue }), id: \.self) { cat in
                            activeFilterToken(offerCategoryDisplay(cat)) { store.selectedCategoryFilters.remove(cat) }
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 8)
    }

    private func activeFilterToken(_ label: String, onRemove: @escaping () -> Void) -> some View {
        Button(action: onRemove) {
            HStack(spacing: 4) {
                Text(label)
                Image(systemName: "xmark")
                    .font(DRFont.micro.weight(.bold))
            }
            .font(DRFont.caption.weight(.medium))
            .foregroundStyle(DRColor.accent)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(DRColor.tint, in: Capsule())
        }
        .buttonStyle(.plain)
    }
}

/// 4-Dimension Discovery filter sheet with single-line institution pills (F7) and native Liquid Glass sheet chrome (D4A).
public struct DiscoveryFilterSheetView: View {
    @Bindable var store: WorkspaceStore
    @Environment(\.dismiss) private var dismiss

    private var institutionOptions: [(key: String, name: String)] {
        let base = IssuerRegistry.allIssuers.filter { issuer in
            issuer.domain == .bank || issuer.domain == .airline || WorkspacePaymentGrouping.sidebarPaymentKeys.contains(issuer.key)
        }
        var seen = Set(base.map(\.key))
        var options = base.map { ($0.key, $0.canonicalName) }
        if !store.isSyntheticPreview {
            for group in store.institutionGroups() {
                for item in group.items where item.key != WorkspacePaymentGrouping.otherPaymentPlatformKey {
                    if seen.insert(item.key).inserted {
                        options.append((item.key, item.name))
                    }
                }
            }
        }
        options.append((WorkspacePaymentGrouping.otherPaymentPlatformKey, "其他支付平台"))
        return options
    }

    public init(store: WorkspaceStore) {
        self.store = store
    }

    public var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("筛选发现")
                    .font(DRFont.sheetTitle)
                    .foregroundStyle(DRColor.ink)
                Spacer()
            }
            .padding(.horizontal, 20)
            .padding(.top, 18)
            .padding(.bottom, 10)

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    EditorialSectionHeading("资格")
                    VStack(spacing: 2) {
                        ForEach(DiscoveryFitMode.allCases) { mode in
                            let on = store.discoveryFitMode == mode
                            Button {
                                store.discoveryFitMode = mode
                            } label: {
                                HStack {
                                    Text(mode.title)
                                        .font(DRFont.callout.weight(on ? .semibold : .regular))
                                        .foregroundStyle(on ? DRColor.accent : DRColor.ink)
                                    Spacer()
                                    if on {
                                        Image(systemName: "checkmark")
                                            .font(DRFont.footnoteStrong)
                                            .foregroundStyle(DRColor.accent)
                                    }
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .background(on ? DRColor.tint : .clear, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    EditorialSectionHeading("机构（可多选）")
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 118), spacing: 7)], alignment: .leading, spacing: 7) {
                        ForEach(institutionOptions, id: \.key) { inst in
                            let on = store.selectedIssuerFilters.contains(inst.key)
                            filterPill(inst.name, isSelected: on) {
                                if on {
                                    store.selectedIssuerFilters.remove(inst.key)
                                } else {
                                    store.selectedIssuerFilters.insert(inst.key)
                                }
                            }
                        }
                    }

                    EditorialSectionHeading("类别（可多选）")
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 100), spacing: 7)], alignment: .leading, spacing: 7) {
                        ForEach(OfferCategory.allCases, id: \.self) { cat in
                            let on = store.selectedCategoryFilters.contains(cat)
                            filterPill(offerCategoryDisplay(cat), isSelected: on) {
                                if on {
                                    store.selectedCategoryFilters.remove(cat)
                                } else {
                                    store.selectedCategoryFilters.insert(cat)
                                }
                            }
                        }
                    }

                    if store.activeSpace != .cardApply {
                        EditorialSectionHeading("收藏范围")
                        Toggle(isOn: Binding(
                            get: { store.discoveryScope == .favorites },
                            set: { store.discoveryScope = $0 ? .favorites : .discovery }
                        )) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("仅看收藏")
                                    .font(DRFont.callout.weight(.medium))
                                    .foregroundStyle(DRColor.ink)
                                Text(store.discoveryScope == .favorites
                                     ? "已开启 · 隐藏已过期，保留已收藏不适用项"
                                     : "当前显示全部发现活动")
                                    .font(DRFont.caption)
                                    .foregroundStyle(DRColor.dim)
                            }
                        }
                        .toggleStyle(.switch)
                        .padding(12)
                        .drElevatedCard(cornerRadius: 11)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 22)
            }
            .scrollEdgeEffectStyle(.soft, for: .top)
            .scrollEdgeEffectStyle(.soft, for: .bottom)

            SheetFooterBar(leading: {
                Button("重置条件") {
                    store.discoveryScope = .discovery
                    store.resetDiscoveryFilters()
                }
                .buttonStyle(.bordered)
                .disabled(!store.hasActiveDiscoveryFilters && store.discoveryScope == .discovery)
            }) {
                Button("查看 \(store.filteredDiscoveryOffers().count) 项") {
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
        }
        .frame(width: 460, height: 540)
    }

    private func filterPill(_ title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(DRFont.footnote.weight(isSelected ? .semibold : .regular))
                .foregroundStyle(isSelected ? DRColor.accent : DRColor.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.9)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 7)
                .padding(.horizontal, 8)
                .background(isSelected ? DRColor.tint : DRColor.page, in: Capsule())
                .overlay(
                    Capsule()
                        .strokeBorder(isSelected ? DRColor.accent.opacity(0.45) : DRColor.cardBorder, lineWidth: 0.75)
                )
        }
        .buttonStyle(.plain)
    }
}

/// Editorial Offer Detail view with floating Liquid Glass action dock (D2A) and elevated dark-mode cards (D5A).
public struct OfferDetailView: View {
    let store: WorkspaceStore
    let offerId: String
    @Environment(\.isCompactDetail) private var isCompact
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var showOfficialEvidence = false
    @State private var showCommunityEvidence = false
    @State private var showNotesSection = false
    @State private var showMaterialsSection = false
    @State private var showAutoFitReason = false
    @State private var highlightedFact: OfferRuleFact?
    @State private var showFitSheet = false
    @State private var showEditSheet = false
    @State private var showNotesSheet = false
    @State private var showMergeSplitSheet = false
    @State private var showPosterSheet = false
    @State private var showReminderSheet = false
    @State private var displayedSummary: DisplayedSummary?
    @State private var isGeneratingSummary = false
    @State private var inspectOriginalAfterSummary = false
    @State private var confirmIgnoreSeries = false
    @State private var confirmDeleteOffer = false
    @State private var entryPreviewSheet: OfferEntry?
    @State private var contextSheetTarget: SourceContextSheetTarget?
    @State private var openingWxDBSourceId: String?
    @State private var errorMessage: String?

    private struct SourceContextSheetTarget: Identifiable {
        let id: String
        let sourceId: String
        let evidenceNote: String
    }

    public init(store: WorkspaceStore, offerId: String) {
        self.store = store
        self.offerId = offerId
    }

    public var body: some View {
        Group {
            if let detail = store.offerDetail(offerId: offerId) {
                VStack(spacing: 0) {
                    ScrollViewReader { proxy in
                        ScrollView {
                            VStack(alignment: .leading, spacing: 0) {
                                recordHeader(detail)

                                offerHeadlines(detail)

                                matchboxSection(detail)
                                    .padding(.top, 16)

                                if detail.isTracked {
                                    trackedQuickStrip(detail)
                                        .padding(.top, 10)
                                }

                                ruleFactList(detail, proxy: proxy)

                                if let posterURL = store.posterImageURL(for: detail.offer) {
                                    realPosterPreviewRow(detail: detail, posterURL: posterURL)
                                        .padding(.top, 12)
                                }

                                detailDisclosures(detail)
                            }
                            .padding(.horizontal, isCompact ? 16 : 30)
                            .padding(.top, 20)
                            .padding(.bottom, 28)
                        }
                        .scrollEdgeEffectStyle(.soft, for: .top)
                        .scrollEdgeEffectStyle(.soft, for: .bottom)
                        .sheet(item: $displayedSummary, onDismiss: {
                            if inspectOriginalAfterSummary {
                                inspectOriginalAfterSummary = false
                                inspectOriginal(proxy)
                            }
                        }) { summary in
                            OfferAISummarySheet(markdown: summary.markdown, hasOriginal: !detail.officialEvidence.isEmpty) {
                                inspectOriginalAfterSummary = true
                                displayedSummary = nil
                            }
                        }

                        bottomActionFooter(detail) {
                            inspectOriginal(proxy)
                        }
                    }
                }
                .background(DRColor.paper)
                .sheet(isPresented: $showFitSheet) {
                    OfferFitSheet(detail: detail) { override in
                        perform { try store.setFitOverride(offerId: detail.id, override: override) }
                        showFitSheet = false
                    }
                }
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
                .confirmationDialog("永久忽略此系列？", isPresented: $confirmIgnoreSeries, titleVisibility: .visible) {
                    Button("确认永久忽略", role: .destructive) {
                        perform { _ = try store.ignoreSeries(for: detail.id) }
                    }
                    Button("取消", role: .cancel) {}
                } message: {
                    Text("后续同系列推广将不再出现在发现与搜索中，可在设置恢复。")
                }
                .confirmationDialog("移入回收站？", isPresented: $confirmDeleteOffer, titleVisibility: .visible) {
                    Button("移入回收站", role: .destructive) {
                        perform { _ = try store.softDeleteOffer(id: detail.id) }
                    }
                    Button("取消", role: .cancel) {}
                } message: {
                    Text("\(detail.offer.title) · 将保留 30 天，可在回收站恢复。")
                }
            }
        }
        .sheet(isPresented: Binding(
            get: { entryPreviewSheet != nil },
            set: { if !$0 { entryPreviewSheet = nil } }
        )) {
            if let entry = entryPreviewSheet {
                EntryLinkSheet(entry: entry, campaignTitle: store.offerDetail(offerId: offerId)?.offer.title)
            }
        }
        .sheet(item: $contextSheetTarget) { target in
            SourceContextSheet(store: store, sourceId: target.sourceId, evidenceNote: target.evidenceNote)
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

    private func recordHeader(_ detail: OfferDetailProjection) -> some View {
        RecordIdentityHeaderView(
            issuer: IssuerRegistry.canonicalName(for: detail.offer.issuer),
            subtitle: detail.offer.title,
            onTapIssuer: {
                let key = IssuerRegistry.canonicalKey(for: detail.offer.issuer)
                store.openInstitution(WorkspacePaymentGrouping.otherPaymentPlatformKeys.contains(key)
                    ? WorkspacePaymentGrouping.otherPaymentPlatformKey : key)
            }
        ) {
            HStack(spacing: 8) {
                CircularIconButton(
                    systemImage: detail.offer.isFavorite ? "star.fill" : "star",
                    isActive: detail.offer.isFavorite,
                    help: detail.offer.isFavorite ? "取消收藏" : "收藏"
                ) {
                    _ = store.toggleFavorite(offerId: detail.id)
                }

                CircularMenuButton(help: "活动操作") {
                    Button("编辑收益与字段…") { showEditSheet = true }
                    Button("编辑我的笔记…") { showNotesSheet = true }
                    if store.runtime != nil || detail.offer.aiSummaryMarkdown != nil {
                        Button(isGeneratingSummary ? "正在生成总结…" : "按需 AI 总结") {
                            openSummary(for: detail.offer)
                        }
                        .disabled(isGeneratingSummary)
                    }
                    Divider()
                    Button("合并 / 拆分来源…") { showMergeSplitSheet = true }
                    Button("重新分析原始来源") { store.requeueOfferSources(offerId: detail.id) }
                    Divider()
                    Button("不感兴趣（隐藏单条）") {
                        perform { _ = try store.setOfferDismissed(offerId: detail.id, dismissed: true) }
                    }
                    Button("永久忽略此系列…") { confirmIgnoreSeries = true }
                    Divider()
                    Button("移入回收站…", role: .destructive) { confirmDeleteOffer = true }
                }
            }
        }
    }

    private func offerHeadlines(_ detail: OfferDetailProjection) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text("\(offerCategoryDisplay(detail.offer.category))  ·  \(formatPublishedAt(detail.offer.publishedAt)) 发布")
                    .font(DRFont.caption)
                    .foregroundStyle(DRColor.dim)
                    .monospacedDigit()
                if !detail.lockedFieldKeys.isEmpty {
                    SemanticTag("已锁定", systemImage: "lock.fill", tone: .neutral)
                }
            }
            .padding(.top, 18)

            Text(detail.offer.benefit)
                .font(DRFont.detailTitle)
                .foregroundStyle(DRColor.ink)
                .monospacedDigit()
                .padding(.top, 6)

            let scheduleLayout = isCompact ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                : AnyLayout(HStackLayout(spacing: 6))
            scheduleLayout {
                HStack(spacing: 6) {
                    Image(systemName: "clock")
                        .font(DRFont.callout)
                        .foregroundStyle(DRColor.accent)
                        .accessibilityHidden(true)
                    Text(detail.deadlineDisplay)
                        .monospacedDigit()
                        .accessibilityIdentifier("offer.detail.deadline")
                }
                if let cadence = detail.offer.cadence, !cadence.isEmpty {
                    if !isCompact { Text("·").opacity(0.6).accessibilityHidden(true) }
                    Text(cadence)
                        .accessibilityIdentifier("offer.detail.cadence")
                }
            }
            .font(DRFont.footnote)
            .foregroundStyle(DRColor.dim)
            .padding(.top, 8)

            if let latestChange = detail.changeHistory.last {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .font(DRFont.caption)
                    Text(offerFieldChangeLabel(latestChange))
                }
                .font(DRFont.footnote.weight(.medium))
                .foregroundStyle(DRColor.plum)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(DRColor.lav, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .padding(.top, 12)
            }
        }
    }

    private func ruleFactList(_ detail: OfferDetailProjection, proxy: ScrollViewProxy) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            EditorialSectionHeading("活动规则")
                .padding(.top, 10)

            VStack(spacing: 0) {
                ForEach(detail.ruleFacts) { fact in
                    OfferFactRowButton(
                        label: fact.label,
                        value: fact.value,
                        action: detail.officialEvidence.isEmpty ? nil : {
                            highlightedFact = fact
                            inspectOriginal(proxy)
                        }
                    )
                }
            }
        }
    }

    private func detailDisclosures(_ detail: OfferDetailProjection) -> some View {
        VStack(spacing: 0) {
            EditorialDisclosure("官方原文", isExpanded: $showOfficialEvidence) {
                if let highlightedFact {
                    HStack(spacing: 6) {
                        Image(systemName: "text.magnifyingglass")
                            .font(DRFont.caption)
                        Text(detail.officialEvidence.contains(where: { supports($0, fact: highlightedFact) })
                            ? "\(highlightedFact.label) · 对应原文已高亮"
                            : "\(highlightedFact.label) · 暂无精确对应的摘录")
                        Spacer()
                        Button("清除定位") { self.highlightedFact = nil }
                            .font(DRFont.captionStrong)
                            .buttonStyle(.plain)
                    }
                    .font(DRFont.caption.weight(.medium))
                    .foregroundStyle(DRColor.accent)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(DRColor.tint, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }

                if detail.officialEvidence.isEmpty {
                    Text("当前记录暂无官方原文摘录。")
                        .font(DRFont.callout)
                        .foregroundStyle(DRColor.dim)
                } else {
                    ForEach(detail.officialEvidence, id: \.dedupKey) { item in
                        let isHighlighted = highlightedFact.map { supports(item, fact: $0) } == true
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                Text([item.blockId, String(item.observedAt.prefix(10))].compactMap { $0 }.joined(separator: " · "))
                                    .font(DRFont.monoFootnote)
                                    .foregroundStyle(DRColor.dim)
                                Spacer()
                                if store.hasSourceRecord(id: item.sourceId) {
                                    sourceContextActionButton(
                                        dedupKey: item.dedupKey,
                                        sourceId: item.sourceId,
                                        note: item.note
                                    )
                                }
                            }
                            Text(item.note)
                                .font(DRFont.callout)
                                .foregroundStyle(DRColor.ink)
                                .padding(10)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(
                                    isHighlighted ? DRColor.sand : DRColor.page,
                                    in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                                )
                                .overlay {
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .strokeBorder(isHighlighted ? DRColor.gold.opacity(0.32) : DRColor.cardBorder, lineWidth: 0.75)
                                }
                                .textSelection(.enabled)
                        }
                    }
                }
            }
            .id("official-evidence")

            if !detail.communityEvidence.isEmpty {
                EditorialDisclosure("社区反馈 · 非官方", isExpanded: $showCommunityEvidence) {
                    ForEach(detail.communityEvidence, id: \.dedupKey) { item in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(item.note)
                                .font(DRFont.callout)
                                .foregroundStyle(DRColor.dim)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)

                            if item.speaker != nil || store.hasSourceRecord(id: item.sourceId) {
                                HStack(spacing: 8) {
                                    if let speaker = item.speaker, !speaker.isEmpty {
                                        Text("\(speaker) · \(String(item.observedAt.prefix(10)))")
                                            .font(DRFont.caption)
                                            .foregroundStyle(DRColor.dim)
                                            .lineLimit(1)
                                    }
                                    Spacer()
                                    if store.hasSourceRecord(id: item.sourceId) {
                                        sourceContextActionButton(
                                            dedupKey: item.dedupKey,
                                            sourceId: item.sourceId,
                                            note: item.note
                                        )
                                    }
                                }
                            }
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .drElevatedCard(cornerRadius: 10)
                    }
                }
            }

            EditorialDisclosure("我的笔记", isExpanded: $showNotesSection) {
                Text(detail.userNotes ?? "尚无笔记")
                    .font(DRFont.callout)
                    .foregroundStyle(detail.userNotes == nil ? DRColor.dim : DRColor.ink)
                Button("编辑笔记") { showNotesSheet = true }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }

            EditorialDisclosure("参与入口和材料", isExpanded: $showMaterialsSection) {
                let posterURL = store.posterImageURL(for: detail.offer)
                if detail.offer.entries.isEmpty {
                    Text("当前记录未提取到参与入口，请按活动规则参与。")
                        .font(DRFont.footnote)
                        .foregroundStyle(DRColor.dim)
                } else {
                    ForEach(detail.offer.entries, id: \.self) { entry in
                        entryMaterial(entry, posterURL: posterURL)
                    }
                }
            }
        }
        .padding(.top, 16)
    }

    private func entryMaterial(_ entry: OfferEntry, posterURL: URL?) -> some View {
        let isPoster = EntryPresentationMode.classify(entry) == .posterSunCode
        return VStack(alignment: .leading, spacing: 6) {
            if isPoster {
                Text(posterURL != nil ? "原始海报 · 报名码" : "此报名码的原始海报尚未缓存。")
                    .font(DRFont.footnote)
                    .foregroundStyle(DRColor.dim)
            } else {
                Text(entry.value)
                    .font(DRFont.monoFootnote)
                    .foregroundStyle(DRColor.ink)
                    .textSelection(.enabled)
                    .padding(9)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .drElevatedCard(cornerRadius: 9)
            }

            HStack(spacing: 12) {
                EntrySplitActionControl(
                    entry: entry,
                    prominent: false,
                    compact: true,
                    onCopied: { msg, url in store.showToast(msg, openURL: url) },
                    posterImageURL: posterURL,
                    onOpenPoster: { showPosterSheet = true }
                )
                if isPoster, posterURL != nil {
                    Button("查看完整海报") { showPosterSheet = true }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                } else if !isPoster {
                    Button("查看详情") { entryPreviewSheet = entry }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
            }
        }
    }

    private func inspectOriginal(_ proxy: ScrollViewProxy) {
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) {
            showOfficialEvidence = true
            proxy.scrollTo("official-evidence", anchor: .top)
        }
    }

    private func matchboxSection(_ detail: OfferDetailProjection) -> some View {
        let bg: Color = {
            switch detail.fitStatus {
            case .eligible: return DRColor.mint.opacity(0.68)
            case .pending: return DRColor.sand.opacity(0.82)
            case .ineligible: return DRColor.page
            }
        }()
        let border: Color = {
            switch detail.fitStatus {
            case .eligible: return DRColor.good.opacity(0.24)
            case .pending: return DRColor.gold.opacity(0.30)
            case .ineligible: return DRColor.cardBorder
            }
        }()

        return VStack(alignment: .leading, spacing: 6) {
            if isCompact {
                HStack {
                    FitStatusBadge(status: detail.fitStatus)
                    Spacer(minLength: 8)
                    adjustFitButton
                }
                fitSummary(detail)
            } else {
                HStack(spacing: 8) {
                    FitStatusBadge(status: detail.fitStatus)
                    fitSummary(detail).lineLimit(1)
                    Spacer()
                    adjustFitButton
                }
            }

            if detail.isManualFitOverride {
                Button {
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.14)) { showAutoFitReason.toggle() }
                } label: {
                    HStack(spacing: 4) {
                        Text("原自动判断 · \(detail.automaticFitStatus.rawValue)")
                        Image(systemName: showAutoFitReason ? "chevron.down" : "chevron.right")
                            .font(DRFont.micro)
                    }
                    .font(DRFont.caption)
                    .foregroundStyle(DRColor.dim)
                }
                .buttonStyle(.plain)

                if showAutoFitReason {
                    Text(detail.eligibilityExplanation)
                        .font(DRFont.footnote)
                        .foregroundStyle(DRColor.dim)
                }
            } else {
                Text(detail.eligibilityExplanation)
                    .font(DRFont.footnote)
                    .foregroundStyle(DRColor.dim)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(bg, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .strokeBorder(border, lineWidth: 0.75)
                .allowsHitTesting(false)
        }
    }

    private func fitSummary(_ detail: OfferDetailProjection) -> some View {
        Text(detail.isManualFitOverride ? "手动判断" : detail.matchedHoldingsSummary)
            .font(DRFont.calloutStrong)
            .foregroundStyle(DRColor.ink)
    }

    private var adjustFitButton: some View {
        Button("调整") { showFitSheet = true }
            .buttonStyle(.bordered)
            .controlSize(.mini)
    }

    private func trackedQuickStrip(_ detail: OfferDetailProjection) -> some View {
        let joined = detail.openOccurrence?.enrollmentState == .enrolled
        let personalCount = detail.personalReminders.filter(\.isActive).count
        let remSummary: String = {
            if detail.reminderLevel != .off && personalCount > 0 {
                return "\(reminderShortLabel(detail.reminderLevel)) + 个人"
            }
            if detail.reminderLevel != .off { return reminderShortLabel(detail.reminderLevel) }
            if personalCount > 0 { return "个人" }
            return "关"
        }()

        let layout = isCompact ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
            : AnyLayout(HStackLayout())
        return layout {
            Button {
                store.openTrackedOffer(id: detail.id, fromTitle: "发现")
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "calendar.badge.checkmark")
                        .font(DRFont.footnote)
                    Text(joined ? "本期已报名" : "已跟踪")
                    Image(systemName: "chevron.right")
                        .font(DRFont.micro.weight(.semibold))
                }
                .font(DRFont.footnoteStrong)
                .foregroundStyle(DRColor.accent)
            }
            .buttonStyle(.plain)

            if !isCompact { Spacer() }

            Button {
                showReminderSheet = true
            } label: {
                Text("提醒 · \(remSummary)")
                    .font(DRFont.footnote.weight(.medium))
                    .foregroundStyle(DRColor.accent)
            }
            .buttonStyle(.plain)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .drElevatedCard(cornerRadius: 11)
    }

    private func realPosterPreviewRow(detail: OfferDetailProjection, posterURL: URL) -> some View {
        Button {
            showPosterSheet = true
        } label: {
            HStack(spacing: 12) {
                #if canImport(AppKit)
                if let img = NSImage(contentsOf: posterURL) {
                    Image(nsImage: img)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 56, height: 56)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                #endif
                VStack(alignment: .leading, spacing: 3) {
                    Text("活动原图海报")
                        .font(DRFont.calloutStrong)
                        .foregroundStyle(DRColor.ink)
                    Text("点击放大查看原图与标注")
                        .font(DRFont.caption)
                        .foregroundStyle(DRColor.dim)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(DRFont.captionStrong)
                    .foregroundStyle(DRColor.dim)
            }
            .padding(12)
            .drElevatedCard(cornerRadius: 12)
        }
        .buttonStyle(.plain)
    }

    private func bottomActionFooter(_ detail: OfferDetailProjection, onInspectOriginal: @escaping () -> Void) -> some View {
        ActionDockBar {
            // Secondary button on the left of Primary in trailing dock
            if detail.fitStatus == .eligible, let occ = detail.openOccurrence, occ.canConfirmNow {
                Button("我已报名") {
                    do {
                        _ = try store.confirmOpenOccurrence(identity: occ.identity)
                    } catch {
                        errorMessage = error.localizedDescription
                    }
                }
                .buttonStyle(.drSecondary)
            } else if detail.isTracked {
                Button("查看跟踪") {
                    store.openTrackedOffer(id: detail.id, fromTitle: "发现")
                }
                .buttonStyle(.drSecondary)
            } else {
                Button("加入跟踪") {
                    _ = store.toggleTracking(offerId: detail.id)
                }
                .buttonStyle(.drSecondary)
            }

            if detail.offer.isManual && detail.offer.entries.isEmpty && detail.officialEvidence.isEmpty {
                Button("编辑笔记") { showNotesSheet = true }
                    .buttonStyle(.drPrimary)
            } else if detail.fitStatus == .ineligible || (detail.fitStatus == .pending && detail.officialEvidence.isEmpty) {
                Button("查看判断") { showFitSheet = true }
                    .buttonStyle(.drPrimary)
            } else if detail.fitStatus == .pending {
                Button("核对条件", action: onInspectOriginal)
                    .buttonStyle(.drPrimary)
            } else if let primaryEntry = detail.offer.entries.first(where: { entry in
                EntryPresentationMode.classify(entry) != .posterSunCode || store.posterImageURL(for: detail.offer) != nil
            }) {
                EntrySplitActionControl(
                    entry: primaryEntry,
                    prominent: true,
                    compact: false,
                    onCopied: { msg, url in store.showToast(msg, openURL: url) },
                    posterImageURL: store.posterImageURL(for: detail.offer),
                    onOpenPoster: { showPosterSheet = true }
                )
            } else {
                Button("编辑笔记") {
                    showNotesSheet = true
                }
                .buttonStyle(.drPrimary)
            }
        }
    }

    private func perform(_ action: () throws -> Void) {
        do { try action() } catch { errorMessage = error.localizedDescription }
    }

    @ViewBuilder
    private func sourceContextActionButton(dedupKey: String, sourceId: String, note: String) -> some View {
        if store.isWxDBSource(id: sourceId) {
            let isLoading = (openingWxDBSourceId == sourceId)
            Button {
                guard openingWxDBSourceId == nil else { return }
                openingWxDBSourceId = sourceId
                Task {
                    defer { openingWxDBSourceId = nil }
                    await store.openWxDBContextInBrowser(sourceId: sourceId)
                }
            } label: {
                HStack(spacing: 4) {
                    if isLoading {
                        ProgressView()
                            .controlSize(.mini)
                    } else {
                        Image(systemName: "arrow.up.right.square")
                    }
                    Text("在 wx-db 中打开")
                }
                .font(DRFont.caption)
            }
            .buttonStyle(.borderless)
            .foregroundStyle(DRColor.accent)
            .disabled(isLoading)
            .accessibilityLabel("在 wx-db 中打开原上下文")
        } else {
            Button {
                contextSheetTarget = SourceContextSheetTarget(
                    id: dedupKey,
                    sourceId: sourceId,
                    evidenceNote: note
                )
            } label: {
                Label("查看原上下文", systemImage: "bubble.left.and.bubble.right")
                    .font(DRFont.caption)
            }
            .buttonStyle(.borderless)
            .foregroundStyle(DRColor.accent)
        }
    }

    private struct DisplayedSummary: Identifiable {
        let id: String
        let markdown: String
    }

    private func openSummary(for offer: OfferRecord) {
        if let markdown = offer.aiSummaryMarkdown {
            displayedSummary = DisplayedSummary(id: offer.id, markdown: markdown)
        } else {
            isGeneratingSummary = true
            Task {
                defer { isGeneratingSummary = false }
                do {
                    let updated = try await store.generateRealAISummary(for: offer.id)
                    if let markdown = updated.aiSummaryMarkdown {
                        displayedSummary = DisplayedSummary(id: offer.id, markdown: markdown)
                    }
                } catch {
                    errorMessage = error.localizedDescription
                }
            }
        }
    }

    private func supports(_ evidence: OfferEvidence, fact: OfferRuleFact) -> Bool {
        let fields: Set<String>
        switch fact.index {
        case 0: fields = ["fit_json", "audience"]
        case 1: fields = ["deadline"]
        case 2: fields = ["path", "entries_json"]
        case 3: fields = ["cadence", "planning_json"]
        default: return false
        }
        return evidence.supportedFields?.contains(where: fields.contains) == true
    }

    private func reminderShortLabel(_ level: ReminderLevel) -> String {
        switch level {
        case .off: return "关"
        case .normal: return "开"
        case .mustGrab: return "必抢"
        }
    }

    private func formatPublishedAt(_ iso: String) -> String {
        guard iso.count >= 16 else { return String(iso.prefix(10)) }
        let mStart = iso.index(iso.startIndex, offsetBy: 5)
        let dEnd = iso.index(iso.startIndex, offsetBy: 10)
        let tStart = iso.index(iso.startIndex, offsetBy: 11)
        let tEnd = iso.index(iso.startIndex, offsetBy: 16)
        let md = String(iso[mStart..<dEnd]).replacingOccurrences(of: "-", with: "/")
        return "\(md) \(iso[tStart..<tEnd])"
    }
}

private struct OfferFactRowButton: View {
    let label: String
    let value: String
    let action: (() -> Void)?
    @Environment(\.isCompactDetail) private var isCompact
    @State private var isHovered = false

    var body: some View {
        VStack(spacing: 0) {
            if let action {
                Button(action: action) {
                    row
                        .background(isHovered ? DRColor.hover : .clear, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { isHovered = $0 }
            } else {
                row
            }
            Rectangle().fill(DRColor.line).frame(height: 1)
        }
    }

    private var row: some View {
        let fields = isCompact ? AnyLayout(VStackLayout(alignment: .leading, spacing: 3))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 14))
        return HStack(alignment: isCompact ? .center : .firstTextBaseline, spacing: 14) {
            fields {
                Text(label)
                    .font(DRFont.callout)
                    .foregroundStyle(DRColor.dim)
                    .frame(width: isCompact ? nil : 84, alignment: .leading)
                Text(value)
                    .font(DRFont.callout)
                    .foregroundStyle(DRColor.ink)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if action != nil {
                Image(systemName: "chevron.right")
                    .font(DRFont.captionStrong)
                    .foregroundStyle(DRColor.dim.opacity(0.65))
                    .accessibilityHidden(true)
            }
        }
        .padding(.vertical, 10)
    }
}

struct OfferFitSheet: View {
    let detail: OfferDetailProjection
    let onSelect: (FitOverride?) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("我的资格")
                .font(DRFont.sheetTitle)
            Text(detail.eligibilityExplanation)
                .font(DRFont.footnote)
                .foregroundStyle(DRColor.dim)

            VStack(spacing: 4) {
                choice("自动判断 · \(detail.automaticFitStatus.rawValue)", value: nil)
                choice("手动标为适用", value: .eligible)
                choice("手动标为不适用", value: .ineligible)
            }

            SheetFooterBar {
                Button("完成") { dismiss() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 360)
    }

    private func choice(_ label: String, value: FitOverride?) -> some View {
        let selected = detail.offer.fitOverride == value
        return Button {
            onSelect(value)
        } label: {
            HStack {
                Text(label)
                    .font(DRFont.callout.weight(selected ? .semibold : .regular))
                    .foregroundStyle(selected ? DRColor.accent : DRColor.ink)
                Spacer()
                if selected {
                    Image(systemName: "checkmark")
                        .font(DRFont.footnoteStrong)
                        .foregroundStyle(DRColor.accent)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(selected ? DRColor.tint : DRColor.page, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(selected ? DRColor.accent.opacity(0.35) : DRColor.cardBorder, lineWidth: 0.75)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Offer Detail Sheets (D4A, F5, F6, F7, F13)

public struct OfferEditWithLockSheet: View {
    let store: WorkspaceStore
    let detail: OfferDetailProjection
    @Environment(\.dismiss) private var dismiss

    @State private var title: String
    @State private var benefit: String
    @State private var deadline: String
    @State private var path: String
    @State private var errorMessage: String?

    public init(store: WorkspaceStore, detail: OfferDetailProjection) {
        self.store = store
        self.detail = detail
        _title = State(initialValue: detail.offer.title)
        _benefit = State(initialValue: detail.offer.benefit)
        _deadline = State(initialValue: detail.offer.deadline ?? "")
        _path = State(initialValue: detail.offer.path ?? "")
    }

    public var body: some View {
        let offer = store.offerDetail(offerId: detail.id)?.offer ?? detail.offer
        let lockedKeys = Set(offer.userFieldTimestamps.keys)
        VStack(alignment: .leading, spacing: 14) {
            Text("编辑活动字段")
                .font(DRFont.sheetTitle)

            VStack(alignment: .leading, spacing: 10) {
                editRow("活动名称") {
                    TextField("活动名称", text: $title, prompt: Text("必填"))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                }
                editRow("优惠与门槛") {
                    TextField("优惠与门槛", text: $benefit, prompt: Text("如：单笔满 ¥100 减 ¥20"))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                }
                editRow("截止时间") {
                    TextField("截止时间", text: $deadline, prompt: Text("选填，如 2026-12-31"))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                }
                editRow("参与路径") {
                    TextField("参与路径", text: $path, prompt: Text("选填，如掌上生活 App 报名"))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                }
            }
            .padding(14)
            .drElevatedCard(cornerRadius: 12)

            if !lockedKeys.isEmpty {
                HStack(spacing: 6) {
                    Text("已锁定字段：")
                        .font(DRFont.caption)
                        .foregroundStyle(DRColor.dim)
                    ForEach(lockedKeys.sorted(), id: \.self) { key in
                        let displayName = offerFieldDisplayName(key)
                        Button {
                            do {
                                try store.unlockOfferField(offerId: detail.id, fieldKey: key)
                            } catch {
                                errorMessage = error.localizedDescription
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "lock.fill")
                                    .font(DRFont.micro)
                                Text(displayName)
                                Image(systemName: "xmark")
                                    .font(DRFont.micro.weight(.bold))
                            }
                            .font(DRFont.caption.weight(.medium))
                            .foregroundStyle(DRColor.accent)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(DRColor.tint, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .help("点击解锁「\(displayName)」字段，恢复自动更新")
                    }
                }
            }

            if let errorMessage {
                Text(errorMessage)
                    .font(DRFont.caption)
                    .foregroundStyle(DRColor.danger)
            }

            SheetFooterBar {
                Button("取消") { dismiss() }
                    .buttonStyle(.bordered)
                    .keyboardShortcut(.cancelAction)
                Button("保存并锁定") {
                    do {
                        let deadlineValue = deadline.trimmingCharacters(in: .whitespacesAndNewlines)
                        let pathValue = path.trimmingCharacters(in: .whitespacesAndNewlines)
                        try store.updateOfferFields(offerId: offer.id, patch: OfferFieldPatch(
                            title: title != offer.title ? title : nil,
                            benefit: benefit != offer.benefit ? benefit : nil,
                            deadline: deadlineValue != (offer.deadline ?? "") ? .some(deadlineValue.isEmpty ? nil : deadlineValue) : nil,
                            path: pathValue != (offer.path ?? "") ? .some(pathValue.isEmpty ? nil : pathValue) : nil
                        ))
                        dismiss()
                    } catch {
                        errorMessage = error.localizedDescription
                    }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 460)
    }

    private func editRow<Control: View>(_ label: String, @ViewBuilder control: () -> Control) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Text(label)
                .font(DRFont.callout)
                .foregroundStyle(DRColor.dim)
                .frame(width: 76, alignment: .trailing)
            control()
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct OfferNotesSheet: View {
    let store: WorkspaceStore
    let detail: OfferDetailProjection
    @Environment(\.dismiss) private var dismiss
    @State private var notes: String
    @State private var errorMessage: String?

    init(store: WorkspaceStore, detail: OfferDetailProjection) {
        self.store = store
        self.detail = detail
        _notes = State(initialValue: detail.offer.userNotes ?? "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("我的笔记")
                .font(DRFont.sheetTitle)

            TextEditor(text: $notes)
                .font(DRFont.callout)
                .frame(height: 120)
                .padding(8)
                .scrollContentBackground(.hidden)
                .drElevatedCard(cornerRadius: 10)

            if let errorMessage {
                Text(errorMessage).font(DRFont.caption).foregroundStyle(DRColor.danger)
            }

            SheetFooterBar {
                Button("取消") { dismiss() }
                    .buttonStyle(.bordered)
                    .keyboardShortcut(.cancelAction)
                Button("保存笔记") {
                    do {
                        try store.updateUserNotes(offerId: detail.id, notes: notes)
                        dismiss()
                    } catch {
                        errorMessage = error.localizedDescription
                    }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 420)
    }
}

struct OfferAISummarySheet: View {
    let markdown: String
    let hasOriginal: Bool
    let onInspectOriginal: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("按需总结")
                .font(DRFont.sheetTitle)

            Text(markdown)
                .font(DRFont.callout)
                .foregroundStyle(DRColor.ink)
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .drElevatedCard(cornerRadius: 12)
                .textSelection(.enabled)

            SheetFooterBar(leading: {
                Text("AI 辅助摘要，以原文为准。")
                    .font(DRFont.caption)
                    .foregroundStyle(DRColor.dim)
            }) {
                if hasOriginal {
                    Button("核对原文", action: onInspectOriginal)
                        .buttonStyle(.bordered)
                }
                Button("完成") { dismiss() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 430)
    }
}

struct OfferMergeSplitSheet: View {
    let store: WorkspaceStore
    let detail: OfferDetailProjection
    @Environment(\.dismiss) private var dismiss

    @State private var mergeTargetId: String = ""
    @State private var selectedSplitSourceIds: Set<String> = []
    @State private var splitTitle: String = ""
    @State private var errorMessage: String?

    init(store: WorkspaceStore, detail: OfferDetailProjection, mergeTargetId: String = "", selectedSplitSourceIds: Set<String> = []) {
        self.store = store
        self.detail = detail
        _mergeTargetId = State(initialValue: mergeTargetId)
        _selectedSplitSourceIds = State(initialValue: selectedSplitSourceIds)
    }

    var body: some View {
        let mergeCandidates = store.activeOffers.filter { $0.id != detail.id }
        let distinctSourceIds = Array(Set(detail.offer.evidence.map(\.sourceId))).sorted()

        VStack(alignment: .leading, spacing: 14) {
            Text("合并重复活动 / 拆分来源")
                .font(DRFont.sheetTitle)

            VStack(alignment: .leading, spacing: 8) {
                Text("吸收合并到另一条活动")
                    .font(DRFont.calloutStrong)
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
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .drElevatedCard(cornerRadius: 12)

            VStack(alignment: .leading, spacing: 8) {
                Text("从当前活动拆分部分来源")
                    .font(DRFont.calloutStrong)
                if distinctSourceIds.count < 2 {
                    Text("至少需要两条来源才能拆分。")
                        .font(DRFont.footnote)
                        .foregroundStyle(DRColor.dim)
                } else {
                    ForEach(distinctSourceIds, id: \.self) { sid in
                        let ev = detail.offer.evidence.first(where: { $0.sourceId == sid })
                        let kindLabel = sourceDisplayLabel(for: ev, fallbackId: sid)
                        let note = ev?.note ?? ""
                        Toggle(isOn: Binding(
                            get: { selectedSplitSourceIds.contains(sid) },
                            set: { on in
                                if on { selectedSplitSourceIds.insert(sid) } else { selectedSplitSourceIds.remove(sid) }
                            }
                        )) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(kindLabel)
                                    .font(DRFont.captionStrong)
                                    .foregroundStyle(DRColor.ink)
                                if !note.isEmpty {
                                    Text(note)
                                        .font(DRFont.caption)
                                        .foregroundStyle(DRColor.dim)
                                        .lineLimit(2)
                                }
                            }
                        }
                        .toggleStyle(.checkbox)
                    }
                    TextField("新活动标题", text: $splitTitle, prompt: Text("拆出后的新活动标题（选填）"))
                        .labelsHidden()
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
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .drElevatedCard(cornerRadius: 12)

            if let errorMessage {
                Text(errorMessage)
                    .font(DRFont.caption)
                    .foregroundStyle(DRColor.danger)
            }

            SheetFooterBar {
                Button("完成") { dismiss() }
                    .buttonStyle(.bordered)
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 470)
    }

    // F6: Never leak internal sourceId slugs (`community-update`, `official-terms`) directly into Chinese UI.
    private func sourceDisplayLabel(for evidence: OfferEvidence?, fallbackId: String) -> String {
        guard let evidence else { return "原始来源" }
        let kindTitle = evidence.kind == .official ? "官方条款" : "社区反馈"
        let date = String(evidence.observedAt.prefix(10))
        return date.isEmpty ? kindTitle : "\(kindTitle) · \(date)"
    }
}

struct OfferPosterZoomSheet: View {
    let detail: OfferDetailProjection
    let posterURL: URL?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isZoomed: Bool

    init(detail: OfferDetailProjection, posterURL: URL?, isZoomed: Bool = false) {
        self.detail = detail
        self.posterURL = posterURL
        _isZoomed = State(initialValue: isZoomed)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                IssuerMarkView(issuer: detail.offer.issuer, size: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text(detail.offer.title)
                        .font(DRFont.rowTitle)
                    Text("\(IssuerRegistry.canonicalName(for: detail.offer.issuer)) · 原图与标注")
                        .font(DRFont.caption)
                        .foregroundStyle(DRColor.dim)
                }
                Spacer()
                Button(isZoomed ? "适合窗口" : "放大查看") {
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) { isZoomed.toggle() }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            #if canImport(AppKit)
            if let posterURL, let nsImage = NSImage(contentsOf: posterURL) {
                // F7: Default mode fits the entire poster cleanly so bottom QR codes are never clipped.
                if isZoomed {
                    ScrollView([.horizontal, .vertical]) {
                        Image(nsImage: nsImage)
                            .resizable()
                            .scaledToFit()
                            .frame(width: 820)
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .frame(maxWidth: .infinity, maxHeight: 460)
                } else {
                    Image(nsImage: nsImage)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: 480, maxHeight: 440)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .frame(maxWidth: .infinity)
                }
            } else {
                Text("当前活动未缓存本地海报原图。")
                    .font(DRFont.callout)
                    .foregroundStyle(DRColor.dim)
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: 160)
                    .drElevatedCard(cornerRadius: 12)
            }
            #endif

            if let firstOfficial = detail.officialEvidence.first {
                Text("原文摘录：\(firstOfficial.note)")
                    .font(DRFont.caption)
                    .foregroundStyle(DRColor.dim)
            }

            SheetFooterBar {
                Button("完成") { dismiss() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 540)
    }
}

private struct SourceContextSheet: View {
    let store: WorkspaceStore
    let sourceId: String
    let evidenceNote: String
    @Environment(\.dismiss) private var dismiss
    @State private var radius: Int = 6

    private var window: SourceContextWindow? {
        store.sourceContext(forSourceId: sourceId, beforeCount: radius, afterCount: radius)
    }

    private func channelTitle(_ kind: SourceKind) -> String {
        switch kind {
        case .wxGroup: return "微信群聊"
        case .wxOfficial: return "微信公众号"
        case .messages: return "短信"
        case .poster: return "海报导入"
        case .manual: return "手动导入"
        }
    }

    private func formattedTimestamp(_ iso: String) -> String {
        let cleaned = iso.replacingOccurrences(of: "T", with: " ")
        return String(cleaned.prefix(16))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let window {
                let target = window.target
                HStack(alignment: .center, spacing: 8) {
                    SemanticTag(channelTitle(target.kind), tone: target.kind == .wxGroup ? .neutral : .accent)
                    Text(target.senderId ?? target.streamKey)
                        .font(DRFont.rowTitle)
                        .lineLimit(1)
                    Spacer()
                    if window.hasEarlier || window.hasLater {
                        Button("展开更多上下文") {
                            radius = min(30, radius + 10)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }

                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 8) {
                            ForEach(window.messages, id: \.id) { msg in
                                let isTarget = (msg.id == target.id)
                                VStack(alignment: .leading, spacing: 5) {
                                    HStack(spacing: 6) {
                                        Text(msg.senderId ?? msg.streamKey)
                                            .font(DRFont.captionStrong)
                                            .foregroundStyle(isTarget ? DRColor.accent : DRColor.ink)
                                            .lineLimit(1)
                                        if isTarget {
                                            SemanticTag("命中原文", tone: .accent)
                                        }
                                        Spacer()
                                        Text(formattedTimestamp(msg.receivedAt))
                                            .font(DRFont.monoFootnote)
                                            .foregroundStyle(DRColor.dim)
                                    }

                                    let quotedBlocks = msg.evidenceBlocks.filter(\.quoted)
                                    ForEach(quotedBlocks, id: \.id) { qb in
                                        Text("引用 \(qb.author)：\(qb.text)")
                                            .font(DRFont.caption)
                                            .foregroundStyle(DRColor.dim)
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 4)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                            .background(DRColor.tint, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                                    }

                                    let bodyText = msg.rawText.trimmingCharacters(in: .whitespacesAndNewlines)
                                    if !bodyText.isEmpty {
                                        Text(bodyText)
                                            .font(DRFont.callout)
                                            .foregroundStyle(isTarget ? DRColor.ink : DRColor.dim)
                                            .textSelection(.enabled)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                    } else if !msg.assetHashes.isEmpty {
                                        Text("[图片消息 · \(msg.assetHashes.count) 张附件]")
                                            .font(DRFont.footnote)
                                            .foregroundStyle(DRColor.dim)
                                    }

                                    #if canImport(AppKit)
                                    if isTarget,
                                       let firstAsset = msg.assetHashes.first,
                                       let url = store.attachmentImageURL(forFilename: firstAsset),
                                       let img = NSImage(contentsOf: url) {
                                        Image(nsImage: img)
                                            .resizable()
                                            .scaledToFit()
                                            .frame(maxWidth: 260, maxHeight: 200)
                                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                    }
                                    #endif
                                }
                                .padding(10)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(
                                    isTarget ? DRColor.sand : DRColor.page,
                                    in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                                )
                                .overlay {
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .strokeBorder(
                                            isTarget ? DRColor.accent.opacity(0.45) : DRColor.cardBorder,
                                            lineWidth: isTarget ? 1.25 : 0.75
                                        )
                                }
                                .id(msg.id)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                    .frame(minHeight: 260, maxHeight: 440)
                    .onAppear {
                        proxy.scrollTo(target.id, anchor: .center)
                    }
                }

                SheetFooterBar(leading: {
                    Button("复制命中原文") {
                        copyTextToPasteboard(target.rawText.isEmpty ? evidenceNote : target.rawText)
                        store.showToast("已复制命中原文")
                    }
                    .buttonStyle(.bordered)
                }) {
                    Button("完成") { dismiss() }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.cancelAction)
                }
            } else {
                Text("未找到该条目的本地原始消息记录。")
                    .font(DRFont.callout)
                    .foregroundStyle(DRColor.dim)
                SheetFooterBar {
                    Button("完成") { dismiss() }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.cancelAction)
                }
            }
        }
        .padding(20)
        .frame(width: 600)
    }
}
