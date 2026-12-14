import DealRadarCore
import PhotosUI
import SwiftUI
import UIKit

struct DealDetailSheet: View {
    @Bindable var store: IOSDealStore
    let dealID: UUID

    var body: some View {
        NavigationStack {
            DealDetailContentView(store: store, dealID: dealID, isRootSheet: true)
                .navigationDestination(for: UUID.self) { nextID in
                    DealDetailContentView(store: store, dealID: nextID, isRootSheet: false)
                }
        }
        .iosFloatingToast(store.toastMessage)
    }
}

private enum ProgressInputField: Hashable {
    case number
    case note
}

private enum NextPeriodField: Hashable {
    case earnedAmount
    case earnedSummary
    case note
}

private struct DealDetailContentView: View {
    @Bindable var store: IOSDealStore
    let dealID: UUID
    let isRootSheet: Bool

    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    @State private var detail: DealDetailProjection?
    @State private var isLoading: Bool = true

    @State private var progressInputMode: Int = 0 // 0 = add delta, 1 = set exact
    @State private var progressNumberText: String = ""
    @State private var progressNoteText: String = ""
    @State private var selectedPhotoItem: PhotosPickerItem?
    @State private var isUpdatingFromPhoto: Bool = false
    @FocusState private var focusedProgressField: ProgressInputField?

    @State private var showAllLedgerEvents: Bool = false
    @State private var showAllPeriodEvents: Bool = false
    @State private var editingCutoffEvent: CampaignProgressEvent?
    @State private var cutoffPickerDate: Date = Date()

    @State private var showNextPeriodSheet: Bool = false
    @State private var cycleEarnedAmountText: String = ""
    @State private var cycleEarnedSummaryText: String = ""
    @State private var cycleNoteText: String = ""
    @FocusState private var focusedNextPeriodField: NextPeriodField?

    @State private var copiedEntryID: UUID?
    @State private var copyResetTask: Task<Void, Never>?
    @State private var zoomedPosterItem: ZoomedPosterItem?
    @State private var cachedPosters: [ZoomedPosterItem] = []
    @State private var cachedQRCodes: [UUID: UIImage] = [:]
    @State private var isSourceExpanded: Bool = false
    @State private var showOCRText: Bool = false
    @State private var showDeleteConfirmation: Bool = false
    @State private var pendingDeleteCycle: CampaignCycleRecord?

    private var qrEntriesSignature: [String] {
        guard let deal = liveDeal else { return [] }
        return deal.actionEntries
            .filter { $0.kind == .qrCode && !$0.value.isEmpty }
            .map { "\($0.id.uuidString):\($0.value)" }
    }

    private var liveDeal: DealItem? {
        if let detail, detail.deal.id == dealID {
            return detail.deal
        }
        if let storeDetail = store.inspectedDealDetail, storeDetail.deal.id == dealID {
            return storeDetail.deal
        }
        return nil
    }

    private var linkedRewards: [DealSummaryRow] {
        if let detail, detail.deal.id == dealID {
            return detail.linkedRewards
        }
        if let storeDetail = store.inspectedDealDetail, storeDetail.deal.id == dealID {
            return storeDetail.linkedRewards
        }
        return []
    }

