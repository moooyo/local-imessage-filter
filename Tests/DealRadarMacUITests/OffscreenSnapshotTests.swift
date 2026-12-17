import AppKit
import DealRadarCore
@testable import DealRadarMacUI
import ImageIO
import SwiftUI
import UniformTypeIdentifiers
import XCTest

@MainActor
final class OffscreenSnapshotTests: XCTestCase {
    // macOS ships the fonts, SF Symbols, and SwiftUI renderer used by these images.
    private static let referenceMacOS = "27.3"
    private static let timestamp = "2026-12-18T02:00:00Z"

    func testOffscreenRendering() throws {
        for snapshot in try makeSnapshots() {
            let light = try SnapshotPixels(render(snapshot, colorScheme: .light))
            let dark = try SnapshotPixels(render(snapshot, colorScheme: .dark))
            let area = snapshot.width * snapshot.height
            XCTAssertGreaterThan(light.nonBackgroundPixelCount, area / 100, "Blank light snapshot: \(snapshot.name)")
            XCTAssertGreaterThan(dark.nonBackgroundPixelCount, area / 100, "Blank dark snapshot: \(snapshot.name)")
            XCTAssertGreaterThan(light.changedPixelCount(from: dark), area / 2, "Appearance did not change: \(snapshot.name)")
        }
    }

    func testLightSnapshots() throws {
        try verifySnapshots(colorScheme: .light, appearance: "light")
    }

    func testDarkSnapshots() throws {
        try verifySnapshots(colorScheme: .dark, appearance: "dark")
    }

    private struct Snapshot {
        let name: String
        let width: Int
        let height: Int
        let view: AnyView

        init(_ name: String, width: Int, height: Int, @ViewBuilder view: () -> some View) {
            self.name = name
            self.width = width
            self.height = height
            self.view = AnyView(view())
        }
    }

    private func makeSnapshots() throws -> [Snapshot] {
        let offer = OfferRecord(
            id: "snapshot-offer", issuer: "招商银行", title: "周末餐饮消费奖励",
            benefit: "单笔满 ¥100 减 ¥20", category: .taskCampaign, audience: .all,
            deadline: "2026-12-31", path: "掌上生活 App 报名",
            planningRules: OfferPlanningRules(periodQuota: PeriodQuota(count: 2, period: .monthly)),
            entries: [OfferEntry(label: "打开报名页", kind: .url, value: "https://example.invalid/enroll", purpose: .enrollment)],
            evidence: [OfferEvidence(sourceId: "snapshot-source", kind: .official,
                                     note: "12 月周末单笔满 100 元立减 20 元，每月限 2 次。", observedAt: Self.timestamp)],
            isFavorite: true, publishedAt: Self.timestamp, createdAt: Self.timestamp
        )
        let container = try DatabaseContainer(inMemory: true)
        _ = try OfferRepository(container: container).insertOffer(offer)
        let store = WorkspaceStore(container: container, fixedReferenceDate: CivilDate(year: 2026, month: 12, day: 18))
        let discovery = OfferSummary(
            offer: offer, fitStatus: .eligible, conditionSummary: "周末餐饮 · 每月限 2 次",
            deadlineDisplay: "2026-12-31", isTracked: true, openOccurrence: nil
        )
        let tracking = TrackedCampaignRow(
            offer: offer,
            currentParticipation: ParticipationRecord(offerId: offer.id, periodKey: "2026-12",
                                                      trackingEnabled: true, createdAt: Self.timestamp),
            periodLabel: "12 月期", statusText: "已报名 · 进行中", statusCategory: .inProgress,
            headlineProgress: nil,
            priorPeriodNote: PriorPeriodInlineNote(periodKey: "2026-11", label: "11 月期 · 餐饮券", statusText: "待发放"),
            openOccurrence: nil
        )
        let voucher = WalletEntitlementRow(
            entitlement: EntitlementRecord(id: "snapshot-voucher", family: .voucherInstance,
                                          issuer: "招商银行", title: "餐饮立减券", valueDisplay: "¥20",
                                          expiresAt: "2026-12-31", createdAt: Self.timestamp),
            contextHoldingId: nil, balance: nil, displayValue: "¥20", sharedCardCount: 0,
            latestChangeText: nil, expiryDisplay: "12/31 到期"
        )

        return [
            Snapshot("discovery-row", width: 400, height: 100) {
                DiscoveryOfferRowView(summary: discovery, isSelected: true, showDateInMeta: true)
                    .padding(8)
                    .background(DRColor.listBackground)
            },
            Snapshot("tracking-row", width: 400, height: 106) {
                TrackedCampaignRowView(row: tracking, onOpenProgress: {}, onOpenPriorPeriod: {})
                    .padding(8)
                    .background(DRColor.listBackground)
            },
            Snapshot("wallet-row", width: 400, height: 102) {
                WalletEntitlementRowView(row: voucher, isSelected: true)
                    .padding(8)
                    .background(DRColor.listBackground)
            },
            Snapshot("offer-detail", width: 610, height: 560) {
                OfferDetailView(store: store, offerId: offer.id)
            },
            Snapshot("empty-state", width: 400, height: 280) {
                WorkspaceEmptyStateView(title: "暂无跟踪记录", message: "在优惠详情中加入跟踪，或手动记录。",
                                        systemImage: "calendar", actionTitle: "新建", action: {})
                    .background(DRColor.paper)
            },
        ]
    }

