import DealRadarCore
import SwiftUI

/// In-place Global Search results rendered directly inside the master list pane when
/// `store.isGlobalSearch == true`, backed by `LocalSearchEngine.searchWorkspace`.
public struct GlobalSearchResultsView: View {
    let store: SyntheticWorkspaceStore

    public init(store: SyntheticWorkspaceStore) {
        self.store = store
    }

    public var body: some View {
        let results = store.globalSearchResults

        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 1) {
                    Text("全局搜索 · 跨发现、跟踪与卡包")
                        .font(.subheadline.weight(.semibold))
                    Text("共命中 \(results.totalCount) 条记录（支持拼音、同义词与别称）")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                Spacer()
                Button("退出全局") {
                    store.isGlobalSearch = false
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(Color.accentColor.opacity(0.06))

            Divider()

            if results.isEmpty {
                ContentUnavailableView(
                    "没有匹配结果",
                    systemImage: "magnifyingglass",
                    description: Text("试试银行别称（如「交行」「招行」）、同义词（如「龙腾」「贵宾厅」），或退出全局搜索。")
                )
            } else {
                List {
                    if !results.offers.isEmpty {
                        Section("发现 · 优惠活动（\(results.offers.count)）") {
                            ForEach(results.offers, id: \.offer.id) { hit in
                                Button {
                                    store.openOffer(id: hit.offer.id, fromTitle: "全局搜索")
                                } label: {
                                    HStack(spacing: 8) {
                                        IssuerMarkView(issuer: hit.offer.issuer, size: 22)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(hit.offer.benefit)
                                                .font(.subheadline.weight(.semibold))
                                                .foregroundStyle(.primary)
                                                .lineLimit(1)
                                            Text("\(hit.offer.issuer) · \(hit.offer.title)")
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                        }
                                        Spacer()
                                        if hit.offer.isFavorite {
                                            Image(systemName: "star.fill")
                                                .font(.caption2)
                                                .foregroundStyle(.orange)
                                        }
                                        Image(systemName: "chevron.right")
                                            .font(.caption2)
                                            .foregroundStyle(.tertiary)
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    if !results.tracking.isEmpty {
                        Section("跟踪（\(results.tracking.count)）") {
                            ForEach(results.tracking, id: \.participation.id) { hit in
                                Button {
                                    store.openTrackedOffer(id: hit.offer.id, fromTitle: "全局搜索")
                                } label: {
                                    HStack(spacing: 8) {
                                        IssuerMarkView(issuer: hit.offer.issuer, size: 22)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(hit.offer.title)
                                                .font(.subheadline.weight(.medium))
                                                .foregroundStyle(.primary)
                                                .lineLimit(1)
                                            Text("\(hit.offer.issuer) · 期次 \(hit.participation.periodKey) · \(reminderLevelDisplay(hit.participation.reminderLevel))")
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                        }
                                        Spacer()
                                        Image(systemName: "chevron.right")
                                            .font(.caption2)
                                            .foregroundStyle(.tertiary)
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    if !results.entitlements.isEmpty {
                        Section("卡包 · 权益（\(results.entitlements.count)）") {
                            ForEach(results.entitlements, id: \.entitlement.id) { hit in
                                Button {
                                    store.openEntitlement(
                                        id: hit.entitlement.id,
                                        holdingId: hit.entitlement.linkedHoldingIds.first,
                                        fromTitle: "全局搜索"
                                    )
                                } label: {
                                    HStack(spacing: 8) {
                                        IssuerMarkView(issuer: hit.entitlement.issuer, size: 22)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(hit.entitlement.title)
                                                .font(.subheadline.weight(.medium))
                                                .foregroundStyle(.primary)
                                                .lineLimit(1)
                                            let balance = hit.entitlement.family == .voucherInstance
                                                ? nil
                                                : BalanceCalculator.remainingBalance(from: hit.entitlement.logs)
                                            Text("\(hit.entitlement.issuer) · \(balance?.formattedString ?? hit.entitlement.valueDisplay)")
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                                .monospacedDigit()
                                                .lineLimit(1)
                                        }
                                        Spacer()
                                        EntitlementStateBadge(state: hit.entitlement.state)
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    if !results.holdings.isEmpty {
                        Section("卡包 · 卡片与账户（\(results.holdings.count)）") {
                            ForEach(results.holdings, id: \.holding.id) { hit in
                                Button {
                                    store.pushNavigationSnapshot(title: "全局搜索")
                                    store.isGlobalSearch = false
                                    store.selectedInstitutionKey = nil
                                    store.selectedSpace = .wallet
                                    if let firstRow = store.walletCardGroups(statusFilter: nil, institutionKey: nil)
                                        .first(where: { $0.id == hit.holding.id })?.rows.first {
                                        store.selectedWalletRowId = firstRow.id
                                    }
                                } label: {
                                    HStack(spacing: 8) {
                                        IssuerMarkView(issuer: hit.holding.institution, size: 22)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text("\(hit.holding.name)\(hit.holding.last4.map { " · \($0)" } ?? "")")
                                                .font(.subheadline.weight(.medium))
                                                .foregroundStyle(.primary)
                                            Text([hit.holding.canonicalInstitution, hit.holding.region].compactMap { $0 }.joined(separator: " · "))
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                        Image(systemName: "chevron.right")
                                            .font(.caption2)
                                            .foregroundStyle(.tertiary)
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
                .listStyle(.inset)
            }
        }
    }
}
