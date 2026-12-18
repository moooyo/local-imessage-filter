import AppKit
import SwiftUI

/// Native macOS 26 toolbar search wrapper without custom stroke rings fighting Liquid Glass.
struct WorkspaceToolbarSearch: View {
    @Binding var query: String?
    let focusRequest: Int
    let isToolbarPanelPresented: Bool
    let isCompact: Bool
    let onActivate: () -> Void

    var body: some View {
        ZStack(alignment: .trailing) {
            WorkspaceSearchField(query: $query, focusRequest: focusRequest,
                                 isToolbarPanelPresented: isToolbarPanelPresented,
                                 placeholder: isCompact ? "搜索…" : "搜索活动、跟踪与卡包", onActivate: onActivate)
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: isCompact ? 156 : 244)
                .frame(height: 30)

            if !isCompact && (query ?? "").isEmpty {
                Text("⌘K")
                    .font(DRFont.caption)
                    .foregroundStyle(DRColor.dim)
                    .padding(.trailing, 10)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 6)
        .glassEffect(.regular.interactive(), in: .capsule)
    }
}

/// The AppKit field supplies the field editor and Clear button inside the native Liquid Glass toolbar pill. `nil` ends the search session.
struct WorkspaceSearchField: NSViewRepresentable {
    @Binding var query: String?
    let focusRequest: Int
    var isToolbarPanelPresented = false
    var placeholder = "搜索活动、跟踪与卡包"
    var onActivate: () -> Void = {}

    func makeNSView(context: Context) -> SearchField {
        let field = SearchField()
        field.controlSize = .regular
        field.isBezeled = false
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = NSFont.systemFont(ofSize: 13)
        field.toolTip = "全局搜索 (⌘K)"
        field.setAccessibilityLabel("全局搜索")
        field.setAccessibilityIdentifier("workspace.search.field")
        field.delegate = context.coordinator
        field.target = context.coordinator
        field.action = #selector(Coordinator.updateQuery(_:))
        field.onActivate = { [weak coordinator = context.coordinator] in coordinator?.activateSearch() }
        // Blank workspace areas don't take first responder on click. Observe the click without consuming it.
        context.coordinator.clickMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak field] event in
            if let window = event.window {
                field?.endEditingForClick(in: window, at: event.locationInWindow)
            }
            return event
        }
        return field
    }

    func updateNSView(_ field: SearchField, context: Context) {
        let coordinator = context.coordinator
        coordinator.query = $query
        coordinator.onActivate = onActivate
        coordinator.isToolbarPanelPresented = isToolbarPanelPresented
        if query == nil || isToolbarPanelPresented {
            field.endKeyboardEditing()
        }
        if field.placeholderString != placeholder { field.placeholderString = placeholder }
        let text = query ?? ""
        if field.stringValue != text { field.stringValue = text }

        if coordinator.lastFocusRequest != focusRequest {
            coordinator.lastFocusRequest = focusRequest
            DispatchQueue.main.async { [weak field, weak coordinator] in
                guard let field, let coordinator, !coordinator.isToolbarPanelPresented else { return }
                field.window?.makeFirstResponder(field)
            }
        }
    }

    static func dismantleNSView(_ field: SearchField, coordinator: Coordinator) {
        if let monitor = coordinator.clickMonitor { NSEvent.removeMonitor(monitor) }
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
            super.mouseDown(with: event)
            if currentEditor() != nil { onActivate?() }
        }

        func endEditingForClick(in window: NSWindow, at location: NSPoint) {
            guard window === self.window, !bounds.contains(convert(location, from: nil)) else { return }
            endKeyboardEditing()
        }

        /// Dismiss the field editor without changing the query or taking focus from another control.
        func endKeyboardEditing() {
            guard let window, currentEditor() != nil || window.firstResponder === self else { return }
            window.makeFirstResponder(nil)
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSSearchFieldDelegate {
        var query: Binding<String?>
        var onActivate: () -> Void = {}
        var isToolbarPanelPresented = false
        var lastFocusRequest = 0
        var clickMonitor: Any?

        init(query: Binding<String?>) {
            self.query = query
        }

        func activateSearch() {
            if query.wrappedValue == nil { query.wrappedValue = "" }
            onActivate()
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
