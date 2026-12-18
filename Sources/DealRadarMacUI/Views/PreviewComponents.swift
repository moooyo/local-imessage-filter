import DealRadarCore
import SwiftUI
#if canImport(AppKit)
import AppKit
#endif

/// Compact 6pt-corner semantic tag with subtle separation stroke so badges stay legible even on tinted banners.
public struct SemanticTag: View {
    public enum Tone {
        case positive
        case warning
        case neutral
        case accent
        case plum
        case destructive
    }

    let text: String
    let systemImage: String?
    let tone: Tone
    @Environment(\.colorSchemeContrast) private var contrast

    public init(_ text: String, systemImage: String? = nil, tone: Tone = .neutral) {
        self.text = text
        self.systemImage = systemImage
        self.tone = tone
    }

    public var body: some View {
        HStack(spacing: 3) {
            if let systemImage {
                Image(systemName: systemImage)
                    .font(DRFont.micro.weight(.semibold))
            }
            Text(text)
        }
        .font(DRFont.caption.weight(.medium))
        .padding(.horizontal, 6)
        .padding(.vertical, 2.5)
        .foregroundStyle(foregroundColor)
        .background(backgroundColor, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(borderColor, lineWidth: contrast == .increased ? 1 : 0.6)
                .allowsHitTesting(false)
        }
    }

    private var foregroundColor: Color {
        switch tone {
        case .positive: return DRColor.good
        case .warning: return DRColor.gold
        case .neutral: return DRColor.dim
        case .accent: return DRColor.accent
        case .plum: return DRColor.plum
        case .destructive: return DRColor.danger
        }
    }

    private var backgroundColor: Color {
        switch tone {
        case .positive: return DRColor.mint
        case .warning: return DRColor.sand
        case .neutral: return DRColor.page
        case .accent: return DRColor.tint
        case .plum: return DRColor.lav
        case .destructive: return DRColor.dangerTint
        }
    }

    private var borderColor: Color {
        let opacity: Double = contrast == .increased ? 0.55 : 0.24
        switch tone {
        case .positive: return DRColor.good.opacity(opacity)
        case .warning: return DRColor.gold.opacity(contrast == .increased ? 0.65 : 0.34)
        case .neutral: return DRColor.line.opacity(contrast == .increased ? 2.0 : 1.0)
        case .accent: return DRColor.accent.opacity(opacity)
        case .plum: return DRColor.plum.opacity(opacity)
        case .destructive: return DRColor.danger.opacity(opacity)
        }
    }
}

/// Visual badge for FitStatus (`适用` / `待定` / `不适用`).
public struct FitStatusBadge: View {
    let status: FitStatus

    public init(status: FitStatus) {
        self.status = status
    }

    public var body: some View {
        switch status {
        case .eligible:
            SemanticTag(status.rawValue, systemImage: "checkmark", tone: .positive)
        case .pending:
            SemanticTag(status.rawValue, tone: .warning)
        case .ineligible:
            SemanticTag(status.rawValue, tone: .neutral)
        }
    }
}

/// Visual badge for EntitlementState (`已兑现` / `已入账` / etc.).
public struct EntitlementStateBadge: View {
    let state: EntitlementState

    public init(state: EntitlementState) {
        self.state = state
    }

    public var body: some View {
        switch state {
        case .available:
            SemanticTag("可用", tone: .positive)
        case .claimable:
            SemanticTag("待领取", tone: .warning)
        case .promised:
            SemanticTag("待发放", tone: .accent)
        case .used:
            SemanticTag("已使用", tone: .neutral)
        case .expired:
            SemanticTag("已过期", tone: .neutral)
        case .fulfilled:
            SemanticTag("已兑现", tone: .neutral)
        case .credited:
            SemanticTag("已入账", tone: .positive)
        }
    }
}

/// Loads real bundled PNG logos from `IssuerLogoResources`.
/// Uniform circular silhouette across issuers; Dark mode uses a calm softened neutral backing plate (D5A).
public struct IssuerMarkView: View {
    let issuer: String
    let size: CGFloat
    @Environment(\.colorScheme) private var colorScheme

