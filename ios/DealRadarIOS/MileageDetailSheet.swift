import DealRadarCore
import PhotosUI
import SwiftUI

struct IOSMileageTab: View {
    @Bindable var store: IOSDealStore
    @State private var selectedAccountID: UUID?
    @State private var showAddSheet = false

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
                                    if !account.tierName.isEmpty {
                                        Text(account.tierName)
                                            .font(.caption2.weight(.medium))
                                            .foregroundStyle(Color.accentColor)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 1)
                                            .background(Color.accentColor.opacity(0.14), in: Capsule())
                                    }
                                }
                                Text(account.programName)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            VStack(alignment: .trailing, spacing: 3) {
                                Text(account.formattedBalance())
                                    .font(.subheadline.weight(.bold))
                                    .monospacedDigit()
                                    .foregroundStyle(.primary)
                                if let next = nextBatch {
                                    let days = next.daysUntilExpiry()
                                    let tint: Color = days <= 30 ? .red : (days <= 90 ? .orange : .secondary)
                                    Text(days <= 0 ? "已到期" : "\(days)天后过期")
                                        .font(.caption2.weight(.medium))
                                        .foregroundStyle(tint)
                                }
                            }
                        }
                        .padding(.vertical, 3)
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button("移除", role: .destructive) {
                            store.deleteMileageAccount(account.id)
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
                }
            }
            .sheet(isPresented: Binding(
                get: { selectedAccountID != nil },
                set: { if !$0 { selectedAccountID = nil } }
            )) {
                if let id = selectedAccountID,
                   let account = store.mileageAccounts.first(where: { $0.id == id }) {
                    IOSMileageDetailSheet(store: store, account: account)
                }
            }
            .sheet(isPresented: $showAddSheet) {
                IOSAddMileageSheet(store: store)
                    .presentationDetents([.medium, .large])
            }
        }
    }
}

private struct IOSMileageDetailSheet: View {
    @Bindable var store: IOSDealStore
    let account: MileageAccount
    @Environment(\.dismiss) private var dismiss

    @State private var inputMode: Int = 0 // 0 = exact balance, 1 = delta
    @State private var amountText: String = ""
    @State private var noteText: String = ""
    @State private var selectedPhotoItem: PhotosPickerItem?
    @State private var isAnalyzingPhoto = false

    @State private var showAddBatch = false
    @State private var batchDate = Calendar.current.date(byAdding: .month, value: 3, to: Date()) ?? Date()
    @State private var batchMilesText = ""

