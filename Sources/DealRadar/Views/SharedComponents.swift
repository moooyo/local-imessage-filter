import AppKit
import DealRadarCore
import SwiftUI

extension SourceChannelKind {
    var tintColor: Color {
        switch self {
        case .messages: .blue
        case .wechatGroup: .green
        case .wechatSubscription: .teal
        case .manualPaste, .manualImage, .snippetRescan: .secondary
        }
    }
}

/// Crisp capsule pill used in detail headers and scan log detail views to identify source channel & sender.
struct SourceChannelPill: View {
    let channel: SourceChannelKind
    let sender: String
    var extraCount: Int = 0

    var body: some View {
        let trimmedSender = sender.trimmingCharacters(in: .whitespacesAndNewlines)
        let labelText: String = {
            if trimmedSender.isEmpty || trimmedSender == channel.displayName {
                return channel.displayName
            }
            return "\(channel.displayName) · \(trimmedSender)"
        }()

        HStack(spacing: 4) {
            Image(systemName: channel.symbolName)
                .font(.caption2.weight(.semibold))
            Text(labelText)
                .lineLimit(1)
            if extraCount > 0 {
                Text("+\(extraCount)")
                    .font(.caption2.weight(.semibold))
                    .monospacedDigit()
            }
        }
        .font(.caption.weight(.medium))
        .foregroundStyle(channel.tintColor)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(channel.tintColor.opacity(0.12), in: Capsule())
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// Compact regional scope badge (`全国` or specific province/city/SAR/overseas).
struct RegionScopeBadge: View {
    let regionScope: String
    var compact: Bool = false

    private var isRegional: Bool {
        regionScope != RegionExtractor.nationalScope
    }

    var body: some View {
        let tint: Color = isRegional ? .indigo : .secondary
        HStack(spacing: 3) {
            Image(systemName: isRegional ? "mappin.and.ellipse" : "globe.asia.australia")
                .font(.caption2.weight(.semibold))
            Text(regionScope)
                .lineLimit(1)
        }
        .font(compact ? .caption2.weight(.medium) : .caption.weight(.medium))
        .foregroundStyle(tint)
        .padding(.horizontal, compact ? 5 : 8)
        .padding(.vertical, compact ? 1.5 : 3)
        .background(tint.opacity(isRegional ? 0.12 : 0.10), in: Capsule())
        .fixedSize()
    }
}

struct ExpiryBadge: View {
    private static let monthDayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "M月d日"
        return formatter
    }()

    let urgency: ExpiryUrgency
    let rawTimeText: String

    var body: some View {
        let info = badgePresentation
        Text(info.label)
            .font(.caption2.weight(.medium))
            .monospacedDigit()
            .lineLimit(1)
            .foregroundStyle(info.foreground)
            .padding(.horizontal, 7)
            .padding(.vertical, 2.5)
            .background(info.background, in: Capsule())
            .fixedSize()
    }

    private var badgePresentation: (label: String, foreground: Color, background: Color) {
        switch urgency {
        case .expired:
            return ("已过期", .secondary, Color.secondary.opacity(0.14))
        case .today:
            return ("今日到期", .red, Color.red.opacity(0.14))
        case .soon(let days):
            return ("\(days)天后到期", .orange, Color.orange.opacity(0.15))
        case .upcoming(let date):
            return (Self.monthDayFormatter.string(from: date), .secondary, Color.secondary.opacity(0.12))
        case .unknown:
            return (rawTimeText.isEmpty ? "未注明截止" : String(rawTimeText.prefix(8)), .secondary, Color.secondary.opacity(0.10))
        }
    }
}

struct SystemStatusBanner: View {
    enum Tone {
        case warning
        case error
        case info

        var tint: Color {
            switch self {
            case .warning: .orange
            case .error: .red
            case .info: .accentColor
            }
        }

        var icon: String {
            switch self {
            case .warning: "exclamationmark.triangle.fill"
            case .error: "xmark.octagon.fill"
            case .info: "info.circle.fill"
            }
        }
    }

