import DealRadarCore
import SwiftUI
import Vision
#if canImport(AppKit)
import AppKit
#endif

/// Institution sub-space switcher (`活动 | 跟踪 | 卡片 | 权益券`, or `活动 | 跟踪` for airlines).
public struct InstitutionSpaceSwitcherView: View {
    @Bindable var store: WorkspaceStore

    public init(store: WorkspaceStore) {
        self.store = store
    }

    public var body: some View {
        let spaces: [PrimarySpace] = store.isSelectedInstitutionAirline
            ? [.discovery, .tracking]
            : [.discovery, .tracking, .wallet, .benefits]

        HStack(spacing: 2) {
            ForEach(spaces, id: \.self) { space in
                let isSelected = store.institutionSpace == space
                Button {
                    store.institutionSpace = space
                } label: {
                    Text(space.institutionTabTitle)
                        .font(isSelected ? DRFont.footnoteStrong : DRFont.footnote)
                        .foregroundStyle(isSelected ? DRColor.ink : DRColor.dim)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 5)
                        .background {
                            if isSelected {
                                Capsule()
                                    .fill(DRColor.chipSurface)
                                    .shadow(color: .black.opacity(0.08), radius: 2, y: 1)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(3)
        .background(DRColor.hover, in: Capsule())
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("机构子空间")
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 4)
    }
}

/// Clean 3-line benefit-led Discovery row matching `Main.dc.html` and `Institution.dc.html`.
public struct DiscoveryOfferRowView: View, Equatable {
    let summary: OfferSummary
    let store: WorkspaceStore?
    let isSelected: Bool
    let showDateInMeta: Bool
    let hideIssuerLogo: Bool
    let institutionContextKey: String?
    let onSelect: (() -> Void)?
    let onEdit: (() -> Void)?
    let onRequestIgnoreSeries: (() -> Void)?
    let onRequestDelete: (() -> Void)?
    let onActionError: ((String) -> Void)?

    nonisolated public static func == (lhs: DiscoveryOfferRowView, rhs: DiscoveryOfferRowView) -> Bool {
        lhs.summary.id == rhs.summary.id
            && lhs.summary.offer.isFavorite == rhs.summary.offer.isFavorite
            && lhs.summary.offer.title == rhs.summary.offer.title
            && lhs.summary.offer.benefit == rhs.summary.offer.benefit
            && lhs.summary.offer.issuer == rhs.summary.offer.issuer
            && lhs.summary.offer.publishedAt == rhs.summary.offer.publishedAt
            && lhs.summary.offer.deadline == rhs.summary.offer.deadline
            && lhs.summary.fitStatus == rhs.summary.fitStatus
            && lhs.summary.conditionSummary == rhs.summary.conditionSummary
            && lhs.summary.deadlineDisplay == rhs.summary.deadlineDisplay
            && lhs.summary.isTracked == rhs.summary.isTracked
            && lhs.summary.openOccurrence?.slotKey == rhs.summary.openOccurrence?.slotKey
            && lhs.isSelected == rhs.isSelected
            && lhs.showDateInMeta == rhs.showDateInMeta
            && lhs.hideIssuerLogo == rhs.hideIssuerLogo
            && lhs.institutionContextKey == rhs.institutionContextKey
    }

    public init(
        summary: OfferSummary,
        store: WorkspaceStore? = nil,
        isSelected: Bool = false,
        showDateInMeta: Bool = false,
        hideIssuerLogo: Bool = false,
        institutionContextKey: String? = nil,
        onSelect: (() -> Void)? = nil,
        onEdit: (() -> Void)? = nil,
        onRequestIgnoreSeries: (() -> Void)? = nil,
        onRequestDelete: (() -> Void)? = nil,
        onActionError: ((String) -> Void)? = nil
    ) {
        self.summary = summary
        self.store = store
        self.isSelected = isSelected
        self.showDateInMeta = showDateInMeta
        self.hideIssuerLogo = hideIssuerLogo
        self.institutionContextKey = institutionContextKey
        self.onSelect = onSelect
        self.onEdit = onEdit
        self.onRequestIgnoreSeries = onRequestIgnoreSeries
        self.onRequestDelete = onRequestDelete
        self.onActionError = onActionError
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
                        Text(institutionMetaDisplay)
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
        .modifier(DRRowHoverBackground(
            isSelected: isSelected,
            selectedFill: DRColor.tint,
            hoverFill: DRColor.hover,
            cornerRadius: 12,
            highContrastBorderColor: DRColor.accent.opacity(0.6)
        ))
        .onTapGesture {
            onSelect?()
        }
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
                    if let onRequestIgnoreSeries {
                        onRequestIgnoreSeries()
                    } else {
                        perform { _ = try store.ignoreSeries(for: summary.id) }
                    }
                } label: {
                    Label("永久忽略此系列", systemImage: "nosign")
                }

                Divider()

                Button(role: .destructive) {
                    if let onRequestDelete {
                        onRequestDelete()
                    } else {
                        perform { _ = try store.softDeleteOffer(id: summary.id) }
                    }
                } label: {
                    Label("移入回收站", systemImage: "trash")
                }
            }
        }
    }

    private func perform(_ action: () throws -> Void) {
        do { try action() } catch { onActionError?(error.localizedDescription) }
    }

    private var institutionMetaDisplay: String {
        guard let contextKey = institutionContextKey, !contextKey.isEmpty else {
            return rowTimeDisplay
        }
        let offerKey = IssuerRegistry.canonicalKey(for: summary.offer.issuer)
        let normalizedKey = WorkspacePaymentGrouping.otherPaymentPlatformKeys.contains(offerKey)
            ? WorkspacePaymentGrouping.otherPaymentPlatformKey : offerKey
        if normalizedKey != contextKey {
            return "\(rowTimeDisplay) · \(IssuerRegistry.canonicalName(for: summary.offer.issuer))"
        }
        return rowTimeDisplay
    }

    private struct RowTimeCacheKey: Hashable {
        let iso: String
        let hideIssuerLogo: Bool
        let showDateInMeta: Bool
        let refDay: CivilDate?
    }

    private struct RowDeadlineCacheKey: Hashable {
        let raw: String
        let enrollRaw: String?
        let offerDeadline: String?
        let slotKey: String?
        let occDeadline: String?
        let occIsTimedDrop: Bool
        let occIsEnrollment: Bool
        let refDay: CivilDate?
    }

    @MainActor private static var rowTimeCache: [RowTimeCacheKey: String] = [:]
    @MainActor private static var rowDeadlineCache: [RowDeadlineCacheKey: (text: String, isSoon: Bool)?] = [:]