    var body: some View {
        let liveAccount = store.mileageAccounts.first(where: { $0.id == account.id }) ?? account
        let batches = liveAccount.effectiveExpiryBatches()

        NavigationStack {
            List {
                Section {
                    HStack(spacing: 12) {
                        IssuerBrandBadge(issuerName: liveAccount.issuerName, domain: .airline, size: 36)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("\(liveAccount.issuerName) · \(liveAccount.programName)")
                                .font(.headline)
                            Text("\(liveAccount.expiryPolicy.displayName)\(liveAccount.expiryMonths > 0 ? "（\(liveAccount.expiryMonths) 个月）" : "")")
                                .font(.caption)
                                .foregroundStyle(.secondary)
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
                            Text(liveAccount.derivedBalance.formattedBreakdown(unitLabel: liveAccount.unitLabel))
                                .font(.caption)
                                .foregroundStyle(.secondary)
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
                        TextField(inputMode == 0 ? "当前可用\(liveAccount.unitLabel)" : "变动数量（扣减填负）", text: $amountText)
                            .keyboardType(.numbersAndPunctuation)
                            .textFieldStyle(.roundedBorder)
                        Button("保存") {
                            let cleaned = amountText.replacingOccurrences(of: ",", with: "").trimmingCharacters(in: .whitespaces)
                            guard let val = Double(cleaned) else { return }
                            if inputMode == 0 {
                                store.recordMileageCheckpoint(accountID: liveAccount.id, balance: max(0, val), note: noteText)
                            } else {
                                store.addMileageDelta(accountID: liveAccount.id, signedDelta: val, note: noteText)
                            }
                            amountText = ""
                            noteText = ""
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(Double(amountText.replacingOccurrences(of: ",", with: "").trimmingCharacters(in: .whitespaces)) == nil)
                    }

                    TextField("备注（如航班号 / 信用卡转分）", text: $noteText)
                        .font(.caption)

                    PhotosPicker(selection: $selectedPhotoItem, matching: .images) {
                        HStack {
                            Label(
                                isAnalyzingPhoto ? "正在识别截图…" : "选航司 App 里程截图自动核对",
                                systemImage: "photo.badge.checkmark"
                            )
                            if isAnalyzingPhoto {
                                Spacer()
                                ProgressView()
                            }
                        }
                    }
                    .disabled(isAnalyzingPhoto)
                }

                let airlineCampaigns = store.activeCampaignSummaries.filter { row in
                    guard row.domain == .airline else { return false }
                    let rowCanonical = IssuerRegistry.matchKnownIssuer(rawIssuer: row.issuerName)?.canonicalName ?? row.issuerName
                    let accCanonical = IssuerRegistry.matchKnownIssuer(rawIssuer: liveAccount.issuerName)?.canonicalName ?? liveAccount.issuerName
                    return rowCanonical == accCanonical
                }
                if !airlineCampaigns.isEmpty {
                    Section("进行中的航司活动") {
                        ForEach(airlineCampaigns) { row in
                            VStack(alignment: .leading, spacing: 6) {
                                Text(row.title)
                                    .font(.subheadline.weight(.semibold))
                                if !row.benefitSummary.isEmpty {
                                    Text("奖励：\(row.benefitSummary)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                if row.effectiveTarget > 0, (row.progressUnit ?? .checklist) != .checklist {
                                    HStack(spacing: 8) {
                                        ProgressView(value: row.progressFraction)
                                        Text(row.progressSummaryText)
                                            .font(.caption2.monospacedDigit())
                                            .foregroundStyle(.secondary)
                                    }
                                }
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
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(batch.expireDate.formatted(date: .abbreviated, time: .omitted))
                                        .font(.subheadline.weight(.semibold))
                                        .monospacedDigit()
                                    Text(days <= 0 ? "已到期" : "剩余 \(days) 天 · \(batch.source.displayName)")
                                        .font(.caption2)
                                        .foregroundStyle(tint)
                                }
                                Spacer()
                                Text(liveAccount.formattedBalance(batch.milesAmount))
                                    .font(.subheadline.weight(.bold))
                                    .monospacedDigit()
                                    .foregroundStyle(days <= 90 ? tint : .primary)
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
            }
            .navigationTitle(liveAccount.issuerName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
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
                    }
                }
            }
            .sheet(isPresented: $showAddBatch) {
                NavigationStack {
                    Form {
                        DatePicker("到期日期", selection: $batchDate, displayedComponents: [.date])
                        TextField("数量（\(liveAccount.unitLabel)）", text: $batchMilesText)
                            .keyboardType(.decimalPad)
                    }
                    .navigationTitle("添加过期批次")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("取消") { showAddBatch = false }
                        }
                        ToolbarItem(placement: .confirmationAction) {
                            Button("保存") {
                                if let val = Double(batchMilesText.replacingOccurrences(of: ",", with: "")), val > 0 {
                                    store.saveMileageExpiryBatch(accountID: liveAccount.id, expireDate: batchDate, milesAmount: val)
                                    batchMilesText = ""
                                    showAddBatch = false
                                }
                            }
                            .disabled((Double(batchMilesText.replacingOccurrences(of: ",", with: "")) ?? 0) <= 0)
                        }
                    }
                }
                .presentationDetents([.medium])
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
