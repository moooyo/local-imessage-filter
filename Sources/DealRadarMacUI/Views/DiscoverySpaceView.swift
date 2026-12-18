import DealRadarCore
import SwiftUI
#if canImport(AppKit)
import AppKit
#endif

/// Institution sub-space switcher (`活动 | 跟踪 | 卡片权益`, or `活动 | 跟踪` for airlines).
public struct InstitutionSpaceSwitcherView: View {
    @Bindable var store: WorkspaceStore

    public init(store: WorkspaceStore) {
        self.store = store
    }

    public var body: some View {
        let spaces: [PrimarySpace] = store.isSelectedInstitutionAirline
            ? [.discovery, .tracking]
            : [.discovery, .tracking, .wallet]

        Picker("机构子空间", selection: $store.institutionSpace) {
            ForEach(spaces, id: \.self) { space in
                Text(space.institutionTabTitle).tag(space)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .frame(maxWidth: .infinity)
        .accessibilityLabel("机构子空间")
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 4)
    }
}

/// Clean 3-line benefit-led Discovery row matching `Main.dc.html` and `Institution.dc.html`.
public struct DiscoveryOfferRowView: View {
    let summary: OfferSummary
    let store: WorkspaceStore?
    let isSelected: Bool
    let showDateInMeta: Bool
    let hideIssuerLogo: Bool
    let onSelect: (() -> Void)?
    let onEdit: (() -> Void)?

    @Environment(\.colorSchemeContrast) private var contrast
    @State private var isHovered = false
    @State private var confirmIgnoreSeries = false
    @State private var confirmDelete = false
    @State private var errorMessage: String?

    public init(
        summary: OfferSummary,
        store: WorkspaceStore? = nil,
        isSelected: Bool = false,
        showDateInMeta: Bool = false,
        hideIssuerLogo: Bool = false,
        onSelect: (() -> Void)? = nil,
        onEdit: (() -> Void)? = nil
    ) {
        self.summary = summary
        self.store = store
        self.isSelected = isSelected
        self.showDateInMeta = showDateInMeta
        self.hideIssuerLogo = hideIssuerLogo
        self.onSelect = onSelect
        self.onEdit = onEdit
    }