    public init(issuer: String, size: CGFloat = 24) {
        self.issuer = issuer
        self.size = size
    }

    public var body: some View {
        Group {
            #if canImport(AppKit)
            if let url = IssuerLogoResources.imageURL(for: issuer),
               let nsImage = Self.cachedImage(for: url) {
                if colorScheme == .dark {
                    Image(nsImage: nsImage)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFit()
                        .padding(max(2, size * 0.10))
                        .frame(width: size, height: size)
                        .background(Color(white: 0.88, opacity: 0.84), in: Circle())
                        .overlay {
                            Circle()
                                .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.5)
                        }
                        .clipShape(Circle())
                } else {
                    Image(nsImage: nsImage)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFit()
                        .frame(width: size, height: size)
                        .clipShape(Circle())
                }
            } else {
                fallbackBadge
            }
            #else
            fallbackBadge
            #endif
        }
        .accessibilityHidden(true)
    }

    private var fallbackBadge: some View {
        let isOtherPay = issuer == WorkspacePaymentGrouping.otherPaymentPlatformKey
        let domain: IssuerDomain? = isOtherPay
            ? .payment
            : IssuerRegistry.matchKnownIssuer(rawIssuer: issuer)?.domain
        let symbol: String = {
            if isOtherPay { return "wallet.bifold" }
            if issuer == "alipayhk" { return "globe" }
            switch domain {
            case .bank: return "building.columns"
            case .airline: return "airplane"
            case .payment: return "qrcode"
            case .cardNetwork: return "creditcard"
            case .merchant, .none: return "note.text"
            }
        }()
        return Image(systemName: symbol)
            .font(.system(size: size * 0.54, weight: .medium))
            .foregroundStyle(DRColor.dim)
            .frame(width: size, height: size)
    }

    #if canImport(AppKit)
    @MainActor private static var imageCache: [URL: NSImage] = [:]

    @MainActor
    private static func cachedImage(for url: URL) -> NSImage? {
        if let existing = imageCache[url] { return existing }
        guard let loaded = NSImage(contentsOf: url) else { return nil }
        imageCache[url] = loaded
        return loaded
    }
    #endif
}

/// Quiet reading card surface for Chinese text, quantities, and source evidence.
public struct QuietCard<Content: View>: View {
    let content: Content

    public init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            content
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .drElevatedCard(cornerRadius: 11)
    }
}

/// Classifies an `OfferEntry` into one of 4 real-world Mac presentation modes so invalid QR codes are never fabricated.
public enum EntryPresentationMode: Equatable, Sendable {
    case webURL
    case miniProgramJumpCode
    case posterSunCode
    case appPassphrase

    public static func classify(_ entry: OfferEntry) -> EntryPresentationMode {
        if entry.fromPoster {
            return .posterSunCode
        }
        let trimmed = entry.value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("#小程序://") {
            return .miniProgramJumpCode
        }
        return entry.kind == .url && webDestination(trimmed) != nil ? .webURL : .appPassphrase
    }

    static func webDestination(_ value: String) -> URL? {
        guard let url = URL(string: value.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              url.host?.isEmpty == false else { return nil }
        return url
    }

    func copyTitle(for entry: OfferEntry) -> String? {
        switch self {
        case .webURL: return "复制链接"
        case .miniProgramJumpCode: return "复制小程序码"
        case .appPassphrase:
            if entry.kind == .url { return "复制入口" }
            return entry.label.contains("搜") ? "复制搜索词" : "复制口令"
        case .posterSunCode: return nil
        }
    }
}

/// Type-aware entry control (Decision A + 2B):
/// - Web URL: split `[ label | QR ]` pill; left copies immediately, right opens click-anchored QR-only popover.
/// - Poster sun-code: `[ 扫码报名 ]` opening click-anchored original poster sun-code popover + View Full Poster.
/// - `#小程序://` jump code or App passphrase: single 1-click copy pill (never fabricates an invalid QR code).
public struct EntrySplitActionControl: View {
    let entry: OfferEntry
    let titleOverride: String?
    let prominent: Bool
    let compact: Bool
    let onCopied: (String, URL?) -> Void
    let posterImageURL: URL?
    let onOpenPoster: (() -> Void)?

