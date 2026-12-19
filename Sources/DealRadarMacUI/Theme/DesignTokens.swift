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

    /// Opaque modal sheet surface (`--sheet`: #F7F7F9 / #26262A)
    public static let sheetBackground = dynamic(
        light: (0.969, 0.969, 0.976, 1.0),
        dark: (0.149, 0.149, 0.165, 1.0)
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

    /// Elevated reading card inside popovers, menu bar panel, and sheets (pure white in light, lifted #2A2A2E in dark so it never sinks darker than the glass/sheet container)
    public static let popoverCard = dynamic(
        light: (1.0, 1.0, 1.0, 1.0),
        dark: (0.165, 0.165, 0.180, 1.0)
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

    /// Applies the opaque sheet surface background (`#F7F7F9` / `#26262A`) to both content and system sheet container.
    func drOpaqueSheetSurface() -> some View {
        background(DRColor.sheetBackground)
            .presentationBackground(DRColor.sheetBackground)
    }
}

private struct DRElevatedCardModifier: ViewModifier {
    let cornerRadius: CGFloat
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        content
            .background(DRColor.page, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay {
                if contrast == .increased {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.35), lineWidth: 1)
                        .allowsHitTesting(false)
                } else if colorScheme == .dark {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.06), lineWidth: 0.5)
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
        var currentX: CGFloat = 0
        var currentY: CGFloat = 0
        var rowHeight: CGFloat = 0
        var totalWidth: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if currentX > 0 && currentX + size.width > maxWidth {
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
        var currentX = bounds.minX
        var currentY = bounds.minY
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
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
            } else {
                ZStack {
                    if colorScheme == .dark {
                        shape.fill(Color(red: 0.145, green: 0.145, blue: 0.165, opacity: 0.72))
                        Color.clear
                            .glassEffect(.regular, in: shape)
                            .opacity(0.38)
                    } else {
                        Color.clear
                            .glassEffect(.regular, in: shape)
                            .opacity(0.24)
                        shape.fill(Color(red: 0.952, green: 0.960, blue: 0.978, opacity: 0.88))
                    }
                }
            }
        }
        .clipShape(shape)
        .overlay {
            ZStack {
                shape
                    .strokeBorder(
                        colorScheme == .dark ? Color.white.opacity(0.10) : Color.black.opacity(0.09),
                        lineWidth: 0.5
                    )
                shape
                    .inset(by: 0.5)
                    .strokeBorder(
                        LinearGradient(
                            colors: [
                                Color.white.opacity(colorScheme == .dark ? 0.16 : 0.90),
                                Color.clear
                            ],
                            startPoint: .top,
                            endPoint: UnitPoint(x: 0.5, y: 0.10)
                        ),
                        lineWidth: 1
                    )
            }
            .allowsHitTesting(false)
        }
        .shadow(
            color: Color.black.opacity(colorScheme == .dark ? 0.24 : 0.075),
            radius: 7,
            y: 2
        )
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
    @State private var isHovered = false
    @Environment(\.colorSchemeContrast) private var contrast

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
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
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
            .frame(height: 32)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                isSelected ? DRColor.hover : (isHovered ? DRColor.hover.opacity(0.6) : .clear),
                in: shape
            )
            .overlay {
                if isSelected && contrast == .increased {
                    shape
                        .strokeBorder(DRColor.ink.opacity(0.35), lineWidth: 1)
                        .allowsHitTesting(false)
                }
            }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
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
/// Configures the hosting NSWindow so toolbar capsules and floating Liquid Glass sidebars sit seamlessly
/// over the opaque reading canvas with unified traffic-light geometry and zero titlebar seam.
struct WindowTitlebarChromeConfigurator: NSViewRepresentable {
    var ensureUnifiedToolbar: Bool = false
    var hideLeadingSplitDivider: Bool = false
    var tuneWorkspaceToolbar: Bool = false
    var clearInitialFirstResponder: Bool = false
    var firstResponderResetToken: Int = 0

    final class HostView: NSView {
        var onWindowChanged: ((NSWindow?) -> Void)?
        var onLayout: ((NSWindow?) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            onWindowChanged?(window)
        }

        override func layout() {
            super.layout()
            onLayout?(window)
        }
    }

    @MainActor
    final class Coordinator {
        var lastResetToken: Int?
        private weak var observedWindow: NSWindow?
        private weak var observedToolbar: NSToolbar?
        private var toolbarKVO: NSKeyValueObservation?
        private nonisolated(unsafe) var toolbarAddObserver: NSObjectProtocol?
        private nonisolated(unsafe) var windowUpdateObserver: NSObjectProtocol?
        private var pendingTune = false

        deinit {
            if let toolbarAddObserver {
                NotificationCenter.default.removeObserver(toolbarAddObserver)
            }
            if let windowUpdateObserver {
                NotificationCenter.default.removeObserver(windowUpdateObserver)
            }
        }

        func attachWindowObserver(to window: NSWindow) {
            if observedWindow !== window {
                if let windowUpdateObserver {
                    NotificationCenter.default.removeObserver(windowUpdateObserver)
                }
                observedWindow = window
                toolbarKVO = window.observe(\.toolbar, options: [.initial, .new]) { [weak self, weak window] _, _ in
                    Task { @MainActor in
                        guard let self, let toolbar = window?.toolbar else { return }
                        self.attachToolbarObserver(to: toolbar)
                    }
                }
                windowUpdateObserver = NotificationCenter.default.addObserver(
                    forName: NSWindow.didUpdateNotification,
                    object: window,
                    queue: .main
                ) { [weak self, weak window] _ in
                    MainActor.assumeIsolated {
                        guard let self, let toolbar = window?.toolbar else { return }
                        self.attachToolbarObserver(to: toolbar)
                    }
                }
            }
            if let toolbar = window.toolbar {
                attachToolbarObserver(to: toolbar)
            }
        }

