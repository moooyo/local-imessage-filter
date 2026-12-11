import DealRadarCore
import PhotosUI
import SwiftUI

struct IOSMileageTab: View {
    @Bindable var store: IOSDealStore
    @Binding var selectedAccountID: UUID?
    @State private var showAddSheet = false
    @State private var pendingDeleteAccount: MileageAccount?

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
                        let exp90 = store.totalMilesExpiringWithin90Days
                        if exp90 > 0 {
                            LabeledContent("90 天内即将过期") {
                                Text(NumberFormatter.localizedString(from: NSNumber(value: exp90.rounded()), number: .decimal))
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.orange)
                                    .monospacedDigit()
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
                                Text(account.programName)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 8)
                            VStack(alignment: .trailing, spacing: 3) {
                                Text(account.formattedBalance())
                                    .font(.subheadline.weight(.bold))
                                    .monospacedDigit()
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                if let next = nextBatch {
                                    let days = next.daysUntilExpiry()
                                    let tint: Color = days <= 30 ? .red : (days <= 90 ? .orange : .secondary)
                                    let expiryLabel = days < 0 ? "已到期" : (days == 0 ? "今日到期" : "\(days)天后过期")
                                    Text(expiryLabel)
                                        .font(.caption2.weight(.medium))
                                        .foregroundStyle(tint)
                                        .lineLimit(1)
                                }
                            }
                            .layoutPriority(1)
                        }
                        .padding(.vertical, 3)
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
                            store.seedDomesticFourAirlines()
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
            }
            .navigationTitle("航司里程")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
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
    @FocusState private var isInputFocused: Bool

    @State private var showAllEvents = false

    @State private var showAddBatch = false
    @State private var batchDate = Calendar.current.date(byAdding: .month, value: 3, to: Date()) ?? Date()
    @State private var batchMilesText = ""
    @FocusState private var isBatchMilesFocused: Bool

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
                                    .foregroundStyle(.secondary)
                                if !liveAccount.memberNumberMasked.isEmpty {
                                    Text("会员号 \(liveAccount.memberNumberMasked)")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .monospacedDigit()
                                }
                            }
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            Text("当前可用余额")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text(liveAccount.formattedBalance())
                                .font(.title.bold())
                                .monospacedDigit()
                            if !liveAccount.events.isEmpty {
                                Text(derived.formattedBreakdown(unitLabel: liveAccount.unitLabel))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            if let verifiedAsOf = liveAccount.verifiedAsOf {
                                Text("上次核对：\(verifiedAsOf.formatted(date: .abbreviated, time: .shortened))")
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                            }
                        }

                        if let tip = liveAccount.preset?.keepAliveTip, !tip.isEmpty {
                            Text(tip)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    Section("更新余额") {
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
                            .focused($isInputFocused)
                            .textFieldStyle(.roundedBorder)

                            Button("保存") {
                                guard let val = parsedAmountInput, isAmountInputValid else { return }
                                isInputFocused = false
                                if inputMode == 0 {
                                    store.recordMileageCheckpoint(accountID: liveAccount.id, balance: val, note: noteText)
                                } else {
                                    store.addMileageDelta(accountID: liveAccount.id, signedDelta: val, note: noteText)
                                }
                                amountText = ""
                                noteText = ""
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(!isAmountInputValid)
                        }

                        TextField("备注（如航班号 / 信用卡转分）", text: $noteText)
                            .font(.caption)
                            .focused($isInputFocused)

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
                                        Button {
                                            store.addCampaignProgressDelta(row.id, delta: 1, note: "实飞 +1 航段")
                                        } label: {
                                            Label("+1 航段", systemImage: "airplane.departure")
                                                .font(.caption.weight(.medium))
                                        }
                                        .buttonStyle(.borderedProminent)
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
                                            .foregroundStyle(tint)
                                    }
                                    Spacer()
                                    Text(liveAccount.formattedBalance(batch.milesAmount))
                                        .font(.subheadline.weight(.bold))
                                        .monospacedDigit()
                                        .foregroundStyle(days <= 90 ? tint : .primary)
                                        .layoutPriority(1)
                                }
                                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                    if batch.source != .derivedRolling {
                                        Button("删除", role: .destructive) {
                                            store.deleteMileageBatch(accountID: liveAccount.id, batchID: batch.id)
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
                        Button("关闭") { dismiss() }
                    }
                    ToolbarItemGroup(placement: .keyboard) {
                        Spacer()
                        Button("完成") {
                            isInputFocused = false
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
                .sheet(isPresented: $showAddBatch) {
                    NavigationStack {
                        Form {
                            DatePicker("到期日期", selection: $batchDate, displayedComponents: [.date])
                            TextField("数量（\(liveAccount.unitLabel)）", text: $batchMilesText)
                                .keyboardType(.decimalPad)
                                .focused($isBatchMilesFocused)
                        }
                        .scrollDismissesKeyboard(.interactively)
                        .navigationTitle("添加过期批次")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("取消") {
                                    isBatchMilesFocused = false
                                    showAddBatch = false
                                }
                            }
                            ToolbarItem(placement: .confirmationAction) {
                                Button("保存") {
                                    guard let val = parsedBatchMiles else { return }
                                    isBatchMilesFocused = false
                                    store.saveMileageExpiryBatch(accountID: liveAccount.id, expireDate: batchDate, milesAmount: val)
                                    batchMilesText = ""
                                    showAddBatch = false
                                }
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
                            Button("关闭") { dismiss() }
                        }
                    }
            }
        }
        .overlay(alignment: .bottom) {
            Group {
                if let toast = store.toastMessage {
                    Text(toast)
                        .font(.footnote.weight(.medium))
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                        .background(.ultraThinMaterial, in: Capsule())
                        .shadow(color: .black.opacity(0.12), radius: 8, y: 3)
                        .padding(.horizontal, 16)
                        .padding(.bottom, 20)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .allowsHitTesting(false)
            .animation(.snappy, value: store.toastMessage)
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
                        }
                        .disabled(added)
                    }
                }
            }
            .navigationTitle("添加航司里程")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
    }
}
