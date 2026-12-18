import SwiftUI

/// Subtle interaction feedback for the two buttons in the workspace toolbar group.
struct WorkspaceToolbarButtonStyle: ButtonStyle {
    let isOpen: Bool
    @State private var isHovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let fill: Color = if !isEnabled {
            .clear
        } else if configuration.isPressed {
            DRColor.ink.opacity(0.18)
        } else if isOpen {
            DRColor.accent.opacity(0.16)
        } else if isHovered {
            DRColor.ink.opacity(0.09)
        } else {
            .clear
        }
        configuration.label
            .frame(width: 37, height: 36)
            .background {
                fill.animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: fill)
            }
            .contentShape(Rectangle())
            .onHover { isHovered = $0 }
    }
}
