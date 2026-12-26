import SwiftUI
#if canImport(AppKit)
import AppKit
#endif

/// Semantic adaptive color tokens matching the macOS 27 Liquid Glass specification across Light and Dark modes.
public enum DRColor {
    private static func dynamic(light: (CGFloat, CGFloat, CGFloat, CGFloat), dark: (CGFloat, CGFloat, CGFloat, CGFloat)) -> Color {
        #if canImport(AppKit)
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let c = isDark ? dark : light
            return NSColor(srgbRed: c.0, green: c.1, blue: c.2, alpha: c.3)
        })
        #else
        Color(red: light.0, green: light.1, blue: light.2, opacity: light.3)
        #endif
    }

    /// Primary opaque reading surface (`--win`: #FFFFFF / #1C1C1F)
    public static let paper = dynamic(
        light: (1.0, 1.0, 1.0, 1.0),
        dark: (0.110, 0.110, 0.122, 1.0)
    )

    #if canImport(AppKit)
    public static let paperNSColor = NSColor(name: nil) { appearance in
        let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        return isDark
            ? NSColor(srgbRed: 0.110, green: 0.110, blue: 0.122, alpha: 1.0)
            : NSColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 1.0)
    }
    #endif

    /// Grouped content card / table surface (`--card`: #F3F3F6 / #2A2A2E)
    public static let page = dynamic(
        light: (0.953, 0.953, 0.965, 1.0),
        dark: (0.165, 0.165, 0.180, 1.0)
    )

    /// Opaque modal sheet surface (`--sheet`: #F7F7F9 / #222226)
    public static let sheetBackground = dynamic(
        light: (0.969, 0.969, 0.976, 1.0),
        dark: (0.133, 0.133, 0.149, 1.0)
    )

    /// Subtle hairline border for cards in high-contrast or outlined containers (`--sep`)
    public static let cardBorder = dynamic(
        light: (0.0, 0.0, 0.0, 0.08),
        dark: (1.0, 1.0, 1.0, 0.10)
    )

    /// Master list column opaque background (matches windowBackground per spec)
    public static let listBackground = paper

    /// Neutral button fill / sidebar selection / hover (`--selN`: rgba(0,0,0,.065) / rgba(255,255,255,.10))
    public static let hover = dynamic(
        light: (0.0, 0.0, 0.0, 0.065),
        dark: (1.0, 1.0, 1.0, 0.10)
    )

    /// Alias for neutral container fill (`--selN`)
    public static let neutralFill = hover

    /// Hairline divider (`--sep`: rgba(0,0,0,.08) / rgba(255,255,255,.10))
    public static let line = dynamic(
        light: (0.0, 0.0, 0.0, 0.08),
        dark: (1.0, 1.0, 1.0, 0.10)
    )

    /// Primary ink (`--fg`: #1D1D1F / #F5F5F7)
    public static let ink = dynamic(
        light: (0.114, 0.114, 0.122, 1.0),
        dark: (0.961, 0.961, 0.969, 1.0)
    )

    /// Secondary ink (`--fg2`: #6B6B70 / #A1A1A6)
    public static let dim = dynamic(
        light: (0.420, 0.420, 0.439, 1.0),
        dark: (0.631, 0.631, 0.651, 1.0)
    )

    /// Interactive accent text & icons (`--acct`: #0060D6 / #4DA3FF)
    public static let accent = dynamic(
        light: (0.0, 0.376, 0.839, 1.0),
        dark: (0.302, 0.639, 1.0, 1.0)
    )

    /// Primary solid accent fill (`--acc`: #0064E1 / #1A6FE0)
    public static let solid = dynamic(
        light: (0.0, 0.392, 0.882, 1.0),
        dark: (0.102, 0.435, 0.878, 1.0)
    )

    /// Soft accent tint fill (`--accs`: rgba(0,100,225,.11) / rgba(77,163,255,.16))
    public static let tint = dynamic(
        light: (0.0, 0.392, 0.882, 0.11),
        dark: (0.302, 0.639, 1.0, 0.16)
    )

    /// Positive ink (`--ok`: #17733A / #4CD07D)
    public static let good = dynamic(
        light: (0.090, 0.451, 0.227, 1.0),
        dark: (0.298, 0.816, 0.490, 1.0)
    )

    /// Positive soft fill (`--oks`: rgba(52,199,89,.15) / rgba(76,208,125,.16))
    public static let mint = dynamic(
        light: (0.204, 0.780, 0.349, 0.15),
        dark: (0.298, 0.816, 0.490, 0.16)
    )

    /// Warning / pending / deadline ink (`--wn`: #9A5200 / #FFB340)
    public static let gold = dynamic(
        light: (0.604, 0.322, 0.0, 1.0),
        dark: (1.0, 0.702, 0.251, 1.0)
    )

    /// Warning / pending soft fill (`--wns`: rgba(255,159,10,.17) / rgba(255,179,64,.16))
    public static let sand = dynamic(
        light: (1.0, 0.624, 0.039, 0.17),
        dark: (1.0, 0.702, 0.251, 0.16)
    )

    /// Personal reminder / prior-period accent ink (`--pu`: #7A3FC2 / #C99BFF)
    public static let plum = dynamic(
        light: (0.478, 0.247, 0.761, 1.0),
        dark: (0.788, 0.608, 1.0, 1.0)
    )

    /// Personal reminder soft fill (`--pus`: rgba(175,82,222,.14) / rgba(201,155,255,.16))
    public static let lav = dynamic(
        light: (0.686, 0.322, 0.871, 0.14),
        dark: (0.788, 0.608, 1.0, 0.16)
    )

    /// Destructive / error ink (`--er`: #C4261D / #FF968B — ≥4.5:1 on tinted dark cards)
    public static let danger = dynamic(
        light: (0.769, 0.149, 0.114, 1.0),
        dark: (1.0, 0.588, 0.545, 1.0)
    )

    /// Solid destructive pill fill achieving ≥4.5:1 contrast with pure white text in both Light & Dark modes
    public static let dangerSolid = dynamic(
        light: (0.769, 0.149, 0.114, 1.0),
        dark: (0.816, 0.176, 0.141, 1.0)
    )

    /// Destructive soft fill (`--ers`: rgba(255,59,48,.12) / rgba(255,107,96,.16))
    public static let dangerTint = dynamic(
        light: (1.0, 0.231, 0.188, 0.12),
        dark: (1.0, 0.420, 0.376, 0.16)
    )

    /// Evidence / search match highlight (`--hl`: rgba(255,204,0,.36) / rgba(255,214,10,.26))
    public static let evidenceHighlight = dynamic(
        light: (1.0, 0.800, 0.0, 0.36),
        dark: (1.0, 0.839, 0.039, 0.26)
    )

    /// Elevated reading card inside popovers, menu bar panel, and sheets (pure white in light, lifted #303036 in dark so it cleanly elevates above `#222226` sheet chrome)
    public static let popoverCard = dynamic(
        light: (1.0, 1.0, 1.0, 1.0),
        dark: (0.188, 0.188, 0.212, 1.0)
    )

    /// Elevated chip / active segmented pill fill inside grouped cards (pure white in light mode, clear lifted fill in dark mode)
    public static let chipSurface = dynamic(
        light: (1.0, 1.0, 1.0, 1.0),
        dark: (1.0, 1.0, 1.0, 0.18)
    )

    /// Toolbar numeric badge red (`#D93025`)
    public static let badgeRed = Color(red: 0.851, green: 0.188, blue: 0.145)

    /// Poster viewer canvas backdrop (`#EAECEF` / `#141417`)
    public static let posterBackdrop = dynamic(
        light: (0.918, 0.922, 0.937, 1.0),
        dark: (0.078, 0.078, 0.090, 1.0)
    )
}

