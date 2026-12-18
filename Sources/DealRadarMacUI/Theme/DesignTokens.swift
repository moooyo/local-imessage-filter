import SwiftUI
#if canImport(AppKit)
import AppKit
#endif

/// Semantic adaptive color tokens across Light, Dark, and Increase Contrast modes.
/// Dark mode follows Apple elevation hierarchy: cards (`page`) sit subtly lighter than the base reading canvas (`paper`).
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

    /// Primary reading surface (`--paper`: #FFFFFF / #1A1C22)
    public static let paper = dynamic(
        light: (1.0, 1.0, 1.0, 1.0),
        dark: (0.102, 0.110, 0.133, 1.0)
    )

    /// Elevated tonal card / container surface (`--page`: #F4F5F8 / #242731)
    /// Lighter than `paper` in Dark Mode so cards read as elevated surfaces rather than dark pits.
    public static let page = dynamic(
        light: (0.957, 0.961, 0.973, 1.0),
        dark: (0.141, 0.153, 0.192, 1.0)
    )

    /// Subtle rim stroke for elevated cards (especially visible in Dark Mode and Increase Contrast)
    public static let cardBorder = dynamic(
        light: (0.082, 0.153, 0.267, 0.065),
        dark: (1.0, 1.0, 1.0, 0.10)
    )

    /// Master list column subtle backdrop
    public static let listBackground = dynamic(
        light: (0.985, 0.987, 0.992, 1.0),
        dark: (0.086, 0.094, 0.114, 1.0)
    )

    /// Subtle hover / tonal container fill (`--hover`)
    public static let hover = dynamic(
        light: (0.082, 0.153, 0.267, 0.055),
        dark: (1.0, 1.0, 1.0, 0.085)
    )

    /// Hairline divider (`--line`)
    public static let line = dynamic(
        light: (0.082, 0.153, 0.267, 0.095),
        dark: (1.0, 1.0, 1.0, 0.12)
    )

    /// Primary ink (`--ink`)
    public static let ink = dynamic(
        light: (0.078, 0.114, 0.173, 1.0),
        dark: (0.945, 0.953, 0.969, 1.0)
    )

    /// Secondary ink (`--dim`)
    public static let dim = dynamic(
        light: (0.376, 0.431, 0.514, 1.0),
        dark: (0.643, 0.682, 0.749, 1.0)
    )

    /// Primary interactive accent text (`--accent`: #075FC7 / #7BB9FF)
    public static let accent = dynamic(
        light: (0.027, 0.373, 0.780, 1.0),
        dark: (0.482, 0.725, 1.0, 1.0)
    )

    /// Primary solid pill fill (`--solid`: #086AD9 / #1472E0)
    public static let solid = dynamic(
        light: (0.031, 0.416, 0.851, 1.0),
        dark: (0.078, 0.447, 0.878, 1.0)
    )

    /// Soft accent tint fill (`--tint`: #E5F0FF / #1F3957)
    public static let tint = dynamic(
        light: (0.898, 0.941, 1.0, 1.0),
        dark: (0.122, 0.224, 0.341, 1.0)
    )

    /// Positive ink (`--good`: #076952 / #6CE0BA)
    public static let good = dynamic(
        light: (0.027, 0.412, 0.322, 1.0),
        dark: (0.424, 0.878, 0.729, 1.0)
    )

    /// Positive soft fill (`--mint`: #E0F5EF / #17382F)
    public static let mint = dynamic(
        light: (0.878, 0.961, 0.937, 1.0),
        dark: (0.090, 0.220, 0.184, 1.0)
    )

    /// Warning / pending ink (`--gold`: #8B4E08 / #FFCA7A)
    public static let gold = dynamic(
        light: (0.545, 0.306, 0.031, 1.0),
        dark: (1.0, 0.792, 0.478, 1.0)
    )

    /// Warning / pending soft fill (`--sand`: #FFF1DC / #3E2D16)
    public static let sand = dynamic(
        light: (1.0, 0.945, 0.863, 1.0),
        dark: (0.243, 0.176, 0.086, 1.0)
    )

    /// Material change / prior period ink (`--plum`: #7041A2 / #D2A8FF)
    public static let plum = dynamic(
        light: (0.439, 0.255, 0.635, 1.0),
        dark: (0.824, 0.659, 1.0, 1.0)
    )

    /// Material change / prior period soft fill (`--lav`: #F1E9FF / #302246)
    public static let lav = dynamic(
        light: (0.945, 0.914, 1.0, 1.0),
        dark: (0.188, 0.133, 0.275, 1.0)
    )

    /// Destructive / error ink (`--danger`: #C03336 / #FF8D87)
    public static let danger = dynamic(
        light: (0.753, 0.200, 0.212, 1.0),
        dark: (1.0, 0.553, 0.529, 1.0)
    )

    /// Destructive soft fill
    public static let dangerTint = dynamic(
        light: (0.753, 0.200, 0.212, 0.12),
        dark: (1.0, 0.553, 0.529, 0.17)
    )
}

