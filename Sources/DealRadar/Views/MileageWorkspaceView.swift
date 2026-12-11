import AppKit
import DealRadarCore
import SwiftUI
import UniformTypeIdentifiers
import WebKit

// MARK: - macOS Content Column: Airline Mileage Account List

struct MileageListView: View {
    @Bindable var store: DealStore
    @State private var showAddSheet = false

    var body: some View {
        VStack(spacing: 0) {
            if !store.mileageAccounts.isEmpty {
                summaryStrip
                Divider().opacity(0.5)
            }

            if store.mileageAccounts.isEmpty {
                ContentUnavailableView {
                    Label("开始追踪航司里程", systemImage: "airplane.circle")
                } description: {
                    Text("支持国内三大航 + 吉祥航空（及任意常旅客计划），结合官网本机登录抓取、官方短信入账与 App 截图核对，统一监控余额与分批过期时间。")
                } actions: {
                    Button("一键添加三大航 + 吉祥") {
                        store.seedDomesticFourAirlines()
                    }
                    .buttonStyle(.glassProminent)

                    Button("自定义添加航司") {
                        showAddSheet = true
                    }
                    .buttonStyle(.glass)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(store.mileageAccounts, selection: $store.selectedMileageAccountID) { account in
                    MileageAccountRow(
                        account: account,
                        isRefreshing: store.refreshingMileageAccountID == account.id
                    )
                    .tag(account.id)
                    .contextMenu {
                        Button("静默刷新官网余额") {
                            Task { await store.silentRefreshMileageAccount(account.id) }
                        }
                        Divider()
                        Button("移除该航司", role: .destructive) {
                            store.deleteMileageAccount(account.id)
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
    }

    private var summaryStrip: some View {
        let total = NumberFormatter.localizedString(from: NSNumber(value: store.totalTrackedMiles.rounded()), number: .decimal)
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

                if account.sessionStatus == .active {
                    Circle().fill(Color.green).frame(width: 6, height: 6)
                    Text("已连官网")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                } else if account.sessionStatus == .expired {
                    Circle().fill(Color.orange).frame(width: 6, height: 6)
                    Text("需重登")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                }

                Spacer(minLength: 4)

                if let next = nextBatch {
                    let days = next.daysUntilExpiry()
                    let tint: Color = days <= 30 ? .red : (days <= 90 ? .orange : .secondary)
                    Text(days <= 0 ? "已到期" : "\(days)天后过期 \(Int(next.milesAmount.rounded()))")
                        .font(.caption2.weight(.medium))
                        .monospacedDigit()
                        .foregroundStyle(tint)
                        .lineLimit(1)
                }
            }
        }
        .padding(.vertical, 4)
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
        }
        .sheet(isPresented: $showWebScraperSheet) {
            AirlineWebScraperSheet(store: store, account: account)
        }
        .sheet(isPresented: $showScreenshotImportSheet) {
            MileageSnapshotImportSheet(store: store, account: account)
        }
    }

    private var headerCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                IssuerBrandBadge(issuerName: account.issuerName, domain: .airline, size: 40)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text(account.issuerName)
                            .font(.title2.weight(.bold))
                        Text(account.programName)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.secondary)
                        if !account.tierName.isEmpty {
                            Text(account.tierName)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Color.accentColor)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 2)
                                .background(Color.accentColor.opacity(0.14), in: Capsule())
                        }
                    }
                    HStack(spacing: 10) {
                        if !account.memberNumberMasked.isEmpty {
                            Text("卡号 \(account.memberNumberMasked)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                        Text("\(account.expiryPolicy.displayName)\(account.expiryMonths > 0 ? "（\(account.expiryMonths) 个月）" : "")")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text("· 会话：\(account.sessionStatus.displayName)")
                            .font(.caption)
                            .foregroundStyle(account.sessionStatus == .active ? .green : (account.sessionStatus == .expired ? .orange : .secondary))
                    }
                }
                Spacer()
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
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("当前可用余额")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    Text(account.formattedBalance())
                        .font(.system(size: 32, weight: .bold, design: .rounded))
                        .monospacedDigit()
                }
                Spacer()
                if let asOf = derived.verifiedAsOf {
                    Text("上次核对：\(asOf.formatted(date: .abbreviated, time: .shortened))")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
            }

            if !account.events.isEmpty {
                Text(derived.formattedBreakdown(unitLabel: account.unitLabel))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            let savedCredential = KeychainService.loadAirlineCredential(for: account.issuerName)
            let hasDirectAPI = savedCredential?.hasDirectAPIEndpoints == true
            FlowLayout(spacing: 8) {
                Button {
                    showWebScraperSheet = true
                } label: {
                    Label(
                        hasDirectAPI ? "重新登录 / 更新接口" : (account.sessionStatus == .active ? "打开官网页核对" : "登录并提取 Token"),
                        systemImage: hasDirectAPI ? "key.fill" : "safari"
                    )
                }
                .buttonStyle(.glassProminent)
                .controlSize(.small)

                if account.preset?.mileagePageURL != nil || hasDirectAPI {
                    Button {
                        Task { await store.silentRefreshMileageAccount(account.id) }
                    } label: {
                        HStack(spacing: 5) {
                            if isRefreshing {
                                ProgressView().controlSize(.mini)
                            } else {
                                Image(systemName: hasDirectAPI ? "bolt.horizontal.circle" : "arrow.clockwise")
                            }
                            Text(isRefreshing ? "刷新中…" : (hasDirectAPI ? "直连 API 刷新（\(savedCredential?.endpoints.count ?? 0)接口）" : "一键静默刷新"))
                        }
                    }
                    .buttonStyle(.glass)
                    .controlSize(.small)
                    .disabled(isRefreshing)
                }

                Button {
                    showScreenshotImportSheet = true
                } label: {
                    Label("粘贴截图 / 文本核对", systemImage: "photo.badge.checkmark")
                }
                .buttonStyle(.glass)
                .controlSize(.small)

                Button {
                    manualMode = 0
                    manualAmountText = account.currentBalance > 0 ? String(format: "%.0f", account.currentBalance) : ""
                    manualNoteText = ""
                    showManualPopover = true
                } label: {
                    Label("手动校准 / 记一笔", systemImage: "plus.forwardslash.minus")
                }
                .buttonStyle(.glass)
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
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("进行中的航司活动（\(campaigns.count)）", systemImage: "airplane.departure")
                    .font(.headline)
                Spacer()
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

                            HStack(spacing: 8) {
                                if row.progressUnit == .count {
                                    Button {
                                        store.addCampaignProgressDelta(
                                            row.id,
                                            delta: 1,
                                            note: "实飞 +1 航段"
                                        )
                                    } label: {
                                        Label("+1 航段", systemImage: "plus.circle.fill")
                                    }
                                    .buttonStyle(.glassProminent)
                                    .controlSize(.mini)
                                }

                                if row.progressUnit == .points, let gain = pendingGain, gain > 0 {
                                    Button {
                                        store.creditRecentAPIGainToCampaign(accountID: account.id, dealID: row.id)
                                    } label: {
                                        Label("计入本次 API 新增 +\(account.formattedBalance(gain))", systemImage: "bolt.horizontal.circle.fill")
                                    }
                                    .buttonStyle(.glassProminent)
                                    .controlSize(.mini)
                                }

                                Button("查看详情与进度账本") {
                                    store.navigateToAirlineCampaign(row.id)
                                }
                                .buttonStyle(.glass)
                                .controlSize(.mini)

                                Spacer()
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
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("分批到期明细")
                    .font(.headline)
                Spacer()
                Button {
                    batchMilesText = ""
                    batchNoteText = ""
                    batchExpireDate = Calendar.current.date(byAdding: .month, value: 3, to: Date()) ?? Date()
                    showAddBatchPopover = true
                } label: {
                    Label("添加过期批次", systemImage: "calendar.badge.plus")
                }
                .buttonStyle(.glass)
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
                                }
                                .buttonStyle(.plain)
                                .foregroundStyle(.green)
                                .help("标为已处理 / 已消耗")

                                Button {
                                    store.deleteMileageBatch(accountID: account.id, batchID: batch.id)
                                } label: {
                                    Image(systemName: "trash")
                                }
                                .buttonStyle(.plain)
                                .foregroundStyle(.tertiary)
                                .help("删除该批次")
                            }
                        }
                        .padding(12)
                        .background(.quaternary.opacity(0.30), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                }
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
            TextField(manualMode == 0 ? "当前可用\(account.unitLabel)" : "增减\(account.unitLabel)（扣减填负数）", text: $manualAmountText)
                .textFieldStyle(.roundedBorder)
            TextField("备注（如 CA1831 航班入账 / 信用卡转分）", text: $manualNoteText)
                .textFieldStyle(.roundedBorder)
            HStack {
                Spacer()
                Button("取消") { showManualPopover = false }
                    .buttonStyle(.glass)
                Button("保存") {
                    guard let val = parsed else { return }
                    if manualMode == 0 {
                        store.recordMileageCheckpoint(accountID: account.id, balance: max(0, val), source: .manual, note: manualNoteText, sourceLabel: "手动校准")
                    } else {
                        store.addMileageDelta(accountID: account.id, signedDelta: val, note: manualNoteText)
                    }
                    showManualPopover = false
                }
                .buttonStyle(.glassProminent)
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
                    .buttonStyle(.glass)
                Button("添加") {
                    guard let val = parsed, val > 0 else { return }
                    store.saveMileageExpiryBatch(accountID: account.id, expireDate: batchExpireDate, milesAmount: val, note: batchNoteText)
                    showAddBatchPopover = false
                }
                .buttonStyle(.glassProminent)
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
    @State private var currentURLString: String = ""
    @State private var isLoadingPage: Bool = false
    @State private var isExtracting: Bool = false
    @State private var capturedSnapshot: ParsedMileageSnapshot?
    @State private var capturedCredential: AirlineAuthSessionCredential?
    @State private var editableBalanceText: String = ""
    @State private var editableTierText: String = ""
    @State private var statusMessage: String = "请先在下方官网页面完成扫码或验证码登录，进入「我的里程 / 积分查询」页后点击右上角「提取 Token 与里程」。"

    var body: some View {
        VStack(spacing: 0) {
            // Top bar
            HStack(spacing: 10) {
                IssuerBrandBadge(issuerName: account.issuerName, domain: .airline, size: 24)
                VStack(alignment: .leading, spacing: 1) {
                    Text("\(account.issuerName) · \(account.programName)")
                        .font(.headline)
                    Text(currentURLString.isEmpty ? (account.preset?.portalURLString ?? "") : currentURLString)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer()

                Button {
                    webViewHolder.webView?.goBack()
                } label: {
                    Image(systemName: "chevron.left")
                }
                .buttonStyle(.glass)
                .controlSize(.small)

                Button {
                    webViewHolder.webView?.reload()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.glass)
                .controlSize(.small)

                Button {
                    Task { await captureCurrentPage() }
                } label: {
                    HStack(spacing: 5) {
                        if isExtracting {
                            ProgressView().controlSize(.mini)
                        } else {
                            Image(systemName: "doc.text.viewfinder")
                        }
                        Text(isExtracting ? "正在解析…" : "抓取当前页里程")
                    }
                }
                .buttonStyle(.glassProminent)
                .controlSize(.small)
                .disabled(isExtracting)

                Button("关闭") { dismiss() }
                    .buttonStyle(.glass)
                    .controlSize(.small)
            }
            .padding(12)

            Divider()

            // Status / preview bar
            if let snapshot = capturedSnapshot {
                HStack(spacing: 12) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    Text("识别余额：")
                        .font(.caption.weight(.medium))
                    TextField("余额", text: $editableBalanceText)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 110)
                        .monospacedDigit()
                    Text(account.unitLabel)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if !snapshot.expiringBatches.isEmpty {
                        Text("· 识别到 \(snapshot.expiringBatches.count) 批到期明细")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.orange)
                    }
                    if let cred = capturedCredential, cred.hasDirectAPIEndpoints {
                        Label("已提取 \(cred.endpoints.count) 个 API · \(cred.cookies.count) Cookie", systemImage: "key.fill")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("确认入账并保存 Token") {
                        commitCapturedSnapshot(snapshot)
                    }
                    .buttonStyle(.glassProminent)
                    .controlSize(.small)
                    .disabled(Double(editableBalanceText.replacingOccurrences(of: ",", with: "")) == nil)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(Color.green.opacity(0.08))
            } else {
                HStack(spacing: 8) {
                    if isLoadingPage {
                        ProgressView().controlSize(.mini)
                    } else {
                        Image(systemName: "lock.shield")
                            .foregroundStyle(Color.accentColor)
                    }
                    Text(statusMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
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
                                statusMessage = "已复制实时脱敏接口结构（不含任何 Cookie、Token、余额或个人卡号），可直接发给助手适配。"
                            } else if let diag = AirlineMileageAPIClient.sanitizedAPIDiagnostic(for: account.issuerName) {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(diag, forType: .string)
                                statusMessage = "已复制已保存的脱敏接口结构。"
                            }
                        }
                    }
                    .buttonStyle(.borderless)
                    .font(.caption)
                    .foregroundStyle(Color.accentColor)
                    Button("清除凭证与 Cookie") {
                        Task {
                            await AirlineWebScraper.clearSession(for: account.issuerName)
                            AirlineWebScraper.clearLastCapturedURL(for: account.id)
                            capturedCredential = nil
                            try? await store.repository.updateMileageSessionStatus(accountID: account.id, status: .unlinked)
                            if let portal = account.preset?.mileagePageURL ?? account.preset?.portalURL {
                                webViewHolder.webView?.load(URLRequest(url: portal))
                            } else {
                                webViewHolder.webView?.reload()
                            }
                            statusMessage = "已清除本机 Keychain 凭证与 Cookie，请重新登录。"
                        }
                    }
                    .buttonStyle(.borderless)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(.quaternary.opacity(0.3))
            }

            Divider()

            AirlineEmbeddedWebView(
                issuerName: account.issuerName,
                initialURL: AirlineWebScraper.preferredTargetURL(for: account) ?? URL(string: "https://ffp.airchina.com.cn/")!,
                holder: webViewHolder,
                currentURLString: $currentURLString,
                isLoading: $isLoadingPage
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 920, minHeight: 680)
    }

    private func captureCurrentPage() async {
        guard let webView = webViewHolder.webView else { return }
        isExtracting = true
        defer { isExtracting = false }

        let payload = await AirlineWebScraper.extractPayload(from: webView, issuerName: account.issuerName)
        capturedCredential = payload.capturedCredential
        let snapshot = await store.aiAnalyzer.analyzeMileageSnapshot(
            account: account,
            text: payload.visibleText,
            interceptedJSONBlobs: payload.interceptedJSONBlobs,
            settings: store.settings
        )
        if snapshot.hasUsefulData {
            capturedSnapshot = snapshot
            editableBalanceText = snapshot.availableBalance.map { String(format: "%.0f", $0) } ?? ""
            editableTierText = snapshot.tierName ?? account.tierName
            if let cred = payload.capturedCredential, cred.hasDirectAPIEndpoints {
                statusMessage = "已识别余额并提取 \(cred.endpoints.count) 个官方 API 与本地凭证，确认后后续将直接调 API 刷新。"
            } else {
                statusMessage = "已识别页面余额，请核对上方数字后点击「确认入账并保存 Token」。"
            }
        } else {
            let epCount = payload.capturedCredential?.endpoints.count ?? 0
            statusMessage = "当前页未检测到可用里程余额（捕获接口 \(payload.interceptedJSONBlobs.count) 条，有效端点 \(epCount) 个）。请切换到航司「我的里程 / 积分明细」页后再点一次。"
        }
    }

    private func commitCapturedSnapshot(_ snapshot: ParsedMileageSnapshot) {
        let cleaned = editableBalanceText.replacingOccurrences(of: ",", with: "").trimmingCharacters(in: .whitespaces)
        guard let val = Double(cleaned) else { return }
        AirlineWebScraper.saveLastCapturedURL(webViewHolder.webView?.url, for: account.id)
        if let cred = capturedCredential {
            try? KeychainService.saveAirlineCredential(cred, for: account.issuerName)
        }
        let hasDirectAPI = capturedCredential?.hasDirectAPIEndpoints == true
        store.recordMileageCheckpoint(
            accountID: account.id,
            balance: max(0, val),
            asOf: Date(),
            source: .webview,
            tierName: editableTierText.isEmpty ? snapshot.tierName : editableTierText,
            memberNumberMasked: snapshot.memberNumberMasked,
            expiringBatches: snapshot.expiringBatches,
            replaceBatchesFromSameSource: !snapshot.expiringBatches.isEmpty,
            note: snapshot.summaryNote.isEmpty ? (hasDirectAPI ? "登录提取 Token 并核对" : "官网会话核对") : snapshot.summaryNote,
            sourceLabel: hasDirectAPI ? "Token / API 核对" : "官网会话抓取"
        )
        dismiss()
    }
}

