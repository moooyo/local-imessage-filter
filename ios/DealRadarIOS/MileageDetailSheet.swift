import DealRadarCore
import DealRadarWebIngestion
import PhotosUI
import SwiftUI
import UIKit
import WebKit

struct IOSMileageTab: View {
    @Bindable var store: IOSDealStore
    @Binding var selectedAccountID: UUID?
    @State private var showAddSheet = false
    @State private var pendingDeleteAccount: MileageAccount?
    @State private var quickLoginAccount: MileageAccount?
    @State private var quickEditAccount: MileageAccount?

    var body: some View {
        NavigationStack {
            List {
                if !store.mileageAccounts.isEmpty {
                    Section {
                        LabeledContent("总追踪里程 / 积分") {
                            Text(NumberFormatter.localizedString(from: NSNumber(value: store.totalTrackedMiles.rounded()), number: .decimal))
                                .font(.headline)
                                .monospacedDigit()
                        }
                        if store.totalTrackedSegments > 0 {
                            let segs = store.totalTrackedSegments
                            let segStr = abs(segs.rounded() - segs) < 0.05 ? "\(Int(segs.rounded())) 航段" : String(format: "%.1f 航段", segs)
                            LabeledContent("总定级航段") {
                                Text(segStr)
                                    .font(.subheadline.weight(.semibold))
                                    .monospacedDigit()
                            }
                        }
                        let exp90 = store.totalMilesExpiringWithin90Days
                        if exp90 > 0 {
                            LabeledContent("90 天内即将过期") {
                                Text(NumberFormatter.localizedString(from: NSNumber(value: exp90.rounded()), number: .decimal))
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.orange)
                                    .monospacedDigit()
                            }
                        } else {
                            LabeledContent("到期风险") {
                                Label("近期无过期风险", systemImage: "checkmark.shield.fill")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(.green)
                            }
                        }
                    }
                }

                ForEach(store.mileageAccounts) { account in
                    let nextBatch = account.nextExpiryBatch()
                    Button {
                        selectedAccountID = account.id
                    } label: {
                        HStack(spacing: 10) {
                            IssuerBrandBadge(issuerName: account.issuerName, domain: .airline, size: 28)
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 6) {
                                    Text(account.issuerName)
                                        .font(.body.weight(.semibold))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    if !account.tierName.isEmpty {
                                        Text(account.tierName)
                                            .font(.caption2.weight(.medium))
                                            .foregroundStyle(Color.accentColor)
                                            .lineLimit(1)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 1)
                                            .background(Color.accentColor.opacity(0.14), in: Capsule())
                                    }
                                }
                                Text(account.qualifyingSegments > 0
                                     ? "\(account.programName) · \(account.formattedSegments())"
                                     : account.programName)
                                    .font(.caption)
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                if account.sessionStatus == .active && store.directAPIEndpointCount(for: account.issuerName) > 0 {
                                    HStack(spacing: 4) {
                                        Circle().fill(Color.green).frame(width: 6, height: 6)
                                        Text("已连官网")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                } else if account.sessionStatus == .expired {
                                    HStack(spacing: 4) {
                                        Circle().fill(Color.orange).frame(width: 6, height: 6)
                                        Text("需重登")
                                            .font(.caption2)
                                            .foregroundStyle(.orange)
                                    }
                                }
                            }
                            Spacer(minLength: 8)
                            VStack(alignment: .trailing, spacing: 3) {
                                if store.refreshingMileageAccountID == account.id {
                                    ProgressView()
                                        .controlSize(.small)
                                } else {
                                    Text(account.formattedBalance())
                                        .font(.subheadline.weight(.bold))
                                        .monospacedDigit()
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                }
                                if let next = nextBatch {
                                    let days = next.daysUntilExpiry()
                                    let tint: Color = days <= 30 ? .red : (days <= 90 ? .orange : .secondary)
                                    let expiryLabel = days < 0 ? "已到期" : (days == 0 ? "今日到期" : "\(days)天后过期")
                                    Text(expiryLabel)
                                        .font(.caption2.weight(.medium))
                                        .monospacedDigit()
                                        .foregroundStyle(tint)
                                        .lineLimit(1)
                                }
                            }
                            .layoutPriority(1)
                        }
                        .padding(.vertical, 3)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        if store.directAPIEndpointCount(for: account.issuerName) > 0 {
                            Button("直连 API 刷新", systemImage: "bolt.horizontal.circle") {
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                Task { await store.silentRefreshMileageAccount(account.id) }
                            }
                            .disabled(store.refreshingMileageAccountID == account.id || store.isBatchRefreshingMileage)
                        }
                        Button("登录 / 续签 Token", systemImage: "key.fill") {
                            quickLoginAccount = account
                        }
                        Button("编辑账户", systemImage: "pencil") {
                            quickEditAccount = account
                        }
                        Divider()
                        Button("移除该航司", systemImage: "trash", role: .destructive) {
                            pendingDeleteAccount = account
                        }
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button("移除", role: .destructive) {
                            pendingDeleteAccount = account
                        }
                    }
                }
            }
            .overlay {
                if store.mileageAccounts.isEmpty {
                    ContentUnavailableView {
                        Label("暂无航司里程账户", systemImage: "airplane.circle")
                    } description: {
                        Text("一键添加国内三大航 + 吉祥航空，拍照/截屏核对里程余额并追踪到期提醒。")
                    } actions: {
                        Button("一键添加三大航 + 吉祥") {
                            UINotificationFeedbackGenerator().notificationOccurred(.success)
                            store.seedDomesticFourAirlines()
                        }
                        .buttonStyle(.glassProminent)

                        Button("自定义添加航司") {
                            showAddSheet = true
                        }
                        .buttonStyle(.bordered)
                    }
                }
            }
            .refreshable {
                await store.onAppActive()
                if store.linkedMileageAccountCount > 0 {
                    await store.refreshAllLinkedMileageAccounts(onlyDue: false, showToastFeedback: true)
                }
            }
            .navigationTitle("航司里程")
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if store.linkedMileageAccountCount > 0 {
                        Button {
                            Task {
                                await store.refreshAllLinkedMileageAccounts(onlyDue: false, showToastFeedback: true)
                            }
                        } label: {
                            if store.isBatchRefreshingMileage {
                                ProgressView()
                            } else {
                                Image(systemName: "arrow.triangle.2.circlepath")
                            }
                        }
                        .disabled(store.isBatchRefreshingMileage)
                        .accessibilityLabel("批量直连刷新航司里程")
                    }

                    Button {
                        showAddSheet = true
                    } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel("添加航司里程")
                }
            }
            .sheet(isPresented: $showAddSheet) {
                IOSAddMileageSheet(store: store)
                    .presentationDetents([.medium, .large])
            }
            .sheet(item: $quickLoginAccount) { account in
                IOSAirlineWebLoginSheet(store: store, account: account)
            }
            .sheet(item: $quickEditAccount) { account in
                IOSEditMileageAccountSheet(store: store, account: account)
            }
            .confirmationDialog(
                "确认删除？",
                isPresented: Binding(
                    get: { pendingDeleteAccount != nil },
                    set: { if !$0 { pendingDeleteAccount = nil } }
                ),
                titleVisibility: .visible,
                presenting: pendingDeleteAccount
            ) { account in
                Button("移除「\(account.issuerName)」", role: .destructive) {
                    if selectedAccountID == account.id {
                        selectedAccountID = nil
                    }
                    store.deleteMileageAccount(account.id)
                    pendingDeleteAccount = nil
                }
                Button("取消", role: .cancel) {
                    pendingDeleteAccount = nil
                }
            } message: { account in
                Text("移除后将从所有设备同步删除「\(account.issuerName)」里程账本。")
            }
        }
    }
}

