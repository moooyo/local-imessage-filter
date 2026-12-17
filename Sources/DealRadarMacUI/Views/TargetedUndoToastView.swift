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
        HStack(spacing: 10) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 15))
                .foregroundStyle(DRColor.good)
                .accessibilityHidden(true)

            Text(toast.message)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(DRColor.ink)
                .lineLimit(1)

            if let url = toast.openURL {
                Button(toast.openURLLabel) {
                    #if canImport(AppKit)
                    NSWorkspace.shared.open(url)
                    #endif
                    onDismiss()
                }
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(DRColor.accent)
                .buttonStyle(.plain)
            }

            if let secondary = toast.secondaryAction {
                Button(secondary.label) {
                    onSecondaryAction?(secondary)
                    onDismiss()
                }
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(DRColor.accent)
                .buttonStyle(.plain)
            }

            if let token = toast.undoToken {
                Button("撤销") {
                    onUndo(token)
                }
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(DRColor.accent)
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.regularMaterial, in: Capsule())
        .overlay(
            Capsule()
                .strokeBorder(DRColor.line, lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.14), radius: 14, y: 6)
        .fixedSize(horizontal: true, vertical: true)
    }
}
