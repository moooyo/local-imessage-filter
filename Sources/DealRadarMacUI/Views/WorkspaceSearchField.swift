import AppKit
import SwiftUI

/// Uses the macOS field editor, search bezel, and built-in clear button.
struct WorkspaceSearchField: NSViewRepresentable {
    @Binding var text: String
    let prompt: String
    let focusRequest: Int
    let isGlobalSearch: Bool
    let onExitGlobalSearch: () -> Void

    func makeNSView(context: Context) -> NSSearchField {
        let field = NSSearchField()
        field.controlSize = .large
        field.delegate = context.coordinator
        field.target = context.coordinator
        field.action = #selector(Coordinator.updateQuery(_:))
        field.setAccessibilityIdentifier("workspace.search.field")
        return field
    }

    func updateNSView(_ field: NSSearchField, context: Context) {
        let coordinator = context.coordinator
        coordinator.configuration = self
        field.placeholderString = prompt
        if field.stringValue != text { field.stringValue = text }

        if coordinator.lastFocusRequest != focusRequest {
            coordinator.lastFocusRequest = focusRequest
            // Toolbar content can be reattached while the workspace title is changing.
            DispatchQueue.main.async { [weak field] in
                guard let field else { return }
                field.window?.makeFirstResponder(field)
            }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(configuration: self) }

    @MainActor
    final class Coordinator: NSObject, NSSearchFieldDelegate {
        var configuration: WorkspaceSearchField
        var lastFocusRequest = 0

        init(configuration: WorkspaceSearchField) {
            self.configuration = configuration
        }

        @objc func updateQuery(_ field: NSSearchField) {
            configuration.text = field.stringValue
        }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSSearchField else { return }
            updateQuery(field)
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            guard commandSelector == #selector(NSResponder.cancelOperation(_:)) else { return false }
            if configuration.isGlobalSearch {
                configuration.onExitGlobalSearch()
                control.window?.makeFirstResponder(nil)
                return true
            }
            guard !configuration.text.isEmpty else { return false }
            configuration.text = ""
            textView.string = ""
            return true
        }
    }
}