/// Typography tokens calibrated to the macOS 27 Liquid Glass scale (SF Pro + PingFang SC).
public enum DRFont {
    /// Giant balance display (44pt Bold, e.g. "6 次", "¥20")
    public static let heroMetric: Font = .system(size: 44, weight: .bold)
    /// Offer benefit hero headline (30pt Bold)
    public static let benefitHero: Font = .system(size: 30, weight: .bold)
    /// Detail H1 title (26pt Bold, e.g. "12月消费达标礼")
    public static let detailTitle: Font = .system(size: 26, weight: .bold)
    /// Section / calendar / settings pane title (20pt Bold)
    public static let metric: Font = .system(size: 20, weight: .bold)
    /// Sheet / modal title (17pt Bold)
    public static let sheetTitle: Font = .system(size: 17, weight: .bold)
    /// Toolbar title (15pt Bold)
    public static let toolbarTitle: Font = .system(size: 15, weight: .bold)
    /// Primary list row headline (14pt Semibold)
    public static let rowTitle: Font = .system(size: 14, weight: .semibold)
    /// Secondary card / section / button headline (13pt Semibold)
    public static let subheadlineStrong: Font = .system(size: 13, weight: .semibold)
    /// Standard readable body text (13pt Regular)
    public static let body: Font = .system(size: 13, weight: .regular)
    /// Emphasized body text (13pt Semibold)
    public static let bodyStrong: Font = .system(size: 13, weight: .semibold)
    /// Key-value & control label text (13pt Regular)
    public static let callout: Font = .system(size: 13, weight: .regular)
    /// Emphasized callout (13pt Semibold)
    public static let calloutStrong: Font = .system(size: 13, weight: .semibold)
    /// Auxiliary metadata & subtitles (12pt Regular)
    public static let footnote: Font = .system(size: 12, weight: .regular)
    /// Emphasized auxiliary text (12pt Semibold)
    public static let footnoteStrong: Font = .system(size: 12, weight: .semibold)
    /// Compact secondary captions & timestamps (11pt Regular)
    public static let caption: Font = .system(size: 11, weight: .regular)
    /// Emphasized tags & group headers (11pt Semibold)
    public static let captionStrong: Font = .system(size: 11, weight: .semibold)
    /// Micro calendar / badge captions (11pt Semibold)
    public static let micro: Font = .system(size: 11, weight: .semibold)
    /// Monospaced voucher code inside detail card (17pt Semibold)
    public static let code: Font = .system(size: 17, weight: .semibold, design: .monospaced)
    /// Large monospaced voucher code inside credential sheet (20pt Semibold)
    public static let credentialCode: Font = .system(size: 20, weight: .semibold, design: .monospaced)
    /// Monospaced excerpt / URL (11pt Regular)
    public static let monoFootnote: Font = .system(size: 11, weight: .regular, design: .monospaced)
}

// MARK: - Unified macOS 26 Native Content Button Styles (Opaque, Never Glass)

public struct DRPillButtonStyle: ButtonStyle {
    public enum Variant {
        case primary
        case secondary
        case neutral
        case destructive
    }

    let variant: Variant
    let compact: Bool
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.isCompactDetail) private var isCompactDetail
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    public init(_ variant: Variant, compact: Bool = false) {
        self.variant = variant
        self.compact = compact
    }

    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(compact ? DRFont.footnoteStrong : DRFont.calloutStrong)
            .foregroundStyle(foreground)
            .padding(.horizontal, compact ? 12 : (isCompactDetail ? 12 : 16))
            .frame(minHeight: compact ? 28 : 34)
            .background(background(isHighlighted: isEnabled && isHovered), in: Capsule())
            .overlay {
                if contrast == .increased || variant == .destructive {
                    Capsule()
                        .strokeBorder(borderColor, lineWidth: contrast == .increased ? 1 : 0.5)
                }
            }
            .contentShape(Capsule())
            .opacity(isEnabled ? (configuration.isPressed ? 0.84 : 1) : 1)
            .scaleEffect(reduceMotion || !configuration.isPressed ? 1 : 0.985)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: configuration.isPressed)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isHovered)
            .onHover { isHovered = $0 }
    }

    private var foreground: Color {
        if !isEnabled {
            return contrast == .increased ? DRColor.ink.opacity(0.65) : DRColor.dim
        }
        switch variant {
        case .primary: return .white
        case .secondary: return DRColor.accent
        case .neutral: return DRColor.ink
        case .destructive: return DRColor.danger
        }
    }

    private var borderColor: Color {
        switch variant {
        case .primary: return contrast == .increased ? Color.white.opacity(0.5) : .clear
        case .secondary: return DRColor.accent.opacity(contrast == .increased ? 0.55 : 0.18)
        case .neutral: return DRColor.cardBorder.opacity(contrast == .increased ? 2.8 : 1.0)
        case .destructive: return DRColor.danger.opacity(contrast == .increased ? 0.6 : 0.22)
        }
    }

    private func background(isHighlighted: Bool) -> Color {
        if !isEnabled {
            return DRColor.hover.opacity(0.55)
        }
        switch variant {
        case .primary:
            return DRColor.solid.opacity(isHighlighted ? 0.90 : 1)
        case .secondary:
            return isHighlighted ? DRColor.accent.opacity(0.18) : DRColor.tint
        case .neutral:
            return isHighlighted ? DRColor.line : DRColor.hover
        case .destructive:
            return isHighlighted ? DRColor.danger.opacity(0.22) : DRColor.dangerTint
        }
    }
}

