import DealRadarCore
import SwiftUI

/// In-place Global Search results column matching `Search.dc.html`.
public struct GlobalSearchResultsView: View {
    let store: WorkspaceStore
    let onEditHolding: (HoldingRecord) -> Void
    @State private var hoveredResult: ResultKey?

    private enum ResultKey: Hashable {
        case offer(String), tracking(String), entitlement(String), holding(String)
    }

    public init(store: WorkspaceStore, onEditHolding: @escaping (HoldingRecord) -> Void) {
        self.store = store
        self.onEditHolding = onEditHolding
    }

    private var activeKeyword: String {
        store.globalSearchQuery?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    public var body: some View {
        let results = store.globalSearchResults
        let activeTarget = store.effectiveGlobalSearchPreviewTarget

        VStack(spacing: 0) {
            if results.isEmpty {
                WorkspaceEmptyStateView(
                    title: activeKeyword.isEmpty ? "没有匹配结果" : "未找到「\(activeKeyword)」",
                    message: "试试其他关键词。",
                    systemImage: "magnifyingglass",
                    actionTitle: "清除搜索",
                    action: { store.endGlobalSearch() }
                )
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        if !results.entitlements.isEmpty {
                            sectionHeader("卡包权益", count: results.entitlements.count)
                            ForEach(results.entitlements, id: \.entitlement.id) { hit in
                                let isSelected: Bool = {
                                    if case .entitlement(let id, _) = activeTarget {
                                        return id == hit.entitlement.id
                                    }
                                    return false
                                }()
                                GlobalResultRow(
                                    issuer: hit.entitlement.issuer,
                                    title: hit.entitlement.title,
                                    subtitle: entitlementSubtitle(for: hit.entitlement),
                                    keyword: activeKeyword,
                                    trailingTag: nil,
                                    isSelected: isSelected,
                                    isHovered: hoveredResult == .entitlement(hit.entitlement.id),
                                    onHover: { setHover($0, key: .entitlement(hit.entitlement.id)) }
                                ) {
                                    store.globalSearchPreviewTarget = .entitlement(
                                        id: hit.entitlement.id,
                                        contextHoldingId: hit.entitlement.linkedHoldingIds.first
                                    )
                                }
                            }
                        }

                        if !results.offers.isEmpty {
                            sectionHeader("活动", count: results.offers.count)
                            ForEach(results.offers, id: \.offer.id) { hit in
                                let fit = FitEvaluator.evaluate(
                                    offer: hit.offer,
                                    holdings: store.holdings,
                                    catalogInitialized: store.userProfile.catalogInitialized
                                )
                                let isSelected: Bool = {
                                    if case .offer(let id) = activeTarget {
                                        return id == hit.offer.id
                                    }
                                    return false
                                }()
                                GlobalResultRow(
                                    issuer: hit.offer.issuer,
                                    title: hit.offer.benefit,
                                    subtitle: offerSubtitle(for: hit.offer, fit: fit),
                                    keyword: activeKeyword,
                                    trailingTag: fit == .pending ? "待定" : nil,
                                    isSelected: isSelected,
                                    isHovered: hoveredResult == .offer(hit.offer.id),
                                    onHover: { setHover($0, key: .offer(hit.offer.id)) }
                                ) {
                                    store.globalSearchPreviewTarget = .offer(id: hit.offer.id)
                                }
                            }
                        }

                        if !results.tracking.isEmpty {
                            sectionHeader("跟踪", count: results.tracking.count)
                            ForEach(results.tracking, id: \.participation.id) { hit in
                                let isSelected: Bool = {
                                    if case .tracking(let offerId, _) = activeTarget {
                                        return offerId == hit.offer.id
                                    }
                                    return false
                                }()
                                GlobalResultRow(
                                    issuer: hit.offer.issuer,
                                    title: hit.offer.title,
                                    subtitle: trackingSubtitle(for: hit.offer, participation: hit.participation),
                                    keyword: activeKeyword,
                                    trailingTag: nil,
                                    isSelected: isSelected,
                                    isHovered: hoveredResult == .tracking(hit.participation.id),
                                    onHover: { setHover($0, key: .tracking(hit.participation.id)) }
                                ) {
                                    store.globalSearchPreviewTarget = .tracking(
                                        offerId: hit.offer.id,
                                        periodKey: hit.participation.periodKey
                                    )
                                }
                            }
                        }

                        if !results.holdings.isEmpty {
                            sectionHeader("卡片", count: results.holdings.count)
                            ForEach(results.holdings, id: \.holding.id) { hit in
                                let tail = hit.holding.last4.map { " ··\($0)" } ?? ""
                                GlobalResultRow(
                                    issuer: hit.holding.institution,
                                    title: "\(hit.holding.name)\(tail)",
                                    subtitle: holdingSubtitle(for: hit.holding),
                                    keyword: activeKeyword,
                                    trailingTag: nil,
                                    isSelected: false,
                                    isHovered: hoveredResult == .holding(hit.holding.id),
                                    onHover: { setHover($0, key: .holding(hit.holding.id)) }
                                ) {
                                    onEditHolding(hit.holding)
                                }
                            }
                        }
                    }
                    .padding(.bottom, 12)
                }
                .scrollEdgeEffectStyle(.soft, for: .top)
                .contentMargins(.trailing, 8, for: .scrollContent)
            }
        }
        .accessibilityIdentifier("workspace.search.results")
        .background(DRColor.listBackground)
    }

    private func entitlementSubtitle(for ent: EntitlementRecord) -> String {
        let detail = store.entitlementDetail(entitlementId: ent.id, contextHoldingId: nil)
        let balanceText = detail?.remainingBalance?.formattedString ?? ent.valueDisplay
        if ent.family == .allowancePool && ent.linkedHoldingIds.count > 1 {
            return "共享池 · \(ent.linkedHoldingIds.count) 张卡 · 剩余 \(balanceText)"
        }
        let expiryText = formattedExpiry(ent.expiresAt)
        let secondPart: String = {
            if let expiryText { return expiryText }
            if let remaining = detail?.remainingBalance { return "剩余 \(remaining.formattedString)" }
            return ent.valueDisplay
        }()
        if let card = detail?.linkedHoldings.first {
            let tail = card.last4.map { " ··\($0)" } ?? ""
            return "\(card.name)\(tail) · \(secondPart)"
        }
        return "\(IssuerRegistry.canonicalName(for: ent.issuer)) · \(secondPart)"
    }

    private func offerSubtitle(for offer: OfferRecord, fit: FitStatus) -> String {
        let pubDate = formattedShortDate(offer.publishedAt)
        var parts: [String] = [offer.issuer]
        if let pubDate {
            parts.append(pubDate)
        }
        if fit != .pending {
            parts.append(fit.rawValue)
        }
        return parts.joined(separator: " · ")
    }

    private func trackingSubtitle(for offer: OfferRecord, participation: ParticipationRecord) -> String {
        if let row = store.trackedCampaign(offerId: offer.id) {
            return "\(offer.issuer) · \(row.statusText)"
        }
        let status = participation.trackingEnabled ? "进行中" : "已停止"
        return "\(offer.issuer) · \(status)"
    }

    private func holdingSubtitle(for holding: HoldingRecord) -> String {
        let networkName: String? = holding.network.map { net in
            switch net {
            case .unionpay: return "银联"
            case .visa: return "Visa"
            case .mastercard: return "Mastercard"
            case .amex: return "Amex"
            case .jcb: return "JCB"
            }
        }
        return [holding.institution, networkName]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
    }

    private func formattedShortDate(_ iso: String) -> String? {
        if let date = ISO8601Timestamp.date(from: iso) {
            let comps = Calendar(identifier: .gregorian).dateComponents(in: .current, from: date)
            if let m = comps.month, let d = comps.day {
                return "\(m)月\(d)日"
            }
        }
        let prefix = String(iso.prefix(10))
        let parts = prefix.split(separator: "-")
        if parts.count == 3, let m = Int(parts[1]), let d = Int(parts[2]) {
            return "\(m)月\(d)日"
        }
        return nil
    }

    private func formattedExpiry(_ raw: String?) -> String? {
        guard let raw, let parsed = CalendarPlanner.parseDeadline(raw) else { return nil }
        let day: CivilDate = switch parsed {
        case .dateOnly(let d): d
        case .timed(let dt): CalendarPlanner.civilDate(of: dt, in: .current)
        }
        return "\(day.month)月\(day.day)日到期"
    }

    private func setHover(_ isHovered: Bool, key: ResultKey) {
        if isHovered {
            hoveredResult = key
        } else if hoveredResult == key {
            hoveredResult = nil
        }
    }

    private func sectionHeader(_ title: String, count: Int) -> some View {
        Text("\(title) · \(count)")
            .font(DRFont.captionStrong)
            .foregroundStyle(DRColor.dim)
            .monospacedDigit()
            .padding(.horizontal, 20)
            .padding(.top, 14)
            .padding(.bottom, 6)
    }
}

