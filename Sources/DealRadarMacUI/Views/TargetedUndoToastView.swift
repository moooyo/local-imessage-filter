import SwiftUI
#if canImport(AppKit)
import AppKit
#endif

/// Compact transient toast bar supporting targeted field/entry-scoped undo and optional link actions.
public struct TargetedUndoToastView: View {
    let toast: WorkspaceToast
    let onUndo: (TargetedUndoToken) -> Void
    let onDismiss: () -> Void

    public init(
        toast: WorkspaceToast,
        onUndo: @escaping (TargetedUndoToken) -> Void,
        onDismiss: @escaping () -> Void
    ) {
        self.toast = toast
        self.onUndo = onUndo
        self.onDismiss = onDismiss
    }

    public var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
                .accessibilityHidden(true)

            Text(toast.message)
                .font(.subheadline)
                .lineLimit(2)

            Spacer(minLength: 4)

            if let url = toast.openURL {
                Button(toast.openURLLabel) {
                    #if canImport(AppKit)
                    NSWorkspace.shared.open(url)
                    #endif
                    onDismiss()
                }
                .font(.subheadline.weight(.semibold))
                .buttonStyle(.bordered)
                .controlSize(.small)
                .frame(minHeight: 34)
            }

            if let token = toast.undoToken {
                Button("撤销") {
                    onUndo(token)
                }
                .font(.subheadline.weight(.semibold))
                .buttonStyle(.bordered)
                .controlSize(.small)
                .frame(minWidth: 44, minHeight: 36)
            }

            Button {
                onDismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.caption.weight(.semibold))
                    .frame(minWidth: 32, minHeight: 32)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .accessibilityLabel("关闭提示")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.1), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.12), radius: 10, y: 4)
        .frame(maxWidth: 520)
        .accessibilityElement(children: .contain)
    }
}