public extension ButtonStyle where Self == DRPillButtonStyle {
    static var drPrimary: DRPillButtonStyle { DRPillButtonStyle(.primary, compact: false) }
    static var drSecondary: DRPillButtonStyle { DRPillButtonStyle(.secondary, compact: false) }
    static var drNeutral: DRPillButtonStyle { DRPillButtonStyle(.neutral, compact: false) }
    static var drDestructive: DRPillButtonStyle { DRPillButtonStyle(.destructive, compact: false) }
    static var drCompactPrimary: DRPillButtonStyle { DRPillButtonStyle(.primary, compact: true) }
    static var drCompactSecondary: DRPillButtonStyle { DRPillButtonStyle(.secondary, compact: true) }
    static var drCompactNeutral: DRPillButtonStyle { DRPillButtonStyle(.neutral, compact: true) }
}

/// Flat subtle neutral rounded-rect chip button (`--selN`, `r: 8`, zero bevel shadow) for inline utility actions (`调整`, `我的笔记`, `AI 总结`, `账户资料`, `资料`, etc.).
public struct DRFlatChipButtonStyle: ButtonStyle {
    let cornerRadius: CGFloat
    let minHeight: CGFloat
    let horizontalPadding: CGFloat
    let accentTinted: Bool
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    public init(cornerRadius: CGFloat = 8, minHeight: CGFloat = 28, horizontalPadding: CGFloat = 10, accentTinted: Bool = false) {
        self.cornerRadius = cornerRadius
        self.minHeight = minHeight
        self.horizontalPadding = horizontalPadding
        self.accentTinted = accentTinted
    }

    public func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        configuration.label
            .font(DRFont.footnoteStrong)
            .foregroundStyle(accentTinted ? DRColor.accent : DRColor.ink)
            .padding(.horizontal, horizontalPadding)
            .frame(minHeight: minHeight)
            .background(
                accentTinted
                    ? (isEnabled && isHovered ? DRColor.accent.opacity(0.18) : DRColor.tint)
                    : (isEnabled && isHovered ? DRColor.line : DRColor.hover),
                in: shape
            )
            .overlay {
                if contrast == .increased {
                    shape.strokeBorder(DRColor.cardBorder.opacity(2.6), lineWidth: 1)
                }
            }
            .contentShape(shape)
            .opacity(isEnabled ? (configuration.isPressed ? 0.84 : 1) : 0.45)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isHovered)
            .onHover { isHovered = $0 }
    }
}

public extension ButtonStyle where Self == DRFlatChipButtonStyle {
    static var drFlatChip: DRFlatChipButtonStyle { DRFlatChipButtonStyle() }
    static var drFlatChipCompact: DRFlatChipButtonStyle { DRFlatChipButtonStyle(cornerRadius: 7, minHeight: 22, horizontalPadding: 8) }
    static var drFlatChipAccent: DRFlatChipButtonStyle { DRFlatChipButtonStyle(accentTinted: true) }
}

// MARK: - Editorial Layout Chrome Helpers

extension EnvironmentValues {
    @Entry var isCompactDetail = false
}

extension View {
    func adaptiveDetailLayout() -> some View {
        modifier(AdaptiveDetailLayout())
    }

    /// Applies an opaque grouped card fill (`r: 14`) with Increase Contrast border support.
    func drElevatedCard(cornerRadius: CGFloat = 14) -> some View {
        modifier(DRElevatedCardModifier(cornerRadius: cornerRadius))
    }

    /// Applies an outlined transparent card surface (e.g. prior cycle / estimated payout / empty card slot).
    func drOutlinedCard(cornerRadius: CGFloat = 14) -> some View {
        modifier(DROutlinedCardModifier(cornerRadius: cornerRadius))
    }

    /// Applies the opaque sheet surface background (`#F7F7F9` / `#222226`) and clears AppKit's unintended initial auto-focus ring.
    func drOpaqueSheetSurface() -> some View {
        background(DRColor.sheetBackground)
            .presentationBackground(DRColor.sheetBackground)
            .background {
                #if canImport(AppKit)
                DRSheetInitialFocusResetter()
                #endif
            }
    }
}

private struct DRElevatedCardModifier: ViewModifier {
    let cornerRadius: CGFloat
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        content
            .background(DRColor.page, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay {
                if contrast == .increased {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.35), lineWidth: 1)
                        .allowsHitTesting(false)
                }
            }
    }
}

/// Accessible green-track switch toggle style matching the macOS 27 Liquid Glass design spec
/// (stays crisp green in Light, Dark, and non-key windows instead of AppKit's desaturated gray fallback).
public struct DRGreenSwitchToggleStyle: ToggleStyle {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.labelsVisibility) private var labelsVisibility

    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        let isOn = configuration.isOn
        let switchControl = Button {
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) {
                configuration.isOn.toggle()
            }
        } label: {
            ZStack(alignment: isOn ? .trailing : .leading) {
                Capsule(style: .continuous)
                    .fill(isOn ? DRColor.good : DRColor.hover)
                    .frame(width: 38, height: 22)
                    .overlay {
                        Capsule(style: .continuous)
                            .strokeBorder(isOn ? Color.clear : DRColor.line, lineWidth: 0.5)
                    }
                Circle()
                    .fill(Color.white)
                    .frame(width: 18, height: 18)
                    .shadow(color: Color.black.opacity(0.18), radius: 1.5, y: 0.5)
                    .padding(2)
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .opacity(isEnabled ? 1 : 0.45)
        .accessibilityAddTraits(.isButton)
        .accessibilityValue(isOn ? "开" : "关")

        if labelsVisibility == .hidden {
            switchControl
        } else {
            HStack(spacing: 8) {
                configuration.label
                switchControl
            }
        }
    }
}

public extension ToggleStyle where Self == DRGreenSwitchToggleStyle {
    static var drGreenSwitch: DRGreenSwitchToggleStyle { DRGreenSwitchToggleStyle() }
}

