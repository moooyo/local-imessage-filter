import DealRadarCore
import DealRadarSync
import PhotosUI
import SwiftUI
import UIKit

struct ContentView: View {
    @Bindable var store: IOSDealStore
    @State private var selectedDealID: UUID?

    var body: some View {
        TabView {
            Tab("待用", systemImage: "gift") {
                PendingRewardsTab(store: store, selectedDealID: $selectedDealID)
            }
            .badge(store.bucketCounts.pendingRewards)

            Tab("活动", systemImage: "flag.2.crossed") {
                ActiveCampaignsTab(store: store, selectedDealID: $selectedDealID)
            }
            .badge(store.bucketCounts.activeCampaigns)

            Tab("同步", systemImage: "icloud") {
                SyncAndImportTab(store: store, selectedDealID: $selectedDealID)
            }
            .badge(store.pendingMacOffloadCount)
        }
        .sheet(isPresented: Binding(
            get: { selectedDealID != nil },
            set: { if !$0 { selectedDealID = nil } }
        )) {
            if let dealID = selectedDealID {
                DealDetailSheet(
                    store: store,
                    dealID: dealID,
                    onSelectDeal: { nextID in
                        selectedDealID = nextID
                    }
                )
            }
        }
        .onChange(of: selectedDealID) { _, newID in
            store.beginInspectingDeal(id: newID)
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
    @Binding var selectedDealID: UUID?
    @Environment(\.openURL) private var openURL

    var body: some View {
        let items = store.pendingRewardSummaries
        NavigationStack {
            List {
                if items.isEmpty {
                    ContentUnavailableView(
                        store.rewardsSearchQuery.isEmpty ? "暂无待领奖励" : "无匹配结果",
                        systemImage: store.rewardsSearchQuery.isEmpty ? "gift" : "magnifyingglass",
                        description: Text(store.rewardsSearchQuery.isEmpty ? "Mac 扫描到新券码或微信分享后会自动同步到这里。" : "请尝试更换关键词。")
                    )
                } else {
                    ForEach(items) { deal in
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 6) {
                                    Text(deal.issuerName)
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.secondary)
                                    if deal.isExpiringWithin48Hours() {
                                        Text("即将到期")
                                            .font(.caption2.weight(.semibold))
                                            .foregroundStyle(.orange)
                                    }
                                }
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
                        .onTapGesture { selectedDealID = deal.id }
                        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                            Button("已使用") {
                                store.markAsUsed(deal.id)
                            }
                            .tint(.green)
                        }
                        .swipeActions(edge: .leading, allowsFullSwipe: false) {
                            Button("忽略") {
                                store.markAsIgnored(deal.id)
                            }
                            .tint(.orange)
                            Button("删除", role: .destructive) {
                                store.deleteDeal(deal.id)
                            }
                        }
                    }
                }
            }
            .navigationTitle("待领奖励")
            .searchable(text: $store.rewardsSearchQuery, prompt: "搜索机构、券码或标题")
            .refreshable {
                await store.onAppActive()
            }
        }
    }

    @ViewBuilder
    private func quickActionButton(for deal: DealSummaryRow) -> some View {
        if let url = deal.primaryLaunchURL {
            Button("直达") {
                openURL(url)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
        } else if let code = deal.primaryCodeValue, !code.isEmpty {
            Button("复制码") {
                UIPasteboard.general.string = code
                store.showToast("已复制：\(code)")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
    }
}

private struct ActiveCampaignsTab: View {
    @Bindable var store: IOSDealStore
    @Binding var selectedDealID: UUID?

    var body: some View {
        let items = store.activeCampaignSummaries
        NavigationStack {
            List {
                if store.totalRecordedEarningsCNY > 0 && store.campaignsSearchQuery.isEmpty {
                    Section {
                        LabeledContent("历史累计实得收益") {
                            Text(String(format: "¥%.0f", store.totalRecordedEarningsCNY))
                                .font(.headline)
                                .foregroundStyle(.green)
                                .monospacedDigit()
                        }
                    }
                }

                if items.isEmpty {
                    ContentUnavailableView(
                        store.campaignsSearchQuery.isEmpty ? "暂无进行中活动" : "无匹配活动",
                        systemImage: store.campaignsSearchQuery.isEmpty ? "flag.2.crossed" : "magnifyingglass",
                        description: Text(store.campaignsSearchQuery.isEmpty ? "在银行 App 截屏并点「分享 → 存入 DealRadar」即可自动更新进度。" : "请尝试更换关键词。")
                    )
                } else {
                    ForEach(items) { deal in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(deal.issuerName)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Text(deal.lifecycle.displayName)
                                    .font(.caption2.weight(.medium))
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 2)
                                    .background(Color.accentColor.opacity(0.14), in: Capsule())
                            }
                            Text(deal.title)
                                .font(.body.weight(.medium))
                            if (deal.progressUnit ?? .checklist) != .checklist && deal.effectiveTarget > 0 {
                                ProgressView(value: deal.progressFraction)
                                Text(deal.progressSummaryText)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                            }
                        }
                        .padding(.vertical, 4)
                        .contentShape(Rectangle())
                        .onTapGesture { selectedDealID = deal.id }
                        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                            Button("完成") {
                                store.markAsUsed(deal.id)
                            }
                            .tint(.green)
                        }
                        .swipeActions(edge: .leading, allowsFullSwipe: false) {
                            Button("忽略") {
                                store.markAsIgnored(deal.id)
                            }
                            .tint(.orange)
                            Button("删除", role: .destructive) {
                                store.deleteDeal(deal.id)
                            }
                        }
                    }
                }
            }
            .navigationTitle("进行中活动")
            .searchable(text: $store.campaignsSearchQuery, prompt: "搜索活动或机构")
            .refreshable {
                await store.onAppActive()
            }
        }
    }
}

