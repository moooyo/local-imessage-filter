import SwiftUI
#if canImport(AppKit)
import AppKit
#endif

/// Floating translucent capsule toast matching `.toast.glass` in `docs/design/design.css`.
public struct TargetedUndoToastView: View {
    let toast: WorkspaceToast
    let onUndo: (TargetedUndoToken) -> Void
    let onSecondaryAction: ((WorkspaceToastSecondaryAction) -> Void)?
    let onDismiss: () -> Void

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
            HStack(spacing: 10) {
                message.lineLimit(1)
                actions
            }
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(.regularMaterial, in: Capsule())
            .overlay { Capsule().strokeBorder(DRColor.line, lineWidth: 1) }

            VStack(alignment: .leading, spacing: 6) {
                message
                if toast.openURL != nil || toast.secondaryAction != nil || toast.undoToken != nil {
                    HStack(spacing: 10) { actions }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 22))
            .overlay { RoundedRectangle(cornerRadius: 22).strokeBorder(DRColor.line, lineWidth: 1) }
        }
        .shadow(color: .black.opacity(0.14), radius: 14, y: 6)
        .padding(.horizontal, 10)
    }

    private var message: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 15))
                .foregroundStyle(DRColor.good)
                .accessibilityHidden(true)

            Text(toast.message)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(DRColor.ink)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private var actions: some View {
        if let url = toast.openURL {
            actionButton(toast.openURLLabel) {
                #if canImport(AppKit)
                NSWorkspace.shared.open(url)
                #endif
                onDismiss()
            }
        }
        if let secondary = toast.secondaryAction, let onSecondaryAction {
            actionButton(secondary.label) {
                onSecondaryAction(secondary)
                onDismiss()
            }
        }
        if let token = toast.undoToken {
            actionButton("撤销") { onUndo(token) }
        }
    }

    private func actionButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(DRColor.accent)
            .buttonStyle(.plain)
            .fixedSize()
    }
}
