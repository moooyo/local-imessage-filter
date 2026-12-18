import DealRadarCore
import SwiftUI
import UniformTypeIdentifiers
#if canImport(AppKit)
import AppKit
#endif

/// `AI 识别` intake sheet with native Liquid Glass sheet chrome, inline error status card (F9), and adaptive height (D4A).
public struct AIRecognizeSheetView: View {
    let store: WorkspaceStore
    let onOpenSettingsTab: (SettingsTab) -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var draft = AIRecognitionDraft()
    @State private var showFileImporter = false
    @State private var isDropTargeted = false
    @State private var isRunningRealAI = false
    @State private var realOutcome: ManualAIRecognitionOutcome?
    @State private var errorMessage: String?

    private func selectableIssuers(for kind: AIRecognitionResultKind) -> [CanonicalIssuer] {
        IssuerRegistry.allIssuers.filter { kind != .card || $0.domain == .bank }
    }

    public init(
        store: WorkspaceStore,
        onOpenSettingsTab: @escaping (SettingsTab) -> Void
    ) {
        self.init(store: store, draft: AIRecognitionDraft(), onOpenSettingsTab: onOpenSettingsTab)
    }

    init(
        store: WorkspaceStore,
        draft: AIRecognitionDraft,
        outcome: ManualAIRecognitionOutcome? = nil,
        isRunning: Bool = false,
        errorMessage: String? = nil,
        onOpenSettingsTab: @escaping (SettingsTab) -> Void
    ) {
        self.store = store
        self.onOpenSettingsTab = onOpenSettingsTab
        _draft = State(initialValue: draft)
        _isRunningRealAI = State(initialValue: isRunning)
        _realOutcome = State(initialValue: outcome)
        _errorMessage = State(initialValue: errorMessage)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("AI 识别", systemImage: "sparkles")
                .font(DRFont.sheetTitle)
                .foregroundStyle(DRColor.ink)

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    inputArea

                    if isRunningRealAI {
                        HStack(spacing: 10) {
                            ProgressView().controlSize(.small)
                            Text("正在识别…")
                                .font(DRFont.footnote)
                                .foregroundStyle(DRColor.dim)
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .drElevatedCard(cornerRadius: 11)
                    }

                    if let errorMessage {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(DRColor.danger)
                            Text(errorMessage)
                                .font(DRFont.footnote)
                                .foregroundStyle(DRColor.danger)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(DRColor.dangerTint, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .strokeBorder(DRColor.danger.opacity(0.28), lineWidth: 0.75)
                        }
                    }

                    if let realOutcome {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 8) {
                                Image(systemName: realOutcome.queuedOffline ? "clock.badge.exclamationmark" : "checkmark.circle.fill")
                                    .foregroundStyle(realOutcome.queuedOffline ? DRColor.gold : DRColor.good)
                                Text(realOutcome.statusMessage)
                                    .font(DRFont.calloutStrong)
                            }
                            if realOutcome.queuedOffline {
                                Button("检查本机 oMLX 设置…") {
                                    dismiss()
                                    onOpenSettingsTab(.sources)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            } else if let id = (realOutcome.discoveredOfferIds + realOutcome.mergedOfferIds).first {
                                Button("查看活动") {
                                    store.openOffer(id: id)
                                    dismiss()
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(realOutcome.queuedOffline ? DRColor.sand : DRColor.mint, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .strokeBorder((realOutcome.queuedOffline ? DRColor.gold : DRColor.good).opacity(0.25), lineWidth: 0.75)
                        }
                    }

                    if let result = Binding($draft.result) {
                        pipelineBar(result.wrappedValue.steps)
                        reviewCard(result)
                    }
                }
            }
            .scrollEdgeEffectStyle(.soft, for: .bottom)

            SheetFooterBar {
                Button(draft.result == nil ? "关闭" : "取消") { dismiss() }
                    .buttonStyle(.bordered)
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("ai-recognize.close")

                if let result = draft.result {
                    commitActionButton(for: result)
                }
            }
        }
        .padding(20)
        .frame(width: 560)
        .frame(minHeight: 320, maxHeight: 560)
        .fileImporter(
            isPresented: $showFileImporter,
            allowedContentTypes: [.image]
        ) { outcome in
            switch outcome {
            case .success(let url):
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                do {
                    attachImage(try Data(contentsOf: url), name: url.lastPathComponent)
                } catch {
                    errorMessage = error.localizedDescription
                }
            case .failure(let err):
                errorMessage = err.localizedDescription
            }
        }
    }

