import DealRadarCore
import SwiftUI
#if canImport(AppKit)
import AppKit
#endif

/// Full-width institution sub-space switcher (`优惠 | 跟踪 | 卡片权益`, or `优惠 | 跟踪` for airlines),
/// matching `.orgswitch` in `docs/design/views.js` (no duplicate institution heading or hard divider).
public struct InstitutionSpaceSwitcherView: View {
    @Bindable var store: WorkspaceStore

    public init(store: WorkspaceStore) {
        self.store = store
    }

    public var body: some View {
        let spaces: [PrimarySpace] = store.isSelectedInstitutionAirline
            ? [.discovery, .tracking]
            : PrimarySpace.allCases

        DRSegmentedControl(selection: $store.institutionSpace, options: spaces, fillsWidth: true) {
            $0.institutionTabTitle
        }
        .accessibilityLabel("机构子空间")
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 2)
    }
}

/// Clean 3-line benefit-led Discovery row matching `offerRow()` in `docs/design/views.js`.
/// No noisy status pills, no inline hover action buttons; Save, Track, Edit and Dismiss live in context menu & detail.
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
                // Line 1: issuer + subtle icons only (no status pill clutter)
                HStack(spacing: 6) {
                    Text(summary.offer.issuer)
                        .font(.system(size: 12.5))
                        .foregroundStyle(DRColor.dim)
                        .lineLimit(1)

                    Spacer(minLength: 4)

                    if showDateInMeta {
                        Text(shortDate(summary.offer.publishedAt))
                            .font(.system(size: 11.5))
                            .foregroundStyle(DRColor.dim)
                            .monospacedDigit()
                    }

                    if summary.offer.isFavorite {
                        Image(systemName: "star.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(DRColor.accent)
                            .accessibilityLabel("已收藏")
                    }

                    if summary.isTracked {
                        Image(systemName: "calendar.badge.checkmark")
                            .font(.system(size: 12))
                            .foregroundStyle(DRColor.accent)
                            .accessibilityLabel("已跟踪")
                    }
                }

                // Line 2: Lead benefit headline (16pt semibold)
                Text(summary.offer.benefit)
                    .font(.system(size: 15.5, weight: .semibold))
                    .foregroundStyle(DRColor.ink)
                    .lineLimit(2)
                    .monospacedDigit()

                // Line 3: Decisive restriction or pending/ineligible qualifier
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
                .font(.system(size: 12.5))
                .lineLimit(1)

                // Optional Line 4: Material change annotation in plum
                if let latestChange = summary.offer.changeHistory.last {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.triangle.2.circlepath")
                            .font(.system(size: 11))
                        Text(offerFieldChangeLabel(latestChange))
                            .lineLimit(1)
                    }
                    .font(.system(size: 11.5, weight: .medium))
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

/// Single-row Discovery list toolbar (`[发现 | 收藏]` + `按时间 ⌄` + filter icon) + removable active tokens,
/// matching `listTools()` in `docs/design/views.js`.
public struct DiscoveryFilterHeaderView: View {
    @Bindable var store: WorkspaceStore
    @State private var showFilterSheet = false

    public init(store: WorkspaceStore) {
        self.store = store
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                DRSegmentedControl(selection: $store.discoveryScope, options: DiscoveryScope.allCases) {
                    $0.title
                }
                .accessibilityLabel("发现范围")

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
                    HStack(spacing: 4) {
                        Image(systemName: store.sortOrder == .byTime ? "clock" : "building.columns")
                            .font(.system(size: 12.5))
                        Text(store.sortOrder.title)
                            .font(.system(size: 12.5, weight: .medium))
                        Image(systemName: "chevron.down")
                            .font(.system(size: 9.5, weight: .semibold))
                    }
                    .foregroundStyle(DRColor.dim)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)

                CircularIconButton(
                    systemImage: "slider.horizontal.3",
                    isActive: store.hasActiveDiscoveryFilters,
                    help: "4 维筛选（资格、机构、类别、收藏）"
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
        .padding(.top, 12)
        .padding(.bottom, 8)
    }

    private func activeFilterToken(_ label: String, onRemove: @escaping () -> Void) -> some View {
        Button(action: onRemove) {
            HStack(spacing: 4) {
                Text(label)
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
            }
            .font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(DRColor.accent)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(DRColor.tint, in: Capsule())
        }
        .buttonStyle(.plain)
    }
}

/// 4-Dimension Discovery filter sheet matching `filters` in `docs/design/panels.js` (445pt modal sheet, multi-select pills).
public struct DiscoveryFilterSheetView: View {
    @Bindable var store: WorkspaceStore
    @Environment(\.dismiss) private var dismiss

    private var institutionOptions: [(key: String, name: String)] {
        let institutions = IssuerRegistry.allIssuers.filter { issuer in
            issuer.domain == .bank || issuer.domain == .airline || WorkspacePaymentGrouping.sidebarPaymentKeys.contains(issuer.key)
        }
        return institutions.map { ($0.key, $0.canonicalName) }
            + [(WorkspacePaymentGrouping.otherPaymentPlatformKey, "其他支付平台")]
    }

    public init(store: WorkspaceStore) {
        self.store = store
    }

    public var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("筛选发现")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(DRColor.ink)
                Spacer()
                CircularIconButton(systemImage: "xmark", help: "关闭") { dismiss() }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)

            Rectangle().fill(DRColor.line).frame(height: 1)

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
                                        .font(.system(size: 13.5, weight: on ? .semibold : .regular))
                                        .foregroundStyle(on ? DRColor.accent : DRColor.ink)
                                    Spacer()
                                    if on {
                                        Image(systemName: "checkmark")
                                            .font(.system(size: 12.5, weight: .semibold))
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
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 88), spacing: 7)], alignment: .leading, spacing: 7) {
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
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 88), spacing: 7)], alignment: .leading, spacing: 7) {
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

                    EditorialSectionHeading("收藏范围")
                    Button {
                        store.discoveryScope = (store.discoveryScope == .favorites) ? .discovery : .favorites
                    } label: {
                        let on = store.discoveryScope == .favorites
                        HStack(spacing: 10) {
                            Image(systemName: on ? "checkmark.circle.fill" : "star")
                                .foregroundStyle(on ? DRColor.accent : DRColor.dim)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("仅看收藏")
                                    .font(.system(size: 13.5, weight: .medium))
                                    .foregroundStyle(DRColor.ink)
                                Text(on ? "已开启 · 隐藏已过期，保留已收藏不适用项" : "当前显示全部发现活动")
                                    .font(.system(size: 12))
                                    .foregroundStyle(DRColor.dim)
                            }
                            Spacer()
                            SemanticTag(on ? "已开启" : "关", tone: on ? .accent : .neutral)
                        }
                        .padding(11)
                        .background(DRColor.page, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
                .padding(20)
            }

            Rectangle().fill(DRColor.line).frame(height: 1)

            HStack(spacing: 10) {
                Button("重置条件") {
                    store.discoveryScope = .discovery
                    store.resetDiscoveryFilters()
                }
                .buttonStyle(.drNeutral)
                .disabled(!store.hasActiveDiscoveryFilters && store.discoveryScope == .discovery)

                Spacer()

                Button("查看 \(store.filteredDiscoveryOffers().count) 项") {
                    dismiss()
                }
                .buttonStyle(.drPrimary)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
        .frame(width: 448, height: 540)
        .background(DRColor.paper)
    }

    private func filterPill(_ title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12.5, weight: isSelected ? .semibold : .regular))
                .foregroundStyle(isSelected ? DRColor.accent : DRColor.ink)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 7)
                .padding(.horizontal, 8)
                .background(isSelected ? DRColor.tint : DRColor.page, in: Capsule())
                .overlay(
                    Capsule()
                        .strokeBorder(isSelected ? DRColor.accent.opacity(0.45) : .clear, lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
    }
}