private enum MileageBalanceField: Hashable {
    case amount
    case note
}

struct IOSMileageDetailSheet: View {
    @Bindable var store: IOSDealStore
    let accountID: UUID
    let onInspectDeal: (UUID) -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var inputMode: Int = 0 // 0 = exact balance, 1 = delta
    @State private var amountText: String = ""
    @State private var noteText: String = ""
    @State private var selectedPhotoItem: PhotosPickerItem?
    @State private var isAnalyzingPhoto = false
    @FocusState private var focusedBalanceField: MileageBalanceField?

    @State private var showAllEvents = false
    @State private var showWebLoginSheet = false
    @State private var showEditAccountSheet = false

    @State private var showAddBatch = false
    @State private var batchDate = Calendar.current.date(byAdding: .month, value: 3, to: Date()) ?? Date()
    @State private var batchMilesText = ""
    @FocusState private var isBatchMilesFocused: Bool
    @State private var pendingDeleteBatch: MileageExpiryBatch?

    private var parsedAmountInput: Double? {
        let cleaned = amountText
            .replacingOccurrences(of: ",", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return Double(cleaned)
    }

    private var isAmountInputValid: Bool {
        guard let val = parsedAmountInput else { return false }
        return inputMode == 0 ? val >= 0 : val != 0
    }

    private var parsedBatchMiles: Double? {
        let cleaned = batchMilesText
            .replacingOccurrences(of: ",", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let val = Double(cleaned), val > 0 else { return nil }
        return val
    }

    var body: some View {
        NavigationStack {
            if let liveAccount = store.mileageAccounts.first(where: { $0.id == accountID }) {
                let batches = liveAccount.effectiveExpiryBatches()
                let derived = liveAccount.derivedBalance

                List {
                    Section {
                        HStack(spacing: 12) {
                            IssuerBrandBadge(issuerName: liveAccount.issuerName, domain: .airline, size: 36)
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 6) {
                                    Text("\(liveAccount.issuerName) · \(liveAccount.programName)")
                                        .font(.headline)
                                        .lineLimit(1)
                                    if !liveAccount.tierName.isEmpty {
                                        Text(liveAccount.tierName)
                                            .font(.caption2.weight(.semibold))
                                            .foregroundStyle(Color.accentColor)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 1.5)
                                            .background(Color.accentColor.opacity(0.14), in: Capsule())
                                            .fixedSize()
                                    }
                                }
                                Text("\(liveAccount.expiryPolicy.displayName)\(liveAccount.expiryMonths > 0 ? "（\(liveAccount.expiryMonths) 个月）" : "")")
                                    .font(.caption)
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                                if !liveAccount.memberNumberMasked.isEmpty {
                                    Text("会员号 \(liveAccount.memberNumberMasked)")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .monospacedDigit()
                                }
                            }
                        }

                        VStack(alignment: .leading, spacing: 6) {
                            HStack(alignment: .top, spacing: 20) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("当前可用余额")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    Text(liveAccount.formattedBalance())
                                        .font(.title2.bold())
                                        .monospacedDigit()
                                }
                                Divider().frame(height: 38)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("定级航段")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    Text(liveAccount.formattedSegments())
                                        .font(.title3.bold())
                                        .monospacedDigit()
                                    if liveAccount.qualifyingMiles > 0 {
                                        Text(liveAccount.formattedQualifyingMiles())
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                            .monospacedDigit()
                                    }
                                }
                            }
                            if !liveAccount.events.isEmpty {
                                Text(derived.formattedBreakdown(unitLabel: liveAccount.unitLabel))
                                    .font(.caption)
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                            }
                            if let verifiedAsOf = liveAccount.verifiedAsOf {
                                Text("上次核对：\(verifiedAsOf.formatted(date: .abbreviated, time: .shortened))")
                                    .font(.caption2)
                                    .monospacedDigit()
                                    .foregroundStyle(.tertiary)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                        .contextMenu {
                            Button("复制可用余额", systemImage: "doc.on.doc") {
                                let balance = liveAccount.formattedBalance()
                                UIPasteboard.general.string = balance
                                store.showToast("已复制：\(balance)")
                            }
                            if liveAccount.qualifyingSegments > 0 {
                                Button("复制定级航段", systemImage: "airplane") {
                                    let segments = liveAccount.formattedSegments()
                                    UIPasteboard.general.string = segments
                                    store.showToast("已复制：\(segments)")
                                }
                            }
                            if !liveAccount.memberNumberMasked.isEmpty {
                                Button("复制会员号", systemImage: "person.text.rectangle") {
                                    UIPasteboard.general.string = liveAccount.memberNumberMasked
                                    store.showToast("已复制：\(liveAccount.memberNumberMasked)")
                                }
                            }
                        }

                        if !liveAccount.notes.isEmpty {
                            Label(liveAccount.notes, systemImage: "note.text")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        if let tip = liveAccount.preset?.keepAliveTip, !tip.isEmpty {
                            Text(tip)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    Section("直连 API 同步") {
                        let endpointCount = store.directAPIEndpointCount(for: liveAccount.issuerName)
                        let hasDirectAPI = endpointCount > 0
                        let isRefreshing = store.refreshingMileageAccountID == liveAccount.id

                        if hasDirectAPI {
                            Button {
                                Task { await store.silentRefreshMileageAccount(liveAccount.id) }
                            } label: {
                                HStack(spacing: 8) {
                                    if isRefreshing {
                                        ProgressView()
                                            .controlSize(.small)
                                    } else {
                                        Image(systemName: "bolt.horizontal.circle")
                                    }
                                    Text(isRefreshing ? "正在直连 API 刷新…" : "直连 API 刷新（\(endpointCount) 接口）")
                                        .font(.subheadline.weight(.semibold))
                                        .monospacedDigit()
                                }
                                .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.glassProminent)
                            .disabled(isRefreshing)

                            Button {
                                showWebLoginSheet = true
                            } label: {
                                Label("重新登录 / 续签 Token", systemImage: "key.fill")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.glass)
                        } else {
                            Button {
                                showWebLoginSheet = true
                            } label: {
                                Label("登录官网提取 Token", systemImage: "key.fill")
                                    .font(.subheadline.weight(.semibold))
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.glassProminent)
                        }
                    }

                    Section("更新余额") {
                        let commitBalanceUpdate: () -> Void = {
                            guard let val = parsedAmountInput, isAmountInputValid else {
                                focusedBalanceField = nil
                                return
                            }
                            focusedBalanceField = nil
                            if inputMode == 0 {
                                store.recordMileageCheckpoint(accountID: liveAccount.id, balance: val, note: noteText)
                            } else {
                                store.addMileageDelta(accountID: liveAccount.id, signedDelta: val, note: noteText)
                            }
                            amountText = ""
                            noteText = ""
                        }

                        Picker("方式", selection: $inputMode) {
                            Text("设为准确余额").tag(0)
                            Text("记一笔 (+/-)").tag(1)
                        }
                        .pickerStyle(.segmented)

                        HStack {
                            TextField(
                                inputMode == 0 ? "当前可用\(liveAccount.unitLabel)" : "变动数量（扣减填负）",
                                text: $amountText
                            )
                            .keyboardType(inputMode == 0 ? .decimalPad : .numbersAndPunctuation)
                            .submitLabel(.done)
                            .focused($focusedBalanceField, equals: .amount)
                            .textFieldStyle(.roundedBorder)
                            .onSubmit(commitBalanceUpdate)

                            Button("保存", action: commitBalanceUpdate)
                                .buttonStyle(.borderedProminent)
                                .buttonBorderShape(.capsule)
                                .disabled(!isAmountInputValid)
                        }

                        TextField("备注（如航班号 / 信用卡转分）", text: $noteText)
                            .font(.caption)
                            .submitLabel(.done)
                            .focused($focusedBalanceField, equals: .note)
                            .onSubmit(commitBalanceUpdate)

                        let analyzing = isAnalyzingPhoto
                        PhotosPicker(selection: $selectedPhotoItem, matching: .images) {
                            HStack {
                                Label(
                                    analyzing ? "正在识别截图…" : "选航司 App 里程截图自动核对",
                                    systemImage: "photo.badge.checkmark"
                                )
                                if analyzing {
                                    Spacer()
                                    ProgressView()
                                }
                            }
                        }
                        .disabled(analyzing)
                    }

                    let airlineCampaigns = store.activeAirlineCampaigns.filter { row in
                        let rowCanonical = IssuerRegistry.matchKnownIssuer(rawIssuer: row.issuerName)?.canonicalName ?? row.issuerName
                        let accCanonical = IssuerRegistry.matchKnownIssuer(rawIssuer: liveAccount.issuerName)?.canonicalName ?? liveAccount.issuerName
                        return rowCanonical == accCanonical
                    }
                    if !airlineCampaigns.isEmpty {
                        Section("进行中的航司活动") {
                            ForEach(airlineCampaigns) { row in
                                VStack(alignment: .leading, spacing: 6) {
                                    Button {
                                        onInspectDeal(row.id)
                                    } label: {
                                        HStack(alignment: .top, spacing: 8) {
                                            VStack(alignment: .leading, spacing: 4) {
                                                Text(row.title)
                                                    .font(.subheadline.weight(.semibold))
                                                    .foregroundStyle(.primary)
                                                    .multilineTextAlignment(.leading)
                                                if !row.benefitSummary.isEmpty {
                                                    Text("奖励：\(row.benefitSummary)")
                                                        .font(.caption)
                                                        .foregroundStyle(.secondary)
                                                        .lineLimit(2)
                                                }
                                                if row.effectiveTarget > 0, (row.progressUnit ?? .checklist) != .checklist {
                                                    HStack(spacing: 8) {
                                                        ProgressView(value: row.progressFraction)
                                                        Text(row.progressSummaryText)
                                                            .font(.caption2.monospacedDigit())
                                                            .foregroundStyle(.secondary)
                                                    }
                                                }
                                            }
                                            Spacer(minLength: 4)
                                            Image(systemName: "chevron.right")
                                                .font(.caption2.weight(.semibold))
                                                .foregroundStyle(.tertiary)
                                                .padding(.top, 3)
                                        }
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)

                                    if row.progressUnit == .count {
                                        if let segGain = store.recentAPISegmentGainByAccountID[liveAccount.id], segGain > 0 {
                                            Button {
                                                store.creditRecentAPISegmentsToCampaign(accountID: liveAccount.id, dealID: row.id)
                                            } label: {
                                                Label("计入本次 API 新增 +\(liveAccount.formattedSegments(segGain))", systemImage: "bolt.horizontal.circle.fill")
                                                    .font(.caption.weight(.medium))
                                                    .monospacedDigit()
                                            }
                                            .buttonStyle(.borderedProminent)
                                            .buttonBorderShape(.capsule)
                                            .controlSize(.mini)
                                        }

                                        Button {
                                            store.addCampaignProgressDelta(row.id, delta: 1, note: "实飞 +1 航段")
                                        } label: {
                                            Label("+1 航段", systemImage: "airplane.departure")
                                                .font(.caption.weight(.medium))
                                        }
                                        .buttonStyle(.borderedProminent)
                                        .buttonBorderShape(.capsule)
                                        .controlSize(.mini)
                                    }

                                    if row.progressUnit == .points,
                                       let gain = store.recentAPIMileageGainByAccountID[liveAccount.id],
                                       gain > 0 {
                                        Button {
                                            store.creditRecentAPIGainToCampaign(accountID: liveAccount.id, dealID: row.id)
                                        } label: {
                                            Label("计入本次 API 新增 +\(liveAccount.formattedBalance(gain))", systemImage: "bolt.horizontal.circle.fill")
                                                .font(.caption.weight(.medium))
                                                .monospacedDigit()
                                        }
                                        .buttonStyle(.borderedProminent)
                                        .buttonBorderShape(.capsule)
                                        .controlSize(.mini)
                                    }
                                }
                                .padding(.vertical, 2)
                            }
                        }
                    }

                    Section {
                        if batches.isEmpty {
                            Text("暂无即将过期的里程批次")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        } else {
                            ForEach(batches) { batch in
                                let days = batch.daysUntilExpiry()
                                let tint: Color = days <= 30 ? .red : (days <= 90 ? .orange : .secondary)
                                let expiryText = days < 0 ? "已到期" : (days == 0 ? "今日到期" : "剩余 \(days) 天")
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(batch.expireDate.formatted(date: .abbreviated, time: .omitted))
                                            .font(.subheadline.weight(.semibold))
                                            .monospacedDigit()
                                        Text("\(expiryText) · \(batch.source.displayName)")
                                            .font(.caption2)
                                            .monospacedDigit()
                                            .foregroundStyle(tint)
                                    }
                                    Spacer()
                                    Text(liveAccount.formattedBalance(batch.milesAmount))
                                        .font(.subheadline.weight(.bold))
                                        .monospacedDigit()
                                        .foregroundStyle(days <= 90 ? tint : .primary)
                                        .layoutPriority(1)
                                }
                                .contentShape(Rectangle())
                                .contextMenu {
                                    if batch.source != .derivedRolling {
                                        Button("标为已处理", systemImage: "checkmark.circle.fill") {
                                            store.setMileageBatchResolved(accountID: liveAccount.id, batchID: batch.id, isResolved: true)
                                        }
                                        Divider()
                                        Button("删除", systemImage: "trash", role: .destructive) {
                                            pendingDeleteBatch = batch
                                        }
                                    }
                                }
                                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                    if batch.source != .derivedRolling {
                                        Button("删除", role: .destructive) {
                                            pendingDeleteBatch = batch
                                        }
                                        Button("已处理") {
                                            store.setMileageBatchResolved(accountID: liveAccount.id, batchID: batch.id, isResolved: true)
                                        }
                                        .tint(.green)
                                    }
                                }
                            }
                        }

                        Button {
                            showAddBatch = true
                        } label: {
                            Label("手动添加过期批次", systemImage: "calendar.badge.plus")
                        }
                    } header: {
                        Text("分批到期明细")
                    }

                    if !liveAccount.events.isEmpty {
                        let collapsedLimit = 3
                        let needsCollapse = liveAccount.events.count > collapsedLimit
                        let visibleEvents = (showAllEvents || !needsCollapse)
                            ? liveAccount.events
                            : Array(liveAccount.events.prefix(collapsedLimit))

                        Section("里程变动记录（\(liveAccount.events.count)）") {
                            ForEach(visibleEvents) { event in
                                let isSuperseded = derived.supersededDeltaIDs.contains(event.id)
                                let isActiveCheckpoint = derived.activeCheckpointID == event.id
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack(spacing: 6) {
                                        Text(event.sourceLabel)
                                            .font(.caption2.weight(.medium))
                                            .foregroundStyle(.secondary)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(Color.secondary.opacity(0.12), in: Capsule())

                                        if event.kind == .checkpoint, let value = event.authoritativeValue {
                                            Text("核对 \(liveAccount.formattedBalance(value))")
                                                .font(.subheadline.weight(.semibold))
                                                .monospacedDigit()
                                                .strikethrough(event.isExcluded)
                                        } else if let delta = event.signedDelta {
                                            let prefix = delta >= 0 ? "+" : "-"
                                            Text("\(prefix)\(liveAccount.formattedBalance(abs(delta)))")
                                                .font(.subheadline.weight(.semibold))
                                                .monospacedDigit()
                                                .foregroundStyle(delta < 0 ? .orange : .primary)
                                                .strikethrough(event.isExcluded)
                                        }

                                        Spacer()

                                        if isActiveCheckpoint {
                                            Text("当前基准")
                                                .font(.caption2.weight(.semibold))
                                                .foregroundStyle(Color.accentColor)
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 2)
                                                .background(Color.accentColor.opacity(0.14), in: Capsule())
                                        } else if isSuperseded {
                                            Text("已包含于快照")
                                                .font(.caption2)
                                                .foregroundStyle(.tertiary)
                                        } else if event.isExcluded {
                                            Text("已排除")
                                                .font(.caption2)
                                                .foregroundStyle(.orange)
                                        }
                                    }

                                    HStack(spacing: 6) {
                                        Text(event.effectiveAt, format: .dateTime.month().day().hour().minute())
                                            .font(.caption2)
                                            .monospacedDigit()
                                            .foregroundStyle(.tertiary)
                                        if !event.note.isEmpty {
                                            Text("· \(event.note)")
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                        }
                                    }
                                }
                                .opacity(event.isExcluded || isSuperseded ? 0.55 : 1.0)
                                .contentShape(Rectangle())
                                .contextMenu {
                                    Button(
                                        event.isExcluded ? "恢复计入" : "排除此条流水",
                                        systemImage: event.isExcluded ? "arrow.uturn.backward" : "minus.circle"
                                    ) {
                                        store.setMileageEventExcluded(
                                            accountID: liveAccount.id,
                                            eventID: event.id,
                                            isExcluded: !event.isExcluded
                                        )
                                    }
                                }
                                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                    Button(event.isExcluded ? "恢复" : "排除") {
                                        store.setMileageEventExcluded(
                                            accountID: liveAccount.id,
                                            eventID: event.id,
                                            isExcluded: !event.isExcluded
                                        )
                                    }
                                    .tint(event.isExcluded ? .blue : .orange)
                                }
                            }

                            if needsCollapse {
                                Button {
                                    withAnimation(.snappy) {
                                        showAllEvents.toggle()
                                    }
                                } label: {
                                    HStack {
                                        Spacer()
                                        Label(
                                            showAllEvents ? "收起记录" : "展开全部 \(liveAccount.events.count) 条记录",
                                            systemImage: showAllEvents ? "chevron.up" : "chevron.down"
                                        )
                                        .font(.caption.weight(.medium))
                                        Spacer()
                                    }
                                }
                            }
                        }
                    }
                }
                .scrollDismissesKeyboard(.interactively)
                .navigationTitle(liveAccount.issuerName)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(role: .close) { dismiss() }
                    }
                    ToolbarItem(placement: .primaryAction) {
                        Button("编辑") {
                            showEditAccountSheet = true
                        }
                    }
                    ToolbarItemGroup(placement: .keyboard) {
                        Spacer()
                        Button("完成") {
                            focusedBalanceField = nil
                        }
                    }
                }
                .onChange(of: selectedPhotoItem) { _, newItem in
                    guard let newItem else { return }
                    Task {
                        isAnalyzingPhoto = true
                        defer {
                            isAnalyzingPhoto = false
                            selectedPhotoItem = nil
                        }
                        if let data = try? await newItem.loadTransferable(type: Data.self) {
                            await store.updateMileageFromPhotoData(accountID: liveAccount.id, imageData: data)
                        } else {
                            store.showToast("无法读取所选图片，请检查网络或重试")
                        }
                    }
                }
                .sheet(isPresented: $showEditAccountSheet) {
                    IOSEditMileageAccountSheet(store: store, account: liveAccount)
                }
                .sheet(isPresented: $showWebLoginSheet) {
                    IOSAirlineWebLoginSheet(store: store, account: liveAccount)
                }
                .confirmationDialog(
                    "确认删除过期批次？",
                    isPresented: Binding(
                        get: { pendingDeleteBatch != nil },
                        set: { if !$0 { pendingDeleteBatch = nil } }
                    ),
                    titleVisibility: .visible,
                    presenting: pendingDeleteBatch
                ) { batch in
                    Button("删除", role: .destructive) {
                        store.deleteMileageBatch(accountID: liveAccount.id, batchID: batch.id)
                        pendingDeleteBatch = nil
                    }
                    Button("取消", role: .cancel) {
                        pendingDeleteBatch = nil
                    }
                } message: { batch in
                    Text("删除 \(batch.expireDate.formatted(date: .abbreviated, time: .omitted)) 到期的 \(liveAccount.formattedBalance(batch.milesAmount)) 批次记录后将同步移除。")
                }
                .sheet(isPresented: $showAddBatch) {
                    let commitBatch: () -> Void = {
                        guard let val = parsedBatchMiles else {
                            isBatchMilesFocused = false
                            return
                        }
                        isBatchMilesFocused = false
                        store.saveMileageExpiryBatch(accountID: liveAccount.id, expireDate: batchDate, milesAmount: val)
                        batchMilesText = ""
                        showAddBatch = false
                    }
                    NavigationStack {
                        Form {
                            DatePicker("到期日期", selection: $batchDate, displayedComponents: [.date])
                            TextField("数量（\(liveAccount.unitLabel)）", text: $batchMilesText)
                                .keyboardType(.decimalPad)
                                .submitLabel(.done)
                                .focused($isBatchMilesFocused)
                                .onSubmit(commitBatch)
                        }
                        .scrollDismissesKeyboard(.interactively)
                        .navigationTitle("添加过期批次")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button(role: .close) {
                                    isBatchMilesFocused = false
                                    showAddBatch = false
                                }
                            }
                            ToolbarItem(placement: .confirmationAction) {
                                Button("保存", action: commitBatch)
                                    .buttonStyle(.glassProminent)
                                    .disabled(parsedBatchMiles == nil)
                            }
                            ToolbarItemGroup(placement: .keyboard) {
                                Spacer()
                                Button("完成") {
                                    isBatchMilesFocused = false
                                }
                            }
                        }
                    }
                    .presentationDetents([.medium])
                }
            } else {
                ContentUnavailableView("该航司账户已移除", systemImage: "airplane.circle")
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button(role: .close) { dismiss() }
                        }
                    }
            }
        }
        .iosFloatingToast(store.toastMessage)
    }
}

