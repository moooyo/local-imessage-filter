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

        VStack(spacing: 0) {
            if results.isEmpty {
                WorkspaceEmptyStateView(
                    title: activeKeyword.isEmpty ? "没有匹配结果" : "未找到「\(activeKeyword)」",
                    message: "试试其他关键词。",
                    systemImage: "magnifyingglass"
                )
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        if !results.entitlements.isEmpty {
                            sectionHeader("卡包权益", count: results.entitlements.count)
                            ForEach(results.entitlements, id: \.entitlement.id) { hit in
                                let isSelected = store.activeSpace == .wallet
                                    && store.selectedWalletRowId?.hasSuffix("::\(hit.entitlement.id)") == true
                                GlobalResultRow(
                                    issuer: hit.entitlement.issuer,
                                    title: hit.entitlement.title,
                                    subtitle: "\(hit.entitlement.issuer) · \(hit.entitlement.valueDisplay)",
                                    keyword: activeKeyword,
                                    trailingTag: nil,
                                    isSelected: isSelected,
                                    isHovered: hoveredResult == .entitlement(hit.entitlement.id),
                                    onHover: { setHover($0, key: .entitlement(hit.entitlement.id)) }
                                ) {
                                    store.openEntitlement(id: hit.entitlement.id, fromTitle: "全局搜索")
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
                                let isSelected = (store.activeSpace == .discovery || store.activeSpace == .cardApply)
                                    && store.selectedOfferId == hit.offer.id
                                GlobalResultRow(
                                    issuer: hit.offer.issuer,
                                    title: hit.offer.benefit,
                                    subtitle: "\(hit.offer.issuer) · \(fit.rawValue)",
                                    keyword: activeKeyword,
                                    trailingTag: fit == .pending ? "待定" : nil,
                                    isSelected: isSelected,
                                    isHovered: hoveredResult == .offer(hit.offer.id),
                                    onHover: { setHover($0, key: .offer(hit.offer.id)) }
                                ) {
                                    store.openOffer(id: hit.offer.id, fromTitle: "全局搜索")
                                }
                            }
                        }

                        if !results.tracking.isEmpty {
                            sectionHeader("跟踪", count: results.tracking.count)
                            ForEach(results.tracking, id: \.participation.id) { hit in
                                let prefix = hit.participation.trackingEnabled ? "" : "已停止 · "
                                let isSelected = store.activeSpace == .tracking && store.selectedTrackedOfferId == hit.offer.id
                                GlobalResultRow(
                                    issuer: hit.offer.issuer,
                                    title: hit.offer.title,
                                    subtitle: "\(hit.offer.issuer) · \(prefix)\(hit.participation.periodKey)",
                                    keyword: activeKeyword,
                                    trailingTag: nil,
                                    isSelected: isSelected,
                                    isHovered: hoveredResult == .tracking(hit.participation.id),
                                    onHover: { setHover($0, key: .tracking(hit.participation.id)) }
                                ) {
                                    store.openTrackedOffer(
                                        id: hit.offer.id,
                                        fromTitle: "全局搜索",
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
                                    subtitle: hit.holding.institution,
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
            }
        }
        .accessibilityIdentifier("workspace.search.results")
        .background(DRColor.listBackground)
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
        if let range = attr.range(of: keyword, options: .caseInsensitive) {
            attr[range].foregroundColor = DRColor.accent
            attr[range].font = DRFont.bodyStrong
        }
        return attr
    }
}
