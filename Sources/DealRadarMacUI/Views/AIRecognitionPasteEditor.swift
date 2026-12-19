import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The AI draft remains a plain-text editor. Image paste is a separate attachment action.
struct AIRecognitionPasteEditor: NSViewRepresentable {
    @Binding var text: String
    let onPasteImage: (Data) -> Void
    @Environment(\.isEnabled) private var isEnabled

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true

        let paragraphStyle = NSMutableParagraphStyle()
        paragraphStyle.lineSpacing = 4

        let editor = AIRecognitionTextView(frame: .zero)
        editor.isRichText = false
        editor.isEditable = isEnabled
        editor.allowsUndo = true
        editor.drawsBackground = false
        editor.defaultParagraphStyle = paragraphStyle
        editor.font = .systemFont(ofSize: 13)
        editor.textColor = .labelColor
        editor.typingAttributes = [
            .font: NSFont.systemFont(ofSize: 13),
            .foregroundColor: NSColor.labelColor,
            .paragraphStyle: paragraphStyle,
        ]
        editor.textContainerInset = NSSize(width: 0, height: 6)
        editor.isVerticallyResizable = true
        editor.isHorizontallyResizable = false
        editor.autoresizingMask = [.width]
        editor.textContainer?.widthTracksTextView = true
        editor.delegate = context.coordinator
        editor.setAccessibilityLabel("待识别材料")
        scroll.documentView = editor
        // The enclosing SwiftUI drop zone owns file and image drops.
        editor.unregisterDraggedTypes()
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.text = $text
        let editor = scroll.documentView as! AIRecognitionTextView
        editor.onPasteImage = onPasteImage
        editor.isEditable = isEnabled
        if editor.string != text { editor.string = text }
    }

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var text: Binding<String>

        init(text: Binding<String>) { self.text = text }

        func textDidChange(_ notification: Notification) {
            guard let editor = notification.object as? NSTextView else { return }
            text.wrappedValue = editor.string
        }
    }
}

@MainActor
final class AIRecognitionTextView: NSTextView {
    var onPasteImage: ((Data) -> Void)?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if isEditable { window?.makeFirstResponder(self) }
    }

    override var readablePasteboardTypes: [NSPasteboard.PasteboardType] {
        [.png, .tiff] + super.readablePasteboardTypes
    }

    override func paste(_ sender: Any?) {
        guard isEditable else { return }
        if !pasteImage(from: .general) { super.pasteAsPlainText(sender) }
    }

    /// When both text and an image are advertised, attach the image and leave the draft text intact.
    func pasteImage(from pasteboard: NSPasteboard) -> Bool {
        guard isEditable, let onPasteImage, let image = Self.clipboardImage(from: pasteboard) else { return false }
        onPasteImage(image)
        return true
    }

    static func clipboardImage(from pasteboard: NSPasteboard) -> Data? {
        clipboardImagePayload(from: pasteboard)?.data
    }

    static func clipboardImagePayload(from pasteboard: NSPasteboard) -> (data: Data, name: String?)? {
        let types = pasteboard.types ?? []
        for type in [.png] + types where UTType(type.rawValue)?.conforms(to: .image) == true {
            if let data = pasteboard.data(forType: type), let image = pngImage(data, type: type.rawValue) {
                return (image, nil)
            }
        }
        if let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] {
            for url in urls {
                guard let fileType = UTType(filenameExtension: url.pathExtension),
                      fileType.conforms(to: .image),
                      let data = try? Data(contentsOf: url),
                      let image = pngImage(data, type: fileType.identifier) else {
                    continue
                }
                return (image, url.lastPathComponent)
            }
        }
        return nil
    }

    enum RawClipboardImageSource: Sendable {
        case data(Data, type: String)
        case fileURL(URL, type: String)
    }

    static func rawClipboardImageSource(from pasteboard: NSPasteboard) -> RawClipboardImageSource? {
        let types = pasteboard.types ?? []
        for type in [.png] + types where UTType(type.rawValue)?.conforms(to: .image) == true {
            if let data = pasteboard.data(forType: type) {
                return .data(data, type: type.rawValue)
            }
        }
        if let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] {
            for url in urls {
                if let fileType = UTType(filenameExtension: url.pathExtension),
                   fileType.conforms(to: .image) {
                    return .fileURL(url, type: fileType.identifier)
                }
            }
        }
        return nil
    }

    nonisolated static func decodeClipboardImageSource(_ source: RawClipboardImageSource) -> (data: Data, name: String?)? {
        switch source {
        case .data(let data, let type):
            guard let png = pngImage(data, type: type) else { return nil }
            return (png, nil)
        case .fileURL(let url, let type):
            guard let raw = try? Data(contentsOf: url),
                  let png = pngImage(raw, type: type) else { return nil }
            return (png, url.lastPathComponent)
        }
    }

    nonisolated static func pngImage(_ data: Data, type: String) -> Data? {
        guard let bitmap = NSBitmapImageRep(data: data) else { return nil }
        return type == UTType.png.identifier ? data : bitmap.representation(using: .png, properties: [:])
    }
}