    public var body: some View {
        HStack(alignment: .top, spacing: 11) {
            if !hideIssuerLogo {
                IssuerMarkView(issuer: summary.offer.issuer, size: 34, cornerRadius: 9)
                    .padding(.top, 1)
            }

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    if hideIssuerLogo {
                        Text(rowTimeDisplay)
                            .font(DRFont.footnote)
                            .foregroundStyle(DRColor.dim)
                            .monospacedDigit()
                            .lineLimit(1)
                    } else {
                        Text(IssuerRegistry.canonicalName(for: summary.offer.issuer))
                            .font(DRFont.footnote)
                            .foregroundStyle(DRColor.dim)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 4)

                    if summary.offer.isFavorite {
                        Image(systemName: "star.fill")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(DRColor.gold)
                            .accessibilityLabel("已收藏")
                    }

                    if summary.isTracked {
                        Image(systemName: "checklist")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(DRColor.accent)
                            .accessibilityLabel("已跟踪")
                    }

                    if !hideIssuerLogo {
                        Text(rowTimeDisplay)
                            .font(DRFont.footnote)
                            .foregroundStyle(DRColor.dim)
                            .monospacedDigit()
                    }
                }

                let rowHeadline = offerPrimaryHeadline(summary.offer)
                Text(rowHeadline.headline)
                    .font(DRFont.rowTitle)
                    .foregroundStyle(DRColor.ink)
                    .lineLimit(2)
                    .monospacedDigit()

                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    FitStatusBadge(status: summary.fitStatus)
                        .layoutPriority(2)

                    let subtitle = summary.conditionSummary.isEmpty
                        ? (rowHeadline.detailSummary ?? summary.offer.title)
                        : summary.conditionSummary
                    Text(subtitle)
                        .font(DRFont.footnote)
                        .foregroundStyle(DRColor.dim)
                        .lineLimit(1)

                    Spacer(minLength: 2)

                    if let deadline = formattedRowDeadline {
                        Text(deadline.text)
                            .font(DRFont.footnote.weight(deadline.isSoon ? .semibold : .regular))
                            .foregroundStyle(deadline.isSoon ? DRColor.gold : DRColor.dim)
                            .monospacedDigit()
                            .lineLimit(1)
                            .layoutPriority(1)
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(
            isSelected ? DRColor.tint : (isHovered ? DRColor.hover : .clear),
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
        .overlay {
            if contrast == .increased && isSelected {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(DRColor.accent.opacity(0.6), lineWidth: 1)
                    .allowsHitTesting(false)
            }
        }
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
                    Label(summary.isTracked ? "停止跟踪" : "加入跟踪", systemImage: summary.isTracked ? "xmark.circle" : "checklist")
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

    private var rowTimeDisplay: String {
        let iso = summary.offer.publishedAt
        if showDateInMeta || hideIssuerLogo {
            return shortMonthDay(iso)
        }
        if let date = ISO8601Timestamp.date(from: iso) {
            let c = Calendar(identifier: .gregorian).dateComponents(in: .current, from: date)
            if let h = c.hour, let m = c.minute {
                return String(format: "%02d:%02d", h, m)
            }
        }
        if iso.count >= 16 {
            let start = iso.index(iso.startIndex, offsetBy: 11)
            let end = iso.index(iso.startIndex, offsetBy: 16)
            return String(iso[start..<end])
        }
        return shortMonthDay(iso)
    }

    private static let hiddenDeadlinePlaceholders: Set<String> = [
        "长期有效", "未记录", "未注明", "暂无", "未知", "长期", "不限", "无", "无截止日"
    ]

    private var formattedRowDeadline: (text: String, isSoon: Bool)? {
        let raw = summary.deadlineDisplay.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty, !Self.hiddenDeadlinePlaceholders.contains(raw) else { return nil }
        let isSoon: Bool = {
            guard let ref = store?.referenceDate else { return false }
            let candidate = summary.offer.planningRules?.enrollmentDeadline ?? summary.offer.deadline
            guard let candidate, let parsed = CalendarPlanner.parseDeadline(candidate) else { return false }
            let day: CivilDate = switch parsed {
            case .dateOnly(let d): d
            case .timed(let dt): CalendarPlanner.civilDate(of: dt, in: .current)
            }
            let diff = daysBetween(ref, day)
            return diff >= 0 && diff <= 7
        }()
        let display: String = {
            if let parsed = CalendarPlanner.parseDeadline(raw) {
                switch parsed {
                case .dateOnly(let d): return "\(d.month)/\(d.day) 截止"
                case .timed(let dt):
                    let c = Calendar(identifier: .gregorian).dateComponents(in: .current, from: dt)
                    return String(format: "%d/%d %02d:%02d", c.month ?? 1, c.day ?? 1, c.hour ?? 0, c.minute ?? 0)
                }
            }
            if let normalized = Self.normalizeShortDeadlineDate(raw) {
                return "\(normalized) 截止"
            }
            return raw
        }()
        return (display, isSoon)
    }

    private static func normalizeShortDeadlineDate(_ raw: String) -> String? {
        let trimmed = raw
            .replacingOccurrences(of: "截止", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        // Match YYYY.M.D, YYYY/M/D, YYYY-M-D, M.D, M/D, or M月D日
        if let regex = try? NSRegularExpression(pattern: #"^(?:20\d{2}[./\-年])?(\d{1,2})[./\-月](\d{1,2})日?$"#) {
            let ns = trimmed as NSString
            if let match = regex.firstMatch(in: trimmed, range: NSRange(location: 0, length: ns.length)),
               let m = Int(ns.substring(with: match.range(at: 1))),
               let d = Int(ns.substring(with: match.range(at: 2))),
               (1...12).contains(m), (1...31).contains(d) {
                return "\(m)/\(d)"
            }
        }
        return nil
    }

    private func shortMonthDay(_ iso: String) -> String {
        if let date = ISO8601Timestamp.date(from: iso) {
            let day = CalendarPlanner.civilDate(of: date, in: .current)
            return "\(day.month)月\(day.day)日"
        }
        guard iso.count >= 10 else { return iso }
        let parts = String(iso.prefix(10)).split(separator: "-")
        if parts.count == 3, let m = Int(parts[1]), let d = Int(parts[2]) {
            return "\(m)月\(d)日"
        }
        return String(iso.prefix(10))
    }
}

/// Keeps list rows and detail hero headlines punchy when AI extraction places a multi-clause rule paragraph into `benefit`.
private func offerPrimaryHeadline(_ offer: OfferRecord) -> (headline: String, detailSummary: String?) {
    let benefit = offer.benefit.trimmingCharacters(in: .whitespacesAndNewlines)
    let title = offer.title.trimmingCharacters(in: .whitespacesAndNewlines)
    if benefit.count > 32, !title.isEmpty, title.count < benefit.count, title.count <= 28 {
        return (title, benefit)
    }
    return (benefit.isEmpty ? title : benefit, nil)
}

/// Discovery list top filter bar: `[按时间 ▾]` | centered opaque `[↑ N 个新活动]` | `[筛选]`.
public struct DiscoveryFilterHeaderView: View {
    @Bindable var store: WorkspaceStore
    let onAcknowledgeNewArrival: (() -> Void)?
    @State private var showFilterSheet = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(store: WorkspaceStore, onAcknowledgeNewArrival: (() -> Void)? = nil) {
        self.store = store
        self.onAcknowledgeNewArrival = onAcknowledgeNewArrival
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Picker("排序方式", selection: $store.sortOrder) {
                    ForEach(DiscoverySortOrder.allCases) { order in
                        Text(order.title).tag(order)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .controlSize(.small)
                .fixedSize()
                .accessibilityLabel("排序方式")

                Spacer(minLength: 4)

                if store.pendingNewArrivalOfferId != nil {
                    Button {
                        if let onAcknowledgeNewArrival {
                            onAcknowledgeNewArrival()
                        } else {
                            store.acknowledgeNewArrival()
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "arrow.up")
                                .font(.system(size: 10, weight: .bold))
                            Text("\(max(1, store.pendingNewArrivalCount)) 个新活动")
                                .font(DRFont.footnoteStrong)
                                .monospacedDigit()
                        }
                        .foregroundStyle(DRColor.accent)
                        .padding(.horizontal, 14)
                        .frame(height: 26)
                        .background(DRColor.tint, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("discovery.newArrivals")
                }

                Spacer(minLength: 4)

                Button {
                    showFilterSheet = true
                } label: {
                    let count = (store.discoveryFitMode != .defaultRelevant ? 1 : 0)
                        + store.selectedIssuerFilters.count
                        + store.selectedCategoryFilters.count
                    Label(count > 0 ? "筛选 · \(count)" : "筛选", systemImage: "line.3.horizontal.decrease")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .tint(store.hasActiveDiscoveryFilters ? DRColor.accent : nil)
                .help("筛选（资格、机构、类别、收藏）")
                .sheet(isPresented: $showFilterSheet) {
                    DiscoveryFilterSheetView(store: store)
                }
            }
            .frame(minHeight: 34)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.16), value: store.pendingNewArrivalOfferId)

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
        .padding(.top, 4)
        .padding(.bottom, 4)
    }

    private func activeFilterToken(_ label: String, onRemove: @escaping () -> Void) -> some View {
        Button(action: onRemove) {
            HStack(spacing: 4) {
                Text(label)
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
            }
            .font(DRFont.captionStrong)
            .foregroundStyle(DRColor.accent)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(DRColor.tint, in: Capsule())
        }
        .buttonStyle(.plain)
    }
}

/// 4-Dimension Discovery filter sheet with opaque sheet surface.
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
            .padding(.horizontal, 22)
            .padding(.top, 20)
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
                            Text("仅看收藏")
                                .font(DRFont.calloutStrong)
                                .foregroundStyle(DRColor.ink)
                        }
                        .toggleStyle(.switch)
                        .padding(12)
                        .drElevatedCard(cornerRadius: 14)
                    }
                }
                .padding(.horizontal, 22)
                .padding(.bottom, 22)
            }
            .scrollEdgeEffectStyle(.soft, for: .top)
            .scrollEdgeEffectStyle(.soft, for: .bottom)

            Divider()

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
            .padding(.horizontal, 22)
            .padding(.vertical, 14)
        }
        .onKeyPress(.escape) {
            dismiss()
            return .handled
        }
        .drOpaqueSheetSurface()
        .frame(width: 460, height: 540)
    }

    @ViewBuilder
    private func filterPill(_ title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        let btn = Button(action: action) {
            Text(title)
                .lineLimit(1)
                .minimumScaleFactor(0.9)
                .frame(maxWidth: .infinity)
        }
        .buttonBorderShape(.capsule)
        .controlSize(.small)
        .accessibilityAddTraits(isSelected ? .isSelected : [])

        if isSelected {
            btn.buttonStyle(.borderedProminent)
        } else {
            btn.buttonStyle(.bordered)
        }
    }
}

/// Opaque Editorial Offer Detail view matching `Main.dc.html` & `Institution.dc.html`.
/// Primary item actions (Favorite, More, Track) live in the detail toolbar — no floating glass dock in content.
public struct OfferDetailView: View {
    let store: WorkspaceStore
    let offerId: String
    let ui: PreviewUIActions?
    @Environment(\.isCompactDetail) private var isCompact
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var showFullEvidence = false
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
    @State private var openingWxDBSourceId: String?
    @State private var errorMessage: String?