/// Accessible high-contrast checkbox toggle style (≥3:1 unchecked border in Light, Dark, and non-key windows).
public struct DRCheckboxToggleStyle: ToggleStyle {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.labelsVisibility) private var labelsVisibility

    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        let isOn = configuration.isOn
        let box = Button {
            configuration.isOn.toggle()
        } label: {
            let shape = RoundedRectangle(cornerRadius: 4.5, style: .continuous)
            ZStack {
                shape
                    .fill(isOn ? DRColor.solid : DRColor.paper)
                    .frame(width: 16, height: 16)
                    .overlay {
                        if !isOn {
                            shape.strokeBorder(DRColor.dim.opacity(0.70), lineWidth: 1.2)
                        }
                    }
                if isOn {
                    Image(systemName: "checkmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.white)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(isEnabled ? 1 : 0.45)
        .accessibilityAddTraits(.isButton)
        .accessibilityValue(isOn ? "已选择" : "未选择")

        if labelsVisibility == .hidden {
            box
        } else {
            HStack(spacing: 8) {
                box
                configuration.label
            }
        }
    }
}

public extension ToggleStyle where Self == DRCheckboxToggleStyle {
    static var drCheckbox: DRCheckboxToggleStyle { DRCheckboxToggleStyle() }
}

/// Lightweight wrapping flow layout for chips and tags across arbitrary container widths.
struct DRFlowLayout: Layout {
    var spacing: CGFloat = 6
    var lineSpacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        let childProposal = maxWidth.isFinite
            ? ProposedViewSize(width: maxWidth, height: nil)
            : .unspecified
        var currentX: CGFloat = 0
        var currentY: CGFloat = 0
        var rowHeight: CGFloat = 0
        var totalWidth: CGFloat = 0

        for subview in subviews {
            let rawSize = subview.sizeThatFits(childProposal)
            let size = CGSize(
                width: maxWidth.isFinite ? min(rawSize.width, maxWidth) : rawSize.width,
                height: rawSize.height
            )
            if currentX > 0 && currentX + size.width > maxWidth + 0.5 {
                currentX = 0
                currentY += rowHeight + lineSpacing
                rowHeight = 0
            }
            totalWidth = max(totalWidth, currentX + size.width)
            currentX += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: maxWidth.isFinite ? maxWidth : totalWidth, height: currentY + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let maxWidth = bounds.width
        let childProposal = ProposedViewSize(width: maxWidth, height: nil)
        var currentX = bounds.minX
        var currentY = bounds.minY
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let rawSize = subview.sizeThatFits(childProposal)
            let size = CGSize(width: min(rawSize.width, maxWidth), height: rawSize.height)
            if currentX > bounds.minX && currentX + size.width > bounds.maxX + 0.5 {
                currentX = bounds.minX
                currentY += rowHeight + lineSpacing
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: currentX, y: currentY), proposal: ProposedViewSize(size))
            currentX += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

extension EnvironmentValues {
    @Entry var drStableScrollContentWidth: CGFloat? = nil
}

/// Reactively tracks macOS legacy vs overlay scrollbar preference so scroll content reserves
/// the exact legacy scroller gutter (`17pt` on macOS 27) regardless of whether content overflows.
@MainActor
@Observable
final class DRScrollerStyleMonitor {
    static let shared = DRScrollerStyleMonitor()
    private(set) var legacyVerticalGutter: CGFloat = DRScrollerStyleMonitor.currentGutter()
    #if canImport(AppKit)
    private var observer: NSObjectProtocol?
    #endif

    private init() {
        #if canImport(AppKit)
        observer = NotificationCenter.default.addObserver(
            forName: NSScroller.preferredScrollerStyleDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.legacyVerticalGutter = Self.currentGutter()
            }
        }
        #endif
    }

    private static func currentGutter() -> CGFloat {
        #if canImport(AppKit)
        NSScroller.preferredScrollerStyle == .legacy
            ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy)
            : 0
        #else
        0
        #endif
    }
}

extension View {
    /// Resets a detail `ScrollView` to the exact top edge (`y = 0`, preserving top padding) on item switch
    /// only when actually scrolled away from the top, avoiding both the 18pt inner-anchor jump and
    /// unnecessary overlay-scrollbar flashes when already at the top. Also publishes the stable legacy
    /// scroller content width to inner `.drStableLegacyScrollbar()` content.
    func drStableDetailScroll<ResetID: Equatable>(
        resetID: ResetID,
        shouldReset: Bool = true,
        trailingContentMargin: CGFloat = 0
    ) -> some View {
        modifier(DRStableDetailScrollModifier(resetID: resetID, shouldReset: shouldReset))
            .drStableLegacyScrollViewport(trailingContentMargin: trailingContentMargin)
    }

    /// Publishes the exact non-jumping content width (`outerWidth - legacyScrollerWidth - trailingContentMargin`)
    /// for a `ScrollView` when macOS legacy (`Always` / mouse) scrollbars are active. In overlay mode
    /// (`WhenScrolling`), publishes `nil` and leaves layout untouched.
    func drStableLegacyScrollViewport(trailingContentMargin: CGFloat = 0) -> some View {
        modifier(DRLegacyScrollViewportModifier(trailingContentMargin: trailingContentMargin))
    }

    /// Constrains inner `ScrollView` content to the enclosing viewport's stable legacy width so switching
    /// between short and overflowing items never jumps horizontally by the legacy scroller width.
    func drStableLegacyScrollbar() -> some View {
        modifier(DRLegacyScrollbarContentModifier())
    }
}

private struct DRStableDetailScrollModifier<ResetID: Equatable>: ViewModifier {
    let resetID: ResetID
    let shouldReset: Bool
    @State private var scrollPosition = ScrollPosition(edge: .top)
    @State private var isScrolledFromTop = false

    func body(content: Content) -> some View {
        content
            .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
            .scrollPosition($scrollPosition)
            .onScrollGeometryChange(for: Bool.self) { geo in
                (geo.contentOffset.y + geo.contentInsets.top) > 0.5
            } action: { _, scrolled in
                if isScrolledFromTop != scrolled {
                    isScrolledFromTop = scrolled
                }
            }
            .onChange(of: resetID) { _, _ in
                if shouldReset && isScrolledFromTop {
                    scrollPosition.scrollTo(edge: .top)
                }
            }
    }
}

private struct DRLegacyScrollViewportModifier: ViewModifier {
    let trailingContentMargin: CGFloat
    @State private var viewportWidth: CGFloat = 0
    private let scrollerMonitor = DRScrollerStyleMonitor.shared

    private var stableContentWidth: CGFloat? {
        let gutter = scrollerMonitor.legacyVerticalGutter
        guard gutter > 0 else { return nil }
        let usable = viewportWidth - gutter - trailingContentMargin
        return usable > 0 ? usable : nil
    }

    func body(content: Content) -> some View {
        content
            .environment(\.drStableScrollContentWidth, stableContentWidth)
            .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { newWidth in
                if abs(viewportWidth - newWidth) > 0.25 {
                    viewportWidth = newWidth
                }
            }
    }
}

private struct DRLegacyScrollbarContentModifier: ViewModifier {
    @Environment(\.drStableScrollContentWidth) private var stableWidth

    func body(content: Content) -> some View {
        if let stableWidth {
            content
                .frame(width: stableWidth, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            content
        }
    }
}

/// Floating concentric rounded Liquid Glass sidebar container (`r: 16`, inset from window edges)
/// matching the macOS 27 Liquid Glass specification across main workspace, Settings, and Onboarding.
struct DRFloatingGlassSidebar<TopAccessory: View, Content: View>: View {
    let topClearance: CGFloat
    let topAccessory: TopAccessory
    let content: Content
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    init(
        topClearance: CGFloat = 46,
        @ViewBuilder topAccessory: () -> TopAccessory = { EmptyView() },
        @ViewBuilder content: () -> Content
    ) {
        self.topClearance = topClearance
        self.topAccessory = topAccessory()
        self.content = content()
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Spacer(minLength: 0)
                topAccessory
            }
            .padding(.horizontal, 12)
            .frame(height: topClearance, alignment: .center)
            content
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background {
            if reduceTransparency {
                shape.fill(DRColor.page)
            } else if colorScheme == .dark {
                shape.fill(Color(red: 0.153, green: 0.153, blue: 0.173))
            } else {
                shape.fill(Color(red: 0.961, green: 0.965, blue: 0.980))
            }
        }
        .clipShape(shape)
        .overlay {
            ZStack {
                shape
                    .strokeBorder(
                        colorScheme == .dark ? Color.black.opacity(0.60) : Color.black.opacity(0.12),
                        lineWidth: 0.5
                    )
                shape
                    .inset(by: 0.5)
                    .strokeBorder(
                        LinearGradient(
                            colors: [
                                Color.white.opacity(colorScheme == .dark ? 0.15 : 0.92),
                                Color.clear
                            ],
                            startPoint: .top,
                            endPoint: UnitPoint(x: 0.5, y: 0.08)
                        ),
                        lineWidth: 1
                    )
            }
            .allowsHitTesting(false)
        }
        .shadow(
            color: Color.black.opacity(colorScheme == .dark ? 0.30 : 0.075),
            radius: 8,
            y: 3
        )
    }
}

/// Isolated row hover/selection background so pointer hover never invalidates the row's content body.
struct DRRowHoverBackground: ViewModifier {
    let isSelected: Bool
    let selectedFill: Color
    let hoverFill: Color
    let cornerRadius: CGFloat
    let highContrastBorderColor: Color?
    @State private var isHovered = false
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .background(
                isSelected ? selectedFill : (isHovered ? hoverFill : .clear),
                in: shape
            )
            .overlay {
                if contrast == .increased && isSelected, let border = highContrastBorderColor {
                    shape
                        .strokeBorder(border, lineWidth: 1)
                        .allowsHitTesting(false)
                }
            }
            .contentShape(shape)
            .onHover { isHovered = $0 }
    }
}