private struct GlobalResultRow: View {
    let issuer: String
    let title: String
    let subtitle: String
    let keyword: String
    let trailingTag: String?
    let isSelected: Bool
    let isHovered: Bool
    let onHover: (Bool) -> Void
    let action: () -> Void
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        Button(action: action) {
            HStack(spacing: 11) {
                IssuerMarkView(issuer: issuer, size: 30, cornerRadius: 8)
                VStack(alignment: .leading, spacing: 2) {
                    Text(highlighted(title, keyword: keyword))
                        .font(DRFont.bodyStrong)
                        .foregroundStyle(DRColor.ink)
                        .lineLimit(1)
                    Text(highlighted(subtitle, keyword: keyword))
                        .font(DRFont.footnote)
                        .foregroundStyle(DRColor.dim)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                if let trailingTag {
                    SemanticTag(trailingTag, tone: trailingTag == "待定" ? .warning : .neutral)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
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
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 8)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .onHover(perform: onHover)
    }

    private func highlighted(_ text: String, keyword: String) -> AttributedString {
        var attr = AttributedString(text)
        guard !keyword.isEmpty else { return attr }
        var searchStart = attr.startIndex
        while searchStart < attr.endIndex,
              let range = attr[searchStart..<attr.endIndex].range(of: keyword, options: .caseInsensitive) {
            attr[range].backgroundColor = DRColor.evidenceHighlight
            searchStart = range.upperBound
        }
        return attr
    }
}
