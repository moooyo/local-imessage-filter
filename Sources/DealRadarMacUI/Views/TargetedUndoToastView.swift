import SwiftUI
#if canImport(AppKit)
import AppKit
#endif

/// Floating Liquid Glass capsule toast (F1, D6A).
public struct TargetedUndoToastView: View {
    let toast: WorkspaceToast
    let onUndo: (TargetedUndoToken) -> Void
    let onSecondaryAction: ((WorkspaceToastSecondaryAction) -> Void)?
    let onDismiss: () -> Void

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    public init(
        toast: WorkspaceToast,
        onUndo: @escaping (TargetedUndoToken) -> Void,
        onSecondaryAction: ((WorkspaceToastSecondaryAction) -> Void)? = nil,
        onDismiss: @escaping () -> Void
    ) {
        self.toast = toast
        self.onUndo = onUndo
        self.onSecondaryAction = onSecondaryAction
        self.onDismiss = onDismiss
    }

    public var body: some View {
        ViewThatFits(in: .horizontal) {
            toastRow
                .fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, 16)
                .padding(.vertical, 9)
                .modifier(ToastGlassSurface(shape: Capsule(), reduceTransparency: reduceTransparency, contrast: contrast))

            VStack(alignment: .leading, spacing: 8) {
                message
                if hasActions {
                    HStack(spacing: 8) { actions }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .modifier(ToastGlassSurface(
                shape: RoundedRectangle(cornerRadius: 20, style: .continuous),
                reduceTransparency: reduceTransparency,
                contrast: contrast
            ))
        }
        .padding(.horizontal, 12)
    }

    private var hasActions: Bool {
        toast.openURL != nil || toast.secondaryAction != nil || toast.undoToken != nil
    }

    private var toastRow: some View {
        HStack(spacing: 12) {
            message.lineLimit(1)
            if hasActions {
                HStack(spacing: 6) { actions }
            }
        }
    }

    private var message: some View {
        HStack(alignment: .center, spacing: 8) {
            Image(systemName: "checkmark.circle.fill")
                .font(DRFont.body)
                .foregroundStyle(DRColor.good)
                .accessibilityHidden(true)

            Text(toast.message)
                .font(DRFont.callout.weight(.medium))
                .foregroundStyle(DRColor.ink)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private var actions: some View {
        if let url = toast.openURL {
            actionButton(toast.openURLLabel, isPrimary: false) {
                #if canImport(AppKit)
                NSWorkspace.shared.open(url)
                #endif
                onDismiss()
            }
        }
        if let secondary = toast.secondaryAction, let onSecondaryAction {
            actionButton(secondary.label, isPrimary: false) {
                onSecondaryAction(secondary)
                onDismiss()
            }
        }
        if let token = toast.undoToken {
            actionButton("撤销", isPrimary: true) { onUndo(token) }
        }
    }

    private func actionButton(_ title: String, isPrimary: Bool, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .font(DRFont.captionStrong)
            .foregroundStyle(isPrimary ? DRColor.accent : DRColor.ink)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(isPrimary ? DRColor.tint : DRColor.hover, in: Capsule())
            .buttonStyle(.plain)
            .fixedSize()
    }
}

private struct ToastGlassSurface<S: InsettableShape>: ViewModifier {
    let shape: S
    let reduceTransparency: Bool
    let contrast: ColorSchemeContrast

    func body(content: Content) -> some View {
        if reduceTransparency {
            content
                .background(DRColor.paper, in: shape)
                .overlay {
                    shape.strokeBorder(
                        contrast == .increased ? Color.primary.opacity(0.45) : DRColor.line,
                        lineWidth: 1
                    )
                }
                .shadow(color: .black.opacity(0.14), radius: 12, y: 4)
        } else {
            content
                .background {
                    Color.clear
                        .glassEffect(.regular, in: shape)
                        .allowsHitTesting(false)
                }
                .overlay {
                    if contrast == .increased {
                        shape.strokeBorder(Color.primary.opacity(0.4), lineWidth: 1)
                            .allowsHitTesting(false)
                    }
                }
        }
    }
}