    @State private var showQRPopover = false
    @State private var isMainHovered = false
    @State private var isQRHovered = false

    public init(
        entry: OfferEntry,
        titleOverride: String? = nil,
        prominent: Bool = false,
        compact: Bool = false,
        onCopied: @escaping (String, URL?) -> Void,
        posterImageURL: URL? = nil,
        onOpenPoster: (() -> Void)? = nil
    ) {
        self.entry = entry
        self.titleOverride = titleOverride
        self.prominent = prominent
        self.compact = compact
        self.onCopied = onCopied
        self.posterImageURL = posterImageURL
        self.onOpenPoster = onOpenPoster
    }

    private var mode: EntryPresentationMode {
        EntryPresentationMode.classify(entry)
    }

    public var body: some View {
        switch mode {
        case .webURL:
            HStack(spacing: 0) {
                Button(action: copyPrimary) {
                    Text(titleOverride ?? entry.label)
                        .font(compact ? DRFont.footnoteStrong : DRFont.calloutStrong)
                        .padding(.leading, compact ? 12 : 16)
                        .padding(.trailing, compact ? 9 : 12)
                        .frame(minHeight: compact ? 32 : 36)
                        .background(isMainHovered ? segmentHighlight : .clear)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { isMainHovered = $0 }

                Button {
                    showQRPopover.toggle()
                } label: {
                    Image(systemName: "qrcode")
                        .font(compact ? DRFont.calloutStrong : DRFont.bodyStrong)
                        .padding(.leading, compact ? 9 : 11)
                        .padding(.trailing, compact ? 11 : 13)
                        .frame(minHeight: compact ? 32 : 36)
                        .background(isQRHovered || showQRPopover ? segmentHighlight : .clear)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { isQRHovered = $0 }
                .padding(.leading, 1)
                // An overlay follows the button height without competing for the dock's height.
                .overlay(alignment: .leading) {
                    Rectangle()
                        .fill(prominent ? Color.white.opacity(0.38) : DRColor.accent.opacity(0.32))
                        .frame(width: 1)
                        .padding(.vertical, 6)
                        .allowsHitTesting(false)
                }
                .accessibilityLabel("显示二维码")
                .accessibilityIdentifier("entry.qr")
                .popover(isPresented: $showQRPopover, arrowEdge: .top) {
                    EntryWebQRContent(value: entry.value)
                }
            }
            .foregroundStyle(prominent ? Color.white : DRColor.accent)
            .background(prominent ? DRColor.solid : DRColor.tint, in: Capsule())
            .clipShape(Capsule())

        case .posterSunCode:
            if let posterImageURL, let poster = NSImage(contentsOf: posterImageURL) {
                Button {
                    showQRPopover.toggle()
                } label: {
                    Label("扫码报名", systemImage: "qrcode")
                }
                .buttonStyle(DRPillButtonStyle(prominent ? .primary : .secondary, compact: compact))
                .popover(isPresented: $showQRPopover, arrowEdge: .top) {
                    EntryPosterCodeContent(poster: poster, onOpenPoster: onOpenPoster.map { action in
                        { showQRPopover = false; action() }
                    })
                }
            }

        case .miniProgramJumpCode, .appPassphrase:
            if let caption = mode.copyTitle(for: entry) {
                actionPill(title: caption, systemImage: "doc.on.doc", action: copyPrimary)
            }
        }
    }

    private var segmentHighlight: Color {
        prominent ? Color.white.opacity(0.15) : DRColor.accent.opacity(0.13)
    }

    private func actionPill(title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
        }
        .buttonStyle(DRPillButtonStyle(prominent ? .primary : .secondary, compact: compact))
    }

    private func copyPrimary() {
        copyTextToPasteboard(entry.value)
        switch mode {
        case .webURL:
            onCopied("已复制链接", EntryPresentationMode.webDestination(entry.value))
        case .miniProgramJumpCode:
            onCopied("已复制小程序码 · 粘贴到微信即可打开", nil)
        case .appPassphrase:
            onCopied(entry.kind == .url ? "已复制入口" : "已复制「\(entry.value)」· 打开对应 App 粘贴或搜索", nil)
        case .posterSunCode:
            showQRPopover = true
        }
    }
}

/// Pure QR-only popover with concentric rounded scan-safe white quiet zone (F2).
struct EntryWebQRContent: View {
    let value: String