@MainActor
private final class WebViewHolder {
    weak var webView: WKWebView?
}

private struct AirlineEmbeddedWebView: NSViewRepresentable {
    let issuerName: String
    let initialURL: URL
    let holder: WebViewHolder
    @Binding var currentURLString: String
    @Binding var isLoading: Bool

    func makeCoordinator() -> Coordinator {
        Coordinator(currentURLString: $currentURLString, isLoading: $isLoading)
    }

    func makeNSView(context: Context) -> WKWebView {
        let config = AirlineWebScraper.makeConfiguration(for: issuerName)
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.customUserAgent = AirlineWebScraper.desktopSafariUserAgent
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        holder.webView = webView
        webView.load(URLRequest(url: initialURL))
        return webView
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        @Binding var currentURLString: String
        @Binding var isLoading: Bool

        init(currentURLString: Binding<String>, isLoading: Binding<Bool>) {
            _currentURLString = currentURLString
            _isLoading = isLoading
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            isLoading = true
            currentURLString = webView.url?.absoluteString ?? ""
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            isLoading = false
            currentURLString = webView.url?.absoluteString ?? ""
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            let nsError = error as NSError
            if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled { return }
            isLoading = false
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            let nsError = error as NSError
            if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled { return }
            isLoading = false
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

// MARK: - Add Airline Account Sheet & Screenshot Import Sheet

private struct AddMileageAccountSheet: View {
    @Bindable var store: DealStore
    @Environment(\.dismiss) private var dismiss

    @State private var customIssuer = ""
    @State private var customProgram = ""
    @State private var customUnit = "里程"
    @State private var customPolicy: MileageExpiryPolicy = .fixedPerBatch
    @State private var customMonths = 36
    @State private var customBalanceText = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("添加航司里程账户")
                    .font(.headline)
                Spacer()
                Button("关闭") { dismiss() }
                    .buttonStyle(.glass)
                    .controlSize(.small)
            }

            GroupBox("快速添加常用航司") {
                VStack(alignment: .leading, spacing: 8) {
                    Button {
                        store.seedDomesticFourAirlines()
                        dismiss()
                    } label: {
                        Label("一键添加国内三大航 + 吉祥航空", systemImage: "sparkles")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.glassProminent)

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
                            let initial = Double(customBalanceText.replacingOccurrences(of: ",", with: "")) ?? 0
                            store.addCustomMileageAccount(
                                issuerName: customIssuer,
                                programName: customProgram,
                                unitLabel: customUnit,
                                policy: customPolicy,
                                expiryMonths: customPolicy == .never ? 0 : customMonths,
                                initialBalance: max(0, initial)
                            )
                            dismiss()
                        }
                        .buttonStyle(.glassProminent)
                        .disabled(customIssuer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
                .textFieldStyle(.roundedBorder)
                .padding(.top, 4)
            }
        }
        .padding(18)
        .frame(width: 540)
    }
}

private struct MileageSnapshotImportSheet: View {
    @Bindable var store: DealStore
    let account: MileageAccount
    @Environment(\.dismiss) private var dismiss