        private func attachToolbarObserver(to toolbar: NSToolbar) {
            if observedToolbar !== toolbar {
                if let toolbarAddObserver {
                    NotificationCenter.default.removeObserver(toolbarAddObserver)
                }
                observedToolbar = toolbar
                toolbarAddObserver = NotificationCenter.default.addObserver(
                    forName: NSToolbar.willAddItemNotification,
                    object: toolbar,
                    queue: .main
                ) { [weak self, weak toolbar] _ in
                    MainActor.assumeIsolated {
                        guard let self, let toolbar else { return }
                        self.scheduleTune(toolbar)
                    }
                }
            }
            scheduleTune(toolbar)
        }

        private func scheduleTune(_ toolbar: NSToolbar) {
            guard !pendingTune else { return }
            pendingTune = true
            DispatchQueue.main.async { [weak self, weak toolbar] in
                guard let self else { return }
                self.pendingTune = false
                if let toolbar {
                    Self.tuneToolbar(toolbar)
                }
            }
        }

        static func tuneToolbar(_ toolbar: NSToolbar) {
            let items = toolbar.items
            for item in items {
                if let searchItem = item as? NSSearchToolbarItem {
                    if searchItem.preferredWidthForSearchField != 240 {
                        searchItem.preferredWidthForSearchField = 240
                    }
                    let sf = searchItem.searchField
                    let constraintID = "DealRadarSearchMaxWidth"
                    if !sf.constraints.contains(where: { $0.identifier == constraintID }) {
                        let maxWidth = sf.widthAnchor.constraint(lessThanOrEqualToConstant: 240)
                        maxWidth.priority = .init(999)
                        maxWidth.identifier = constraintID
                        maxWidth.isActive = true
                    }
                }
            }
            if let searchIndex = items.firstIndex(where: { $0 is NSSearchToolbarItem }),
               searchIndex > 0,
               items[searchIndex - 1].itemIdentifier == .flexibleSpace {
                let lastSeparator = items[..<searchIndex].lastIndex(where: {
                    $0.itemIdentifier == .sidebarTrackingSeparator
                        || $0.itemIdentifier.rawValue.contains("TrackingSeparator")
                        || $0.itemIdentifier.rawValue.contains("splitViewSeparator")
                }) ?? -1
                let hasEarlierDetailSpacer = items[(lastSeparator + 1)..<(searchIndex - 1)].contains {
                    $0.itemIdentifier == .flexibleSpace
                }
                if hasEarlierDetailSpacer {
                    toolbar.removeItem(at: searchIndex - 1)
                }
            }
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> HostView {
        context.coordinator.lastResetToken = firstResponderResetToken
        let view = HostView(frame: .zero)
        let coordinator = context.coordinator
        let config = self
        view.onWindowChanged = { window in
            config.apply(to: window, coordinator: coordinator, clearResponder: config.clearInitialFirstResponder)
            DispatchQueue.main.async {
                config.apply(to: window, coordinator: coordinator, clearResponder: config.clearInitialFirstResponder)
            }
        }
        view.onLayout = { window in
            config.apply(to: window, coordinator: coordinator, clearResponder: false)
        }
        return view
    }

    func updateNSView(_ nsView: HostView, context: Context) {
        let shouldResetResponder = clearInitialFirstResponder
            && context.coordinator.lastResetToken != firstResponderResetToken
        context.coordinator.lastResetToken = firstResponderResetToken
        let coordinator = context.coordinator
        apply(to: nsView.window, coordinator: coordinator, clearResponder: false)
        if hideLeadingSplitDivider || tuneWorkspaceToolbar || shouldResetResponder {
            DispatchQueue.main.async {
                apply(to: nsView.window, coordinator: coordinator, clearResponder: shouldResetResponder)
            }
        }
    }

    private func apply(to window: NSWindow?, coordinator: Coordinator, clearResponder: Bool) {
        guard let window else { return }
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
        window.backgroundColor = DRColor.paperNSColor
        if clearResponder {
            window.makeFirstResponder(nil)
        }
        if tuneWorkspaceToolbar {
            coordinator.attachWindowObserver(to: window)
        }
        if hideLeadingSplitDivider, let root = window.contentView {
            hideSidebarDivider(in: root)
        }
    }

    private func hideSidebarDivider(in view: NSView) {
        if let splitView = view as? NSSplitView, splitView.isVertical, splitView.arrangedSubviews.count >= 2 {
            let sidebarRightEdge = splitView.arrangedSubviews[0].frame.maxX
            let arranged = Set(splitView.arrangedSubviews.map(ObjectIdentifier.init))
            for subview in splitView.subviews where !arranged.contains(ObjectIdentifier(subview)) {
                if subview.frame.width <= 3 && abs(subview.frame.midX - sidebarRightEdge) <= 4 {
                    subview.alphaValue = 0
                }
            }
            if let sublayers = splitView.layer?.sublayers {
                for layer in sublayers where layer.frame.width <= 3 && abs(layer.frame.midX - sidebarRightEdge) <= 4 {
                    layer.opacity = 0
                }
            }
        }
        for child in view.subviews {
            hideSidebarDivider(in: child)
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