    var body: some View {
        Group {
            if let deal = liveDeal {
                List {
                    headerSection(for: deal)

                    if deal.offerKind == .campaign {
                        campaignProgressSection(for: deal)

                        if !deal.actionEntries.isEmpty {
                            redemptionSection(for: deal)
                        }

                        campaignRewardSection(for: deal)
                        campaignLedgerSection(for: deal)
                        campaignCyclesSection(for: deal)
                        linkedRewardsSection
                    } else {
                        if !deal.actionEntries.isEmpty {
                            redemptionSection(for: deal)
                        }
                    }

                    if !deal.imageFilePaths.isEmpty {
                        syncedImagesSection(for: deal)
                    }

                    let ruleSpec = deal.effectiveRuleSpec
                    let ruleChips = ruleSpec.displayChips()
                    if !deal.conditions.isEmpty || ruleSpec.hasStructuredSummary {
                        Section("使用条件与清单") {
                            if ruleSpec.requiresEnrollment {
                                Button {
                                    store.setEnrollmentCompleted(deal.id, isCompleted: !deal.enrollmentCompleted)
                                } label: {
                                    HStack(spacing: 10) {
                                        Image(systemName: deal.enrollmentCompleted ? "checkmark.circle.fill" : "circle")
                                            .font(.title3)
                                            .foregroundStyle(deal.enrollmentCompleted ? Color.green : Color.orange)
                                            .contentTransition(.symbolEffect(.replace))
                                        VStack(alignment: .leading, spacing: 2) {
                                            let channelHint = ruleSpec.enrollmentChannel.map { "在「\($0)」" } ?? ""
                                            Text(deal.enrollmentCompleted ? "已完成活动报名" : "前置任务：需先\(channelHint)报名")
                                                .font(.callout.weight(.medium))
                                                .foregroundStyle(deal.enrollmentCompleted ? .secondary : .primary)
                                                .strikethrough(deal.enrollmentCompleted, color: .secondary)
                                            Text(deal.enrollmentCompleted ? "点击可取消勾选" : "点击勾选已报名，自动跨设备同步")
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                        Text(deal.enrollmentCompleted ? "已报名" : "待报名")
                                            .font(.caption.weight(.semibold))
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 3)
                                            .background(
                                                (deal.enrollmentCompleted ? Color.green : Color.orange).opacity(0.14),
                                                in: Capsule()
                                            )
                                            .foregroundStyle(deal.enrollmentCompleted ? Color.green : Color.orange)
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }

                            if !ruleChips.isEmpty {
                                ScrollView(.horizontal, showsIndicators: false) {
                                    HStack(spacing: 6) {
                                        ForEach(ruleChips) { chip in
                                            Label(chip.label, systemImage: chip.symbolName)
                                                .font(.caption.weight(.medium))
                                                .padding(.horizontal, 9)
                                                .padding(.vertical, 5)
                                                .background(Color.secondary.opacity(0.12), in: Capsule())
                                        }
                                    }
                                    .padding(.vertical, 2)
                                }
                            }

                            ForEach(deal.conditions, id: \.self) { cond in
                                Text(cond)
                                    .font(.callout)
                            }
                        }
                    }

                    originalSourceSection(for: deal)

                    actionsSection(for: deal)
                }
                .scrollDismissesKeyboard(.interactively)
                .navigationTitle(deal.offerKind.displayName)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    if isRootSheet {
                        ToolbarItem(placement: .cancellationAction) {
                            Button(role: .close) { dismiss() }
                        }
                    }
                    ToolbarItemGroup(placement: .keyboard) {
                        Spacer()
                        Button("完成") {
                            focusedProgressField = nil
                        }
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
                        } else {
                            store.showToast("无法读取所选图片，请检查网络或重试")
                        }
                    }
                }
                .sheet(item: $editingCutoffEvent) { event in
                    let tzID = deal.campaign?.timezoneID ?? CampaignCalendar.defaultTimeZoneID
                    cutoffAdjustmentSheet(for: deal.id, event: event, timezoneID: tzID, domain: deal.domain)
                        .presentationDetents([.medium])
                }
                .sheet(isPresented: $showNextPeriodSheet) {
                    if let campaign = deal.campaign {
                        nextPeriodSheet(for: deal.id, campaign: campaign)
                            .presentationDetents([.medium])
                    }
                }
                .sheet(item: $zoomedPosterItem) { poster in
                    ZoomablePosterSheet(poster: poster, title: deal.title)
                }
                .confirmationDialog(
                    "确认删除？",
                    isPresented: $showDeleteConfirmation,
                    titleVisibility: .visible
                ) {
                    Button("删除", role: .destructive) {
                        store.deleteDeal(deal.id)
                        dismiss()
                    }
                    Button("取消", role: .cancel) {}
                } message: {
                    Text("删除后将从所有设备同步移除。")
                }
                .confirmationDialog(
                    "确认删除该周期记录？",
                    isPresented: Binding(
                        get: { pendingDeleteCycle != nil },
                        set: { if !$0 { pendingDeleteCycle = nil } }
                    ),
                    titleVisibility: .visible,
                    presenting: pendingDeleteCycle
                ) { cycle in
                    Button("删除", role: .destructive) {
                        store.deleteCampaignCycleRecord(deal.id, cycleID: cycle.id)
                        pendingDeleteCycle = nil
                    }
                    Button("取消", role: .cancel) {
                        pendingDeleteCycle = nil
                    }
                } message: { cycle in
                    Text("删除「\(cycle.periodKey)」周期记录后将从所有设备同步移除。")
                }
            } else if isLoading {
                ProgressView("加载详情…")
                    .toolbar {
                        if isRootSheet {
                            ToolbarItem(placement: .cancellationAction) {
                                Button(role: .close) { dismiss() }
                            }
                        }
                    }
            } else {
                ContentUnavailableView("该优惠已删除", systemImage: "trash")
                    .toolbar {
                        if isRootSheet {
                            ToolbarItem(placement: .cancellationAction) {
                                Button(role: .close) { dismiss() }
                            }
                        }
                    }
            }
        }
        .task(id: dealID) {
            // Root sheets reuse `store.inspectedDealDetail` already observed by `IOSDealStore.beginInspectingDeal`
            // instead of starting a duplicate GRDB ValueObservation stream. Only nested pushed deals observe locally.
            if isRootSheet && store.inspectedDealID == dealID {
                isLoading = false
                return
            }
            isLoading = (liveDeal == nil)
            do {
                for try await projection in store.repository.observeDealDetail(id: dealID) {
                    if Task.isCancelled { break }
                    detail = projection
                    isLoading = false
                }
            } catch {
                isLoading = false
            }
        }
        .task(id: liveDeal?.imageFilePaths ?? []) {
            let paths = liveDeal?.imageFilePaths ?? []
            guard !paths.isEmpty else {
                cachedPosters = []
                return
            }
            let loaded = await Task.detached(priority: .userInitiated) {
                paths.compactMap { path -> ZoomedPosterItem? in
                    guard FileManager.default.fileExists(atPath: path),
                          let image = UIImage(contentsOfFile: path) else { return nil }
                    return ZoomedPosterItem(id: path, path: path, image: image)
                }
            }.value
            guard !Task.isCancelled else { return }
            cachedPosters = loaded
        }
        .task(id: qrEntriesSignature) {
            let entries = (liveDeal?.actionEntries ?? [])
                .filter { $0.kind == .qrCode && !$0.value.isEmpty }
                .map { ($0.id, $0.value) }
            guard !entries.isEmpty else {
                cachedQRCodes = [:]
                return
            }
            let generated = await Task.detached(priority: .userInitiated) {
                var map: [UUID: UIImage] = [:]
                for (id, value) in entries {
                    if Task.isCancelled { break }
                    if let cgImage = QRCodeRenderer.generateCGImage(from: value, dimension: 220) {
                        map[id] = UIImage(cgImage: cgImage)
                    }
                }
                return map
            }.value
            guard !Task.isCancelled else { return }
            cachedQRCodes = generated
        }
        .onDisappear {
            copyResetTask?.cancel()
        }
    }