/// Dynamic Type semantic typography tokens built strictly on native SwiftUI text styles.
public enum DRFont {
    /// Giant numeric hero (e.g. wallet shared balance / mileage total)
    public static let heroMetric: Font = .largeTitle.weight(.bold)
    /// Detail H1 headline (offer benefit, entitlement title)
    public static let detailTitle: Font = .title.weight(.bold)
    /// Medium display metric (e.g. progress headline, stepper count)
    public static let metric: Font = .title2.weight(.bold)
    /// Workspace toolbar / sheet / empty-state title
    public static let sheetTitle: Font = .title3.weight(.semibold)
    /// Primary list row headline (offer benefit, campaign title)
    public static let rowTitle: Font = .headline
    /// Secondary card / section / button headline
    public static let subheadlineStrong: Font = .subheadline.weight(.semibold)
    /// Standard readable body text
    public static let body: Font = .body
    /// Emphasized body text
    public static let bodyStrong: Font = .body.weight(.semibold)
    /// Key-value & control label text
    public static let callout: Font = .callout
    /// Emphasized callout
    public static let calloutStrong: Font = .callout.weight(.semibold)
    /// Metadata, subtitles, section headers
    public static let footnote: Font = .footnote
    /// Emphasized footnote (section titles, compact action labels)
    public static let footnoteStrong: Font = .footnote.weight(.semibold)
    /// Compact secondary badges & timestamps
    public static let caption: Font = .caption
    /// Emphasized caption (semantic tags, filter pills)
    public static let captionStrong: Font = .caption.weight(.semibold)
    /// Micro calendar / badge captions
    public static let micro: Font = .caption2.weight(.medium)
    /// Monospaced code / voucher credential
    public static let code: Font = .system(.title3, design: .monospaced, weight: .semibold)
    /// Monospaced excerpt / URL
    public static let monoFootnote: Font = .system(.footnote, design: .monospaced)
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

// MARK: - Unified macOS 26 Native Button Styles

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
            .font(compact ? DRFont.captionStrong : DRFont.calloutStrong)
            .foregroundStyle(foreground)
            .padding(.horizontal, compact ? 11 : (isCompactDetail ? 12 : 16))
            .frame(minHeight: compact ? 26 : 34)
            .background(background(isHighlighted: isEnabled && isHovered), in: Capsule())
            .overlay {
                Capsule()
                    .strokeBorder(borderColor, lineWidth: contrast == .increased ? 1 : 0.5)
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
            return isHighlighted ? DRColor.accent.opacity(0.20) : DRColor.tint
        case .neutral:
            return isHighlighted ? DRColor.hover : DRColor.page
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

    /// Applies an elevated card fill with subtle dark-mode rim stroke and Increase Contrast border.
    func drElevatedCard(cornerRadius: CGFloat = 12) -> some View {
        modifier(DRElevatedCardModifier(cornerRadius: cornerRadius))
    }
}

private struct DRElevatedCardModifier: ViewModifier {
    let cornerRadius: CGFloat
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        content
            .background(DRColor.page, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(
                        contrast == .increased ? Color.primary.opacity(0.35) : DRColor.cardBorder,
                        lineWidth: contrast == .increased ? 1 : 0.75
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
            .onGeometryChange(for: Bool.self, of: { $0.size.width < 350 }) { isCompact = $0 }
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

/// Floating Liquid Glass bottom action dock (D2A) with soft scroll-edge integration and zero hard 1px divider.
public struct ActionDockBar<Content: View>: View {
    let content: Content
    @Environment(\.isCompactDetail) private var isCompact
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    public init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    public var body: some View {
        HStack {
            if !isCompact {
                Spacer(minLength: 0)
            }
            ViewThatFits(in: .horizontal) {
                dockShell(shape: Capsule()) {
                    HStack(spacing: 8) { content }
                }
                dockShell(shape: RoundedRectangle(cornerRadius: 20, style: .continuous)) {
                    VStack(alignment: .center, spacing: 8) { content }
                }
            }
            if isCompact {
                Spacer(minLength: 0)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, isCompact ? 16 : 24)
        .padding(.top, 8)
        .padding(.bottom, 12)
        .background {
            if reduceTransparency {
                DRColor.paper
                    .overlay(alignment: .top) {
                        Rectangle().fill(DRColor.line).frame(height: 1)
                    }
                    .allowsHitTesting(false)
            }
        }
    }

    @ViewBuilder
    private func dockShell<S: InsettableShape, Inner: View>(shape: S, @ViewBuilder inner: () -> Inner) -> some View {
        let padded = inner().padding(6)
        if reduceTransparency {
            padded
                .background(DRColor.paper, in: shape)
                .overlay(shape.strokeBorder(DRColor.line, lineWidth: 1).allowsHitTesting(false))
                .shadow(color: .black.opacity(0.10), radius: 10, y: 4)
        } else {
            padded
                .background {
                    Color.clear
                        .glassEffect(.regular, in: shape)
                        .allowsHitTesting(false)
                }
        }
    }
}

/// Standard macOS right-aligned `[Cancel] [Primary]` sheet footer bar (D4A).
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

/// Editorial record identity header. Uses `ViewThatFits` so compact icon buttons stay inline without orphan rows (F3).
public struct RecordIdentityHeaderView<Trailing: View>: View {
    let issuer: String
    let subtitle: String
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
            IssuerMarkView(issuer: issuer, size: 40)
            VStack(alignment: .leading, spacing: 2) {
                if let onTapIssuer {
                    Button(action: onTapIssuer) {
                        HStack(spacing: 4) {
                            Text(issuer)
                                .font(DRFont.subheadlineStrong)
                                .foregroundStyle(DRColor.ink)
                                .lineLimit(1)
                            Image(systemName: "chevron.right")
                                .font(DRFont.captionStrong)
                                .foregroundStyle(DRColor.dim)
                        }
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(isOrgHovered ? DRColor.hover : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .padding(.leading, -7)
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

/// Circular subtle header icon button matching native macOS 26 circular chrome.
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
                .font(DRFont.callout.weight(.medium))
                .foregroundStyle(isActive ? DRColor.accent : DRColor.ink)
                .frame(width: size, height: size)
                .background(
                    isActive ? DRColor.tint : (isHovered ? DRColor.line : DRColor.hover),
                    in: Circle()
                )
                .overlay {
                    Circle()
                        .strokeBorder(
                            isActive ? DRColor.accent.opacity(0.28) : (contrast == .increased ? Color.primary.opacity(0.3) : DRColor.cardBorder),
                            lineWidth: contrast == .increased ? 1 : 0.5
                        )
                }
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(helpText)
        .accessibilityLabel(helpText)
        .onHover { isHovered = $0 }
    }
}

/// Circular menu button that preserves its circular chrome without `.menuStyle(.borderlessButton)` clipping it (F3).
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
                .font(DRFont.callout.weight(.medium))
                .foregroundStyle(DRColor.ink)
                .frame(width: size, height: size)
                .contentShape(Circle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .frame(width: size, height: size)
        .background(isHovered ? DRColor.line : DRColor.hover, in: Circle())
        .overlay {
            Circle()
                .strokeBorder(
                    contrast == .increased ? Color.primary.opacity(0.3) : DRColor.cardBorder,
                    lineWidth: contrast == .increased ? 1 : 0.5
                )
                .allowsHitTesting(false)
        }
        .help(helpText)
        .accessibilityLabel(helpText)
        .onHover { isHovered = $0 }
    }
}

/// Clean section heading.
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
                .font(DRFont.footnoteStrong)
                .foregroundStyle(DRColor.dim)
            Spacer()
            if let trailing {
                Text(trailing)
                    .font(DRFont.caption)
                    .foregroundStyle(DRColor.dim)
                    .monospacedDigit()
            }
        }
        .padding(.top, 10)
        .padding(.bottom, 4)
    }
}

/// Hairline disclosure group respecting Reduce Motion (D6A).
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

/// Flat key-value row with compact stacking.
public struct EditorialKVRow: View {
    let label: String
    let value: String
    @Environment(\.isCompactDetail) private var isCompact

    public init(_ label: String, value: String) {
        self.label = label
        self.value = value
    }

    public var body: some View {
        VStack(spacing: 0) {
            let layout = isCompact ? AnyLayout(VStackLayout(alignment: .leading, spacing: 3))
                : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 14))
            layout {
                Text(label)
                    .font(DRFont.callout)
                    .foregroundStyle(DRColor.dim)
                    .frame(width: isCompact ? nil : 96, alignment: .leading)
                Text(value)
                    .font(DRFont.callout)
                    .foregroundStyle(DRColor.ink)
                    .monospacedDigit()
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.vertical, 9)
            Rectangle()
                .fill(DRColor.line)
                .frame(height: 1)
        }
    }
}