    private var rowTimeDisplay: String {
        let iso = summary.offer.publishedAt
        let refDay: CivilDate? = hideIssuerLogo ? (store?.referenceDate ?? CalendarPlanner.civilDate(of: Date(), in: .current)) : nil
        let cacheKey = RowTimeCacheKey(iso: iso, hideIssuerLogo: hideIssuerLogo, showDateInMeta: showDateInMeta, refDay: refDay)
        if let cached = Self.rowTimeCache[cacheKey] {
            return cached
        }
        let computed: String = {
            if hideIssuerLogo {
                if let date = ISO8601Timestamp.date(from: iso) {
                    let c = DRCalendar.gregorian.dateComponents(in: .current, from: date)
                    let day = CalendarPlanner.civilDate(of: date, in: .current)
                    let effectiveRef = refDay ?? CalendarPlanner.civilDate(of: Date(), in: .current)
                    let diff = daysBetween(day, effectiveRef)
                    if diff == 0, let h = c.hour, let m = c.minute {
                        return String(format: "今天 %02d:%02d", h, m)
                    }
                    if diff == 1, let h = c.hour, let m = c.minute {
                        return String(format: "昨天 %02d:%02d", h, m)
                    }
                    return "\(day.month)月\(day.day)日"
                }
                return shortMonthDay(iso)
            }
            if showDateInMeta {
                return shortMonthDay(iso)
            }
            if let date = ISO8601Timestamp.date(from: iso) {
                let c = DRCalendar.gregorian.dateComponents(in: .current, from: date)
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
        }()
        if Self.rowTimeCache.count >= 2048 {
            Self.rowTimeCache.removeAll(keepingCapacity: true)
        }
        Self.rowTimeCache[cacheKey] = computed
        return computed
    }

    private static let hiddenDeadlinePlaceholders: Set<String> = [
        "长期有效", "未记录", "未注明", "暂无", "未知", "长期", "不限", "无", "无截止日"
    ]

    private var formattedRowDeadline: (text: String, isSoon: Bool)? {
        let ref = store?.referenceDate
        let occ = summary.openOccurrence
        let cacheKey = RowDeadlineCacheKey(
            raw: summary.deadlineDisplay,
            enrollRaw: summary.offer.planningRules?.enrollmentDeadline,
            offerDeadline: summary.offer.deadline,
            slotKey: occ?.slotKey,
            occDeadline: occ?.deadlineLabel,
            occIsTimedDrop: occ?.kind == .timedDrop,
            occIsEnrollment: occ?.kind == .enrollmentWindow,
            refDay: ref
        )
        if let cached = Self.rowDeadlineCache[cacheKey] {
            return cached
        }
        let computed = computeFormattedRowDeadline(ref: ref)
        if Self.rowDeadlineCache.count >= 1024 {
            Self.rowDeadlineCache.removeAll(keepingCapacity: true)
        }
        Self.rowDeadlineCache[cacheKey] = computed
        return computed
    }

    private func computeFormattedRowDeadline(ref: CivilDate?) -> (text: String, isSoon: Bool)? {

        // 1. Timed drop today ("今天 HH:mm 开抢")
        if let occ = summary.openOccurrence, occ.kind == .timedDrop {
            let parts = occ.slotKey.split(separator: "@", maxSplits: 1)
            if parts.count == 2,
               let dropDay = CivilDate(isoString: String(parts[0])) {
                let timePart = String(parts[1])
                if let ref, dropDay == ref {
                    return ("今天 \(timePart) 开抢", true)
                }
                let isSoon = ref.map { let d = daysBetween($0, dropDay); return d >= 0 && d <= 7 } ?? false
                return ("\(dropDay.month)/\(dropDay.day) \(timePart) 开抢", isSoon)
            }
            if let parsed = CalendarPlanner.parseDeadline(occ.deadlineLabel) ?? CalendarPlanner.parseDeadline(summary.deadlineDisplay),
               case .timed(let dt) = parsed {
                let c = DRCalendar.gregorian.dateComponents(in: .current, from: dt)
                let dropDay = CalendarPlanner.civilDate(of: dt, in: .current)
                let timeStr = String(format: "%02d:%02d", c.hour ?? 0, c.minute ?? 0)
                if let ref, dropDay == ref {
                    return ("今天 \(timeStr) 开抢", true)
                }
                let isSoon = ref.map { let d = daysBetween($0, dropDay); return d >= 0 && d <= 7 } ?? false
                return ("\(dropDay.month)/\(dropDay.day) \(timeStr) 开抢", isSoon)
            }
        }

        let raw = summary.deadlineDisplay.trimmingCharacters(in: .whitespacesAndNewlines)
        let enrollRaw = summary.offer.planningRules?.enrollmentDeadline?.trimmingCharacters(in: .whitespacesAndNewlines)
        let isEnrollment = summary.openOccurrence?.kind == .enrollmentWindow || (enrollRaw?.isEmpty == false)

        let effectiveRaw: String = {
            if isEnrollment, let enrollRaw, !enrollRaw.isEmpty {
                return enrollRaw
            }
            return raw
        }()
        guard !effectiveRaw.isEmpty, !Self.hiddenDeadlinePlaceholders.contains(effectiveRaw) else { return nil }

        let parsedEffective = CalendarPlanner.parseDeadline(effectiveRaw)
        let effectiveCivil: CivilDate? = parsedEffective.map { parsed in
            switch parsed {
            case .dateOnly(let day): return day
            case .timed(let dt): return CalendarPlanner.civilDate(of: dt, in: .current)
            }
        }

        let isSoon: Bool = {
            guard let ref else { return false }
            let candidate = (enrollRaw?.isEmpty == false ? enrollRaw : nil) ?? summary.offer.deadline ?? effectiveRaw
            let day: CivilDate?
            if candidate == effectiveRaw {
                day = effectiveCivil
            } else if let parsed = CalendarPlanner.parseDeadline(candidate) {
                day = switch parsed {
                case .dateOnly(let d): d
                case .timed(let dt): CalendarPlanner.civilDate(of: dt, in: .current)
                }
            } else {
                day = nil
            }
            guard let day else { return false }
            let diff = daysBetween(ref, day)
            return diff >= 0 && diff <= 7
        }()

        // 2. Concise deadline ("今天报名截止"/"今天截止" or "M/d 报名截止"/"YYYY/M/d 截止")
        let suffix = isEnrollment ? "报名截止" : "截止"
        if let d = effectiveCivil {
            if let ref, d == ref {
                return ("今天\(suffix)", true)
            }
            let dateStr = (ref != nil && d.year != ref!.year)
                ? "\(d.year)/\(d.month)/\(d.day)"
                : "\(d.month)/\(d.day)"
            return ("\(dateStr) \(suffix)", isSoon)
        }
        if let normalized = Self.normalizeShortDeadlineDate(effectiveRaw, referenceYear: ref?.year) {
            return ("\(normalized) \(suffix)", isSoon)
        }
        return (effectiveRaw, isSoon)
    }

    private static let shortDeadlineDateRegex = try! NSRegularExpression(
        pattern: #"^(?:(20\d{2})[./\-年])?(\d{1,2})[./\-月](\d{1,2})日?$"#
    )

    private static func normalizeShortDeadlineDate(_ raw: String, referenceYear: Int? = nil) -> String? {
        let trimmed = raw
            .replacingOccurrences(of: "报名截止", with: "")
            .replacingOccurrences(of: "截止", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        // Match YYYY.M.D, YYYY/M/D, YYYY-M-D, M.D, M/D, or M月D日
        let ns = trimmed as NSString
        if let match = shortDeadlineDateRegex.firstMatch(in: trimmed, range: NSRange(location: 0, length: ns.length)),
           let m = Int(ns.substring(with: match.range(at: 2))),
           let d = Int(ns.substring(with: match.range(at: 3))),
           (1...12).contains(m), (1...31).contains(d) {
            if match.range(at: 1).location != NSNotFound,
               let y = Int(ns.substring(with: match.range(at: 1))),
               let refYear = referenceYear, y != refYear {
                return "\(y)/\(m)/\(d)"
            }
            return "\(m)/\(d)"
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
    @State private var isSortHovered = false
    @State private var isFilterHovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(store: WorkspaceStore, onAcknowledgeNewArrival: (() -> Void)? = nil) {
        self.store = store
        self.onAcknowledgeNewArrival = onAcknowledgeNewArrival
    }

    private var activeFilterCount: Int {
        (store.discoveryFitMode != .defaultRelevant ? 1 : 0)
            + store.selectedIssuerFilters.count
            + store.selectedCategoryFilters.count
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 6) {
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
                    Text(store.sortOrder.title)
                        .font(DRFont.footnoteStrong)
                        .foregroundStyle(DRColor.ink)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .focusEffectDisabled()
                .fixedSize()
                .padding(.leading, 10)
                .padding(.trailing, 22)
                .frame(height: 26)
                .overlay(alignment: .trailing) {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(DRColor.dim)
                        .padding(.trailing, 9)
                        .allowsHitTesting(false)
                }
                .background(isSortHovered ? DRColor.line : DRColor.hover, in: Capsule())
                .contentShape(Capsule())
                .onHover { isSortHovered = $0 }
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
                    HStack(spacing: 5) {
                        Image(systemName: "line.3.horizontal.decrease")
                            .font(.system(size: 11, weight: .semibold))
                        Text(activeFilterCount > 0 ? "筛选 · \(activeFilterCount)" : "筛选")
                            .font(DRFont.footnoteStrong)
                            .monospacedDigit()
                    }
                    .foregroundStyle(activeFilterCount > 0 ? DRColor.accent : (isFilterHovered ? DRColor.ink : DRColor.dim))
                    .padding(.horizontal, 9)
                    .frame(height: 26)
                    .background(
                        activeFilterCount > 0
                            ? (isFilterHovered ? DRColor.accent.opacity(0.18) : DRColor.tint)
                            : (isFilterHovered ? DRColor.hover : .clear),
                        in: Capsule()
                    )
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .onHover { isFilterHovered = $0 }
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
                            let label: String = if key == WorkspacePaymentGrouping.otherPaymentPlatformKey {
                                "其他支付平台"
                            } else if key == WorkspaceBankGrouping.otherBankKey {
                                "其他银行"
                            } else {
                                IssuerRegistry.allIssuers.first(where: { $0.key == key })?.canonicalName ?? key
                            }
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
        var seen = Set<String>()
        var options: [(key: String, name: String)] = []
        // Prioritize institutions actually active in the user's workspace (banks, payment platforms, airlines) first.
        for group in store.institutionGroups() {
            for item in group.items where item.key != WorkspacePaymentGrouping.otherPaymentPlatformKey
                && item.key != WorkspaceBankGrouping.otherBankKey {
                if seen.insert(item.key).inserted {
                    options.append((item.key, item.name))
                }
            }
        }
        let base = IssuerRegistry.allIssuers.filter { issuer in
            issuer.domain == .bank || issuer.domain == .airline || WorkspacePaymentGrouping.sidebarPaymentKeys.contains(issuer.key)
        }
        for issuer in base where seen.insert(issuer.key).inserted {
            options.append((issuer.key, issuer.canonicalName))
        }
        if !store.foldedOtherBankKeys().isEmpty {
            options.append((WorkspaceBankGrouping.otherBankKey, "其他银行"))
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
                            .focusEffectDisabled()
                        }
                    }
                    .padding(6)
                    .background(DRColor.popoverCard, in: RoundedRectangle(cornerRadius: 12, style: .continuous))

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
            .clipped()

            Divider()

            SheetFooterBar(leading: {
                Button("重置条件") {
                    store.discoveryScope = .discovery
                    store.resetDiscoveryFilters()
                }
                .buttonStyle(.drNeutral)
                .disabled(!store.hasActiveDiscoveryFilters && store.discoveryScope == .discovery)
            }) {
                Button("查看 \(store.filteredDiscoveryOffers().count) 项") {
                    dismiss()
                }
                .buttonStyle(.drPrimary)
                .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 14)
        }
        .onKeyPress(.escape) {
            dismiss()
            return .handled
        }
        .frame(width: 460, height: 540)
        .frame(maxHeight: .infinity, alignment: .top)
        .drOpaqueSheetSurface()
    }

    private func filterPill(_ title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(isSelected ? DRFont.footnoteStrong : DRFont.footnote)
                .foregroundStyle(isSelected ? Color.white : DRColor.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.9)
                .padding(.horizontal, 10)
                .frame(maxWidth: .infinity, minHeight: 26)
                .background(isSelected ? DRColor.solid : DRColor.hover, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// Opaque Editorial Offer Detail view matching `Main.dc.html` & `Institution.dc.html`.
/// Primary item actions (Favorite, More, Track) live in the detail toolbar — no floating glass dock in content.
public struct OfferDetailView: View {
    let store: WorkspaceStore
    let offerId: String
    let ui: PreviewUIActions?
    @Environment(\.isCompactDetail) private var envIsCompact
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct DetailWidthTier: Equatable {
        let isCompact: Bool
        let stackStatusCards: Bool
    }

    @State private var measuredCompact = false
    @State private var stackStatusCards = false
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
    @State private var asyncLoadedSources: [String: SourceRecord] = [:]

    public init(store: WorkspaceStore, offerId: String, ui: PreviewUIActions? = nil) {
        self.store = store
        self.offerId = offerId
        self.ui = ui
    }

    private var isCompact: Bool {
        envIsCompact || measuredCompact
    }

    public var body: some View {
        let compact = isCompact
        Group {
            if let detail = store.offerDetail(offerId: offerId) {
                let posterURL = store.posterImageURL(for: detail.offer)
                let evidenceSourceIDs = detail.officialEvidence.map(\.sourceId) + detail.communityEvidence.map(\.sourceId)
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 16) {
                            recordHeader(detail)

                            offerHeadlines(detail)

                            statusAndNextStepRow(detail, compact: compact, stacked: compact || stackStatusCards, posterURL: posterURL)

                            metadataFactsStrip(detail, compact: compact)

                            participationConditionsSection(detail)

                            officialEvidenceSection(detail)
                                .id("official-evidence")

                            if let latestChange = detail.changeHistory.last {
                                changeNoticeBanner(latestChange, detail: detail, proxy: proxy)
                            }

                            if let posterURL {
                                realPosterPreviewRow(detail: detail, posterURL: posterURL)
                            }

                            bottomUtilityRow(detail)
                        }
                        .padding(.horizontal, compact ? 16 : 36)
                        .padding(.top, 18)
                        .padding(.bottom, 28)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .drStableLegacyScrollbar()
                    }
                    .drStableDetailScroll(resetID: offerId)
                    .scrollEdgeEffectStyle(.soft, for: .top)
                    .scrollEdgeEffectStyle(.soft, for: .bottom)
                    .clipped()
                    .onChange(of: offerId) { _, _ in
                        showFullEvidence = false
                        showAutoFitReason = false
                        highlightedFact = nil
                        openingWxDBSourceId = nil
                        asyncLoadedSources = [:]
                    }
                    .task(id: offerId) {
                        let missingCheck = store.cachedSourceRecords(ids: evidenceSourceIDs)
                        guard !missingCheck.missingIDs.isEmpty else { return }
                        let loaded = await store.loadSourceRecordsAsync(ids: evidenceSourceIDs)
                        if !Task.isCancelled {
                            asyncLoadedSources = loaded
                        }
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
                }
                .background(DRColor.paper)
                .environment(\.isCompactDetail, compact)
                .onGeometryChange(
                    for: DetailWidthTier.self,
                    of: { DetailWidthTier(isCompact: $0.size.width < 360, stackStatusCards: $0.size.width < 500) }
                ) { next in
                    if measuredCompact != next.isCompact { measuredCompact = next.isCompact }
                    if stackStatusCards != next.stackStatusCards { stackStatusCards = next.stackStatusCards }
                }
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
        .environment(\.isCompactDetail, compact)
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
        let rawIssuerKey = IssuerRegistry.canonicalKey(for: detail.offer.issuer)
        let targetIssuerKey: String = if WorkspacePaymentGrouping.otherPaymentPlatformKeys.contains(rawIssuerKey) {
            WorkspacePaymentGrouping.otherPaymentPlatformKey
        } else if store.foldedOtherBankKeys().contains(rawIssuerKey) {
            WorkspaceBankGrouping.otherBankKey
        } else {
            rawIssuerKey
        }
        let isAlreadyInIssuerSpace = store.selectedInstitutionKey == targetIssuerKey

        return RecordIdentityHeaderView(
            issuer: IssuerRegistry.canonicalName(for: detail.offer.issuer),
            subtitle: subtitle,
            onTapIssuer: isAlreadyInIssuerSpace ? nil : {
                store.openInstitution(targetIssuerKey)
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
        let heroFont: Font = {
            if isCompact {
                return headlineLen <= 14 ? .system(size: 24, weight: .bold) : .system(size: 21, weight: .bold)
            }
            return headlineLen <= 22 ? DRFont.benefitHero : .system(size: 26, weight: .bold)
        }()

        return VStack(alignment: .leading, spacing: 6) {
            Text(primary.headline)
                .font(heroFont)
                .tracking((!isCompact && headlineLen <= 22) ? -0.4 : -0.2)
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

    @ViewBuilder
    private func statusAndNextStepRow(_ detail: OfferDetailProjection, compact: Bool, stacked: Bool, posterURL: URL?) -> some View {
        let primaryEntry = detail.offer.entries.first(where: { entry in
            EntryPresentationMode.classify(entry) != .posterSunCode || posterURL != nil
        })
        let hasNextStep = primaryEntry != nil
            || detail.offer.planningRules?.enrollmentDeadline != nil
            || detail.openOccurrence != nil

        if stacked || !hasNextStep {
            VStack(alignment: .leading, spacing: 12) {
                applicabilityCard(detail, compact: true)
                if hasNextStep {
                    nextStepCard(detail, primaryEntry: primaryEntry, compact: compact, posterURL: posterURL)
                }
            }
        } else {
            HStack(alignment: .top, spacing: 12) {
                applicabilityCard(detail, compact: false)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                nextStepCard(detail, primaryEntry: primaryEntry, compact: false, posterURL: posterURL)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func applicabilityCard(_ detail: OfferDetailProjection, compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                FitStatusBadge(status: detail.fitStatus)
                Text(detail.isManualFitOverride ? "手动判断" : formatCardSuffixes(detail.matchedHoldingsSummary))
                    .font(DRFont.subheadlineStrong)
                    .foregroundStyle(DRColor.ink)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Button("调整") { showFitSheet = true }
                    .buttonStyle(.drFlatChip)
                    .fixedSize()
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
            } else if !isGenericEligibilityBoilerplate(detail.eligibilityExplanation) {
                Text(detail.eligibilityExplanation)
                    .font(DRFont.footnote)
                    .foregroundStyle(DRColor.dim)
                    .lineSpacing(2)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, maxHeight: compact ? nil : .infinity, alignment: .topLeading)
        .drElevatedCard(cornerRadius: 14)
    }

    private func isGenericEligibilityBoilerplate(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty
            || trimmed == "根据当前已录入卡片自动判断。"
            || trimmed == "根据当前已录入卡片自动判断"
    }

    private func nextStepCard(_ detail: OfferDetailProjection, primaryEntry: OfferEntry?, compact: Bool, posterURL: URL?) -> some View {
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
            if compact {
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
                        .minimumScaleFactor(0.85)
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

            DetailActionGroup(alignment: .leading) {
                if let primaryEntry {
                    EntrySplitActionControl(
                        entry: primaryEntry,
                        prominent: false,
                        compact: true,
                        onCopied: { msg, url in store.showToast(msg, openURL: url) },
                        posterImageURL: posterURL,
                        onOpenPoster: { showPosterSheet = true }
                    )
                    .fixedSize(horizontal: !compact, vertical: false)
                }

                if detail.fitStatus == .eligible, let occ = detail.openOccurrence, occ.canConfirmNow {
                    Button("我已报名") {
                        perform { _ = try store.confirmOpenOccurrence(identity: occ.identity) }
                    }
                    .buttonStyle(.drCompactPrimary)
                    .fixedSize(horizontal: true, vertical: false)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, maxHeight: compact ? nil : .infinity, alignment: .topLeading)
        .background(DRColor.tint, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private static let cardSuffixRegex = try! NSRegularExpression(pattern: #" · (\d{4})\b"#)

    private func formatCardSuffixes(_ summary: String) -> String {
        Self.cardSuffixRegex.stringByReplacingMatches(
            in: summary,
            range: NSRange(summary.startIndex..<summary.endIndex, in: summary),
            withTemplate: " ··$1"
        )
    }

    // MARK: - 4. Adaptive Facts Strip (3-Column Default, 4-Column for Airline Offers with Travel/Cabin Facts)

    private func metadataFactsStrip(_ detail: OfferDetailProjection, compact: Bool) -> some View {
        let timeValue = formatOfferActivityTimeRange(detail, referenceYear: store.referenceDate.year) ?? "未写明"
        let explicitQuota = quotaAndCapSummary(detail)
        let airlineFacts = airlineTravelAndCabinFacts(detail)
        var facts: [(label: String, value: String)] = [
            ("活动时间", timeValue)
        ]
        if let explicitQuota {
            facts.append(("次数与上限", explicitQuota))
            facts.append(("奖励方式", rewardMethodText(detail)))
            if let firstAirline = airlineFacts.first {
                facts.append(firstAirline)
            }
        } else if !airlineFacts.isEmpty {
            facts.append(contentsOf: airlineFacts.prefix(2))
            facts.append(("奖励方式", rewardMethodText(detail)))
        } else {
            facts.append(("次数与上限", quotaAndCapText(detail)))
            facts.append(("奖励方式", rewardMethodText(detail)))
        }

        return Group {
            if compact {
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
            } else if facts.count == 4 {
                ViewThatFits(in: .horizontal) {
                    factsHorizontalRow(facts, minCellWidth: 112)
                    VStack(spacing: 0) {
                        factsHorizontalRow(Array(facts.prefix(2)), minCellWidth: 0)
                        Rectangle().fill(DRColor.line).frame(height: 1)
                        factsHorizontalRow(Array(facts.suffix(2)), minCellWidth: 0)
                    }
                }
            } else {
                factsHorizontalRow(facts, minCellWidth: 0)
            }
        }
        .drElevatedCard(cornerRadius: 14)
    }

    private func factsHorizontalRow(_ items: [(label: String, value: String)], minCellWidth: CGFloat) -> some View {
        HStack(spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.offset) { idx, item in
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
                .frame(minWidth: minCellWidth, maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .overlay(alignment: .leading) {
                    if idx > 0 {
                        Rectangle()
                            .fill(DRColor.line)
                            .frame(width: 1)
                            .padding(.vertical, 10)
                    }
                }
            }
        }
    }

    private func airlineTravelAndCabinFacts(_ detail: OfferDetailProjection) -> [(label: String, value: String)] {
        // Short-circuit immediately for non-airline offers so bank/payment details never join evidence and run 3 regexes.
        guard IssuerRegistry.matchKnownIssuer(rawIssuer: detail.offer.issuer)?.domain == .airline else {
            return []
        }
        let corpus = ([
            detail.offer.title,
            detail.offer.benefit,
            detail.offer.cadence ?? "",
            detail.conditionSummary
        ] + detail.officialEvidence.map(\.note) + detail.ruleFacts.map(\.value)).joined(separator: " ")

        var results: [(label: String, value: String)] = []
        if let travelRange = Self.extractTravelDateFact(from: corpus) {
            results.append(("旅行时间", travelRange))
        }
        if let cabin = Self.extractCabinClassFact(from: corpus) {
            results.append(("适用舱位", cabin))
        }
        if results.isEmpty,
           let flightHint = detail.ruleFacts.first(where: { $0.label.contains("舱") || $0.label.contains("航线") || $0.label.contains("乘机") }) {
            results.append((flightHint.label, flightHint.value))
        }
        return results
    }

    private static let cabinClassRegexes: [NSRegularExpression] = [
        try! NSRegularExpression(pattern: #"(?:两舱|全舱位|头等舱|公务舱|商务舱|超级经济舱|明珠经济舱|高端经济舱|经济舱)(?:[、/与和及](?:头等舱|公务舱|商务舱|超级经济舱|明珠经济舱|高端经济舱|经济舱))*"#),
        try! NSRegularExpression(pattern: #"[A-Z](?:[、/][A-Z])+\s*舱"#)
    ]

    private static let travelDateRegex = try! NSRegularExpression(
        pattern: #"(?:乘机|旅行|出行|航班)日期[：:\s]*((?:20\d{2}[年./\-])?\d{1,2}[月./\-]\d{1,2}日?\s*(?:至|到|-|–|—|~)\s*(?:20\d{2}[年./\-])?(?:\d{1,2}[月./\-])?\d{1,2}日?)"#
    )

    private static func extractCabinClassFact(from text: String) -> String? {
        let ns = text as NSString
        for regex in cabinClassRegexes {
            if let match = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) {
                return ns.substring(with: match.range)
            }
        }
        return nil
    }

    private static func extractTravelDateFact(from text: String) -> String? {
        let ns = text as NSString
        if let match = travelDateRegex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)),
           match.numberOfRanges > 1 {
            let rawRange = ns.substring(with: match.range(at: 1))
            return parseDateRangeToChinese(rawRange) ?? rawRange
        }
        return nil
    }

    private func quotaAndCapText(_ detail: OfferDetailProjection) -> String {
        quotaAndCapSummary(detail) ?? "见活动规则"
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
                            Rectangle()
                                .fill(DRColor.line)
                                .frame(height: 1)
                                .padding(.horizontal, 16)
                        }
                    }
                }
                .drElevatedCard(cornerRadius: 14)
            }
        }
    }

    // MARK: - 6. Official Evidence & Source Chips

    private func officialEvidenceSection(_ detail: OfferDetailProjection) -> some View {
        let allEvidence = (detail.officialEvidence + detail.communityEvidence).sorted { lhs, rhs in
            if lhs.observedAt != rhs.observedAt { return lhs.observedAt > rhs.observedAt }
            if lhs.kind != rhs.kind { return lhs.kind == .official }
            return lhs.dedupKey < rhs.dedupKey
        }
        let primaryNote = allEvidence.first?.note

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(allEvidence.count > 1 ? "原文与各期记录" : "官方原文")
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
                if let primaryItem = allEvidence.first, let primaryNote {
                    if allEvidence.count > 1 {
                        Text("\(String(primaryItem.observedAt.prefix(10))) · \(primaryItem.kind == .official ? "官方条款" : "社区反馈 · \(primaryItem.speaker ?? "群友")")")
                            .font(DRFont.captionStrong)
                            .foregroundStyle(DRColor.dim)
                            .monospacedDigit()
                    }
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
                                Text("\(String(item.observedAt.prefix(10))) · \(item.kind == .official ? "官方条款" : "社区反馈 · \(item.speaker ?? "群友")")")
                                    .font(DRFont.captionStrong)
                                    .foregroundStyle(DRColor.dim)
                                    .monospacedDigit()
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
                    let cachedSources = store.cachedSourceRecords(ids: allEvidence.map(\.sourceId)).cached
                    let chipItems = allEvidence.map { item -> (item: OfferEvidence, label: String, canOpenWxDB: Bool) in
                        let src = cachedSources[item.sourceId] ?? asyncLoadedSources[item.sourceId]
                        let label = sourceChipLabel(item: item, source: src)
                        let canOpen = src.map { store.isWxDBSource($0) } ?? false
                        return (item, label, canOpen)
                    }
                    DRFlowLayout(spacing: 6, lineSpacing: 6) {
                        ForEach(chipItems, id: \.item.dedupKey) { entry in
                            sourceChip(entry.item, label: entry.label, canOpenWxDB: entry.canOpenWxDB)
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

    private static let evidenceHighlightRegexes: [NSRegularExpression] = [
        try! NSRegularExpression(pattern: #"(?:单笔(?:消费)?|消费)?满\s*¥?\s*\d+(?:\.\d+)?\s*元?(?:立减|再减|直减|减|返现?|赠|送)\s*¥?\s*\d+(?:\.\d+)?\s*(?:元|积分|里程)[^。；，]*"#),
        try! NSRegularExpression(pattern: #"(?:立减|再减|直减|返现?|加赠|额外赠|获赠|赠送|领取|可领|赠|送|返)\s*¥?\s*\d+(?:\.\d+)?\s*(?:元|%|折|倍|积分|里程)[^。；，]*"#),
        try! NSRegularExpression(pattern: #"(?:每人每[日周月季年期]|每[日周月季年期])[^。；，]*(?:次|元|积分|里程)"#),
        try! NSRegularExpression(pattern: #"(?:最高|上限|封顶)\s*¥?\s*\d+(?:\.\d+)?\s*(?:元|积分|里程)"#)
    ]

    private static let benefitTokenSeparator = CharacterSet(charactersIn: ",，、·；;")

    private func highlightedEvidenceText(_ note: String, benefit: String) -> AttributedString {
        var attr = AttributedString(note)
        let noteLen = max(1, note.count)
        let maxRatio = 0.95

        // 1. Prioritize core benefit / monetary / quota phrases in the evidence note.
        let ns = note as NSString
        for regex in Self.evidenceHighlightRegexes {
            if let match = regex.firstMatch(in: note, range: NSRange(location: 0, length: ns.length)),
               Double(match.range.length) / Double(noteLen) <= maxRatio,
               let swiftRange = Range(match.range, in: note),
               let attrRange = Range(swiftRange, in: attr) {
                attr[attrRange].backgroundColor = DRColor.evidenceHighlight
                return attr
            }
        }

        // 2. Fallback to offer.benefit verbatim or clause tokens.
        let splitTokens = benefit
            .components(separatedBy: Self.benefitTokenSeparator)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        var candidates: [String] = [
            benefit.trimmingCharacters(in: .whitespacesAndNewlines),
            benefit.replacingOccurrences(of: "¥", with: "").trimmingCharacters(in: .whitespacesAndNewlines),
        ]
        candidates.append(contentsOf: splitTokens)
        candidates.append(contentsOf: splitTokens.map { $0.replacingOccurrences(of: "¥", with: "").trimmingCharacters(in: .whitespacesAndNewlines) })

        for target in candidates where target.count >= 3 && Double(target.count) / Double(noteLen) <= maxRatio {
            if let range = attr.range(of: target) {
                attr[range].backgroundColor = DRColor.evidenceHighlight
                return attr
            }
        }
        return attr
    }

    @ViewBuilder
    private func sourceChip(_ item: OfferEvidence, label: String, canOpenWxDB: Bool) -> some View {
        let isOfficial = item.kind == .official

        let chipBody = HStack(spacing: 5) {
            if isOfficial {
                Circle()
                    .fill(DRColor.accent)
                    .frame(width: 6, height: 6)
            } else {
                Circle()
                    .strokeBorder(DRColor.dim, lineWidth: 1.5)
                    .frame(width: 6.5, height: 6.5)
            }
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
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(DRColor.dim)
                }
            }
        }
        .padding(.leading, 9)
        .padding(.trailing, canOpenWxDB ? 8 : 9)
        .frame(height: 24)
        .background(DRColor.paper, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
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
                return "公众号「\(name)」· \(authority)"
            case .wxGroup:
                let name = source.senderId ?? source.streamKey
                return "群聊「\(name)」· \(authority)"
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

    private func changeNoticeBanner(_ change: OfferFieldChange, detail: OfferDetailProjection, proxy: ScrollViewProxy) -> some View {
        let fieldName = offerFieldDisplayName(change.field)
        let isOfficialChange: Bool = {
            if let sourceId = change.sourceId,
               let matched = detail.offer.evidence.first(where: { $0.sourceId == sourceId }) {
                return matched.kind == .official
            }
            return !detail.officialEvidence.isEmpty
        }()
        let summaryLine = HStack(spacing: 4) {
            if isOfficialChange {
                Text("官方公告")
                    .foregroundStyle(DRColor.dim)
            }
            Text(fieldName)
                .font(DRFont.footnoteStrong)
            Text(change.previous)
                .strikethrough()
                .foregroundStyle(DRColor.dim)
            Text("→")
                .foregroundStyle(DRColor.dim)
            Text(change.current)
                .font(DRFont.footnoteStrong)
        }
        .font(DRFont.footnote)
        .foregroundStyle(DRColor.ink)
        .lineLimit(1)
        .monospacedDigit()

        let inspectButton = Button("查看出处") {
            if let sourceId = change.sourceId, store.isWxDBSource(id: sourceId) {
                Task { await store.openWxDBContextInBrowser(sourceId: sourceId) }
            } else {
                inspectOriginal(proxy)
            }
        }
        .font(DRFont.footnote)
        .foregroundStyle(DRColor.accent)
        .buttonStyle(.plain)
        .fixedSize(horizontal: true, vertical: false)

        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                SemanticTag("已更新", tone: .warning)
                Text(formatPublishedDate(change.changedAt))
                    .font(DRFont.footnote)
                    .foregroundStyle(DRColor.dim)
                    .monospacedDigit()
                summaryLine
                Spacer(minLength: 4)
                inspectButton
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    SemanticTag("已更新", tone: .warning)
                    Text(formatPublishedDate(change.changedAt))
                        .font(DRFont.footnote)
                        .foregroundStyle(DRColor.dim)
                        .monospacedDigit()
                    Spacer(minLength: 4)
                    inspectButton
                }
                Text("\(isOfficialChange ? "官方公告 " : "")\(fieldName) \(change.previous) → \(change.current)")
                    .font(DRFont.footnote)
                    .foregroundStyle(DRColor.ink)
                    .monospacedDigit()
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(DRColor.page.opacity(0.6), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .drOutlinedCard(cornerRadius: 12)
    }

    // MARK: - 8. Poster Preview & Bottom Utility Buttons

    private func realPosterPreviewRow(detail: OfferDetailProjection, posterURL: URL) -> some View {
        Button {
            showPosterSheet = true
        } label: {
            HStack(spacing: 12) {
                #if canImport(AppKit)
                CachedPosterThumbnailView(url: posterURL, size: 52, cornerRadius: 8)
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
        let hasSummary = store.runtime != nil || detail.offer.aiSummaryMarkdown != nil

        let notesButton = Button {
            showNotesSheet = true
        } label: {
            Label(detail.userNotes == nil ? "我的笔记" : "我的笔记 · 已记", systemImage: "pencil")
        }
        .buttonStyle(.drFlatChip)
        .fixedSize(horizontal: true, vertical: false)

        let summaryButton = Button {
            openSummary(for: detail.offer)
        } label: {
            Label(isGeneratingSummary ? "正在总结…" : "AI 总结", systemImage: "sparkles")
        }
        .buttonStyle(.drFlatChip)
        .disabled(isGeneratingSummary)
        .fixedSize(horizontal: true, vertical: false)

        let reanalyzeButton = Button {
            store.requeueOfferSources(offerId: detail.id)
        } label: {
            Label("重新分析", systemImage: "arrow.clockwise")
        }
        .buttonStyle(.drFlatChip)
        .fixedSize(horizontal: true, vertical: false)

        let viewTrackingButton = Button {
            store.openTrackedOffer(id: detail.id, fromTitle: "发现")
        } label: {
            Label("查看跟踪", systemImage: "checklist")
        }
        .buttonStyle(.borderless)
        .controlSize(.small)
        .tint(DRColor.accent)
        .fixedSize(horizontal: true, vertical: false)

        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                notesButton
                if hasSummary {
                    summaryButton
                }
                reanalyzeButton
                if detail.isTracked {
                    Spacer(minLength: 4)
                    viewTrackingButton
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    notesButton
                    if hasSummary {
                        summaryButton
                    } else {
                        reanalyzeButton
                    }
                }
                if hasSummary || detail.isTracked {
                    HStack(spacing: 8) {
                        if hasSummary {
                            reanalyzeButton
                        }
                        if detail.isTracked {
                            if hasSummary {
                                Spacer(minLength: 4)
                            }
                            viewTrackingButton
                        }
                    }
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                notesButton
                if hasSummary {
                    summaryButton
                }
                reanalyzeButton
                if detail.isTracked {
                    viewTrackingButton
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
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
        formatFriendlyChineseDeadline(raw)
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

private func formatFriendlyChineseDeadline(
    _ raw: String,
    referenceYear: Int = CalendarPlanner.civilDate(of: Date(), in: .current).year
) -> String {
    switch CalendarPlanner.parseDeadline(raw) {
    case .dateOnly(let day):
        let yearPrefix = day.year == referenceYear ? "" : "\(day.year)年"
        return "\(yearPrefix)\(day.month)月\(day.day)日"
    case .timed(let date):
        let c = DRCalendar.gregorian.dateComponents(in: .current, from: date)
        let year = c.year ?? referenceYear
        let yearPrefix = year == referenceYear ? "" : "\(year)年"
        return String(format: "%@%d月%d日 %02d:%02d", yearPrefix, c.month ?? 1, c.day ?? 1, c.hour ?? 0, c.minute ?? 0)
    case nil:
        return raw
    }
}

private let dateRangeToChineseRegex = try! NSRegularExpression(
    pattern: #"(?:20\d{2}[年./\-])?(\d{1,2})[月./\-](\d{1,2})日?\s*(?:至|到|-|–|—|~)\s*(?:20\d{2}[年./\-])?(?:(\d{1,2})[月./\-])?(\d{1,2})日?"#
)

private let periodMonthRegexes: [NSRegularExpression] = [
    try! NSRegularExpression(pattern: #"^20\d{2}-(\d{1,2})$"#),
    try! NSRegularExpression(pattern: #"^(?:20\d{2}\s*年\s*)?(\d{1,2})\s*月$"#)
]

private let explicitMonetaryCapRegex = try! NSRegularExpression(
    pattern: #"(?:月上限|每[日周月季年]?(?:最高|上限|封顶)(?:返|减|立减|优惠|可得|享)?|累计(?:最高|上限|封顶)(?:返|减|立减|优惠)?|封顶|上限)\s*¥?\s*(\d+(?:\.\d+)?)\s*元?"#
)

private let singleUseMonetaryDiscountRegex = try! NSRegularExpression(
    pattern: #"(?:立减|再减|直减|减|返现?|优惠|抵)\s*¥?\s*(\d+)\s*元?"#
)

private func parseDateRangeToChinese(_ text: String) -> String? {
    let ns = text as NSString
    guard let match = dateRangeToChineseRegex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)),
          let startM = Int(ns.substring(with: match.range(at: 1))),
          let startD = Int(ns.substring(with: match.range(at: 2))),
          let endD = Int(ns.substring(with: match.range(at: 4))),
          (1...12).contains(startM), (1...31).contains(startD), (1...31).contains(endD) else {
        return nil
    }
    let endM: Int
    if match.range(at: 3).location != NSNotFound, let parsedEndM = Int(ns.substring(with: match.range(at: 3))), (1...12).contains(parsedEndM) {
        endM = parsedEndM
    } else {
        endM = startM
    }
    if startM == endM {
        return "\(startM)月\(startD)日 – \(endD)日"
    }
    return "\(startM)月\(startD)日 – \(endM)月\(endD)日"
}

private let activityTimeStripTravelRegex = try! NSRegularExpression(
    pattern: #"(?:乘机|旅行|出行|航班)日期[：:\s]*(?:20\d{2}[年./\-])?\d{1,2}[月./\-]\d{1,2}日?\s*(?:至|到|-|–|—|~)\s*(?:20\d{2}[年./\-])?(?:\d{1,2}[月./\-])?\d{1,2}日?"#
)

private func formatOfferActivityTimeRange(
    _ detail: OfferDetailProjection,
    referenceYear: Int = CalendarPlanner.civilDate(of: Date(), in: .current).year
) -> String? {
    let rawDeadline = detail.offer.deadline?.trimmingCharacters(in: .whitespacesAndNewlines)

    // 1. Explicit date range inside deadline string
    if let rawDeadline, !rawDeadline.isEmpty, let ranged = parseDateRangeToChinese(rawDeadline) {
        return ranged
    }

    // 2. Explicit date range inside official / community evidence notes (excluding airline travel-date spans)
    for item in detail.officialEvidence + detail.communityEvidence {
        let cleanedNote = activityTimeStripTravelRegex.stringByReplacingMatches(
            in: item.note,
            range: NSRange(item.note.startIndex..<item.note.endIndex, in: item.note),
            withTemplate: ""
        )
        if let ranged = parseDateRangeToChinese(cleanedNote) {
            return ranged
        }
    }

    // 3. Period start + parsed deadline end (e.g. periodDisplay "2026-12" / "12月" + deadline "2026-12-31" -> "12月1日 – 31日")
    if let rawDeadline, !rawDeadline.isEmpty {
        if let parsed = CalendarPlanner.parseDeadline(rawDeadline) {
            let endDay: CivilDate = switch parsed {
            case .dateOnly(let d): d
            case .timed(let dt): CalendarPlanner.civilDate(of: dt, in: .current)
            }
            if let periodMonth = extractPeriodMonth(from: detail.periodDisplay),
               periodMonth == endDay.month,
               endDay.day > 1 {
                let yearPrefix = endDay.year == referenceYear ? "" : "\(endDay.year)年"
                return "\(yearPrefix)\(endDay.month)月1日 – \(endDay.day)日"
            }
            return "截至 \(formatFriendlyChineseDeadline(rawDeadline, referenceYear: referenceYear))"
        }
        if rawDeadline == "长期" {
            return "长期有效"
        }
        if rawDeadline.hasPrefix("截至") || rawDeadline.contains("长期") || rawDeadline.contains("不限") {
            return rawDeadline
        }
        return "截至 \(rawDeadline)"
    }
    return nil
}

private func extractPeriodMonth(from periodDisplay: String) -> Int? {
    let trimmed = periodDisplay.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    let ns = trimmed as NSString
    for regex in periodMonthRegexes {
        if let match = regex.firstMatch(in: trimmed, range: NSRange(location: 0, length: ns.length)),
           let m = Int(ns.substring(with: match.range(at: 1))),
           (1...12).contains(m) {
            return m
        }
    }
    return nil
}

private func extractExplicitMonetaryCap(_ detail: OfferDetailProjection) -> String? {
    let sources = [detail.offer.benefit, detail.offer.cadence ?? ""] + detail.officialEvidence.map(\.note)
    for text in sources where !text.isEmpty {
        let ns = text as NSString
        if let match = explicitMonetaryCapRegex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)),
           match.numberOfRanges > 1 {
            return ns.substring(with: match.range(at: 1))
        }
    }
    return nil
}

private func extractSingleUseMonetaryDiscount(from benefit: String) -> Int? {
    // Skip ambiguous / variable benefits like "最高减", "随机立减", "起", "折"
    if benefit.contains("最高") || benefit.contains("随机") || benefit.contains("折") {
        return nil
    }
    let ns = benefit as NSString
    if let match = singleUseMonetaryDiscountRegex.firstMatch(in: benefit, range: NSRange(location: 0, length: ns.length)),
       match.numberOfRanges > 1,
       let value = Int(ns.substring(with: match.range(at: 1))),
       value > 0 {
        return value
    }
    return nil
}

private func quotaAndCapSummary(_ detail: OfferDetailProjection) -> String? {
    let explicitCap = extractExplicitMonetaryCap(detail)
    if let quota = detail.offer.planningRules?.periodQuota {
        let p: String = switch quota.period {
        case .daily: "每日"
        case .weekly: "每周"
        case .monthly: "每月"
        case .quarterly: "每季"
        case .yearly: "每年"
        case .total: "共"
        }
        let base = "\(p) \(quota.count) 次"
        if let cap = explicitCap {
            return "\(base) · ¥\(cap)"
        }
        if quota.count > 1, let perUse = extractSingleUseMonetaryDiscount(from: detail.offer.benefit) {
            return "\(base) · ¥\(perUse * quota.count)"
        }
        return base
    }
    if let cadence = detail.offer.cadence, !cadence.isEmpty {
        if let cap = explicitCap, !cadence.contains(cap) {
            return "\(cadence) · ¥\(cap)"
        }
        return cadence
    }
    if let cap = explicitCap {
        return "上限 ¥\(cap)"
    }
    return nil
}

private func daysBetween(_ start: CivilDate, _ end: CivilDate) -> Int {
    DRCalendar.dayDistance(from: start, to: end)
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
        .frame(width: 360)
        .frame(maxHeight: .infinity, alignment: .top)
        .drOpaqueSheetSurface()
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
            .background(selected ? DRColor.tint : DRColor.popoverCard, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(selected ? DRColor.accent.opacity(0.25) : DRColor.line, lineWidth: 0.5)
                    .allowsHitTesting(false)
            }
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
            .background(DRColor.popoverCard, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(DRColor.line, lineWidth: 0.5)
                    .allowsHitTesting(false)
            }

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
        .frame(width: 460)
        .frame(maxHeight: .infinity, alignment: .top)
        .drOpaqueSheetSurface()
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
                .background(DRColor.popoverCard, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(DRColor.line, lineWidth: 0.5)
                        .allowsHitTesting(false)
                }

            if let errorMessage {
                Text(errorMessage).font(DRFont.caption).foregroundStyle(DRColor.danger)
            }

            SheetFooterBar {
                Button("取消") { dismiss() }
                    .buttonStyle(.drNeutral)
                    .keyboardShortcut(.cancelAction)
                Button("保存笔记") {
                    do {
                        try store.updateUserNotes(offerId: detail.id, notes: notes)
                        dismiss()
                    } catch {
                        errorMessage = error.localizedDescription
                    }
                }
                .buttonStyle(.drPrimary)
                .keyboardShortcut(.return, modifiers: .command)
            }
        }
        .padding(22)
        .frame(width: 420)
        .frame(maxHeight: .infinity, alignment: .top)
        .drOpaqueSheetSurface()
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
                .background(DRColor.popoverCard, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(DRColor.line, lineWidth: 0.5)
                        .allowsHitTesting(false)
                }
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
        .frame(width: 430)
        .frame(maxHeight: .infinity, alignment: .top)
        .drOpaqueSheetSurface()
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
            .background(DRColor.popoverCard, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(DRColor.line, lineWidth: 0.5)
                    .allowsHitTesting(false)
            }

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
            .background(DRColor.popoverCard, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(DRColor.line, lineWidth: 0.5)
                    .allowsHitTesting(false)
            }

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
        .frame(width: 470)
        .frame(maxHeight: .infinity, alignment: .top)
        .drOpaqueSheetSurface()
    }

    private func sourceDisplayLabel(for evidence: OfferEvidence?) -> String {
        guard let evidence else { return "原始来源" }
        let kindTitle = evidence.kind == .official ? "官方条款" : "社区反馈"
        let date = String(evidence.observedAt.prefix(10))
        return date.isEmpty ? kindTitle : "\(kindTitle) · \(date)"
    }
}

/// Two-column Poster Viewer Sheet matching `Poster.dc.html` (1060×732 opaque sheet with floating glass zoom capsule).
#if canImport(AppKit)
private struct CachedPosterThumbnailView: View {
    let url: URL
    let size: CGFloat
    let cornerRadius: CGFloat
    @State private var image: NSImage?

    init(url: URL, size: CGFloat, cornerRadius: CGFloat) {
        self.url = url
        self.size = size
        self.cornerRadius = cornerRadius
        self._image = State(initialValue: PosterImageCache.cachedImage(for: url, maxPixelSize: size * 2))
    }

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(DRColor.tint)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .task(id: url) {
            if image == nil {
                image = await PosterImageCache.loadImage(for: url, maxPixelSize: size * 2)
            }
        }
    }
}
#endif

struct OfferPosterZoomSheet: View {
    /// Bounded decode ceiling (fits 200% zoom at 2x Retina while preventing 70MB+ long WeChat screenshots
    /// from blocking @MainActor or thrashing the 64MB PosterImageCache).
    static let maxPosterPixelSize: CGFloat = 2400

    let store: WorkspaceStore?
    let detail: OfferDetailProjection
    let posterURL: URL?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @State private var zoomPercent: Int
    @State private var selectedRegion: Int = 1
    @State private var selectedRowIndex: Int = 0
    @State private var scrollToRegionTrigger: Int = 0
    @State private var detectedQRRegionRect: CGRect?
    @State private var gestureBaseZoom: Int?
    @State private var panOffset: CGSize = .zero
    @GestureState private var dragDelta: CGSize = .zero
    private let posterSourceId: String?
    private let hasSecondRegion: Bool
    private let recognizedRows: [(region: Int, label: String, value: String)]
    private let validEvidenceBBoxes: [CGRect]
    private let cachedSubtitle: String
    private let cachedIsWxDBSource: Bool
    #if canImport(AppKit)
    @State private var loadedPosterImage: NSImage?
    #endif

    init(store: WorkspaceStore? = nil, detail: OfferDetailProjection, posterURL: URL?, isZoomed: Bool = false) {
        self.store = store
        self.detail = detail
        self.posterURL = posterURL
        _zoomPercent = State(initialValue: isZoomed ? 150 : 100)
        let srcId = detail.offer.evidence.first(where: { $0.assetHash != nil })?.sourceId ?? detail.offer.evidence.first?.sourceId
        self.posterSourceId = srcId
        let hasPath = !(detail.offer.path?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        let entries = detail.offer.entries
        let hasQRHint = detail.offer.evidence.contains { ev in
            ev.note.contains("二维码") || ev.note.contains("扫码") || ev.note.contains("太阳码")
        }
        let secondRegion = hasPath || !entries.isEmpty || hasQRHint
        self.hasSecondRegion = secondRegion
        self.validEvidenceBBoxes = detail.offer.evidence.compactMap(\.regionBBox).compactMap { arr in
            guard arr.count == 4, arr[0] >= 0, arr[1] >= 0, arr[2] > 0.05, arr[3] > 0.05,
                  (arr[0] + arr[2]) <= 1.01, (arr[1] + arr[3]) <= 1.01 else {
                return nil
            }
            return CGRect(x: arr[0], y: arr[1], width: arr[2], height: arr[3])
        }
        self.recognizedRows = Self.buildRecognizedRows(detail: detail, entries: entries, hasSecondRegion: secondRegion)
        if let srcId, let src = store?.sourceRecord(id: srcId) {
            self.cachedSubtitle = Self.formatSubtitle(for: src, issuer: detail.offer.issuer)
            self.cachedIsWxDBSource = store?.isWxDBSource(src) ?? false
        } else {
            self.cachedSubtitle = "\(IssuerRegistry.canonicalName(for: detail.offer.issuer)) · \(detail.offer.title)"
            self.cachedIsWxDBSource = false
        }
        #if canImport(AppKit)
        _loadedPosterImage = State(initialValue: posterURL.flatMap {
            PosterImageCache.cachedImage(for: $0, maxPixelSize: Self.maxPosterPixelSize)
        })
        #endif
    }

    private static func formatSubtitle(for src: SourceRecord, issuer: String) -> String {
        let prefix: String = switch src.kind {
        case .wxGroup: "群聊「\(src.senderId ?? src.streamKey)」"
        case .wxOfficial: "公众号「\(src.senderId ?? src.streamKey)」"
        case .messages: "短信 \(src.senderId ?? "")"
        case .poster, .manual: IssuerRegistry.canonicalName(for: issuer)
        }
        let ts: String = {
            if let date = ISO8601Timestamp.date(from: src.receivedAt) {
                let comps = DRCalendar.gregorian.dateComponents(in: .current, from: date)
                if let m = comps.month, let d = comps.day, let h = comps.hour, let min = comps.minute {
                    return String(format: "%d月%d日 %02d:%02d", m, d, h, min)
                }
            }
            return String(src.receivedAt.prefix(16)).replacingOccurrences(of: "T", with: " ")
        }()
        return "\(prefix) · \(ts)"
    }

    private static func buildRecognizedRows(
        detail: OfferDetailProjection,
        entries: [OfferEntry],
        hasSecondRegion: Bool
    ) -> [(region: Int, label: String, value: String)] {
        var rows: [(Int, String, String)] = [
            (1, "权益", detail.offer.benefit)
        ]
        if let cadence = detail.offer.cadence, !cadence.isEmpty {
            rows.append((1, "频次", cadence))
        }
        if let capText = posterQuotaCapRowValue(for: detail) {
            rows.append((1, "上限", capText))
        }
        if let timeText = formatOfferActivityTimeRange(detail) {
            rows.append((1, "活动时间", timeText))
        }
        if let path = detail.offer.path, !path.isEmpty {
            rows.append((2, "参与方式", path))
        } else if !entries.isEmpty {
            rows.append((2, "参与方式", "扫码或复制链接报名"))
        } else if hasSecondRegion {
            rows.append((2, "参与方式", "扫描海报二维码参与"))
        }
        return rows
    }

    private static func posterQuotaCapRowValue(for detail: OfferDetailProjection) -> String? {
        if let cap = extractExplicitMonetaryCap(detail) {
            if let quota = detail.offer.planningRules?.periodQuota {
                let p: String = switch quota.period {
                case .daily: "每日"
                case .weekly: "每周"
                case .monthly: "每月"
                case .quarterly: "每季"
                case .yearly: "每年"
                case .total: "共"
                }
                return "\(p) \(quota.count) 次 · ¥\(cap)"
            }
            return "¥\(cap)"
        }
        if detail.offer.planningRules?.periodQuota != nil,
           let summary = quotaAndCapSummary(detail),
           summary != detail.offer.cadence {
            return summary
        }
        return nil
    }

    private var normalizedRegionOneRect: CGRect {
        validEvidenceBBoxes.first ?? CGRect(x: 0.05, y: 0.20, width: 0.90, height: 0.30)
    }

    private var normalizedRegionTwoRect: CGRect {
        if validEvidenceBBoxes.count >= 2 {
            return validEvidenceBBoxes[1]
        }
        if let detectedQRRegionRect {
            return detectedQRRegionRect
        }
        return CGRect(x: 0.32, y: 0.56, width: 0.36, height: 0.31)
    }

    var body: some View {
        HStack(spacing: 0) {
            posterCanvasPane
                .frame(width: 560)
                .frame(maxHeight: .infinity)
                .background(DRColor.posterBackdrop)
                .overlay(alignment: .bottom) {
                    zoomControlCapsule
                        .padding(.bottom, 18)
                }

            Rectangle()
                .fill(DRColor.line)
                .frame(width: 0.5)

            inspectorPane
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(DRColor.sheetBackground)
        }
        .background {
            // Support Cmd++ (Shift+=) alongside Cmd+= on the plus button
            Button("") { stepZoom(by: 25) }
                .keyboardShortcut("+", modifiers: .command)
                .opacity(0)
                .accessibilityHidden(true)
        }
        .presentationBackground(DRColor.sheetBackground)
        .frame(width: 1060, height: 732)
        .task(id: posterURL) {
            #if canImport(AppKit)
            guard let posterURL else { return }
            if loadedPosterImage == nil {
                loadedPosterImage = await PosterImageCache.loadImage(for: posterURL, maxPixelSize: Self.maxPosterPixelSize)
            }
            if detectedQRRegionRect == nil,
               validEvidenceBBoxes.count < 2,
               let image = loadedPosterImage,
               let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                detectedQRRegionRect = await Task.detached(priority: .utility) {
                    Self.detectNormalizedBarcodeRect(in: cgImage)
                }.value
            }
            #endif
        }
    }

    nonisolated private static func detectNormalizedBarcodeRect(in cgImage: CGImage) -> CGRect? {
        let request = VNDetectBarcodesRequest()
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        try? handler.perform([request])
        guard let observation = request.results?.first else { return nil }
        let b = observation.boundingBox
        // Vision uses bottom-left origin; convert to top-left normalized coordinates with small framing padding.
        let topY = 1.0 - b.origin.y - b.height
        let padX = min(0.04, b.width * 0.16)
        let padY = min(0.04, b.height * 0.16)
        let x = max(0.02, b.origin.x - padX)
        let y = max(0.02, topY - padY)
        let maxW = 0.98 - x
        let maxH = 0.98 - y
        return CGRect(
            x: x,
            y: y,
            width: min(maxW, b.width + padX * 2),
            height: min(maxH, b.height + padY * 2)
        )
    }

    private func stepZoom(by delta: Int) {
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) {
            zoomPercent = min(200, max(50, zoomPercent + delta))
            if zoomPercent <= 100 {
                panOffset = .zero
            }
        }
    }

    #if canImport(AppKit)
    private func fittedPosterBaseSize(for image: NSImage, maxWidth: CGFloat = 340, maxHeight: CGFloat = 500) -> CGSize {
        let raw = image.size
        guard raw.width > 0, raw.height > 0 else {
            return CGSize(width: maxWidth, height: maxHeight)
        }
        let aspect = raw.width / raw.height
        if maxWidth / maxHeight > aspect {
            return CGSize(width: (maxHeight * aspect).rounded(), height: maxHeight)
        } else {
            return CGSize(width: maxWidth, height: (maxWidth / aspect).rounded())
        }
    }
    #endif

    private func scaledRect(normalized: CGRect, in size: CGSize) -> CGRect {
        CGRect(
            x: normalized.minX * size.width,
            y: normalized.minY * size.height,
            width: normalized.width * size.width,
            height: normalized.height * size.height
        )
    }

    private var posterCanvasPane: some View {
        Group {
            #if canImport(AppKit)
            if let nsImage = loadedPosterImage {
                let baseSize = fittedPosterBaseSize(for: nsImage)
                let scale = CGFloat(zoomPercent) / 100.0
                let renderedSize = CGSize(width: baseSize.width * scale, height: baseSize.height * scale)

                let posterView = ZStack(alignment: .topLeading) {
                    Image(nsImage: nsImage)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: renderedSize.width, height: renderedSize.height)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .shadow(color: Color.black.opacity(0.18), radius: 14, y: 8)

                    regionOverlay(
                        number: 1,
                        rect: scaledRect(normalized: normalizedRegionOneRect, in: renderedSize),
                        isSelected: selectedRegion == 1
                    )
                    if hasSecondRegion {
                        regionOverlay(
                            number: 2,
                            rect: scaledRect(normalized: normalizedRegionTwoRect, in: renderedSize),
                            isSelected: selectedRegion == 2
                        )
                    }
                }
                .frame(width: renderedSize.width, height: renderedSize.height)

                GeometryReader { geo in
                    ScrollViewReader { proxy in
                        ScrollView([.horizontal, .vertical], showsIndicators: zoomPercent > 100) {
                            posterView
                                .offset(
                                    x: zoomPercent > 100 ? panOffset.width + dragDelta.width : 0,
                                    y: zoomPercent > 100 ? panOffset.height + dragDelta.height : 0
                                )
                                .padding(.horizontal, 28)
                                .padding(.top, 24)
                                .padding(.bottom, 64)
                                .frame(minWidth: geo.size.width, minHeight: geo.size.height, alignment: .center)
                        }
                        .defaultScrollAnchor(.center)
                        .onChange(of: scrollToRegionTrigger) { _, _ in
                            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.22)) {
                                panOffset = .zero
                                proxy.scrollTo("poster-region-\(selectedRegion)", anchor: .center)
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .simultaneousGesture(
                    DragGesture(minimumDistance: 6)
                        .updating($dragDelta) { value, state, _ in
                            guard zoomPercent > 100 else { return }
                            state = value.translation
                        }
                        .onEnded { value in
                            guard zoomPercent > 100 else { return }
                            panOffset = CGSize(
                                width: max(-240, min(240, panOffset.width + value.translation.width)),
                                height: max(-240, min(240, panOffset.height + value.translation.height))
                            )
                        }
                )
                .gesture(
                    MagnifyGesture()
                        .onChanged { value in
                            let base = gestureBaseZoom ?? zoomPercent
                            if gestureBaseZoom == nil { gestureBaseZoom = zoomPercent }
                            let target = Int((Double(base) * value.magnification).rounded())
                            zoomPercent = min(200, max(50, target))
                            if zoomPercent <= 100 {
                                panOffset = .zero
                            }
                        }
                        .onEnded { _ in
                            gestureBaseZoom = nil
                        }
                )
            } else {
                Text("当前活动未缓存本地海报原图。")
                    .font(DRFont.callout)
                    .foregroundStyle(DRColor.dim)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            #endif
        }
    }

    private func selectRegionFromCanvas(_ number: Int) {
        selectedRegion = number
        if let firstIdx = recognizedRows.firstIndex(where: { $0.region == number }) {
            selectedRowIndex = firstIdx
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
                .offset(x: -8, y: -8)
        }
        .id("poster-region-\(number)")
        .frame(width: rect.width, height: rect.height)
        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .offset(x: rect.minX, y: rect.minY)
        .onTapGesture { selectRegionFromCanvas(number) }
    }

    private var zoomControlCapsule: some View {
        let bar = HStack(spacing: 4) {
            Button {
                stepZoom(by: -25)
            } label: {
                Image(systemName: "minus")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(zoomPercent <= 50 ? DRColor.dim : DRColor.ink)
                    .frame(width: 28, height: 26)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .keyboardShortcut("-", modifiers: .command)
            .disabled(zoomPercent <= 50)
            .accessibilityLabel("缩小")

            Text("\(zoomPercent)%")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(DRColor.ink)
                .monospacedDigit()
                .frame(width: 46)

            Button {
                stepZoom(by: 25)
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(zoomPercent >= 200 ? DRColor.dim : DRColor.ink)
                    .frame(width: 28, height: 26)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .keyboardShortcut("=", modifiers: .command)
            .disabled(zoomPercent >= 200)
            .accessibilityLabel("放大")

            Rectangle()
                .fill(DRColor.line)
                .frame(width: 1, height: 16)

            Button {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) {
                    zoomPercent = 100
                    panOffset = .zero
                }
            } label: {
                Text("适合窗口")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(DRColor.ink)
                    .padding(.horizontal, 8)
                    .frame(height: 26)
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .keyboardShortcut("0", modifiers: .command)
        }
        .padding(.horizontal, 6)
        .frame(height: 36)

        return Group {
            if reduceTransparency {
                bar
                    .background(DRColor.popoverCard, in: Capsule())
                    .overlay {
                        Capsule()
                            .strokeBorder(DRColor.line, lineWidth: 0.5)
                            .allowsHitTesting(false)
                    }
                    .shadow(color: .black.opacity(0.08), radius: 8, y: 2)
            } else {
                bar
                    .background {
                        Capsule()
                            .fill(DRColor.popoverCard.opacity(0.86))
                            .glassEffect(.regular, in: Capsule())
                            .allowsHitTesting(false)
                    }
                    .overlay {
                        Capsule()
                            .strokeBorder(DRColor.line, lineWidth: 0.5)
                            .allowsHitTesting(false)
                    }
                    .shadow(color: .black.opacity(0.08), radius: 8, y: 2)
            }
        }
    }

    private var inspectorPane: some View {
        let rows = recognizedRows
        return VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("海报原图")
                        .font(DRFont.sheetTitle)
                        .foregroundStyle(DRColor.ink)
                    Text(cachedSubtitle)
                        .font(DRFont.footnote)
                        .foregroundStyle(DRColor.dim)
                        .monospacedDigit()
                }
                Spacer(minLength: 8)
                if let store, let sourceId = posterSourceId, cachedIsWxDBSource {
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
                    ForEach(Array(rows.enumerated()), id: \.offset) { idx, row in
                        let isRowSelected = idx == selectedRowIndex
                        Button {
                            selectedRowIndex = idx
                            selectedRegion = row.region
                            scrollToRegionTrigger += 1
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
                                    .monospacedDigit()
                                    .multilineTextAlignment(.leading)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .background(isRowSelected ? DRColor.tint : .clear)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        if idx < rows.count - 1 {
                            Rectangle().fill(DRColor.line).frame(height: 1)
                        }
                    }
                }
                .background(DRColor.popoverCard, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(DRColor.line, lineWidth: 0.5)
                        .allowsHitTesting(false)
                }
            }

            if let primaryEntry = detail.offer.entries.first {
                let entryMode = EntryPresentationMode.classify(primaryEntry)
                VStack(alignment: .leading, spacing: 8) {
                    Text("参与入口")
                        .font(DRFont.footnoteStrong)
                        .foregroundStyle(DRColor.dim)

                    posterEntryCard(primaryEntry, mode: entryMode)

                    if entryMode != .posterSunCode {
                        EntrySplitActionControl(
                            entry: primaryEntry,
                            prominent: false,
                            compact: true,
                            showsLeadingIcon: false,
                            onCopied: { msg, url in store?.showToast(msg, openURL: url) }
                        )
                    }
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

    @ViewBuilder
    private func posterEntryCard(_ entry: OfferEntry, mode: EntryPresentationMode) -> some View {
        HStack(spacing: 12) {
            if mode == .webURL {
                if let cgImage = QRCodeRenderer.generateCGImage(from: entry.value, dimension: 104) {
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
                    let displayURL = entry.value
                        .replacingOccurrences(of: "https://", with: "")
                        .replacingOccurrences(of: "http://", with: "")
                    Text(displayURL)
                        .font(DRFont.footnote)
                        .foregroundStyle(DRColor.dim)
                        .lineLimit(1)
                    Text("已通过安全检查")
                        .font(DRFont.captionStrong)
                        .foregroundStyle(DRColor.good)
                }
            } else {
                let iconName: String = switch mode {
                case .miniProgramJumpCode: "app.badge"
                case .posterSunCode: "qrcode.viewfinder"
                case .appPassphrase: "doc.on.clipboard"
                case .webURL: "link"
                }
                let heading: String = switch mode {
                case .miniProgramJumpCode: "微信小程序入口"
                case .posterSunCode: "海报太阳码 · 请直接扫码"
                case .appPassphrase: entry.label.contains("搜") ? "App 搜索词" : "App 活动口令"
                case .webURL: "报名链接"
                }
                let subtitle: String = switch mode {
                case .posterSunCode:
                    entry.label.isEmpty ? "使用微信扫描左侧海报原图中的太阳码" : entry.label
                case .miniProgramJumpCode, .appPassphrase, .webURL:
                    entry.value
                }
                let safetyNote: String = switch mode {
                case .miniProgramJumpCode: "请复制口令后在微信中打开"
                case .posterSunCode: "需直接扫描左侧原图，不生成替代二维码"
                case .appPassphrase: "复制后在对应 App 内粘贴或搜索"
                case .webURL: ""
                }

                Image(systemName: iconName)
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(DRColor.accent)
                    .frame(width: 44, height: 44)
                    .background(DRColor.tint, in: RoundedRectangle(cornerRadius: 10, style: .continuous))

                VStack(alignment: .leading, spacing: 3) {
                    Text(heading)
                        .font(DRFont.bodyStrong)
                        .foregroundStyle(DRColor.ink)
                    Text(subtitle)
                        .font(DRFont.footnote)
                        .foregroundStyle(DRColor.dim)
                        .lineLimit(1)
                    if !safetyNote.isEmpty {
                        Text(safetyNote)
                            .font(DRFont.caption)
                            .foregroundStyle(DRColor.dim)
                    }
                }
            }
            Spacer()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(DRColor.popoverCard, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(DRColor.line, lineWidth: 0.5)
                .allowsHitTesting(false)
        }
    }
}