    // MARK: - Header

    @ViewBuilder
    private func headerSection(for deal: DealItem) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    IssuerBrandBadge(issuerName: deal.issuerName, domain: deal.domain, size: 24)
                    Text("\(deal.issuerName) · \(deal.domain.displayName)")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    HStack(spacing: 3) {
                        Image(systemName: deal.isRegionalScope ? "mappin.and.ellipse" : "globe.asia.australia")
                            .font(.system(size: 10, weight: .semibold))
                        Text(deal.regionScope)
                    }
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(deal.isRegionalScope ? .indigo : .secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background((deal.isRegionalScope ? Color.indigo : Color.secondary).opacity(0.12), in: Capsule())
                }

                Text(deal.title)
                    .font(.title3.weight(.bold))
                    .lineSpacing(2)

                if !deal.benefitSummary.isEmpty {
                    HStack(spacing: 8) {
                        Image(systemName: deal.offerKind == .campaign ? "flag.fill" : "gift.fill")
                            .font(.subheadline)
                            .foregroundStyle(Color.accentColor)
                        Text(deal.benefitSummary)
                            .font(.subheadline.weight(.semibold))
                            .monospacedDigit()
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 8)
                    .background(Color.accentColor.opacity(0.09), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(Color.accentColor.opacity(0.20), lineWidth: 0.75)
                    )
                }

