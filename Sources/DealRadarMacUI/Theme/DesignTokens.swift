import SwiftUI
#if canImport(AppKit)
import AppKit
#endif

/// Semantic adaptive color tokens matching `docs/design/design.css` across Light, Dark, and Increase Contrast modes.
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

    /// Primary reading surface (`--paper`: #FFFFFF / #202126)
    public static let paper = dynamic(
        light: (1.0, 1.0, 1.0, 1.0),
        dark: (0.125, 0.129, 0.149, 1.0)
    )

    /// Recessed tonal surface (`--page`: #F4F5F8 / #15161B)
    public static let page = dynamic(
        light: (0.957, 0.961, 0.973, 1.0),
        dark: (0.082, 0.086, 0.106, 1.0)
    )

    /// Master list column subtle backdrop (32% `--page` blended into `--paper`)
    public static let listBackground = dynamic(
        light: (0.985, 0.987, 0.992, 1.0),
        dark: (0.111, 0.115, 0.135, 1.0)
    )

    /// Subtle hover / tonal container fill (`--hover`)
    public static let hover = dynamic(
        light: (0.082, 0.153, 0.267, 0.055),
        dark: (1.0, 1.0, 1.0, 0.075)
    )

    /// Hairline divider (`--line`)
    public static let line = dynamic(
        light: (0.082, 0.153, 0.267, 0.095),
        dark: (1.0, 1.0, 1.0, 0.11)
    )

    /// Primary ink (`--ink`)
    public static let ink = dynamic(
        light: (0.078, 0.114, 0.173, 1.0),
        dark: (0.941, 0.949, 0.965, 1.0)
    )

    /// Secondary ink (`--dim`)
    public static let dim = dynamic(
        light: (0.376, 0.431, 0.514, 1.0),
        dark: (0.620, 0.659, 0.725, 1.0)
    )

    /// Primary interactive accent text (`--accent`: #075FC7 / #80BDFF)
    public static let accent = dynamic(
        light: (0.027, 0.373, 0.780, 1.0),
        dark: (0.502, 0.741, 1.0, 1.0)
    )

    /// Primary solid pill fill (`--solid`: #086AD9 / #095EBA)
    public static let solid = dynamic(
        light: (0.031, 0.416, 0.851, 1.0),
        dark: (0.035, 0.369, 0.729, 1.0)
    )

    /// Soft accent tint fill (`--tint`: #E5F0FF / #233D5A)
    public static let tint = dynamic(
        light: (0.898, 0.941, 1.0, 1.0),
        dark: (0.137, 0.239, 0.353, 1.0)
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

    /// Warning / pending ink (`--gold`: #91520A / #FFC773)
    public static let gold = dynamic(
        light: (0.569, 0.322, 0.039, 1.0),
        dark: (1.0, 0.780, 0.451, 1.0)
    )

    /// Warning / pending soft fill (`--sand`: #FFF0DB / #3E2D15)
    public static let sand = dynamic(
        light: (1.0, 0.941, 0.859, 1.0),
        dark: (0.243, 0.176, 0.082, 1.0)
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
        dark: (1.0, 0.553, 0.529, 0.16)
    )
}

/// The neutral pill segments used by the workspace and settings prototype.
struct DRSegmentedControl<Value: Hashable>: View {
    @Binding var selection: Value
    let options: [Value]
    let title: (Value) -> String
    let fillsWidth: Bool
    @Environment(\.colorScheme) private var colorScheme

    init(selection: Binding<Value>, options: [Value], fillsWidth: Bool = false,
         title: @escaping (Value) -> String) {
        _selection = selection
        self.options = options
        self.title = title
        self.fillsWidth = fillsWidth
    }