/// Custom sidebar navigation row using soft neutral `--selN` (`DRColor.hover`) selection
/// so active windows never paint the row solid electric blue or swallow accent icons.
struct DRSidebarRow<Leading: View, Trailing: View>: View {
    let title: String
    let isSelected: Bool
    let action: () -> Void
    let leading: Leading
    let trailing: Trailing

    init(
        title: String,
        isSelected: Bool,
        action: @escaping () -> Void,
        @ViewBuilder leading: () -> Leading,
        @ViewBuilder trailing: () -> Trailing = { EmptyView() }
    ) {
        self.title = title
        self.isSelected = isSelected
        self.action = action
        self.leading = leading()
        self.trailing = trailing()
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                leading
                Text(title)
                    .font(isSelected ? DRFont.bodyStrong : DRFont.body)
                    .foregroundStyle(DRColor.ink)
                    .lineLimit(1)
                Spacer(minLength: 4)
                trailing
            }
            .padding(.horizontal, 10)
            .frame(height: 30)
            .frame(maxWidth: .infinity, alignment: .leading)
            .modifier(DRRowHoverBackground(
                isSelected: isSelected,
                selectedFill: DRColor.hover,
                hoverFill: DRColor.hover.opacity(0.6),
                cornerRadius: 9,
                highContrastBorderColor: DRColor.ink.opacity(0.35)
            ))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// Full-width capsule segmented control whose segments expand evenly across the container width.
struct CompactCapsuleSegmentedControl<Option: Hashable>: View {
    let accessibilityLabel: String
    let options: [Option]
    @Binding var selection: Option
    let title: (Option) -> String

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.self) { option in
                let isSelected = selection == option
                Button {
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.14)) {
                        selection = option
                    }
                } label: {
                    Text(title(option))
                        .font(isSelected ? DRFont.footnoteStrong : DRFont.footnote)
                        .foregroundStyle(isSelected ? DRColor.ink : DRColor.dim)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity)
                        .frame(height: 24)
                        .padding(.horizontal, 10)
                        .background {
                            if isSelected {
                                Capsule()
                                    .fill(DRColor.chipSurface)
                                    .shadow(color: Color.black.opacity(0.08), radius: 2, y: 1)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(3)
        .background(DRColor.hover, in: Capsule())
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(accessibilityLabel)
    }
}

#if canImport(AppKit)
/// Clears AppKit's default initial first-responder assignment on modal sheets upon presentation (and optional token changes)
/// so pickers, toggles, preset chips, and prefilled text fields never open with stray blue focus rings or auto-selected text.
struct DRSheetInitialFocusResetter: NSViewRepresentable {
    var resetToken: Int = 0

    final class Coordinator {
        var lastToken: Int?
    }

    final class HostView: NSView {
        var onAttach: ((NSWindow) -> Void)?
        private var didAttach = false
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard !didAttach, let window else { return }
            didAttach = true
            onAttach?(window)
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> HostView {
        context.coordinator.lastToken = resetToken
        let view = HostView(frame: .zero)
        view.onAttach = { window in
            DispatchQueue.main.async { [weak window] in
                window?.makeFirstResponder(nil)
            }
        }
        return view
    }

    func updateNSView(_ nsView: HostView, context: Context) {
        if context.coordinator.lastToken != resetToken {
            context.coordinator.lastToken = resetToken
            if let window = nsView.window {
                DispatchQueue.main.async { [weak window] in
                    window?.makeFirstResponder(nil)
                }
            }
        }
    }
}

/// Native drag area backing the open 56pt custom Liquid Glass toolbar bar so dragging empty space moves the window.
struct DRWindowDragArea: NSViewRepresentable {
    final class DragView: NSView {
        override var mouseDownCanMoveWindow: Bool { true }
        override func mouseDown(with event: NSEvent) {
            window?.performDrag(with: event)
        }
    }

    func makeNSView(context: Context) -> DragView {
        DragView(frame: .zero)
    }