private enum EditMileageField: Hashable {
    case programName
    case unitLabel
    case tierName
    case memberNumber
    case qualifyingSegments
    case qualifyingMiles
    case notes
}

private struct IOSEditMileageAccountSheet: View {
    @Bindable var store: IOSDealStore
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
    @State private var notes: String
    @FocusState private var focusedField: EditMileageField?

    init(store: IOSDealStore, account: MileageAccount) {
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
        _notes = State(initialValue: account.notes)
    }

    private func parseNonNegativeDouble(_ text: String) -> (isValid: Bool, value: Double) {
        let cleaned = text
            .replacingOccurrences(of: ",", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.isEmpty { return (true, 0) }
        guard let value = Double(cleaned), value.isFinite, value >= 0 else { return (false, 0) }
        return (true, value)
    }

    var body: some View {
        let parsedSegments = parseNonNegativeDouble(qualifyingSegmentsText)
        let parsedMiles = parseNonNegativeDouble(qualifyingMilesText)
        let isValid = parsedSegments.isValid && parsedMiles.isValid

        NavigationStack {
            Form {
                Section("账户信息") {
                    TextField("计划名称（如 凤凰知音 / 东方万里行）", text: $programName)
                        .submitLabel(.next)
                        .focused($focusedField, equals: .programName)
                        .onSubmit { focusedField = .unitLabel }

                    TextField("单位（如 里程 / 积分 / 公里）", text: $unitLabel)
                        .submitLabel(.next)
                        .focused($focusedField, equals: .unitLabel)
                        .onSubmit { focusedField = .tierName }

                    TextField("会员等级（如 普卡 / 银卡 / 金卡）", text: $tierName)
                        .submitLabel(.next)
                        .focused($focusedField, equals: .tierName)
                        .onSubmit { focusedField = .memberNumber }

                    TextField("脱敏卡号（如 ****8848）", text: $memberNumberMasked)
                        .submitLabel(.next)
                        .focused($focusedField, equals: .memberNumber)
                        .onSubmit { focusedField = .qualifyingSegments }
                }

                Section("定级进度") {
                    TextField("定级航段（如 8 或 12.5）", text: $qualifyingSegmentsText)
                        .keyboardType(.decimalPad)
                        .submitLabel(.next)
                        .focused($focusedField, equals: .qualifyingSegments)
                        .onSubmit { focusedField = .qualifyingMiles }
                    if !parsedSegments.isValid {
                        Text("请输入有效的非负航段数")
                            .font(.caption2)
                            .foregroundStyle(.orange)
                    }

                    TextField("定级里程 / 升级积分（可选）", text: $qualifyingMilesText)
                        .keyboardType(.decimalPad)
                        .submitLabel(.next)
                        .focused($focusedField, equals: .qualifyingMiles)
                        .onSubmit { focusedField = .notes }
                    if !parsedMiles.isValid {
                        Text("请输入有效的非负定级里程")
                            .font(.caption2)
                            .foregroundStyle(.orange)
                    }
                }

                Section("过期规则") {
                    Picker("过期规则", selection: $expiryPolicy) {
                        ForEach(MileageExpiryPolicy.allCases) { policy in
                            Text(policy.displayName).tag(policy)
                        }
                    }

                    Stepper(value: $expiryMonths, in: 6...120, step: 6) {
                        Text("有效期 \(expiryMonths) 个月")
                            .monospacedDigit()
                    }
                    .disabled(expiryPolicy == .never)
                }

                Section("备注") {
                    TextField("备注（可选，如保级目标 / 关联信用卡）", text: $notes, axis: .vertical)
                        .lineLimit(2...4)
                        .submitLabel(.done)
                        .focused($focusedField, equals: .notes)
                        .onSubmit { focusedField = nil }
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("编辑「\(account.issuerName)」")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .close) {
                        focusedField = nil
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        guard isValid else { return }
                        focusedField = nil
                        store.updateMileageAccount(
                            accountID: account.id,
                            programName: programName,
                            unitLabel: unitLabel,
                            tierName: tierName,
                            memberNumberMasked: memberNumberMasked,
                            qualifyingSegments: parsedSegments.value,
                            qualifyingMiles: parsedMiles.value,
                            expiryPolicy: expiryPolicy,
                            expiryMonths: expiryPolicy == .never ? 0 : expiryMonths,
                            notes: notes
                        )
                        dismiss()
                    }
                    .buttonStyle(.glassProminent)
                    .disabled(!isValid)
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("完成") {
                        focusedField = nil
                    }
                }
            }
        }
    }
}