    private func render(_ snapshot: Snapshot, colorScheme: ColorScheme) throws -> CGImage {
        let size = CGSize(width: snapshot.width, height: snapshot.height)
        let content = snapshot.view
            .frame(width: size.width, height: size.height)
            .background(DRColor.paper)
            .environment(\.colorScheme, colorScheme)
            .environment(\.locale, Locale(identifier: "zh_Hans_CN"))
            .environment(\.calendar, Calendar(identifier: .gregorian))
            .environment(\.timeZone, .gmt)
        // Host without a window so AppKit-backed content (including ScrollView) renders too.
        let appearance = try XCTUnwrap(NSAppearance(named: colorScheme == .dark ? .darkAqua : .aqua))
        let bitmap = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: snapshot.width, pixelsHigh: snapshot.height,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ))
        bitmap.size = size
        appearance.performAsCurrentDrawingAppearance {
            let host = NSHostingView(rootView: content)
            host.appearance = appearance
            host.frame = CGRect(origin: .zero, size: size)
            host.layoutSubtreeIfNeeded()
            host.cacheDisplay(in: host.bounds, to: bitmap)
        }
        let rendered = try XCTUnwrap(bitmap.cgImage, "Could not render \(snapshot.name) offscreen")
        XCTAssertEqual(rendered.width, snapshot.width, snapshot.name)
        XCTAssertEqual(rendered.height, snapshot.height, snapshot.name)
        return rendered
    }

    private func verifySnapshots(colorScheme: ColorScheme, appearance: String) throws {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        let macOS = "\(version.majorVersion).\(version.minorVersion)"
        try XCTSkipUnless(macOS == Self.referenceMacOS, "Pixel baselines require macOS \(Self.referenceMacOS); offscreen rendering is still tested separately.")
        let recording = ProcessInfo.processInfo.environment["DEALRADAR_RECORD_SNAPSHOTS"] == "1"
        let sourceDirectory = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "Snapshots")

        for snapshot in try makeSnapshots() {
            let name = "\(snapshot.name)-\(appearance)"
            let image = try render(snapshot, colorScheme: colorScheme)
            if recording {
                try writePNG(image, to: sourceDirectory.appending(path: "\(name).png"))
                continue
            }
            let referenceURL = try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: "png", subdirectory: "Snapshots"),
                                             "Missing snapshot baseline: \(name)")
            let source = try XCTUnwrap(CGImageSourceCreateWithURL(referenceURL as CFURL, nil))
            let reference = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
            let actual = try SnapshotPixels(image)
            let expected = try SnapshotPixels(reference)
            guard actual.width == expected.width, actual.height == expected.height else {
                XCTFail("\(name): expected \(expected.width)×\(expected.height), got \(actual.width)×\(actual.height)")
                continue
            }
            let changed = actual.changedPixelCount(from: expected)
            if changed > 0 {
                let output = FileManager.default.temporaryDirectory.appending(path: "dealradar-snapshot-\(UUID().uuidString).png")
                try writePNG(image, to: output)
                XCTFail("\(name): \(changed) pixels changed. Actual: \(output.path); expected: \(referenceURL.path)")
            }
        }
    }

    private func writePNG(_ image: CGImage, to url: URL) throws {
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination), "Could not write \(url.path)")
    }
}

private struct SnapshotPixels {
    let width: Int
    let height: Int
    private let pixels: [UInt32]

    init(_ image: CGImage) throws {
        width = image.width
        height = image.height
        var pixels = [UInt32](repeating: 0, count: image.width * image.height)
        let colorSpace = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        try pixels.withUnsafeMutableBytes { buffer in
            let context = try XCTUnwrap(CGContext(data: buffer.baseAddress, width: image.width, height: image.height,
                                                  bitsPerComponent: 8, bytesPerRow: image.width * 4,
                                                  space: colorSpace,
                                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        self.pixels = pixels
    }

    var nonBackgroundPixelCount: Int {
        pixels.count { $0 != pixels[0] }
    }

    func changedPixelCount(from other: Self) -> Int {
        zip(pixels, other.pixels).count { $0 != $1 }
    }
}