    var body: some View {
        Group {
            if let cgImage = QRCodeRenderer.generateCGImage(from: value, dimension: 156) {
                Image(cgImage, scale: 1.0, label: Text("报名链接二维码"))
                    .interpolation(.none)
                    .resizable()
                    .frame(width: 144, height: 144)
                    .accessibilityIdentifier("entry.qr.image")
            }
        }
        .padding(14)
        .background(Color.white, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .padding(6)
    }
}

struct EntryPosterCodeContent: View {
    let poster: NSImage
    let onOpenPoster: (() -> Void)?

    var body: some View {
        VStack(spacing: 10) {
            Image(nsImage: poster)
                .resizable()
                .scaledToFit()
                .frame(maxWidth: 236, maxHeight: 380)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .accessibilityLabel("原始报名海报")

            if let onOpenPoster {
                Button("查看完整海报", action: onOpenPoster)
                    .buttonStyle(.bordered)
                    .controlSize(.regular)
            }
        }
        .padding(12)
    }
}

/// Native macOS 26 sheet shown when inspecting an entry directly (D4A).
public struct EntryLinkSheet: View {
    let entry: OfferEntry
    let campaignTitle: String?
    @Environment(\.dismiss) private var dismiss
    @State private var copied = false

    public init(entry: OfferEntry, campaignTitle: String? = nil) {
        self.entry = entry
        self.campaignTitle = campaignTitle
    }

