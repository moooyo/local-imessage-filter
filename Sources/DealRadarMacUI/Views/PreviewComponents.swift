import DealRadarCore
import SwiftUI
#if canImport(AppKit)
import AppKit
#endif

/// Compact 5–6pt-corner semantic tag matching the Liquid Glass palette.
public struct SemanticTag: View {
    public enum Tone {
        case positive
        case warning
        case neutral
        case accent
        case plum
        case destructive
        case outlined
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
                    .font(.system(size: 10, weight: .semibold))
            }
            Text(text)
        }
        .font(DRFont.captionStrong)
        .monospacedDigit()
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .foregroundStyle(foregroundColor)
        .background(backgroundColor, in: RoundedRectangle(cornerRadius: 5.5, style: .continuous))
        .overlay {
            if tone == .outlined || contrast == .increased {
                RoundedRectangle(cornerRadius: 5.5, style: .continuous)
                    .strokeBorder(borderColor, lineWidth: contrast == .increased ? 1 : 1)
                    .allowsHitTesting(false)
            }
        }
    }

    private var foregroundColor: Color {
        switch tone {
        case .positive: return DRColor.good
        case .warning: return DRColor.gold
        case .neutral, .outlined: return DRColor.dim
        case .accent: return DRColor.accent
        case .plum: return DRColor.plum
        case .destructive: return DRColor.danger
        }
    }

    private var backgroundColor: Color {
        switch tone {
        case .positive: return DRColor.mint
        case .warning: return DRColor.sand
        case .neutral: return DRColor.hover
        case .accent: return DRColor.tint
        case .plum: return DRColor.lav
        case .destructive: return DRColor.dangerTint
        case .outlined: return .clear
        }
    }

    private var borderColor: Color {
        if tone == .outlined {
            return contrast == .increased ? Color.primary.opacity(0.45) : DRColor.line
        }
        let opacity: Double = 0.55
        switch tone {
        case .positive: return DRColor.good.opacity(opacity)
        case .warning: return DRColor.gold.opacity(0.65)
        case .neutral: return DRColor.line.opacity(2.0)
        case .accent: return DRColor.accent.opacity(opacity)
        case .plum: return DRColor.plum.opacity(opacity)
        case .destructive: return DRColor.danger.opacity(opacity)
        case .outlined: return DRColor.line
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
            SemanticTag(status.rawValue, tone: .positive)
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
            SemanticTag("待发放", tone: .warning)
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

/// Loads real bundled PNG logos from `IssuerLogoResources` with concentric rounded-square geometry.
public struct IssuerMarkView: View {
    let issuer: String
    let size: CGFloat
    let cornerRadius: CGFloat
    let circular: Bool
    @Environment(\.colorScheme) private var colorScheme

    public init(issuer: String, size: CGFloat = 24, cornerRadius: CGFloat? = nil, circular: Bool = false) {
        self.issuer = issuer
        self.size = size
        self.cornerRadius = cornerRadius ?? max(4, (size * 0.26).rounded())
        self.circular = circular
    }

    public var body: some View {
        Group {
            #if canImport(AppKit)
            if let url = IssuerLogoResources.imageURL(for: issuer),
               let cached = Self.cachedImage(for: url) {
                if circular {
                    logoImage(cached, shape: Circle())
                } else {
                    logoImage(cached, shape: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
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

    #if canImport(AppKit)
    private enum DarkModeLogoStyle {
        case normal
        case liftBrightness
        case lightBacking
    }

    @ViewBuilder
    private func logoImage<S: InsettableShape>(_ cached: CachedLogo, shape: S) -> some View {
        if cached.darkModeStyle == .lightBacking && colorScheme == .dark {
            Image(nsImage: cached.image)
                .resizable()
                .scaledToFit()
                .padding(max(2, size * 0.12))
                .frame(width: size, height: size)
                .background(Color.white.opacity(0.92), in: shape)
                .overlay {
                    shape.strokeBorder(Color.white.opacity(0.16), lineWidth: 0.5)
                }
                .clipShape(shape)
        } else {
            Image(nsImage: colorScheme == .dark ? (cached.darkLiftedImage ?? cached.image) : cached.image)
                .resizable()
                .scaledToFit()
                .frame(width: size, height: size)
                .clipShape(shape)
        }
    }
    #endif

    private var fallbackBadge: some View {
        let isOtherPay = issuer == WorkspacePaymentGrouping.otherPaymentPlatformKey
        let isOtherBank = issuer == WorkspaceBankGrouping.otherBankKey
        let domain: IssuerDomain? = isOtherPay
            ? .payment
            : (isOtherBank ? .bank : IssuerRegistry.matchKnownIssuer(rawIssuer: issuer)?.domain)
        let symbol: String = {
            if isOtherPay { return "ellipsis.circle" }
            if isOtherBank { return "building.columns" }
            if issuer == "alipayhk" { return "globe" }
            switch domain {
            case .bank: return "building.columns"
            case .airline: return "airplane"
            case .payment: return "qrcode"
            case .cardNetwork: return "creditcard"
            case .merchant, .none: return "note.text"
            }
        }()
        return Group {
            if isOtherPay || isOtherBank {
                Image(systemName: symbol)
                    .font(.system(size: isOtherPay ? size * 0.85 : size * 0.72, weight: .medium))
                    .foregroundStyle(DRColor.accent)
                    .frame(width: size, height: size)
            } else if size >= 28 && !issuer.isEmpty {
                let firstChar = String(IssuerRegistry.canonicalName(for: issuer).prefix(1))
                Text(firstChar)
                    .font(.system(size: size * 0.44, weight: .bold))
                    .foregroundStyle(DRColor.dim)
                    .frame(width: size, height: size)
                    .background(DRColor.hover, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            } else {
                Image(systemName: symbol)
                    .font(.system(size: size * 0.58, weight: .medium))
                    .foregroundStyle(DRColor.dim)
                    .frame(width: size, height: size)
            }
        }
    }

    #if canImport(AppKit)
    private struct CachedLogo {
        let image: NSImage
        let darkLiftedImage: NSImage?
        let darkModeStyle: DarkModeLogoStyle
    }

    @MainActor private static var imageCache: [URL: CachedLogo] = [:]

    @MainActor
    private static func cachedImage(for url: URL) -> CachedLogo? {
        if let existing = imageCache[url] { return existing }
        guard let loaded = NSImage(contentsOf: url) else { return nil }
        let style = detectDarkModeLogoStyle(loaded)
        let darkLifted = (style == .liftBrightness) ? bakeLiftedDarkImage(loaded) : nil
        let entry = CachedLogo(image: loaded, darkLiftedImage: darkLifted, darkModeStyle: style)
        imageCache[url] = entry
        return entry
    }

    /// Pre-bakes the +0.16 brightness / 1.15x saturation lift once into a cached bitmap so scrolling
    /// hundreds of bank logos never attaches live per-frame Metal color-matrix filters.
    private static func bakeLiftedDarkImage(_ image: NSImage) -> NSImage? {
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let width = cgImage.width
        let height = cgImage.height
        guard width > 0, height > 0 else { return nil }
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        guard let ctx = CGContext(
            data: &pixels,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        for i in stride(from: 0, to: pixels.count, by: 4) {
            let a = Double(pixels[i + 3]) / 255.0
            guard a > 0.001 else { continue }
            var r = Double(pixels[i]) / (255.0 * a)
            var g = Double(pixels[i + 1]) / (255.0 * a)
            var b = Double(pixels[i + 2]) / (255.0 * a)
            // Brightness +0.16, saturation * 1.15 (matching SwiftUI .brightness(0.16).saturation(1.15))
            r = min(1, max(0, r + 0.16))
            g = min(1, max(0, g + 0.16))
            b = min(1, max(0, b + 0.16))
            let gray = 0.2126 * r + 0.7152 * g + 0.0722 * b
            r = min(1, max(0, gray + (r - gray) * 1.15))
            g = min(1, max(0, gray + (g - gray) * 1.15))
            b = min(1, max(0, gray + (b - gray) * 1.15))
            pixels[i] = UInt8((r * a * 255.0).rounded())
            pixels[i + 1] = UInt8((g * a * 255.0).rounded())
            pixels[i + 2] = UInt8((b * a * 255.0).rounded())
        }
        guard let outCG = ctx.makeImage() else { return nil }
        return NSImage(cgImage: outCG, size: image.size)
    }

    /// Only pure-black transparent marks (e.g. Apple Pay) need a light backing in Dark Mode.
    /// Deep navy/crimson bare marks (e.g. BOCOM, CMB, Air China) get a subtle brightness lift in Dark Mode without white stickers.
    private static func detectDarkModeLogoStyle(_ image: NSImage) -> DarkModeLogoStyle {
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return .normal
        }
        let sampleSize = 32
        var pixels = [UInt8](repeating: 0, count: sampleSize * sampleSize * 4)
        guard let ctx = CGContext(
            data: &pixels,
            width: sampleSize,
            height: sampleSize,
            bitsPerComponent: 8,
            bytesPerRow: sampleSize * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return .normal
        }
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: sampleSize, height: sampleSize))
        var transparentCount = 0
        var opaqueCount = 0
        var darkOpaqueCount = 0
        var lumSum = 0.0
        for i in stride(from: 0, to: pixels.count, by: 4) {
            let a = Double(pixels[i + 3]) / 255.0
            if a < 0.15 {
                transparentCount += 1
                continue
            }
            opaqueCount += 1
            let r = Double(pixels[i]) / (255.0 * a)
            let g = Double(pixels[i + 1]) / (255.0 * a)
            let b = Double(pixels[i + 2]) / (255.0 * a)
            let luminance = 0.2126 * r + 0.7152 * g + 0.0722 * b
            lumSum += luminance
            if luminance < 0.18 {
                darkOpaqueCount += 1
            }
        }
        let transparentFraction = Double(transparentCount) / Double(sampleSize * sampleSize)
        let darkFraction = opaqueCount > 0 ? Double(darkOpaqueCount) / Double(opaqueCount) : 0
        let avgLum = opaqueCount > 0 ? lumSum / Double(opaqueCount) : 1.0
        if transparentFraction > 0.40 && darkFraction > 0.50 {
            return .lightBacking
        }
        if transparentFraction > 0.45 && avgLum < 0.34 {
            return .liftBrightness
        }
        return .normal
    }
    #endif
}

/// Renders the real Rewards Filter app icon (`AppIcon.png` from `DealRadarMacUI` bundle, falling back to `NSApp.applicationIconImage`).
public struct AppIconMarkView: View {
    let size: CGFloat

    public init(size: CGFloat = 38) {
        self.size = size
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.224, style: .continuous)
        Group {
            #if canImport(AppKit)
            if let nsImage = Self.loadedIconImage {
                Image(nsImage: nsImage)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFill()
                    .frame(width: size, height: size)
                    .clipShape(shape)
                    .overlay {
                        shape
                            .strokeBorder(Color.black.opacity(0.08), lineWidth: 0.5)
                            .allowsHitTesting(false)
                    }
                    .shadow(color: Color.black.opacity(0.12), radius: max(2, size * 0.06), y: max(1, size * 0.03))
            } else {
                fallbackIcon(shape: shape)
            }
            #else
            fallbackIcon(shape: shape)
            #endif
        }
        .accessibilityHidden(true)
    }

    private func fallbackIcon<S: Shape>(shape: S) -> some View {
        Image(systemName: "ticket.fill")
            .font(.system(size: size * 0.48, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(DRColor.solid, in: shape)
    }

    #if canImport(AppKit)
    @MainActor
    public static var nsImage: NSImage? { loadedIconImage }

    @MainActor
    private static let loadedIconImage: NSImage? = {
        if let url = Bundle.module.url(forResource: "AppIcon", withExtension: "png"),
           let img = NSImage(contentsOf: url) {
            return img
        }
        return NSApplication.shared.applicationIconImage
    }()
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
        .drElevatedCard(cornerRadius: 14)
    }
}

/// Classifies an `OfferEntry` into one of 4 real-world Mac presentation modes so invalid QR codes are never fabricated.
public enum EntryPresentationMode: Equatable, Sendable {
    case webURL
    case miniProgramJumpCode
    case posterSunCode
    case appPassphrase

    public static func classify(_ entry: OfferEntry) -> EntryPresentationMode {
        let trimmed = entry.value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("#小程序://") {
            return .miniProgramJumpCode
        }
        if entry.kind == .url && webDestination(trimmed) != nil {
            return .webURL
        }
        if entry.fromPoster {
            return .posterSunCode
        }
        return .appPassphrase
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
    let showsLeadingIcon: Bool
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
        showsLeadingIcon: Bool = true,
        onCopied: @escaping (String, URL?) -> Void,
        posterImageURL: URL? = nil,
        onOpenPoster: (() -> Void)? = nil
    ) {
        self.entry = entry
        self.titleOverride = titleOverride
        self.prominent = prominent
        self.compact = compact
        self.showsLeadingIcon = showsLeadingIcon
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
                    HStack(spacing: 6) {
                        if showsLeadingIcon {
                            Image(systemName: "link")
                                .font(.system(size: compact ? 12 : 13, weight: .semibold))
                        }
                        Text(titleOverride ?? defaultWebTitle)
                            .font(compact ? DRFont.footnoteStrong : DRFont.calloutStrong)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    .padding(.leading, compact ? 12 : 16)
                    .padding(.trailing, compact ? 10 : 12)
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
                        .font(.system(size: compact ? 13 : 15, weight: .medium))
                        .padding(.leading, compact ? 10 : 11)
                        .padding(.trailing, compact ? 12 : 13)
                        .frame(minHeight: compact ? 32 : 36)
                        .background(isQRHovered || showQRPopover ? segmentHighlight : .clear)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { isQRHovered = $0 }
                .padding(.leading, 1)
                .overlay(alignment: .leading) {
                    Rectangle()
                        .fill(prominent ? Color.white.opacity(0.35) : DRColor.line)
                        .frame(width: 1)
                        .padding(.vertical, 8)
                        .allowsHitTesting(false)
                }
                .accessibilityLabel("显示二维码")
                .accessibilityIdentifier("entry.qr")
                .popover(isPresented: $showQRPopover, arrowEdge: .top) {
                    EntryWebQRContent(value: entry.value)
                }
            }
            .foregroundStyle(prominent ? Color.white : DRColor.accent)
            .background(prominent ? DRColor.solid : DRColor.popoverCard, in: Capsule())
            .overlay {
                if !prominent {
                    Capsule()
                        .strokeBorder(DRColor.line, lineWidth: 0.5)
                        .allowsHitTesting(false)
                }
            }
            .shadow(color: prominent ? .clear : Color.black.opacity(0.08), radius: 2, y: 1)
            .clipShape(Capsule())

        case .posterSunCode:
            if let posterImageURL {
                Button {
                    showQRPopover.toggle()
                } label: {
                    Label("扫码报名", systemImage: "qrcode")
                }
                .buttonStyle(DRPillButtonStyle(prominent ? .primary : .secondary, compact: compact))
                .popover(isPresented: $showQRPopover, arrowEdge: .top) {
                    EntryPosterCodeContent(posterURL: posterImageURL, onOpenPoster: onOpenPoster.map { action in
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

    private var defaultWebTitle: String {
        if entry.purpose == .enrollment && (entry.label.isEmpty || entry.label == "打开报名页") {
            return "复制报名链接"
        }
        return entry.label.isEmpty ? "复制链接" : entry.label
    }

    private var segmentHighlight: Color {
        prominent ? Color.white.opacity(0.15) : DRColor.tint
    }

    private func actionPill(title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .lineLimit(1)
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
    let poster: NSImage?
    let posterURL: URL?
    let onOpenPoster: (() -> Void)?
    @State private var loadedPoster: NSImage?

    init(poster: NSImage, onOpenPoster: (() -> Void)?) {
        self.poster = poster
        self.posterURL = nil
        self.onOpenPoster = onOpenPoster
        self._loadedPoster = State(initialValue: poster)
    }

    init(posterURL: URL, onOpenPoster: (() -> Void)?) {
        self.poster = nil
        self.posterURL = posterURL
        self.onOpenPoster = onOpenPoster
        #if canImport(AppKit)
        self._loadedPoster = State(initialValue: PosterImageCache.cachedImage(for: posterURL, maxPixelSize: 760))
        #else
        self._loadedPoster = State(initialValue: nil)
        #endif
    }

    var body: some View {
        VStack(spacing: 10) {
            if let activeImage = poster ?? loadedPoster {
                Image(nsImage: activeImage)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: 236, maxHeight: 380)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .accessibilityLabel("原始报名海报")
            } else {
                ProgressView()
                    .controlSize(.small)
                    .frame(width: 200, height: 200)
            }

            if let onOpenPoster {
                Button("查看完整海报", action: onOpenPoster)
                    .buttonStyle(.drCompactNeutral)
            }
        }
        .padding(12)
        .task(id: posterURL) {
            #if canImport(AppKit)
            guard poster == nil, let posterURL, loadedPoster == nil else { return }
            loadedPoster = await PosterImageCache.loadImage(for: posterURL, maxPixelSize: 760)
            #endif
        }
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
                    .background(DRColor.popoverCard, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(DRColor.line, lineWidth: 0.5)
                            .allowsHitTesting(false)
                    }

                SheetFooterBar {
                    Button("关闭") { dismiss() }
                        .buttonStyle(.drNeutral)
                        .keyboardShortcut(.cancelAction)
                    Button {
                        copyTextToPasteboard(entry.value)
                        copied = true
                    } label: {
                        Label(copied ? "已复制" : copyTitle, systemImage: copied ? "checkmark" : "doc.on.doc")
                    }
                    .buttonStyle(.drPrimary)
                    .keyboardShortcut(.defaultAction)
                }
            } else {
                Text("此报名码来自原始海报，请在活动详情中查看原图。")
                    .font(DRFont.callout)
                    .foregroundStyle(DRColor.dim)

                SheetFooterBar {
                    Button("关闭") { dismiss() }
                        .buttonStyle(.drPrimary)
                        .keyboardShortcut(.cancelAction)
                }
            }
        }
        .padding(22)
        .frame(width: 380)
        .frame(maxHeight: .infinity, alignment: .top)
        .drOpaqueSheetSurface()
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

public extension AirlineValidityEvent {
    /// True when every contributing redeemable expiry bucket represents a rolling activity-extended deadline
    /// (e.g. China Eastern 36-month, Hainan 24-month, Cathay 18-month rolling expiry) rather than a fixed batch.
    var isRollingActivityExpiry: Bool {
        guard kind == .redeemableExpiry, !sourceBuckets.isEmpty else { return false }
        return sourceBuckets.allSatisfy {
            $0.label.contains("滚动") || $0.label.contains("顺延") || $0.label.contains("保活")
        }
    }

    /// Concise keep-alive hint extracted from the rolling bucket label (e.g. "任意变动顺延 36 个月").
    var rollingKeepAliveHint: String? {
        guard isRollingActivityExpiry else { return nil }
        for bucket in sourceBuckets {
            if let open = bucket.label.firstIndex(of: "（"),
               let close = bucket.label.firstIndex(of: "）"),
               open < close {
                let inner = String(bucket.label[bucket.label.index(after: open)..<close])
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !inner.isEmpty { return inner }
            }
            if bucket.label.contains("18 个月") { return "任意变动顺延 18 个月" }
            if bucket.label.contains("24 个月") { return "任意变动顺延 24 个月" }
            if bucket.label.contains("36 个月") { return "任意变动顺延 36 个月" }
        }
        return "任意变动自动顺延"
    }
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

/// Displays a concise Chinese label for `SourceErrorCategory` tag pills.
public func sourceErrorCategoryShortDisplay(_ category: SourceErrorCategory) -> String {
    switch category {
    case .falseNegative: return "漏识别"
    case .falsePositive: return "误识别"
    case .extractionError: return "字段抽取错误"
    case .mergeOrRoutingError: return "合并或归属错误"
    case .receiptOrProgressError: return "回执或进度错误"
    case .other: return "其他"
    }
}

/// Displays a human-readable Chinese label for `SourceErrorCategory`.
public func sourceErrorCategoryDisplay(_ category: SourceErrorCategory) -> String {
    switch category {
    case .falseNegative: return "漏识别（应入库未入库）"
    case .falsePositive: return "误识别（不应入库却入库）"
    case .extractionError: return "字段抽取错误"
    case .mergeOrRoutingError: return "合并或归属错误"
    case .receiptOrProgressError: return "回执或进度错误"
    case .other: return "其他"
    }
}

/// Displays a human-readable Chinese label for `SourceConsumptionOutcome`.
public func sourceOutcomeDisplay(_ outcome: SourceConsumptionOutcome) -> (label: String, tone: SemanticTag.Tone) {
    switch outcome {
    case .ingested: return ("入库", .positive)
    case .merged: return ("合并", .accent)
    case .filteredOut: return ("已过滤", .neutral)
    case .failed: return ("失败", .destructive)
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
