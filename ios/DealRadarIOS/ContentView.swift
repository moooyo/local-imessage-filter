import DealRadarCore
import DealRadarSync
import PhotosUI
import SwiftUI
import UIKit

enum IOSMainTab: Hashable {
    case rewards
    case campaigns
    case mileage
    case sync
}

private enum ActiveRootSheet: Identifiable, Equatable {
    case deal(UUID)
    case mileage(UUID)

    var id: String {
        switch self {
        case .deal(let id): "deal-\(id.uuidString)"
        case .mileage(let id): "mileage-\(id.uuidString)"
        }
    }
}

struct IOSFloatingToast: View {
    let message: String?

    var body: some View {
        Group {
            if let message {
                Text(message)
                    .font(.footnote.weight(.medium))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .glassEffect(.regular, in: Capsule())
                    .accessibilityAddTraits(.isStaticText)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 12)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .allowsHitTesting(false)
        .animation(.snappy, value: message)
    }
}

extension View {
    func iosFloatingToast(_ message: String?) -> some View {
        safeAreaInset(edge: .bottom, spacing: 0) {
            Color.clear
                .frame(maxWidth: .infinity, maxHeight: 0)
                .overlay(alignment: .bottom) {
                    IOSFloatingToast(message: message)
                }
                .allowsHitTesting(false)
        }
    }
}

struct ContentView: View {
    @Bindable var store: IOSDealStore
    @State private var selectedTab: IOSMainTab = .rewards
    @State private var selectedDealID: UUID?
    @State private var selectedMileageAccountID: UUID?
    @State private var deepLinkTask: Task<Void, Never>?

    private var rootToastMessage: String? {
        (selectedDealID == nil && selectedMileageAccountID == nil) ? store.toastMessage : nil
    }

    private var activeSheetBinding: Binding<ActiveRootSheet?> {
        Binding(
            get: {
                if let dealID = selectedDealID {
                    return .deal(dealID)
                }
                if let accountID = selectedMileageAccountID {
                    return .mileage(accountID)
                }
                return nil
            },
            set: { newValue in
                switch newValue {
                case .deal(let id):
                    selectedMileageAccountID = nil
                    selectedDealID = id
                case .mileage(let id):
                    selectedDealID = nil
                    selectedMileageAccountID = id
                case nil:
                    selectedDealID = nil
                    selectedMileageAccountID = nil
                }
            }
        )
    }

    var body: some View {
        TabView(selection: $selectedTab) {
            Tab("待用", systemImage: "gift", value: IOSMainTab.rewards) {
                PendingRewardsTab(store: store, selectedDealID: $selectedDealID)
                    .iosFloatingToast(rootToastMessage)
            }
            .badge(store.bucketCounts.pendingRewards)

            Tab("活动", systemImage: "flag.2.crossed", value: IOSMainTab.campaigns) {
                ActiveCampaignsTab(store: store, selectedDealID: $selectedDealID)
                    .iosFloatingToast(rootToastMessage)
            }
            .badge(store.bucketCounts.activeCampaigns)

            Tab("里程", systemImage: "airplane.circle", value: IOSMainTab.mileage) {
                IOSMileageTab(store: store, selectedAccountID: $selectedMileageAccountID)
                    .iosFloatingToast(rootToastMessage)
            }
            .badge(store.mileageExpiringSoonAccountCount)

            Tab("同步", systemImage: "icloud", value: IOSMainTab.sync) {
                SyncAndImportTab(store: store, selectedDealID: $selectedDealID)
                    .iosFloatingToast(rootToastMessage)
            }
        }
        .tabBarMinimizeBehavior(.onScrollDown)
        .sheet(item: activeSheetBinding) { sheet in
            switch sheet {
            case .deal(let dealID):
                DealDetailSheet(store: store, dealID: dealID)
                    .id(dealID)
            case .mileage(let accountID):
                IOSMileageDetailSheet(
                    store: store,
                    accountID: accountID,
                    onInspectDeal: { dealID in
                        selectedMileageAccountID = nil
                        selectedDealID = dealID
                    }
                )
                .id(accountID)
            }
        }
        .onChange(of: selectedDealID) { _, newID in
            if newID != nil {
                selectedMileageAccountID = nil
            }
            store.beginInspectingDeal(id: newID)
        }
        .onChange(of: selectedMileageAccountID) { _, newID in
            if newID != nil {
                selectedDealID = nil
            }
        }
        .onOpenURL { url in
            handleDeepLink(url)
        }
        .onChange(of: store.pendingDeepLinkURL) { _, url in
            guard let url else { return }
            store.pendingDeepLinkURL = nil
            handleDeepLink(url)
        }
        .task {
            if let url = store.pendingDeepLinkURL {
                store.pendingDeepLinkURL = nil
                handleDeepLink(url)
            }
        }
    }