    @State private var inputText = ""
    @State private var imageURLs: [URL] = []
    @State private var isAnalyzing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                IssuerBrandBadge(issuerName: account.issuerName, domain: .airline, size: 22)
                Text("粘贴截图或文本核对 · \(account.issuerName)")
                    .font(.headline)
                Spacer()
                Button("关闭") { dismiss() }
                    .buttonStyle(.glass)
                    .controlSize(.small)
            }

            Text("粘贴航司 App「我的里程 / 过期明细」截图，或直接粘贴短信 / 邮件账单文字，本地自动识别可用余额与分批到期时间。")
                .font(.caption)
                .foregroundStyle(.secondary)

            TextEditor(text: $inputText)
                .font(.body)
                .frame(minHeight: 110)
                .padding(6)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.primary.opacity(0.10)))

            HStack(spacing: 8) {
                Button("粘贴剪贴板图片") {
                    pasteClipboardImage()
                }
                .buttonStyle(.glass)
                .controlSize(.small)

                if !imageURLs.isEmpty {
                    Text("已附加 \(imageURLs.count) 张截图")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Button {
                    Task {
                        isAnalyzing = true
                        defer { isAnalyzing = false }
                        let res = await store.analyzeAndApplyMileageFromInput(
                            accountID: account.id,
                            text: inputText,
                            imageURLs: imageURLs
                        )
                        if res != nil {
                            dismiss()
                        }
                    }
                } label: {
                    HStack(spacing: 6) {
                        if isAnalyzing { ProgressView().controlSize(.mini) }
                        Text(isAnalyzing ? "正在识别…" : "识别并更新余额")
                    }
                }
                .buttonStyle(.glassProminent)
                .disabled(isAnalyzing || (inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && imageURLs.isEmpty))
            }
        }
        .padding(18)
        .frame(width: 480)
    }

    private func pasteClipboardImage() {
        let pb = NSPasteboard.general
        if let img = pb.readObjects(forClasses: [NSImage.self])?.first as? NSImage,
           let tiff = img.tiffRepresentation,
           let rep = NSBitmapImageRep(data: tiff),
           let data = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.85]) {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("mileage-paste-\(UUID().uuidString).jpg")
            try? data.write(to: url)
            imageURLs.append(url)
        } else if let str = pb.string(forType: .string), !str.isEmpty {
            inputText = str
        }
    }
}