    public init(store: WorkspaceStore, offerId: String, ui: PreviewUIActions? = nil) {
        self.store = store
        self.offerId = offerId
        self.ui = ui
    }

    public var body: some View {
        Group {
            if let detail = store.offerDetail(offerId: offerId) {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 16) {
                            recordHeader(detail)

                            offerHeadlines(detail)

                            statusAndNextStepRow(detail)

                            metadataFactsStrip(detail)

                            participationConditionsSection(detail)

                            officialEvidenceSection(detail)
                                .id("official-evidence")

                            if let latestChange = detail.changeHistory.last {
                                changeNoticeBanner(latestChange, proxy: proxy)
                            }

                            if let posterURL = store.posterImageURL(for: detail.offer) {
                                realPosterPreviewRow(detail: detail, posterURL: posterURL)
                            }

                            bottomUtilityRow(detail)
                        }
                        .padding(.horizontal, isCompact ? 16 : 36)
                        .padding(.top, 18)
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
                }
                .background(DRColor.paper)
                .onChange(of: ui?.detailActionTrigger) { _, _ in
                    guard let action = ui?.pendingDetailAction else { return }
                    switch action {
                    case .editOffer(let id) where id == offerId:
                        ui?.pendingDetailAction = nil
                        showEditSheet = true
                    case .offerNotes(let id) where id == offerId:
                        ui?.pendingDetailAction = nil
                        showNotesSheet = true
                    case .offerSummary(let id) where id == offerId:
                        ui?.pendingDetailAction = nil
                        openSummary(for: detail.offer)
                    case .offerMergeSplit(let id) where id == offerId:
                        ui?.pendingDetailAction = nil
                        showMergeSplitSheet = true
                    case .offerIgnoreSeries(let id) where id == offerId:
                        ui?.pendingDetailAction = nil
                        confirmIgnoreSeries = true
                    case .offerDelete(let id) where id == offerId:
                        ui?.pendingDetailAction = nil
                        confirmDeleteOffer = true
                    default:
                        break
                    }
                }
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
                    OfferPosterZoomSheet(store: store, detail: detail, posterURL: store.posterImageURL(for: detail.offer))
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

    // MARK: - 1. Header

    private func recordHeader(_ detail: OfferDetailProjection) -> some View {
        let primary = offerPrimaryHeadline(detail.offer)
        let subtitle: String = primary.detailSummary != nil
            ? "\(formatPublishedDate(detail.offer.publishedAt)) 发布"
            : "\(detail.offer.title) · \(formatPublishedDate(detail.offer.publishedAt)) 发布"
        return RecordIdentityHeaderView(
            issuer: IssuerRegistry.canonicalName(for: detail.offer.issuer),
            subtitle: subtitle,
            onTapIssuer: {
                let key = IssuerRegistry.canonicalKey(for: detail.offer.issuer)
                store.openInstitution(WorkspacePaymentGrouping.otherPaymentPlatformKeys.contains(key)
                    ? WorkspacePaymentGrouping.otherPaymentPlatformKey : key)
            }
        ) {
            if !detail.lockedFieldKeys.isEmpty {
                SemanticTag("已锁定", systemImage: "lock.fill", tone: .neutral)
            }
        }
    }

    // MARK: - 2. Hero Benefit

    private func offerHeadlines(_ detail: OfferDetailProjection) -> some View {
        let primary = offerPrimaryHeadline(detail.offer)
        let headlineLen = primary.headline.count
        let heroFont: Font = headlineLen <= 12
            ? DRFont.benefitHero
            : (headlineLen <= 18 ? .system(size: 24, weight: .bold) : .system(size: 21, weight: .bold))

        return VStack(alignment: .leading, spacing: 6) {
            Text(primary.headline)
                .font(heroFont)
                .tracking(headlineLen <= 12 ? -0.4 : -0.2)
                .lineSpacing(3)
                .foregroundStyle(DRColor.ink)
                .monospacedDigit()

            if let detailSummary = primary.detailSummary {
                Text(detailSummary)
                    .font(DRFont.body)
                    .foregroundStyle(DRColor.dim)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
            }

            let subline = heroSubline(detail)
            if !subline.isEmpty {
                Text(subline)
                    .font(.system(size: 14))
                    .foregroundStyle(DRColor.dim)
                    .monospacedDigit()
                    .accessibilityIdentifier("offer.detail.cadence")
            }
        }
    }

    private func heroSubline(_ detail: OfferDetailProjection) -> String {
        var parts: [String] = []
        if let quota = detail.offer.planningRules?.periodQuota {
            let periodName: String = switch quota.period {
            case .daily: "今日"
            case .weekly: "本周"
            case .monthly: "本月"
            case .quarterly: "本季"
            case .yearly: "本年"
            case .total: "累计"
            }
            parts.append("\(periodName)还可参与 \(quota.count) 次")
        }
        if let cadence = detail.offer.cadence, !cadence.isEmpty {
            parts.append(cadence)
        } else if parts.isEmpty {
            parts.append(offerCategoryDisplay(detail.offer.category))
        }
        return parts.joined(separator: " · ")
    }

    // MARK: - 3. Two-Column Status + Next Step Cards

    private func statusAndNextStepRow(_ detail: OfferDetailProjection) -> some View {
        let primaryEntry = detail.offer.entries.first(where: { entry in
            EntryPresentationMode.classify(entry) != .posterSunCode || store.posterImageURL(for: detail.offer) != nil
        })
        let hasNextStep = primaryEntry != nil
            || detail.offer.planningRules?.enrollmentDeadline != nil
            || detail.openOccurrence != nil

        let layout = (isCompact || !hasNextStep)
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 12))

