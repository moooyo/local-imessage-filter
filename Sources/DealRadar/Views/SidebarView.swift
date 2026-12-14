import SwiftUI

struct SidebarView: View {
    @Bindable var store: DealStore

    var body: some View {
        SidebarListView(store: store)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                SidebarFooterView(store: store)
            }
            .navigationTitle("Rewards Filter")
    }
}

/// Isolated sidebar outline list that does NOT observe `store.scanProgress`,
/// preventing rapid progress ticks from invalidating macOS `NSOutlineView` constraints mid-layout.
private struct SidebarListView: View {
    @Bindable var store: DealStore
    @State private var showMoreBanks = false

    private var bankPartition: (primary: [DynamicIssuerTab], overflow: [DynamicIssuerTab]) {
        let all = store.dynamicBankTabs
        guard all.count > 10 else { return (all, []) }
        let selectedBankName: String? = {
            if case .issuer(let domain, let name) = store.selectedDestination, domain == .bank {
                return name
            }
            return nil
        }()
        var primary: [DynamicIssuerTab] = []
        var overflow: [DynamicIssuerTab] = []
        for (idx, tab) in all.enumerated() {
            let keepInPrimary = tab.activeCount >= 3 || idx < 8 || tab.name == selectedBankName
            if keepInPrimary {
                primary.append(tab)
            } else {
                overflow.append(tab)
            }
        }
        return (primary, overflow)
    }

    var body: some View {
        List(selection: $store.selectedDestination) {
            Section("智能视图") {
                Label("待领奖励", systemImage: "gift")
                    .lineLimit(1)
                    .badge(store.pendingRewardsCount)
                    .tag(SidebarDestination.pendingRewards)

                Label("进行中活动", systemImage: "flag.2.crossed")
                    .lineLimit(1)
                    .badge(store.activeCampaignsCount)
                    .tag(SidebarDestination.activeCampaigns)

                Label("即将过期", systemImage: "clock.badge.exclamationmark")
                    .lineLimit(1)
                    .badge(store.expiringSoonCount)
                    .tag(SidebarDestination.expiringSoon)

                Label("已完成 / 已使用", systemImage: "checkmark.circle")
                    .lineLimit(1)
                    .tag(SidebarDestination.completed)

                Label("全部优惠", systemImage: "square.grid.2x2")
                    .lineLimit(1)
                    .tag(SidebarDestination.allDeals)

                Label("航司里程", systemImage: "airplane.circle")
                    .lineLimit(1)
                    .badge(store.mileageExpiringSoonAccountCount)
                    .tag(SidebarDestination.mileage)
            }

            if !store.dynamicBankTabs.isEmpty {
                let partition = bankPartition
                Section("银行") {
                    ForEach(partition.primary) { tab in
                        bankRow(tab)
                    }
                    if !partition.overflow.isEmpty {
                        DisclosureGroup(isExpanded: $showMoreBanks) {
                            ForEach(partition.overflow) { tab in
                                bankRow(tab)
                            }
                        } label: {
                            Text("更多银行（\(partition.overflow.count)）")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }

            if !store.dynamicCardNetworkTabs.isEmpty {
                Section("卡组织") {
                    ForEach(store.dynamicCardNetworkTabs) { tab in
                        Label {
                            Text(tab.name)
                        } icon: {
                            IssuerBrandBadge(issuerName: tab.name, domain: .cardNetwork, size: 18)
                        }
                        .lineLimit(1)
                        .badge(tab.activeCount)
                        .tag(SidebarDestination.issuer(domain: .cardNetwork, name: tab.name))
                    }
                }
            }

            if !store.dynamicPaymentTabs.isEmpty {
                Section("支付平台") {
                    ForEach(store.dynamicPaymentTabs) { tab in
                        Label {
                            Text(tab.name)
                        } icon: {
                            IssuerBrandBadge(issuerName: tab.name, domain: .payment, size: 18)
                        }
                        .lineLimit(1)
                        .badge(tab.activeCount)
                        .tag(SidebarDestination.issuer(domain: .payment, name: tab.name))
                    }
                }
            }

            if !store.dynamicAirlineTabs.isEmpty {
                Section("航司") {
                    ForEach(store.dynamicAirlineTabs) { tab in
                        Label {
                            Text(tab.name)
                        } icon: {
                            IssuerBrandBadge(issuerName: tab.name, domain: .airline, size: 18)
                        }
                        .lineLimit(1)
                        .badge(tab.activeCount)
                        .tag(SidebarDestination.issuer(domain: .airline, name: tab.name))
                    }
                }
            }

            Section("管理") {
                if store.failedScanLogsCount > 0 || store.selectedDestination == .failedLogs {
                    Label {
                        Text("识别失败")
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                    }
                    .lineLimit(1)
                    .badge(store.failedScanLogsCount)
                    .tag(SidebarDestination.failedLogs)
                }

                Label("扫描记录", systemImage: "doc.text.magnifyingglass")
                    .lineLimit(1)
                    .tag(SidebarDestination.scanLog)

                Label("已过期", systemImage: "archivebox")
                    .lineLimit(1)
                    .tag(SidebarDestination.expired)
            }
        }
        .listStyle(.sidebar)
    }

    private func bankRow(_ tab: DynamicIssuerTab) -> some View {
        Label {
            Text(tab.name)
        } icon: {
            IssuerBrandBadge(issuerName: tab.name, domain: .bank, size: 18)
        }
        .lineLimit(1)
        .badge(tab.activeCount)
        .tag(SidebarDestination.issuer(domain: .bank, name: tab.name))
    }
}

/// Separate footer view observing `scanProgress` outside `List(.sidebar)`'s `NSOutlineView` hierarchy.
private struct SidebarFooterView: View {
    let store: DealStore

    var body: some View {
        VStack(spacing: 8) {
            Divider()
                .opacity(0.6)

            if let progress = store.scanProgress {
                ScanProgressCard(
                    progress: progress,
                    onTogglePause: { store.togglePauseScan() },
                    onCancel: { store.cancelBatchScan() }
                )
                .padding(.horizontal, 10)
            }

            HStack(spacing: 6) {
                Circle()
                    .fill(statusDotColor)
                    .frame(width: 7, height: 7)
                if store.permissionStatus != .authorized && store.isFDABannerDismissed {
                    Button {
                        store.isFDABannerDismissed = false
                    } label: {
                        Text("未授权 · 显示提示")
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .lineLimit(1)
                    }
                    .buttonStyle(.plain)
                    .help("重新显示完全磁盘访问权限引导横幅")
                } else {
                    Text(statusSummaryText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .help(statusSummaryText)
                }
                Spacer()
                SettingsLink {
                    Image(systemName: "gearshape")
                        .font(.callout)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("偏好设置 (⌘,)")
                .accessibilityLabel("偏好设置")
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 10)
        }
        .padding(.top, 6)
    }

    private var statusDotColor: Color {
        if store.permissionStatus != .authorized {
            return .orange
        }
        return (store.isMessagesMonitoringActive || store.isWeChatMonitoringActive) ? .green : .secondary
    }

    private var statusSummaryText: String {
        if store.permissionStatus != .authorized {
            return "未授权完全磁盘访问"
        }
        let channels = store.activeMonitoringChannelsSummary
        if channels.isEmpty {
            return "监控已暂停 · \(store.activeEngineLabel)"
        }
        return "\(channels) · \(store.activeEngineLabel)"
    }
}