    let tone: Tone
    let message: String
    let primaryActionTitle: String?
    let primaryAction: (() -> Void)?
    let secondaryActionTitle: String?
    let secondaryAction: (() -> Void)?
    var settingsLinkTitle: String? = nil
    let onDismiss: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: tone.icon)
                    .foregroundStyle(tone.tint)
                    .padding(.top, 1)
                // Avoid `.fixedSize(horizontal: false, vertical: true)` here: inside a non-scrollable
                // NavigationSplitView column header, AppKit's min-size pass proposes width=0, wrapping
                // long banner text to ~1 char/line and inflating NSSplitView height past the window frame.
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.leading)
                    .lineLimit(nil)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let onDismiss {
                    Button {
                        onDismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption2.weight(.semibold))
                            .frame(width: 22, height: 22)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .help("关闭提示")
                    .accessibilityLabel("关闭提示")
                }
            }

            if primaryActionTitle != nil || secondaryActionTitle != nil || settingsLinkTitle != nil {
                HStack(spacing: 8) {
                    Spacer()
                    if let settingsLinkTitle {
                        SettingsLink {
                            Text(settingsLinkTitle)
                        }
                        .controlSize(.small)
                        .buttonStyle(.bordered)
                    }
                    if let secondaryActionTitle, let secondaryAction {
                        Button(secondaryActionTitle, action: secondaryAction)
                            .controlSize(.small)
                            .buttonStyle(.bordered)
                    }
                    if let primaryActionTitle, let primaryAction {
                        Button(primaryActionTitle, action: primaryAction)
                            .controlSize(.small)
                            .buttonStyle(.borderedProminent)
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(tone.tint.opacity(0.10), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(tone.tint.opacity(0.24), lineWidth: 0.75)
        )
    }
}

/// Compact native Liquid Glass scan status card (single glass layer, crisp typography, zero bowtie button collision).
struct ScanProgressCard: View {
    let progress: ScanProgress
    let onTogglePause: () -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                if progress.isPaused {
                    Image(systemName: "pause.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ProgressView()
                        .controlSize(.mini)
                }

                Text(progress.isPaused ? "扫描已暂停" : progress.statusLabel)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)

                Spacer(minLength: 4)

                Button(action: onTogglePause) {
                    Image(systemName: progress.isPaused ? "play.fill" : "pause.fill")
                        .font(.system(size: 10, weight: .semibold))
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help(progress.isPaused ? "继续扫描" : "暂停扫描")
                .accessibilityLabel(progress.isPaused ? "继续扫描" : "暂停扫描")

                Button(action: onCancel) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("取消扫描")
                .accessibilityLabel("取消扫描")
            }

            ProgressView(value: progress.fraction)
                .progressViewStyle(.linear)
                .controlSize(.mini)

            HStack {
                Text("\(progress.completed) / \(progress.total)")
                    .monospacedDigit()
                Spacer()
                Text("发现 \(progress.newlyFound) 条")
                    .monospacedDigit()
                    .foregroundStyle(progress.newlyFound > 0 ? Color.accentColor : .secondary)
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

/// Native selectable NSTextView wrapper that reports mouse text selection for snippet rescanning.
struct SelectableTextView: NSViewRepresentable {
    let text: String
    @Binding var selectedSnippet: String

    func makeCoordinator() -> Coordinator {
        Coordinator(selectedSnippet: $selectedSnippet)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder

        let textView = NSTextView()
        textView.isEditable = false
        textView.isSelectable = true
        textView.drawsBackground = false
        textView.font = NSFont.preferredFont(forTextStyle: .callout)
        textView.textColor = NSColor.labelColor
        textView.textContainerInset = NSSize(width: 4, height: 6)
        textView.autoresizingMask = [.width]
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.textContainer?.containerSize = NSSize(width: scrollView.contentSize.width, height: CGFloat.greatestFiniteMagnitude)
        textView.textContainer?.widthTracksTextView = true
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.delegate = context.coordinator
        textView.string = text

        scrollView.documentView = textView
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        guard let textView = scrollView.documentView as? NSTextView else { return }
        if textView.string != text {
            textView.string = text
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        @Binding var selectedSnippet: String

        init(selectedSnippet: Binding<String>) {
            _selectedSnippet = selectedSnippet
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            let range = textView.selectedRange()
            let nextSnippet: String
            if range.length > 0, let swiftRange = Range(range, in: textView.string) {
                nextSnippet = String(textView.string[swiftRange]).trimmingCharacters(in: .whitespacesAndNewlines)
            } else {
                nextSnippet = ""
            }
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.selectedSnippet != nextSnippet {
                    self.selectedSnippet = nextSnippet
                }
            }
        }
    }
}

struct ImageLightboxSheet: View {
    let imagePath: String
    @Environment(\.dismiss) private var dismiss
    @State private var isActualSize = false
    @State private var loadedImage: NSImage?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text(URL(fileURLWithPath: imagePath).lastPathComponent)
                    .font(.headline)
                    .lineLimit(1)
                Spacer()
                GlassEffectContainer(spacing: 8) {
                    HStack(spacing: 8) {
                        Button {
                            isActualSize.toggle()
                        } label: {
                            Label(
                                isActualSize ? "适应窗口宽度" : "100% 原图",
                                systemImage: isActualSize ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right"
                            )
                        }
                        .buttonStyle(.glass)
                        .controlSize(.small)

                        Button("关闭") { dismiss() }
                            .buttonStyle(.glass)
                            .controlSize(.small)
                            .keyboardShortcut(.cancelAction)
                    }
                }
            }
            .padding()

            Divider()

            if let image = loadedImage {
                GeometryReader { proxy in
                    if isActualSize {
                        ScrollView([.horizontal, .vertical]) {
                            Image(nsImage: image)
                                .padding()
                                .frame(
                                    minWidth: proxy.size.width,
                                    minHeight: proxy.size.height,
                                    alignment: .center
                                )
                        }
                    } else {
                        let availableWidth = max(320, proxy.size.width - 32)
                        let naturalWidth = image.size.width > 0 ? image.size.width : availableWidth
                        let fitWidth = min(naturalWidth, availableWidth)
                        ScrollView(.vertical) {
                            Image(nsImage: image)
                                .resizable()
                                .scaledToFit()
                                .frame(width: fitWidth)
                                .padding()
                                .frame(
                                    minWidth: proxy.size.width,
                                    minHeight: proxy.size.height,
                                    alignment: .center
                                )
                        }
                    }
                }
            } else {
                ContentUnavailableView("无法加载原图", systemImage: "photo.badge.exclamationmark", description: Text("图片文件可能已被移动或删除"))
            }
        }
        .task(id: imagePath) {
            loadedImage = NSImage(contentsOfFile: imagePath)
        }
        .frame(minWidth: 640, idealWidth: 820, minHeight: 480, idealHeight: 640)
    }
}