    private func handleDeepLink(_ url: URL) {
        guard url.scheme?.lowercased() == "dealradar" else { return }
        deepLinkTask?.cancel()
        deepLinkTask = nil

        let host = url.host?.lowercased() ?? ""
        let firstPathSegment = url.pathComponents.dropFirst().first ?? ""

        switch host {
        case "rewards":
            selectedDealID = nil
            selectedMileageAccountID = nil
            selectedTab = .rewards

        case "campaigns":
            selectedDealID = nil
            selectedMileageAccountID = nil
            selectedTab = .campaigns

        case "mileage":
            selectedDealID = nil
            selectedTab = .mileage
            if let uuid = UUID(uuidString: firstPathSegment) {
                deepLinkTask = Task {
                    if let account = await store.repository.loadMileageAccount(id: uuid), !account.isDeleted {
                        guard !Task.isCancelled else { return }
                        selectedMileageAccountID = uuid
                    } else {
                        guard !Task.isCancelled else { return }
                        selectedMileageAccountID = nil
                        store.showToast("该航司账户已不存在或已移除")
                    }
                }
            } else {
                selectedMileageAccountID = nil
            }

        case "deal":
            if let uuid = UUID(uuidString: firstPathSegment) {
                selectedMileageAccountID = nil
                deepLinkTask = Task {
                    if let deal = await store.repository.loadDeal(id: uuid), !deal.isDeleted {
                        guard !Task.isCancelled else { return }
                        selectedTab = deal.offerKind == .campaign ? .campaigns : .rewards
                        selectedDealID = uuid
                    } else {
                        guard !Task.isCancelled else { return }
                        selectedDealID = nil
                        store.showToast("该优惠已不存在或已被删除")
                    }
                }
            }

        default:
            break
        }
    }
}

private func iosChannelColor(_ channel: SourceChannelKind) -> Color {
    switch channel {
    case .messages: .blue
    case .wechatGroup: .green
    case .wechatSubscription: .teal
    case .manualPaste, .manualImage, .snippetRescan: .secondary
    }
}

private struct IOSDealMetaFooter: View {
    let deal: DealSummaryRow

    var body: some View {
        let channel = deal.sourceChannelKind
        HStack(spacing: 5) {
            Image(systemName: channel.symbolName)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(iosChannelColor(channel))
            Text(deal.displaySenderLabel)
                .lineLimit(1)
            if deal.associatedSourceCount > 0 {
                Text("+\(deal.associatedSourceCount)")
                    .font(.caption2.weight(.medium))
                    .padding(.horizontal, 4)
                    .padding(.vertical, 0.5)
                    .background(Color.secondary.opacity(0.14), in: Capsule())
                    .monospacedDigit()
            }
            if deal.isRegionalScope {
                HStack(spacing: 2) {
                    Image(systemName: "mappin.and.ellipse")
                        .font(.system(size: 9, weight: .semibold))
                    Text(deal.regionScope)
                }
                .foregroundStyle(.indigo)
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .background(Color.indigo.opacity(0.12), in: Capsule())
            }
        }
        .font(.caption2)
        .foregroundStyle(.secondary)
    }
}

private struct IOSFilterToolbarMenu: View {
    @Bindable var store: IOSDealStore

    private var hasActiveFilter: Bool {
        store.regionFilter.isActive || store.sourceFilter != nil
    }

    private var filterSummary: String {
        var parts: [String] = []
        if store.regionFilter.isActive {
            parts.append("地区：\(store.regionFilter.displayLabel)")
        }
        if let source = store.sourceFilter {
            parts.append("来源：\(source.displayName)")
        }
        return parts.isEmpty ? "无筛选" : parts.joined(separator: "，")
    }

    var body: some View {
        Menu {
            Menu("地区：\(store.regionFilter.displayLabel)") {
                Button {
                    store.regionFilter = .all
                } label: {
                    if store.regionFilter == .all {
                        Label("全部地区", systemImage: "checkmark")
                    } else {
                        Text("全部地区")
                    }
                }
                Button {
                    store.regionFilter = .nationalOnly
                } label: {
                    if store.regionFilter == .nationalOnly {
                        Label("仅全国通用", systemImage: "checkmark")
                    } else {
                        Text("仅全国通用")
                    }
                }
                if let activeName = store.regionFilter.selectedRegionName {
                    Divider()
                    Toggle("同时包含全国通用", isOn: Binding(
                        get: { store.regionFilter.includesNational },
                        set: { store.regionFilter = .region(name: activeName, includeNational: $0) }
                    ))
                }
                if !store.availableRegionCounts.isEmpty {
                    Divider()
                    ForEach(store.availableRegionCounts) { item in
                        let isSelected = store.regionFilter.selectedRegionName == item.regionScope
                        let includeNat = store.regionFilter.includesNational
                        Button {
                            store.regionFilter = .region(name: item.regionScope, includeNational: includeNat)
                        } label: {
                            let label = "\(item.regionScope)（\(item.activeCount)）"
                            if isSelected {
                                Label(label, systemImage: "checkmark")
                            } else {
                                Text(label)
                            }
                        }
                    }
                }
            }

            Menu("来源：\(store.sourceFilter?.displayName ?? "全部来源")") {
                Button {
                    store.sourceFilter = nil
                } label: {
                    if store.sourceFilter == nil {
                        Label("全部来源", systemImage: "checkmark")
                    } else {
                        Text("全部来源")
                    }
                }
                Divider()
                ForEach(DealSourceFilter.allCases) { filter in
                    Button {
                        store.sourceFilter = filter
                    } label: {
                        if store.sourceFilter == filter {
                            Label(filter.displayName, systemImage: "checkmark")
                        } else {
                            Text(filter.displayName)
                        }
                    }
                }
            }

            Menu("排序：\(store.sortOrder.displayName)") {
                ForEach(DealSortOrder.allCases) { order in
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        store.sortOrder = order
                    } label: {
                        if store.sortOrder == order {
                            Label(order.displayName, systemImage: "checkmark")
                        } else {
                            Text(order.displayName)
                        }
                    }
                }
            }

            if hasActiveFilter {
                Divider()
                Button("清除筛选", role: .destructive) {
                    store.regionFilter = .all
                    store.sourceFilter = nil
                }
            }
        } label: {
            Image(systemName: hasActiveFilter ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
        }
        .accessibilityLabel("筛选地区和来源")
        .accessibilityValue(filterSummary)
    }
}

private struct IOSActiveFilterStrip: View {
    @Bindable var store: IOSDealStore

