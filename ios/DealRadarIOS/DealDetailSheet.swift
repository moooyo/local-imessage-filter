import DealRadarCore
import PhotosUI
import SwiftUI
import UIKit

struct DealDetailSheet: View {
    @Bindable var store: IOSDealStore
    let dealID: UUID
    var onSelectDeal: ((UUID) -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    @State private var progressInputMode: Int = 0 // 0 = add delta, 1 = set exact
    @State private var progressNumberText: String = ""
    @State private var progressNoteText: String = ""
    @State private var selectedPhotoItem: PhotosPickerItem?
    @State private var isUpdatingFromPhoto: Bool = false

    @State private var showAllPeriodEvents: Bool = false
    @State private var editingCutoffEvent: CampaignProgressEvent?
    @State private var cutoffPickerDate: Date = Date()

    @State private var showNextPeriodSheet: Bool = false
    @State private var cycleEarnedAmountText: String = ""
    @State private var cycleEarnedSummaryText: String = ""
    @State private var cycleNoteText: String = ""

    private var liveDeal: DealItem? {
        guard let detail = store.inspectedDealDetail, detail.deal.id == dealID else {
            return nil
        }
        return detail.deal
    }

    private var linkedRewards: [DealSummaryRow] {
        guard let detail = store.inspectedDealDetail, detail.deal.id == dealID else {
            return []
        }
        return detail.linkedRewards
    }

    var body: some View {
        NavigationStack {
            if let deal = liveDeal {
                List {
                    headerSection(for: deal)

                    if deal.offerKind == .campaign {
                        campaignProgressSection(for: deal)
                        campaignLedgerSection(for: deal)
                        campaignCyclesSection(for: deal)
                        linkedRewardsSection
                    }

                    if !deal.actionEntries.isEmpty {
                        redemptionSection(for: deal)
                    }

                    if !deal.imageFilePaths.isEmpty {
                        syncedImagesSection(for: deal)
                    }

                    if !deal.conditions.isEmpty {
                        Section("使用条件") {
                            ForEach(deal.conditions, id: \.self) { cond in
                                Text(cond)
                                    .font(.callout)
                            }
                        }
                    }

                    actionsSection(for: deal)
                }
                .navigationTitle(deal.offerKind.displayName)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("关闭") { dismiss() }
                    }
                }
                .onChange(of: selectedPhotoItem) { _, newItem in
                    guard let newItem else { return }
                    Task {
                        isUpdatingFromPhoto = true
                        defer {
                            isUpdatingFromPhoto = false
                            selectedPhotoItem = nil
                        }
                        if let data = try? await newItem.loadTransferable(type: Data.self) {
                            await store.updateCampaignProgressFromImageData(deal.id, imageData: data)
                        }
                    }
                }
                .sheet(item: $editingCutoffEvent) { event in
                    let tzID = deal.campaign?.timezoneID ?? CampaignCalendar.defaultTimeZoneID
                    cutoffAdjustmentSheet(for: deal.id, event: event, timezoneID: tzID)
                        .presentationDetents([.medium])
                }
                .sheet(isPresented: $showNextPeriodSheet) {
                    if let campaign = deal.campaign {
                        nextPeriodSheet(for: deal.id, campaign: campaign)
                            .presentationDetents([.medium])
                    }
                }
            } else if store.isLoadingInspectedDeal || store.inspectedDealID != dealID {
                ProgressView("加载详情…")
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("关闭") { dismiss() }
                        }
                    }
            } else {
                ContentUnavailableView("该优惠已删除", systemImage: "trash")
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("关闭") { dismiss() }
                        }
                    }
            }
        }
        .task(id: dealID) {
            if store.inspectedDealID != dealID {
                store.beginInspectingDeal(id: dealID)
            }
        }
    }

    @ViewBuilder
    private func headerSection(for deal: DealItem) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 6) {
                Text("\(deal.issuerName) · \(deal.domain.displayName)")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text(deal.title)
                    .font(.title3.weight(.semibold))
                if !deal.benefitSummary.isEmpty {
                    Text(deal.benefitSummary)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                if let expire = deal.expireTime {
                    Label(
                        "截止：\(expire.formatted(date: .abbreviated, time: .shortened))",
                        systemImage: "clock"
                    )
                    .font(.caption.weight(.medium))
                    .foregroundStyle(deal.isExpiringWithin48Hours() ? .orange : .secondary)
                }
            }
        }
    }

    @ViewBuilder
    private func campaignProgressSection(for deal: DealItem) -> some View {
        let campaign = deal.campaign ?? CampaignDetails(rewardDescription: deal.benefitSummary)
        let currentStage = deal.campaignLifecycle ?? .inProgress
        let derived = campaign.derivedProgress
        Section("活动进度") {
            Picker("阶段", selection: Binding(
                get: { currentStage },
                set: { store.updateCampaignLifecycle(deal.id, lifecycle: $0) }
            )) {
                ForEach(CampaignLifecycle.activeStages) { stage in
                    Text(stage.displayName).tag(stage)
                }
            }
            .pickerStyle(.segmented)

            if campaign.progressUnit != .checklist && campaign.effectiveTarget > 0 {
                let fraction = deal.campaignProgressFraction
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(deal.campaignProgressSummaryText)
                            .font(.headline)
                            .monospacedDigit()
                        Spacer()
                        Text("\(Int(fraction * 100))%")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(fraction >= 1 ? .green : Color.accentColor)
                            .monospacedDigit()
                    }
                    dualSegmentProgressBar(derived: derived, totalFraction: fraction)
                    if !campaign.progressEvents.isEmpty {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(derived.formattedBreakdown(unit: campaign.progressUnit))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            HStack(spacing: 8) {
                                if let asOf = derived.verifiedAsOf {
                                    Text("核对截至 \(asOf.formatted(date: .abbreviated, time: .shortened))")
                                        .font(.caption2)
                                        .foregroundStyle(.tertiary)
                                }
                                if derived.activeCheckpointID != nil && derived.estimatedDelta > 0.005 {
                                    Spacer()
                                    HStack(spacing: 6) {
                                        HStack(spacing: 3) {
                                            Circle().fill(Color.accentColor).frame(width: 6, height: 6)
                                            Text("已核对")
                                        }
                                        HStack(spacing: 3) {
                                            Circle().fill(Color.orange.opacity(0.85)).frame(width: 6, height: 6)
                                            Text("估算")
                                        }
                                    }
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            }

            if !campaign.tiers.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(campaign.tiers) { tier in
                            let reached = campaign.currentValue >= tier.targetValue
                            Button {
                                store.updateCampaignProgress(
                                    deal.id,
                                    currentValue: tier.targetValue,
                                    note: "点击档位 \(campaign.progressUnit.format(tier.targetValue))",
                                    sourceLabel: "iPhone 档位更新"
                                )
                            } label: {
                                Label(
                                    "\(campaign.progressUnit.format(tier.targetValue)) · \(tier.rewardDescription)",
                                    systemImage: reached ? "checkmark.circle.fill" : "circle"
                                )
                                .font(.caption)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(
                                    reached ? Color.green.opacity(0.15) : Color.secondary.opacity(0.12),
                                    in: Capsule()
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }

            if campaign.progressUnit != .checklist {
                VStack(alignment: .leading, spacing: 8) {
                    Picker("方式", selection: $progressInputMode) {
                        Text("记一笔 (+Δ)").tag(0)
                        Text("设为准确值").tag(1)
                    }
                    .pickerStyle(.segmented)

                    HStack(spacing: 8) {
                        TextField(
                            progressInputMode == 0 ? "新增金额/笔数" : "当前累计进度",
                            text: $progressNumberText
                        )
                        .keyboardType(.decimalPad)
                        .textFieldStyle(.roundedBorder)

                        Button("保存") {
                            let cleaned = progressNumberText.replacingOccurrences(of: ",", with: "").trimmingCharacters(in: .whitespaces)
                            guard let num = Double(cleaned) else { return }
                            if progressInputMode == 0 {
                                store.addCampaignProgressDelta(deal.id, delta: num, note: progressNoteText)
                            } else {
                                store.updateCampaignProgress(deal.id, currentValue: num, note: progressNoteText)
                            }
                            progressNumberText = ""
                            progressNoteText = ""
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(Double(progressNumberText.replacingOccurrences(of: ",", with: "").trimmingCharacters(in: .whitespaces)) == nil)
                    }

                    TextField("备注（可选，如 微信消费）", text: $progressNoteText)
                        .font(.caption)
                        .textFieldStyle(.roundedBorder)
                }
            }

            PhotosPicker(selection: $selectedPhotoItem, matching: .images) {
                HStack {
                    Label(
                        isUpdatingFromPhoto ? "正在识别截图…" : "从相册选银行进度截图更新",
                        systemImage: "photo.badge.checkmark"
                    )
                    if isUpdatingFromPhoto {
                        Spacer()
                        ProgressView()
                    }
                }
            }
            .disabled(isUpdatingFromPhoto)

            if currentStage != .awaitingPayout && currentStage != .completed {
                Button {
                    store.markCampaignTargetReached(deal.id, target: campaign.effectiveTarget)
                } label: {
                    Label("一键达标（推进至待发奖）", systemImage: "flag.checkered")
                }
                .tint(.green)
            }
        }
    }

    @ViewBuilder
    private func campaignLedgerSection(for deal: DealItem) -> some View {
        let campaign = deal.campaign ?? CampaignDetails(rewardDescription: deal.benefitSummary)
        let derived = campaign.derivedProgress
        if !campaign.progressEvents.isEmpty {
            let currentPeriodEvents = campaign.progressEvents.filter { $0.periodKey == campaign.periodKey }
            let hasOtherPeriods = currentPeriodEvents.count < campaign.progressEvents.count
            let visibleEvents = (showAllPeriodEvents || !hasOtherPeriods) ? campaign.progressEvents : currentPeriodEvents

            Section {
                ForEach(visibleEvents) { item in
                    let isSuperseded = derived.supersededDeltaIDs.contains(item.id)
                    let isActiveCheckpoint = derived.activeCheckpointID == item.id
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text(item.sourceLabel)
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.secondary.opacity(0.12), in: Capsule())

                            if item.kind == .checkpoint, let value = item.authoritativeValue {
                                Text("核对 \(campaign.progressUnit.format(value))")
                                    .font(.subheadline.weight(.semibold))
                                    .monospacedDigit()
                                    .strikethrough(item.isExcluded)
                            } else if let delta = item.signedDelta {
                                let prefix = delta >= 0 ? "+" : "-"
                                Text("\(prefix)\(campaign.progressUnit.format(abs(delta)))")
                                    .font(.subheadline.weight(.semibold))
                                    .monospacedDigit()
                                    .foregroundStyle(delta < 0 ? .orange : .primary)
                                    .strikethrough(item.isExcluded)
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
                            } else if item.isExcluded {
                                Text("已排除")
                                    .font(.caption2)
                                    .foregroundStyle(.orange)
                            }
                        }

                        HStack(spacing: 6) {
                            Text(item.effectiveAt, format: .dateTime.month().day().hour().minute())
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                            if showAllPeriodEvents && item.periodKey != campaign.periodKey {
                                Text("· \(item.periodKey)")
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                                    .monospacedDigit()
                            }
                            if !item.note.isEmpty {
                                Text("· \(item.note)")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            if item.kind == .checkpoint && !item.isExcluded {
                                Button("调截止") {
                                    cutoffPickerDate = item.asOf ?? item.effectiveAt
                                    editingCutoffEvent = item
                                }
                                .font(.caption2.weight(.medium))
                                .buttonStyle(.borderless)
                            }
                        }
                    }
                    .opacity(item.isExcluded || isSuperseded ? 0.55 : 1.0)
                    .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                        Button(item.isExcluded ? "恢复" : "排除") {
                            store.setCampaignProgressEventExcluded(
                                deal.id,
                                eventID: item.id,
                                isExcluded: !item.isExcluded
                            )
                        }
                        .tint(item.isExcluded ? .blue : .orange)
                    }
                }
            } header: {
                HStack {
                    Text("进度事件账本（\(currentPeriodEvents.count)）")
                    Spacer()
                    if hasOtherPeriods {
                        Button(showAllPeriodEvents ? "仅本期" : "全部(\(campaign.progressEvents.count))") {
                            showAllPeriodEvents.toggle()
                        }
                        .font(.caption.weight(.medium))
                        .textCase(nil)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func campaignCyclesSection(for deal: DealItem) -> some View {
        let campaign = deal.campaign ?? CampaignDetails(rewardDescription: deal.benefitSummary)
        let isRecurring = campaign.recurrence != .oneTime
        if isRecurring || !campaign.completedCycles.isEmpty {
            let totalEarned = campaign.totalRecordedEarningsCNY
            Section {
                if isRecurring {
                    Button {
                        cycleEarnedAmountText = ""
                        cycleEarnedSummaryText = campaign.rewardDescription
                        cycleNoteText = ""
                        showNextPeriodSheet = true
                    } label: {
                        Label("归档本期（\(campaign.periodKey)）并开启下一期", systemImage: "arrow.trianglehead.2.clockwise")
                    }
                }

                ForEach(campaign.completedCycles) { cycle in
                    HStack(spacing: 8) {
                        Text(cycle.periodKey)
                            .font(.caption.weight(.semibold))
                            .monospacedDigit()
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Color.accentColor.opacity(0.12), in: Capsule())

                        VStack(alignment: .leading, spacing: 2) {
                            Text(cycle.lifecycleAtClose.displayName)
                                .font(.caption.weight(.medium))
                            if !cycle.earnedSummary.isEmpty {
                                Text(cycle.earnedSummary)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }

                        Spacer()

                        if let earned = cycle.earnedValueCNY, earned > 0 {
                            Text(String(format: "+¥%.0f", earned))
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.green)
                                .monospacedDigit()
                        }
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                        Button("删除", role: .destructive) {
                            store.deleteCampaignCycleRecord(deal.id, cycleID: cycle.id)
                        }
                    }
                }
            } header: {
                let earnedTag = totalEarned > 0 ? String(format: " · 累计 ¥%.0f", totalEarned) : ""
                Text("周期与收益账本（\(campaign.completedCycles.count) 期\(earnedTag)）")
            }
        }
    }

    @ViewBuilder
    private var linkedRewardsSection: some View {
        if !linkedRewards.isEmpty {
            Section("已关联奖励（\(linkedRewards.count)）") {
                ForEach(linkedRewards) { reward in
                    Button {
                        onSelectDeal?(reward.id)
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(reward.title)
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(.primary)
                                if !reward.benefitSummary.isEmpty {
                                    Text(reward.benefitSummary)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            Text(reward.lifecycle.displayName)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            Image(systemName: "chevron.right")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func dualSegmentProgressBar(derived: DerivedCampaignProgress, totalFraction: Double) -> some View {
        GeometryReader { proxy in
            let width = max(0, proxy.size.width)
            let target = max(derived.effectiveTarget, 0.0001)
            let clampedTotal = min(1.0, max(0.0, totalFraction))
            let hasCheckpoint = derived.activeCheckpointID != nil
            let verifiedFraction = hasCheckpoint
                ? min(clampedTotal, max(0.0, derived.verifiedValue / target))
                : 0.0
            let estimatedFraction = max(0.0, clampedTotal - verifiedFraction)

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.secondary.opacity(0.18))

                if clampedTotal >= 1.0 {
                    Capsule()
                        .fill(Color.green)
                        .frame(width: width)
                } else {
                    HStack(spacing: 0) {
                        if verifiedFraction > 0 {
                            Rectangle()
                                .fill(Color.accentColor)
                                .frame(width: width * verifiedFraction)
                        }
                        if estimatedFraction > 0 {
                            Rectangle()
                                .fill(hasCheckpoint ? Color.orange.opacity(0.85) : Color.accentColor.opacity(0.75))
                                .frame(width: width * estimatedFraction)
                        }
                    }
                    .clipShape(Capsule())
                }
            }
        }
        .frame(height: 8)
    }

    private func cutoffAdjustmentSheet(for dealID: UUID, event: CampaignProgressEvent, timezoneID: String) -> some View {
        NavigationStack {
            Form {
                Section {
                    Text("银行 App 进度常存在 T+1/T+2 统计延迟。将快照截止时间回调至统计日 23:59 后，之后的消费记录会自动累加。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                Section("快捷回调") {
                    Button("昨日 23:59（银行 T+1 统计）") {
                        let t1 = CampaignCalendar.endOfDay(daysAgo: 1, timeZoneID: timezoneID)
                        store.replaceCampaignCheckpointCutoff(dealID, checkpointEventID: event.id, newAsOf: t1)
                        editingCutoffEvent = nil
                    }

                    Button("前日 23:59（银行 T+2 统计）") {
                        let t2 = CampaignCalendar.endOfDay(daysAgo: 2, timeZoneID: timezoneID)
                        store.replaceCampaignCheckpointCutoff(dealID, checkpointEventID: event.id, newAsOf: t2)
                        editingCutoffEvent = nil
                    }
                }

                Section("自定义时间") {
                    DatePicker("截止时间", selection: $cutoffPickerDate, displayedComponents: [.date, .hourAndMinute])
                }
            }
            .navigationTitle("调整对账截止时间")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { editingCutoffEvent = nil }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("应用") {
                        store.replaceCampaignCheckpointCutoff(dealID, checkpointEventID: event.id, newAsOf: cutoffPickerDate)
                        editingCutoffEvent = nil
                    }
                }
            }
        }
    }

    private func nextPeriodSheet(for dealID: UUID, campaign: CampaignDetails) -> some View {
        NavigationStack {
            Form {
                Section {
                    Text("归档当前周期（\(campaign.periodKey)）并重置进度开始下一期追踪。可选填写本期实际到手的现金或立减金金额。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                Section("本期实得收益（可选）") {
                    TextField("实得金额（¥，如 50）", text: $cycleEarnedAmountText)
                        .keyboardType(.decimalPad)
                    TextField("奖励说明（如 50元立减金 / 500里程）", text: $cycleEarnedSummaryText)
                    TextField("备注（可选）", text: $cycleNoteText)
                }
            }
            .navigationTitle("归档本期并开启下一期")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { showNextPeriodSheet = false }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("归档") {
                        let cleaned = cycleEarnedAmountText.replacingOccurrences(of: ",", with: "").trimmingCharacters(in: .whitespaces)
                        let parsed = Double(cleaned)
                        store.advanceCampaignToNextPeriod(
                            dealID,
                            earnedValueCNY: parsed,
                            earnedSummary: cycleEarnedSummaryText,
                            note: cycleNoteText
                        )
                        showNextPeriodSheet = false
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func redemptionSection(for deal: DealItem) -> some View {
        Section("核销入口") {
            ForEach(deal.actionEntries) { entry in
                if let url = entry.launchURL {
                    Button {
                        openURL(url)
                    } label: {
                        Label(entry.value, systemImage: "link")
                    }
                } else if entry.kind == .couponCode || entry.kind == .passphrase {
                    Button {
                        UIPasteboard.general.string = entry.value
                        store.showToast("已复制：\(entry.value)")
                    } label: {
                        Label("\(entry.label)：\(entry.value)", systemImage: "doc.on.doc")
                    }
                } else if !entry.value.isEmpty {
                    Text(entry.value)
                        .font(.callout)
                }

                if entry.kind == .qrCode,
                   !entry.value.isEmpty,
                   let cgImage = VisionOCRService.generateQRCodeCGImage(from: entry.value, dimension: 220) {
                    HStack {
                        Spacer()
                        Image(uiImage: UIImage(cgImage: cgImage))
                            .interpolation(.none)
                            .resizable()
                            .frame(width: 180, height: 180)
                        Spacer()
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func syncedImagesSection(for deal: DealItem) -> some View {
        let existingImages = deal.imageFilePaths.compactMap { path -> UIImage? in
            guard FileManager.default.fileExists(atPath: path) else { return nil }
            return UIImage(contentsOfFile: path)
        }
        if !existingImages.isEmpty {
            Section("同步海报 / 截图（\(existingImages.count)）") {
                ForEach(Array(existingImages.enumerated()), id: \.offset) { _, image in
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                }
            }
        }
    }

    @ViewBuilder
    private func actionsSection(for deal: DealItem) -> some View {
        Section {
            if deal.isDone || deal.isIgnored || deal.isEffectivelyExpired() {
                Button {
                    store.restoreAsUnused(deal.id)
                    dismiss()
                } label: {
                    Label("恢复为待处理", systemImage: "arrow.uturn.backward")
                }
            } else {
                Button {
                    store.markAsUsed(deal.id)
                    dismiss()
                } label: {
                    Label(
                        deal.offerKind == .campaign ? "标为已完成" : "标为已使用",
                        systemImage: "checkmark.circle.fill"
                    )
                }
                .tint(.green)

                Button {
                    store.markAsIgnored(deal.id)
                    dismiss()
                } label: {
                    Label("忽略此优惠", systemImage: "eye.slash")
                }
                .foregroundStyle(.secondary)
            }

            Button(role: .destructive) {
                store.deleteDeal(deal.id)
                dismiss()
            } label: {
                Label("删除", systemImage: "trash")
            }
        }
    }
}
