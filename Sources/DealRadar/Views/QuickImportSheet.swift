import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct QuickImportSheet: View {
    @Bindable var store: DealStore
    @Environment(\.dismiss) private var dismiss

    @State private var inputText: String = ""
    @State private var imageURLs: [URL] = []
    @State private var sourceNote: String = ""
    @State private var isAnalyzing = false
    @State private var analysisTask: Task<Void, Never>?
    @State private var isDropTargeted = false
    @State private var outcome: QuickImportOutcome?

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()

            Group {
                if isAnalyzing {
                    analyzingView
                } else if let outcome {
                    outcomeView(outcome)
                } else {
                    inputFormView
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 500, idealWidth: 560, minHeight: 460, idealHeight: 520)
        .onAppear {
            inputText = store.quickImportInitialText
            imageURLs = store.quickImportInitialImageURLs
        }
        .onDisappear {
            analysisTask?.cancel()
            analysisTask = nil
        }
    }

    private var headerBar: some View {
        HStack {
            Label("扫描录入", systemImage: "doc.viewfinder")
                .font(.headline)
            Spacer()
            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.caption.weight(.semibold))
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help("关闭 (Esc)")
            .accessibilityLabel("关闭")
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }

    private var isInputEmpty: Bool {
        inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && imageURLs.isEmpty
    }

    private var inputFormView: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("文本或海报图片")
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
                        Label("选择图片", systemImage: "photo.badge.plus")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                VStack(alignment: .leading, spacing: 10) {
                    if !imageURLs.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 10) {
                                ForEach(imageURLs, id: \.self) { url in
                                    ZStack(alignment: .topTrailing) {
                                        if let image = NSImage(contentsOf: url) {
                                            Image(nsImage: image)
                                                .resizable()
                                                .scaledToFill()
                                                .frame(width: 92, height: 92)
                                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                        }
                                        Button {
                                            imageURLs.removeAll(where: { $0 == url })
                                        } label: {
                                            Image(systemName: "xmark.circle.fill")
                                                .symbolRenderingMode(.palette)
                                                .foregroundStyle(.white, .black.opacity(0.65))
                                        }
                                        .buttonStyle(.plain)
                                        .help("移除此图片")
                                        .accessibilityLabel("移除图片")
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
                            Text("粘贴优惠文案、活动截图，或将海报图片拖到这里…")
                                .font(.callout)
                                .foregroundStyle(.tertiary)
                                .padding(.top, 8)
                                .padding(.leading, 5)
                                .allowsHitTesting(false)
                        }
                        TextEditor(text: $inputText)
                            .font(.callout)
                            .scrollContentBackground(.hidden)
                            .frame(minHeight: imageURLs.isEmpty ? 150 : 90)
                    }
                }
                .padding(10)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color(nsColor: .textBackgroundColor))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(
                            isDropTargeted ? Color.accentColor : Color.primary.opacity(0.12),
                            style: StrokeStyle(lineWidth: isDropTargeted ? 2 : 1, dash: imageURLs.isEmpty && inputText.isEmpty ? [5, 4] : [])
                        )
                )
                .onDrop(of: [.fileURL, .image, .plainText], isTargeted: $isDropTargeted) { providers in
                    handleDrop(providers: providers)
                }
            }

            HStack(spacing: 10) {
                Text("来源备注")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                TextField("可选，例如：微信群、小红书、浏览器", text: $sourceNote)
                    .textFieldStyle(.roundedBorder)
            }

            HStack(spacing: 6) {
                let isPrivateLocal = store.settings.aiEngineMode == .appleOnDevice
                    || (store.settings.aiEngineMode == .cloudAPI && store.settings.isLocalOrLANEndpoint)
                Image(systemName: store.settings.aiEngineMode == .appleOnDevice
                      ? "lock.shield"
                      : (isPrivateLocal ? "network.badge.shield.half.filled" : "network"))
                    .foregroundStyle(isPrivateLocal ? .green : .orange)
                Text(engineCaption)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 0)

            HStack {
                Spacer()
                Button("取消") { dismiss() }
                    .buttonStyle(.bordered)
                    .keyboardShortcut(.cancelAction)
                Button("开始识别") {
                    startAnalysis()
                }
                .buttonStyle(.borderedProminent)
                .disabled(isInputEmpty)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
    }

    private var analyzingView: some View {
        VStack(spacing: 14) {
            ProgressView()
                .controlSize(.large)
            Text(imageURLs.isEmpty ? "正在分析文本并提取优惠信息…" : "正在识别图片并提取优惠信息…")
                .font(.headline)
            Text("当前引擎：\(store.activeEngineLabel)")
                .font(.caption)
                .foregroundStyle(.secondary)
            Button("取消") {
                cancelAnalysis()
            }
            .buttonStyle(.bordered)
            .keyboardShortcut(.cancelAction)
            .padding(.top, 4)
        }
        .padding(32)
    }

    @ViewBuilder
    private func outcomeView(_ outcome: QuickImportOutcome) -> some View {
        switch outcome {
        case .saved:
            VStack(spacing: 12) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 40))
                    .foregroundStyle(.green)
                Text("已识别并收录优惠")
                    .font(.headline)
            }

        case .savedMultiple(let saved, let skippedDuplicates):
            VStack(alignment: .leading, spacing: 14) {
                Label(
                    saved.isEmpty
                        ? "识别到的 \(skippedDuplicates) 条优惠均已在库中"
                        : "已拆分并收录 \(saved.count) 条优惠",
                    systemImage: "checkmark.circle.fill"
                )
                .font(.headline)
                .monospacedDigit()
                .foregroundStyle(saved.isEmpty ? Color.secondary : Color.green)

                if !saved.isEmpty {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(saved) { deal in
                                HStack(spacing: 8) {
                                    IssuerBrandBadge(issuerName: deal.issuerName, domain: deal.domain, size: 22)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("\(deal.issuerName) · \(deal.title)")
                                            .font(.callout.weight(.semibold))
                                            .lineLimit(1)
                                        if !deal.benefitSummary.isEmpty {
                                            Text(deal.benefitSummary)
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                        }
                                    }
                                    Spacer()
                                    Text(deal.offerKind.displayName)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                .padding(10)
                                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
                            }
                        }
                    }
                }

                Spacer()

                HStack {
                    Spacer()
                    Button("完成") { dismiss() }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                }
            }
            .padding(20)
            .onExitCommand { dismiss() }

        case .duplicate(let existing, let candidate):
            VStack(alignment: .leading, spacing: 14) {
                Label("发现相似活动，请选择处理方式", systemImage: "doc.on.doc")
                    .font(.headline)

                HStack(alignment: .top, spacing: 12) {
                    comparisonBox(header: "已有活动", deal: existing)
                    comparisonBox(header: "本次识别", deal: candidate)
                }

                Spacer()

                HStack {
                    Button("返回修改") { self.outcome = nil }
                        .buttonStyle(.bordered)
                        .keyboardShortcut(.cancelAction)
                    Spacer()
                    Button("作为独立条目保存") {
                        store.commitManualDeal(candidate, mergeInto: nil)
                        dismiss()
                    }
                    .buttonStyle(.bordered)
                    Button("合并到已有活动") {
                        store.commitManualDeal(candidate, mergeInto: existing.id)
                        dismiss()
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                }
            }
            .padding(20)

        case .notDeal(let reason, let candidate):
            VStack(alignment: .leading, spacing: 14) {
                Label("未识别为优惠活动", systemImage: "info.circle")
                    .font(.headline)

                ScrollView {
                    Text(reason)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                .frame(maxHeight: .infinity)

                HStack {
                    Button("返回编辑") { self.outcome = nil }
                        .buttonStyle(.bordered)
                    Spacer()
                    Button("放弃") { dismiss() }
                        .buttonStyle(.bordered)
                        .keyboardShortcut(.cancelAction)
                    Button("仍强制收录") {
                        var forced = candidate
                        forced.needsReview = true
                        forced.userEdited = true
                        if forced.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            let trimmed = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
                            forced.title = trimmed.isEmpty ? "手动收录图片优惠" : String(trimmed.prefix(36))
                        }
                        store.commitManualDeal(forced, mergeInto: nil)
                        dismiss()
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                }
            }
            .padding(20)

        case .failed(let message):
            VStack(alignment: .leading, spacing: 14) {
                Label("识别失败", systemImage: "exclamationmark.triangle.fill")
                    .font(.headline)
                    .foregroundStyle(.red)
                ScrollView {
                    Text(message)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .background(Color.red.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
                .frame(maxHeight: .infinity)
                HStack {
                    Spacer()
                    Button("返回") { self.outcome = nil }
                        .buttonStyle(.bordered)
                        .keyboardShortcut(.cancelAction)
                    Button("重试") { startAnalysis() }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                }
            }
            .padding(20)
        }
    }

    private func comparisonBox(header: String, deal: DealItem) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(header)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            Text(deal.issuerName)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(deal.title)
                .font(.subheadline.weight(.semibold))
                .lineLimit(2)
            if !deal.benefitSummary.isEmpty {
                Text(deal.benefitSummary)
                    .font(.caption)
                    .foregroundStyle(Color.accentColor)
                    .lineLimit(2)
            }
            if let expire = deal.expireTime {
                Text("截止：\(expire.formatted(date: .abbreviated, time: .shortened))")
                    .font(.caption2)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .frame(maxWidth: .infinity, minHeight: 160, alignment: .topLeading)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75)
        )
    }

    private var engineCaption: String {
        switch store.settings.aiEngineMode {
        case .appleOnDevice:
            return "将使用本机 Apple AI 离线识别图文（数据不离机）"
        case .applePCC:
            return "将使用 Apple 私有云计算识别图文"
        case .cloudAPI:
            return store.settings.isLocalOrLANEndpoint
                ? "将通过局域网 AI 接口识别（\(store.settings.cloudModel)，数据不出内网）"
                : "将发送至你配置的 \(store.settings.cloudProvider.displayName) 接口进行识别"
        }
    }

    private func startAnalysis() {
        analysisTask?.cancel()
        isAnalyzing = true
        outcome = nil
        let text = inputText
        let urls = imageURLs
        let note = sourceNote

        analysisTask = Task {
            let result = await store.runQuickImport(text: text, imageURLs: urls, sourceNote: note)
            guard !Task.isCancelled else { return }
            isAnalyzing = false
            analysisTask = nil
            if case .saved = result {
                dismiss()
            } else {
                outcome = result
            }
        }
    }

    private func cancelAnalysis() {
        analysisTask?.cancel()
        analysisTask = nil
        isAnalyzing = false
    }

    private func pasteFromClipboard() {
        let pasteboard = NSPasteboard.general
        if let image = NSImage(pasteboard: pasteboard), let url = store.persistTempImage(image) {
            imageURLs.append(url)
        }
        if let str = pasteboard.string(forType: .string), !str.isEmpty {
            inputText = inputText.isEmpty ? str : "\(inputText)\n\(str)"
        }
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
