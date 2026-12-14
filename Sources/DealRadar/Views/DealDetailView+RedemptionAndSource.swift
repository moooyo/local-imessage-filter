import AppKit
import DealRadarCore
import SwiftUI

extension DealDetailView {
    // MARK: - Redemption Entries

    private var normalizedDisplayEntries: [ActionEntry] {
        var result: [ActionEntry] = []
        var guideLines: [String] = []
        var coveredImagePaths = Set<String>()

        for entry in deal.actionEntries {
            if entry.kind == .steps {
                let text = entry.value.trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty && !guideLines.contains(text) {
                    guideLines.append(text)
                }
            } else {
                if let img = entry.imagePath {
                    coveredImagePaths.insert(img)
                }
                result.append(entry)
            }
        }

        for path in deal.imageFilePaths where !coveredImagePaths.contains(path) {
            result.append(ActionEntry(
                kind: .qrCode,
                label: "活动图片 / 二维码",
                value: "",
                imagePath: path
            ))
        }

        if !guideLines.isEmpty {
            result.append(ActionEntry(
                kind: .steps,
                label: "参与方式",
                value: guideLines.joined(separator: "；")
            ))
        }
        return result
    }

    var redemptionSection: some View {
        let displayEntries = normalizedDisplayEntries
        let linkEntries = displayEntries.filter { $0.kind == .link }
        let hasVisualQROrPoster = displayEntries.contains { $0.kind == .qrCode && $0.imagePath != nil }
        let inlineQRLink: ActionEntry? = (linkEntries.count == 1 && !hasVisualQROrPoster) ? linkEntries.first : nil

        return VStack(alignment: .leading, spacing: 10) {
            Text(deal.offerKind == .campaign ? "报名与参与入口" : "领取与使用入口")
                .font(.headline)

            if displayEntries.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: "info.circle")
                        .foregroundStyle(.secondary)
                    Text("原文未提取到明确的优惠码、链接或图片，请查看下方原始信息。")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            } else {
                let entriesList = VStack(spacing: 0) {
                    ForEach(Array(displayEntries.enumerated()), id: \.element.id) { index, entry in
                        actionEntryRow(entry, hasInlineQR: inlineQRLink?.id == entry.id)
                        if index < displayEntries.count - 1 {
                            Divider()
                                .padding(.leading, 40)
                        }
                    }
                }

                Group {
                    if let qrTarget = inlineQRLink,
                       let qrImage = QRCodeRenderer.generateNSImage(from: qrTarget.value, dimension: 220) {
                        ViewThatFits(in: .horizontal) {
                            HStack(alignment: .center, spacing: 0) {
                                entriesList
                                    .frame(minWidth: 380, maxWidth: .infinity)
                                Divider()
                                    .padding(.vertical, 10)
                                inlineQRButton(qrTarget: qrTarget, qrImage: qrImage)
                                    .fixedSize()
                            }

                            VStack(spacing: 0) {
                                entriesList
                                Divider()
                                HStack {
                                    Spacer()
                                    inlineQRButton(qrTarget: qrTarget, qrImage: qrImage)
                                    Spacer()
                                }
                            }
                        }
                    } else {
                        entriesList
                    }
                }
                .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75)
                )
            }
        }
    }

    private func inlineQRButton(qrTarget: ActionEntry, qrImage: NSImage) -> some View {
        Button {
            qrPopoverEntryID = qrTarget.id
        } label: {
            VStack(spacing: 5) {
                Image(nsImage: qrImage)
                    .interpolation(.none)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 88, height: 88)
                    .padding(6)
                    .background(Color.white, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                Text("手机扫码")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
        .buttonStyle(.plain)
        .help("直接手机扫码打开，或点击放大二维码")
        .popover(isPresented: Binding(
            get: { qrPopoverEntryID == qrTarget.id },
            set: { if !$0 && qrPopoverEntryID == qrTarget.id { qrPopoverEntryID = nil } }
        ), arrowEdge: .bottom) {
            qrPopoverView(for: qrTarget.value, title: qrTarget.displayHost ?? "活动链接")
        }
    }

    @ViewBuilder
    private func actionEntryRow(_ entry: ActionEntry, hasInlineQR: Bool = false) -> some View {
        HStack(alignment: .center, spacing: 12) {
            if entry.kind == .qrCode, let imagePath = entry.imagePath, let nsImage = NSImage(contentsOfFile: imagePath) {
                Button {
                    lightboxImagePath = imagePath
                } label: {
                    Image(nsImage: nsImage)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 58, height: 58)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.75)
                        )
                }
                .buttonStyle(.plain)
                .help("点击放大扫码")
            } else {
                Image(systemName: entry.kind.symbolName)
                    .font(.body)
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 20)
            }

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(entry.kind == .steps ? "参与方式" : entry.label)
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    if !entry.verifiedInSource {
                        Text("未在原文核对到，请确认")
                            .font(.caption2)
                            .foregroundStyle(.orange)
                    } else if entry.isShortURL {
                        Label("短链接 · 打开前请核对", systemImage: "exclamationmark.shield")
                            .font(.caption2)
                            .foregroundStyle(.orange)
                    }
                }

                if entry.kind == .couponCode || entry.kind == .passphrase {
                    Text(entry.value)
                        .font(.system(.body, design: .monospaced).weight(.semibold))
                        .textSelection(.enabled)
                } else if entry.kind == .link {
                    Text(entry.displayHost ?? entry.value)
                        .font(.body.weight(.medium))
                    Text(entry.value)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                } else if entry.kind == .qrCode {
                    if !entry.value.isEmpty {
                        Text(entry.displayHost ?? entry.value)
                            .font(.body.weight(.medium))
                            .lineLimit(1)
                        Text(entry.value)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    } else {
                        Text("可直接手机扫码，或点击查看大图")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Text(entry.value)
                        .font(.callout)
                        .textSelection(.enabled)
                }
            }

            Spacer(minLength: 8)

            switch entry.kind {
            case .couponCode, .passphrase:
                let isCopied = copiedEntryID == entry.id
                Button {
                    copyToPasteboard(entry.value, entryID: entry.id)
                } label: {
                    Label(isCopied ? "已复制" : "复制", systemImage: isCopied ? "checkmark" : "doc.on.doc")
                        .contentTransition(.symbolEffect(.replace))
                }
                .buttonStyle(.borderedProminent)
                .tint(isCopied ? .green : .accentColor)
                .controlSize(.small)
                .fixedSize()

            case .link:
                HStack(spacing: 6) {
                    if !hasInlineQR {
                        Button {
                            qrPopoverEntryID = entry.id
                        } label: {
                            Image(systemName: "qrcode")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .help("生成二维码供手机扫码")
                        .accessibilityLabel("生成二维码")
                        .popover(isPresented: Binding(
                            get: { qrPopoverEntryID == entry.id },
                            set: { if !$0 && qrPopoverEntryID == entry.id { qrPopoverEntryID = nil } }
                        ), arrowEdge: .bottom) {
                            qrPopoverView(for: entry.value, title: entry.displayHost ?? "活动链接")
                        }
                    }

                    Button {
                        copyToPasteboard(entry.value, entryID: entry.id)
                    } label: {
                        Image(systemName: copiedEntryID == entry.id ? "checkmark" : "doc.on.doc")
                            .contentTransition(.symbolEffect(.replace))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("复制链接")
                    .accessibilityLabel("复制链接")

                    if let url = entry.launchURL {
                        Button("打开链接") {
                            NSWorkspace.shared.open(url)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                }
                .fixedSize()

            case .qrCode:
                HStack(spacing: 6) {
                    if let imagePath = entry.imagePath {
                        Button("放大扫码") {
                            lightboxImagePath = imagePath
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    if !entry.value.isEmpty {
                        Button {
                            copyToPasteboard(entry.value, entryID: entry.id)
                        } label: {
                            Image(systemName: copiedEntryID == entry.id ? "checkmark" : "doc.on.doc")
                                .contentTransition(.symbolEffect(.replace))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .help("复制二维码内容")
                        .accessibilityLabel("复制二维码内容")
                    }
                    if let url = entry.launchURL {
                        Button("打开链接") {
                            NSWorkspace.shared.open(url)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                }
                .fixedSize()

            case .steps:
                EmptyView()
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .contentShape(Rectangle())
        .contextMenu {
            if !entry.value.isEmpty {
                Button("复制\(entry.kind.displayName)", systemImage: "doc.on.doc") {
                    copyToPasteboard(entry.value, entryID: entry.id)
                }
            }
            if let url = entry.launchURL {
                Button("打开链接", systemImage: "safari") {
                    NSWorkspace.shared.open(url)
                }
            }
            if let imagePath = entry.imagePath {
                Button("放大扫码", systemImage: "qrcode.viewfinder") {
                    lightboxImagePath = imagePath
                }
            }
        }
    }

    private func qrPopoverView(for text: String, title: String) -> some View {
        VStack(spacing: 10) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            if let qrImage = QRCodeRenderer.generateNSImage(from: text, dimension: 180) {
                Image(nsImage: qrImage)
                    .interpolation(.none)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 170, height: 170)
                    .padding(10)
                    .background(Color.white, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            Text("手机扫码打开")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .padding(16)
        .frame(width: 220)
    }

    // MARK: - Conditions & Raw Source

    var conditionsSection: some View {
        let spec = deal.effectiveRuleSpec
        let chips = spec.displayChips()
        return VStack(alignment: .leading, spacing: 10) {
            Text("参与条件与限制")
                .font(.headline)

            VStack(alignment: .leading, spacing: 10) {
                if spec.requiresEnrollment {
                    Button {
                        store.setEnrollmentCompleted(deal.id, isCompleted: !deal.enrollmentCompleted)
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: deal.enrollmentCompleted ? "checkmark.circle.fill" : "circle")
                                .font(.body.weight(.semibold))
                                .foregroundStyle(deal.enrollmentCompleted ? Color.green : Color.orange)
                                .contentTransition(.symbolEffect(.replace))
                            VStack(alignment: .leading, spacing: 2) {
                                let channelHint = spec.enrollmentChannel.map { "在「\($0)」" } ?? ""
                                Text(deal.enrollmentCompleted ? "已完成活动报名" : "前置任务：需先\(channelHint)报名")
                                    .font(.callout.weight(.medium))
                                    .foregroundStyle(deal.enrollmentCompleted ? .secondary : .primary)
                                    .strikethrough(deal.enrollmentCompleted, color: .secondary)
                                if !deal.enrollmentCompleted {
                                    Text("点击勾选后将跨设备同步，避免遗漏报名要求")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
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
                        .padding(10)
                        .background(
                            (deal.enrollmentCompleted ? Color.green : Color.orange).opacity(0.06),
                            in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                        )
                    }
                    .buttonStyle(.plain)
                }

                if !chips.isEmpty {
                    LazyVGrid(
                        columns: [GridItem(.adaptive(minimum: 112), spacing: 6, alignment: .leading)],
                        alignment: .leading,
                        spacing: 6
                    ) {
                        ForEach(chips) { chip in
                            Label(chip.label, systemImage: chip.symbolName)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 5)
                                .background(Color.primary.opacity(0.06), in: Capsule())
                        }
                    }
                }

                if !deal.conditions.isEmpty {
                    if spec.requiresEnrollment || !chips.isEmpty {
                        Divider()
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(deal.conditions, id: \.self) { condition in
                            HStack(alignment: .top, spacing: 8) {
                                Text("•")
                                    .foregroundStyle(.secondary)
                                Text(condition)
                                    .font(.callout)
                                    .foregroundStyle(.primary)
                                    .textSelection(.enabled)
                            }
                        }
                    }
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75)
            )
        }
    }

    var originalSourceSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Text("原始信息与溯源")
                    .font(.headline)
                Spacer()
                Image(systemName: deal.sourceChannelKind.symbolName)
                    .font(.caption)
                    .foregroundStyle(deal.sourceChannelKind.tintColor)
                Text("\(deal.sourceChannelKind.displayName)：\(deal.displaySenderLabel) · \(formattedDate(deal.discoveredAt))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            if !deal.imageFilePaths.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(deal.imageFilePaths, id: \.self) { path in
                            if let image = NSImage(contentsOfFile: path) {
                                Button {
                                    lightboxImagePath = path
                                } label: {
                                    Image(nsImage: image)
                                        .resizable()
                                        .scaledToFill()
                                        .frame(width: 120, height: 90)
                                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                                .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.75)
                                        )
                                }
                                .buttonStyle(.plain)
                                .help("点击查看大图")
                                .contextMenu {
                                    Button("放大查看", systemImage: "arrow.up.left.and.arrow.down.right") {
                                        lightboxImagePath = path
                                    }
                                    Button("复制图片", systemImage: "doc.on.doc") {
                                        NSPasteboard.general.clearContents()
                                        NSPasteboard.general.writeObjects([image])
                                        store.showToast("已复制海报图片")
                                    }
                                    Button("在访达中显示", systemImage: "folder") {
                                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
                                    }
                                }
                            }
                        }
                    }
                }

                if !deal.ocrText.isEmpty {
                    Toggle("查看图片 OCR 识别文字", isOn: $showOCRText)
                        .toggleStyle(.checkbox)
                        .font(.caption)
                }
            }

            let displayedText = showOCRText && !deal.ocrText.isEmpty ? deal.ocrText : deal.rawText
            if !displayedText.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    SelectableTextView(text: displayedText, selectedSnippet: $selectedSnippet)
                        .frame(minHeight: 56, maxHeight: 200)
                        .padding(10)
                        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75)
                        )

                    if !selectedSnippet.isEmpty {
                        GlassEffectContainer(spacing: 8) {
                            HStack(spacing: 8) {
                                Text("已选中 \(selectedSnippet.count) 字")
                                    .font(.caption.weight(.medium))
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 6)
                                    .glassEffect(.regular, in: Capsule())

                                Spacer()

                                Button {
                                    let snippet = selectedSnippet
                                    selectedSnippet = ""
                                    Task {
                                        await store.scanSelectedSnippet(snippet, from: deal)
                                    }
                                } label: {
                                    Label("仅扫描选中文本", systemImage: "text.viewfinder")
                                }
                                .buttonStyle(.glassProminent)
                                .controlSize(.small)
                            }
                        }
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                    }

                    Text("提示：用鼠标划选原文中的某一段，可单独提取为一条新活动或奖励。")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
                .animation(.smooth, value: selectedSnippet.isEmpty)
            }

            if !deal.associatedSources.isEmpty {
                DisclosureGroup(isExpanded: $showAssociatedSources) {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(deal.associatedSources) { src in
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 6) {
                                    Image(systemName: src.sourceChannelKind.symbolName)
                                        .foregroundStyle(src.sourceChannelKind.tintColor)
                                    Text(src.sourceChannelKind.displayName)
                                        .fontWeight(.medium)
                                        .foregroundStyle(src.sourceChannelKind.tintColor)
                                    Text(src.displaySenderLabel)
                                    Spacer()
                                    Text(formattedDate(src.receivedAt))
                                }
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                if !src.rawText.isEmpty {
                                    Text(src.rawText)
                                        .font(.caption)
                                        .lineLimit(3)
                                }
                            }
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
                        }
                    }
                    .padding(.top, 6)
                } label: {
                    Text("关联的重复推送（\(deal.associatedSources.count)）")
                        .font(.callout.weight(.medium))
                }
            }
        }
    }

    var reanalyzePopoverContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("重新分析此条目")
                .font(.headline)

            Picker("临时切换引擎", selection: $reanalyzeEngineOverride) {
                Text("使用当前默认（\(store.activeEngineLabel)）").tag(AIEngineMode?.none)
                ForEach(AIEngineMode.allCases) { mode in
                    Text(mode.displayName).tag(AIEngineMode?.some(mode))
                }
            }
            .pickerStyle(.menu)

            VStack(alignment: .leading, spacing: 4) {
                Text("补充上下文提示（可选）")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField("例如：这是一个月月刷活动，目标是 20000 元", text: $reanalyzeHint)
                    .textFieldStyle(.roundedBorder)
            }

            HStack {
                Spacer()
                Button("取消") { showReanalyzePopover = false }
                    .buttonStyle(.bordered)
                    .keyboardShortcut(.cancelAction)
                Button("开始重新分析") {
                    let mode = reanalyzeEngineOverride
                    let hint = reanalyzeHint
                    showReanalyzePopover = false
                    Task {
                        await store.reanalyzeDeal(deal, overrideMode: mode, userHint: hint)
                    }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
        .frame(width: 320)
    }
}