private struct IOSAddMileageSheet: View {
    @Bindable var store: IOSDealStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button {
                        store.seedDomesticFourAirlines()
                        dismiss()
                    } label: {
                        Label("一键添加国内三大航 + 吉祥航空", systemImage: "sparkles")
                    }
                }

                Section("选择常旅客计划") {
                    ForEach(AirlineMileageCatalog.presets) { preset in
                        let added = store.mileageAccounts.contains(where: { $0.issuerName == preset.issuerName })
                        Button {
                            store.addMileageAccount(from: preset)
                            dismiss()
                        } label: {
                            HStack(spacing: 10) {
                                IssuerBrandBadge(issuerName: preset.issuerName, domain: .airline, size: 24)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(preset.issuerName)
                                        .foregroundStyle(.primary)
                                    Text("\(preset.programName) · \(preset.expiryPolicy.displayName)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                if added {
                                    Image(systemName: "checkmark.circle.fill")
                                        .foregroundStyle(.green)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(added)
                    }
                }
            }
            .navigationTitle("添加航司里程")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .close) { dismiss() }
                }
            }
        }
    }
}

// MARK: - iOS Embedded Persistent WKWebView Login & Token Extractor Sheet

private struct WebBackHistoryItem: Identifiable, Equatable {
    let id: Int
    let backListIndex: Int
    let title: String
    let urlString: String