    private var inputArea: some View {
        VStack(alignment: .leading, spacing: 10) {
            ZStack(alignment: .topLeading) {
                AIRecognitionPasteEditor(text: $draft.text, onPasteImage: attachPastedImage)
                    .frame(minHeight: 78, maxHeight: 104)

                if draft.text.isEmpty {
                    Text("粘贴或输入活动文案、短信、链接，或用 ⌘V 粘贴截图 / 拖入图片…")
                        .font(DRFont.callout)
                        .foregroundStyle(DRColor.dim)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 7)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }

            if let imageName = draft.imageName {
                HStack(spacing: 10) {
                    #if canImport(AppKit)
                    if let data = draft.imageData, let nsImage = NSImage(data: data) {
                        Image(nsImage: nsImage)
                            .resizable()
                            .scaledToFill()
                            .frame(width: 56, height: 44)
                            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    } else {
                        Image(systemName: "photo")
                            .frame(width: 56, height: 44)
                            .background(DRColor.tint, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                    #endif
                    VStack(alignment: .leading, spacing: 2) {
                        Text(imageName)
                            .font(DRFont.footnote.weight(.medium))
                            .lineLimit(1)
                    }
                    Spacer()
                    Button {
                        draft.imageData = nil
                        draft.imageName = nil
                        clearRecognitionResult()
                    } label: {
                        Label("移除图片", systemImage: "xmark")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(DRColor.paper, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            }

            // Quick synthetic sample chips (preview mode only)
            if store.isSyntheticPreview {
                HStack(spacing: 6) {
                    Text("示例：")
                        .font(DRFont.caption)
                        .foregroundStyle(DRColor.dim)
                    ForEach(AIRecognitionSampleKind.allCases) { kind in
                        Button(kind.title) {
                            draft = store.sampleDraft(for: kind)
                            draft.result = store.runAIRecognition(
                                text: draft.text,
                                imageData: draft.imageData,
                                imageName: draft.imageName,
                                sampleKind: kind
                            )
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .tint(draft.sampleKind == kind ? DRColor.accent : nil)
                    }
                    Spacer()
                }
            }

            HStack(spacing: 8) {
                Button {
                    pasteImageFromPasteboard()
                } label: {
                    Label("粘贴图片", systemImage: "doc.on.clipboard")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button {
                    showFileImporter = true
                } label: {
                    Label("选择图片…", systemImage: "photo.badge.plus")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Spacer()

                if draft.hasInput || realOutcome != nil {
                    Button("清空") {
                        draft = AIRecognitionDraft()
                        realOutcome = nil
                        errorMessage = nil
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                Button {
                    errorMessage = nil
                    realOutcome = nil
                    if !store.isSyntheticPreview {
                        isRunningRealAI = true
                        let textInput = draft.text
                        let imgData = draft.imageData
                        let imageExtension = URL(filePath: draft.imageName ?? "").pathExtension.lowercased()
                        Task {
                            defer { isRunningRealAI = false }
                            do {
                                realOutcome = try await store.recognizeManualInputWithAI(
                                    text: textInput,
                                    imageData: imgData,
                                    imageExtension: imageExtension.isEmpty ? "png" : imageExtension
                                )
                            } catch {
                                errorMessage = error.localizedDescription
                            }
                        }
                    } else {
                        draft.result = store.runAIRecognition(
                            text: draft.text,
                            imageData: draft.imageData,
                            imageName: draft.imageName,
                            sampleKind: draft.sampleKind
                        )
                    }
                } label: {
                    Label(isRunningRealAI ? "识别中…" : "开始 AI 识别", systemImage: "sparkles")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)
                .disabled(!draft.hasInput || realOutcome != nil)
            }
        }
        .padding(12)
        .background(isDropTargeted ? DRColor.tint.opacity(0.48) : DRColor.page,
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(DRColor.accent, style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
                    .allowsHitTesting(false)
            } else {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(DRColor.cardBorder, lineWidth: 0.75)
                    .allowsHitTesting(false)
            }
        }
        .onPasteCommand(of: [.image]) { providers in
            guard !isRunningRealAI else { return }
            _ = handleImageDrop(providers, imageName: "已粘贴图片.png")
        }
        .onDrop(of: [.image, .fileURL], isTargeted: $isDropTargeted) { providers in
            guard !isRunningRealAI else { return false }
            return handleImageDrop(providers)
        }
        .disabled(isRunningRealAI)
        .onChange(of: draft.text) {
            if let result = draft.result, result.rawText == draft.text.trimmingCharacters(in: .whitespacesAndNewlines) { return }
            clearRecognitionResult()
        }
    }

    private func pipelineBar(_ steps: [String]) -> some View {
        HStack(spacing: 6) {
            ForEach(Array(steps.enumerated()), id: \.offset) { idx, step in
                HStack(spacing: 4) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(DRFont.micro)
                        .foregroundStyle(DRColor.good)
                    Text(step)
                        .font(DRFont.caption.weight(.medium))
                        .foregroundStyle(DRColor.good)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(DRColor.mint, in: Capsule())

                if idx < steps.count - 1 {
                    Image(systemName: "chevron.right")
                        .font(DRFont.micro)
                        .foregroundStyle(DRColor.dim)
                }
            }
            Spacer()
        }
    }

    private func reviewCard(_ result: Binding<AIRecognitionResult>) -> some View {
        let snapshot = result.wrappedValue
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                IssuerMarkView(issuer: snapshot.issuerKey, size: 24)
                Text(snapshot.kind == .card ? "识别到银行卡" : "识别到优惠活动")
                    .font(DRFont.subheadlineStrong)
                Spacer()
                SemanticTag(dedupLabel(snapshot.dedupStatus), tone: dedupTone(snapshot.dedupStatus))
            }

            Picker("机构", selection: result.issuerKey) {
                ForEach(selectableIssuers(for: snapshot.kind), id: \.key) { issuer in
                    Text(issuer.canonicalName).tag(issuer.key)
                }
            }

            if snapshot.kind == .card {
                HStack(spacing: 8) {
                    TextField("卡片名称", text: result.cardName)
                        .textFieldStyle(.roundedBorder)
                    TextField("卡号后四位", text: result.cardLast4)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 110)
                }
                CardClassificationFields(
                    network: result.cardNetwork,
                    tier: result.cardTier,
                    type: result.cardType
                )
            } else {
                TextField("活动名称", text: result.title)
                    .textFieldStyle(.roundedBorder)
                TextField("优惠收益与门槛", text: result.benefit)
                    .textFieldStyle(.roundedBorder)
                HStack(spacing: 8) {
                    Picker("类别", selection: result.category) {
                        ForEach(OfferCategory.allCases, id: \.self) { cat in
                            Text(offerCategoryDisplay(cat)).tag(cat)
                        }
                    }
                }
                HStack(spacing: 8) {
                    TextField("截止时间（选填）", text: result.deadline)
                        .textFieldStyle(.roundedBorder)
                    TextField("条件 / 参与路径", text: result.conditionSummary)
                        .textFieldStyle(.roundedBorder)
                }
            }
        }
        .padding(14)
        .drElevatedCard(cornerRadius: 12)
    }

    @ViewBuilder
    private func commitActionButton(for result: AIRecognitionResult) -> some View {
        switch result.dedupStatus {
        case .inTrash:
            Button("前往回收站恢复") {
                dismiss()
                onOpenSettingsTab(.hiddenTrash)
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)

        case .dismissed:
            Button("前往不感兴趣恢复") {
                dismiss()
                onOpenSettingsTab(.hiddenTrash)
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)

        case .existingCard:
            Button("查看已有卡片") { commit(result) }
                .buttonStyle(.bordered)

        case .merge:
            Button("确认合并来源") { commit(result) }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)

        case .new:
            Button(result.kind == .card ? "确认录入卡片" : "确认入库") { commit(result) }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
        }
    }

    private func commit(_ result: AIRecognitionResult) {
        if result.kind == .card && result.dedupStatus == .new,
           !result.cardLast4.isEmpty && !isCardTail(result.cardLast4) {
            errorMessage = "银行卡尾号需为 4 位数字。"
            return
        }
        do {
            try store.commitAIRecognitionResult(result)
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func handleImageDrop(_ providers: [NSItemProvider], imageName: String = "拖入图片.png") -> Bool {
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                    guard let data = item as? Data, let url = URL(dataRepresentation: data, relativeTo: nil) else { return }
                    if let imgData = try? Data(contentsOf: url) {
                        Task { @MainActor in
                            attachImage(imgData, name: url.lastPathComponent)
                        }
                    }
                }
                return true
            }
            if let type = provider.registeredTypeIdentifiers.first(where: { UTType($0)?.conforms(to: .image) == true }) {
                provider.loadDataRepresentation(forTypeIdentifier: type) { data, _ in
                    guard let data else { return }
                    Task { @MainActor in
                        guard let image = AIRecognitionTextView.pngImage(data, type: type) else { return }
                        attachImage(image, name: imageName)
                    }
                }
                return true
            }
        }
        return false
    }

    private func pasteImageFromPasteboard() {
        #if canImport(AppKit)
        if let image = AIRecognitionTextView.clipboardImage(from: .general) {
            attachPastedImage(image)
        } else {
            errorMessage = "剪贴板中没有可用图片，请先截图或复制图片。"
        }
        #endif
    }

    private func attachPastedImage(_ image: Data) {
        attachImage(image, name: "已粘贴图片.png")
    }

    private func attachImage(_ data: Data, name: String) {
        // Item providers can finish after recognition has started.
        guard !isRunningRealAI else { return }
        guard NSImage(data: data) != nil else {
            errorMessage = "请选择有效图片。"
            return
        }
        draft.imageData = data
        draft.imageName = name
        clearRecognitionResult()
    }

    private func clearRecognitionResult() {
        draft.sampleKind = nil
        draft.result = nil
        realOutcome = nil
        errorMessage = nil
    }

    private func dedupLabel(_ status: AIRecognitionDedupStatus) -> String {
        switch status {
        case .new: return "新增"
        case .merge: return "命中已有活动 · 合并来源"
        case .inTrash: return "已在回收站中"
        case .dismissed: return "已在不感兴趣中"
        case .existingCard: return "已有相同卡片"
        }
    }

    private func dedupTone(_ status: AIRecognitionDedupStatus) -> SemanticTag.Tone {
        switch status {
        case .new: return .positive
        case .merge: return .accent
        case .inTrash, .dismissed: return .warning
        case .existingCard: return .neutral
        }
    }
}

// MARK: - Manual Creation Sheet (F5, D4A, D6A)

public enum ManualCreateKind: String, CaseIterable, Identifiable, Hashable, Sendable {
    case offer
    case tracking
    case entitlement
    case card
    case account

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .offer: return "新建优惠"
        case .tracking: return "新建跟踪"
        case .entitlement: return "新建权益"
        case .card: return "新建卡片"
        case .account: return "新建账户 / 会籍"
        }
    }

    public var shortMenuTitle: String {
        switch self {
        case .offer: return "优惠"
        case .tracking: return "跟踪"
        case .entitlement: return "权益"
        case .card: return "卡片"
        case .account: return "账户 / 会籍"
        }
    }

    public var systemImage: String {
        switch self {
        case .offer: return "safari"
        case .tracking: return "calendar.badge.checkmark"
        case .entitlement: return "wallet.bifold"
        case .card: return "creditcard"
        case .account: return "person.crop.circle"
        }
    }
}

public struct ManualCreateSheetView: View {
    let store: WorkspaceStore
    let kind: ManualCreateKind
    @Environment(\.dismiss) private var dismiss

    @State private var issuer: String
    @State private var title = ""
    @State private var benefit = ""
    @State private var category: OfferCategory = .directDiscount
    @State private var deadline = ""
    @State private var cadence = ""
    @State private var path = ""
    @State private var notes = ""
    @State private var last4 = ""
    @State private var region = "中国内地"
    @State private var valueDisplay = ""
    @State private var credentialCode = ""
    @State private var family: WalletFamily
    @State private var selectedOfferIdForTracking = ""
    @State private var trackingMode: TrackingMode
    @State private var holdingId = ""
    @State private var initialBalance = ""
    @State private var cardNetwork: CardNetwork = .unionpay
    @State private var cardTier: CardTier = .platinum
    @State private var cardType: CardType = .credit
    @State private var errorMessage: String?

    private enum TrackingMode: Hashable { case manual, existing }

    private var selectableIssuers: [CanonicalIssuer] {
        IssuerRegistry.allIssuers.filter { issuer in
            switch kind {
            case .card: return issuer.domain == .bank
            case .account: return issuer.domain == .airline || issuer.domain == .payment || issuer.domain == .bank
            default: return true
            }
        }
    }

    private var untrackedOffers: [OfferRecord] {
        let tracked = Set(store.trackedCampaigns(filter: .all).map(\.id))
        return store.activeOffers.filter { !tracked.contains($0.id) }
    }

    private var canSubmit: Bool {
        if kind == .tracking && trackingMode == .existing {
            return !selectedOfferIdForTracking.isEmpty
        }
        return !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public init(store: WorkspaceStore, kind: ManualCreateKind) {
        self.init(store: store, kind: kind, tracksExistingOffer: false, entitlementFamily: .voucherInstance)
    }

    init(store: WorkspaceStore, kind: ManualCreateKind, tracksExistingOffer: Bool,
         entitlementFamily: WalletFamily = .voucherInstance) {
        self.store = store
        self.kind = kind
        let defaultIssuer = kind == .account ? "中国国航" : "招商银行"
        _issuer = State(initialValue: defaultIssuer)
        _trackingMode = State(initialValue: tracksExistingOffer ? .existing : .manual)
        _family = State(initialValue: entitlementFamily)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(kind.title)
                .font(DRFont.sheetTitle)
                .foregroundStyle(DRColor.ink)

            VStack(alignment: .leading, spacing: 10) {
                switch kind {
                case .offer:
                    formRow("机构") { issuerPicker }
                    formRow("活动名称") {
                        TextField("活动名称", text: $title, prompt: Text("必填，如：周末餐饮满减"))
                            .labelsHidden()
                            .textFieldStyle(.roundedBorder)
                    }
                    formRow("优惠与门槛") {
                        TextField("优惠与门槛", text: $benefit, prompt: Text("如：满 100 减 20"))
                            .labelsHidden()
                            .textFieldStyle(.roundedBorder)
                    }
                    formRow("类别") { categoryPicker }
                    formRow("截止时间") {
                        TextField("截止时间", text: $deadline, prompt: Text("选填，如 2026-12-31"))
                            .labelsHidden()
                            .textFieldStyle(.roundedBorder)
                    }
                    formRow("活动频次") {
                        TextField("活动频次", text: $cadence, prompt: Text("选填，如每月限 2 次"))
                            .labelsHidden()
                            .textFieldStyle(.roundedBorder)
                    }
                    formRow("参与路径") {
                        TextField("参与路径", text: $path, prompt: Text("选填，如掌上生活 App 报名"))
                            .labelsHidden()
                            .textFieldStyle(.roundedBorder)
                    }
                    formRow("备注") {
                        TextField("备注", text: $notes, prompt: Text("选填"))
                            .labelsHidden()
                            .textFieldStyle(.roundedBorder)
                    }

                case .tracking:
                    let candidates = untrackedOffers
                    if !candidates.isEmpty {
                        formRow("方式") {
                            Picker("方式", selection: $trackingMode) {
                                Text("手动新建跟踪").tag(TrackingMode.manual)
                                Text("从已有活动加入").tag(TrackingMode.existing)
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                        }
                    }
                    if trackingMode == .existing {
                        formRow("选择活动") {
                            Picker("选择活动", selection: $selectedOfferIdForTracking) {
                                Text("请选择…").tag("")
                                ForEach(candidates, id: \.id) { offer in
                                    Text("\(offer.issuer) · \(offer.title)").tag(offer.id)
                                }
                            }
                            .labelsHidden()
                        }
                    } else {
                        formRow("机构") { issuerPicker }
                        formRow("跟踪名称") {
                            TextField("跟踪名称", text: $title, prompt: Text("必填，如：12 月月度消费挑战"))
                                .labelsHidden()
                                .textFieldStyle(.roundedBorder)
                        }
                        formRow("类别") { categoryPicker }
                        formRow("截止时间") {
                            TextField("截止时间", text: $deadline, prompt: Text("选填，如 2026-12-31"))
                                .labelsHidden()
                                .textFieldStyle(.roundedBorder)
                        }
                        formRow("活动频次") {
                            TextField("活动频次", text: $cadence, prompt: Text("选填"))
                                .labelsHidden()
                                .textFieldStyle(.roundedBorder)
                        }
                        formRow("说明") {
                            TextField("说明", text: $notes, prompt: Text("选填"))
                                .labelsHidden()
                                .textFieldStyle(.roundedBorder)
                        }
                    }

                case .entitlement:
                    formRow("机构") { issuerPicker }
                    formRow("权益名称") {
                        TextField("权益名称", text: $title, prompt: Text("必填，如：星巴克满 30 减 15"))
                            .labelsHidden()
                            .textFieldStyle(.roundedBorder)
                    }
                    formRow("面额 / 次数") {
                        TextField("面额或次数", text: $valueDisplay, prompt: Text("如：¥15 / 1 张"))
                            .labelsHidden()
                            .textFieldStyle(.roundedBorder)
                    }
                    formRow("类型") {
                        Picker("类型", selection: $family) {
                            Text("单张券").tag(WalletFamily.voucherInstance)
                            Text("共享点数池").tag(WalletFamily.allowancePool)
                            Text("领取资格").tag(WalletFamily.recurringClaimRight)
                            Text("积分里程").tag(WalletFamily.pointsMilesAccount)
                        }
                        .labelsHidden()
                    }
                    formRow("绑定卡片") {
                        Picker("绑定卡片 / 账户", selection: $holdingId) {
                            Text("独立权益（不绑定）").tag("")
                            ForEach(store.holdings, id: \.id) { holding in
                                Text("\(holding.canonicalInstitution) · \(holding.name)").tag(holding.id)
                            }
                        }
                        .labelsHidden()
                    }
                    if family == .allowancePool || family == .pointsMilesAccount {
                        formRow(family == .pointsMilesAccount ? "初始里程" : "初始点数") {
                            TextField("初始余额", text: $initialBalance, prompt: Text("如：6"))
                                .labelsHidden()
                                .textFieldStyle(.roundedBorder)
                        }
                    }
                    if family == .voucherInstance {
                        formRow("券码") {
                            TextField("券码", text: $credentialCode, prompt: Text("选填"))
                                .labelsHidden()
                                .textFieldStyle(.roundedBorder)
                        }
                    }
                    formRow("有效期") {
                        TextField("有效期", text: $deadline, prompt: Text("选填，如 2026-12-31"))
                            .labelsHidden()
                            .textFieldStyle(.roundedBorder)
                    }

                case .card, .account:
                    formRow("机构") { issuerPicker }
                    formRow(kind == .card ? "卡片名称" : "账户名称") {
                        TextField(
                            kind == .card ? "卡片名称" : "账户 / 会籍名称",
                            text: $title,
                            prompt: Text(kind == .card ? "必填，如：经典白金卡" : "必填，如：凤凰知音金卡")
                        )
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                    }
                    if kind == .card {
                        formRow("卡类型") {
                            Picker("卡类型", selection: $cardType) {
                                Text("信用卡").tag(CardType.credit)
                                Text("借记卡").tag(CardType.debit)
                            }
                            .labelsHidden()
                        }
                        formRow("卡组织") {
                            Picker("卡组织", selection: $cardNetwork) {
                                Text("银联").tag(CardNetwork.unionpay)
                                Text("Visa").tag(CardNetwork.visa)
                                Text("万事达").tag(CardNetwork.mastercard)
                                Text("美国运通").tag(CardNetwork.amex)
                                Text("JCB").tag(CardNetwork.jcb)
                            }
                            .labelsHidden()
                        }
                        formRow("等级") {
                            Picker("等级", selection: $cardTier) {
                                Text("普卡").tag(CardTier.classic)
                                Text("金卡").tag(CardTier.gold)
                                Text("白金卡").tag(CardTier.platinum)
                                Text("无限 / 钻石").tag(CardTier.infinite)
                            }
                            .labelsHidden()
                        }
                    }
                    formRow(kind == .card ? "尾号" : "会员号") {
                        TextField(
                            kind == .card ? "尾号" : "会员号 / 尾号",
                            text: $last4,
                            prompt: Text(kind == .card ? "选填，4 位数字" : "选填，支持字母与数字")
                        )
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                    }
                    formRow("地区") {
                        TextField("地区", text: $region, prompt: Text("选填，如中国内地"))
                            .labelsHidden()
                            .textFieldStyle(.roundedBorder)
                    }
                }
            }
            .padding(14)
            .drElevatedCard(cornerRadius: 12)

            if let errorMessage {
                Text(errorMessage)
                    .font(DRFont.caption)
                    .foregroundStyle(DRColor.danger)
            }

            SheetFooterBar {
                Button("取消") { dismiss() }
                    .buttonStyle(.bordered)
                    .keyboardShortcut(.cancelAction)
                Button("保存") { submit() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canSubmit)
            }
        }
        .padding(20)
        .frame(width: 450)
        .onAppear {
            if let key = store.selectedInstitutionKey,
               let known = selectableIssuers.first(where: { $0.key == key }) {
                issuer = known.canonicalName
            }
        }
    }

    private var issuerPicker: some View {
        Picker("机构", selection: $issuer) {
            ForEach(selectableIssuers, id: \.canonicalName) { iss in
                Text(iss.canonicalName).tag(iss.canonicalName)
            }
        }
        .labelsHidden()
    }

    private var categoryPicker: some View {
        Picker("类别", selection: $category) {
            ForEach(OfferCategory.allCases, id: \.self) { cat in
                Text(offerCategoryDisplay(cat)).tag(cat)
            }
        }
        .labelsHidden()
    }

    private func formRow<Control: View>(_ label: String, @ViewBuilder control: () -> Control) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Text(label)
                .font(DRFont.callout)
                .foregroundStyle(DRColor.dim)
                .frame(width: 80, alignment: .trailing)
            control()
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func submit() {
        do {
            switch kind {
            case .offer:
                let created = try store.createManualOffer(
                    issuer: issuer, title: title, benefit: benefit.isEmpty ? title : benefit,
                    category: category,
                    deadline: deadline.isEmpty ? nil : deadline,
                    cadence: cadence.isEmpty ? nil : cadence,
                    path: path.isEmpty ? nil : path,
                    notes: notes.isEmpty ? nil : notes
                )
                store.openOffer(id: created.id, fromTitle: "新建优惠")

            case .tracking:
                if trackingMode == .existing {
                    _ = store.toggleTracking(offerId: selectedOfferIdForTracking)
                    store.openTrackedOffer(id: selectedOfferIdForTracking, fromTitle: "新建跟踪")
                } else {
                    let created = try store.createManualOffer(
                        issuer: issuer, title: title, benefit: benefit.isEmpty ? title : benefit,
                        category: category,
                        deadline: deadline.isEmpty ? nil : deadline,
                        cadence: cadence.isEmpty ? nil : cadence,
                        path: nil,
                        notes: notes.isEmpty ? nil : notes
                    )
                    _ = store.toggleTracking(offerId: created.id)
                    store.openTrackedOffer(id: created.id, fromTitle: "新建跟踪")
                }

            case .entitlement:
                let linkedHoldingId = holdingId.isEmpty ? nil : holdingId
                var balance: Double?
                if (family == .allowancePool || family == .pointsMilesAccount), !initialBalance.isEmpty {
                    guard let amount = Double(initialBalance), amount.isFinite, amount >= 0 else {
                        errorMessage = "请输入有效的非负余额。"
                        return
                    }
                    balance = amount
                }
                let created = try store.createManualEntitlement(
                    issuer: issuer, title: title, valueDisplay: valueDisplay,
                    family: family, holdingId: linkedHoldingId,
                    expiresAt: deadline, credentialCode: family == .voucherInstance ? credentialCode : nil,
                    initialPoints: balance
                )
                store.openEntitlement(id: created.id, holdingId: linkedHoldingId, fromTitle: "新建权益")

            case .card, .account:
                let trimmedTail = last4.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmedTail.isEmpty {
                    if kind == .card {
                        guard isCardTail(trimmedTail) else {
                            errorMessage = "银行卡尾号需为 4 位数字。"
                            return
                        }
                    } else {
                        guard trimmedTail.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else {
                            errorMessage = "会员号 / 账号尾号只能使用字母或数字。"
                            return
                        }
                    }
                }
                _ = try store.createManualHolding(
                    kind: kind == .card ? .card : .account,
                    institution: issuer,
                    name: title,
                    network: kind == .card ? cardNetwork : nil,
                    tier: kind == .card ? cardTier : nil,
                    cardType: kind == .card ? cardType : nil,
                    last4: trimmedTail.isEmpty ? nil : trimmedTail,
                    region: region.isEmpty ? nil : region
                )
                store.openSpace(.wallet)
            }
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

private func isCardTail(_ value: String) -> Bool {
    value.count == 4 && value.allSatisfy { $0.isASCII && $0.isNumber }
}

private struct CardClassificationFields: View {
    @Binding var network: CardNetwork
    @Binding var tier: CardTier
    @Binding var type: CardType

    var body: some View {
        Picker("卡类型", selection: $type) {
            Text("信用卡").tag(CardType.credit)
            Text("借记卡").tag(CardType.debit)
        }
        Picker("卡组织", selection: $network) {
            Text("银联").tag(CardNetwork.unionpay)
            Text("Visa").tag(CardNetwork.visa)
            Text("万事达").tag(CardNetwork.mastercard)
            Text("美国运通").tag(CardNetwork.amex)
            Text("JCB").tag(CardNetwork.jcb)
        }
        Picker("等级", selection: $tier) {
            Text("普卡").tag(CardTier.classic)
            Text("金卡").tag(CardTier.gold)
            Text("白金卡").tag(CardTier.platinum)
            Text("无限 / 钻石").tag(CardTier.infinite)
        }
    }
}