    func updateNSView(_ nsView: DragView, context: Context) {}
}
#endif

/// Shared Liquid Glass navigation pill surface matching the macOS 27 design specification
/// (`#F5F6FA` Light / `#26272B` Dark, 0.5pt outer stroke, 1pt top inner highlight, soft drop shadow).
struct DRGlassToolbarSurface: ViewModifier {
    var cornerRadius: CGFloat = 18
    var isHovered: Bool = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let fill: Color = {
            if colorScheme == .dark {
                return isHovered
                    ? Color(red: 0.185, green: 0.188, blue: 0.208)
                    : Color(red: 0.153, green: 0.157, blue: 0.173)
            } else {
                return isHovered
                    ? Color(red: 0.935, green: 0.941, blue: 0.961)
                    : Color(red: 0.961, green: 0.965, blue: 0.980)
            }
        }()
        content
            .background(fill, in: shape)
            .overlay {
                ZStack {
                    shape
                        .strokeBorder(
                            contrast == .increased
                                ? Color.primary.opacity(0.35)
                                : (colorScheme == .dark ? Color.black.opacity(0.60) : Color.black.opacity(0.12)),
                            lineWidth: contrast == .increased ? 1 : 0.5
                        )
                    shape
                        .inset(by: 0.5)
                        .strokeBorder(
                            LinearGradient(
                                colors: [
                                    Color.white.opacity(colorScheme == .dark ? 0.15 : 0.92),
                                    Color.clear
                                ],
                                startPoint: .top,
                                endPoint: UnitPoint(x: 0.5, y: 0.55)
                            ),
                            lineWidth: 1
                        )
                }
                .allowsHitTesting(false)
            }
            .shadow(
                color: Color.black.opacity(colorScheme == .dark ? 0.34 : 0.065),
                radius: colorScheme == .dark ? 9 : 6,
                y: colorScheme == .dark ? 3 : 2
            )
    }
}

/// Fused 36pt Liquid Glass toolbar container (`[★ ⋯]`, `[待办 N | + ▾]`, `[校准余额 | ⋯]`, `[< | 今天 | >]`).
struct DRToolbarGlassGroup<Content: View>: View {
    let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        HStack(spacing: 0) {
            content
        }
        .frame(height: 36)
        .modifier(DRGlassToolbarSurface(cornerRadius: 18))
    }
}

/// Centered 1pt × 18pt vertical hairline inside fused Liquid Glass toolbar pills.
struct DRToolbarPillDivider: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Rectangle()
            .fill(colorScheme == .dark ? Color.white.opacity(0.09) : Color.black.opacity(0.11))
            .frame(width: 1, height: 18)
    }
}

/// Standalone neutral Liquid Glass toolbar pill button (`[查看原活动]`, `[已跟踪]`, `[✕ 退出搜索]`).
struct DRGlassToolbarButtonStyle: ButtonStyle {
    var horizontalPadding: CGFloat = 14
    var height: CGFloat = 36
    @State private var isHovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(DRColor.ink)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, horizontalPadding)
            .frame(height: height)
            .modifier(DRGlassToolbarSurface(cornerRadius: height / 2, isHovered: isHovered))
            .contentShape(Capsule())
            .opacity(configuration.isPressed ? 0.84 : 1)
            .scaleEffect(reduceMotion || !configuration.isPressed ? 1 : 0.985)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isHovered)
            .onHover { isHovered = $0 }
    }
}

/// Interactive button segment inside a fused `DRToolbarGlassGroup` pill.
struct DRToolbarGroupSegmentButtonStyle: ButtonStyle {
    var leadingPadding: CGFloat = 14
    var trailingPadding: CGFloat = 14
    @State private var isHovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(DRColor.ink)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.leading, leadingPadding)
            .padding(.trailing, trailingPadding)
            .frame(height: 36)
            .background(
                isHovered || configuration.isPressed ? DRColor.hover.opacity(0.65) : Color.clear,
                in: Capsule()
            )
            .contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.82 : 1)
            .onHover { isHovered = $0 }
    }
}

/// Prominent 36pt solid-blue Liquid Glass primary CTA pill (`[跟踪]`, `[记录使用]`, `[查看券码]`)
/// with top specular highlight and colored blue glow shadow — preserves full contrast in active and inactive windows.
struct DRProminentToolbarButtonStyle: ButtonStyle {
    @State private var isHovered = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        let shape = Capsule()
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(.white)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 16)
            .frame(height: 36)
            .background(DRColor.solid.opacity(isHovered ? 0.92 : 1.0), in: shape)
            .overlay {
                shape
                    .inset(by: 0.5)
                    .strokeBorder(
                        LinearGradient(
                            colors: [Color.white.opacity(0.32), Color.clear],
                            startPoint: .top,
                            endPoint: UnitPoint(x: 0.5, y: 0.55)
                        ),
                        lineWidth: 1
                    )
                    .allowsHitTesting(false)
            }
            .shadow(
                color: DRColor.solid.opacity(colorScheme == .dark ? 0.36 : 0.30),
                radius: 10,
                y: 3
            )
            .contentShape(shape)
            .opacity(configuration.isPressed ? 0.88 : 1)
            .scaleEffect(reduceMotion || !configuration.isPressed ? 1 : 0.985)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isHovered)
            .onHover { isHovered = $0 }
    }
}

/// 32pt Liquid Glass toolbar segmented capsule (`[发现 | 收藏]`, `[列表 | 日历]`, `[按卡片 / 账户 | 按到期]`)
/// with 26pt solid white (Light) / `#4A4A4E` (Dark) elevated active pill matching the design spec 1:1.
struct DRToolbarSegmentedControl<Option: Hashable>: View {
    let accessibilityLabel: String
    let options: [Option]
    @Binding var selection: Option
    let title: (Option) -> String
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let activeFill = colorScheme == .dark
            ? Color(red: 0.290, green: 0.290, blue: 0.306)
            : Color.white

        HStack(spacing: 2) {
            ForEach(options, id: \.self) { option in
                let isSelected = selection == option
                Button {
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.14)) {
                        selection = option
                    }
                } label: {
                    Text(title(option))
                        .font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                        .foregroundStyle(isSelected ? DRColor.ink : DRColor.dim)
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.horizontal, 14)
                        .frame(height: 26)
                        .background {
                            if isSelected {
                                Capsule()
                                    .fill(activeFill)
                                    .shadow(
                                        color: Color.black.opacity(colorScheme == .dark ? 0.22 : 0.09),
                                        radius: 2.5,
                                        y: 1
                                    )
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(3)
        .frame(height: 32)
        .modifier(DRGlassToolbarSurface(cornerRadius: 16))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(accessibilityLabel)
    }
}

/// 250pt × 36pt Liquid Glass toolbar search capsule with `🔍`, prompt, trailing `⌘K` hint,
/// clear button, and focused blue ring matching `发现 · 列表与活动详情.png` & `全局搜索 · 原位结果.png`.
struct DRToolbarSearchField: View {
    @Binding var text: String
    var prompt: String
    var width: CGFloat = 250
    var minWidth: CGFloat? = nil
    var showShortcutHint: Bool = true
    var focusBinding: FocusState<Bool>.Binding
    var onClear: () -> Void
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.controlActiveState) private var controlActiveState