                let channel = deal.sourceChannelKind
                let channelTint: Color = switch channel {
                case .messages: .blue
                case .wechatGroup: .green
                case .wechatSubscription: .teal
                case .manualPaste, .manualImage, .snippetRescan: .secondary
                }
                HStack(spacing: 4) {
                    Image(systemName: channel.symbolName)
                        .font(.caption2.weight(.semibold))
                    Text("\(channel.displayName) · \(deal.displaySenderLabel)")
                        .lineLimit(1)
                    if !deal.associatedSources.isEmpty {
                        Text("+\(deal.associatedSources.count)")
                            .font(.caption2.weight(.semibold))
                            .monospacedDigit()
                    }
                }
                .font(.caption2.weight(.medium))
                .foregroundStyle(channelTint)
                .padding(.horizontal, 7)
                .padding(.vertical, 2.5)
                .background(channelTint.opacity(0.12), in: Capsule())
                if let expire = deal.expireTime {
                    Label(
                        "截止：\(expire.formatted(date: .abbreviated, time: .shortened))",
                        systemImage: "clock"
                    )
                    .font(.caption.weight(.medium))
                    .monospacedDigit()
                    .foregroundStyle(expiryTint(for: deal.expiryUrgency()))
                } else if !deal.rawTimeText.isEmpty {
                    Label(deal.rawTimeText, systemImage: "clock")
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    // MARK: - Campaign Progress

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
                            Text(derived.formattedBreakdown(unit: campaign.progressUnit, domain: deal.domain))
                                .font(.caption)
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                            HStack(spacing: 8) {
                                if let asOf = derived.verifiedAsOf {
                                    Text("核对截至 \(asOf.formatted(date: .abbreviated, time: .shortened))")
                                        .font(.caption2)
                                        .monospacedDigit()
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
            } else if campaign.progressUnit != .checklist && campaign.effectiveTarget <= 0 && campaign.currentValue > 0 {
                VStack(alignment: .leading, spacing: 4) {
                    Text("已累计 \(campaign.progressUnit.format(campaign.currentValue, domain: deal.domain))")
                        .font(.headline)
                        .monospacedDigit()
                    if !campaign.progressEvents.isEmpty {
                        Text(derived.formattedBreakdown(unit: campaign.progressUnit, domain: deal.domain))
                            .font(.caption)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }
            }

            if deal.domain == .airline && campaign.progressUnit == .count {
                Button {
                    store.addCampaignProgressDelta(deal.id, delta: 1, note: "实飞 +1 航段")
                } label: {
                    Label("+1 航段", systemImage: "airplane.departure")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.glassProminent)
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
                                    note: "点击档位 \(campaign.progressUnit.format(tier.targetValue, domain: deal.domain))",
                                    sourceLabel: "iPhone 档位更新"
                                )
                            } label: {
                                Label(
                                    "\(campaign.progressUnit.format(tier.targetValue, domain: deal.domain)) · \(tier.rewardDescription)",
                                    systemImage: reached ? "checkmark.circle.fill" : "circle"
                                )
                                .font(.caption.weight(reached ? .semibold : .regular))
                                .monospacedDigit()
                                .foregroundStyle(reached ? .green : .primary)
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
                let parsedProgress = Double(
                    progressNumberText
                        .replacingOccurrences(of: ",", with: "")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                )
                let isProgressValid: Bool = {
                    guard let num = parsedProgress else { return false }
                    return progressInputMode == 0 ? num != 0 : num >= 0
                }()
                let deltaPlaceholder: String = {
                    if deal.domain == .airline {
                        switch campaign.progressUnit {
                        case .count: return "增减航段（如 1 或 -1）"
                        case .points: return "增减里程（扣减填负）"
                        default: return "增减数值（扣减填负）"
                        }
                    }
                    return "增减金额/笔数（扣减填负）"
                }()
                let exactPlaceholder: String = {
                    if deal.domain == .airline {
                        switch campaign.progressUnit {
                        case .count: return "当前累计航段"
                        case .points: return "当前累计里程"
                        default: return "当前累计进度"
                        }
                    }
                    return "当前累计进度"
                }()
                let commitProgress: () -> Void = {
                    guard let num = parsedProgress, isProgressValid else {
                        focusedProgressField = nil
                        return
                    }
                    focusedProgressField = nil
                    if progressInputMode == 0 {
                        store.addCampaignProgressDelta(deal.id, delta: num, note: progressNoteText)
                    } else {
                        store.updateCampaignProgress(deal.id, currentValue: num, note: progressNoteText)
                    }
                    progressNumberText = ""
                    progressNoteText = ""
                }

                Picker("方式", selection: $progressInputMode) {
                    Text("记一笔 (+/-)").tag(0)
                    Text("设为准确值").tag(1)
                }
                .pickerStyle(.segmented)

                HStack(spacing: 8) {
                    TextField(
                        progressInputMode == 0 ? deltaPlaceholder : exactPlaceholder,
                        text: $progressNumberText
                    )
                    .keyboardType(progressInputMode == 0 ? .numbersAndPunctuation : .decimalPad)
                    .submitLabel(.done)
                    .focused($focusedProgressField, equals: .number)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(commitProgress)

                    Button("保存", action: commitProgress)
                        .buttonStyle(.borderedProminent)
                        .buttonBorderShape(.capsule)
                        .disabled(!isProgressValid)
                }

                TextField(
                    deal.domain == .airline
                        ? "备注（可选，如 CA1501 / 实飞航段）"
                        : "备注（可选，如 微信消费）",
                    text: $progressNoteText
                )
                .font(.caption)
                .submitLabel(.done)
                .focused($focusedProgressField, equals: .note)
                .onSubmit(commitProgress)
            }

            let updatingPhoto = isUpdatingFromPhoto
            PhotosPicker(selection: $selectedPhotoItem, matching: .images) {
                HStack {
                    Label(
                        updatingPhoto
                            ? "正在识别截图…"
                            : (deal.domain == .airline ? "从相册选航司进度截图更新" : "从相册选银行进度截图更新"),
                        systemImage: "photo.badge.checkmark"
                    )
                    if updatingPhoto {
                        Spacer()
                        ProgressView()
                    }
                }
            }
            .disabled(updatingPhoto)

            if currentStage != .awaitingPayout && currentStage != .completed {
                Button {
                    store.markCampaignTargetReached(deal.id, target: campaign.effectiveTarget)
                } label: {
                    Label("一键达标（推进至待发奖）", systemImage: "flag.checkered")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.glass)
                .tint(.green)
            }
        }
    }

    // MARK: - Campaign Reward & Payout

    @ViewBuilder
    private func campaignRewardSection(for deal: DealItem) -> some View {
        let campaign = deal.campaign ?? CampaignDetails(rewardDescription: deal.benefitSummary)
        let rewardText = campaign.rewardDescription.isEmpty
            ? (deal.benefitSummary.isEmpty ? "未注明具体奖励" : deal.benefitSummary)
            : campaign.rewardDescription
        let timingText = campaign.payoutTiming.isEmpty
            ? (deal.domain == .airline
                ? "未注明发放时间，达标后请留意短信或航司 App 通知"
                : "未注明发放时间，达标后请留意短信或银行 App 通知")
            : campaign.payoutTiming

        Section("奖励与发放") {
            VStack(alignment: .leading, spacing: 4) {
                Text("达标奖励")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(rewardText)
                    .font(.subheadline.weight(.medium))
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("发放时间 / 领取说明")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(timingText)
                    .font(.callout)
                    .foregroundStyle(campaign.payoutTiming.isEmpty ? .secondary : .primary)
            }

            if deal.campaignLifecycle == .awaitingPayout {
                Button {
                    store.updateCampaignLifecycle(deal.id, lifecycle: .completed)
                } label: {
                    Label("已到账 · 完成活动", systemImage: "checkmark.seal.fill")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.glassProminent)
                .tint(.green)
            }
        }
    }

    // MARK: - Campaign Ledger (Collapsible)