    var displayTitle: String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        if let host = URL(string: urlString)?.host, !host.isEmpty { return host }
        return urlString.isEmpty ? "上一页" : urlString
    }
}

private struct IOSAirlineWebLoginSheet: View {
    @Bindable var store: IOSDealStore
    let account: MileageAccount
    @Environment(\.dismiss) private var dismiss

    @State private var webViewHolder = IOSWebViewHolder()
    @State private var activeURL: URL?
    @State private var urlInputText: String = ""
    @State private var currentURLString: String = ""
    @State private var canGoBack: Bool = false
    @State private var backHistoryItems: [WebBackHistoryItem] = []
    @State private var isLoadingPage: Bool = false
    @State private var isExtracting: Bool = false
    @State private var useDesktopUserAgent: Bool = true
    @State private var showClearSessionConfirm: Bool = false
    @State private var statusMessage: String = "在下方官网完成登录并进入「我的里程 / 积分」页，再点击右上角「保存 Token」。"

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    TextField("输入航司官网 https:// 登录地址", text: $urlInputText)
                        .textFieldStyle(.roundedBorder)
                        .font(.caption)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                        .submitLabel(.go)
                        .onSubmit {
                            navigateToInputURL()
                        }

                    GlassEffectContainer(spacing: 6) {
                        HStack(spacing: 6) {
                            Menu {
                                ForEach(backHistoryItems) { item in
                                    Button {
                                        if let webView = webViewHolder.webView {
                                            let list = webView.backForwardList.backList
                                            if item.backListIndex >= 0,
                                               item.backListIndex < list.count,
                                               list[item.backListIndex].url.absoluteString == item.urlString {
                                                webView.go(to: list[item.backListIndex])
                                            } else if let matched = list.last(where: { $0.url.absoluteString == item.urlString }) {
                                                webView.go(to: matched)
                                            }
                                        }
                                    } label: {
                                        Text(item.displayTitle)
                                        if !item.urlString.isEmpty {
                                            Text(URL(string: item.urlString)?.host ?? item.urlString)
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
                            .accessibilityLabel("返回上一页")
                            .accessibilityHint("长按可选择历史页面")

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
                            .accessibilityLabel("刷新网页")
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)

                HStack(spacing: 8) {
                    if isLoadingPage || isExtracting {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Image(systemName: "key.horizontal.fill")
                            .foregroundStyle(Color.accentColor)
                            .font(.caption)
                    }
                    Text(statusMessage)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                    Spacer()
                    Menu {
                        Button(
                            useDesktopUserAgent ? "切换为移动版网页" : "切换为桌面版网页（推荐）",
                            systemImage: useDesktopUserAgent ? "iphone" : "desktopcomputer"
                        ) {
                            useDesktopUserAgent.toggle()
                            let targetUA = useDesktopUserAgent
                                ? AirlineWebScraper.desktopSafariUserAgent
                                : AirlineWebScraper.mobileSafariUserAgent
                            if let webView = webViewHolder.webView {
                                webView.customUserAgent = targetUA
                                webView.reload()
                            }
                            statusMessage = useDesktopUserAgent
                                ? "已切换为桌面版网页（更易捕获 PC 端 JSON 接口），正在刷新…"
                                : "已切换为移动版网页（适配竖屏浏览），正在刷新…"
                        }
                        Divider()
                        Button("复制脱敏接口结构", systemImage: "doc.on.doc") {
                            Task {
                                if let webView = webViewHolder.webView {
                                    let diag = await AirlineWebScraper.extractLiveRedactedDiagnostic(
                                        from: webView,
                                        issuerName: account.issuerName
                                    )
                                    UIPasteboard.general.string = diag
                                    statusMessage = "已复制脱敏接口结构（不含任何 Cookie、Token 或余额）。"
                                } else if let diag = AirlineMileageAPIClient.sanitizedAPIDiagnostic(for: account.issuerName) {
                                    UIPasteboard.general.string = diag
                                    statusMessage = "已复制已保存的脱敏接口结构。"
                                }
                            }
                        }
                        Button("清除本机凭证与 Cookie", systemImage: "trash", role: .destructive) {
                            showClearSessionConfirm = true
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .font(.callout)
                    }
                    .buttonStyle(.glass)
                    .controlSize(.small)
                    .accessibilityLabel("网页选项与切换桌面移动版")
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Color.secondary.opacity(0.08))

                Divider()

                if let initialURL = activeURL {
                    IOSAirlineEmbeddedWebView(
                        issuerName: account.issuerName,
                        initialURL: initialURL,
                        useDesktopUserAgent: useDesktopUserAgent,
                        holder: webViewHolder,
                        currentURLString: $currentURLString,
                        canGoBack: $canGoBack,
                        backHistoryItems: $backHistoryItems,
                        isLoading: $isLoadingPage
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ContentUnavailableView {
                        Label("请输入航司官网地址", systemImage: "globe")
                    } description: {
                        Text("请在上方地址栏输入「\(account.issuerName)」官网的 https:// 登录网址并前往。")
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .navigationTitle("\(account.issuerName)登录")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .close) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        Task { await saveTokenAndSyncAPI() }
                    } label: {
                        if isExtracting {
                            ProgressView()
                        } else {
                            Text("保存 Token")
                                .fontWeight(.semibold)
                        }
                    }
                    .buttonStyle(.glassProminent)
                    .disabled(isExtracting || activeURL == nil)
                }
            }
            .confirmationDialog(
                "确认清除本机凭证与 Cookie？",
                isPresented: $showClearSessionConfirm,
                titleVisibility: .visible
            ) {
                Button("清除凭证与 Cookie", role: .destructive) {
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
                            canGoBack = false
                            backHistoryItems = []
                        }
                        statusMessage = "已清除本机 Keychain 凭证与 Cookie，请重新登录。"
                    }
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("将删除本机保存的「\(account.issuerName)」直连 Token 与网页 Cookie，需重新登录官网。")
            }
            .onAppear {
                if let preferred = AirlineWebScraper.preferredTargetURL(for: account) {
                    activeURL = preferred
                    urlInputText = preferred.absoluteString
                }
            }
            .onChange(of: currentURLString) { _, newValue in
                if !newValue.isEmpty {
                    urlInputText = newValue
                }
            }
        }
    }

    private func navigateToInputURL() {
        let trimmed = urlInputText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let normalized = (trimmed.lowercased().hasPrefix("https://") || trimmed.lowercased().hasPrefix("http://"))
            ? trimmed
            : "https://\(trimmed)"
        guard let url = URL(string: normalized),
              url.scheme?.lowercased() == "https",
              let host = url.host,
              !host.isEmpty else {
            statusMessage = "请输入有效的 https:// 航司官网地址。"
            return
        }
        urlInputText = url.absoluteString
        statusMessage = "正在加载 \(host)，完成登录后点击右上角「保存 Token」。"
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
            statusMessage = "已保存本机凭证（\(cred.cookies.count) Cookie · 拦截 \(rawCount) 请求），请进入「我的里程」页后重试。"
            return
        }

        try? await store.repository.updateMileageSessionStatus(accountID: account.id, status: .active)
        statusMessage = "已保存 Token 与 \(effectiveCount) 个接口，正在直连 API 刷新…"
        let synced = await store.silentRefreshMileageAccount(account.id)
        if synced {
            dismiss()
        } else {
            statusMessage = "已保存 Token（\(effectiveCount) 接口），但直连 API 未能解析出数据。可在右上角菜单复制脱敏接口。"
        }
    }
}

@MainActor
private final class IOSWebViewHolder {
    weak var webView: WKWebView?
}

private struct IOSAirlineEmbeddedWebView: UIViewRepresentable {
    let issuerName: String
    let initialURL: URL
    let useDesktopUserAgent: Bool
    let holder: IOSWebViewHolder
    @Binding var currentURLString: String
    @Binding var canGoBack: Bool
    @Binding var backHistoryItems: [WebBackHistoryItem]
    @Binding var isLoading: Bool

