import DealRadarCore
import DealRadarSync
import SwiftUI
import UIKit

struct ContentView: View {
    @Bindable var store: IOSDealStore
    @State private var selectedDeal: DealItem?

    var body: some View {
        TabView {
            Tab("待用", systemImage: "gift") {
                PendingRewardsTab(store: store, selectedDeal: $selectedDeal)
            }
            .badge(store.pendingRewards.count)

            Tab("活动", systemImage: "flag.2.crossed") {
                ActiveCampaignsTab(store: store, selectedDeal: $selectedDeal)
            }
            .badge(store.activeCampaigns.count)

            Tab("同步", systemImage: "icloud") {
                SyncAndImportTab(store: store)
            }
        }
        .sheet(item: $selectedDeal) { deal in
            DealDetailSheet(store: store, deal: deal)
        }
        .overlay(alignment: .bottom) {
            if let toast = store.toastMessage {
                Text(toast)
                    .font(.footnote.weight(.medium))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(.ultraThinMaterial, in: Capsule())
                    .padding(.bottom, 64)
            }
        }
    }
}

private struct PendingRewardsTab: View {
    @Bindable var store: IOSDealStore
    @Binding var selectedDeal: DealItem?
    @Environment(\.openURL) private var openURL

    var body: some View {
        NavigationStack {
            List {
                if store.pendingRewards.isEmpty {
                    ContentUnavailableView("暂无待领奖励", systemImage: "gift", description: Text("Mac 扫描到新券码或微信分享后会自动同步到这里。"))
                } else {
                    ForEach(store.pendingRewards) { deal in
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(deal.issuerName)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                Text(deal.title)
                                    .font(.body.weight(.medium))
                                    .lineLimit(2)
                                if !deal.benefitSummary.isEmpty {
                                    Text(deal.benefitSummary)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                            Spacer()
                            quickActionButton(for: deal)
                        }
                        .contentShape(Rectangle())
                        .onTapGesture { selectedDeal = deal }
                        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                            Button("已使用") {
                                store.markAsUsed(deal.id)
                            }
                            .tint(.green)
                        }
                    }
                }
            }
            .navigationTitle("待领奖励")
            .refreshable {
                await store.onAppActive()
            }
        }
    }

    @ViewBuilder
    private func quickActionButton(for deal: DealItem) -> some View {
        if let linkEntry = deal.actionEntries.first(where: { $0.launchURL != nil }),
           let url = linkEntry.launchURL {
            Button("直达") {
                openURL(url)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
        } else if let codeEntry = deal.actionEntries.first(where: { $0.kind == .couponCode || $0.kind == .passphrase }) {
            Button("复制码") {
                UIPasteboard.general.string = codeEntry.value
                store.showToast("已复制：\(codeEntry.value)")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
    }
}

private struct ActiveCampaignsTab: View {
    @Bindable var store: IOSDealStore
    @Binding var selectedDeal: DealItem?

    var body: some View {
        NavigationStack {
            List {
                if store.totalRecordedEarningsCNY > 0 {
                    Section {
                        LabeledContent("历史累计实得收益") {
                            Text(String(format: "¥%.0f", store.totalRecordedEarningsCNY))
                                .font(.headline)
                                .foregroundStyle(.green)
                                .monospacedDigit()
                        }
                    }
                }

                if store.activeCampaigns.isEmpty {
                    ContentUnavailableView("暂无进行中活动", systemImage: "flag.2.crossed", description: Text("在银行 App 截屏并点「分享 → 存入 DealRadar」即可自动更新进度。"))
                } else {
                    ForEach(store.activeCampaigns) { deal in
                        let campaign = deal.campaign ?? CampaignDetails(rewardDescription: deal.benefitSummary)
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(deal.issuerName)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Text(campaign.stage.displayName)
                                    .font(.caption2.weight(.medium))
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 2)
                                    .background(Color.accentColor.opacity(0.14), in: Capsule())
                            }
                            Text(deal.title)
                                .font(.body.weight(.medium))
                            if campaign.progressUnit != .checklist && campaign.effectiveTarget > 0 {
                                ProgressView(value: campaign.progressFraction)
                                Text(campaign.progressSummaryText)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                            }
                        }
                        .padding(.vertical, 4)
                        .contentShape(Rectangle())
                        .onTapGesture { selectedDeal = deal }
                    }
                }
            }
            .navigationTitle("进行中活动")
            .refreshable {
                await store.onAppActive()
            }
        }
    }
}

private struct SyncAndImportTab: View {
    @Bindable var store: IOSDealStore

    var body: some View {
        NavigationStack {
            Form {
                Section("快捷录入") {
                    Button {
                        Task { await store.importFromClipboard() }
                    } label: {
                        Label("粘贴剪贴板文本 / 截图识别", systemImage: "doc.on.clipboard")
                    }
                }

                Section("iCloud 私有同步与算力") {
                    Toggle("卸载 AI 识别给 Mac 后台代算", isOn: $store.offloadAnalysisToMac)
                    LabeledContent("同步状态", value: syncStatusLabel)
                    LabeledContent("已归档优惠数", value: "\(store.deals.count)")
                    Button("立即与 Mac 同步") {
                        Task { await store.onAppActive() }
                    }
                }
            }
            .navigationTitle("同步与录入")
        }
    }

    private var syncStatusLabel: String {
        switch store.syncStatus {
        case .idle: "就绪"
        case .syncing: "同步中…"
        case .succeeded(let date): "已同步 · \(date.formatted(date: .omitted, time: .shortened))"
        case .unavailable(let msg): msg
        case .failed(let msg): "失败：\(msg)"
        }
    }
}