    var body: some View {
        let isFocused = focusBinding.wrappedValue
        let showFocusRing = isFocused && controlActiveState != .inactive
        let shape = Capsule()
        let focusedFill = colorScheme == .dark
            ? Color(red: 0.169, green: 0.169, blue: 0.188)
            : Color.white
        let effectiveMinWidth = minWidth ?? min(width, 150)

        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(showFocusRing ? DRColor.accent : DRColor.dim)

            TextField("", text: $text, prompt: Text(prompt).foregroundStyle(DRColor.dim))
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .foregroundStyle(DRColor.ink)
                .focused(focusBinding)

            if !text.isEmpty {
                Button(action: onClear) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(DRColor.dim)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清除搜索")
            } else if showShortcutHint && !showFocusRing {
                Text("⌘K")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(DRColor.dim.opacity(0.85))
                    .allowsHitTesting(false)
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, 12)
        .frame(minWidth: effectiveMinWidth, idealWidth: width, maxWidth: width)
        .frame(height: 36)
        .background {
            ZStack {
                if showFocusRing {
                    shape.fill(focusedFill)
                } else {
                    Color.clear.modifier(DRGlassToolbarSurface(cornerRadius: 18))
                }
                #if canImport(AppKit)
                DROutsideClickBlurMonitor(isFocused: isFocused) {
                    focusBinding.wrappedValue = false
                }
                #endif
            }
        }
        .overlay {
            if showFocusRing {
                ZStack {
                    shape.strokeBorder(Color(red: 0.0, green: 0.380, blue: 0.851), lineWidth: 1)
                    shape.stroke(Color(red: 0.0, green: 0.392, blue: 0.882, opacity: 0.26), lineWidth: 3)
                }
                .allowsHitTesting(false)
            }
        }
        .contentShape(shape)
        .onTapGesture {
            focusBinding.wrappedValue = true
        }
    }
}

#if canImport(AppKit)
/// Monitors mouse-down events ONLY while the toolbar search field is focused so clicking anywhere outside
/// the search capsule immediately resigns first responder without swallowing the user's click target.
private struct DROutsideClickBlurMonitor: NSViewRepresentable {
    let isFocused: Bool
    let onBlur: () -> Void

    @MainActor
    final class Coordinator {
        var monitor: Any?
        weak var hostView: NSView?
        var onBlur: () -> Void = {}

        func setActive(_ active: Bool) {
            if active {
                guard monitor == nil else { return }
                monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
                    guard let self, let hostView = self.hostView, let window = hostView.window else { return event }
                    guard event.window === window else { return event }
                    let localPoint = hostView.convert(event.locationInWindow, from: nil)
                    if !hostView.bounds.contains(localPoint) {
                        window.makeFirstResponder(nil)
                        self.onBlur()
                    }
                    return event
                }
            } else if let existing = monitor {
                NSEvent.removeMonitor(existing)
                monitor = nil
            }
        }

        isolated deinit {
            if let existing = monitor {
                NSEvent.removeMonitor(existing)
            }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        context.coordinator.hostView = view
        context.coordinator.onBlur = onBlur
        context.coordinator.setActive(isFocused)
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.hostView = nsView
        context.coordinator.onBlur = onBlur
        context.coordinator.setActive(isFocused)
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.setActive(false)
    }
}

/// Configures the hosting NSWindow so custom Liquid Glass toolbar capsules and floating sidebars sit seamlessly
/// over the opaque reading canvas with unified traffic-light geometry and zero titlebar seam.
struct WindowTitlebarChromeConfigurator: NSViewRepresentable {
    var ensureUnifiedToolbar: Bool = false
    var clearInitialFirstResponder: Bool = false
    var firstResponderResetToken: Int = 0

    final class HostView: NSView {
        var onWindowChanged: ((NSWindow?) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            onWindowChanged?(window)
        }
    }

    @MainActor
    final class Coordinator {
        var lastResetToken: Int?
        var configuredWindowNumber: Int?
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> HostView {
        context.coordinator.lastResetToken = firstResponderResetToken
        let view = HostView(frame: .zero)
        let config = self
        let coordinator = context.coordinator
        view.onWindowChanged = { window in
            config.apply(to: window, coordinator: coordinator, clearResponder: config.clearInitialFirstResponder)
            DispatchQueue.main.async {
                config.apply(to: window, coordinator: coordinator, clearResponder: config.clearInitialFirstResponder)
            }
        }
        return view
    }

    func updateNSView(_ nsView: HostView, context: Context) {
        let shouldResetResponder = clearInitialFirstResponder
            && context.coordinator.lastResetToken != firstResponderResetToken
        context.coordinator.lastResetToken = firstResponderResetToken
        if context.coordinator.configuredWindowNumber != nsView.window?.windowNumber {
            apply(to: nsView.window, coordinator: context.coordinator, clearResponder: false)
        }
        if shouldResetResponder {
            DispatchQueue.main.async {
                apply(to: nsView.window, coordinator: context.coordinator, clearResponder: true)
            }
        }
    }

    private func apply(to window: NSWindow?, coordinator: Coordinator, clearResponder: Bool) {
        guard let window else { return }
        coordinator.configuredWindowNumber = window.windowNumber
        if window.titlebarSeparatorStyle != .none {
            window.titlebarSeparatorStyle = .none
        }
        if !window.titlebarAppearsTransparent {
            window.titlebarAppearsTransparent = true
        }
        if window.toolbarStyle != .unified {
            window.toolbarStyle = .unified
        }
        if ensureUnifiedToolbar && window.toolbar == nil {
            let emptyToolbar = NSToolbar(identifier: NSToolbar.Identifier("DealRadarUnifiedEmptyToolbar"))
            window.toolbar = emptyToolbar
        }
        let targetBg = DRColor.paperNSColor
        if window.backgroundColor != targetBg {
            window.backgroundColor = targetBg
        }
        if clearResponder {
            window.makeFirstResponder(nil)
        }
    }
}
#endif

private struct DROutlinedCardModifier: ViewModifier {
    let cornerRadius: CGFloat
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        content
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(
                        contrast == .increased ? Color.primary.opacity(0.40) : DRColor.line,
                        lineWidth: 1
                    )
                    .allowsHitTesting(false)
            }
    }
}

private struct AdaptiveDetailLayout: ViewModifier {
    @State private var isCompact = false

    func body(content: Content) -> some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .environment(\.isCompactDetail, isCompact)
            .onGeometryChange(for: Bool.self, of: { $0.size.width < 360 }) { next in
                if isCompact != next { isCompact = next }
            }
    }
}

/// Keeps related controls on one line when they fit without compressing their labels.
struct DetailActionGroup<Content: View>: View {
    let alignment: HorizontalAlignment
    let content: Content

    init(alignment: HorizontalAlignment = .leading, @ViewBuilder content: () -> Content) {
        self.alignment = alignment
        self.content = content()
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { content }
            VStack(alignment: alignment, spacing: 8) { content }
        }
        .frame(maxWidth: .infinity, alignment: alignment == .trailing ? .trailing : .leading)
    }
}

