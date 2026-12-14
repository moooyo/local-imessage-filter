import AppKit
import DealRadarCore
import DealRadarWebIngestion
import SwiftUI
import UniformTypeIdentifiers
import WebKit

// MARK: - macOS Content Column: Airline Mileage Account List

struct MileageListView: View {
    @Bindable var store: DealStore
    @State private var showAddSheet = false
    @State private var quickWebLoginAccount: MileageAccount?
    @State private var quickImportAccount: MileageAccount?
    @State private var quickEditAccount: MileageAccount?
    @State private var pendingDeleteAccount: MileageAccount?

    var body: some View {
        VStack(spacing: 0) {
            WorkspaceBannerStack(store: store)

            if !store.mileageAccounts.isEmpty {
                summaryStrip
                Divider().opacity(0.5)
            }

            if store.mileageAccounts.isEmpty {
                ContentUnavailableView {
                    Label("开始追踪航司里程", systemImage: "airplane.circle")
                } description: {
                    Text("支持国航、东航、南航、吉祥、海航、厦航、国泰、ANA 等常用航司，直连官方 API 同步可用里程、定级航段与分批过期时间。")
                } actions: {
                    Button("一键添加三大航 + 吉祥") {
                        store.seedDomesticFourAirlines()
                    }
                    .buttonStyle(.borderedProminent)

                    Button("自定义添加航司") {
                        showAddSheet = true
                    }
                    .buttonStyle(.bordered)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(store.mileageAccounts, selection: $store.selectedMileageAccountID) { account in
                    let hasDirectAPI = store.directAPIEndpointCount(for: account.issuerName) > 0
                    MileageAccountRow(
                        account: account,
                        isRefreshing: store.refreshingMileageAccountID == account.id
                    )
                    .tag(account.id)
                    .contextMenu {
                        Button("直连 API 刷新余额", systemImage: "bolt.horizontal.circle") {
                            Task { await store.silentRefreshMileageAccount(account.id) }
                        }
                        .disabled(!hasDirectAPI || store.refreshingMileageAccountID == account.id)
                        Button(
                            hasDirectAPI ? "重新登录 / 续签 Token" : "登录提取 Token",
                            systemImage: "key.fill"
                        ) {
                            quickWebLoginAccount = account
                        }
                        Button("粘贴截图 / 文本核对", systemImage: "photo.badge.checkmark") {
                            quickImportAccount = account
                        }
                        Button("编辑账户", systemImage: "pencil") {
                            quickEditAccount = account
                        }
                        Divider()
                        Button("移除该航司", systemImage: "trash", role: .destructive) {
                            pendingDeleteAccount = account
                        }
                    }
                }
                .listStyle(.inset)
            }
        }
        .navigationTitle("航司里程")
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    Task { await store.refreshAllLinkedMileageAccounts(onlyDue: false, showToastFeedback: true) }
                } label: {
                    if store.isBatchRefreshingMileage {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Label("全部刷新", systemImage: "arrow.triangle.2.circlepath")
                    }
                }
                .disabled(store.isBatchRefreshingMileage || store.linkedMileageAccountCount == 0)
                .help(store.linkedMileageAccountCount == 0
                      ? "请先为至少一家航司完成「登录提取 Token」"
                      : "一键直连 API 批量刷新 \(store.linkedMileageAccountCount) 家已绑定航司")

                Menu {
                    Toggle(
                        "定时自动刷新",
                        isOn: Binding(
                            get: { store.settings.mileageAutoRefreshEnabled },
                            set: { store.setMileageAutoRefresh(enabled: $0) }
                        )
                    )
                    Divider()
                    ForEach([3, 6, 12, 24], id: \.self) { hours in
                        Button {
                            store.setMileageAutoRefresh(enabled: true, intervalHours: hours)
                        } label: {
                            if store.settings.mileageAutoRefreshEnabled
                                && store.settings.clampedMileageAutoRefreshIntervalHours == hours {
                                Label("每 \(hours) 小时刷新", systemImage: "checkmark")
                            } else {
                                Text("每 \(hours) 小时刷新")
                            }
                        }
                    }
                } label: {
                    Label(
                        "定时刷新",
                        systemImage: store.settings.mileageAutoRefreshEnabled ? "clock.badge.checkmark" : "clock"
                    )
                }
                .help(store.settings.mileageAutoRefreshEnabled
                      ? "定时自动刷新已开启（每 \(store.settings.clampedMileageAutoRefreshIntervalHours) 小时）"
                      : "定时自动刷新已暂停")

                Button {
                    showAddSheet = true
                } label: {
                    Label("添加航司", systemImage: "plus")
                }
                .help("添加航司里程账户")
            }
        }
        .sheet(isPresented: $showAddSheet) {
            AddMileageAccountSheet(store: store)
        }
        .sheet(item: $quickWebLoginAccount) { account in
            AirlineWebScraperSheet(store: store, account: account)
        }
        .sheet(item: $quickImportAccount) { account in
            MileageSnapshotImportSheet(store: store, account: account)
        }
        .sheet(item: $quickEditAccount) { account in
            EditMileageAccountSheet(store: store, account: account)
        }
        .alert(
            "确认移除「\(pendingDeleteAccount?.issuerName ?? "")」？",
            isPresented: Binding(
                get: { pendingDeleteAccount != nil },
                set: { if !$0 { pendingDeleteAccount = nil } }
            )
        ) {
            Button("移除", role: .destructive) {
                if let account = pendingDeleteAccount {
                    store.deleteMileageAccount(account.id)
                }
                pendingDeleteAccount = nil
            }
            Button("取消", role: .cancel) {
                pendingDeleteAccount = nil
            }
        } message: {
            Text("将从追踪列表移除该航司里程账户及其到期批次记录。")
        }
    }

    private var summaryStrip: some View {
        let total = NumberFormatter.localizedString(from: NSNumber(value: store.totalTrackedMiles.rounded()), number: .decimal)
        let totalSegments = store.totalTrackedSegments
        let segStr = abs(totalSegments.rounded() - totalSegments) < 0.05
            ? "\(Int(totalSegments.rounded()))"
            : String(format: "%.1f", totalSegments)
        let exp90 = store.totalMilesExpiringWithin90Days
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("总追踪里程 / 积分")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Text(total)
                    .font(.headline.weight(.bold))
                    .monospacedDigit()
            }
            if totalSegments > 0 {
                Divider().frame(height: 24).opacity(0.4)
                VStack(alignment: .leading, spacing: 2) {
                    Text("定级航段")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Text("\(segStr) 段")
                        .font(.subheadline.weight(.semibold))
                        .monospacedDigit()
                }
            }
            Spacer()
            if exp90 > 0 {
                let expStr = NumberFormatter.localizedString(from: NSNumber(value: exp90.rounded()), number: .decimal)
                VStack(alignment: .trailing, spacing: 2) {
                    Text("90 天内将过期")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                    Text(expStr)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.orange)
                        .monospacedDigit()
                }
            } else {
                Label("近期无过期风险", systemImage: "checkmark.shield.fill")
                    .font(.caption)
                    .foregroundStyle(.green)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Color.accentColor.opacity(0.06))
    }
}

private struct MileageAccountRow: View {
    let account: MileageAccount
    let isRefreshing: Bool

