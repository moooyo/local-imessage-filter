import DealRadarCore
import SwiftUI
import UniformTypeIdentifiers
#if canImport(AppKit)
import AppKit
#endif
#if canImport(CoreImage)
import CoreImage
#endif

/// `AI 识别` intake sheet with native Liquid Glass sheet chrome, inline error status card (F9), and adaptive height (D4A).
public struct AIRecognizeSheetView: View {
    let store: WorkspaceStore
    let onOpenSettingsTab: (SettingsTab) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var draft = AIRecognitionDraft()
    @State private var detectedURLs: [String] = []
    @State private var attachedImageHasQRCode = false
    #if canImport(AppKit)
    @State private var attachedThumbnail: NSImage?
    #endif
    @State private var showFileImporter = false
    @State private var isDropTargeted = false
    @State private var isRunningRealAI = false
    @State private var realOutcome: ManualAIRecognitionOutcome?
    @State private var errorMessage: String?
    @State private var qrScanTask: Task<Void, Never>?

    private nonisolated static let linkDetector: NSDataDetector? = try? NSDataDetector(
        types: NSTextCheckingResult.CheckingType.link.rawValue
    )

    private struct DoneResultRowItem: Identifiable {
        let id: String
        let badge: String
        let tone: SemanticTag.Tone
        let text: String
        let onOpen: (() -> Void)?
    }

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
        _detectedURLs = State(initialValue: Self.extractDetectedURLs(from: draft.text))
        _attachedImageHasQRCode = State(initialValue: Self.detectQRCode(in: draft.imageData))
        #if canImport(AppKit)
        _attachedThumbnail = State(initialValue: draft.imageData.flatMap { PosterImageCache.decodeThumbnail(from: $0, maxPixelSize: 120) })
        #endif
        _isRunningRealAI = State(initialValue: isRunning)
        _realOutcome = State(initialValue: outcome)
        _errorMessage = State(initialValue: errorMessage)
    }

    private var isDoneSuccess: Bool {
        if let realOutcome, !realOutcome.queuedOffline {
            return true
        }
        return false
    }

    private nonisolated static func extractDetectedURLs(from text: String) -> [String] {
        guard !text.isEmpty, let detector = Self.linkDetector else {
            return []
        }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        var seen: Set<String> = []
        var result: [String] = []
        for match in detector.matches(in: text, options: [], range: range) {
            guard let url = match.url, let host = url.host else { continue }
            let path = url.path
            let display = path.isEmpty || path == "/" ? host : "\(host)\(path.prefix(12))…"
            if seen.insert(display).inserted {
                result.append(display)
            }
        }
        return result
    }

    private var modelReadyState: (isReady: Bool, label: String) {
        guard let runtime = store.runtime else {
            return (true, "本机模型就绪")
        }
        switch runtime.aiHealth {
        case .ready: return (true, "本机模型就绪")
        case .modelMissing(let m, _): return (false, "缺少模型 \(m)")
        case .offline: return (false, "本机模型离线")
        }
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let realOutcome, !realOutcome.queuedOffline {
                doneStateView(realOutcome)
            } else {
                inputStateView
            }
        }
        .padding(.vertical, 20)
        .padding(.horizontal, 24)
        .frame(width: 640)
        .drOpaqueSheetSurface()
        .fileImporter(
            isPresented: $showFileImporter,
            allowedContentTypes: [.image]
        ) { outcome in
            switch outcome {
            case .success(let url):
                Task {
                    let result: Result<Data, Error> = await Task.detached(priority: .userInitiated) {
                        let scoped = url.startAccessingSecurityScopedResource()
                        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                        return Result { try Data(contentsOf: url) }
                    }.value
                    switch result {
                    case .success(let data):
                        attachImage(data, name: url.lastPathComponent)
                    case .failure(let err):
                        errorMessage = err.localizedDescription
                    }
                }
            case .failure(let err):
                errorMessage = err.localizedDescription
            }
        }
        .onDisappear {
            qrScanTask?.cancel()
            qrScanTask = nil
        }
    }

    private var inputStateView: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 14) {
                // Header matching AIRecognize.dc.html
                HStack(spacing: 12) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(DRColor.accent)
                        .frame(width: 36, height: 36)
                        .background(DRColor.tint, in: RoundedRectangle(cornerRadius: 10, style: .continuous))

                    VStack(alignment: .leading, spacing: 2) {
                        Text("AI 识别")
                            .font(DRFont.sheetTitle)
                            .foregroundStyle(DRColor.ink)
                        Text("粘贴短信、链接或截图，本机识别后直接入库")
                            .font(DRFont.footnote)
                            .foregroundStyle(DRColor.dim)
                    }
                    Spacer()
                }

                Group {
                    if draft.result != nil {
                        ScrollView {
                            inputStackBody
                                .padding(.bottom, 8)
                        }
                        .frame(maxHeight: 540)
                        .scrollEdgeEffectStyle(.soft, for: .bottom)
                        .clipped()
                    } else {
                        inputStackBody
                    }
                }
            }

            SheetFooterBar {
                if realOutcome?.queuedOffline == true {
                    Button("继续识别") {
                        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) {
                            qrScanTask?.cancel()
                            draft = AIRecognitionDraft()
                            #if canImport(AppKit)
                            attachedThumbnail = nil
                            #endif
                            attachedImageHasQRCode = false
                            detectedURLs = []
                            realOutcome = nil
                            errorMessage = nil
                        }
                    }
                    .buttonStyle(.drNeutral)

                    Button("完成") { dismiss() }
                        .buttonStyle(.drPrimary)
                        .keyboardShortcut(.defaultAction)
                } else {
                    Button("取消") { dismiss() }
                        .buttonStyle(.drNeutral)
                        .keyboardShortcut(.cancelAction)
                        .accessibilityIdentifier("ai-recognize.close")

                    if let result = draft.result {
                        commitActionButton(for: result)
                    } else {
                        Button {
                            triggerRecognition()
                        } label: {
                            if isRunningRealAI {
                                Text("识别中…")
                            } else {
                                HStack(spacing: 5) {
                                    Text("开始识别")
                                    Text("⌘↩")
                                        .opacity(0.75)
                                }
                            }
                        }
                        .buttonStyle(.drPrimary)
                        .keyboardShortcut(.return, modifiers: .command)
                        .disabled(!draft.hasInput || isRunningRealAI || realOutcome != nil)
                    }
                }
            }
        }
    }

    private var inputStackBody: some View {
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
                .background(DRColor.popoverCard, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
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
                .background(DRColor.dangerTint, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }

            if let realOutcome, realOutcome.queuedOffline {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Image(systemName: "clock.badge.exclamationmark")
                            .foregroundStyle(DRColor.gold)
                        Text(realOutcome.statusMessage)
                            .font(DRFont.calloutStrong)
                            .foregroundStyle(DRColor.ink)
                    }
                    Button("检查本机 oMLX 设置…") {
                        dismiss()
                        onOpenSettingsTab(.sources)
                    }
                    .buttonStyle(.drCompactNeutral)
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(DRColor.sand, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }

            if let result = Binding($draft.result) {
                pipelineBar(result.wrappedValue.steps)
                reviewCard(result)
            }
        }
    }

    /// Completed state matching `AIDone.dc.html`.
    private func doneStateView(_ outcome: ManualAIRecognitionOutcome) -> some View {
        let rows = doneResultRows(for: outcome)

        return VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 12) {
                    Image(systemName: "checkmark")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(DRColor.good)
                        .frame(width: 36, height: 36)
                        .background(DRColor.mint, in: Circle())

                    VStack(alignment: .leading, spacing: 2) {
                        Text("已识别并入库")
                            .font(DRFont.sheetTitle)
                            .foregroundStyle(DRColor.ink)
                        Text(doneSubtitle(for: outcome))
                            .font(DRFont.footnote)
                            .foregroundStyle(DRColor.dim)
                            .monospacedDigit()
                    }
                    Spacer()
                }

                VStack(spacing: 0) {
                    ForEach(Array(rows.enumerated()), id: \.element.id) { idx, item in
                        if idx > 0 { Rectangle().fill(DRColor.line).frame(height: 1) }
                        doneResultRow(badge: item.badge, tone: item.tone, text: item.text, onOpen: item.onOpen)
                    }
                }
                .background(DRColor.popoverCard, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(DRColor.line, lineWidth: 0.5)
                        .allowsHitTesting(false)
                }
            }

            SheetFooterBar {
                Button("继续识别") {
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) {
                        qrScanTask?.cancel()
                        draft = AIRecognitionDraft()
                        #if canImport(AppKit)
                        attachedThumbnail = nil
                        #endif
                        attachedImageHasQRCode = false
                        detectedURLs = []
                        realOutcome = nil
                        errorMessage = nil
                    }
                }
                .buttonStyle(.drNeutral)

                Button("完成") { dismiss() }
                    .buttonStyle(.drPrimary)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .onKeyPress(.escape) {
            dismiss()
            return .handled
        }
    }

    private func doneSubtitle(for outcome: ManualAIRecognitionOutcome) -> String {
        let hasStructuredRows = !outcome.discoveredOfferIds.isEmpty
            || !outcome.mergedOfferIds.isEmpty
            || outcome.factsApplied > 0
            || outcome.pendingFactsQueued > 0
        if let sec = outcome.elapsedSeconds, hasStructuredRows {
            return "用时 \(sec) 秒"
        }
        let raw = outcome.statusMessage.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleaned: String
        if raw.hasPrefix("已识别并入库") {
            cleaned = String(raw.dropFirst("已识别并入库".count)).trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            cleaned = raw
        }
        var parts: [String] = []
        if let sec = outcome.elapsedSeconds {
            parts.append("用时 \(sec) 秒")
        }
        if !cleaned.isEmpty {
            parts.append(cleaned)
        }
        return parts.isEmpty ? "已完成" : parts.joined(separator: " · ")
    }

    private func doneResultRows(for outcome: ManualAIRecognitionOutcome) -> [DoneResultRowItem] {
        var rows: [DoneResultRowItem] = []

        for offerId in outcome.discoveredOfferIds {
            let offer = store.offerDetail(offerId: offerId)?.offer
            let summaryText: String = {
                guard let offer else { return offerId }
                let title = offer.title.trimmingCharacters(in: .whitespacesAndNewlines)
                let benefit = offer.benefit.trimmingCharacters(in: .whitespacesAndNewlines)
                if !title.isEmpty && !benefit.isEmpty && !benefit.contains(title) && !title.contains(benefit) {
                    return "\(offer.issuer) · \(title) \(benefit)"
                }
                return "\(offer.issuer) · \(benefit.isEmpty ? title : benefit)"
            }()
            rows.append(DoneResultRowItem(
                id: "new:\(offerId)",
                badge: "新增",
                tone: .positive,
                text: summaryText,
                onOpen: {
                    store.openOffer(id: offerId)
                    dismiss()
                }
            ))
        }

        for offerId in outcome.mergedOfferIds {
            let offer = store.offerDetail(offerId: offerId)?.offer
            let prefix = outcome.storedImageHash != nil ? "海报并入已有活动：" : "并入已有活动："
            let summaryText: String = {
                guard let offer else { return offerId }
                let title = offer.title.trimmingCharacters(in: .whitespacesAndNewlines)
                let benefit = offer.benefit.trimmingCharacters(in: .whitespacesAndNewlines)
                let detailPart = (!benefit.isEmpty && !title.contains(benefit)) ? "\(title) \(benefit)" : title
                return "\(prefix)\(offer.issuer) \(detailPart)"
            }()
            rows.append(DoneResultRowItem(
                id: "merge:\(offerId)",
                badge: "合并",
                tone: .accent,
                text: summaryText,
                onOpen: {
                    store.openOffer(id: offerId)
                    dismiss()
                }
            ))
        }

        if outcome.factsApplied > 0 {
            rows.append(DoneResultRowItem(
                id: "facts-applied",
                badge: "更新",
                tone: .positive,
                text: "已更新 \(outcome.factsApplied) 条回执/进度",
                onOpen: nil
            ))
        }

        if outcome.pendingFactsQueued > 0 {
            rows.append(DoneResultRowItem(
                id: "facts-pending",
                badge: "待核对",
                tone: .warning,
                text: "已加入 \(outcome.pendingFactsQueued) 条待核对回执",
                onOpen: nil
            ))
        }

        if outcome.storedImageHash != nil {
            rows.append(DoneResultRowItem(
                id: "stored-image",
                badge: "保存",
                tone: .neutral,
                text: attachedImageHasQRCode ? "海报原图与 1 个二维码" : "海报原图与识别区域",
                onOpen: nil
            ))
        }

        if rows.isEmpty {
            rows.append(DoneResultRowItem(
                id: "fallback",
                badge: "保存",
                tone: .neutral,
                text: outcome.statusMessage,
                onOpen: nil
            ))
        }

        return rows
    }

    private func doneResultRow(badge: String, tone: SemanticTag.Tone, text: String, onOpen: (() -> Void)?) -> some View {
        HStack(spacing: 10) {
            SemanticTag(badge, tone: tone)
            Text(text)
                .font(DRFont.body)
                .foregroundStyle(onOpen == nil ? DRColor.dim : DRColor.ink)
                .lineLimit(1)
            Spacer(minLength: 6)
            if let onOpen {
                Button("打开", action: onOpen)
                    .font(DRFont.footnoteStrong)
                    .foregroundStyle(DRColor.accent)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                    .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private func triggerRecognition() {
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
    }

    private var inputArea: some View {
        let modelStatus = modelReadyState
        return VStack(alignment: .leading, spacing: 12) {
            ZStack(alignment: .topLeading) {
                AIRecognitionPasteEditor(text: $draft.text, onPasteImage: attachPastedImage)
                    .frame(minHeight: 86, maxHeight: 120)

                if draft.text.isEmpty {
                    Text("粘贴或输入活动文案、短信、链接，或用 ⌘V 粘贴截图 / 拖入图片…")
                        .font(DRFont.body)
                        .lineSpacing(4)
                        .foregroundStyle(DRColor.dim)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 7)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }

            if draft.imageName != nil || !detectedURLs.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        if let imageName = draft.imageName {
                            HStack(spacing: 8) {
                                #if canImport(AppKit)
                                if let nsImage = attachedThumbnail {
                                    Image(nsImage: nsImage)
                                        .resizable()
                                        .scaledToFill()
                                        .frame(width: 28, height: 36)
                                        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                                } else {
                                    Image(systemName: "photo")
                                        .frame(width: 28, height: 36)
                                        .background(DRColor.tint, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                                }
                                #endif
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(imageName)
                                        .font(DRFont.footnoteStrong)
                                        .foregroundStyle(DRColor.ink)
                                        .lineLimit(1)
                                    Text(attachedImageHasQRCode ? "含二维码" : "图片附件")
                                        .font(DRFont.caption)
                                        .foregroundStyle(DRColor.dim)
                                }
                                Button {
                                    qrScanTask?.cancel()
                                    draft.imageData = nil
                                    draft.imageName = nil
                                    #if canImport(AppKit)
                                    attachedThumbnail = nil
                                    #endif
                                    attachedImageHasQRCode = false
                                    clearRecognitionResult()
                                } label: {
                                    Image(systemName: "xmark")
                                        .font(.system(size: 10, weight: .bold))
                                        .foregroundStyle(DRColor.dim)
                                        .frame(width: 20, height: 20)
                                        .contentShape(Circle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("移除图片")
                            }
                            .padding(.leading, 5)
                            .padding(.trailing, 8)
                            .padding(.vertical, 4)
                            .background(DRColor.hover, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }

                        ForEach(detectedURLs, id: \.self) { urlLabel in
                            HStack(spacing: 6) {
                                Image(systemName: "link")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(DRColor.dim)
                                Text(urlLabel)
                                    .font(DRFont.footnote)
                                    .foregroundStyle(DRColor.ink)
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 10)
                            .frame(height: 30)
                            .background(DRColor.hover, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        }
                    }
                }
            }

            if store.isSyntheticPreview {
                HStack(spacing: 6) {
                    Text("示例：")
                        .font(DRFont.caption)
                        .foregroundStyle(DRColor.dim)
                    ForEach(AIRecognitionSampleKind.allCases) { kind in
                        Button(kind.title) {
                            draft = store.sampleDraft(for: kind)
                            attachedImageHasQRCode = Self.detectQRCode(in: draft.imageData)
                            draft.result = store.runAIRecognition(
                                text: draft.text,
                                imageData: draft.imageData,
                                imageName: draft.imageName,
                                sampleKind: kind
                            )
                        }
                        .buttonStyle(.drCompactNeutral)
                    }
                    Spacer()
                }
            }

            HStack(spacing: 8) {
                Button("粘贴图片 ⌘V") {
                    pasteImageFromPasteboard()
                }
                .buttonStyle(.drFlatChip)

                Button("选择图片…") {
                    showFileImporter = true
                }
                .buttonStyle(.drFlatChip)

                Spacer()

                let isEffectiveReady = modelStatus.isReady && realOutcome?.queuedOffline != true
                let statusLabel = modelStatus.isReady
                    ? (realOutcome?.queuedOffline == true ? "本机模型未就绪" : modelStatus.label)
                    : modelStatus.label
                HStack(spacing: 6) {
                    Circle()
                        .fill(isEffectiveReady ? DRColor.good : DRColor.gold)
                        .frame(width: 7, height: 7)
                    Text(statusLabel)
                        .font(DRFont.footnote)
                        .foregroundStyle(DRColor.dim)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .background(isDropTargeted ? DRColor.tint : DRColor.popoverCard,
                    in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(DRColor.accent, style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
                    .allowsHitTesting(false)
            } else {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(DRColor.line, lineWidth: 0.5)
                    .allowsHitTesting(false)
            }
        }
        .task(id: draft.text) {
            let text = draft.text
            if text.isEmpty {
                detectedURLs = []
                return
            }
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            let parsed = await Task.detached(priority: .userInitiated) {
                Self.extractDetectedURLs(from: text)
            }.value
            guard !Task.isCancelled else { return }
            detectedURLs = parsed
        }
        .onPasteCommand(of: [.image, .fileURL]) { providers in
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

            HStack(spacing: 10) {
                Text("机构")
                    .font(DRFont.callout)
                    .foregroundStyle(DRColor.dim)
                    .frame(width: 68, alignment: .leading)
                Picker("机构", selection: result.issuerKey) {
                    ForEach(selectableIssuers(for: snapshot.kind), id: \.key) { issuer in
                        Text(issuer.canonicalName).tag(issuer.key)
                    }
                }
                .labelsHidden()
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
                HStack(spacing: 10) {
                    Text("活动名称")
                        .font(DRFont.callout)
                        .foregroundStyle(DRColor.dim)
                        .frame(width: 68, alignment: .leading)
                    TextField("活动名称", text: result.title)
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                }
                HStack(spacing: 10) {
                    Text("优惠与门槛")
                        .font(DRFont.callout)
                        .foregroundStyle(DRColor.dim)
                        .frame(width: 68, alignment: .leading)
                    TextField("优惠收益与门槛", text: result.benefit)
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                }
                HStack(spacing: 10) {
                    Text("类别")
                        .font(DRFont.callout)
                        .foregroundStyle(DRColor.dim)
                        .frame(width: 68, alignment: .leading)
                    Picker("类别", selection: result.category) {
                        ForEach(OfferCategory.allCases, id: \.self) { cat in
                            Text(offerCategoryDisplay(cat)).tag(cat)
                        }
                    }
                    .labelsHidden()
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
        .background(DRColor.popoverCard, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .task(id: "\(snapshot.issuerKey)|\(snapshot.title)|\(snapshot.benefit)|\(snapshot.category.rawValue)|\(snapshot.deadline)|\(snapshot.conditionSummary)") {
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled else { return }
            await refreshOfferDedupStatusAsync(result)
        }
    }

    private func refreshOfferDedupStatusAsync(_ result: Binding<AIRecognitionResult>) async {
        let current = result.wrappedValue
        guard current.kind == .offer else { return }
        let issuerName = IssuerRegistry.allIssuers
            .first(where: { $0.key == current.issuerKey })?.canonicalName ?? current.issuerKey
        let next = await store.detectOfferDedupStatusAsync(
            issuer: issuerName,
            title: current.title,
            benefit: current.benefit,
            category: current.category,
            deadline: current.deadline,
            path: current.conditionSummary,
            rawText: current.rawText
        )
        guard !Task.isCancelled else { return }
        if next != result.wrappedValue.dedupStatus {
            result.wrappedValue.dedupStatus = next
        }
    }

    @ViewBuilder
    private func commitActionButton(for result: AIRecognitionResult) -> some View {
        switch result.dedupStatus {
        case .inTrash:
            Button("前往回收站恢复") {
                dismiss()
                onOpenSettingsTab(.hiddenTrash)
            }
            .buttonStyle(.drPrimary)
            .keyboardShortcut(.defaultAction)

        case .dismissed:
            Button("前往不感兴趣恢复") {
                dismiss()
                onOpenSettingsTab(.hiddenTrash)
            }
            .buttonStyle(.drPrimary)
            .keyboardShortcut(.defaultAction)

        case .existingCard:
            Button("查看已有卡片") { commit(result) }
                .buttonStyle(.drPrimary)
                .keyboardShortcut(.defaultAction)

        case .merge:
            Button("确认合并来源") { commit(result) }
                .buttonStyle(.drPrimary)
                .keyboardShortcut(.defaultAction)

        case .new:
            Button(result.kind == .card ? "确认录入卡片" : "确认入库") { commit(result) }
                .buttonStyle(.drPrimary)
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
                    Task {
                        let image = await Task.detached(priority: .userInitiated) {
                            AIRecognitionTextView.pngImage(data, type: type)
                        }.value
                        guard let image else { return }
                        await MainActor.run {
                            attachImage(image, name: imageName)
                        }
                    }
                }
                return true
            }
        }
        return false
    }

    private func pasteImageFromPasteboard() {
        #if canImport(AppKit)
        guard let rawSource = AIRecognitionTextView.rawClipboardImageSource(from: .general) else {
            errorMessage = "剪贴板中没有可用图片，请先截图或复制图片。"
            return
        }
        Task {
            let decoded = await Task.detached(priority: .userInitiated) {
                AIRecognitionTextView.decodeClipboardImageSource(rawSource)
            }.value
            if let payload = decoded {
                attachImage(payload.data, name: payload.name ?? "已粘贴图片.png")
            } else {
                errorMessage = "剪贴板中没有可用图片，请先截图或复制图片。"
            }
        }
        #endif
    }

    private func attachPastedImage(_ image: Data) {
        attachImage(image, name: "已粘贴图片.png")
    }

    private func attachImage(_ data: Data, name: String) {
        // Item providers can finish after recognition has started.
        guard !isRunningRealAI else { return }
        draft.imageData = data
        draft.imageName = name
        attachedImageHasQRCode = false
        clearRecognitionResult()
        qrScanTask?.cancel()
        qrScanTask = Task {
            let (thumb, hasQR): (NSImage?, Bool) = await Task.detached(priority: .userInitiated) {
                #if canImport(AppKit)
                let decodedThumb = PosterImageCache.decodeThumbnail(from: data, maxPixelSize: 120)
                guard decodedThumb != nil else { return (nil, false) }
                let qr = Self.detectQRCode(in: data)
                return (decodedThumb, qr)
                #else
                return (nil, Self.detectQRCode(in: data))
                #endif
            }.value
            guard !Task.isCancelled, draft.imageData == data else { return }
            #if canImport(AppKit)
            guard let thumb else {
                draft.imageData = nil
                draft.imageName = nil
                attachedThumbnail = nil
                errorMessage = "请选择有效图片。"
                return
            }
            attachedThumbnail = thumb
            #endif
            attachedImageHasQRCode = hasQR
        }
    }

    private nonisolated static func detectQRCode(in data: Data?) -> Bool {
        #if canImport(CoreImage)
        guard let data,
              let ciImage = CIImage(data: data),
              let detector = CIDetector(
                  ofType: CIDetectorTypeQRCode,
                  context: nil,
                  options: [CIDetectorAccuracy: CIDetectorAccuracyLow]
              ) else {
            return false
        }
        return !detector.features(in: ciImage).isEmpty
        #else
        return false
        #endif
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
        case .offer: return "新建活动"
        case .tracking: return "新建跟踪"
        case .entitlement: return "新建权益"
        case .card: return "添加卡片"
        case .account: return "添加账户 / 会籍"
        }
    }

    public var shortMenuTitle: String {
        switch self {
        case .offer: return "新建活动…"
        case .tracking: return "新建跟踪…"
        case .entitlement: return "新建权益…"
        case .card: return "添加卡片…"
        case .account: return "添加账户 / 会籍…"
        }
    }

    public var systemImage: String {
        switch self {
        case .offer: return "safari"
        case .tracking: return "checklist"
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
    @State private var spendNotice = CardSpendNoticeDraft()
    @State private var selectedOfferIdForTracking = ""
    @State private var trackingMode: TrackingMode
    @State private var holdingId = ""
    @State private var initialBalance = ""
    @State private var cardNetwork: CardNetwork = .unionpay
    @State private var cardTier: CardTier = .platinum
    @State private var cardType: CardType = .credit
    @State private var annualFeeForm: CardAnnualFeeFormState
    @State private var errorMessage: String?
    @State private var manualDedupStatus: AIRecognitionDedupStatus = .new

    private enum TrackingMode: Hashable { case manual, existing }

    private struct ManualDedupTrigger: Equatable {
        let active: Bool
        let issuer: String
        let title: String
        let benefit: String
        let category: OfferCategory
        let deadline: String
        let path: String
        let stateVersion: Int
    }

    private var manualDedupTrigger: ManualDedupTrigger {
        ManualDedupTrigger(
            active: kind == .offer || (kind == .tracking && trackingMode == .manual),
            issuer: issuer,
            title: title,
            benefit: benefit,
            category: category,
            deadline: deadline,
            path: path,
            stateVersion: store.stateVersion
        )
    }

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
        if kind == .entitlement && family == .standingPrivilege,
           (holdingId.isEmpty || spendNotice.notice == nil) { return false }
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
        _annualFeeForm = State(initialValue: CardAnnualFeeFormState(referenceDate: store.referenceDate))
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
                    let isNotice = family == .standingPrivilege
                    if !isNotice {
                        formRow("机构") { issuerPicker }
                    }
                    formRow("权益名称") {
                        TextField("权益名称", text: $title, prompt: Text(isNotice ? "必填，如：线上消费积分" : "必填，如：星巴克满 30 减 15"))
                            .labelsHidden()
                            .textFieldStyle(.roundedBorder)
                    }
                    if !isNotice {
                        formRow("面额 / 次数") {
                            TextField("面额或次数", text: $valueDisplay, prompt: Text(entitlementValuePlaceholder))
                                .labelsHidden()
                                .textFieldStyle(.roundedBorder)
                        }
                    }
                    formRow("类型") {
                        Picker("类型", selection: $family) {
                            Text("单张券").tag(WalletFamily.voucherInstance)
                            Text("共享点数池").tag(WalletFamily.allowancePool)
                            Text("领取资格").tag(WalletFamily.recurringClaimRight)
                            Text("刷卡提醒").tag(WalletFamily.standingPrivilege)
                        }
                        .labelsHidden()
                        .onChange(of: family) { _, next in
                            if next == .standingPrivilege, !store.holdings.contains(where: { $0.id == holdingId && $0.kind == .card }) {
                                holdingId = ""
                            }
                        }
                    }
                    formRow("绑定卡片") {
                        Picker("绑定卡片 / 账户", selection: $holdingId) {
                            Text(isNotice ? "请选择卡片" : "独立权益（不绑定）").tag("")
                            ForEach(store.holdings.filter { !isNotice || $0.kind == .card }, id: \.id) { holding in
                                Text("\(holding.canonicalInstitution) · \(holding.name)").tag(holding.id)
                            }
                        }
                        .labelsHidden()
                    }
                    if isNotice {
                        spendNoticeFields
                    }
                    if family == .allowancePool || family == .pointsMilesAccount {
                        formRow(family == .pointsMilesAccount ? "初始里程" : "初始点数") {
                            TextField(
                                "初始余额",
                                text: $initialBalance,
                                prompt: Text(family == .pointsMilesAccount ? "如：32500" : "如：6")
                            )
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
                    if kind == .card {
                        Divider()
                            .padding(.vertical, 4)
                        CardAnnualFeeFormSection(
                            state: $annualFeeForm,
                            referenceDate: store.referenceDate,
                            labelWidth: 80
                        )
                    }
                }
            }
            .padding(14)
            .background(DRColor.popoverCard, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(DRColor.line, lineWidth: 0.5)
                    .allowsHitTesting(false)
            )

            let dedupStatus = manualDedupStatus
            if dedupStatus != .new {
                manualDedupBanner(for: dedupStatus)
            }

            if let errorMessage {
                Text(errorMessage)
                    .font(DRFont.caption)
                    .foregroundStyle(DRColor.danger)
            }

            SheetFooterBar {
                Button("取消") { dismiss() }
                    .buttonStyle(.drNeutral)
                    .keyboardShortcut(.cancelAction)
                Button(dedupStatus == .new ? "保存" : "仍新建") { submit() }
                    .buttonStyle(.drPrimary)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canSubmit)
            }
        }
        .padding(22)
        .frame(width: 450)
        .frame(maxHeight: .infinity, alignment: .top)
        .drOpaqueSheetSurface()
        .onAppear {
            if let key = store.selectedInstitutionKey,
               let known = selectableIssuers.first(where: { $0.key == key }) {
                issuer = known.canonicalName
            }
        }
        .task(id: manualDedupTrigger) {
            let trigger = manualDedupTrigger
            guard trigger.active else {
                if manualDedupStatus != .new { manualDedupStatus = .new }
                return
            }
            let trimmedTitle = trigger.title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedTitle.isEmpty else {
                if manualDedupStatus != .new { manualDedupStatus = .new }
                return
            }
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled else { return }
            let trimmedDeadline = trigger.deadline.trimmingCharacters(in: .whitespacesAndNewlines)
            let trimmedPath = trigger.path.trimmingCharacters(in: .whitespacesAndNewlines)
            let next = await store.detectOfferDedupStatusAsync(
                issuer: trigger.issuer,
                title: trimmedTitle,
                benefit: trigger.benefit.trimmingCharacters(in: .whitespacesAndNewlines),
                category: trigger.category,
                deadline: trimmedDeadline.isEmpty ? nil : trimmedDeadline,
                path: trimmedPath.isEmpty ? nil : trimmedPath
            )
            guard !Task.isCancelled else { return }
            if manualDedupStatus != next {
                manualDedupStatus = next
            }
        }
    }

    private var spendNoticeFields: some View {
        Group {
            Text("至少填写一条提醒，折算金额填在「折算依据」里，展开后可见。")
                .font(DRFont.footnote)
                .foregroundStyle(DRColor.dim)
                .fixedSize(horizontal: false, vertical: true)
            ForEach(CardSpendNoticeDraft.fields.indices, id: \.self) { index in
                let field = CardSpendNoticeDraft.fields[index]
                formRow(field.label) {
                    TextField(field.label, text: $spendNotice.lines[index], prompt: Text(field.prompt))
                }
            }
            formRow("折算依据") {
                TextField("折算依据", text: $spendNotice.calculation, prompt: Text("选填，写明金额和适用条件"), axis: .vertical)
                    .lineLimit(1...3)
            }
        }
        .labelsHidden()
        .textFieldStyle(.roundedBorder)
    }

    private var entitlementValuePlaceholder: String {
        switch family {
        case .voucherInstance:
            "如：¥15 / 1 张"
        case .allowancePool:
            "如：6 次 / 2 点"
        case .pointsMilesAccount, .membershipStatus:
            "如：金卡 / 32,500 里程"
        case .recurringClaimRight, .standingPrivilege:
            "如：1 次/月"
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

    @ViewBuilder
    private func manualDedupBanner(for status: AIRecognitionDedupStatus) -> some View {
        let isTrackingCreate = (kind == .tracking)
        VStack(alignment: .leading, spacing: 8) {
            switch status {
            case .merge(let existingId, let existingTitle):
                HStack(spacing: 6) {
                    Image(systemName: "arrow.triangle.merge")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(DRColor.accent)
                    Text("命中已有活动「\(existingTitle)」")
                        .font(DRFont.callout.weight(.medium))
                        .foregroundStyle(DRColor.ink)
                        .lineLimit(2)
                }
                HStack(spacing: 8) {
                    Button(isTrackingCreate ? "合并并跟踪" : "合并到已有活动") {
                        resolveManualDuplicateMerge(into: existingId, startTracking: isTrackingCreate)
                    }
                    .buttonStyle(.drNeutral)
                    .controlSize(.small)

                    Button("直接查看") {
                        openExistingDuplicate(id: existingId, asTracking: isTrackingCreate)
                    }
                    .buttonStyle(.drNeutral)
                    .controlSize(.small)
                }

            case .dismissed(let existingId):
                HStack(spacing: 6) {
                    Image(systemName: "eye.slash")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(DRColor.gold)
                    Text("已有相同活动位于「不感兴趣」列表")
                        .font(DRFont.callout.weight(.medium))
                        .foregroundStyle(DRColor.ink)
                }
                Button(isTrackingCreate ? "恢复并跟踪" : "恢复并打开") {
                    resolveManualDuplicateRestore(id: existingId, fromTrash: false, startTracking: isTrackingCreate)
                }
                .buttonStyle(.drNeutral)
                .controlSize(.small)

            case .inTrash(let existingId):
                HStack(spacing: 6) {
                    Image(systemName: "trash")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(DRColor.gold)
                    Text("已有相同活动位于回收站")
                        .font(DRFont.callout.weight(.medium))
                        .foregroundStyle(DRColor.ink)
                }
                Button(isTrackingCreate ? "恢复并跟踪" : "从回收站恢复") {
                    resolveManualDuplicateRestore(id: existingId, fromTrash: true, startTracking: isTrackingCreate)
                }
                .buttonStyle(.drNeutral)
                .controlSize(.small)

            case .new, .existingCard:
                EmptyView()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(DRColor.popoverCard, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(DRColor.line, lineWidth: 0.5)
                .allowsHitTesting(false)
        )
    }

    private func resolveManualDuplicateMerge(into offerId: String, startTracking: Bool) {
        do {
            let updated = try store.mergeManualOfferInput(
                into: offerId,
                title: title,
                benefit: benefit,
                deadline: deadline.isEmpty ? nil : deadline,
                cadence: cadence.isEmpty ? nil : cadence,
                path: path.isEmpty ? nil : path,
                notes: notes.isEmpty ? nil : notes
            )
            if startTracking {
                if !updated.trackingState.isTracked {
                    _ = store.toggleTracking(offerId: updated.id)
                }
                store.openTrackedOffer(id: updated.id, fromTitle: "新建跟踪")
            } else {
                store.openOffer(id: updated.id, fromTitle: "新建优惠")
            }
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func resolveManualDuplicateRestore(id offerId: String, fromTrash: Bool, startTracking: Bool) {
        do {
            if fromTrash {
                try store.restoreOffers(ids: [offerId])
            } else {
                _ = try store.setOfferDismissed(offerId: offerId, dismissed: false)
            }
            if startTracking {
                if store.activeOffers.first(where: { $0.id == offerId })?.trackingState.isTracked != true {
                    _ = store.toggleTracking(offerId: offerId)
                }
                store.openTrackedOffer(id: offerId, fromTitle: "新建跟踪")
            } else {
                store.openOffer(id: offerId, fromTitle: "新建优惠")
            }
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func openExistingDuplicate(id offerId: String, asTracking: Bool) {
        if asTracking {
            if store.activeOffers.first(where: { $0.id == offerId })?.trackingState.isTracked != true {
                _ = store.toggleTracking(offerId: offerId)
            }
            store.openTrackedOffer(id: offerId, fromTitle: "新建跟踪")
        } else {
            store.openOffer(id: offerId, fromTitle: "新建优惠")
        }
        dismiss()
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
                    initialPoints: balance,
                    spendNotice: family == .standingPrivilege ? spendNotice.notice : nil
                )
                if family == .standingPrivilege, let linkedHoldingId {
                    store.openHolding(id: linkedHoldingId, fromTitle: "新建权益")
                } else {
                    store.openEntitlement(id: created.id, holdingId: linkedHoldingId, fromTitle: "新建权益")
                }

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
                let builtAnnualFee: CardAnnualFee?
                if kind == .card {
                    switch annualFeeForm.build(asOf: store.referenceDate) {
                    case .success(let fee):
                        builtAnnualFee = fee
                    case .failure(let error):
                        errorMessage = error.message
                        return
                    }
                } else {
                    builtAnnualFee = nil
                }
                let createdHolding = try store.createManualHolding(
                    kind: kind == .card ? .card : .account,
                    institution: issuer,
                    name: title,
                    network: kind == .card ? cardNetwork : nil,
                    tier: kind == .card ? cardTier : nil,
                    cardType: kind == .card ? cardType : nil,
                    last4: trimmedTail.isEmpty ? nil : trimmedTail,
                    region: region.isEmpty ? nil : region,
                    annualFee: builtAnnualFee
                )
                store.openHolding(id: createdHolding.id, fromTitle: kind == .card ? "新增卡片" : "新增账户")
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
