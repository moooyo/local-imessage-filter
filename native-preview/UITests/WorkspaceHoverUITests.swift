import CoreGraphics
import ImageIO
import XCTest

@MainActor
final class WorkspaceHoverUITests: XCTestCase {
    func testDiscoveryRowHighlightsOnlyWhileHovered() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()
        defer { app.terminate() }

        let window = app.windows.firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 10))
        let title = window.staticTexts["workspace.toolbar.title"]
        let row = window.descendants(matching: .any)["discovery.offer.offer-cmb-dining"]
        let selectedOfferAction = window.buttons["打开官方报名页（示例）"]
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertTrue(selectedOfferAction.waitForExistence(timeout: 5))

        let outsideRow = title.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        outsideRow.hover()
        let resting = try sampleBackground(row)

        row.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).hover()
        let hovered = try sampleBackground(row)
        XCTAssertGreaterThan(colorDistance(resting, hovered), 8, "The unselected row should highlight on pointer entry")
        XCTAssertTrue(selectedOfferAction.exists, "Hover must not change the selected offer")

        outsideRow.hover()
        let restored = try sampleBackground(row)
        XCTAssertLessThanOrEqual(colorDistance(resting, restored), 3, "Pointer exit should restore the resting background")
    }

    func testToolbarHoverDoesNotOpenSearchOrPopovers() throws {
        let app = XCUIApplication()
        app.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 10))
        let search = window.descendants(matching: .any)["workspace.search.field"]
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.hover()
        XCTAssertFalse(window.staticTexts["workspace.search.results"].exists)

        let outside = window.staticTexts["workspace.toolbar.title"]
        for (id, panel) in [("workspace.pending", app.staticTexts["待办汇总"]),
                            ("workspace.add", app.buttons["workspace.create.ai"])] {
            let button = window.buttons[id]
            XCTAssertTrue(button.exists)
            outside.hover()
            let resting = try sampleBackground(button)
            button.hover()
            XCTAssertTrue(waitForPixelChange(in: button, from: resting), "Each toolbar button should highlight on hover")
            XCTAssertFalse(panel.exists, "Only clicking should show a panel")
        }
    }

    private func waitForPixelChange(in element: XCUIElement, from baseline: [UInt8]) -> Bool {
        let changed = NSPredicate { [self] _, _ in
            guard let current = try? sampleBackground(element) else { return false }
            return colorDistance(baseline, current) > 8
        }
        let expectation = XCTNSPredicateExpectation(predicate: changed, object: nil)
        return XCTWaiter.wait(for: [expectation], timeout: 2) == .completed
    }

    private func sampleBackground(_ row: XCUIElement) throws -> [UInt8] {
        let png = row.screenshot().pngRepresentation
        let source = try XCTUnwrap(CGImageSourceCreateWithData(png as CFData, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        // Sample the middle of the padded bottom edge, away from text, corners, and cursor.
        let sample = try XCTUnwrap(image.cropping(to: CGRect(
            x: image.width / 2 - 3, y: image.height * 9 / 10 - 1, width: 6, height: 3
        )))
        let colorSpace = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        var pixel = [UInt8](repeating: 0, count: 4)
        try pixel.withUnsafeMutableBytes { bytes in
            let context = try XCTUnwrap(CGContext(data: bytes.baseAddress, width: 1, height: 1,
                                                  bitsPerComponent: 8, bytesPerRow: 4, space: colorSpace,
                                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
            context.interpolationQuality = .high
            context.draw(sample, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        }
        return Array(pixel.prefix(3))
    }

    private func colorDistance(_ lhs: [UInt8], _ rhs: [UInt8]) -> Int {
        zip(lhs, rhs).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }
    }
}