/// Editorial Offer Detail view matching `offerDetail()` in `docs/design/views.js` + `design.css`.
/// Pure paper canvas, 26pt benefit headline, semantic matchbox, 5 clickable fact rows highlighting inline evidence,
/// clean hairline disclosures, and a focused 2-button bottom action dock.
public struct OfferDetailView: View {
    let store: WorkspaceStore
    let offerId: String
    @Environment(\.isCompactDetail) private var isCompact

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
    @State private var errorMessage: String?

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

                                // 6. Semantic Matchbox
                                matchboxSection(detail)
                                    .padding(.top, 16)

                                // 7. Tracked quick strip (when tracked)
                                if detail.isTracked {
                                    trackedQuickStrip(detail)
                                        .padding(.top, 10)
                                }

                                ruleFactList(detail, proxy: proxy)

                                // 9. Real poster thumbnail (ONLY when an actual stored poster image exists)
                                if let posterURL = store.posterImageURL(for: detail.offer) {
                                    realPosterPreviewRow(detail: detail, posterURL: posterURL)
                                        .padding(.top, 12)
                                }

                                detailDisclosures(detail)
                            }
                            .padding(.horizontal, isCompact ? 16 : 30)
                            .padding(.top, 24)
                            .padding(.bottom, 32)
                        }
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
                        .safeAreaInset(edge: .bottom, spacing: 0) {
                            bottomActionFooter(detail) {
                                inspectOriginal(proxy)
                            }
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
            issuer: detail.offer.issuer,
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

                Menu {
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
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(DRColor.ink)
                        .frame(width: 34, height: 34)
                        .background(DRColor.hover, in: Circle())
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .help("活动操作")
            }
        }
    }

    private func offerHeadlines(_ detail: OfferDetailProjection) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text("\(offerCategoryDisplay(detail.offer.category))  ·  \(formatPublishedAt(detail.offer.publishedAt)) 发布")
                    .font(.system(size: 12))
                    .foregroundStyle(DRColor.dim)
                    .monospacedDigit()
                if !detail.lockedFieldKeys.isEmpty {
                    SemanticTag("已锁定", systemImage: "lock.fill", tone: .neutral)
                }
            }
            .padding(.top, 18)

            // 3. Giant editorial H1 benefit
            Text(detail.offer.benefit)
                .font(.system(size: 26, weight: .bold))
                .tracking(-0.5)
                .foregroundStyle(DRColor.ink)
                .monospacedDigit()
                .padding(.top, 6)

            // 4. Deadline & cadence line
            let scheduleLayout = isCompact ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                : AnyLayout(HStackLayout(spacing: 6))
            scheduleLayout {
                HStack(spacing: 6) {
                    Image(systemName: "clock")
                        .font(.system(size: 13.5))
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
            .font(.system(size: 13))
            .foregroundStyle(DRColor.dim)
            .padding(.top, 8)

            // 5. Optional material change strip
            if let latestChange = detail.changeHistory.last {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .font(.system(size: 12))
                    Text(offerFieldChangeLabel(latestChange))
                }
                .font(.system(size: 12.5, weight: .medium))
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
                            .font(.system(size: 11.5))
                        Text(detail.officialEvidence.contains(where: { supports($0, fact: highlightedFact) })
                            ? "\(highlightedFact.label) · 对应原文已高亮"
                            : "\(highlightedFact.label) · 暂无精确对应的摘录")
                        Spacer()
                        Button("清除定位") { self.highlightedFact = nil }
                            .font(.system(size: 11.5, weight: .semibold))
                            .buttonStyle(.plain)
                    }
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(DRColor.accent)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(DRColor.tint, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }

                if detail.officialEvidence.isEmpty {
                    Text("当前记录暂无官方原文摘录。")
                        .font(.system(size: 13))
                        .foregroundStyle(DRColor.dim)
                } else {
                    ForEach(detail.officialEvidence, id: \.dedupKey) { item in
                        VStack(alignment: .leading, spacing: 4) {
                            Text([item.blockId, String(item.observedAt.prefix(10))].compactMap { $0 }.joined(separator: " · "))
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(DRColor.dim)
                            Text(item.note)
                                .font(.system(size: 13))
                                .foregroundStyle(DRColor.ink)
                                .padding(10)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(
                                    highlightedFact.map { supports(item, fact: $0) } == true ? DRColor.sand : DRColor.page,
                                    in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                                )
                                .textSelection(.enabled)
                        }
                    }
                }
            }
            .id("official-evidence")

            if !detail.communityEvidence.isEmpty {
                EditorialDisclosure("社区反馈 · 非官方", isExpanded: $showCommunityEvidence) {
                    ForEach(detail.communityEvidence, id: \.dedupKey) { item in
                        Text(item.note)
                            .font(.system(size: 13))
                            .foregroundStyle(DRColor.dim)
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(DRColor.page, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                }
            }

            EditorialDisclosure("我的笔记", isExpanded: $showNotesSection) {
                Text(detail.userNotes ?? "尚无笔记")
                    .font(.system(size: 13))
                    .foregroundStyle(detail.userNotes == nil ? DRColor.dim : DRColor.ink)
                Button("编辑笔记") { showNotesSheet = true }
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(DRColor.accent)
                    .buttonStyle(.plain)
            }

            EditorialDisclosure("参与入口和材料", isExpanded: $showMaterialsSection) {
                let posterURL = store.posterImageURL(for: detail.offer)
                if detail.offer.entries.isEmpty {
                    Text("当前记录未提取到参与入口，请按活动规则参与。")
                        .font(.system(size: 12.5))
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
                    .font(.system(size: 12.5))
                    .foregroundStyle(DRColor.dim)
            } else {
                Text(entry.value)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(DRColor.ink)
                    .textSelection(.enabled)
                    .padding(9)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(DRColor.page, in: RoundedRectangle(cornerRadius: 9))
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
                        .buttonStyle(.plain)
                } else if !isPoster {
                    Button("查看详情") { entryPreviewSheet = entry }
                        .buttonStyle(.plain)
                }
            }
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(DRColor.accent)
        }
    }

    private func inspectOriginal(_ proxy: ScrollViewProxy) {
        withAnimation(.easeInOut(duration: 0.18)) {
            showOfficialEvidence = true
            proxy.scrollTo("official-evidence", anchor: .top)
        }
    }

    private func matchboxSection(_ detail: OfferDetailProjection) -> some View {
        let bg: Color = {
            switch detail.fitStatus {
            case .eligible: return DRColor.mint.opacity(0.62)
            case .pending: return DRColor.sand.opacity(0.75)
            case .ineligible: return DRColor.page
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
                    withAnimation(.easeInOut(duration: 0.14)) { showAutoFitReason.toggle() }
                } label: {
                    HStack(spacing: 4) {
                        Text("原自动判断 · \(detail.automaticFitStatus.rawValue)")
                        Image(systemName: showAutoFitReason ? "chevron.down" : "chevron.right")
                            .font(.system(size: 10))
                    }
                    .font(.system(size: 12))
                    .foregroundStyle(DRColor.dim)
                }
                .buttonStyle(.plain)

                if showAutoFitReason {
                    Text(detail.eligibilityExplanation)
                        .font(.system(size: 12.5))
                        .foregroundStyle(DRColor.dim)
                }
            } else {
                Text(detail.eligibilityExplanation)
                    .font(.system(size: 12.5))
                    .foregroundStyle(DRColor.dim)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(bg, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
    }

    private func fitSummary(_ detail: OfferDetailProjection) -> some View {
        Text(detail.isManualFitOverride ? "手动判断" : detail.matchedHoldingsSummary)
            .font(.system(size: 13.5, weight: .semibold))
            .foregroundStyle(DRColor.ink)
    }

    private var adjustFitButton: some View {
        Button("调整") { showFitSheet = true }
            .buttonStyle(.plain)
            .font(.system(size: 12.5, weight: .semibold))
            .foregroundStyle(DRColor.accent)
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
                        .font(.system(size: 13))
                    Text(joined ? "本期已报名" : "已跟踪")
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10.5, weight: .semibold))
                }
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(DRColor.accent)
            }
            .buttonStyle(.plain)

            if !isCompact { Spacer() }

            Button {
                showReminderSheet = true
            } label: {
                Text("提醒 · \(remSummary)")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(DRColor.accent)
            }
            .buttonStyle(.plain)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(DRColor.page, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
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
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(DRColor.ink)
                    Text("点击放大查看原图与标注")
                        .font(.system(size: 12))
                        .foregroundStyle(DRColor.dim)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(DRColor.dim)
            }
            .padding(12)
            .background(DRColor.page, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private func bottomActionFooter(_ detail: OfferDetailProjection, onInspectOriginal: @escaping () -> Void) -> some View {
        ActionDockBar {
            // Primary button: adapts cleanly by eligibility / state (never cluttered)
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

            // Secondary button: confirm enrollment / view tracking / add to tracking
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
        }
    }

    private func perform(_ action: () throws -> Void) {
        do { try action() } catch { errorMessage = error.localizedDescription }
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
                        .background(isHovered ? DRColor.hover : .clear, in: RoundedRectangle(cornerRadius: 10))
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
                    .font(.system(size: 13))
                    .foregroundStyle(DRColor.dim)
                    .frame(width: isCompact ? nil : 84, alignment: .leading)
                Text(value)
                    .font(.system(size: 13.5))
                    .foregroundStyle(DRColor.ink)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if action != nil {
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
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
            HStack {
                Text("我的资格").font(.system(size: 17, weight: .semibold))
                Spacer()
                CircularIconButton(systemImage: "xmark", help: "关闭") { dismiss() }
            }
            Text(detail.eligibilityExplanation)
                .font(.system(size: 13))
                .foregroundStyle(DRColor.dim)
            choice("自动判断 · \(detail.automaticFitStatus.rawValue)", value: nil)
            choice("手动标为适用", value: .eligible)
            choice("手动标为不适用", value: .ineligible)
        }
        .padding(20)
        .frame(width: 360)
        .background(DRColor.paper)
    }

    private func choice(_ label: String, value: FitOverride?) -> some View {
        let selected = detail.offer.fitOverride == value
        return Button {
            onSelect(value)
        } label: {
            HStack {
                Text(label)
                Spacer()
                if selected { Image(systemName: "checkmark") }
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(DRPillButtonStyle(selected ? .secondary : .neutral))
    }
}

// MARK: - Offer Detail Sheets (Edit with Lock, Notes, Merge/Split, AI Summary, Zoomable Poster)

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
            HStack {
                Text("编辑活动字段")
                    .font(.system(size: 17, weight: .semibold))
                Spacer()
                CircularIconButton(systemImage: "xmark", help: "关闭") { dismiss() }
            }

            Form {
                TextField("活动名称", text: $title)
                TextField("优惠与门槛", text: $benefit)
                TextField("截止时间（选填）", text: $deadline)
                TextField("参与路径（选填）", text: $path)
            }
            .formStyle(.grouped)

            if !lockedKeys.isEmpty {
                HStack(spacing: 6) {
                    Text("已锁定字段：")
                        .font(.system(size: 12))
                        .foregroundStyle(DRColor.dim)
                    ForEach(lockedKeys.sorted(), id: \.self) { key in
                        Button {
                            do {
                                try store.unlockOfferField(offerId: detail.id, fieldKey: key)
                            } catch {
                                errorMessage = error.localizedDescription
                            }
                        } label: {
                            HStack(spacing: 3) {
                                Text(key)
                                Image(systemName: "lock.open")
                            }
                            .font(.system(size: 11.5))
                            .foregroundStyle(DRColor.accent)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(DRColor.tint, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            if let errorMessage {
                Text(errorMessage)
                    .font(.system(size: 12))
                    .foregroundStyle(DRColor.danger)
            }

            HStack {
                Button("取消") { dismiss() }
                    .buttonStyle(.drNeutral)
                Spacer()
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
                .buttonStyle(.drPrimary)
            }
        }
        .padding(20)
        .frame(width: 460)
        .background(DRColor.paper)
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
            HStack {
                Text("我的笔记")
                    .font(.system(size: 17, weight: .semibold))
                Spacer()
                CircularIconButton(systemImage: "xmark", help: "关闭") { dismiss() }
            }

            TextEditor(text: $notes)
                .font(.system(size: 13.5))
                .frame(height: 120)
                .padding(8)
                .background(DRColor.page, in: RoundedRectangle(cornerRadius: 10, style: .continuous))

            if let errorMessage {
                Text(errorMessage).font(.system(size: 12)).foregroundStyle(DRColor.danger)
            }

            HStack {
                Button("取消") { dismiss() }
                    .buttonStyle(.drNeutral)
                Spacer()
                Button("保存笔记") {
                    do {
                        try store.updateUserNotes(offerId: detail.id, notes: notes)
                        dismiss()
                    } catch {
                        errorMessage = error.localizedDescription
                    }
                }
                .buttonStyle(.drPrimary)
            }
        }
        .padding(20)
        .frame(width: 420)
        .background(DRColor.paper)
    }
}

struct OfferAISummarySheet: View {
    let markdown: String
    let hasOriginal: Bool
    let onInspectOriginal: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("按需总结")
                    .font(.system(size: 17, weight: .semibold))
                Spacer()
                CircularIconButton(systemImage: "xmark", help: "关闭") { dismiss() }
            }

            Text(markdown)
                .font(.system(size: 13.5))
                .foregroundStyle(DRColor.ink)
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(DRColor.page, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .textSelection(.enabled)

            HStack {
                Text("AI 辅助摘要，以原文为准。")
                    .font(.system(size: 12))
                    .foregroundStyle(DRColor.dim)
                Spacer()
                if hasOriginal {
                    Button("核对原文", action: onInspectOriginal)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(DRColor.accent)
                        .buttonStyle(.plain)
                }
            }
        }
        .padding(20)
        .frame(width: 430)
        .background(DRColor.paper)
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
            HStack {
                Text("合并重复活动 / 拆分来源")
                    .font(.system(size: 17, weight: .semibold))
                Spacer()
                CircularIconButton(systemImage: "xmark", help: "关闭") { dismiss() }
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("吸收合并到另一条活动")
                    .font(.system(size: 13.5, weight: .semibold))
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
                .buttonStyle(.drSecondary)
            }
            .padding(14)
            .background(DRColor.page, in: RoundedRectangle(cornerRadius: 12, style: .continuous))

            VStack(alignment: .leading, spacing: 8) {
                Text("从当前活动拆分部分来源")
                    .font(.system(size: 13.5, weight: .semibold))
                if distinctSourceIds.count < 2 {
                    Text("至少需要两条来源才能拆分。")
                        .font(.system(size: 12.5))
                        .foregroundStyle(DRColor.dim)
                } else {
                    ForEach(distinctSourceIds, id: \.self) { sid in
                        let note = detail.offer.evidence.first(where: { $0.sourceId == sid })?.note ?? sid
                        Toggle(isOn: Binding(
                            get: { selectedSplitSourceIds.contains(sid) },
                            set: { on in
                                if on { selectedSplitSourceIds.insert(sid) } else { selectedSplitSourceIds.remove(sid) }
                            }
                        )) {
                            Text("\(sid)：\(note)")
                                .font(.system(size: 12))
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
                    .buttonStyle(.drPrimary)
                }
            }
            .padding(14)
            .background(DRColor.page, in: RoundedRectangle(cornerRadius: 12, style: .continuous))

            if let errorMessage {
                Text(errorMessage)
                    .font(.system(size: 12))
                    .foregroundStyle(DRColor.danger)
            }
        }
        .padding(20)
        .frame(width: 470)
        .background(DRColor.paper)
    }
}

struct OfferPosterZoomSheet: View {
    let detail: OfferDetailProjection
    let posterURL: URL?
    @Environment(\.dismiss) private var dismiss
    @State private var isZoomed: Bool

    init(detail: OfferDetailProjection, posterURL: URL?, isZoomed: Bool = false) {
        self.detail = detail
        self.posterURL = posterURL
        _isZoomed = State(initialValue: isZoomed)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                IssuerMarkView(issuer: detail.offer.issuer, size: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text(detail.offer.title)
                        .font(.system(size: 15, weight: .semibold))
                    Text("\(detail.offer.issuer) · 原图与标注")
                        .font(.system(size: 12))
                        .foregroundStyle(DRColor.dim)
                }
                Spacer()
                Button(isZoomed ? "还原 100%" : "放大查看") {
                    withAnimation(.easeInOut(duration: 0.2)) { isZoomed.toggle() }
                }
                .buttonStyle(.drCompactSecondary)
                CircularIconButton(systemImage: "xmark", help: "关闭") { dismiss() }
            }

            #if canImport(AppKit)
            if let posterURL, let nsImage = NSImage(contentsOf: posterURL) {
                ScrollView([.horizontal, .vertical]) {
                    Image(nsImage: nsImage)
                        .resizable()
                        .scaledToFit()
                        .frame(width: isZoomed ? 820 : 480)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .frame(maxHeight: 460)
            } else {
                Text("当前活动未缓存本地海报原图。")
                    .font(.system(size: 13))
                    .foregroundStyle(DRColor.dim)
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: 160)
                    .background(DRColor.page, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            #endif

            if let firstOfficial = detail.officialEvidence.first {
                Text("原文摘录：\(firstOfficial.note)")
                    .font(.system(size: 12))
                    .foregroundStyle(DRColor.dim)
            }
        }
        .padding(20)
        .frame(width: 540)
        .background(DRColor.paper)
    }
}