    var body: some View {
        let nextBatch = account.nextExpiryBatch()
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                IssuerBrandBadge(issuerName: account.issuerName, domain: .airline, size: 24)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 5) {
                        Text(account.issuerName)
                            .font(.callout.weight(.semibold))
                            .lineLimit(1)
                        if !account.tierName.isEmpty {
                            Text(account.tierName)
                                .font(.caption2.weight(.medium))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Color.accentColor.opacity(0.14), in: Capsule())
                        }
                    }
                    Text(account.programName)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                if isRefreshing {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Text(account.formattedBalance())
                        .font(.callout.weight(.bold))
                        .monospacedDigit()
                }
            }

            HStack(spacing: 6) {
                Text(account.expiryPolicy == .rollingActivity
                     ? "滚动 \(account.expiryMonths) 个月"
                     : (account.expiryPolicy == .fixedPerBatch ? "逐笔 \(account.expiryMonths) 个月" : "永久有效"))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.secondary.opacity(0.10), in: Capsule())

                if account.qualifyingSegments > 0 {
                    Text(account.formattedSegments())
                        .font(.caption2.weight(.medium))
                        .monospacedDigit()
                        .foregroundStyle(Color.accentColor)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.accentColor.opacity(0.12), in: Capsule())
                }

                if account.sessionStatus == .active {
                    HStack(spacing: 4) {
                        Circle().fill(Color.green).frame(width: 6, height: 6)
                        Text("已连官网")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .fixedSize()
                } else if account.sessionStatus == .expired {
                    HStack(spacing: 4) {
                        Circle().fill(Color.orange).frame(width: 6, height: 6)
                        Text("需重登")
                            .font(.caption2)
                            .foregroundStyle(.orange)
                    }
                    .fixedSize()
                }

                Spacer(minLength: 4)

                if let next = nextBatch {
                    let days = next.daysUntilExpiry()
                    let tint: Color = days <= 30 ? .red : (days <= 90 ? .orange : .secondary)
                    let expiryPrefix = days < 0 ? "已到期" : (days == 0 ? "今日到期" : "\(days)天后过期")
                    Text("\(expiryPrefix) \(account.formattedBalance(next.milesAmount))")
                        .font(.caption2.weight(.medium))
                        .monospacedDigit()
                        .foregroundStyle(tint)
                        .lineLimit(1)
                        .fixedSize()
                }
            }
        }
        .padding(.vertical, 4)
        .help(account.verifiedAsOf.map { "上次核对：\($0.formatted(date: .abbreviated, time: .shortened))" } ?? "尚未核对余额")
    }
}

// MARK: - macOS Detail Column: Airline Mileage Account Detail

struct MileageAccountDetailView: View {
    @Bindable var store: DealStore
    let account: MileageAccount

    @State private var showWebScraperSheet = false
    @State private var showManualPopover = false
    @State private var manualMode: Int = 0 // 0 = set exact balance, 1 = add delta
    @State private var manualAmountText: String = ""
    @State private var manualNoteText: String = ""

    @State private var showAddBatchPopover = false
    @State private var batchExpireDate: Date = Calendar.current.date(byAdding: .month, value: 3, to: Date()) ?? Date()
    @State private var batchMilesText: String = ""
    @State private var batchNoteText: String = ""

    @State private var showScreenshotImportSheet = false
    @State private var showEditAccountSheet = false
    @State private var showDeleteAccountConfirm = false
    @State private var pendingDeleteBatch: MileageExpiryBatch?
    @State private var showResolvedBatches = false
    @State private var showLedger = false