        return layout {
            applicabilityCard(detail)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

            if hasNextStep {
                nextStepCard(detail, primaryEntry: primaryEntry)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func applicabilityCard(_ detail: OfferDetailProjection) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                FitStatusBadge(status: detail.fitStatus)
                Text(detail.isManualFitOverride ? "手动判断" : detail.matchedHoldingsSummary.replacingOccurrences(of: " · ", with: " ··"))
                    .font(DRFont.subheadlineStrong)
                    .foregroundStyle(DRColor.ink)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Button("调整") { showFitSheet = true }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }

            if detail.isManualFitOverride {
                Button {
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.14)) { showAutoFitReason.toggle() }
                } label: {
                    HStack(spacing: 4) {
                        Text("原自动判断 · \(detail.automaticFitStatus.rawValue)")
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9, weight: .semibold))
                            .rotationEffect(.degrees(showAutoFitReason ? 90 : 0))
                    }
                    .font(DRFont.footnote)
                    .foregroundStyle(DRColor.dim)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if showAutoFitReason {
                    Text(detail.eligibilityExplanation)
                        .font(DRFont.footnote)
                        .foregroundStyle(DRColor.dim)
                        .transition(reduceMotion ? .identity : .opacity)
                }
            } else {
                Text(detail.eligibilityExplanation)
                    .font(DRFont.footnote)
                    .foregroundStyle(DRColor.dim)
                    .lineSpacing(2)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .drElevatedCard(cornerRadius: 14)
    }

    private func nextStepCard(_ detail: OfferDetailProjection, primaryEntry: OfferEntry?) -> some View {
        let deadlineRaw = detail.offer.planningRules?.enrollmentDeadline ?? detail.offer.deadline
        let deadlineText: String = {
            if let enroll = detail.offer.planningRules?.enrollmentDeadline {
                return "\(formatFriendlyDeadline(enroll)) 前报名"
            }
            if let raw = deadlineRaw {
                return "\(formatFriendlyDeadline(raw)) 截止"
            }
            return detail.deadlineDisplay
        }()
        let remaining = deadlineRaw.flatMap { remainingDaysText(for: $0, from: store.referenceDate) }

        return VStack(alignment: .leading, spacing: 10) {
            if isCompact {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text("下一步")
                            .font(DRFont.footnoteStrong)
                            .foregroundStyle(DRColor.accent)
                        Spacer(minLength: 4)
                        if let remaining {
                            Text(remaining)
                                .font(DRFont.footnoteStrong)
                                .foregroundStyle(DRColor.gold)
                                .monospacedDigit()
                        }
                    }
                    Text(deadlineText)
                        .font(DRFont.subheadlineStrong)
                        .foregroundStyle(DRColor.ink)
                        .monospacedDigit()
                        .accessibilityIdentifier("offer.detail.deadline")
                }
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("下一步")
                        .font(DRFont.footnoteStrong)
                        .foregroundStyle(DRColor.accent)
                    Text(deadlineText)
                        .font(DRFont.subheadlineStrong)
                        .foregroundStyle(DRColor.ink)
                        .monospacedDigit()
                        .lineLimit(1)
                        .accessibilityIdentifier("offer.detail.deadline")
                    Spacer(minLength: 4)
                    if let remaining {
                        Text(remaining)
                            .font(DRFont.footnoteStrong)
                            .foregroundStyle(DRColor.gold)
                            .monospacedDigit()
                            .fixedSize(horizontal: true, vertical: false)
                    }
                }
            }

            HStack(spacing: 8) {
                if let primaryEntry {
                    EntrySplitActionControl(
                        entry: primaryEntry,
                        prominent: false,
                        compact: true,
                        onCopied: { msg, url in store.showToast(msg, openURL: url) },
                        posterImageURL: store.posterImageURL(for: detail.offer),
                        onOpenPoster: { showPosterSheet = true }
                    )
                }

                if detail.fitStatus == .eligible, let occ = detail.openOccurrence, occ.canConfirmNow {
                    Button("我已报名") {
                        perform { _ = try store.confirmOpenOccurrence(identity: occ.identity) }
                    }
                    .buttonStyle(.drCompactPrimary)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(DRColor.tint, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    // MARK: - 4. Three-Column Facts Strip

    private func metadataFactsStrip(_ detail: OfferDetailProjection) -> some View {
        let facts: [(label: String, value: String)] = [
            ("活动时间", detail.offer.deadline.map { formatFriendlyDeadline($0) } ?? "长期有效"),
            ("次数与上限", quotaAndCapText(detail)),
            ("奖励方式", rewardMethodText(detail))
        ]

        return Group {
            if isCompact {
                VStack(spacing: 0) {
                    ForEach(Array(facts.enumerated()), id: \.offset) { idx, item in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(item.label)
                                .font(DRFont.caption)
                                .foregroundStyle(DRColor.dim)
                            Text(item.value)
                                .font(DRFont.subheadlineStrong)
                                .foregroundStyle(DRColor.ink)
                                .monospacedDigit()
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        if idx < facts.count - 1 {
                            Rectangle().fill(DRColor.line).frame(height: 1)
                        }
                    }
                }
            } else {
                HStack(spacing: 0) {
                    ForEach(Array(facts.enumerated()), id: \.offset) { idx, item in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.label)
                                .font(DRFont.caption)
                                .foregroundStyle(DRColor.dim)
                            Text(item.value)
                                .font(DRFont.subheadlineStrong)
                                .foregroundStyle(DRColor.ink)
                                .monospacedDigit()
                                .lineLimit(2)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                        .overlay(alignment: .leading) {
                            if idx > 0 {
                                Rectangle().fill(DRColor.line).frame(width: 1)
                            }
                        }
                    }
                }
            }
        }
        .drElevatedCard(cornerRadius: 14)
    }

    private func quotaAndCapText(_ detail: OfferDetailProjection) -> String {
        if let quota = detail.offer.planningRules?.periodQuota {
            let p: String = switch quota.period {
            case .daily: "每日"
            case .weekly: "每周"
            case .monthly: "每月"
            case .quarterly: "每季"
            case .yearly: "每年"
            case .total: "共"
            }
            return "\(p) \(quota.count) 次"
        }
        if let cadence = detail.offer.cadence, !cadence.isEmpty {
            return cadence
        }
        return "见活动规则"
    }

    private func rewardMethodText(_ detail: OfferDetailProjection) -> String {
        switch detail.offer.category {
        case .directDiscount: return "支付时立减"
        case .taskCampaign: return "达标返奖励"
        case .timedDrop: return "限量抢兑"
        case .cardApply: return "开卡达标礼"
        case .pointsBonus: return "积分 / 里程"
        }
    }

    // MARK: - 5. Participation Conditions

    @ViewBuilder
    private func participationConditionsSection(_ detail: OfferDetailProjection) -> some View {
        let cardsValue = detail.ruleFacts.first(where: { $0.label.contains("适用") || $0.label.contains("对象") })?.value
            ?? detail.matchedHoldingsSummary
        let channelValue = detail.offer.planningRules?.paymentChannel
            ?? detail.offer.path
            ?? detail.ruleFacts.first(where: { $0.label.contains("路径") || $0.label.contains("渠道") })?.value
        let exclusions = (detail.offer.fitPredicate?.exclusions ?? []).filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

        let rows: [(label: String, value: String, isWarning: Bool)] = {
            var list: [(label: String, value: String, isWarning: Bool)] = []
            if !cardsValue.isEmpty {
                list.append(("适用卡片", cardsValue, false))
            }
            if let channelValue, !channelValue.isEmpty {
                list.append(("消费渠道", channelValue, false))
            }
            if !exclusions.isEmpty {
                list.append(("不参与", exclusions.joined(separator: "；"), true))
            }
            return list
        }()

        if !rows.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("参与条件")
                    .font(DRFont.bodyStrong)
                    .foregroundStyle(DRColor.ink)

                VStack(spacing: 0) {
                    ForEach(Array(rows.enumerated()), id: \.offset) { idx, row in
                        let layout = isCompact
                            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 3))
                            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 16))
                        layout {
                            Text(row.label)
                                .font(DRFont.body)
                                .foregroundStyle(DRColor.dim)
                                .frame(width: isCompact ? nil : 72, alignment: .leading)

                            if row.isWarning {
                                HStack(alignment: .firstTextBaseline, spacing: 6) {
                                    Image(systemName: "exclamationmark.triangle")
                                        .font(.system(size: 12, weight: .semibold))
                                    Text(row.value)
                                }
                                .font(DRFont.bodyStrong)
                                .foregroundStyle(DRColor.gold)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            } else {
                                Text(row.value)
                                    .font(DRFont.body)
                                    .foregroundStyle(DRColor.ink)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)

                        if idx < rows.count - 1 {
                            Rectangle().fill(DRColor.line).frame(height: 1)
                        }
                    }
                }
                .drElevatedCard(cornerRadius: 14)
            }
        }
    }

    // MARK: - 6. Official Evidence & Source Chips

    private func officialEvidenceSection(_ detail: OfferDetailProjection) -> some View {
        let allEvidence = detail.officialEvidence + detail.communityEvidence
        let primaryNote = detail.officialEvidence.first?.note ?? detail.communityEvidence.first?.note

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("官方原文")
                    .font(DRFont.bodyStrong)
                    .foregroundStyle(DRColor.ink)
                if !allEvidence.isEmpty {
                    Text("\(allEvidence.count) 个来源")
                        .font(DRFont.footnote)
                        .foregroundStyle(DRColor.dim)
                        .monospacedDigit()
                }
                Spacer()
                if allEvidence.count > 1 || (primaryNote?.count ?? 0) > 68 {
                    Button(showFullEvidence ? "收起" : "展开全文") {
                        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) {
                            showFullEvidence.toggle()
                        }
                    }
                    .font(DRFont.footnote)
                    .foregroundStyle(DRColor.accent)
                    .buttonStyle(.plain)
                }
            }

            VStack(alignment: .leading, spacing: 10) {
                if let primaryNote {
                    Text(highlightedEvidenceText(primaryNote, benefit: detail.offer.benefit))
                        .font(DRFont.body)
                        .foregroundStyle(DRColor.ink)
                        .lineSpacing(4)
                        .lineLimit(showFullEvidence ? nil : 3)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    if showFullEvidence {
                        ForEach(Array(allEvidence.dropFirst()), id: \.dedupKey) { item in
                            Rectangle().fill(DRColor.line).frame(height: 1)
                            VStack(alignment: .leading, spacing: 4) {
                                if item.kind == .community {
                                    Text("社区反馈 · \(item.speaker ?? "群友") · \(String(item.observedAt.prefix(10)))")
                                        .font(DRFont.captionStrong)
                                        .foregroundStyle(DRColor.dim)
                                }
                                Text(item.note)
                                    .font(DRFont.body)
                                    .foregroundStyle(item.kind == .community ? DRColor.dim : DRColor.ink)
                                    .lineSpacing(3)
                                    .textSelection(.enabled)
                            }
                        }
                    }
                } else {
                    Text("暂无官方原文摘录。")
                        .font(DRFont.body)
                        .foregroundStyle(DRColor.dim)
                }

                if !allEvidence.isEmpty {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 6) {
                            ForEach(allEvidence, id: \.dedupKey) { item in
                                sourceChip(item)
                            }
                        }
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(allEvidence, id: \.dedupKey) { item in
                                sourceChip(item)
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .drElevatedCard(cornerRadius: 14)
        }
    }

    private func highlightedEvidenceText(_ note: String, benefit: String) -> AttributedString {
        var attr = AttributedString(note)
        let noteLen = max(1, note.count)
        let candidates = [
            benefit,
            benefit.replacingOccurrences(of: "¥", with: "").trimmingCharacters(in: .whitespaces),
        ].filter { $0.count >= 4 && Double($0.count) / Double(noteLen) <= 0.65 }

        for target in candidates {
            if let range = attr.range(of: target) {
                attr[range].backgroundColor = DRColor.evidenceHighlight
                return attr
            }
        }
        if let regex = try? NSRegularExpression(pattern: "(立减\\s*\\d+\\s*元[^。；，]*|再减\\s*\\d+\\s*元[^。；，]*|满\\s*\\d+\\s*元[^。；]*|每月[^。；，]*次)") {
            let ns = note as NSString
            if let match = regex.firstMatch(in: note, range: NSRange(location: 0, length: ns.length)),
               Double(match.range.length) / Double(noteLen) <= 0.7,
               let swiftRange = Range(match.range, in: note),
               let attrRange = Range(swiftRange, in: attr) {
                attr[attrRange].backgroundColor = DRColor.evidenceHighlight
            }
        }
        return attr
    }

    @ViewBuilder
    private func sourceChip(_ item: OfferEvidence) -> some View {
        let source = store.sourceRecord(id: item.sourceId)
        let isOfficial = item.kind == .official
        let label = sourceChipLabel(item: item, source: source)
        let canOpenWxDB = store.isWxDBSource(id: item.sourceId)

        let chipBody = HStack(spacing: 5) {
            Circle()
                .fill(isOfficial ? DRColor.accent : DRColor.dim.opacity(0.7))
                .frame(width: 6, height: 6)
            Text(label)
                .font(DRFont.footnote)
                .foregroundStyle(DRColor.ink)
                .lineLimit(1)
            if canOpenWxDB {
                if openingWxDBSourceId == item.sourceId {
                    ProgressView()
                        .controlSize(.mini)
                } else {
                    Image(systemName: "arrow.up.right")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(DRColor.accent)
                }
            }
        }
        .padding(.leading, 9)
        .padding(.trailing, canOpenWxDB ? 8 : 9)
        .frame(height: 24)
        .background(DRColor.chipSurface, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(DRColor.line, lineWidth: 0.5)
                .allowsHitTesting(false)
        }

        if canOpenWxDB {
            Button {
                guard openingWxDBSourceId == nil else { return }
                openingWxDBSourceId = item.sourceId
                Task {
                    defer { openingWxDBSourceId = nil }
                    await store.openWxDBContextInBrowser(sourceId: item.sourceId)
                }
            } label: {
                chipBody
            }
            .buttonStyle(.plain)
            .help("在浏览器中打开 wx-db 查看上下文")
            .accessibilityLabel("在 wx-db 中查看 \(label)")
        } else {
            // SMS and non-wx-db sources are non-clickable and show no arrow (Handoff §8).
            chipBody
        }
    }

    private func sourceChipLabel(item: OfferEvidence, source: SourceRecord?) -> String {
        let authority = item.kind == .official ? "官方" : "社区"
        if let source {
            switch source.kind {
            case .wxOfficial:
                let name = source.senderId ?? source.streamKey
                return "公众号「\(name)」 · \(authority)"
            case .wxGroup:
                let name = source.senderId ?? source.streamKey
                return "群聊「\(name)」 · \(authority)"
            case .messages:
                let sender = source.senderId ?? "短信"
                return "短信 \(sender) · \(authority)"
            case .poster:
                return "活动海报 · \(authority)"
            case .manual:
                return "手动记录"
            }
        }
        return item.kind == .official
            ? "官方条款 · \(formatPublishedDate(item.observedAt))"
            : "社区反馈 · \(item.speaker ?? formatPublishedDate(item.observedAt))"
    }

    // MARK: - 7. Rule Change Banner

    private func changeNoticeBanner(_ change: OfferFieldChange, proxy: ScrollViewProxy) -> some View {
        let fieldName = offerFieldDisplayName(change.field)
        return HStack(spacing: 10) {
            SemanticTag("已更新", tone: .warning)
            Text(formatPublishedDate(change.changedAt))
                .font(DRFont.footnote)
                .foregroundStyle(DRColor.dim)
                .monospacedDigit()
            HStack(spacing: 4) {
                Text(fieldName)
                Text(change.previous)
                    .strikethrough()
                    .foregroundStyle(DRColor.dim)
                Text("→")
                    .foregroundStyle(DRColor.dim)
                Text(change.current)
                    .fontWeight(.semibold)
            }
            .font(DRFont.footnote)
            .foregroundStyle(DRColor.ink)
            .lineLimit(1)
            .monospacedDigit()

            Spacer(minLength: 4)

            Button("查看出处") {
                if let sourceId = change.sourceId, store.isWxDBSource(id: sourceId) {
                    Task { await store.openWxDBContextInBrowser(sourceId: sourceId) }
                } else {
                    inspectOriginal(proxy)
                }
            }
            .font(DRFont.footnote)
            .foregroundStyle(DRColor.accent)
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .drOutlinedCard(cornerRadius: 12)
    }

    // MARK: - 8. Poster Preview & Bottom Utility Buttons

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
                        .frame(width: 52, height: 52)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                #endif
                VStack(alignment: .leading, spacing: 2) {
                    Text("活动原图海报")
                        .font(DRFont.calloutStrong)
                        .foregroundStyle(DRColor.ink)
                    Text("查看原图与识别区域")
                        .font(DRFont.footnote)
                        .foregroundStyle(DRColor.dim)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(DRFont.captionStrong)
                    .foregroundStyle(DRColor.dim)
            }
            .padding(12)
            .drElevatedCard(cornerRadius: 14)
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private func bottomUtilityRow(_ detail: OfferDetailProjection) -> some View {
        HStack(spacing: 8) {
            Button {
                showNotesSheet = true
            } label: {
                Label(detail.userNotes == nil ? "我的笔记" : "我的笔记 · 已记", systemImage: "pencil")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            if store.runtime != nil || detail.offer.aiSummaryMarkdown != nil {
                Button {
                    openSummary(for: detail.offer)
                } label: {
                    Label(isGeneratingSummary ? "正在总结…" : "AI 总结", systemImage: "sparkles")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(isGeneratingSummary)
            }

            Button {
                store.requeueOfferSources(offerId: detail.id)
            } label: {
                Label("重新分析", systemImage: "arrow.clockwise")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            if detail.isTracked {
                Spacer(minLength: 4)
                Button {
                    store.openTrackedOffer(id: detail.id, fromTitle: "发现")
                } label: {
                    Label("查看跟踪", systemImage: "checklist")
                }
                .buttonStyle(.borderless)
                .controlSize(.small)
                .tint(DRColor.accent)
            }
        }
    }

    private func inspectOriginal(_ proxy: ScrollViewProxy) {
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) {
            showFullEvidence = true
            proxy.scrollTo("official-evidence", anchor: .top)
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

    private func formatPublishedDate(_ iso: String) -> String {
        if let date = ISO8601Timestamp.date(from: iso) {
            let day = CalendarPlanner.civilDate(of: date, in: .current)
            return "\(day.month)月\(day.day)日"
        }
        guard iso.count >= 10 else { return iso }
        let parts = String(iso.prefix(10)).split(separator: "-")
        if parts.count == 3, let m = Int(parts[1]), let d = Int(parts[2]) {
            return "\(m)月\(d)日"
        }
        return String(iso.prefix(10))
    }

    private func formatFriendlyDeadline(_ raw: String) -> String {
        switch CalendarPlanner.parseDeadline(raw) {
        case .dateOnly(let day):
            return "\(day.month)月\(day.day)日"
        case .timed(let date):
            let cal = Calendar(identifier: .gregorian)
            let c = cal.dateComponents(in: .current, from: date)
            return String(format: "%d月%d日 %02d:%02d", c.month ?? 1, c.day ?? 1, c.hour ?? 0, c.minute ?? 0)
        case nil:
            return raw
        }
    }

    private func remainingDaysText(for raw: String, from today: CivilDate) -> String? {
        guard let parsed = CalendarPlanner.parseDeadline(raw) else { return nil }
        let target: CivilDate = switch parsed {
        case .dateOnly(let d): d
        case .timed(let dt): CalendarPlanner.civilDate(of: dt, in: .current)
        }
        let days = daysBetween(today, target)
        if days < 0 { return nil }
        if days == 0 { return "今天截止" }
        return "还剩 \(days) 天"
    }
}

private func daysBetween(_ start: CivilDate, _ end: CivilDate) -> Int {
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = .gmt
    guard let s = cal.date(from: DateComponents(year: start.year, month: start.month, day: start.day)),
          let e = cal.date(from: DateComponents(year: end.year, month: end.month, day: end.day)) else {
        return 0
    }
    return cal.dateComponents([.day], from: s, to: e).day ?? 0
}

// MARK: - Offer Detail Sheets (Opaque Surfaces)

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
                    .buttonStyle(.drPrimary)
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(22)
        .drOpaqueSheetSurface()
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
            .background(selected ? DRColor.tint : DRColor.paper, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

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
            .background(DRColor.paper, in: RoundedRectangle(cornerRadius: 14, style: .continuous))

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
                                    .font(.system(size: 9))
                                Text(displayName)
                                Image(systemName: "xmark")
                                    .font(.system(size: 9, weight: .bold))
                            }
                            .font(DRFont.captionStrong)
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
                    .buttonStyle(.drNeutral)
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
                .buttonStyle(.drPrimary)
                .keyboardShortcut(.defaultAction)
                .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(22)
        .drOpaqueSheetSurface()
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
                .background(DRColor.paper, in: RoundedRectangle(cornerRadius: 12, style: .continuous))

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
                .keyboardShortcut(.return, modifiers: .command)
            }
        }
        .padding(22)
        .drOpaqueSheetSurface()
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
            Text("AI 总结")
                .font(DRFont.sheetTitle)

            Text(markdown)
                .font(DRFont.callout)
                .foregroundStyle(DRColor.ink)
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(DRColor.paper, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .textSelection(.enabled)

            SheetFooterBar {
                if hasOriginal {
                    Button("核对原文", action: onInspectOriginal)
                        .buttonStyle(.drNeutral)
                }
                Button("完成") { dismiss() }
                    .buttonStyle(.drPrimary)
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(22)
        .drOpaqueSheetSurface()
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
                .buttonStyle(.drCompactNeutral)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(DRColor.paper, in: RoundedRectangle(cornerRadius: 14, style: .continuous))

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
                        let kindLabel = sourceDisplayLabel(for: ev)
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
                    .buttonStyle(.drCompactPrimary)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(DRColor.paper, in: RoundedRectangle(cornerRadius: 14, style: .continuous))

            if let errorMessage {
                Text(errorMessage)
                    .font(DRFont.caption)
                    .foregroundStyle(DRColor.danger)
            }

            SheetFooterBar {
                Button("完成") { dismiss() }
                    .buttonStyle(.drNeutral)
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(22)
        .drOpaqueSheetSurface()
        .frame(width: 470)
    }

    private func sourceDisplayLabel(for evidence: OfferEvidence?) -> String {
        guard let evidence else { return "原始来源" }
        let kindTitle = evidence.kind == .official ? "官方条款" : "社区反馈"
        let date = String(evidence.observedAt.prefix(10))
        return date.isEmpty ? kindTitle : "\(kindTitle) · \(date)"
    }
}

/// Two-column Poster Viewer Sheet matching `Poster.dc.html` (1060×732 opaque sheet with floating glass zoom capsule).
struct OfferPosterZoomSheet: View {
    let store: WorkspaceStore?
    let detail: OfferDetailProjection
    let posterURL: URL?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @State private var zoomPercent: Int
    @State private var selectedRegion: Int = 1

    init(store: WorkspaceStore? = nil, detail: OfferDetailProjection, posterURL: URL?, isZoomed: Bool = false) {
        self.store = store
        self.detail = detail
        self.posterURL = posterURL
        _zoomPercent = State(initialValue: isZoomed ? 150 : 100)
    }

    private var posterSourceId: String? {
        detail.offer.evidence.first(where: { $0.assetHash != nil })?.sourceId ?? detail.offer.evidence.first?.sourceId
    }

    private var posterSubtitle: String {
        if let sourceId = posterSourceId, let src = store?.sourceRecord(id: sourceId) {
            let prefix: String = switch src.kind {
            case .wxGroup: "群聊「\(src.senderId ?? src.streamKey)」"
            case .wxOfficial: "公众号「\(src.senderId ?? src.streamKey)」"
            case .messages: "短信 \(src.senderId ?? "")"
            case .poster, .manual: IssuerRegistry.canonicalName(for: detail.offer.issuer)
            }
            let ts = String(src.receivedAt.prefix(16)).replacingOccurrences(of: "T", with: " ")
            return "\(prefix) · \(ts)"
        }
        return "\(IssuerRegistry.canonicalName(for: detail.offer.issuer)) · \(detail.offer.title)"
    }

    private var recognizedRows: [(region: Int, label: String, value: String)] {
        var rows: [(Int, String, String)] = [
            (1, "权益", detail.offer.benefit)
        ]
        if let cadence = detail.offer.cadence, !cadence.isEmpty {
            rows.append((1, "频次", cadence))
        }
        if let deadline = detail.offer.deadline, !deadline.isEmpty {
            rows.append((1, "活动时间", deadline))
        }
        if let path = detail.offer.path, !path.isEmpty {
            rows.append((2, "参与方式", path))
        } else if !detail.offer.entries.isEmpty {
            rows.append((2, "参与方式", "扫码或复制链接报名"))
        }
        return rows
    }

    var body: some View {
        HStack(spacing: 0) {
            posterCanvasPane
                .frame(width: 560)
                .frame(maxHeight: .infinity)
                .background(DRColor.posterBackdrop)

            inspectorPane
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(DRColor.sheetBackground)
        }
        .presentationBackground(DRColor.sheetBackground)
        .frame(width: 1060, height: 732)
    }

    private var posterCanvasPane: some View {
        let hasSecondRegion = recognizedRows.contains(where: { $0.region == 2 })
        return VStack(spacing: 0) {
            Group {
                #if canImport(AppKit)
                if let posterURL, let nsImage = NSImage(contentsOf: posterURL) {
                    let baseWidth: CGFloat = 420
                    let baseHeight: CGFloat = 560
                    let scale = CGFloat(zoomPercent) / 100.0
                    let posterView = ZStack(alignment: .topLeading) {
                        Image(nsImage: nsImage)
                            .resizable()
                            .scaledToFit()
                            .frame(width: baseWidth * scale, height: baseHeight * scale)
                            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                            .shadow(color: Color.black.opacity(0.18), radius: 14, y: 8)

                        regionOverlay(
                            number: 1,
                            rect: CGRect(x: 20 * scale, y: 113 * scale, width: 380 * scale, height: 165 * scale),
                            isSelected: selectedRegion == 1
                        )
                        if hasSecondRegion {
                            regionOverlay(
                                number: 2,
                                rect: CGRect(x: 138 * scale, y: 312 * scale, width: 144 * scale, height: 174 * scale),
                                isSelected: selectedRegion == 2
                            )
                        }
                    }

                    GeometryReader { geo in
                        ScrollView([.horizontal, .vertical], showsIndicators: zoomPercent > 100) {
                            posterView
                                .padding(24)
                                .frame(minWidth: geo.size.width, minHeight: geo.size.height, alignment: .center)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    Text("当前活动未缓存本地海报原图。")
                        .font(DRFont.callout)
                        .foregroundStyle(DRColor.dim)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                #endif
            }

            // Dedicated non-overlapping Liquid Glass zoom bar on poster backdrop
            zoomControlCapsule
                .padding(.top, 8)
                .padding(.bottom, 16)
        }
    }

    private func regionOverlay(number: Int, rect: CGRect, isSelected: Bool) -> some View {
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(isSelected ? DRColor.solid.opacity(0.10) : .clear)
                .overlay {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(
                            DRColor.solid,
                            style: isSelected
                                ? StrokeStyle(lineWidth: 2.5)
                                : StrokeStyle(lineWidth: 2, dash: [6, 4])
                        )
                }
                .frame(width: rect.width, height: rect.height)
                .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .offset(x: rect.minX, y: rect.minY)
                .onTapGesture { selectedRegion = number }

            Text("\(number)")
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(isSelected ? Color.white : DRColor.solid)
                .frame(width: 22, height: 22)
                .background(isSelected ? DRColor.solid : Color.white, in: Circle())
                .overlay {
                    if !isSelected {
                        Circle().strokeBorder(DRColor.solid, lineWidth: 2)
                    }
                }
                .contentShape(Circle())
                .offset(x: rect.minX - 8, y: rect.minY - 9)
                .onTapGesture { selectedRegion = number }
        }
    }

    private var zoomControlCapsule: some View {
        let bar = HStack(spacing: 4) {
            Button {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) {
                    zoomPercent = max(50, zoomPercent - 25)
                }
            } label: {
                Image(systemName: "minus")
                    .font(.system(size: 12, weight: .semibold))
                    .frame(width: 28, height: 26)
                    .contentShape(Circle())
            }
            .buttonStyle(.borderless)
            .disabled(zoomPercent <= 50)
            .accessibilityLabel("缩小")

            Text("\(zoomPercent)%")
                .font(DRFont.footnoteStrong)
                .monospacedDigit()
                .frame(width: 48)

            Button {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) {
                    zoomPercent = min(200, zoomPercent + 25)
                }
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 12, weight: .semibold))
                    .frame(width: 28, height: 26)
                    .contentShape(Circle())
            }
            .buttonStyle(.borderless)
            .disabled(zoomPercent >= 200)
            .accessibilityLabel("放大")

            Rectangle()
                .fill(DRColor.line)
                .frame(width: 1, height: 16)

            Button("适合窗口") {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) {
                    zoomPercent = 100
                }
            }
            .buttonStyle(.borderless)
            .font(DRFont.footnote)
            .padding(.horizontal, 8)
            .frame(height: 26)
            .contentShape(Capsule())
        }
        .foregroundStyle(DRColor.ink)
        .padding(.horizontal, 6)
        .frame(height: 36)

        return Group {
            if reduceTransparency {
                bar
                    .background(DRColor.paper, in: Capsule())
                    .overlay { Capsule().strokeBorder(DRColor.line, lineWidth: 1) }
                    .shadow(color: .black.opacity(0.12), radius: 8, y: 4)
            } else {
                bar
                    .glassEffect(.regular, in: .capsule)
                    .shadow(color: .black.opacity(0.14), radius: 10, y: 4)
            }
        }
    }

    private var inspectorPane: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("海报原图")
                        .font(DRFont.sheetTitle)
                        .foregroundStyle(DRColor.ink)
                    Text(posterSubtitle)
                        .font(DRFont.footnote)
                        .foregroundStyle(DRColor.dim)
                        .monospacedDigit()
                }
                Spacer(minLength: 8)
                if let store, let sourceId = posterSourceId, store.isWxDBSource(id: sourceId) {
                    Button {
                        Task { await store.openWxDBContextInBrowser(sourceId: sourceId) }
                    } label: {
                        HStack(spacing: 5) {
                            Text("在 wx-db 中查看")
                            Image(systemName: "arrow.up.right")
                                .font(.system(size: 10, weight: .bold))
                        }
                    }
                    .buttonStyle(.drCompactSecondary)
                    .help("在浏览器中打开 wx-db 查看上下文")
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("识别内容")
                    .font(DRFont.footnoteStrong)
                    .foregroundStyle(DRColor.dim)

                VStack(spacing: 0) {
                    ForEach(Array(recognizedRows.enumerated()), id: \.offset) { idx, row in
                        let isRowSelected = row.region == selectedRegion && idx == recognizedRows.firstIndex(where: { $0.region == selectedRegion })
                        Button {
                            selectedRegion = row.region
                        } label: {
                            HStack(spacing: 10) {
                                Text("\(row.region)")
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundStyle(isRowSelected ? Color.white : DRColor.accent)
                                    .frame(width: 18, height: 18)
                                    .background(isRowSelected ? DRColor.solid : .clear, in: Circle())
                                    .overlay {
                                        if !isRowSelected {
                                            Circle().strokeBorder(DRColor.accent, lineWidth: 1.5)
                                        }
                                    }

                                Text(row.label)
                                    .font(DRFont.body)
                                    .foregroundStyle(DRColor.dim)
                                    .frame(width: 64, alignment: .leading)

                                Text(row.value)
                                    .font(isRowSelected ? DRFont.bodyStrong : DRFont.body)
                                    .foregroundStyle(DRColor.ink)
                                    .multilineTextAlignment(.leading)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .background(isRowSelected ? DRColor.tint : .clear)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        if idx < recognizedRows.count - 1 {
                            Rectangle().fill(DRColor.line).frame(height: 1)
                        }
                    }
                }
                .background(DRColor.paper, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            }

            if let primaryEntry = detail.offer.entries.first {
                VStack(alignment: .leading, spacing: 8) {
                    Text("参与入口")
                        .font(DRFont.footnoteStrong)
                        .foregroundStyle(DRColor.dim)

                    HStack(spacing: 12) {
                        if let cgImage = QRCodeRenderer.generateCGImage(from: primaryEntry.value, dimension: 104) {
                            Image(decorative: cgImage, scale: 1.0)
                                .interpolation(.none)
                                .resizable()
                                .frame(width: 52, height: 52)
                                .padding(5)
                                .background(Color.white, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                .overlay {
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .strokeBorder(Color.black.opacity(0.12), lineWidth: 0.5)
                                }
                        }
                        VStack(alignment: .leading, spacing: 3) {
                            Text("报名二维码 · 已解码")
                                .font(DRFont.bodyStrong)
                                .foregroundStyle(DRColor.ink)
                            Text(primaryEntry.value)
                                .font(DRFont.footnote)
                                .foregroundStyle(DRColor.dim)
                                .lineLimit(1)
                            Text("已通过安全检查")
                                .font(DRFont.captionStrong)
                                .foregroundStyle(DRColor.good)
                        }
                        Spacer()
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .background(DRColor.paper, in: RoundedRectangle(cornerRadius: 14, style: .continuous))

                    EntrySplitActionControl(
                        entry: primaryEntry,
                        prominent: false,
                        compact: true,
                        onCopied: { msg, url in store?.showToast(msg, openURL: url) }
                    )
                }
            }

            Spacer(minLength: 0)

            SheetFooterBar {
                if let posterURL {
                    Button("在访达中显示") {
                        #if canImport(AppKit)
                        NSWorkspace.shared.activateFileViewerSelecting([posterURL])
                        #endif
                    }
                    .buttonStyle(.drNeutral)
                }
                Button("完成") { dismiss() }
                    .buttonStyle(.drPrimary)
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(.top, 24)
        .padding(.horizontal, 26)
        .padding(.bottom, 20)
    }
}