    private var hasActiveFilter: Bool {
        store.regionFilter.isActive || store.sourceFilter != nil
    }

    var body: some View {
        if hasActiveFilter {
            Section {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        if store.regionFilter.isActive {
                            Button {
                                store.regionFilter = .all
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: "mappin.and.ellipse")
                                        .font(.caption2.weight(.semibold))
                                    Text(store.regionFilter.displayLabel)
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.indigo)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(Color.indigo.opacity(0.12), in: Capsule())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("移除地区筛选：\(store.regionFilter.displayLabel)")
                        }

                        if let source = store.sourceFilter {
                            Button {
                                store.sourceFilter = nil
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: source.symbolName)
                                        .font(.caption2.weight(.semibold))
                                    Text(source.displayName)
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                .font(.caption.weight(.medium))
                                .foregroundStyle(Color.accentColor)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(Color.accentColor.opacity(0.12), in: Capsule())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("移除来源筛选：\(source.displayName)")
                        }

                        Button("清除筛选") {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            store.regionFilter = .all
                            store.sourceFilter = nil
                        }
                        .font(.caption.weight(.medium))
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.capsule)
                        .controlSize(.mini)
                    }
                    .padding(.vertical, 2)
                }
                .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
                .listRowBackground(Color.clear)
            }
        }
    }
}

private struct IOSQuickImportToolbarButton: View {
    @Bindable var store: IOSDealStore
    @State private var showPhotoPicker = false
    @State private var selectedPhotoItem: PhotosPickerItem?

    var body: some View {
        Menu {
            Button {
                Task { await store.importFromClipboard() }
            } label: {
                Label("粘贴剪贴板", systemImage: "doc.on.clipboard")
            }

            Button {
                showPhotoPicker = true
            } label: {
                Label("从相册选取", systemImage: "photo.on.rectangle")
            }
        } label: {
            if store.isImporting {
                ProgressView()
            } else {
                Image(systemName: "plus")
            }
        }
        .disabled(store.isImporting)
        .accessibilityLabel("快速录入")
        .photosPicker(isPresented: $showPhotoPicker, selection: $selectedPhotoItem, matching: .images)
        .onChange(of: selectedPhotoItem) { _, newItem in
            guard let newItem else { return }
            Task {
                defer { selectedPhotoItem = nil }
                if let data = try? await newItem.loadTransferable(type: Data.self) {
                    await store.importFromPhotoData(data)
                } else {
                    store.showToast("无法读取所选图片，请检查网络或重试")
                }
            }
        }
    }
}

private struct IOSExpiryBadge: View {
    private static let monthDayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "M月d日"
        return formatter
    }()

    let urgency: ExpiryUrgency
    let rawTimeText: String

    var body: some View {
        if let info = badgePresentation {
            Text(info.label)
                .font(.caption2.weight(.semibold))
                .monospacedDigit()
                .lineLimit(1)
                .foregroundStyle(info.foreground)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(info.background, in: Capsule())
                .frame(maxWidth: 110)
                .layoutPriority(1)
        }
    }

    private var badgePresentation: (label: String, foreground: Color, background: Color)? {
        switch urgency {
        case .expired:
            return ("已过期", .secondary, Color.secondary.opacity(0.14))
        case .today:
            return ("今日到期", .red, Color.red.opacity(0.14))
        case .soon(let days):
            return ("\(days)天后到期", .orange, Color.orange.opacity(0.15))
        case .upcoming(let date):
            return (Self.monthDayFormatter.string(from: date), .secondary, Color.secondary.opacity(0.12))
        case .unknown:
            guard !rawTimeText.isEmpty else { return nil }
            return (rawTimeText, .secondary, Color.secondary.opacity(0.10))
        }
    }
}

