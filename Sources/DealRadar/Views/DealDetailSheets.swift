import AppKit
import DealRadarCore
import SwiftUI
import UniformTypeIdentifiers

/// Sheet for pasting a Bank/Payment/Airline App progress screenshot or text to let AI update campaign progress.
struct ProgressImportSheet: View {
    @Bindable var store: DealStore
    let deal: DealItem
    @Environment(\.dismiss) private var dismiss

    @State private var inputText = ""
    @State private var imageURLs: [URL] = []
    @State private var isAnalyzing = false
    @State private var isDropTargeted = false
    @State private var parseTask: Task<Void, Never>?
    @State private var errorMessage: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("解析截图 / 文本更新进度")
                        .font(.headline)
                    Text("\(deal.issuerName) · \(deal.title)")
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
                    Text("正在用 AI 解析当前活动进度…")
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
                        Text("粘贴银行 App 进度截图或进度文本")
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
                                Text("例如粘贴“本月已累计消费 12,450 元 / 目标 20,000 元”，或直接拖入手机银行进度截图…")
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
                        Button("解析并更新进度") {
                            runProgressParse()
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
            // Only preload clipboard if it explicitly contains a screenshot image; avoid dumping unrelated clipboard text.
            let pasteboard = NSPasteboard.general
            if let image = NSImage(pasteboard: pasteboard), let url = store.persistTempImage(image) {
                imageURLs.append(url)
            }
        }
        .onDisappear {
            parseTask?.cancel()
            parseTask = nil
        }
    }

    private func runProgressParse() {
        parseTask?.cancel()
        isAnalyzing = true
        errorMessage = nil
        let text = inputText
        let urls = imageURLs
        parseTask = Task {
            let result = await store.updateCampaignProgressFromInput(deal.id, text: text, imageURLs: urls)
            guard !Task.isCancelled else { return }
            isAnalyzing = false
            parseTask = nil
            switch result {
            case .success:
                dismiss()
            case .failure(let err):
                errorMessage = err.localizedDescription
            }
        }
    }

    private func pasteFromClipboard() {
        let pasteboard = NSPasteboard.general
        var pastedAny = false
        if let image = NSImage(pasteboard: pasteboard), let url = store.persistTempImage(image) {
            if !imageURLs.contains(url) { imageURLs.append(url) }
            pastedAny = true
        }
        if let str = pasteboard.string(forType: .string), !str.isEmpty {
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
            imageURLs.append(contentsOf: panel.urls)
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
                        } else if ["txt", "md"].contains(ext), let text = try? String(contentsOf: url, encoding: .utf8) {
                            inputText = inputText.isEmpty ? text : "\(inputText)\n\(text)"
                        }
                    }
                }
            } else if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in
                    guard let data else { return }
                    Task { @MainActor in
                        if let image = NSImage(data: data), let url = store.persistTempImage(image) {
                            if !imageURLs.contains(url) { imageURLs.append(url) }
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
                    }
                }
            }
        }
        return true
    }
}

struct DealEditSheet: View {
    @Environment(\.dismiss) private var dismiss
    private let originalDeal: DealItem
    @State private var draft: DealItem
    @State private var hasExpireTime: Bool
    @State private var expireDate: Date
    @State private var conditionsText: String
    @State private var campaignRecurrence: CampaignRecurrence
    @State private var campaignUnit: ProgressUnit
    @State private var currentValText: String
    @State private var targetValText: String
    @State private var rewardDesc: String
    @State private var payoutTiming: String

    let onSave: (DealItem, Double?) -> Void

