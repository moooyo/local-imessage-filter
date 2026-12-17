import AppKit
import SwiftUI

/// The AppKit field supplies the bezel, field editor and Clear button. `nil` ends the search session.
struct WorkspaceSearchField: NSViewRepresentable {
    @Binding var query: String?
    let focusRequest: Int

    func makeNSView(context: Context) -> SearchField {
        let field = SearchField()
        field.controlSize = .large
        field.placeholderString = "搜索活动、跟踪和卡包…"
        field.toolTip = "全局搜索 (⌘K)"
        field.setAccessibilityLabel("全局搜索")
        field.setAccessibilityIdentifier("workspace.search.field")
        field.delegate = context.coordinator
        field.target = context.coordinator
        field.action = #selector(Coordinator.updateQuery(_:))
        field.onActivate = { [weak coordinator = context.coordinator] in coordinator?.beginSearch() }
        return field
    }

    func updateNSView(_ field: SearchField, context: Context) {
        let coordinator = context.coordinator
        coordinator.query = $query
        if query == nil, field.currentEditor() != nil {
            field.window?.makeFirstResponder(nil)
        }
        let text = query ?? ""
        if field.stringValue != text { field.stringValue = text }

        if coordinator.lastFocusRequest != focusRequest {
            coordinator.lastFocusRequest = focusRequest
            DispatchQueue.main.async { [weak field, weak coordinator] in
                guard let field, let coordinator, coordinator.query.wrappedValue != nil else { return }
                field.window?.makeFirstResponder(field)
            }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(query: $query) }

    @MainActor
    final class SearchField: NSSearchField {
        var onActivate: (() -> Void)?

        override func becomeFirstResponder() -> Bool {
            guard super.becomeFirstResponder() else { return false }
            onActivate?()
            return true
        }

        override func mouseDown(with event: NSEvent) {
            onActivate?()
            super.mouseDown(with: event)
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSSearchFieldDelegate {
        var query: Binding<String?>
        var lastFocusRequest = 0

        init(query: Binding<String?>) {
            self.query = query
        }

        func beginSearch() {
            if query.wrappedValue == nil { query.wrappedValue = "" }
        }

        @objc func updateQuery(_ field: NSSearchField) {
            if query.wrappedValue != nil { query.wrappedValue = field.stringValue }
        }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSSearchField else { return }
            updateQuery(field)
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            guard commandSelector == #selector(NSResponder.cancelOperation(_:)), query.wrappedValue != nil else { return false }
            query.wrappedValue = nil
            return true
        }
    }
}