private struct PendingRewardsTab: View {
    @Bindable var store: IOSDealStore
    @Binding var selectedDealID: UUID?
    @Environment(\.openURL) private var openURL
    @State private var pendingDeleteDeal: DealSummaryRow?

    private var hasActiveFilter: Bool {
        store.regionFilter.isActive || store.sourceFilter != nil
    }

    var body: some View {
        let items = store.pendingRewardSummaries
        let hasSearch = !store.rewardsSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        NavigationStack {
            List {
                IOSActiveFilterStrip(store: store)

                ForEach(items) { deal in
                    HStack(spacing: 12) {
                        Button {
                            selectedDealID = deal.id
                        } label: {
                            VStack(alignment: .leading, spacing: 5) {
                                HStack(spacing: 6) {
                                    if !deal.isRead {
                                        Circle()
                                            .fill(Color.accentColor)
                                            .frame(width: 6, height: 6)
                                    }
                                    IssuerBrandBadge(issuerName: deal.issuerName, domain: deal.domain, size: 20)
                                    Text(deal.issuerName)
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                    Spacer(minLength: 4)
                                    IOSExpiryBadge(urgency: deal.expiryUrgency(), rawTimeText: deal.rawTimeText)
                                }
                                Text(deal.title)
                                    .font(.body.weight(.semibold))
                                    .foregroundStyle(.primary)
                                    .multilineTextAlignment(.leading)
                                    .lineLimit(2)
                                if !deal.benefitSummary.isEmpty {
                                    Text(deal.benefitSummary)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                IOSDealMetaFooter(deal: deal)
                            }
                            .padding(.vertical, 2)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        quickActionButton(for: deal)
                    }
                    .contextMenu {
                        if let url = deal.primaryLaunchURL {
                            Button("打开链接", systemImage: "safari") {
                                openURL(url)
                            }
                        }
                        if let code = deal.primaryCodeValue, !code.isEmpty {
                            Button("复制券码", systemImage: "doc.on.doc") {
                                UIPasteboard.general.string = code
                                UINotificationFeedbackGenerator().notificationOccurred(.success)
                                store.showToast("已复制：\(code)")
                            }
                        }
                        Button("查看详情", systemImage: "doc.text.magnifyingglass") {
                            selectedDealID = deal.id
                        }
                        Divider()
                        Button("标为已使用", systemImage: "checkmark.circle.fill") {
                            UINotificationFeedbackGenerator().notificationOccurred(.success)
                            store.markAsUsed(deal.id, offerKind: .reward)
                        }
                        Button("忽略", systemImage: "eye.slash") {
                            store.markAsIgnored(deal.id, offerKind: .reward)
                        }
                        Divider()
                        Button("删除", systemImage: "trash", role: .destructive) {
                            pendingDeleteDeal = deal
                        }
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                        Button("已使用") {
                            UINotificationFeedbackGenerator().notificationOccurred(.success)
                            store.markAsUsed(deal.id, offerKind: .reward)
                        }
                        .tint(.green)
                    }
                    .swipeActions(edge: .leading, allowsFullSwipe: false) {
                        Button("忽略") {
                            store.markAsIgnored(deal.id, offerKind: .reward)
                        }
                        .tint(.orange)
                        Button("删除", role: .destructive) {
                            pendingDeleteDeal = deal
                        }
                    }
                }
            }
            .overlay {
                if items.isEmpty {
                    if hasActiveFilter || hasSearch {
                        ContentUnavailableView {
                            Label(
                                "无匹配结果",
                                systemImage: hasSearch ? "magnifyingglass" : "line.3.horizontal.decrease.circle"
                            )
                        } description: {
                            Text(
                                hasActiveFilter
                                    ? "当前筛选条件下没有匹配的待领奖励，可清除筛选或更换关键词。"
                                    : "请尝试更换关键词。"
                            )
                        } actions: {
                            if hasActiveFilter {
                                Button("清除筛选") {
                                    store.regionFilter = .all
                                    store.sourceFilter = nil
                                }
                                .buttonStyle(.glassProminent)
                            }
                        }
                    } else {
                        ContentUnavailableView(
                            "暂无待领奖励",
                            systemImage: "gift",
                            description: Text("Mac 扫描到新券码或点右上角「+」粘贴/导入海报即可自动同步到这里。")
                        )
                    }
                }
            }
            .navigationTitle("待领奖励")
            .searchable(text: $store.rewardsSearchQuery, prompt: "搜索机构、券码或标题")
            .toolbar {
                ToolbarItemGroup(placement: .primaryAction) {
                    IOSFilterToolbarMenu(store: store)
                    IOSQuickImportToolbarButton(store: store)
                }
            }
            .refreshable {
                await store.onAppActive()
            }
            .confirmationDialog(
                "确认删除？",
                isPresented: Binding(
                    get: { pendingDeleteDeal != nil },
                    set: { if !$0 { pendingDeleteDeal = nil } }
                ),
                titleVisibility: .visible,
                presenting: pendingDeleteDeal
            ) { deal in
                Button("删除", role: .destructive) {
                    store.deleteDeal(deal.id)
                    pendingDeleteDeal = nil
                }
                Button("取消", role: .cancel) {
                    pendingDeleteDeal = nil
                }
            } message: { deal in
                Text("删除「\(deal.title)」后将从所有设备同步移除。")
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
            .buttonBorderShape(.capsule)
            .controlSize(.small)
        } else if let code = deal.primaryCodeValue, !code.isEmpty {
            Button("复制码") {
                UIPasteboard.general.string = code
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                store.showToast("已复制：\(code)")
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
            .controlSize(.small)
        }
    }
}

private struct ActiveCampaignsTab: View {
    @Bindable var store: IOSDealStore
    @Binding var selectedDealID: UUID?
    @Environment(\.openURL) private var openURL
    @State private var pendingDeleteDeal: DealSummaryRow?

    private var hasActiveFilter: Bool {
        store.regionFilter.isActive || store.sourceFilter != nil
    }

    var body: some View {
        let items = store.activeCampaignSummaries
        let hasSearch = !store.campaignsSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        NavigationStack {
            List {
                IOSActiveFilterStrip(store: store)

                if !items.isEmpty && store.totalRecordedEarningsCNY > 0 && !hasSearch && !hasActiveFilter {
                    Section {
                        LabeledContent("历史累计实得收益") {
                            Text(IOSFormatters.formatCNY(store.totalRecordedEarningsCNY))
                                .font(.headline)
                                .foregroundStyle(.green)
                                .monospacedDigit()
                        }
                    }
                }

                ForEach(items) { deal in
                    Button {
                        selectedDealID = deal.id
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            ViewThatFits(in: .horizontal) {
                                HStack(spacing: 6) {
                                    if !deal.isRead {
                                        Circle()
                                            .fill(Color.accentColor)
                                            .frame(width: 6, height: 6)
                                    }
                                    IssuerBrandBadge(issuerName: deal.issuerName, domain: deal.domain, size: 20)
                                    Text(deal.issuerName)
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .fixedSize(horizontal: true, vertical: false)
                                    Spacer(minLength: 4)
                                    IOSExpiryBadge(urgency: deal.expiryUrgency(), rawTimeText: deal.rawTimeText)
                                    stagePill(for: deal)
                                }

                                VStack(alignment: .leading, spacing: 4) {
                                    HStack(spacing: 6) {
                                        if !deal.isRead {
                                            Circle()
                                                .fill(Color.accentColor)
                                                .frame(width: 6, height: 6)
                                        }
                                        IssuerBrandBadge(issuerName: deal.issuerName, domain: deal.domain, size: 20)
                                        Text(deal.issuerName)
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                        Spacer(minLength: 4)
                                    }
                                    HStack(spacing: 6) {
                                        IOSExpiryBadge(urgency: deal.expiryUrgency(), rawTimeText: deal.rawTimeText)
                                        stagePill(for: deal)
                                    }
                                }
                            }
                            Text(deal.title)
                                .font(.body.weight(.semibold))
                                .foregroundStyle(.primary)
                                .multilineTextAlignment(.leading)
                                .lineLimit(2)
                            if (deal.progressUnit ?? .checklist) != .checklist && deal.effectiveTarget > 0 {
                                ProgressView(value: deal.progressFraction)
                                Text(deal.progressSummaryText)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                            } else if !deal.benefitSummary.isEmpty {
                                Text(deal.benefitSummary)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            IOSDealMetaFooter(deal: deal)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 4)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        if deal.domain == .airline && deal.progressUnit == .count && deal.effectiveTarget > 0 {
                            Button("+1 航段", systemImage: "airplane.departure") {
                                UINotificationFeedbackGenerator().notificationOccurred(.success)
                                store.addCampaignProgressDelta(deal.id, delta: 1, note: "实飞 +1 航段")
                            }
                        }
                        if let url = deal.primaryLaunchURL {
                            Button("打开链接", systemImage: "safari") {
                                openURL(url)
                            }
                        }
                        if let code = deal.primaryCodeValue, !code.isEmpty {
                            Button("复制券码", systemImage: "doc.on.doc") {
                                UIPasteboard.general.string = code
                                UINotificationFeedbackGenerator().notificationOccurred(.success)
                                store.showToast("已复制：\(code)")
                            }
                        }
                        Button("查看详情", systemImage: "doc.text.magnifyingglass") {
                            selectedDealID = deal.id
                        }
                        Divider()
                        Button("标为已完成", systemImage: "checkmark.circle.fill") {
                            UINotificationFeedbackGenerator().notificationOccurred(.success)
                            store.markAsUsed(deal.id, offerKind: .campaign)
                        }
                        Button("忽略", systemImage: "eye.slash") {
                            store.markAsIgnored(deal.id, offerKind: .campaign)
                        }
                        Divider()
                        Button("删除", systemImage: "trash", role: .destructive) {
                            pendingDeleteDeal = deal
                        }
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                        Button("完成") {
                            UINotificationFeedbackGenerator().notificationOccurred(.success)
                            store.markAsUsed(deal.id, offerKind: .campaign)
                        }
                        .tint(.green)
                    }
                    .swipeActions(edge: .leading, allowsFullSwipe: false) {
                        Button("忽略") {
                            store.markAsIgnored(deal.id, offerKind: .campaign)
                        }
                        .tint(.orange)
                        Button("删除", role: .destructive) {
                            pendingDeleteDeal = deal
                        }
                    }
                }
            }
            .overlay {
                if items.isEmpty {
                    if hasActiveFilter || hasSearch {
                        ContentUnavailableView {
                            Label(
                                "无匹配结果",
                                systemImage: hasSearch ? "magnifyingglass" : "line.3.horizontal.decrease.circle"
                            )
                        } description: {
                            Text(
                                hasActiveFilter
                                    ? "当前筛选条件下没有匹配的进行中活动，可清除筛选或更换关键词。"
                                    : "请尝试更换关键词。"
                            )
                        } actions: {
                            if hasActiveFilter {
                                Button("清除筛选") {
                                    store.regionFilter = .all
                                    store.sourceFilter = nil
                                }
                                .buttonStyle(.glassProminent)
                            }
                        }
                    } else {
                        let earningsNote = store.totalRecordedEarningsCNY > 0
                            ? "\n历史累计实得收益 \(IOSFormatters.formatCNY(store.totalRecordedEarningsCNY))"
                            : ""
                        ContentUnavailableView(
                            "暂无进行中活动",
                            systemImage: "flag.2.crossed",
                            description: Text(
                                "点击右上角「+」粘贴剪贴板或从相册导入活动海报。\(earningsNote)"
                            )
                        )
                    }
                }
            }
            .navigationTitle("进行中活动")
            .searchable(text: $store.campaignsSearchQuery, prompt: "搜索活动或机构")
            .toolbar {
                ToolbarItemGroup(placement: .primaryAction) {
                    IOSFilterToolbarMenu(store: store)
                    IOSQuickImportToolbarButton(store: store)
                }
            }
            .refreshable {
                await store.onAppActive()
            }
            .confirmationDialog(
                "确认删除？",
                isPresented: Binding(
                    get: { pendingDeleteDeal != nil },
                    set: { if !$0 { pendingDeleteDeal = nil } }
                ),
                titleVisibility: .visible,
                presenting: pendingDeleteDeal
            ) { deal in
                Button("删除", role: .destructive) {
                    store.deleteDeal(deal.id)
                    pendingDeleteDeal = nil
                }
                Button("取消", role: .cancel) {
                    pendingDeleteDeal = nil
                }
            } message: { deal in
                Text("删除「\(deal.title)」后将从所有设备同步移除。")
            }
        }
    }

    @ViewBuilder
    private func stagePill(for deal: DealSummaryRow) -> some View {
        let stage = deal.campaignLifecycle ?? .inProgress
        let rec = deal.recurrence ?? .oneTime
        let color = stageColor(stage)
        let label = rec == .oneTime ? stage.displayName : "\(rec.displayName) · \(stage.displayName)"
        Text(label)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(color.opacity(0.14), in: Capsule())
            .fixedSize()
    }

    private func stageColor(_ stage: CampaignLifecycle) -> Color {
        switch stage {
        case .pendingEnrollment: .orange
        case .inProgress: .accentColor
        case .awaitingPayout: .purple
        case .completed: .green
        case .ignored: .secondary
        }
    }
}

private struct SyncAndImportTab: View {
    @Bindable var store: IOSDealStore
    @Binding var selectedDealID: UUID?
    @State private var selectedPhotoItem: PhotosPickerItem?
    @State private var webDAVURLInput: String = ""
    @State private var webDAVUserInput: String = ""
    @State private var webDAVPasswordInput: String = ""
    @State private var webDAVPassphraseInput: String = ""
    @State private var isTestingWebDAV: Bool = false
    @State private var webDAVTestMessage: String?
    @State private var webDAVTestSucceeded: Bool = false

    private var isSyncing: Bool {
        if case .syncing = store.syncStatus { return true }
        return false
    }

    private var syncStatusDotColor: Color {
        switch store.syncStatus {
        case .succeeded: .green
        case .syncing: .blue
        case .failed, .unavailable: .orange
        case .idle: .secondary
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("快捷录入") {
                    Button {
                        Task { await store.importFromClipboard() }
                    } label: {
                        HStack {
                            Label(
                                store.isImporting ? "正在识别…" : "粘贴剪贴板文本 / 截图识别",
                                systemImage: "doc.on.clipboard"
                            )
                            if store.isImporting {
                                Spacer()
                                ProgressView()
                            }
                        }
                    }
                    .disabled(store.isImporting)

                    let importing = store.isImporting
                    PhotosPicker(selection: $selectedPhotoItem, matching: .images) {
                        HStack {
                            Label(
                                importing ? "正在识别…" : "从相册选取优惠海报识别",
                                systemImage: "photo.on.rectangle"
                            )
                            if importing {
                                Spacer()
                                ProgressView()
                            }
                        }
                    }
                    .disabled(importing)
                }

                Section {
                    Toggle("启用 NAS WebDAV 增量同步", isOn: Binding(
                        get: { store.webDAVSyncEnabled },
                        set: { enabled in
                            store.saveWebDAVConfig(
                                enabled: enabled,
                                baseURL: webDAVURLInput,
                                username: webDAVUserInput,
                                password: webDAVPasswordInput,
                                passphrase: webDAVPassphraseInput
                            )
                        }
                    ))

                    LabeledContent("目录地址") {
                        TextField("https://nas:5006/RewardsFilterSync", text: $webDAVURLInput)
                            .multilineTextAlignment(.trailing)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.URL)
                    }
                    LabeledContent("用户名") {
                        TextField("NAS 账号", text: $webDAVUserInput)
                            .multilineTextAlignment(.trailing)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                    LabeledContent("密码") {
                        SecureField("存储于钥匙串", text: $webDAVPasswordInput)
                            .multilineTextAlignment(.trailing)
                    }
                    LabeledContent("加密口令") {
                        SecureField("推荐 · 与 Mac 相同口令", text: $webDAVPassphraseInput)
                            .multilineTextAlignment(.trailing)
                    }

                    Button {
                        saveAndTestWebDAV()
                    } label: {
                        HStack {
                            Label(isTestingWebDAV ? "正在测试连接…" : "保存并测试 WebDAV 连接", systemImage: "checkmark.shield")
                            if isTestingWebDAV {
                                Spacer()
                                ProgressView()
                            }
                        }
                    }
                    .disabled(isTestingWebDAV || webDAVURLInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                    if let msg = webDAVTestMessage {
                        Label(msg, systemImage: webDAVTestSucceeded ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(webDAVTestSucceeded ? .green : .orange)
                    }

                    LabeledContent("同步状态") {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(syncStatusDotColor)
                                .frame(width: 7, height: 7)
                            Text(syncStatusLabel)
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                    }
                    LabeledContent("待同步本地变更") {
                        Text(store.syncHealth.totalDirtyCount == 0 ? "全部已同步" : "\(store.syncHealth.totalDirtyCount) 条")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    LabeledContent("已收录优惠总数") {
                        Text("\(store.totalDealsCount)")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    LabeledContent("本地附件缓存") {
                        Text("\(store.syncHealth.attachmentCount) 张 · \(ByteCountFormatter.string(fromByteCount: store.syncHealth.attachmentBytes, countStyle: .file))")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    Button {
                        store.saveWebDAVConfig(
                            enabled: store.webDAVSyncEnabled,
                            baseURL: webDAVURLInput,
                            username: webDAVUserInput,
                            password: webDAVPasswordInput,
                            passphrase: webDAVPassphraseInput
                        )
                        Task { await store.triggerWebDAVSyncNow() }
                    } label: {
                        HStack {
                            Text(isSyncing ? "正在与 NAS 同步…" : "立即同步")
                            if isSyncing {
                                Spacer()
                                ProgressView()
                            }
                        }
                    }
                    .disabled(isSyncing || !store.webDAVSyncEnabled)

                    Button("清理孤立附件缓存") {
                        store.runAttachmentGarbageCollection()
                    }
                } header: {
                    Text("NAS WebDAV 加密同步")
                } footer: {
                    Text("与 Mac 填入相同的 WebDAV 目录与加密口令即可双向增量同步，NAS 硬盘仅保存 AES-256-GCM 密文。")
                }

                Section {
                    Toggle("自动刷新里程", isOn: $store.mileageAutoRefreshEnabled)
                    if store.mileageAutoRefreshEnabled {
                        Picker("刷新间隔", selection: $store.mileageAutoRefreshIntervalHours) {
                            ForEach(IOSDealStore.mileageAutoRefreshIntervalOptions, id: \.self) { hours in
                                Text("每 \(hours) 小时").tag(hours)
                            }
                        }
                    }
                } header: {
                    Text("里程自动刷新")
                } footer: {
                    Text("开启后，回到前台时会自动对已保存直连 Token 且超过间隔的航司账户进行静默刷新。")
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
            .onAppear {
                webDAVURLInput = store.webDAVBaseURL
                webDAVUserInput = store.webDAVUsername
                webDAVPasswordInput = KeychainService.loadWebDAVPassword()
                webDAVPassphraseInput = KeychainService.loadWebDAVPassphrase()
            }
            .refreshable {
                await store.onAppActive()
            }
            .onChange(of: selectedPhotoItem) { _, newItem in
                guard let newItem else { return }
                Task {
                    defer { selectedPhotoItem = nil }
                    if let data = try? await newItem.loadTransferable(type: Data.self) {
                        await store.importFromPhotoData(data)
                    } else {
                        store.showToast("无法读取所选图片，请检查网络或重试")
                    }
                }
            }
        }
    }

    private func saveAndTestWebDAV() {
        store.saveWebDAVConfig(
            enabled: store.webDAVSyncEnabled,
            baseURL: webDAVURLInput,
            username: webDAVUserInput,
            password: webDAVPasswordInput,
            passphrase: webDAVPassphraseInput
        )
        isTestingWebDAV = true
        webDAVTestMessage = nil
        let url = webDAVURLInput
        let user = webDAVUserInput
        let pwd = webDAVPasswordInput
        let pass = webDAVPassphraseInput
        Task {
            defer { isTestingWebDAV = false }
            do {
                let message = try await store.testWebDAVConnection(
                    baseURL: url,
                    username: user,
                    password: pwd,
                    passphrase: pass
                )
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                webDAVTestSucceeded = true
                webDAVTestMessage = message
            } catch {
                UINotificationFeedbackGenerator().notificationOccurred(.error)
                webDAVTestSucceeded = false
                webDAVTestMessage = error.localizedDescription
            }
        }
    }

    private var syncStatusLabel: String {
        guard store.webDAVSyncEnabled else { return "未开启" }
        switch store.syncStatus {
        case .idle: return "就绪"
        case .syncing: return "同步中…"
        case .succeeded(let date): return "已同步 · \(date.formatted(date: .omitted, time: .shortened))"
        case .unavailable(let msg): return msg
        case .failed(let msg): return "失败：\(msg)"
        }
    }
}

private struct ArchivedDealsView: View {
    @Bindable var store: IOSDealStore
    @Binding var selectedDealID: UUID?
    @State private var searchText: String = ""
    @State private var pendingDeleteDeal: DealSummaryRow?

    private var filteredItems: [DealSummaryRow] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return store.archivedSummaries }
        return store.archivedSummaries.filter { deal in
            deal.issuerName.localizedCaseInsensitiveContains(query)
                || deal.title.localizedCaseInsensitiveContains(query)
                || deal.benefitSummary.localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        List(filteredItems) { deal in
            Button {
                selectedDealID = deal.id
            } label: {
                HStack(spacing: 10) {
                    IssuerBrandBadge(issuerName: deal.issuerName, domain: deal.domain, size: 24)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text(deal.issuerName)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            Spacer(minLength: 4)
                            let statusInfo = archivedStatusBadge(for: deal)
                            Text(statusInfo.label)
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(statusInfo.color)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(statusInfo.color.opacity(0.12), in: Capsule())
                        }
                        Text(deal.title)
                            .font(.body.weight(.medium))
                            .foregroundStyle(.primary)
                            .multilineTextAlignment(.leading)
                            .lineLimit(2)
                        if !deal.benefitSummary.isEmpty {
                            Text(deal.benefitSummary)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    .padding(.vertical, 2)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .contextMenu {
                Button("查看详情", systemImage: "doc.text.magnifyingglass") {
                    selectedDealID = deal.id
                }
                Button("恢复为待处理", systemImage: "arrow.uturn.backward") {
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                    store.restoreAsUnused(deal.id, offerKind: deal.offerKind)
                }
                Divider()
                Button("删除", systemImage: "trash", role: .destructive) {
                    pendingDeleteDeal = deal
                }
            }
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                Button("恢复") {
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                    store.restoreAsUnused(deal.id, offerKind: deal.offerKind)
                }
                .tint(.blue)
                Button("删除", role: .destructive) {
                    pendingDeleteDeal = deal
                }
            }
        }
        .overlay {
            if filteredItems.isEmpty {
                ContentUnavailableView(
                    searchText.isEmpty ? "暂无历史归档" : "无匹配归档",
                    systemImage: searchText.isEmpty ? "archivebox" : "magnifyingglass",
                    description: Text(searchText.isEmpty ? "已完成、已使用或已过期的优惠会保存在这里。" : "请尝试更换关键词。")
                )
            }
        }
        .navigationTitle("已归档优惠")
        .searchable(text: $searchText, prompt: "搜索机构、标题或内容")
        .refreshable {
            await store.onAppActive()
        }
        .confirmationDialog(
            "确认删除？",
            isPresented: Binding(
                get: { pendingDeleteDeal != nil },
                set: { if !$0 { pendingDeleteDeal = nil } }
            ),
            titleVisibility: .visible,
            presenting: pendingDeleteDeal
        ) { deal in
            Button("删除", role: .destructive) {
                store.deleteDeal(deal.id)
                pendingDeleteDeal = nil
            }
            Button("取消", role: .cancel) {
                pendingDeleteDeal = nil
            }
        } message: { deal in
            Text("删除「\(deal.title)」后将从所有设备同步移除。")
        }
    }

    private func archivedStatusBadge(for deal: DealSummaryRow) -> (label: String, color: Color) {
        if deal.isDone {
            return (deal.lifecycle.displayName, .green)
        }
        if deal.isIgnored {
            return ("已忽略", .secondary)
        }
        if deal.isEffectivelyExpired() {
            return ("已过期", .orange)
        }
        return (deal.lifecycle.displayName, .secondary)
    }
}