    func makeCoordinator() -> Coordinator {
        Coordinator(
            currentURLString: $currentURLString,
            canGoBack: $canGoBack,
            backHistoryItems: $backHistoryItems,
            isLoading: $isLoading
        )
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = AirlineWebScraper.makeConfiguration(for: issuerName)
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.customUserAgent = useDesktopUserAgent
            ? AirlineWebScraper.desktopSafariUserAgent
            : AirlineWebScraper.mobileSafariUserAgent
        webView.allowsBackForwardNavigationGestures = true
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        context.coordinator.observe(webView)
        holder.webView = webView
        webView.load(URLRequest(url: initialURL))
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        let desiredUA = useDesktopUserAgent
            ? AirlineWebScraper.desktopSafariUserAgent
            : AirlineWebScraper.mobileSafariUserAgent
        if uiView.customUserAgent != desiredUA {
            uiView.customUserAgent = desiredUA
        }
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        @Binding var currentURLString: String
        @Binding var canGoBack: Bool
        @Binding var backHistoryItems: [WebBackHistoryItem]
        @Binding var isLoading: Bool
        private var canGoBackObservation: NSKeyValueObservation?
        private var urlObservation: NSKeyValueObservation?

        init(
            currentURLString: Binding<String>,
            canGoBack: Binding<Bool>,
            backHistoryItems: Binding<[WebBackHistoryItem]>,
            isLoading: Binding<Bool>
        ) {
            _currentURLString = currentURLString
            _canGoBack = canGoBack
            _backHistoryItems = backHistoryItems
            _isLoading = isLoading
        }

        func observe(_ webView: WKWebView) {
            canGoBackObservation = webView.observe(\.canGoBack, options: [.initial, .new]) { [weak self] view, _ in
                Task { @MainActor [weak self] in
                    self?.syncBackHistory(from: view)
                }
            }
            urlObservation = webView.observe(\.url, options: [.new]) { [weak self] view, _ in
                Task { @MainActor [weak self] in
                    self?.syncBackHistory(from: view)
                }
            }
        }

        private func syncBackHistory(from webView: WKWebView) {
            canGoBack = webView.canGoBack
            let items = webView.backForwardList.backList
                .enumerated()
                .reversed()
                .prefix(10)
                .map { idx, item in
                    WebBackHistoryItem(
                        id: idx,
                        backListIndex: idx,
                        title: item.title ?? "",
                        urlString: item.url.absoluteString
                    )
                }
            if backHistoryItems != items {
                backHistoryItems = items
            }
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            isLoading = true
            syncBackHistory(from: webView)
            currentURLString = webView.url?.absoluteString ?? ""
        }

        func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
            syncBackHistory(from: webView)
            currentURLString = webView.url?.absoluteString ?? ""
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            isLoading = false
            syncBackHistory(from: webView)
            currentURLString = webView.url?.absoluteString ?? ""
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
