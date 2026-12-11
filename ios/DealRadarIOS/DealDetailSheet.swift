import DealRadarCore
import PhotosUI
import SwiftUI
import UIKit

struct DealDetailSheet: View {
    @Bindable var store: IOSDealStore
    let dealID: UUID

    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    @State private var progressInputMode: Int = 0 // 0 = add delta, 1 = set exact
    @State private var progressNumberText: String = ""
    @State private var progressNoteText: String = ""
    @State private var selectedPhotoItem: PhotosPickerItem?
    @State private var isUpdatingFromPhoto: Bool = false

    private var liveDeal: DealItem? {
        guard let detail = store.inspectedDealDetail, detail.deal.id == dealID else {
            return nil
        }
        return detail.deal
    }

    var body: some View {
        NavigationStack {
            if let deal = liveDeal {
                List {
                    headerSection(for: deal)

                    if deal.offerKind == .campaign {
                        campaignProgressSection(for: deal)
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
                    ProgressView(value: fraction)
                        .tint(fraction >= 1 ? .green : .accentColor)
                    if !campaign.progressEvents.isEmpty {
                        Text(derived.formattedBreakdown(unit: campaign.progressUnit))
                            .font(.caption)
                            .foregroundStyle(.secondary)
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
