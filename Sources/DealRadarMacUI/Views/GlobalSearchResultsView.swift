import DealRadarCore
import SwiftUI

/// In-place Global Search results column matching `searchResults()` in `docs/design/panels.js`.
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

    public var body: some View {
        let results = store.globalSearchResults
        let hasQuery = !(store.globalSearchQuery ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("搜索结果")
                    .accessibilityIdentifier("workspace.search.results")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(DRColor.ink)
                if hasQuery {
                    Text("\(results.totalCount) 条")
                        .font(.system(size: 12))
                        .foregroundStyle(DRColor.dim)
                        .monospacedDigit()
                }
                Spacer()
                Button(action: store.endGlobalSearch) {
                    Label("退出搜索", systemImage: "xmark")
                        .labelStyle(.iconOnly)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .foregroundStyle(DRColor.dim)
                .buttonStyle(.plain)
                .help("退出搜索 (Esc)")
                .accessibilityIdentifier("workspace.search.exit")
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 7)

            Rectangle()
                .fill(DRColor.line)
                .frame(height: 1)

            if !hasQuery || results.isEmpty {
                WorkspaceEmptyStateView(
                    title: hasQuery ? "没有匹配结果" : "输入关键词开始搜索",
                    message: hasQuery ? "试试其他关键词。" : "可搜索活动、跟踪记录、卡片和权益。",
                    systemImage: "magnifyingglass"
                )
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        if !results.offers.isEmpty {
                            sectionHeader("发现", count: results.offers.count)
                            ForEach(Array(results.offers.enumerated()), id: \.element.offer.id) { index, hit in
                                let fit = FitEvaluator.evaluate(
                                    offer: hit.offer,
                                    holdings: store.holdings,
                                    catalogInitialized: store.userProfile.catalogInitialized
                                )
                                GlobalResultRow(
                                    issuer: hit.offer.issuer,
                                    title: hit.offer.benefit,
                                    subtitle: "\(hit.offer.issuer) · \(fit.rawValue)",
                                    isHovered: hoveredResult == .offer(hit.offer.id),
                                    showDivider: index > 0 && hoveredResult != .offer(hit.offer.id)
                                        && hoveredResult != .offer(results.offers[index - 1].offer.id),
                                    onHover: { setHover($0, key: .offer(hit.offer.id)) }
                                ) {
                                    store.openOffer(id: hit.offer.id, fromTitle: "全局搜索")
                                }
                            }
                        }

                        if !results.tracking.isEmpty {
                            sectionHeader("跟踪", count: results.tracking.count)
                            ForEach(Array(results.tracking.enumerated()), id: \.element.participation.id) { index, hit in
                                let prefix = hit.participation.trackingEnabled ? "" : "已停止 · "
                                GlobalResultRow(
                                    issuer: hit.offer.issuer,
                                    title: hit.offer.title,
                                    subtitle: "\(prefix)\(hit.participation.periodKey)",
                                    isHovered: hoveredResult == .tracking(hit.participation.id),
                                    showDivider: index > 0 && hoveredResult != .tracking(hit.participation.id)
                                        && hoveredResult != .tracking(results.tracking[index - 1].participation.id),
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

                        if !results.entitlements.isEmpty {
                            sectionHeader("卡包 · 权益", count: results.entitlements.count)
                            ForEach(Array(results.entitlements.enumerated()), id: \.element.entitlement.id) { index, hit in
                                GlobalResultRow(
                                    issuer: hit.entitlement.issuer,
                                    title: hit.entitlement.title,
                                    subtitle: hit.entitlement.valueDisplay,
                                    isHovered: hoveredResult == .entitlement(hit.entitlement.id),
                                    showDivider: index > 0 && hoveredResult != .entitlement(hit.entitlement.id)
                                        && hoveredResult != .entitlement(results.entitlements[index - 1].entitlement.id),
                                    onHover: { setHover($0, key: .entitlement(hit.entitlement.id)) }
                                ) {
                                    store.openEntitlement(id: hit.entitlement.id, fromTitle: "全局搜索")
                                }
                            }
                        }

                        if !results.holdings.isEmpty {
                            sectionHeader("卡包 · 资料", count: results.holdings.count)
                            ForEach(Array(results.holdings.enumerated()), id: \.element.holding.id) { index, hit in
                                let tail = hit.holding.last4.map { " · \($0)" } ?? ""
                                GlobalResultRow(
                                    issuer: hit.holding.institution,
                                    title: "\(hit.holding.name)\(tail)",
                                    subtitle: hit.holding.institution,
                                    isHovered: hoveredResult == .holding(hit.holding.id),
                                    showDivider: index > 0 && hoveredResult != .holding(hit.holding.id)
                                        && hoveredResult != .holding(results.holdings[index - 1].holding.id),
                                    onHover: { setHover($0, key: .holding(hit.holding.id)) }
                                ) {
                                    onEditHolding(hit.holding)
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                }
            }
        }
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
        HStack {
            Text(title)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(DRColor.dim)
            Spacer()
            Text("\(count)")
                .font(.system(size: 12))
                .foregroundStyle(DRColor.dim)
                .monospacedDigit()
        }
        .padding(.horizontal, 8)
        .padding(.top, 12)
        .padding(.bottom, 4)
    }
}

private struct GlobalResultRow: View {
    let issuer: String
    let title: String
    let subtitle: String
    let isHovered: Bool
    let showDivider: Bool
    let onHover: (Bool) -> Void
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                IssuerMarkView(issuer: issuer, size: 26)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(DRColor.ink)
                        .lineLimit(1)
                    Text(subtitle)
                        .font(.system(size: 12))
                        .foregroundStyle(DRColor.dim)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(DRColor.dim.opacity(0.7))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(isHovered ? DRColor.hover : .clear, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover(perform: onHover)
        .overlay(alignment: .top) {
            if showDivider {
                Rectangle().fill(DRColor.line)
                    .frame(height: 1)
                    .padding(.leading, 44)
                    .padding(.trailing, 8)
                    .allowsHitTesting(false)
            }
        }
    }
}