    @ViewBuilder
    private func campaignLedgerSection(for deal: DealItem) -> some View {
        let campaign = deal.campaign ?? CampaignDetails(rewardDescription: deal.benefitSummary)
        let derived = campaign.derivedProgress
        if !campaign.progressEvents.isEmpty {
            let currentPeriodEvents = campaign.progressEvents.filter { $0.periodKey == campaign.periodKey }
            let hasOtherPeriods = currentPeriodEvents.count < campaign.progressEvents.count
            let periodEvents = (showAllPeriodEvents || !hasOtherPeriods) ? campaign.progressEvents : currentPeriodEvents
            let collapsedLimit = 3
            let needsCollapse = periodEvents.count > collapsedLimit
            let visibleEvents = (showAllLedgerEvents || !needsCollapse)
                ? periodEvents
                : Array(periodEvents.prefix(collapsedLimit))

            Section {
                if visibleEvents.isEmpty {
                    Text("本期暂无记录")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                } else {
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
                                    Text("核对 \(campaign.progressUnit.format(value, domain: deal.domain))")
                                        .font(.subheadline.weight(.semibold))
                                        .monospacedDigit()
                                        .strikethrough(item.isExcluded)
                                } else if let delta = item.signedDelta {
                                    let prefix = delta >= 0 ? "+" : "-"
                                    Text("\(prefix)\(campaign.progressUnit.format(abs(delta), domain: deal.domain))")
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
                                    .monospacedDigit()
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
                        .contentShape(Rectangle())
                        .contextMenu {
                            if item.kind == .checkpoint && !item.isExcluded {
                                Button("调整截止时间", systemImage: "clock.arrow.circlepath") {
                                    cutoffPickerDate = item.asOf ?? item.effectiveAt
                                    editingCutoffEvent = item
                                }
                            }
                            Button(
                                item.isExcluded ? "恢复计入" : "排除此条记录",
                                systemImage: item.isExcluded ? "arrow.uturn.backward" : "minus.circle"
                            ) {
                                store.setCampaignProgressEventExcluded(
                                    deal.id,
                                    eventID: item.id,
                                    isExcluded: !item.isExcluded
                                )
                            }
                        }
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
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

                    if needsCollapse {
                        Button {
                            withAnimation(.snappy) {
                                showAllLedgerEvents.toggle()
                            }
                        } label: {
                            HStack {
                                Spacer()
                                Label(
                                    showAllLedgerEvents ? "收起记录" : "展开全部 \(periodEvents.count) 条记录",
                                    systemImage: showAllLedgerEvents ? "chevron.up" : "chevron.down"
                                )
                                .font(.caption.weight(.medium))
                                Spacer()
                            }
                        }
                    }
                }
            } header: {
                HStack {
                    Text("进度事件账本（\(periodEvents.count)）")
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

    // MARK: - Campaign Cycles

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
                            Text("+\(IOSFormatters.formatCNY(earned))")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.green)
                                .monospacedDigit()
                        }
                    }
                    .contentShape(Rectangle())
                    .contextMenu {
                        Button("删除周期记录", systemImage: "trash", role: .destructive) {
                            pendingDeleteCycle = cycle
                        }
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button("删除", role: .destructive) {
                            pendingDeleteCycle = cycle
                        }
                    }
                }
            } header: {
                let earnedTag = totalEarned > 0 ? " · 累计 \(IOSFormatters.formatCNY(totalEarned))" : ""
                Text("周期与收益账本（\(campaign.completedCycles.count) 期\(earnedTag)）")
            }
        }
    }

    // MARK: - Linked Rewards

    @ViewBuilder
    private var linkedRewardsSection: some View {
        if !linkedRewards.isEmpty {
            Section("已关联奖励（\(linkedRewards.count)）") {
                ForEach(linkedRewards) { reward in
                    NavigationLink(value: reward.id) {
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
                        }
                    }
                }
            }
        }
    }

    // MARK: - Dual Segment Progress Bar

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
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("活动进度")
        .accessibilityValue("\(Int(min(1.0, max(0.0, totalFraction)) * 100))%")
    }

    // MARK: - Sheets

    private func cutoffAdjustmentSheet(
        for dealID: UUID,
        event: CampaignProgressEvent,
        timezoneID: String,
        domain: DealDomain
    ) -> some View {
        let isAirline = domain == .airline
        return NavigationStack {
            Form {
                Section {
                    Text(
                        isAirline
                            ? "航司 App 进度常存在 T+1/T+2 统计延迟。将快照截止时间回调至统计日 23:59 后，之后的记录会自动累加。"
                            : "银行 App 进度常存在 T+1/T+2 统计延迟。将快照截止时间回调至统计日 23:59 后，之后的消费记录会自动累加。"
                    )
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                }

                Section("快捷回调") {
                    Button(isAirline ? "昨日 23:59（航司 T+1 统计）" : "昨日 23:59（银行 T+1 统计）") {
                        let t1 = CampaignCalendar.endOfDay(daysAgo: 1, timeZoneID: timezoneID)
                        store.replaceCampaignCheckpointCutoff(dealID, checkpointEventID: event.id, newAsOf: t1)
                        editingCutoffEvent = nil
                    }

                    Button(isAirline ? "前日 23:59（航司 T+2 统计）" : "前日 23:59（银行 T+2 统计）") {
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
                    Button(role: .close) { editingCutoffEvent = nil }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("应用") {
                        store.replaceCampaignCheckpointCutoff(dealID, checkpointEventID: event.id, newAsOf: cutoffPickerDate)
                        editingCutoffEvent = nil
                    }
                    .buttonStyle(.glassProminent)
                }
            }
        }
    }

    private func parseCycleEarnedAmount(_ raw: String) -> (isValid: Bool, value: Double?) {
        let cleaned = raw
            .replacingOccurrences(of: ",", with: "")
            .replacingOccurrences(of: "¥", with: "")
            .replacingOccurrences(of: "￥", with: "")
            .replacingOccurrences(of: "元", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.isEmpty { return (true, nil) }
        guard let val = Double(cleaned), val >= 0 else { return (false, nil) }
        return (true, val)
    }

    private func nextPeriodSheet(for dealID: UUID, campaign: CampaignDetails) -> some View {
        let parsedAmount = parseCycleEarnedAmount(cycleEarnedAmountText)
        return NavigationStack {
            Form {
                Section {
                    Text("归档当前周期（\(campaign.periodKey)）并重置进度开始下一期追踪。可选填写本期实际到手的现金或立减金金额。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                Section("本期实得收益（可选）") {
                    TextField("实得金额（¥，如 50）", text: $cycleEarnedAmountText)
                        .keyboardType(.decimalPad)
                        .submitLabel(.next)
                        .focused($focusedNextPeriodField, equals: .earnedAmount)
                        .onSubmit {
                            focusedNextPeriodField = .earnedSummary
                        }
                    if !parsedAmount.isValid {
                        Text("请输入有效的正数金额（可留空）")
                            .font(.caption2)
                            .foregroundStyle(.orange)
                    }
                    TextField("奖励说明（如 50元立减金 / 500里程）", text: $cycleEarnedSummaryText)
                        .submitLabel(.next)
                        .focused($focusedNextPeriodField, equals: .earnedSummary)
                        .onSubmit {
                            focusedNextPeriodField = .note
                        }
                    TextField("备注（可选）", text: $cycleNoteText)
                        .submitLabel(.done)
                        .focused($focusedNextPeriodField, equals: .note)
                        .onSubmit {
                            focusedNextPeriodField = nil
                        }
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("归档本期并开启下一期")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .close) {
                        focusedNextPeriodField = nil
                        showNextPeriodSheet = false
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("归档") {
                        guard parsedAmount.isValid else { return }
                        focusedNextPeriodField = nil
                        store.advanceCampaignToNextPeriod(
                            dealID,
                            earnedValueCNY: parsedAmount.value,
                            earnedSummary: cycleEarnedSummaryText,
                            note: cycleNoteText
                        )
                        showNextPeriodSheet = false
                    }
                    .buttonStyle(.glassProminent)
                    .disabled(!parsedAmount.isValid)
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("完成") {
                        focusedNextPeriodField = nil
                    }
                }
            }
        }
    }

    // MARK: - Redemption Section

    @ViewBuilder
    private func redemptionSection(for deal: DealItem) -> some View {
        Section(deal.offerKind == .campaign ? "报名与参与入口" : "核销入口") {
            ForEach(deal.actionEntries) { entry in
                if let url = entry.launchURL {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(alignment: .center, spacing: 10) {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 6) {
                                    Text(entry.label.isEmpty ? "活动链接" : entry.label)
                                        .font(.caption.weight(.medium))
                                        .foregroundStyle(.secondary)
                                    if entry.isShortURL {
                                        warningBadge("短链接")
                                    }
                                    if !entry.verifiedInSource {
                                        warningBadge("未在原文核对")
                                    }
                                }
                                Text(entry.displayHost ?? entry.value)
                                    .font(.body.weight(.medium))
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                            Spacer(minLength: 6)
                            let isCopied = copiedEntryID == entry.id
                            Button {
                                copyEntry(entry.value, id: entry.id, toast: "已复制链接")
                            } label: {
                                Label(isCopied ? "已复制" : "复制", systemImage: isCopied ? "checkmark" : "doc.on.doc")
                                    .labelStyle(.iconOnly)
                            }
                            .buttonStyle(.bordered)
                            .buttonBorderShape(.capsule)
                            .tint(isCopied ? .green : nil)
                            .controlSize(.small)
                            .accessibilityLabel("复制链接")

                            Button("打开") {
                                openURL(url)
                            }
                            .buttonStyle(.borderedProminent)
                            .buttonBorderShape(.capsule)
                            .controlSize(.small)
                        }

                        if entry.kind == .qrCode,
                           let qrImage = cachedQRCodes[entry.id] {
                            qrCodePreview(image: qrImage)
                        }
                    }
                    .padding(.vertical, 2)
                    .contentShape(Rectangle())
                    .contextMenu {
                        Button("打开链接", systemImage: "safari") {
                            openURL(url)
                        }
                        Button("复制链接", systemImage: "doc.on.doc") {
                            copyEntry(entry.value, id: entry.id, toast: "已复制链接")
                        }
                        if entry.kind == .qrCode, let qrImage = cachedQRCodes[entry.id] {
                            Button("复制二维码图片", systemImage: "qrcode") {
                                UIPasteboard.general.image = qrImage
                                store.showToast("已复制二维码图片")
                            }
                        }
                    }
                } else if entry.kind == .couponCode || entry.kind == .passphrase {
                    let isCopied = copiedEntryID == entry.id
                    HStack(alignment: .center, spacing: 10) {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                Text(entry.label.isEmpty ? entry.kind.displayName : entry.label)
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(.secondary)
                                if !entry.verifiedInSource {
                                    warningBadge("未在原文核对")
                                }
                            }
                            Text(entry.value)
                                .font(.system(.body, design: .monospaced).weight(.semibold))
                        }
                        Spacer(minLength: 6)
                        Button {
                            copyEntry(entry.value, id: entry.id, toast: "已复制：\(entry.value)")
                        } label: {
                            Label(isCopied ? "已复制" : "复制", systemImage: isCopied ? "checkmark" : "doc.on.doc")
                        }
                        .buttonStyle(.borderedProminent)
                        .buttonBorderShape(.capsule)
                        .tint(isCopied ? .green : .accentColor)
                        .controlSize(.small)
                    }
                    .padding(.vertical, 2)
                    .contentShape(Rectangle())
                    .contextMenu {
                        Button(
                            entry.kind == .passphrase ? "复制口令" : "复制券码",
                            systemImage: "doc.on.doc"
                        ) {
                            copyEntry(entry.value, id: entry.id, toast: "已复制：\(entry.value)")
                        }
                    }
                } else if entry.kind == .qrCode,
                          !entry.value.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 6) {
                            Text(entry.label.isEmpty ? "二维码" : entry.label)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.secondary)
                            if !entry.verifiedInSource {
                                warningBadge("未在原文核对")
                            }
                            Spacer()
                            let isCopied = copiedEntryID == entry.id
                            Button {
                                copyEntry(entry.value, id: entry.id, toast: "已复制二维码内容")
                            } label: {
                                Label(isCopied ? "已复制" : "复制", systemImage: isCopied ? "checkmark" : "doc.on.doc")
                            }
                            .buttonStyle(.bordered)
                            .buttonBorderShape(.capsule)
                            .tint(isCopied ? .green : nil)
                            .controlSize(.small)
                        }
                        if let qrImage = cachedQRCodes[entry.id] {
                            qrCodePreview(image: qrImage)
                        }
                    }
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                    .contextMenu {
                        Button("复制二维码内容", systemImage: "doc.on.doc") {
                            copyEntry(entry.value, id: entry.id, toast: "已复制二维码内容")
                        }
                        if let qrImage = cachedQRCodes[entry.id] {
                            Button("复制二维码图片", systemImage: "qrcode") {
                                UIPasteboard.general.image = qrImage
                                store.showToast("已复制二维码图片")
                            }
                        }
                    }
                } else if !entry.value.isEmpty {
                    VStack(alignment: .leading, spacing: 3) {
                        if !entry.label.isEmpty {
                            Text(entry.label)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.secondary)
                        }
                        Text(entry.value)
                            .font(.callout)
                            .textSelection(.enabled)
                    }
                }
            }
        }
    }

    private func warningBadge(_ text: String) -> some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.orange)
            .padding(.horizontal, 6)
            .padding(.vertical, 1.5)
            .background(Color.orange.opacity(0.14), in: Capsule())
    }

    private func qrCodePreview(image: UIImage) -> some View {
        HStack {
            Spacer()
            Image(uiImage: image)
                .interpolation(.none)
                .resizable()
                .frame(width: 180, height: 180)
                .padding(10)
                .background(Color.white, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            Spacer()
        }
    }

    // MARK: - Synced Images (Zoom + Share)

    @ViewBuilder
    private func syncedImagesSection(for deal: DealItem) -> some View {
        if !cachedPosters.isEmpty {
            Section("同步海报 / 截图（\(cachedPosters.count)）") {
                ForEach(cachedPosters) { poster in
                    VStack(alignment: .leading, spacing: 8) {
                        Button {
                            zoomedPosterItem = poster
                        } label: {
                            Image(uiImage: poster.image)
                                .resizable()
                                .scaledToFit()
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("放大查看海报")
                        .contextMenu {
                            Button("放大预览", systemImage: "arrow.up.left.and.arrow.down.right") {
                                zoomedPosterItem = poster
                            }
                            Button("复制图片", systemImage: "doc.on.doc") {
                                UIPasteboard.general.image = poster.image
                                store.showToast("已复制海报图片")
                            }
                        }

                        HStack {
                            Button {
                                zoomedPosterItem = poster
                            } label: {
                                Label("点击放大", systemImage: "arrow.up.left.and.arrow.down.right")
                                    .font(.caption)
                            }
                            .buttonStyle(.bordered)
                            .buttonBorderShape(.capsule)
                            .controlSize(.small)

                            Spacer()

                            let shareImage = Image(uiImage: poster.image)
                            ShareLink(
                                item: shareImage,
                                preview: SharePreview(deal.title, image: shareImage)
                            ) {
                                Label("分享 / 保存", systemImage: "square.and.arrow.up")
                                    .font(.caption)
                            }
                            .buttonStyle(.bordered)
                            .buttonBorderShape(.capsule)
                            .controlSize(.small)
                            .accessibilityLabel("分享或保存海报")
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
        }
    }

    // MARK: - Original Source (Collapsible)

    @ViewBuilder
    private func originalSourceSection(for deal: DealItem) -> some View {
        let hasAnySourceInfo = !deal.sender.isEmpty || !deal.rawTimeText.isEmpty || !deal.rawText.isEmpty || !deal.ocrText.isEmpty
        if hasAnySourceInfo {
            Section {
                DisclosureGroup("原始信息与溯源", isExpanded: $isSourceExpanded) {
                    VStack(alignment: .leading, spacing: 8) {
                        LabeledContent("来源渠道", value: deal.sourceChannelKind.displayName)
                            .font(.caption)
                        if !deal.sender.isEmpty {
                            LabeledContent("发件人", value: deal.sender)
                                .font(.caption)
                        }
                        LabeledContent("适用地区", value: deal.regionScope)
                            .font(.caption)
                        LabeledContent("收录时间", value: deal.discoveredAt.formatted(date: .abbreviated, time: .shortened))
                            .font(.caption)
                            .monospacedDigit()
                        if !deal.rawTimeText.isEmpty {
                            LabeledContent("原文时间", value: deal.rawTimeText)
                                .font(.caption)
                        }
                        if !deal.ocrText.isEmpty && !deal.rawText.isEmpty {
                            Picker("内容", selection: $showOCRText) {
                                Text("原始文本").tag(false)
                                Text("图片 OCR").tag(true)
                            }
                            .pickerStyle(.segmented)
                        }
                        let bodyText = (showOCRText || deal.rawText.isEmpty) && !deal.ocrText.isEmpty
                            ? deal.ocrText
                            : deal.rawText
                        if !bodyText.isEmpty {
                            Text(bodyText)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                                .padding(.top, 2)
                        }
                    }
                    .padding(.top, 4)
                }
            }
        }
    }

    // MARK: - Actions

    @ViewBuilder
    private func actionsSection(for deal: DealItem) -> some View {
        Section {
            if deal.isDone || deal.isIgnored || deal.isEffectivelyExpired() {
                Button {
                    store.restoreAsUnused(deal.id, offerKind: deal.offerKind)
                    dismiss()
                } label: {
                    Label("恢复为待处理", systemImage: "arrow.uturn.backward")
                }
            } else {
                Button {
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                    store.markAsUsed(deal.id, offerKind: deal.offerKind)
                    dismiss()
                } label: {
                    Label(
                        deal.offerKind == .campaign ? "标为已完成" : "标为已使用",
                        systemImage: "checkmark.circle.fill"
                    )
                }
                .tint(.green)

                Button {
                    store.markAsIgnored(deal.id, offerKind: deal.offerKind)
                    dismiss()
                } label: {
                    Label("忽略此优惠", systemImage: "eye.slash")
                }
                .foregroundStyle(.secondary)
            }

            Button(role: .destructive) {
                showDeleteConfirmation = true
            } label: {
                Label("删除", systemImage: "trash")
            }
        }
    }

    // MARK: - Helpers

    private func copyEntry(_ value: String, id: UUID, toast: String) {
        UIPasteboard.general.string = value
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        store.showToast(toast)
        withAnimation(.snappy) {
            copiedEntryID = id
        }
        copyResetTask?.cancel()
        copyResetTask = Task {
            try? await Task.sleep(for: .seconds(1.6))
            guard !Task.isCancelled else { return }
            if copiedEntryID == id {
                withAnimation(.snappy) {
                    copiedEntryID = nil
                }
            }
        }
    }

    private func expiryTint(for urgency: ExpiryUrgency) -> Color {
        switch urgency {
        case .today: .red
        case .soon: .orange
        case .expired, .upcoming, .unknown: .secondary
        }
    }
}

private struct ZoomedPosterItem: Identifiable, @unchecked Sendable {
    let id: String
    let path: String
    let image: UIImage
}

private struct ZoomablePosterSheet: View {
    let poster: ZoomedPosterItem
    let title: String
    @Environment(\.dismiss) private var dismiss
    @State private var scale: CGFloat = 1.0
    @State private var lastScale: CGFloat = 1.0

    var body: some View {
        NavigationStack {
            GeometryReader { proxy in
                ScrollView([.horizontal, .vertical]) {
                    Image(uiImage: poster.image)
                        .resizable()
                        .scaledToFit()
                        .frame(
                            width: proxy.size.width * scale,
                            height: proxy.size.height * scale
                        )
                        .simultaneousGesture(
                            MagnifyGesture()
                                .onChanged { value in
                                    scale = min(4.0, max(1.0, lastScale * value.magnification))
                                }
                                .onEnded { _ in
                                    lastScale = scale
                                }
                        )
                        .onTapGesture(count: 2) {
                            withAnimation(.snappy) {
                                if scale > 1.01 {
                                    scale = 1.0
                                    lastScale = 1.0
                                } else {
                                    scale = 2.2
                                    lastScale = 2.2
                                }
                            }
                        }
                        .contextMenu {
                            Button("复制海报图片", systemImage: "doc.on.doc") {
                                UIPasteboard.general.image = poster.image
                            }
                            if scale > 1.01 {
                                Button("重置缩放", systemImage: "arrow.down.right.and.arrow.up.left") {
                                    withAnimation(.snappy) {
                                        scale = 1.0
                                        lastScale = 1.0
                                    }
                                }
                            }
                        }
                }
            }
            .background(Color.black)
            .navigationTitle("海报预览")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .close) { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    let shareImage = Image(uiImage: poster.image)
                    ShareLink(
                        item: shareImage,
                        preview: SharePreview(title, image: shareImage)
                    ) {
                        Image(systemName: "square.and.arrow.up")
                    }
                    .accessibilityLabel("分享海报")
                }
            }
        }
        .preferredColorScheme(.dark)
    }
}