    init(deal: DealItem, onSave: @escaping (DealItem, Double?) -> Void) {
        self.originalDeal = deal
        _draft = State(initialValue: deal)
        _hasExpireTime = State(initialValue: deal.expireTime != nil)
        _expireDate = State(initialValue: deal.expireTime ?? Date().addingTimeInterval(24 * 3600))
        _conditionsText = State(initialValue: deal.conditions.joined(separator: "\n"))

        let c = deal.campaign ?? CampaignDetails(rewardDescription: deal.benefitSummary)
        _campaignRecurrence = State(initialValue: c.recurrence)
        _campaignUnit = State(initialValue: c.progressUnit)
        _currentValText = State(initialValue: c.currentValue > 0 ? Self.formatPlainNumber(c.currentValue) : "")
        _targetValText = State(initialValue: c.targetValue > 0 ? Self.formatPlainNumber(c.targetValue) : "")
        _rewardDesc = State(initialValue: c.rewardDescription)
        _payoutTiming = State(initialValue: c.payoutTiming)
        self.onSave = onSave
    }

    private var canSave: Bool {
        !draft.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !draft.issuerName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("编辑优惠")
                    .font(.headline)
                Spacer()
            }
            .padding()

            Divider()

            Form {
                Picker("形态类型", selection: $draft.offerKind) {
                    ForEach(OfferKind.allCases) { kind in
                        Text(kind.displayName).tag(kind)
                    }
                }
                .pickerStyle(.segmented)

                TextField("机构名称", text: $draft.issuerName)
                Picker("所属分类", selection: $draft.domain) {
                    ForEach(DealDomain.allCases) { domain in
                        Text(domain.displayName).tag(domain)
                    }
                }
                TextField("标题", text: $draft.title)
                TextField("优惠力度摘要", text: $draft.benefitSummary)
                VStack(alignment: .leading, spacing: 6) {
                    TextField(
                        "适用地区",
                        text: $draft.regionScope,
                        prompt: Text("留空默认全国，如 安徽 / 苏州 / 香港 / 境外")
                    )
                    FlowLayout(spacing: 5, lineSpacing: 4) {
                        ForEach(["全国", "北京", "上海", "广东", "深圳", "广州", "江苏", "苏州", "浙江", "香港", "境外"], id: \.self) { preset in
                            let isSelected = RegionExtractor.normalize(draft.regionScope) == preset
                            Button(preset) {
                                draft.regionScope = preset
                            }
                            .buttonStyle(.plain)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(isSelected ? .white : .secondary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(isSelected ? Color.indigo : Color.secondary.opacity(0.12), in: Capsule())
                        }
                    }
                }

                if draft.offerKind == .campaign {
                    Section("活动周期与进度") {
                        Picker("活动周期", selection: $campaignRecurrence) {
                            ForEach(CampaignRecurrence.allCases) { r in
                                Text(r.displayName).tag(r)
                            }
                        }
                        Picker("进度单位", selection: $campaignUnit) {
                            ForEach(ProgressUnit.allCases) { u in
                                Text(u.displayName(for: draft.domain)).tag(u)
                            }
                        }
                        if campaignUnit != .checklist {
                            TextField("当前进度数值", text: $currentValText)
                            TextField("目标达标数值", text: $targetValText)
                        }
                        TextField("达标奖励内容", text: $rewardDesc)
                        TextField("奖励发放时间 / 规则", text: $payoutTiming)
                    }
                }

                Section("入口与券码") {
                    if draft.actionEntries.isEmpty {
                        Text("暂无核销入口或券码，可点击下方添加。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach($draft.actionEntries) { $entry in
                            VStack(alignment: .leading, spacing: 6) {
                                HStack(spacing: 8) {
                                    Picker("类型", selection: $entry.kind) {
                                        ForEach(ActionEntryKind.allCases, id: \.self) { kind in
                                            Text(kind.displayName).tag(kind)
                                        }
                                    }
                                    .labelsHidden()
                                    .frame(width: 120)

                                    TextField("标签（如 优惠码 / 报名链接）", text: $entry.label)
                                        .textFieldStyle(.roundedBorder)

                                    Button(role: .destructive) {
                                        let idToRemove = entry.id
                                        draft.actionEntries.removeAll { $0.id == idToRemove }
                                    } label: {
                                        Image(systemName: "trash")
                                    }
                                    .buttonStyle(.borderless)
                                    .foregroundStyle(.secondary)
                                    .help("删除此入口")
                                }

                                TextField("内容（券码、口令、链接或步骤）", text: $entry.value)
                                    .textFieldStyle(.roundedBorder)
                            }
                            .padding(.vertical, 3)
                        }
                    }

                    Button {
                        draft.actionEntries.append(ActionEntry(
                            kind: .couponCode,
                            label: "优惠码",
                            value: "",
                            verifiedInSource: true
                        ))
                    } label: {
                        Label("添加入口 / 券码", systemImage: "plus.circle")
                    }
                    .buttonStyle(.borderless)
                }

                Toggle("设置截止时间", isOn: $hasExpireTime)
                if hasExpireTime {
                    DatePicker("截止时间", selection: $expireDate)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("参与条件（每行一条）")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextEditor(text: $conditionsText)
                        .frame(height: 76)
                }
            }
            .formStyle(.grouped)

            Divider()

            HStack {
                if !canSave {
                    Text("请填写机构名称和标题")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
                Spacer()
                Button("取消") { dismiss() }
                    .buttonStyle(.bordered)
                    .keyboardShortcut(.cancelAction)
                Button("保存") {
                    draft.issuerName = draft.issuerName.trimmingCharacters(in: .whitespacesAndNewlines)
                    draft.title = draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
                    draft.regionScope = RegionExtractor.normalize(draft.regionScope)
                    draft.expireTime = hasExpireTime ? expireDate : nil
                    draft.conditions = conditionsText
                        .components(separatedBy: .newlines)
                        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { !$0.isEmpty }
                    draft.actionEntries = draft.actionEntries.compactMap { entry in
                        var cleaned = entry
                        cleaned.label = entry.label.trimmingCharacters(in: .whitespacesAndNewlines)
                        cleaned.value = entry.value.trimmingCharacters(in: .whitespacesAndNewlines)
                        if cleaned.label.isEmpty {
                            cleaned.label = cleaned.kind.displayName
                        }
                        if cleaned.value.isEmpty && cleaned.imagePath == nil {
                            return nil
                        }
                        return cleaned
                    }
                    draft.needsReview = false
                    if draft.offerKind != originalDeal.offerKind {
                        if draft.offerKind == .campaign {
                            draft.lifecycle = .campaign(draft.isDone ? .completed : (draft.isIgnored ? .ignored : .inProgress))
                        } else {
                            draft.lifecycle = .reward(draft.isDone ? .redeemed : (draft.isIgnored ? .ignored : .available))
                        }
                    }

                    var editedCurrentValue: Double?
                    if draft.offerKind == .campaign {
                        var c = draft.campaign ?? CampaignDetails()
                        c.recurrence = campaignRecurrence
                        c.progressUnit = campaignUnit
                        if campaignUnit != .checklist {
                            let curClean = currentValText.replacingOccurrences(of: ",", with: "").trimmingCharacters(in: .whitespaces)
                            let tgtClean = targetValText.replacingOccurrences(of: ",", with: "").trimmingCharacters(in: .whitespaces)
                            if let parsedCur = Double(curClean) {
                                let clampedCur = max(0, parsedCur)
                                let previousVal = originalDeal.campaign?.currentValue ?? 0
                                let hasLedger = originalDeal.campaign?.progressEvents.isEmpty == false
                                if hasLedger && abs(clampedCur - previousVal) > 0.0001 {
                                    editedCurrentValue = clampedCur
                                }
                                c.currentValue = clampedCur
                            }
                            if let parsedTgt = Double(tgtClean) {
                                c.targetValue = max(0, parsedTgt)
                            }
                        }
                        c.rewardDescription = rewardDesc
                        c.payoutTiming = payoutTiming
                        draft.campaign = c
                    } else {
                        draft.campaign = nil
                    }
                    onSave(draft, editedCurrentValue)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(!canSave)
            }
            .padding()
        }
        .frame(minWidth: 500, idealWidth: 520, minHeight: 540, idealHeight: 620)
    }

    private static func formatPlainNumber(_ val: Double) -> String {
        val.truncatingRemainder(dividingBy: 1) == 0 ? String(format: "%.0f", val) : String(format: "%.2f", val)
    }
}