/// Wrapping horizontal layout that flows badges, chips, and action buttons cleanly across lines on narrow panes.
struct FlowLayout: Layout {
    var spacing: CGFloat = 8
    var lineSpacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var currentX: CGFloat = 0
        var currentY: CGFloat = 0
        var lineHeight: CGFloat = 0
        var totalWidth: CGFloat = 0

        for subview in subviews {
            let childProposal = maxWidth.isFinite ? ProposedViewSize(width: maxWidth, height: nil) : .unspecified
            let size = subview.sizeThatFits(childProposal)
            if currentX > 0 && currentX + size.width > maxWidth {
                currentX = 0
                currentY += lineHeight + lineSpacing
                lineHeight = 0
            }
            lineHeight = max(lineHeight, size.height)
            currentX += size.width
            totalWidth = max(totalWidth, currentX)
            currentX += spacing
        }

        let resolvedWidth = maxWidth.isFinite ? max(totalWidth, proposal.width ?? totalWidth) : totalWidth
        return CGSize(width: resolvedWidth, height: currentY + lineHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let maxWidth = bounds.width
        var currentX = bounds.minX
        var currentY = bounds.minY
        var lineHeight: CGFloat = 0

        for subview in subviews {
            let childProposal = ProposedViewSize(width: maxWidth, height: nil)
            let size = subview.sizeThatFits(childProposal)
            if currentX > bounds.minX && (currentX - bounds.minX) + size.width > maxWidth {
                currentX = bounds.minX
                currentY += lineHeight + lineSpacing
                lineHeight = 0
            }
            subview.place(
                at: CGPoint(x: currentX, y: currentY),
                anchor: .topLeading,
                proposal: ProposedViewSize(width: min(size.width, maxWidth), height: size.height)
            )
            lineHeight = max(lineHeight, size.height)
            currentX += size.width + spacing
        }
    }
}

