import AppKit
@testable import DealRadarMacUI
import XCTest

@MainActor
final class AIRecognitionPasteTests: XCTestCase {
    func testMixedPasteAttachesImageWithoutReplacingDraftText() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let image = try sampleImage(as: .png)
        let item = NSPasteboardItem()
        item.setString("Alternate textual representation", forType: .string)
        item.setData(image, forType: .png)
        XCTAssertTrue(board.writeObjects([item]))

        let editor = AIRecognitionTextView(frame: .zero)
        editor.string = "Existing draft"
        editor.setSelectedRange(NSRange(location: 0, length: 8))
        var attached: Data?
        editor.onPasteImage = { attached = $0 }

        XCTAssertTrue(editor.pasteImage(from: board))
        XCTAssertEqual(attached, image)
        XCTAssertEqual(editor.string, "Existing draft")
        XCTAssertEqual(editor.selectedRange(), NSRange(location: 0, length: 8))
    }

    func testTextOnlyIsNotConsumedByImagePaste() {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        XCTAssertTrue(board.setString("Inserted", forType: .string))
        let editor = AIRecognitionTextView(frame: .zero)
        editor.isRichText = false
        editor.onPasteImage = { _ in XCTFail("Text paste must not attach an image") }
        editor.string = "Replace this"
        editor.setSelectedRange(NSRange(location: 0, length: 7))

        XCTAssertFalse(editor.pasteImage(from: board))
        XCTAssertTrue(editor.readSelection(from: board, type: .string))
        XCTAssertEqual(editor.string, "Inserted this")
    }

    func testTIFFBecomesPNGAndReadOnlyEditorCannotAttachIt() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        XCTAssertTrue(board.setData(try sampleImage(as: .tiff), forType: .tiff))
        let image = try XCTUnwrap(AIRecognitionTextView.clipboardImage(from: board))
        XCTAssertEqual(Array(image.prefix(8)), [137, 80, 78, 71, 13, 10, 26, 10])

        let editor = AIRecognitionTextView(frame: .zero)
        editor.isEditable = false
        editor.onPasteImage = { _ in XCTFail("An in-flight draft cannot accept a new attachment") }
        XCTAssertFalse(editor.pasteImage(from: board))
    }

    private func sampleImage(as type: NSBitmapImageRep.FileType) throws -> Data {
        let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 2,
                                                   bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                   colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        for x in 0..<2 {
            for y in 0..<2 { bitmap.setColor(.systemBlue, atX: x, y: y) }
        }
        return try XCTUnwrap(bitmap.representation(using: type, properties: [:]))
    }
}