    private var isRefreshing: Bool {
        store.refreshingMileageAccountID == account.id
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                headerCard
                balanceAndActionsCard
                airlineCampaignsCard
                expiryBatchesCard
                if !account.events.isEmpty {
                    ledgerCard
                }
            }
            .padding(24)
            .frame(maxWidth: 780, alignment: .leading)
        }
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    showEditAccountSheet = true
                } label: {
                    Label("编辑账户", systemImage: "pencil")
                }
                .help("编辑账户信息、定级航段与过期规则")

                Button(role: .destructive) {
                    showDeleteAccountConfirm = true
                } label: {
                    Label("移除航司", systemImage: "trash")
                }
                .help("移除该航司里程账户")
            }
        }
        .sheet(isPresented: $showWebScraperSheet) {
            AirlineWebScraperSheet(store: store, account: account)
        }
        .sheet(isPresented: $showScreenshotImportSheet) {
            MileageSnapshotImportSheet(store: store, account: account)
        }
        .sheet(isPresented: $showEditAccountSheet) {
            EditMileageAccountSheet(store: store, account: account)
        }
        .alert("确认移除「\(account.issuerName)」？", isPresented: $showDeleteAccountConfirm) {
            Button("移除", role: .destructive) {
                store.deleteMileageAccount(account.id)
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将从追踪列表移除该航司里程账户及其到期批次记录。")
        }
        .alert(
            "确认删除该到期批次？",
            isPresented: Binding(
                get: { pendingDeleteBatch != nil },
                set: { if !$0 { pendingDeleteBatch = nil } }
            )
        ) {
            Button("删除", role: .destructive) {
                if let batch = pendingDeleteBatch {
                    store.deleteMileageBatch(accountID: account.id, batchID: batch.id)
                }
                pendingDeleteBatch = nil
            }
            Button("取消", role: .cancel) {
                pendingDeleteBatch = nil
            }
        } message: {
            if let batch = pendingDeleteBatch {
                Text("将删除 \(batch.expireDate.formatted(date: .abbreviated, time: .omitted)) 到期的 \(account.formattedBalance(batch.milesAmount)) 批次记录。")
            }
        }
    }

    private var headerCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                IssuerBrandBadge(issuerName: account.issuerName, domain: .airline, size: 40)
                VStack(alignment: .leading, spacing: 4) {
                    FlowLayout(spacing: 8, lineSpacing: 4) {
                        Text(account.issuerName)
                            .font(.title2.weight(.bold))
                            .fixedSize()
                        Text(account.programName)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.secondary)
                            .fixedSize()
                        if !account.tierName.isEmpty {
                            Text(account.tierName)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Color.accentColor)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 2)
                                .background(Color.accentColor.opacity(0.14), in: Capsule())
                                .fixedSize()
                        }
                    }
                    FlowLayout(spacing: 10, lineSpacing: 4) {
                        if !account.memberNumberMasked.isEmpty {
                            Text("卡号 \(account.memberNumberMasked)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                                .fixedSize()
                        }
                        Text("\(account.expiryPolicy.displayName)\(account.expiryMonths > 0 ? "（\(account.expiryMonths) 个月）" : "")")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize()
                        Text("· 会话：\(account.sessionStatus.displayName)")
                            .font(.caption)
                            .foregroundStyle(account.sessionStatus == .active ? .green : (account.sessionStatus == .expired ? .orange : .secondary))
                            .fixedSize()
                    }
                }
                Spacer(minLength: 8)
            }

            if let tip = account.preset?.keepAliveTip, !tip.isEmpty {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "info.circle.fill")
                        .foregroundStyle(Color.accentColor)
                        .font(.caption)
                        .padding(.top, 1)
                    Text(tip)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
        }
    }

    private var balanceAndActionsCard: some View {
        let derived = account.derivedBalance
        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 24) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("当前可用余额")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    Text(account.formattedBalance())
                        .font(.system(size: 32, weight: .bold, design: .rounded))
                        .monospacedDigit()
                }
                Divider().frame(height: 44).opacity(0.35)
                VStack(alignment: .leading, spacing: 4) {
                    Text("定级航段")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    Text(account.formattedSegments())
                        .font(.system(size: 24, weight: .bold, design: .rounded))
                        .monospacedDigit()
                    if account.qualifyingMiles > 0 {
                        Text(account.formattedQualifyingMiles())
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                }
                Spacer()
                if let asOf = derived.verifiedAsOf {
                    Text("上次核对：\(asOf.formatted(date: .abbreviated, time: .shortened))")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
            }
            .contentShape(Rectangle())
            .contextMenu {
                Button("复制当前可用余额", systemImage: "doc.on.doc") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(account.formattedBalance(), forType: .string)
                    store.showToast("已复制：\(account.formattedBalance())")
                }
                if account.qualifyingSegments > 0 {
                    Button("复制定级航段", systemImage: "airplane") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(account.formattedSegments(), forType: .string)
                        store.showToast("已复制：\(account.formattedSegments())")
                    }
                }
                if !account.memberNumberMasked.isEmpty {
                    Button("复制卡号", systemImage: "creditcard") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(account.memberNumberMasked, forType: .string)
                        store.showToast("已复制：\(account.memberNumberMasked)")
                    }
                }
            }

            if !account.events.isEmpty {
                Text(derived.formattedBreakdown(unitLabel: account.unitLabel))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            let endpointCount = store.directAPIEndpointCount(for: account.issuerName)
            let hasDirectAPI = endpointCount > 0
            FlowLayout(spacing: 8) {
                Button {
                    showWebScraperSheet = true
                } label: {
                    Label(
                        hasDirectAPI ? "重新登录 / 续签 Token" : "登录提取 Token",
                        systemImage: "key.fill"
                    )
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)

                if hasDirectAPI {
                    Button {
                        Task { await store.silentRefreshMileageAccount(account.id) }
                    } label: {
                        HStack(spacing: 5) {
                            if isRefreshing {
                                ProgressView().controlSize(.mini)
                            } else {
                                Image(systemName: "bolt.horizontal.circle")
                            }
                            Text(isRefreshing ? "请求 API 中…" : "直连 API 刷新（\(endpointCount)接口）")
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(isRefreshing)
                }

                Button {
                    showScreenshotImportSheet = true
                } label: {
                    Label("粘贴截图 / 文本核对", systemImage: "photo.badge.checkmark")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button {
                    manualMode = 0
                    manualAmountText = account.currentBalance > 0 ? String(format: "%.0f", account.currentBalance) : ""
                    manualNoteText = ""
                    showManualPopover = true
                } label: {
                    Label("手动校准 / 记一笔", systemImage: "plus.forwardslash.minus")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .popover(isPresented: $showManualPopover, arrowEdge: .bottom) {
                    manualBalancePopover
                }
            }
        }
        .padding(16)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75)
        )
    }

    private var airlineCampaignsCard: some View {
        let campaigns = store.activeAirlineCampaigns(for: account.issuerName)
        let pendingGain = store.recentAPIMileageGainByAccountID[account.id]
        let pendingSegmentGain = store.recentAPISegmentGainByAccountID[account.id]
        return VStack(alignment: .leading, spacing: 10) {
            FlowLayout(spacing: 8, lineSpacing: 4) {
                Label("进行中的航司活动（\(campaigns.count)）", systemImage: "airplane.departure")
                    .font(.headline)
                    .fixedSize()
                Text("支持航段 / 里程达标领里程、航段或现金奖励")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }

            if campaigns.isEmpty {
                Text("暂无进行中的\(account.issuerName)挑战或达标活动。收到航司活动短信或通过「快速录入」粘贴飞满航段、累计里程奖励活动后会自动出现在这里。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.quaternary.opacity(0.25), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            } else {
                VStack(spacing: 10) {
                    ForEach(campaigns) { row in
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Button {
                                    store.navigateToAirlineCampaign(row.id)
                                } label: {
                                    Text(row.title)
                                        .font(.callout.weight(.semibold))
                                        .lineLimit(1)
                                }
                                .buttonStyle(.plain)
                                .foregroundStyle(.primary)

                                Spacer(minLength: 6)

                                if let expire = row.expireTime {
                                    Text("至 \(expire.formatted(date: .abbreviated, time: .omitted))")
                                        .font(.caption2)
                                        .foregroundStyle(.tertiary)
                                }
                            }

                            if !row.benefitSummary.isEmpty {
                                Text("奖励：\(row.benefitSummary)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }

                            if row.effectiveTarget > 0, (row.progressUnit ?? .checklist) != .checklist {
                                HStack(spacing: 8) {
                                    ProgressView(value: row.progressFraction)
                                        .progressViewStyle(.linear)
                                        .controlSize(.small)
                                    Text(row.progressSummaryText)
                                        .font(.caption.weight(.medium))
                                        .monospacedDigit()
                                        .foregroundStyle(.secondary)
                                }
                            }

                            FlowLayout(spacing: 8, lineSpacing: 6) {
                                if row.progressUnit == .count {
                                    if let segGain = pendingSegmentGain, segGain > 0 {
                                        Button {
                                            store.creditRecentAPISegmentsToCampaign(accountID: account.id, dealID: row.id)
                                        } label: {
                                            Label("计入本次 API 新增 +\(account.formattedSegments(segGain))", systemImage: "bolt.horizontal.circle.fill")
                                        }
                                        .buttonStyle(.borderedProminent)
                                        .controlSize(.mini)
                                        .fixedSize()
                                    }

                                    Button {
                                        store.addCampaignProgressDelta(
                                            row.id,
                                            delta: 1,
                                            note: "实飞 +1 航段"
                                        )
                                    } label: {
                                        Label("+1 航段", systemImage: "plus.circle.fill")
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .controlSize(.mini)
                                    .fixedSize()
                                }

                                if row.progressUnit == .points, let gain = pendingGain, gain > 0 {
                                    Button {
                                        store.creditRecentAPIGainToCampaign(accountID: account.id, dealID: row.id)
                                    } label: {
                                        Label("计入本次 API 新增 +\(account.formattedBalance(gain))", systemImage: "bolt.horizontal.circle.fill")
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .controlSize(.mini)
                                    .fixedSize()
                                }

                                Button("查看详情与进度账本") {
                                    store.navigateToAirlineCampaign(row.id)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.mini)
                                .fixedSize()
                            }
                        }
                        .padding(12)
                        .background(.quaternary.opacity(0.28), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                }
            }
        }
    }

    private var expiryBatchesCard: some View {
        let effectiveBatches = account.effectiveExpiryBatches()
        let resolvedBatches = account.batches
            .filter { $0.isResolved && !$0.isDeleted }
            .sorted { $0.expireDate < $1.expireDate }
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("分批到期明细")
                    .font(.headline)
                Spacer()
                if !resolvedBatches.isEmpty {
                    Button {
                        showResolvedBatches.toggle()
                    } label: {
                        Text(showResolvedBatches ? "隐藏已处理（\(resolvedBatches.count)）" : "查看已处理（\(resolvedBatches.count)）")
                            .font(.caption)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Color.accentColor)
                }
                Button {
                    batchMilesText = ""
                    batchNoteText = ""
                    batchExpireDate = Calendar.current.date(byAdding: .month, value: 3, to: Date()) ?? Date()
                    showAddBatchPopover = true
                } label: {
                    Label("添加过期批次", systemImage: "calendar.badge.plus")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .popover(isPresented: $showAddBatchPopover, arrowEdge: .bottom) {
                    addBatchPopover
                }
            }

            if effectiveBatches.isEmpty {
                Text("暂无待过期的里程批次。登录提取 Token 直连 API 同步、上传航司 App 过期明细截图，或手动添加后会归集到这里。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.quaternary.opacity(0.25), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            } else {
                VStack(spacing: 8) {
                    ForEach(effectiveBatches) { batch in
                        let days = batch.daysUntilExpiry()
                        let tint: Color = days <= 30 ? .red : (days <= 90 ? .orange : .secondary)
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(batch.expireDate.formatted(date: .abbreviated, time: .omitted))
                                        .font(.callout.weight(.semibold))
                                        .monospacedDigit()
                                    Text(days <= 0 ? "已到期" : "剩 \(days) 天")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(tint)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(tint.opacity(0.14), in: Capsule())
                                    Text(batch.source.displayName)
                                        .font(.caption2)
                                        .foregroundStyle(.tertiary)
                                }
                                if !batch.note.isEmpty {
                                    Text(batch.note)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            Text(account.formattedBalance(batch.milesAmount))
                                .font(.callout.weight(.bold))
                                .monospacedDigit()
                                .foregroundStyle(days <= 90 ? tint : .primary)

                            if batch.source != .derivedRolling {
                                Button {
                                    store.setMileageBatchResolved(accountID: account.id, batchID: batch.id, isResolved: true)
                                } label: {
                                    Image(systemName: "checkmark.circle")
                                        .frame(width: 22, height: 22)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .foregroundStyle(.green)
                                .help("标为已处理 / 已消耗")
                                .accessibilityLabel("标为已处理")

                                Button(role: .destructive) {
                                    pendingDeleteBatch = batch
                                } label: {
                                    Image(systemName: "trash")
                                        .frame(width: 22, height: 22)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .foregroundStyle(.tertiary)
                                .help("删除该批次")
                                .accessibilityLabel("删除到期批次")
                            }
                        }
                        .padding(12)
                        .background(.quaternary.opacity(0.30), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .contentShape(Rectangle())
                        .contextMenu {
                            if batch.source != .derivedRolling {
                                Button("标为已处理 / 已消耗", systemImage: "checkmark.circle") {
                                    store.setMileageBatchResolved(accountID: account.id, batchID: batch.id, isResolved: true)
                                }
                                Divider()
                                Button("删除该批次", systemImage: "trash", role: .destructive) {
                                    pendingDeleteBatch = batch
                                }
                            }
                        }
                    }
                }
            }

            if showResolvedBatches && !resolvedBatches.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("已处理批次（\(resolvedBatches.count)）")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    ForEach(resolvedBatches) { batch in
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(batch.expireDate.formatted(date: .abbreviated, time: .omitted))
                                        .font(.caption.weight(.medium))
                                        .monospacedDigit()
                                        .strikethrough()
                                    Text("已处理")
                                        .font(.caption2.weight(.medium))
                                        .foregroundStyle(.green)
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1)
                                        .background(Color.green.opacity(0.12), in: Capsule())
                                    Text(batch.source.displayName)
                                        .font(.caption2)
                                        .foregroundStyle(.tertiary)
                                }
                                if !batch.note.isEmpty {
                                    Text(batch.note)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            Text(account.formattedBalance(batch.milesAmount))
                                .font(.caption.weight(.semibold))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                                .strikethrough()

                            Button {
                                store.setMileageBatchResolved(accountID: account.id, batchID: batch.id, isResolved: false)
                            } label: {
                                Image(systemName: "arrow.uturn.backward")
                                    .font(.caption)
                                    .frame(width: 22, height: 22)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(Color.accentColor)
                            .help("恢复为待处理")
                            .accessibilityLabel("恢复为待处理")

                            Button(role: .destructive) {
                                pendingDeleteBatch = batch
                            } label: {
                                Image(systemName: "trash")
                                    .font(.caption)
                                    .frame(width: 22, height: 22)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(.tertiary)
                            .help("删除该批次")
                            .accessibilityLabel("删除到期批次")
                        }
                        .padding(10)
                        .background(.quaternary.opacity(0.18), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .opacity(0.75)
                        .contentShape(Rectangle())
                        .contextMenu {
                            Button("恢复为待处理", systemImage: "arrow.uturn.backward") {
                                store.setMileageBatchResolved(accountID: account.id, batchID: batch.id, isResolved: false)
                            }
                            Divider()
                            Button("删除该批次", systemImage: "trash", role: .destructive) {
                                pendingDeleteBatch = batch
                            }
                        }
                    }
                }
                .padding(.top, 4)
            }
        }
    }

    private var ledgerCard: some View {
        let derived = account.derivedBalance
        return DisclosureGroup(isExpanded: $showLedger) {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(account.events) { ev in
                    let isSuperseded = derived.supersededDeltaIDs.contains(ev.id)
                    let isActiveCP = derived.activeCheckpointID == ev.id
                    HStack(spacing: 8) {
                        Text(ev.sourceLabel)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.secondary.opacity(0.12), in: Capsule())

                        if ev.kind == .checkpoint, let v = ev.authoritativeValue {
                            Text("核对 \(account.formattedBalance(v))")
                                .font(.caption.weight(.semibold))
                                .monospacedDigit()
                                .strikethrough(ev.isExcluded)
                        } else if let d = ev.signedDelta {
                            let prefix = d >= 0 ? "+" : "-"
                            Text("\(prefix)\(account.formattedBalance(abs(d)))")
                                .font(.caption.weight(.semibold))
                                .monospacedDigit()
                                .foregroundStyle(d < 0 ? .orange : .primary)
                                .strikethrough(ev.isExcluded)
                        }

                        if isActiveCP {
                            Text("当前基准")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(Color.accentColor)
                        } else if isSuperseded {
                            Text("已包含于快照")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        } else if !ev.note.isEmpty {
                            Text(ev.note)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }

                        Spacer()
                        Text(ev.effectiveAt, format: .dateTime.month().day().hour().minute())
                            .font(.caption2)
                            .foregroundStyle(.tertiary)

                        Button {
                            store.setMileageEventExcluded(accountID: account.id, eventID: ev.id, isExcluded: !ev.isExcluded)
                        } label: {
                            Image(systemName: ev.isExcluded ? "arrow.uturn.backward" : "minus.circle")
                                .font(.caption2)
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.tertiary)
                        .help(ev.isExcluded ? "恢复计入" : "排除此条流水")
                    }
                    .opacity(ev.isExcluded || isSuperseded ? 0.55 : 1.0)
                    .contentShape(Rectangle())
                    .contextMenu {
                        Button(
                            ev.isExcluded ? "恢复计入此条流水" : "排除此条流水",
                            systemImage: ev.isExcluded ? "arrow.uturn.backward" : "minus.circle"
                        ) {
                            store.setMileageEventExcluded(accountID: account.id, eventID: ev.id, isExcluded: !ev.isExcluded)
                        }
                    }
                }
            }
            .padding(.top, 8)
        } label: {
            Text("里程变动流水（\(account.events.count)）")
                .font(.headline)
        }
    }

    private var manualBalancePopover: some View {
        let parsed = Double(manualAmountText.replacingOccurrences(of: ",", with: "").trimmingCharacters(in: .whitespaces))
        return VStack(alignment: .leading, spacing: 12) {
            Text("更新 \(account.issuerName) 里程")
                .font(.headline)
            Picker("方式", selection: $manualMode) {
                Text("设为准确余额").tag(0)
                Text("+/- 记一笔").tag(1)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            TextField(manualMode == 0 ? "当前可用\(account.unitLabel)" : "增减\(account.unitLabel)（扣减填负数）", text: $manualAmountText)
                .textFieldStyle(.roundedBorder)
            TextField("备注（如 CA1831 航班入账 / 信用卡转分）", text: $manualNoteText)
                .textFieldStyle(.roundedBorder)
            HStack {
                Spacer()
                Button("取消") { showManualPopover = false }
                    .buttonStyle(.bordered)
                    .keyboardShortcut(.cancelAction)
                Button("保存") {
                    guard let val = parsed else { return }
                    if manualMode == 0 {
                        store.recordMileageCheckpoint(accountID: account.id, balance: max(0, val), source: .manual, note: manualNoteText, sourceLabel: "手动校准")
                    } else {
                        store.addMileageDelta(accountID: account.id, signedDelta: val, note: manualNoteText)
                    }
                    showManualPopover = false
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(parsed == nil)
            }
        }
        .padding(16)
        .frame(width: 300)
    }

    private var addBatchPopover: some View {
        let parsed = Double(batchMilesText.replacingOccurrences(of: ",", with: "").trimmingCharacters(in: .whitespaces))
        return VStack(alignment: .leading, spacing: 12) {
            Text("添加里程到期批次")
                .font(.headline)
            DatePicker("到期日期", selection: $batchExpireDate, displayedComponents: [.date])
            TextField("到期数量（\(account.unitLabel)）", text: $batchMilesText)
                .textFieldStyle(.roundedBorder)
            TextField("备注（可选）", text: $batchNoteText)
                .textFieldStyle(.roundedBorder)
            HStack {
                Spacer()
                Button("取消") { showAddBatchPopover = false }
                    .buttonStyle(.bordered)
                    .keyboardShortcut(.cancelAction)
                Button("添加") {
                    guard let val = parsed, val > 0 else { return }
                    store.saveMileageExpiryBatch(accountID: account.id, expireDate: batchExpireDate, milesAmount: val, note: batchNoteText)
                    showAddBatchPopover = false
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled((parsed ?? 0) <= 0)
            }
        }
        .padding(16)
        .frame(width: 300)
    }
}

// MARK: - Embedded Persistent WKWebView Login & Scraper Sheet

struct AirlineWebScraperSheet: View {
    @Bindable var store: DealStore
    let account: MileageAccount
    @Environment(\.dismiss) private var dismiss

    @State private var webViewHolder = WebViewHolder()
    @State private var activeURL: URL?
    @State private var urlInputText: String = ""
    @State private var currentURLString: String = ""
    @State private var isLoadingPage: Bool = false
    @State private var canGoBack: Bool = false
    @State private var backHistoryItems: [MacWebBackHistoryItem] = []
    @State private var isExtracting: Bool = false
    @State private var showClearSessionConfirm: Bool = false
    @State private var statusMessage: String = "在下方官方页面完成登录并进入「我的里程 / 积分」页，然后点击右上角「完成登录并保存 Token」。"

    var body: some View {
        VStack(spacing: 0) {
            // Top bar
            HStack(spacing: 10) {
                IssuerBrandBadge(issuerName: account.issuerName, domain: .airline, size: 24)
                VStack(alignment: .leading, spacing: 3) {
                    Text("\(account.issuerName) · \(account.programName)")
                        .font(.headline)
                        .lineLimit(1)
                    TextField("输入航司官网 https:// 登录地址并按回车", text: $urlInputText)
                        .textFieldStyle(.roundedBorder)
                        .font(.caption)
                        .onSubmit {
                            navigateToInputURL()
                        }
                }
                .frame(minWidth: 260, maxWidth: .infinity)

                GlassEffectContainer(spacing: 8) {
                    HStack(spacing: 8) {
                        Menu {
                            ForEach(backHistoryItems) { item in
                                Button(item.displayTitle) {
                                    if let webView = webViewHolder.webView {
                                        let list = webView.backForwardList.backList
                                        if item.backListIndex < list.count {
                                            webView.go(to: list[item.backListIndex])
                                        }
                                    }
                                }
                            }
                        } label: {
                            Image(systemName: "chevron.left")
                        } primaryAction: {
                            webViewHolder.webView?.goBack()
                        }
                        .buttonStyle(.glass)
                        .controlSize(.small)
                        .disabled(!canGoBack)
                        .help("点击返回上一页，长按查看历史页面")
                        .accessibilityLabel("返回上一页")

                        Button {
                            if activeURL == nil {
                                navigateToInputURL()
                            } else {
                                webViewHolder.webView?.reload()
                            }
                        } label: {
                            Image(systemName: "arrow.clockwise")
                        }
                        .buttonStyle(.glass)
                        .controlSize(.small)
                        .disabled(activeURL == nil && urlInputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .help("刷新页面")
                        .accessibilityLabel("刷新页面")

                        Button {
                            Task { await saveTokenAndSyncAPI() }
                        } label: {
                            HStack(spacing: 5) {
                                if isExtracting {
                                    ProgressView().controlSize(.mini)
                                } else {
                                    Image(systemName: "key.fill")
                                }
                                Text(isExtracting ? "提取 Token 并请求 API…" : "完成登录并保存 Token")
                            }
                        }
                        .buttonStyle(.glassProminent)
                        .controlSize(.small)
                        .disabled(isExtracting || activeURL == nil)

                        Button("关闭") { dismiss() }
                            .buttonStyle(.glass)
                            .controlSize(.small)
                            .keyboardShortcut(.cancelAction)
                    }
                }
            }
            .padding(12)

            Divider()

            // Status & diagnostic bar (pure Token/API flow — zero DOM scraping)
            HStack(spacing: 8) {
                if isLoadingPage || isExtracting {
                    ProgressView().controlSize(.mini)
                } else {
                    Image(systemName: "key.horizontal.fill")
                        .foregroundStyle(Color.accentColor)
                }
                Text(statusMessage)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                Spacer()
                Button("复制脱敏接口") {
                    Task {
                        if let webView = webViewHolder.webView {
                            let diag = await AirlineWebScraper.extractLiveRedactedDiagnostic(
                                from: webView,
                                issuerName: account.issuerName
                            )
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(diag, forType: .string)
                            statusMessage = "已复制实时脱敏接口结构（不含任何 Cookie、Token、余额或个人卡号），可用于接口适配反馈。"
                        } else if let diag = AirlineMileageAPIClient.sanitizedAPIDiagnostic(for: account.issuerName) {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(diag, forType: .string)
                            statusMessage = "已复制已保存的脱敏接口结构，可用于接口适配反馈。"
                        }
                    }
                }
                .buttonStyle(.borderless)
                .font(.caption)
                .foregroundStyle(Color.accentColor)
                .disabled(activeURL == nil && store.directAPIEndpointCount(for: account.issuerName) == 0)

                Button("清除凭证与 Cookie", role: .destructive) {
                    showClearSessionConfirm = true
                }
                .buttonStyle(.borderless)
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(.quaternary.opacity(0.3))

            Divider()

            if let initialURL = activeURL {
                AirlineEmbeddedWebView(
                    issuerName: account.issuerName,
                    initialURL: initialURL,
                    holder: webViewHolder,
                    currentURLString: $currentURLString,
                    isLoading: $isLoadingPage,
                    canGoBack: $canGoBack,
                    backHistoryItems: $backHistoryItems
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableView {
                    Label("请输入航司官网登录地址", systemImage: "globe")
                } description: {
                    Text("自定义航司暂无预设官网链接。请在上方地址栏输入「\(account.issuerName)」官网的 https:// 登录网址并按回车加载，完成登录后即可提取 Token。")
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(minWidth: 920, minHeight: 680)
        .alert("确认清除「\(account.issuerName)」的登录凭证？", isPresented: $showClearSessionConfirm) {
            Button("清除", role: .destructive) {
                Task {
                    await AirlineWebScraper.clearSession(for: account.issuerName)
                    AirlineWebScraper.clearLastCapturedURL(for: account.id)
                    store.refreshAirlineCredentialCache()
                    try? await store.repository.updateMileageSessionStatus(accountID: account.id, status: .unlinked)
                    if let portal = account.preset?.mileagePageURL ?? account.preset?.portalURL {
                        activeURL = portal
                        urlInputText = portal.absoluteString
                        webViewHolder.webView?.load(URLRequest(url: portal))
                    } else {
                        activeURL = nil
                        urlInputText = ""
                        currentURLString = ""
                    }
                    canGoBack = false
                    backHistoryItems = []
                    statusMessage = "已清除本机 Keychain 凭证与 Cookie，请重新登录。"
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将删除本机 Keychain 中保存的 Token、已识别接口缓存以及浏览器 Cookie，下次需要重新登录。")
        }
        .onAppear {
            if let preferred = AirlineWebScraper.preferredTargetURL(for: account) {
                activeURL = preferred
                urlInputText = preferred.absoluteString
            } else {
                activeURL = nil
                urlInputText = ""
                statusMessage = "请在上方地址栏输入航司官网的 https:// 登录地址并按回车加载页面。"
            }
        }
        .onChange(of: currentURLString) { _, newValue in
            if !newValue.isEmpty {
                urlInputText = newValue
            }
        }
    }

    private func navigateToInputURL() {
        let trimmed = urlInputText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let normalized: String
        if trimmed.lowercased().hasPrefix("https://") || trimmed.lowercased().hasPrefix("http://") {
            normalized = trimmed
        } else {
            normalized = "https://\(trimmed)"
        }
        guard let url = URL(string: normalized),
              url.scheme?.lowercased() == "https",
              let host = url.host,
              !host.isEmpty else {
            statusMessage = "请输入有效的 https:// 航司官网地址（例如 https://ffp.example.com）。"
            return
        }
        urlInputText = url.absoluteString
        statusMessage = "正在加载 \(host)，完成登录并进入「我的里程 / 积分」页后点击右上角「完成登录并保存 Token」。"
        if activeURL == nil {
            activeURL = url
        } else {
            webViewHolder.webView?.load(URLRequest(url: url))
        }
    }

    private func saveTokenAndSyncAPI() async {
        guard let webView = webViewHolder.webView else { return }
        isExtracting = true
        defer { isExtracting = false }

        let (cred, rawCount) = await AirlineWebScraper.extractCredential(from: webView, issuerName: account.issuerName)
        guard let cred else {
            statusMessage = "尚未检测到登录 Cookie 或 Token，请确认已在下方页面完成登录。"
            return
        }

        AirlineWebScraper.saveLastCapturedURL(webView.url, for: account.id)
        try? KeychainService.saveAirlineCredential(cred, for: account.issuerName)
        store.refreshAirlineCredentialCache()

        let effectiveCount = cred.effectiveDirectAPIEndpoints.count
        guard effectiveCount > 0 else {
            statusMessage = "已保存本机登录凭证（\(cred.cookies.count) 个 Cookie，拦截 \(rawCount) 条请求，暂无已识别的里程接口）。请进入「我的里程」页或点击右侧「复制脱敏接口」用于接口适配反馈。"
            return
        }

        try? await store.repository.updateMileageSessionStatus(accountID: account.id, status: .active)
        statusMessage = "已保存 Token 与 \(effectiveCount) 个接口，正在直连 API 拉取最新里程…"
        let synced = await store.silentRefreshMileageAccount(account.id)
        if synced {
            dismiss()
        } else {
            statusMessage = "已保存 Token（\(cred.cookies.count) Cookie · \(effectiveCount) 接口），但直连 API 未能解析出数据。可点击右侧「复制脱敏接口」用于接口精准适配反馈。"
        }
    }
}

@MainActor
private final class WebViewHolder {
    weak var webView: WKWebView?
}

private struct MacWebBackHistoryItem: Identifiable, Hashable {
    let id: Int
    let backListIndex: Int
    let displayTitle: String
}

private struct AirlineEmbeddedWebView: NSViewRepresentable {
    let issuerName: String
    let initialURL: URL
    let holder: WebViewHolder
    @Binding var currentURLString: String
    @Binding var isLoading: Bool
    @Binding var canGoBack: Bool
    @Binding var backHistoryItems: [MacWebBackHistoryItem]

    func makeCoordinator() -> Coordinator {
        Coordinator(
            currentURLString: $currentURLString,
            isLoading: $isLoading,
            canGoBack: $canGoBack,
            backHistoryItems: $backHistoryItems
        )
    }

    func makeNSView(context: Context) -> WKWebView {
        let config = AirlineWebScraper.makeConfiguration(for: issuerName)
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.customUserAgent = AirlineWebScraper.desktopSafariUserAgent
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        context.coordinator.observe(webView)
        holder.webView = webView
        webView.load(URLRequest(url: initialURL))
        return webView
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        @Binding var currentURLString: String
        @Binding var isLoading: Bool
        @Binding var canGoBack: Bool
        @Binding var backHistoryItems: [MacWebBackHistoryItem]
        private var canGoBackObservation: NSKeyValueObservation?

        init(
            currentURLString: Binding<String>,
            isLoading: Binding<Bool>,
            canGoBack: Binding<Bool>,
            backHistoryItems: Binding<[MacWebBackHistoryItem]>
        ) {
            _currentURLString = currentURLString
            _isLoading = isLoading
            _canGoBack = canGoBack
            _backHistoryItems = backHistoryItems
        }

        deinit {
            canGoBackObservation?.invalidate()
        }

        func observe(_ webView: WKWebView) {
            canGoBackObservation = webView.observe(\.canGoBack, options: [.new]) { [weak self] view, _ in
                Task { @MainActor [weak self] in
                    self?.syncBackHistory(from: view)
                }
            }
        }

        @MainActor
        private func syncBackHistory(from webView: WKWebView) {
            canGoBack = webView.canGoBack
            let list = webView.backForwardList.backList
            backHistoryItems = list.enumerated().reversed().prefix(10).map { idx, item in
                let rawTitle = item.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let label = rawTitle.isEmpty ? (item.url.host ?? item.url.absoluteString) : rawTitle
                return MacWebBackHistoryItem(id: idx, backListIndex: idx, displayTitle: label)
            }
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            isLoading = true
            currentURLString = webView.url?.absoluteString ?? ""
            syncBackHistory(from: webView)
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            isLoading = false
            currentURLString = webView.url?.absoluteString ?? ""
            syncBackHistory(from: webView)
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            let nsError = error as NSError
            if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled { return }
            isLoading = false
            syncBackHistory(from: webView)
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            let nsError = error as NSError
            if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled { return }
            isLoading = false
            syncBackHistory(from: webView)
        }

        // Open `target="_blank"` links in the same embedded WebView so airline login popups stay inside the sheet.
        func webView(
            _ webView: WKWebView,
            createWebViewWith configuration: WKWebViewConfiguration,
            for navigationAction: WKNavigationAction,
            windowFeatures: WKWindowFeatures
        ) -> WKWebView? {
            if navigationAction.targetFrame == nil {
                webView.load(navigationAction.request)
            }
            return nil
        }
    }
}

// MARK: - Edit, Add & Screenshot Import Sheets

private struct EditMileageAccountSheet: View {
    @Bindable var store: DealStore
    let account: MileageAccount
    @Environment(\.dismiss) private var dismiss

    @State private var programName: String
    @State private var unitLabel: String
    @State private var tierName: String
    @State private var memberNumberMasked: String
    @State private var qualifyingSegmentsText: String
    @State private var qualifyingMilesText: String
    @State private var expiryPolicy: MileageExpiryPolicy
    @State private var expiryMonths: Int

    init(store: DealStore, account: MileageAccount) {
        self.store = store
        self.account = account
        _programName = State(initialValue: account.programName)
        _unitLabel = State(initialValue: account.unitLabel)
        _tierName = State(initialValue: account.tierName)
        _memberNumberMasked = State(initialValue: account.memberNumberMasked)
        let segStr = account.qualifyingSegments > 0
            ? (abs(account.qualifyingSegments.rounded() - account.qualifyingSegments) < 0.05
                ? "\(Int(account.qualifyingSegments.rounded()))"
                : String(format: "%.1f", account.qualifyingSegments))
            : ""
        _qualifyingSegmentsText = State(initialValue: segStr)
        _qualifyingMilesText = State(initialValue: account.qualifyingMiles > 0 ? String(format: "%.0f", account.qualifyingMiles) : "")
        _expiryPolicy = State(initialValue: account.expiryPolicy)
        _expiryMonths = State(initialValue: account.expiryMonths > 0 ? account.expiryMonths : 36)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                IssuerBrandBadge(issuerName: account.issuerName, domain: .airline, size: 22)
                Text("编辑「\(account.issuerName)」账户")
                    .font(.headline)
                Spacer()
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)

            Divider()

            Form {
                TextField("计划名称", text: $programName, prompt: Text("如 凤凰知音 / 东方万里行"))
                TextField("单位", text: $unitLabel, prompt: Text("如 里程 / 积分 / 公里"))
                TextField("会员等级", text: $tierName, prompt: Text("如 普卡 / 银卡 / 金卡"))
                TextField("脱敏卡号", text: $memberNumberMasked, prompt: Text("如 ****8848"))
                TextField("定级航段", text: $qualifyingSegmentsText, prompt: Text("如 8 或 12.5"))
                TextField("定级里程", text: $qualifyingMilesText, prompt: Text("可选，如 25000"))

                Picker("过期规则", selection: $expiryPolicy) {
                    ForEach(MileageExpiryPolicy.allCases) { p in
                        Text(p.displayName).tag(p)
                    }
                }

                Stepper("有效期 \(expiryMonths) 个月", value: $expiryMonths, in: 6...120, step: 6)
                    .disabled(expiryPolicy == .never)
            }
            .formStyle(.grouped)

            Divider()

            HStack {
                Spacer()
                Button("取消") { dismiss() }
                    .buttonStyle(.bordered)
                    .keyboardShortcut(.cancelAction)
                Button("保存") {
                    var updated = account
                    let cleanProgram = programName.trimmingCharacters(in: .whitespacesAndNewlines)
                    let cleanUnit = unitLabel.trimmingCharacters(in: .whitespacesAndNewlines)
                    updated.programName = cleanProgram.isEmpty ? account.programName : cleanProgram
                    updated.unitLabel = cleanUnit.isEmpty ? "里程" : cleanUnit
                    updated.tierName = tierName.trimmingCharacters(in: .whitespacesAndNewlines)
                    updated.memberNumberMasked = memberNumberMasked.trimmingCharacters(in: .whitespacesAndNewlines)
                    let cleanSeg = qualifyingSegmentsText.replacingOccurrences(of: ",", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
                    updated.qualifyingSegments = max(0, Double(cleanSeg) ?? 0)
                    let cleanQM = qualifyingMilesText.replacingOccurrences(of: ",", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
                    updated.qualifyingMiles = max(0, Double(cleanQM) ?? 0)
                    updated.expiryPolicy = expiryPolicy
                    updated.expiryMonths = expiryPolicy == .never ? 0 : expiryMonths
                    store.updateMileageAccount(updated)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
        .frame(minWidth: 440, idealWidth: 460, minHeight: 450, idealHeight: 500)
    }
}

private struct AddMileageAccountSheet: View {
    @Bindable var store: DealStore
    @Environment(\.dismiss) private var dismiss

    @State private var customIssuer = ""
    @State private var customProgram = ""
    @State private var customUnit = "里程"
    @State private var customPolicy: MileageExpiryPolicy = .fixedPerBatch
    @State private var customMonths = 36
    @State private var customBalanceText = ""

    private var allFeaturedFourAdded: Bool {
        let existingIssuers = Set(store.mileageAccounts.map(\.issuerName))
        return AirlineMileageCatalog.featuredDomesticFour.allSatisfy { existingIssuers.contains($0.issuerName) }
    }

    private var parsedCustomBalance: Double? {
        let trimmed = customBalanceText.replacingOccurrences(of: ",", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return 0 }
        guard let value = Double(trimmed), value >= 0 else { return nil }
        return value
    }

    private var isCustomBalanceInvalid: Bool {
        parsedCustomBalance == nil
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("添加航司里程账户")
                    .font(.headline)
                Spacer()
                Button("关闭") { dismiss() }
                    .buttonStyle(.glass)
                    .controlSize(.small)
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 14)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    GroupBox("快速添加常用航司") {
                        VStack(alignment: .leading, spacing: 8) {
                            Button {
                                store.seedDomesticFourAirlines()
                                dismiss()
                            } label: {
                                Label(
                                    allFeaturedFourAdded ? "国内三大航 + 吉祥航空均已添加" : "一键添加国内三大航 + 吉祥航空",
                                    systemImage: allFeaturedFourAdded ? "checkmark.circle.fill" : "sparkles"
                                )
                                .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(allFeaturedFourAdded)

                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 155), spacing: 8)], spacing: 8) {
                                ForEach(AirlineMileageCatalog.presets) { preset in
                                    let alreadyAdded = store.mileageAccounts.contains(where: { $0.issuerName == preset.issuerName })
                                    Button {
                                        store.addMileageAccount(from: preset)
                                        dismiss()
                                    } label: {
                                        HStack(spacing: 8) {
                                            IssuerBrandBadge(issuerName: preset.issuerName, domain: .airline, size: 22)
                                            VStack(alignment: .leading, spacing: 1) {
                                                Text(preset.issuerName)
                                                    .font(.caption.weight(.semibold))
                                                    .lineLimit(1)
                                                Text(preset.programName)
                                                    .font(.caption2)
                                                    .foregroundStyle(.secondary)
                                                    .lineLimit(1)
                                            }
                                            Spacer(minLength: 2)
                                            if alreadyAdded {
                                                Image(systemName: "checkmark.circle.fill")
                                                    .foregroundStyle(.green)
                                                    .font(.caption)
                                            }
                                        }
                                        .padding(8)
                                        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                                    }
                                    .buttonStyle(.plain)
                                    .disabled(alreadyAdded)
                                }
                            }
                        }
                        .padding(.top, 4)
                    }

                    GroupBox("添加其他航司") {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 8) {
                                TextField("航司名称（如 新加坡航空）", text: $customIssuer)
                                TextField("计划名称（如 KrisFlyer）", text: $customProgram)
                            }
                            HStack(spacing: 8) {
                                Picker("过期规则", selection: $customPolicy) {
                                    ForEach(MileageExpiryPolicy.allCases) { p in
                                        Text(p.displayName).tag(p)
                                    }
                                }
                                Stepper("\(customMonths) 个月", value: $customMonths, in: 0...120, step: 6)
                                    .disabled(customPolicy == .never)
                            }
                            HStack(spacing: 8) {
                                TextField("单位（里程/积分）", text: $customUnit)
                                    .frame(width: 110)
                                TextField("初始余额（可选）", text: $customBalanceText)
                                Button("添加") {
                                    guard let initial = parsedCustomBalance else { return }
                                    store.addCustomMileageAccount(
                                        issuerName: customIssuer,
                                        programName: customProgram,
                                        unitLabel: customUnit,
                                        policy: customPolicy,
                                        expiryMonths: customPolicy == .never ? 0 : customMonths,
                                        initialBalance: initial
                                    )
                                    dismiss()
                                }
                                .buttonStyle(.borderedProminent)
                                .disabled(customIssuer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isCustomBalanceInvalid)
                            }
                            if isCustomBalanceInvalid {
                                Text("请输入有效的非负数字作为初始余额")
                                    .font(.caption2)
                                    .foregroundStyle(.orange)
                            }
                        }
                        .textFieldStyle(.roundedBorder)
                        .padding(.top, 4)
                    }
                }
                .padding(18)
            }
        }
        .frame(width: 540)
        .frame(minHeight: 420, idealHeight: 500, maxHeight: 620)
    }
}

private struct MileageSnapshotImportSheet: View {
    @Bindable var store: DealStore
    let account: MileageAccount
    @Environment(\.dismiss) private var dismiss

    @State private var inputText = ""
    @State private var imageURLs: [URL] = []
    @State private var isAnalyzing = false
    @State private var isDropTargeted = false
    @State private var parseTask: Task<Void, Never>?
    @State private var errorMessage: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                IssuerBrandBadge(issuerName: account.issuerName, domain: .airline, size: 22)
                VStack(alignment: .leading, spacing: 2) {
                    Text("粘贴截图或文本核对")
                        .font(.headline)
                    Text("\(account.issuerName) · \(account.programName)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)

            Divider()

            if isAnalyzing {
                VStack(spacing: 12) {
                    ProgressView().controlSize(.large)
                    Text("正在识别里程余额、定级航段与分批到期时间…")
                        .font(.headline)
                    Button("取消") {
                        parseTask?.cancel()
                        parseTask = nil
                        isAnalyzing = false
                    }
                    .buttonStyle(.bordered)
                    .keyboardShortcut(.cancelAction)
                    .padding(.top, 4)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("粘贴航司 App 里程截图或账单文字")
                            .font(.subheadline.weight(.medium))
                        Spacer()
                        Button {
                            pasteFromClipboard()
                        } label: {
                            Label("读取剪贴板", systemImage: "doc.on.clipboard")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Button {
                            chooseImageFiles()
                        } label: {
                            Label("选择截图", systemImage: "photo")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        if !imageURLs.isEmpty {
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 8) {
                                    ForEach(imageURLs, id: \.self) { url in
                                        ZStack(alignment: .topTrailing) {
                                            if let img = NSImage(contentsOf: url) {
                                                Image(nsImage: img)
                                                    .resizable()
                                                    .scaledToFill()
                                                    .frame(width: 84, height: 84)
                                                    .clipShape(RoundedRectangle(cornerRadius: 8))
                                            }
                                            Button {
                                                imageURLs.removeAll(where: { $0 == url })
                                            } label: {
                                                Image(systemName: "xmark.circle.fill")
                                                    .symbolRenderingMode(.palette)
                                                    .foregroundStyle(.white, .black.opacity(0.65))
                                            }
                                            .buttonStyle(.plain)
                                            .offset(x: 4, y: -4)
                                        }
                                        .padding(.top, 4)
                                        .padding(.trailing, 6)
                                    }
                                }
                            }
                        }

                        ZStack(alignment: .topLeading) {
                            if inputText.isEmpty && imageURLs.isEmpty {
                                Text("例如粘贴“当前可用里程 58,200 公里，2026年12月31日到期 4,500 公里”，或直接拖入航司 App 里程截图…")
                                    .font(.callout)
                                    .foregroundStyle(.tertiary)
                                    .padding(.top, 6)
                                    .padding(.leading, 4)
                                    .allowsHitTesting(false)
                            }
                            TextEditor(text: $inputText)
                                .font(.callout)
                                .scrollContentBackground(.hidden)
                                .frame(minHeight: imageURLs.isEmpty ? 130 : 70)
                        }
                    }
                    .padding(10)
                    .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10)
                            .strokeBorder(
                                isDropTargeted ? Color.accentColor : Color.primary.opacity(0.12),
                                lineWidth: isDropTargeted ? 2 : 1
                            )
                    )
                    .onDrop(of: [.fileURL, .image, .plainText], isTargeted: $isDropTargeted) { providers in
                        handleDrop(providers: providers)
                    }

                    if let errorMessage {
                        Text(errorMessage)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }

                    Spacer()

                    HStack {
                        Spacer()
                        Button("取消") { dismiss() }
                            .buttonStyle(.bordered)
                            .keyboardShortcut(.cancelAction)
                        Button("识别并更新余额") {
                            runMileageParse()
                        }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                        .disabled(inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && imageURLs.isEmpty)
                    }
                }
                .padding(20)
            }
        }
        .frame(minWidth: 460, idealWidth: 500, minHeight: 380, idealHeight: 430)
        .onAppear {
            let pasteboard = NSPasteboard.general
            if let image = NSImage(pasteboard: pasteboard), let url = store.persistTempImage(image) {
                if !imageURLs.contains(url) { imageURLs.append(url) }
            }
        }
        .onDisappear {
            parseTask?.cancel()
            parseTask = nil
        }
    }

    private func runMileageParse() {
        parseTask?.cancel()
        isAnalyzing = true
        errorMessage = nil
        let text = inputText
        let urls = imageURLs
        parseTask = Task {
            let res = await store.analyzeAndApplyMileageFromInput(
                accountID: account.id,
                text: text,
                imageURLs: urls
            )
            guard !Task.isCancelled else { return }
            isAnalyzing = false
            parseTask = nil
            if res != nil {
                dismiss()
            } else {
                errorMessage = "未能从内容中识别出里程余额或到期批次，请补充清晰截图或更完整的账单文字。"
            }
        }
    }

    private func pasteFromClipboard() {
        let pb = NSPasteboard.general
        var pastedAny = false
        if let image = NSImage(pasteboard: pb), let url = store.persistTempImage(image) {
            if !imageURLs.contains(url) { imageURLs.append(url) }
            pastedAny = true
        }
        if let str = pb.string(forType: .string), !str.isEmpty {
            inputText = inputText.isEmpty ? str : "\(inputText)\n\(str)"
            pastedAny = true
        }
        errorMessage = pastedAny ? nil : "剪贴板中没有可用的图片或文本。"
    }

    private func chooseImageFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.image]
        if panel.runModal() == .OK {
            for url in panel.urls where !imageURLs.contains(url) {
                imageURLs.append(url)
            }
            errorMessage = nil
        }
    }

    private func handleDrop(providers: [NSItemProvider]) -> Bool {
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                    guard let data = item as? Data,
                          let url = URL(dataRepresentation: data, relativeTo: nil) else { return }
                    Task { @MainActor in
                        let ext = url.pathExtension.lowercased()
                        if ["png", "jpg", "jpeg", "heic", "webp", "tiff", "gif"].contains(ext) {
                            if !imageURLs.contains(url) { imageURLs.append(url) }
                            errorMessage = nil
                        } else if ["txt", "md"].contains(ext), let text = try? String(contentsOf: url, encoding: .utf8) {
                            inputText = inputText.isEmpty ? text : "\(inputText)\n\(text)"
                            errorMessage = nil
                        }
                    }
                }
            } else if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in
                    guard let data else { return }
                    Task { @MainActor in
                        if let image = NSImage(data: data), let url = store.persistTempImage(image) {
                            if !imageURLs.contains(url) { imageURLs.append(url) }
                            errorMessage = nil
                        }
                    }
                }
            } else if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
                provider.loadItem(forTypeIdentifier: UTType.plainText.identifier, options: nil) { item, _ in
                    let resolvedText: String?
                    if let text = item as? String {
                        resolvedText = text
                    } else if let data = item as? Data {
                        resolvedText = String(data: data, encoding: .utf8)
                    } else {
                        resolvedText = nil
                    }
                    guard let resolvedText, !resolvedText.isEmpty else { return }
                    Task { @MainActor in
                        inputText = inputText.isEmpty ? resolvedText : "\(inputText)\n\(resolvedText)"
                        errorMessage = nil
                    }
                }
            }
        }
        return true
    }
}