/// Standard macOS right-aligned `[Cancel] [Primary]` sheet footer bar.
struct SheetFooterBar<Leading: View, Actions: View>: View {
    let leading: Leading
    let actions: Actions

    init(@ViewBuilder leading: () -> Leading = { EmptyView() }, @ViewBuilder actions: () -> Actions) {
        self.leading = leading()
        self.actions = actions()
    }

    var body: some View {
        HStack(spacing: 10) {
            leading
            Spacer(minLength: 8)
            actions
        }
        .padding(.top, 4)
    }
}

/// Optical centered empty state.
public struct WorkspaceEmptyStateView: View {
    let title: String
    let message: String
    let systemImage: String
    let actionTitle: String?
    let action: (() -> Void)?

    public init(
        title: String,
        message: String,
        systemImage: String = "square.stack.3d.up",
        actionTitle: String? = nil,
        action: (() -> Void)? = nil
    ) {
        self.title = title
        self.message = message
        self.systemImage = systemImage
        self.actionTitle = actionTitle
        self.action = action
    }

    public var body: some View {
        VStack(spacing: 10) {
            Image(systemName: systemImage)
                .font(.largeTitle.weight(.light))
                .foregroundStyle(DRColor.dim)
            Text(title)
                .font(DRFont.sheetTitle)
                .foregroundStyle(DRColor.ink)
                .multilineTextAlignment(.center)
            Text(message)
                .font(DRFont.callout)
                .foregroundStyle(DRColor.dim)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 260)
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .buttonStyle(.drNeutral)
                    .padding(.top, 4)
            }
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Editorial record identity header with 40pt rounded-square institution mark.
public struct RecordIdentityHeaderView<Trailing: View>: View {
    let issuer: String
    let subtitle: String
    let leadingOverride: AnyView?
    let onTapIssuer: (() -> Void)?
    let trailing: Trailing
    @State private var isOrgHovered = false

    public init(
        issuer: String,
        subtitle: String,
        onTapIssuer: (() -> Void)? = nil,
        @ViewBuilder trailing: () -> Trailing = { EmptyView() }
    ) {
        self.issuer = issuer
        self.subtitle = subtitle
        self.leadingOverride = nil
        self.onTapIssuer = onTapIssuer
        self.trailing = trailing()
    }

    init<Leading: View>(
        issuer: String,
        subtitle: String,
        onTapIssuer: (() -> Void)? = nil,
        @ViewBuilder leading: () -> Leading,
        @ViewBuilder trailing: () -> Trailing = { EmptyView() }
    ) {
        self.issuer = issuer
        self.subtitle = subtitle
        self.leadingOverride = AnyView(leading())
        self.onTapIssuer = onTapIssuer
        self.trailing = trailing()
    }

    public var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 12) {
                identity
                Spacer(minLength: 8)
                trailing
                    .fixedSize(horizontal: true, vertical: false)
            }
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 12) {
                    identity
                    Spacer(minLength: 0)
                }
                HStack {
                    Spacer(minLength: 0)
                    trailing
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var identity: some View {
        HStack(spacing: 12) {
            if let leadingOverride {
                leadingOverride
            } else {
                IssuerMarkView(issuer: issuer, size: 40, cornerRadius: 10)
            }
            VStack(alignment: .leading, spacing: 2) {
                if let onTapIssuer {
                    Button(action: onTapIssuer) {
                        HStack(spacing: 3) {
                            Text(issuer)
                                .font(DRFont.subheadlineStrong)
                                .foregroundStyle(DRColor.ink)
                                .lineLimit(1)
                            Image(systemName: "chevron.right")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(DRColor.dim)
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(isOrgHovered ? DRColor.hover : .clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .padding(.leading, -6)
                    .onHover { isOrgHovered = $0 }
                } else {
                    Text(issuer)
                        .font(DRFont.subheadlineStrong)
                        .foregroundStyle(DRColor.ink)
                        .lineLimit(1)
                }

                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(DRFont.footnote)
                        .foregroundStyle(DRColor.dim)
                        .lineLimit(2)
                }
            }
        }
    }
}

/// Clean section heading (13pt bold inside detail panes).
public struct EditorialSectionHeading: View {
    let title: String
    let trailing: String?

    public init(_ title: String, trailing: String? = nil) {
        self.title = title
        self.trailing = trailing
    }

    public var body: some View {
        HStack {
            Text(title)
                .font(DRFont.bodyStrong)
                .foregroundStyle(DRColor.ink)
            Spacer()
            if let trailing {
                Text(trailing)
                    .font(DRFont.footnote)
                    .foregroundStyle(DRColor.dim)
                    .monospacedDigit()
            }
        }
        .padding(.top, 4)
        .padding(.bottom, 6)
    }
}

/// Hairline disclosure group respecting Reduce Motion.
public struct EditorialDisclosure<Content: View>: View {
    let title: String
    @Binding var isExpanded: Bool
    let content: Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    public init(_ title: String, isExpanded: Binding<Bool>, @ViewBuilder content: () -> Content) {
        self.title = title
        self._isExpanded = isExpanded
        self.content = content()
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Rectangle()
                .fill(DRColor.line)
                .frame(height: 1)
            Button {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) {
                    isExpanded.toggle()
                }
            } label: {
                HStack {
                    Text(title)
                        .font(DRFont.calloutStrong)
                        .foregroundStyle(DRColor.ink)
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(DRFont.captionStrong)
                        .foregroundStyle(isHovered ? DRColor.ink : DRColor.dim)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                }
                .padding(.vertical, 12)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { isHovered = $0 }

            if isExpanded {
                VStack(alignment: .leading, spacing: 8) {
                    content
                }
                .padding(.bottom, 14)
                .transition(reduceMotion ? .identity : .opacity)
            }
        }
        .clipped()
    }
}

/// Flat key-value row with compact stacking, designed for use inside grouped cards (`r: 14`).
public struct EditorialKVRow: View {
    let label: String
    let value: String
    let showBottomDivider: Bool
    @Environment(\.isCompactDetail) private var isCompact

    public init(_ label: String, value: String, showBottomDivider: Bool = true) {
        self.label = label
        self.value = value
        self.showBottomDivider = showBottomDivider
    }

    public var body: some View {
        VStack(spacing: 0) {
            let layout = isCompact ? AnyLayout(VStackLayout(alignment: .leading, spacing: 3))
                : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 14))
            layout {
                Text(label)
                    .font(DRFont.callout)
                    .foregroundStyle(DRColor.dim)
                    .frame(width: isCompact ? nil : 84, alignment: .leading)
                Text(value)
                    .font(DRFont.callout)
                    .foregroundStyle(DRColor.ink)
                    .monospacedDigit()
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.vertical, 10)
            if showBottomDivider {
                Rectangle()
                    .fill(DRColor.line)
                    .frame(height: 1)
            }
        }
    }
}
