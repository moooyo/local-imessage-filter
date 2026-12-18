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

    /// Soft accent tint fill (`--accs`: rgba(0,100,225,.10) / rgba(77,163,255,.16))
    public static let tint = dynamic(
        light: (0.0, 0.392, 0.882, 0.10),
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

    /// Destructive / error ink (`--er`: #C4261D / #FF6B60)
    public static let danger = dynamic(
        light: (0.769, 0.149, 0.114, 1.0),
        dark: (1.0, 0.420, 0.376, 1.0)
    )

    /// Destructive soft fill (`--ers`: rgba(255,59,48,.12) / rgba(255,107,96,.16))
    public static let dangerTint = dynamic(
        light: (1.0, 0.231, 0.188, 0.12),
        dark: (1.0, 0.420, 0.376, 0.16)
    )

    /// Evidence / search match highlight (`--hl`: rgba(255,204,0,.36) / rgba(255,214,10,.26))
    public static let evidenceHighlight = dynamic(
        light: (1.0, 0.800, 0.0, 0.36),
        dark: (1.0, 0.839, 0.039, 0.24)
    )

    /// Elevated chip fill inside grouped cards (pure white in light mode, subtle translucent light in dark mode)
    public static let chipSurface = dynamic(
        light: (1.0, 1.0, 1.0, 1.0),
        dark: (1.0, 1.0, 1.0, 0.08)
    )

    /// Toolbar numeric badge red (`#D93025`)
    public static let badgeRed = Color(red: 0.851, green: 0.188, blue: 0.145)

    /// Poster viewer canvas backdrop (`#E6E7EC` / `#141417`)
    public static let posterBackdrop = dynamic(
        light: (0.902, 0.906, 0.925, 1.0),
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

/// Native macOS 26 segmented control wrapper for automatic Liquid Glass refraction, dark-mode contrast, and focus rings.
struct DRSegmentedControl<Value: Hashable>: View {
    @Binding var selection: Value
    let options: [Value]
    let title: (Value) -> String
    let fillsWidth: Bool

    init(selection: Binding<Value>, options: [Value], fillsWidth: Bool = false,
         title: @escaping (Value) -> String) {
        _selection = selection
        self.options = options
        self.title = title
        self.fillsWidth = fillsWidth
    }

    var body: some View {
        Picker("", selection: $selection) {
            ForEach(options, id: \.self) { option in
                Text(title(option)).tag(option)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .frame(maxWidth: fillsWidth ? .infinity : nil)
    }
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
            .opacity(isEnabled ? (configuration.isPressed ? 0.84 : 1) : (contrast == .increased ? 0.68 : 0.45))
            .scaleEffect(configuration.isPressed ? 0.985 : 1)
            .onHover { isHovered = $0 }
    }

    private var foreground: Color {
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

/// Compact inline neutral button (`h: 30`, `r: 8`, `neutralFill`) used inside content views (e.g. `调整`, `我的笔记`, `AI 总结`).
struct DRInlineRoundedButtonStyle: ButtonStyle {
    var height: CGFloat = 30
    var cornerRadius: CGFloat = 8
    var horizontalPadding: CGFloat = 12
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var isHovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(DRFont.footnote)
            .foregroundStyle(DRColor.ink)
            .padding(.horizontal, horizontalPadding)
            .frame(minHeight: height)
            .background(isEnabled && isHovered ? DRColor.line : DRColor.hover,
                        in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay {
                if contrast == .increased {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.35), lineWidth: 1)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .opacity(isEnabled ? (configuration.isPressed ? 0.82 : 1) : 0.45)
            .onHover { isHovered = $0 }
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
            .environment(\.isCompactDetail, isCompact)
            .onGeometryChange(for: Bool.self, of: { $0.size.width < 360 }) { isCompact = $0 }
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
            Text(message)
                .font(DRFont.callout)
                .foregroundStyle(DRColor.dim)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 260)
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .buttonStyle(.bordered)
                    .controlSize(.large)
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

/// Circular subtle icon button for compact controls.
public struct CircularIconButton: View {
    let systemImage: String
    let isActive: Bool
    let helpText: String
    let size: CGFloat
    let action: () -> Void
    @State private var isHovered = false
    @Environment(\.colorSchemeContrast) private var contrast

    public init(
        systemImage: String,
        isActive: Bool = false,
        help: String,
        size: CGFloat = 32,
        action: @escaping () -> Void
    ) {
        self.systemImage = systemImage
        self.isActive = isActive
        self.helpText = help
        self.size = size
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(DRFont.footnote.weight(.medium))
                .foregroundStyle(isActive ? DRColor.accent : DRColor.ink)
                .frame(width: size, height: size)
                .background(
                    isActive ? DRColor.tint : (isHovered ? DRColor.line : DRColor.hover),
                    in: Circle()
                )
                .overlay {
                    if contrast == .increased {
                        Circle()
                            .strokeBorder(isActive ? DRColor.accent.opacity(0.5) : Color.primary.opacity(0.35), lineWidth: 1)
                    }
                }
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(helpText)
        .accessibilityLabel(helpText)
        .onHover { isHovered = $0 }
    }
}

/// Circular menu button that preserves its circular chrome without `.menuStyle(.borderlessButton)` clipping it.
struct CircularMenuButton<MenuContent: View>: View {
    let systemImage: String
    let helpText: String
    let size: CGFloat
    let content: MenuContent
    @State private var isHovered = false
    @Environment(\.colorSchemeContrast) private var contrast

    init(
        systemImage: String = "ellipsis",
        help: String,
        size: CGFloat = 32,
        @ViewBuilder content: () -> MenuContent
    ) {
        self.systemImage = systemImage
        self.helpText = help
        self.size = size
        self.content = content()
    }

    var body: some View {
        Menu {
            content
        } label: {
            Image(systemName: systemImage)
                .font(DRFont.footnote.weight(.medium))
                .foregroundStyle(DRColor.ink)
                .frame(width: size, height: size)
                .contentShape(Circle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .frame(width: size, height: size)
        .background(isHovered ? DRColor.line : DRColor.hover, in: Circle())
        .overlay {
            if contrast == .increased {
                Circle()
                    .strokeBorder(Color.primary.opacity(0.35), lineWidth: 1)
                    .allowsHitTesting(false)
            }
        }
        .help(helpText)
        .accessibilityLabel(helpText)
        .onHover { isHovered = $0 }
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
                        .foregroundStyle(DRColor.dim)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                }
                .padding(.vertical, 12)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isExpanded {
                VStack(alignment: .leading, spacing: 8) {
                    content
                }
                .padding(.bottom, 14)
            }
        }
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
