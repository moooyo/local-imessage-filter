import DealRadarCore
import SwiftUI

/// In-place Global Search results column matching `searchResults()` in `docs/design/panels.js`.
public struct GlobalSearchResultsView: View {
    let store: WorkspaceStore
    let onEditHolding: (HoldingRecord) -> Void

    public init(store: WorkspaceStore, onEditHolding: @escaping (HoldingRecord) -> Void) {
        self.store = store
        self.onEditHolding = onEditHolding
    }

    public var body: some View {
        let results = store.globalSearchResults

        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 13, weight: .semibold))
                Text("全局搜索 · 跨发现、跟踪与卡包")
                    .accessibilityIdentifier("workspace.search.results")
                    .font(.system(size: 12.5, weight: .semibold))
                Spacer()
                Button("退出全局") {
                    store.isGlobalSearch = false
                }
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(DRColor.accent)
                .buttonStyle(.plain)
            }
            .foregroundStyle(DRColor.accent)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(DRColor.tint.opacity(0.55))

            Rectangle()
                .fill(DRColor.line)
                .frame(height: 1)

            if results.isEmpty {
                WorkspaceEmptyStateView(
                    title: "没有匹配结果",
                    message: "试试其他关键词，或退出全局搜索。",
                    systemImage: "magnifyingglass",
                    actionTitle: "退出全局",
                    action: { store.isGlobalSearch = false }
                )
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        if !results.offers.isEmpty {
                            sectionHeader("发现", count: results.offers.count)
                            ForEach(results.offers, id: \.offer.id) { hit in
                                let fit = FitEvaluator.evaluate(
                                    offer: hit.offer,
                                    holdings: store.holdings,
                                    catalogInitialized: store.userProfile.catalogInitialized
                                )
                                GlobalResultRow(
                                    issuer: hit.offer.issuer,
                                    title: hit.offer.benefit,
                                    subtitle: "\(hit.offer.issuer) · \(fit.rawValue)"
                                ) {
                                    store.openOffer(id: hit.offer.id, fromTitle: "全局搜索")
                                }
                            }
                        }

                        if !results.tracking.isEmpty {
                            sectionHeader("跟踪", count: results.tracking.count)
                            ForEach(results.tracking, id: \.participation.id) { hit in
                                let prefix = hit.participation.trackingEnabled ? "" : "已停止 · "
                                GlobalResultRow(
                                    issuer: hit.offer.issuer,
                                    title: hit.offer.title,
                                    subtitle: "\(prefix)\(hit.participation.periodKey)"
                                ) {
                                    store.openTrackedOffer(id: hit.offer.id, fromTitle: "全局搜索")
                                }
                            }
                        }

                        if !results.entitlements.isEmpty {
                            sectionHeader("卡包 · 权益", count: results.entitlements.count)
                            ForEach(results.entitlements, id: \.entitlement.id) { hit in
                                GlobalResultRow(
                                    issuer: hit.entitlement.issuer,
                                    title: hit.entitlement.title,
                                    subtitle: hit.entitlement.valueDisplay
                                ) {
                                    store.openEntitlement(id: hit.entitlement.id, fromTitle: "全局搜索")
                                }
                            }
                        }

                        if !results.holdings.isEmpty {
                            sectionHeader("卡包 · 资料", count: results.holdings.count)
                            ForEach(results.holdings, id: \.holding.id) { hit in
                                let tail = hit.holding.last4.map { " · \($0)" } ?? ""
                                GlobalResultRow(
                                    issuer: hit.holding.institution,
                                    title: "\(hit.holding.name)\(tail)",
                                    subtitle: hit.holding.institution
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
    let action: () -> Void
    @State private var isHovered = false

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
        .onHover { isHovered = $0 }
    }
}
