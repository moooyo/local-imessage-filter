import DealRadarCore
import SwiftUI

/// In-place Global Search results column matching `Search.dc.html`.
public struct GlobalSearchResultsView: View {
    let store: WorkspaceStore
    let onEditHolding: (HoldingRecord) -> Void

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
        let precomputedTerms = Self.highlightTerms(for: activeKeyword)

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
                                    highlightTokens: precomputedTerms,
                                    trailingTag: nil,
                                    isSelected: isSelected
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
                            let hasActiveHoldings = store.holdings.contains { $0.active && $0.kind != .region }
                            ForEach(results.offers, id: \.offer.id) { hit in
                                let fit = hit.fitStatus ?? FitEvaluator.evaluate(
                                    offer: hit.offer,
                                    holdings: store.holdings,
                                    catalogInitialized: store.userProfile.catalogInitialized
                                )
                                let isAssociated = hit.offer.isManual
                                    || (!store.userProfile.catalogInitialized && !hasActiveHoldings)
                                    || OfferVisibility.isAssociated(hit.offer, holdings: store.holdings)
                                let trailingTag: String? = !isAssociated
                                    ? "尚未关联"
                                    : (fit == .pending ? "待定" : nil)
                                let isSelected: Bool = {
                                    if case .offer(let id) = activeTarget {
                                        return id == hit.offer.id
                                    }
                                    return false
                                }()
                                let offerTitle = hit.offer.title.trimmingCharacters(in: .whitespacesAndNewlines)
                                GlobalResultRow(
                                    issuer: hit.offer.issuer,
                                    title: offerTitle.isEmpty ? hit.offer.benefit : offerTitle,
                                    subtitle: offerSubtitle(for: hit.offer, fit: fit, hasTrailingTag: trailingTag != nil),
                                    highlightTokens: precomputedTerms,
                                    trailingTag: trailingTag,
                                    isSelected: isSelected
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
                                    highlightTokens: precomputedTerms,
                                    trailingTag: nil,
                                    isSelected: isSelected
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
                                let isSelected: Bool = {
                                    if case .holding(let id) = activeTarget {
                                        return id == hit.holding.id
                                    }
                                    return false
                                }()
                                GlobalResultRow(
                                    issuer: hit.holding.institution,
                                    title: "\(hit.holding.name)\(tail)",
                                    subtitle: holdingSubtitle(for: hit.holding),
                                    highlightTokens: precomputedTerms,
                                    trailingTag: nil,
                                    isSelected: isSelected
                                ) {
                                    store.globalSearchPreviewTarget = .holding(id: hit.holding.id)
                                }
                            }
                        }
                    }
                    .padding(.bottom, 12)
                    .drStableLegacyScrollbar()
                }
                .drStableDetailScroll(resetID: activeKeyword, trailingContentMargin: 8)
                .scrollEdgeEffectStyle(.soft, for: .top)
                .clipped()
                .contentMargins(.trailing, 8, for: .scrollContent)
            }
        }
        .accessibilityIdentifier("workspace.search.results")
        .background(DRColor.listBackground)
    }

    private static let gregorianCalendar = Calendar(identifier: .gregorian)

    private func entitlementSubtitle(for ent: EntitlementRecord) -> String {
        let remaining: ScaledQuantity? = (ent.family == .voucherInstance) ? nil : BalanceCalculator.remainingBalance(from: ent.logs)
        let balanceText = remaining?.formattedString ?? ent.valueDisplay
        let linkedIDs = ent.linkedHoldingIds
        if ent.family == .allowancePool && linkedIDs.count > 1 {
            return "共享池 · \(linkedIDs.count) 张卡 · 剩余 \(balanceText)"
        }
        let expiryText = formattedExpiry(ent.expiresAt)
        let secondPart: String = {
            if let expiryText { return expiryText }
            if let remaining { return "剩余 \(remaining.formattedString)" }
            return ent.valueDisplay
        }()
        if let firstHoldingID = linkedIDs.first,
           let card = store.holdings.first(where: { $0.id == firstHoldingID }) {
            let tail = card.last4.map { " ··\($0)" } ?? ""
            return "\(card.name)\(tail) · \(secondPart)"
        }
        return "\(IssuerRegistry.canonicalName(for: ent.issuer)) · \(secondPart)"
    }

    private func offerSubtitle(for offer: OfferRecord, fit: FitStatus, hasTrailingTag: Bool) -> String {
        let pubDate = formattedShortDate(offer.publishedAt)
        var parts: [String] = [offer.issuer]
        if let pubDate {
            parts.append(pubDate)
        }
        if !hasTrailingTag && fit != .pending {
            parts.append(fit.rawValue)
        }
        return parts.joined(separator: " · ")
    }

    private func trackingSubtitle(for offer: OfferRecord, participation: ParticipationRecord) -> String {
        if let row = store.trackedCampaign(offerId: offer.id) {
            return "\(offer.issuer) · \(humanizeISODates(in: row.statusText))"
        }
        let status = participation.trackingEnabled ? "进行中" : "已停止"
        return "\(offer.issuer) · \(status)"
    }

    private static let isoDateRegex = try? NSRegularExpression(pattern: "\\b\\d{4}-(\\d{2})-(\\d{2})\\b")

    private func humanizeISODates(in text: String) -> String {
        guard let regex = Self.isoDateRegex else { return text }
        let ns = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return text }
        var result = text
        for match in matches.reversed() {
            guard match.numberOfRanges == 3,
                  let fullRange = Range(match.range, in: result),
                  let mRange = Range(match.range(at: 1), in: result),
                  let dRange = Range(match.range(at: 2), in: result),
                  let m = Int(result[mRange]),
                  let d = Int(result[dRange]) else { continue }
            result.replaceSubrange(fullRange, with: "\(m)月\(d)日")
        }
        return result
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
        let feeSummary: String? = {
            guard holding.kind == .card, let fee = holding.annualFee else { return nil }
            switch fee.policy {
            case .free:
                return "免年费"
            case .charged:
                let waived = fee.isWaivedForCurrentCycle(asOf: store.referenceDate)
                return "年费 \(fee.formattedAmount)（\(waived ? "本轮已免" : "本轮未免")）"
            }
        }()
        return [holding.institution, networkName, feeSummary]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
    }

    private func formattedShortDate(_ iso: String) -> String? {
        if let date = ISO8601Timestamp.date(from: iso) {
            let comps = Self.gregorianCalendar.dateComponents(in: .current, from: date)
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
        let yPrefix = day.year == store.referenceDate.year ? "" : "\(day.year)年"
        return "\(yPrefix)\(day.month)月\(day.day)日 到期"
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
    private static func highlightTerms(for keyword: String) -> [String] {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let rawTokens = trimmed
            .split(whereSeparator: { $0.isWhitespace })
            .map(String.init)
            .filter { !$0.isEmpty }
        var expanded: [String] = []
        var seen: Set<String> = []
        func appendTerm(_ value: String) {
            let clean = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty else { return }
            let key = clean.lowercased()
            if seen.insert(key).inserted {
                expanded.append(clean)
            }
        }
        appendTerm(trimmed)
        for token in rawTokens {
            appendTerm(token)
            if let known = IssuerRegistry.matchKnownIssuer(rawIssuer: token) {
                appendTerm(known.canonicalName)
            }
            for group in LocalSearchEngine.domainSynonyms where group.contains(where: { $0.caseInsensitiveCompare(token) == .orderedSame }) {
                for synonym in group {
                    appendTerm(synonym)
                }
            }
        }
        return expanded.sorted { $0.count > $1.count }
    }
}

private struct GlobalResultRow: View {
    let issuer: String
    let title: String
    let subtitle: String
    let highlightTokens: [String]
    let trailingTag: String?
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 11) {
                IssuerMarkView(issuer: issuer, size: 30, cornerRadius: 8)
                VStack(alignment: .leading, spacing: 2) {
                    Text(highlighted(title, tokens: highlightTokens))
                        .font(DRFont.bodyStrong)
                        .foregroundStyle(DRColor.ink)
                        .lineLimit(1)
                    Text(highlighted(subtitle, tokens: highlightTokens))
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
            .modifier(
                DRRowHoverBackground(
                    isSelected: isSelected,
                    selectedFill: DRColor.tint,
                    hoverFill: DRColor.hover,
                    cornerRadius: 12,
                    highContrastBorderColor: DRColor.accent.opacity(0.6)
                )
            )
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 8)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func highlighted(_ text: String, tokens: [String]) -> AttributedString {
        var attr = AttributedString(text)
        guard !tokens.isEmpty else { return attr }
        for term in tokens {
            var searchStart = attr.startIndex
            while searchStart < attr.endIndex,
                  let range = attr[searchStart..<attr.endIndex].range(of: term, options: .caseInsensitive) {
                attr[range].backgroundColor = DRColor.evidenceHighlight
                searchStart = range.upperBound
            }
        }
        return attr
    }
}