    var body: some View {
        HStack(spacing: 1) {
            ForEach(options, id: \.self) { option in
                let selected = selection == option
                Button {
                    selection = option
                } label: {
                    Text(title(option))
                        .font(.system(size: 13, weight: selected ? .semibold : .regular))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .foregroundStyle(selected ? DRColor.ink : DRColor.dim)
                        .padding(.horizontal, 12)
                        .frame(maxWidth: fillsWidth ? .infinity : nil, minHeight: 28)
                        .background(alignment: .center) {
                            if selected {
                                Capsule().fill(DRColor.paper)
                                    .overlay { Capsule().fill(.white.opacity(colorScheme == .dark ? 0.095 : 0)) }
                                    .overlay { Capsule().strokeBorder(DRColor.line, lineWidth: 0.5) }
                                    .shadow(color: .black.opacity(colorScheme == .dark ? 0.23 : 0.10), radius: 2, y: 1)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(3)
        .background(DRColor.hover, in: Capsule())
    }
}

// MARK: - Capsule Pill Button Styles (Matching `.primary` / `.secondary` / `.neutral` in design.css)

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
    @State private var isHovered = false

    public init(_ variant: Variant, compact: Bool = false) {
        self.variant = variant
        self.compact = compact
    }

    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: compact ? 12 : 13.5, weight: .semibold))
            .foregroundStyle(foreground)
            .padding(.horizontal, compact ? 11 : 17)
            .frame(minHeight: compact ? 26 : 36)
            .background(background(isHighlighted: isEnabled && isHovered), in: Capsule())
            .opacity(isEnabled ? (configuration.isPressed ? 0.88 : 1) : (contrast == .increased ? 0.72 : 0.46))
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

    private func background(isHighlighted: Bool) -> Color {
        switch variant {
        case .primary:
            return DRColor.solid.opacity(isHighlighted ? 0.92 : 1)
        case .secondary:
            return isHighlighted ? DRColor.accent.opacity(0.18) : DRColor.tint
        case .neutral:
            return isHighlighted ? DRColor.hover : DRColor.page
        case .destructive:
            return isHighlighted ? DRColor.danger.opacity(0.20) : DRColor.dangerTint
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

/// Fixed non-occluding bottom action dock matching `.actiondock` in `design.css`.
public struct ActionDockBar<Content: View>: View {
    let content: Content
    @Environment(\.isCompactDetail) private var isCompact

    public init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    public var body: some View {
        VStack(spacing: 0) {
            Rectangle()
                .fill(DRColor.line)
                .frame(height: 1)
            DetailActionGroup(alignment: .trailing) { content }
                .padding(.horizontal, isCompact ? 16 : 24)
                .padding(.vertical, 12)
                .background(DRColor.paper)
        }
    }
}

/// Optical centered empty state matching `.blank` in `views.js` / `design.css`.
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
                .font(.system(size: 28, weight: .light))
                .foregroundStyle(DRColor.dim)
            Text(title)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(DRColor.ink)
            Text(message)
                .font(.system(size: 13))
                .foregroundStyle(DRColor.dim)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 260)
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .buttonStyle(.drSecondary)
                    .padding(.top, 4)
            }
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Editorial record identity header matching `recHeader()` in `views.js`.
public struct RecordIdentityHeaderView<Trailing: View>: View {
    let issuer: String
    let subtitle: String
    let onTapIssuer: (() -> Void)?
    let trailing: Trailing
    @Environment(\.isCompactDetail) private var isCompact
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
        let layout = isCompact ? AnyLayout(VStackLayout(alignment: .trailing, spacing: 8))
            : AnyLayout(HStackLayout(spacing: 12))
        layout {
            identity
            if !isCompact { Spacer(minLength: 8) }
            trailing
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
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(DRColor.ink)
                            Image(systemName: "chevron.right")
                                .font(.system(size: 11, weight: .semibold))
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
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(DRColor.ink)
                }

                Text(subtitle)
                    .font(.system(size: 12.5))
                    .foregroundStyle(DRColor.dim)
                    .lineLimit(2)
            }
            if isCompact { Spacer(minLength: 0) }
        }
    }
}

/// Circular subtle toolbar/header icon button matching `.identity .icon` in `design.css`.
public struct CircularIconButton: View {
    let systemImage: String
    let isActive: Bool
    let helpText: String
    let action: () -> Void
    @State private var isHovered = false

    public init(
        systemImage: String,
        isActive: Bool = false,
        help: String,
        action: @escaping () -> Void
    ) {
        self.systemImage = systemImage
        self.isActive = isActive
        self.helpText = help
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(isActive ? DRColor.accent : DRColor.ink)
                .frame(width: 34, height: 34)
                .background(
                    isActive ? DRColor.tint : (isHovered ? DRColor.line : DRColor.hover),
                    in: Circle()
                )
        }
        .buttonStyle(.plain)
        .help(helpText)
        .accessibilityLabel(helpText)
        .onHover { isHovered = $0 }
    }
}

/// Clean section heading matching `heading()` in `views.js`.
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
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(DRColor.dim)
            Spacer()
            if let trailing {
                Text(trailing)
                    .font(.system(size: 12))
                    .foregroundStyle(DRColor.dim)
                    .monospacedDigit()
            }
        }
        .padding(.top, 10)
        .padding(.bottom, 4)
    }
}

/// Hairline disclosure group matching `<details>` in `views.js` / `design.css`.
public struct EditorialDisclosure<Content: View>: View {
    let title: String
    @Binding var isExpanded: Bool
    let content: Content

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
                withAnimation(.easeInOut(duration: 0.16)) {
                    isExpanded.toggle()
                }
            } label: {
                HStack {
                    Text(title)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(DRColor.ink)
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.system(size: 12, weight: .semibold))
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

/// Flat key-value row matching `.kv` in `views.js` / `design.css`.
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
                    .font(.system(size: 13))
                    .foregroundStyle(DRColor.dim)
                    .frame(width: isCompact ? nil : 96, alignment: .leading)
                Text(value)
                    .font(.system(size: 13.5))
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