private struct SyncAndImportTab: View {
    @Bindable var store: IOSDealStore
    @Binding var selectedDealID: UUID?
    @State private var selectedPhotoItem: PhotosPickerItem?

    var body: some View {
        NavigationStack {
            Form {
                Section("快捷录入") {
                    Button {
                        Task { await store.importFromClipboard() }
                    } label: {
                        Label("粘贴剪贴板文本 / 截图识别", systemImage: "doc.on.clipboard")
                    }

                    PhotosPicker(selection: $selectedPhotoItem, matching: .images) {
                        Label("从相册选取优惠海报识别", systemImage: "photo.on.rectangle")
                    }
                }

                Section("iCloud 私有同步与算力") {
                    Toggle("卸载 AI 识别给 Mac 后台代算", isOn: $store.offloadAnalysisToMac)
                    LabeledContent("同步状态", value: syncStatusLabel)
                    LabeledContent("等待 Mac 后台识别", value: "\(store.pendingMacOffloadCount) 条")
                    LabeledContent("已归档优惠总数", value: "\(store.totalDealsCount)")
                    Button("立即与 Mac 同步") {
                        Task { await store.onAppActive() }
                    }
                }

                if !store.archivedSummaries.isEmpty {
                    Section("已完成 / 已归档（\(store.archivedSummaries.count)）") {
                        NavigationLink {
                            ArchivedDealsView(store: store, selectedDealID: $selectedDealID)
                        } label: {
                            Label("查看历史归档优惠", systemImage: "archivebox")
                        }
                    }
                }
            }
            .navigationTitle("同步与录入")
            .onChange(of: selectedPhotoItem) { _, newItem in
                guard let newItem else { return }
                Task {
                    defer { selectedPhotoItem = nil }
                    if let data = try? await newItem.loadTransferable(type: Data.self) {
                        await store.importFromPhotoData(data)
                    }
                }
            }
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

private struct ArchivedDealsView: View {
    @Bindable var store: IOSDealStore
    @Binding var selectedDealID: UUID?

    var body: some View {
        List(store.archivedSummaries) { deal in
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(deal.issuerName) · \(deal.isEffectivelyExpired() ? "已过期" : deal.lifecycle.displayName)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(deal.title)
                        .font(.body)
                }
                Spacer()
            }
            .contentShape(Rectangle())
            .onTapGesture { selectedDealID = deal.id }
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                Button("恢复") {
                    store.restoreAsUnused(deal.id)
                }
                .tint(.blue)
                Button("删除", role: .destructive) {
                    store.deleteDeal(deal.id)
                }
            }
        }
        .navigationTitle("已归档优惠")
    }
}