    private var mode: EntryPresentationMode {
        EntryPresentationMode.classify(entry)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(entry.label)
                .font(DRFont.sheetTitle)
                .foregroundStyle(DRColor.ink)

            if let campaignTitle, !campaignTitle.isEmpty {
                Text(campaignTitle)
                    .font(DRFont.subheadlineStrong)
                    .foregroundStyle(DRColor.dim)
            }

            if let copyTitle = mode.copyTitle(for: entry) {
                if mode == .webURL {
                    EntryWebQRContent(value: entry.value)
                        .frame(maxWidth: .infinity)
                }

                Text(entry.value)
                    .font(DRFont.monoFootnote)
                    .foregroundStyle(DRColor.ink)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
                    .drElevatedCard(cornerRadius: 10)

                SheetFooterBar {
                    Button("关闭") { dismiss() }
                        .buttonStyle(.bordered)
                        .keyboardShortcut(.cancelAction)
                    Button {
                        copyTextToPasteboard(entry.value)
                        copied = true
                    } label: {
                        Label(copied ? "已复制" : copyTitle, systemImage: copied ? "checkmark" : "doc.on.doc")
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                }
            } else {
                Text("此报名码来自原始海报，请在活动详情中查看原图。")
                    .font(DRFont.callout)
                    .foregroundStyle(DRColor.dim)

                SheetFooterBar {
                    Button("关闭") { dismiss() }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.cancelAction)
                }
            }
        }
        .padding(20)
        .frame(width: 380)
    }
}

/// Copies a string to the system pasteboard on macOS.
@MainActor
public func copyTextToPasteboard(_ text: String) {
    #if canImport(AppKit)
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
    #endif
}

/// Formats a quantity with thousands grouping and consistent spacing (e.g., `32,500 里程`).
public func formattedGroupedQuantity(_ quantity: ScaledQuantity) -> String {
    let number = quantity.decimalValue.formatted(.number.grouping(.automatic).precision(.fractionLength(0...2)))
    switch quantity.unit {
    case .miles: return "\(number) 里程"
    case .points: return "\(number) 点"
    case .count: return "\(number) 次"
    case .cny: return "¥\(number)"
    case .usd: return "$\(number)"
    case .hkd: return "HK$\(number)"
    case .percent: return "\(number)%"
    }
}

/// Formats qualifying airline segments with thousands grouping (e.g., `24 航段`).
public func formattedSegments(_ quantity: ScaledQuantity) -> String {
    let number = quantity.decimalValue.formatted(.number.grouping(.automatic).precision(.fractionLength(0...2)))
    return "\(number) 航段"
}

/// Maps internal offer field keys to user-facing Chinese labels (F6).
public func offerFieldDisplayName(_ fieldKey: String) -> String {
    switch fieldKey {
    case "title": return "活动名称"
    case "benefit": return "优惠与门槛"
    case "deadline": return "截止时间"
    case "path": return "参与路径"
    case "cadence": return "活动频次"
    case "category": return "类别"
    case "issuer": return "机构"
    case "audience": return "适用对象"
    default: return fieldKey
    }
}

/// Displays a human-readable Chinese label for `ReminderLevel`.
public func reminderLevelDisplay(_ level: ReminderLevel) -> String {
    switch level {
    case .off: return "提醒关闭"
    case .normal: return "常规提醒"
    case .mustGrab: return "必抢提醒"
    }
}

/// Displays a human-readable Chinese label for `OfferCategory`.
public func offerCategoryDisplay(_ category: OfferCategory) -> String {
    switch category {
    case .taskCampaign: return "达标挑战"
    case .timedDrop: return "定时抢购"
    case .directDiscount: return "直接满减"
    case .cardApply: return "办卡礼"
    case .pointsBonus: return "积分里程"
    }
}

/// Displays a human-readable Chinese label for `WalletFamily`.
public func walletFamilyDisplay(_ family: WalletFamily) -> String {
    switch family {
    case .voucherInstance: return "单张券"
    case .allowancePool: return "共享点数池"
    case .pointsMilesAccount: return "积分里程"
    case .membershipStatus: return "会员等级"
    case .standingPrivilege: return "常驻礼遇"
    case .recurringClaimRight: return "领取资格"
    }
}

/// Displays a human-readable Chinese label for `SourceErrorCategory`.
public func sourceErrorCategoryDisplay(_ category: SourceErrorCategory) -> String {
    switch category {
    case .falseNegative: return "漏识别（应入库未入库）"
    case .falsePositive: return "误识别（不应入库却入库）"
    case .extractionError: return "字段提取错误"
    case .mergeOrRoutingError: return "合并 / 机构归属错误"
    case .receiptOrProgressError: return "回执 / 进度识别错误"
    case .other: return "其他错误"
    }
}

/// Displays a human-readable Chinese label for `SourceConsumptionOutcome`.
public func sourceOutcomeDisplay(_ outcome: SourceConsumptionOutcome) -> (label: String, tone: SemanticTag.Tone) {
    switch outcome {
    case .ingested: return ("已入库", .positive)
    case .filteredOut: return ("已过滤忽略", .neutral)
    case .failed: return ("识别失败", .warning)
    case .pending: return ("待处理", .accent)
    }
}

/// Displays a concise Chinese label for an `OfferFieldChange`.
public func offerFieldChangeLabel(_ change: OfferFieldChange) -> String {
    let fieldName: String = switch change.field {
    case "deadline": "截止"
    case "benefit": "优惠"
    case "title": "标题"
    case "cadence": "频次"
    case "path": "路径"
    default: change.field
    }
    return "\(fieldName) \(change.previous) → \(change.current)"
}
