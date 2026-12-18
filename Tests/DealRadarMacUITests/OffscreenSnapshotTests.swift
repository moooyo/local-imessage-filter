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
    private static let referenceMacOS: Set<String> = ["27.3", "27.4"]
    private static let timestamp = "2026-12-18T02:00:00Z"

    func testOffscreenRendering() throws {
        for snapshot in try makeSnapshots() {
            let light = try SnapshotPixels(render(snapshot, colorScheme: .light))
            let dark = try SnapshotPixels(render(snapshot, colorScheme: .dark))
            let area = snapshot.width * snapshot.height
            XCTAssertGreaterThan(light.nonBackgroundPixelCount, area / 100, "Blank light snapshot: \(snapshot.name)")
            XCTAssertGreaterThan(dark.nonBackgroundPixelCount, area / 100, "Blank dark snapshot: \(snapshot.name)")
            // Posters and QR panels intentionally retain the original artwork in both appearances.
            XCTAssertGreaterThan(light.changedPixelCount(from: dark), area / 10, "Appearance did not change: \(snapshot.name)")
        }
    }

    func testWebEntryKeepsIntrinsicHeightInATallDock() throws {
        let entry = OfferEntry(label: "打开报名页", kind: .url,
                               value: "https://example.invalid/enroll", purpose: .enrollment)
        for (compact, height) in [(false, 36.0), (true, 32.0)] {
            let renderer = ImageRenderer(content: EntrySplitActionControl(
                entry: entry, prominent: !compact, compact: compact, onCopied: { _, _ in }
            ))
            // A bottom safe-area inset can propose the height of the whole detail column.
            renderer.proposedSize = ProposedViewSize(width: 350, height: 700)
            renderer.render { size, _ in
                XCTAssertEqual(size.height, height, accuracy: 1)
            }
        }
    }

    func testLightSnapshots() throws {
        try verifySnapshots(colorScheme: .light, appearance: "light")
    }

    func testDarkSnapshots() throws {
        try verifySnapshots(colorScheme: .dark, appearance: "dark")
    }

    struct Snapshot {
        let name: String
        let width: Int
        let height: Int
        let usesNativeWindowToolbar: Bool
        let view: AnyView

        init(
            _ name: String,
            width: Int,
            height: Int,
            usesNativeWindowToolbar: Bool = false,
            @ViewBuilder view: () -> some View
        ) {
            self.name = name
            self.width = width
            self.height = height
            self.usesNativeWindowToolbar = usesNativeWindowToolbar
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
        let referenceDate = CivilDate(year: 2026, month: 12, day: 18)
        let store = WorkspaceStore(container: container, fixedReferenceDate: referenceDate)
        let enrollmentDB = try DatabaseContainer(inMemory: true)
        var eligibleOffer = offer
        eligibleOffer.fitOverride = .eligible
        _ = try OfferRepository(container: enrollmentDB).insertOffer(eligibleOffer)
        let enrollmentStore = WorkspaceStore(container: enrollmentDB, fixedReferenceDate: referenceDate)
        XCTAssertEqual(enrollmentStore.offerDetail(offerId: offer.id)?.fitStatus, .eligible)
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

        let importedDraft = AIRecognitionDraft(text: "【招商银行】12 月周末单笔满 100 元立减 20 元，每月限 2 次。")
        let outcome = ManualAIRecognitionOutcome(
            sourceId: "snapshot-manual-import", discoveredOfferIds: [offer.id], mergedOfferIds: [],
            factsApplied: 0, pendingFactsQueued: 0, storedImageHash: nil, queuedOffline: false,
            statusMessage: "已识别并入库 1 条新活动"
        )

        let queuedOutcome = ManualAIRecognitionOutcome(
            sourceId: "snapshot-queued-import", discoveredOfferIds: [], mergedOfferIds: [],
            factsApplied: 0, pendingFactsQueued: 0, storedImageHash: nil, queuedOffline: true,
            statusMessage: "本机 oMLX 未就绪，已将材料保存在待识别队列中，服务就绪后将自动识别。"
        )

        return [
            Snapshot("ai-recognize-input", width: 640, height: 320) {
                AIRecognizeSheetView(store: store, onOpenSettingsTab: { _ in })
            },
            Snapshot("ai-recognize-running", width: 640, height: 370) {
                AIRecognizeSheetView(store: store, draft: importedDraft, isRunning: true, onOpenSettingsTab: { _ in })
            },
            Snapshot("ai-recognize-failed", width: 640, height: 370) {
                AIRecognizeSheetView(store: store, draft: importedDraft,
                                     errorMessage: "识别请求超时，请重试。", onOpenSettingsTab: { _ in })
            },
            Snapshot("ai-recognize-imported", width: 640, height: 260) {
                AIRecognizeSheetView(store: store, draft: importedDraft, outcome: outcome, onOpenSettingsTab: { _ in })
            },
            Snapshot("ai-recognize-queued", width: 640, height: 420) {
                AIRecognizeSheetView(store: store, draft: importedDraft, outcome: queuedOutcome, onOpenSettingsTab: { _ in })
            },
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
            Snapshot("offer-detail", width: 610, height: 700) {
                OfferDetailView(store: store, offerId: offer.id)
            },
            Snapshot("offer-detail-enrollment", width: 610, height: 730) {
                OfferDetailView(store: enrollmentStore, offerId: offer.id)
            },
            Snapshot("empty-state", width: 400, height: 280) {
                WorkspaceEmptyStateView(title: "暂无跟踪记录", message: "在优惠详情中加入跟踪，或手动记录。",
                                        systemImage: "calendar", actionTitle: "新建", action: {})
                    .background(DRColor.paper)
            },
        ] + (try makePanelSnapshots()) + (try makeWorkspaceSnapshots())
    }

    private func makePanelSnapshots() throws -> [Snapshot] {
        let container = try DatabaseContainer(inMemory: true)
        let offers = OfferRepository(container: container)
        let wallet = WalletRepository(container: container)
        let sources = SourceRepository(container: container)
        let day = CivilDate(year: 2026, month: 12, day: 18)
        let offer = try offers.insertOffer(OfferRecord(
            id: "snapshot-pending-offer", issuer: "招商银行", title: "周末餐饮消费奖励",
            benefit: "单笔满 ¥100 减 ¥20", category: .taskCampaign, audience: .all,
            deadline: "2026-12-24",
            planningRules: OfferPlanningRules(enrollmentMode: .manual, enrollmentCycle: .monthly,
                                              enrollmentDeadline: "2026-12-20"),
            publishedAt: Self.timestamp, createdAt: Self.timestamp
        ))
        let participation = try wallet.enableTrackingAndReminders(
            offerId: offer.id, periodKey: "2026-12", now: Self.timestamp
        )
        try wallet.recordManualProgress(
            ProgressSnapshot(label: "已累计消费 ¥80", value: ScaledQuantity(minorUnits: 8_000, unit: .cny),
                             cutoffDate: day, origin: .manualMac, createdAt: Self.timestamp),
            basedOn: participation, now: Self.timestamp
        )
        _ = try wallet.grantEntitlements([
            EntitlementRecord(id: "snapshot-expiring-voucher", family: .voucherInstance,
                              issuer: "招商银行", title: "餐饮立减券", valueDisplay: "¥20",
                              expiresAt: "2026-12-22", createdAt: Self.timestamp)
        ] + ["机场贵宾厅", "高铁贵宾厅"].enumerated().map { index, title in
            EntitlementRecord(id: "snapshot-lounge-\(index)", family: .allowancePool,
                              issuer: "招商银行", title: title, valueDisplay: "6 点",
                              logs: [EntitlementLogEntry(kind: .balanceCheckpoint, deltaMinorUnits: 600, unit: .points,
                                                         effectiveAt: Self.timestamp, origin: .official, createdAt: Self.timestamp)],
                              createdAt: Self.timestamp)
        }, now: Self.timestamp)

        let receiptText = "【招商银行】贵宾厅权益已核销 0.5 点，未注明权益池与卡尾号。"
        let receipt = try sources.captureSource(SourceRecord(
            id: "snapshot-sms-receipt", kind: .messages, streamKey: "snapshot:sms", senderId: "95555",
            receivedAt: Self.timestamp, discoverStatus: .done, rawText: receiptText,
            blocks: [SourceBlock(id: "B1", author: "招商银行", text: receiptText)],
            createdAt: Self.timestamp, updatedAt: Self.timestamp
        ), now: Self.timestamp)
        let fact = FactReadItem(src: "B1", category: .usage, polarity: .confirmed, issuer: "招商银行",
                                campaignName: "贵宾厅", summary: receiptText, amount: 0.5, unit: .points,
                                cutoffDate: day.isoString)
        _ = try sources.commitFacts([.init(fact: fact)], source: receipt, now: Self.timestamp)
        _ = try sources.flagSourceError(id: receipt.id, category: .receiptOrProgressError,
                                        note: "缺少权益池归属", now: Self.timestamp)
        _ = try sources.captureSource(SourceRecord(
            id: "snapshot-wechat", kind: .wxGroup, streamKey: "snapshot:wechat", senderId: "示例群聊",
            receivedAt: Self.timestamp, discoverStatus: .done, factStatus: .done,
            rawText: "今晚有餐饮活动，具体规则以官方页面为准。",
            createdAt: Self.timestamp, updatedAt: Self.timestamp
        ), now: Self.timestamp)

        try seedSettingsRecords(offers: offers, wallet: wallet)
        let store = WorkspaceStore(container: container, fixedReferenceDate: day)
        let pending = store.pendingProjection()
        XCTAssertEqual(pending.receipts.count, 1)
        let receiptToReview = try XCTUnwrap(pending.receipts.first)
        XCTAssertEqual(receiptToReview.pendingFact.candidateEntitlementIds.count, 2)
        XCTAssertEqual(pending.expiryItems.count, 1)
        XCTAssertFalse(pending.deadlineItems.isEmpty)
        XCTAssertEqual(pending.progressItems.count, 1)
        XCTAssertEqual(store.consumedChannelCounts().sms, 1)
        XCTAssertEqual(store.consumedChannelCounts().wechat, 1)
        XCTAssertEqual(store.flaggedErrorCounts().total, 1)

        return [
            Snapshot("pending-panel", width: 420, height: 560) {
                PendingPanelView(store: store, onSelectOffer: { _ in }, onSelectEntitlement: { _ in }, onClose: {})
                    .background(DRColor.sheetBackground)
            },
            Snapshot("pending-receipt", width: 420, height: 520) {
                PendingPanelView(store: store, initialReceiptID: receiptToReview.id,
                                 onSelectOffer: { _ in }, onSelectEntitlement: { _ in }, onClose: {})
                    .background(DRColor.sheetBackground)
            },
        ] + SettingsTab.allCases.map { tab in
            let name: String = switch tab {
            case .operations: "operations"
            case .consumed: "consumed"
            case .sources: "sources"
            case .notifications: "notifications"
            case .walletExport: "wallet-export"
            case .hiddenTrash: "hidden-trash"
            }
            return Snapshot("settings-\(name)", width: 1080, height: 760, usesNativeWindowToolbar: true) {
                SettingsSplitView(store: store, activeTab: .constant(tab), onOpenOffer: { _ in },
                                  onOpenReprocess: {}, onOpenAI: {}, onOpenManualCreate: { _ in })
            }
        }
    }

    private func seedSettingsRecords(offers: OfferRepository, wallet: WalletRepository) throws {
        let holding = try wallet.saveHolding(HoldingRecord(
            id: "snapshot-settings-card", kind: .card, institution: "招商银行", name: "经典白金卡",
            network: .unionpay, cardType: .credit, last4: "1234", createdAt: Self.timestamp, updatedAt: Self.timestamp
        ), now: Self.timestamp)
        try wallet.updateUserProfile(catalogInitialized: true, now: Self.timestamp)
        try wallet.ignoreSeries(key: "cmb-weekday-promo", now: Self.timestamp)

        let hidden = try offers.insertOffer(OfferRecord(
            id: "snapshot-hidden-offer", issuer: "招商银行", title: "工作日商超加赠",
            benefit: "满 ¥200 赠 100 积分", category: .pointsBonus,
            publishedAt: Self.timestamp, createdAt: Self.timestamp
        ))
        try offers.setDismissed(offerId: hidden.id, dismissed: true, now: Self.timestamp)
        let deleted = try offers.insertOffer(OfferRecord(
            id: "snapshot-deleted-offer", issuer: "支付宝", title: "冬日出行优惠",
            benefit: "打车立减 ¥10", category: .directDiscount,
            publishedAt: Self.timestamp, createdAt: Self.timestamp
        ))
        try offers.softDeleteOffer(offerId: deleted.id, now: Self.timestamp)
        _ = try wallet.grantEntitlements([
            EntitlementRecord(id: "snapshot-deleted-voucher", family: .voucherInstance,
                              issuer: "招商银行", title: "咖啡兑换券", valueDisplay: "1 杯",
                              linkedHoldingIds: [holding.id], createdAt: Self.timestamp)
        ], now: Self.timestamp)
        try wallet.softDeleteEntitlement(id: "snapshot-deleted-voucher", now: Self.timestamp)
    }

    private func render(_ snapshot: Snapshot, colorScheme: ColorScheme) throws -> CGImage {
        try renderWithMetadata(snapshot, colorScheme: colorScheme).image
    }

    private func renderWithMetadata(_ snapshot: Snapshot, colorScheme: ColorScheme) throws -> (image: CGImage, usedNativeWindowToolbar: Bool) {
        let size = CGSize(width: snapshot.width, height: snapshot.height)
        let content = snapshot.view
            .frame(width: size.width, height: size.height)
            .background(DRColor.paper)
            .environment(\.colorScheme, colorScheme)
            .environment(\.locale, Locale(identifier: "zh_Hans_CN"))
            .environment(\.calendar, Calendar(identifier: .gregorian))
            .environment(\.timeZone, .gmt)
        // Render AppKit-backed content without ordering any windows on the desktop.
        let appearance = try XCTUnwrap(NSAppearance(named: colorScheme == .dark ? .darkAqua : .aqua))
        if snapshot.usesNativeWindowToolbar,
           let captured = captureNativeWindowOffscreen(
            content: content,
            size: size,
            width: snapshot.width,
            height: snapshot.height,
            appearance: appearance,
            isSettingsWindow: snapshot.name.hasPrefix("settings-")
           ) {
            XCTAssertEqual(captured.width, snapshot.width, snapshot.name)
            XCTAssertEqual(captured.height, snapshot.height, snapshot.name)
            return (captured, true)
        }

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
            // AppKit realizes native sidebar lists and Liquid Glass containers only inside a window.
            let window = NSWindow(
                contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false
            )
            window.appearance = appearance
            window.contentView = host
            withExtendedLifetime(window) {
                host.layoutSubtreeIfNeeded()
                host.cacheDisplay(in: host.bounds, to: bitmap)
            }
        }
        let rendered = try XCTUnwrap(bitmap.cgImage, "Could not render \(snapshot.name) offscreen")
        XCTAssertEqual(rendered.width, snapshot.width, snapshot.name)
        XCTAssertEqual(rendered.height, snapshot.height, snapshot.name)
        return (rendered, false)
    }

    /// Captures a GPU-composited native macOS 27 window (with NSToolbar, .searchable, and vibrant Liquid Glass sidebar)
    /// completely invisibly behind the desktop wallpaper with `.prohibited` activation policy (zero foreground disruption).
    private func captureNativeWindowOffscreen<V: View>(
        content: V,
        size: CGSize,
        width: Int,
        height: Int,
        appearance: NSAppearance,
        isSettingsWindow: Bool
    ) -> CGImage? {
        NSApplication.shared.setActivationPolicy(.prohibited)
        var capturedImage: CGImage?
        appearance.performAsCurrentDrawingAppearance {
            let host = NSHostingView(rootView: content)
            host.appearance = appearance
            host.frame = CGRect(origin: .zero, size: size)

            let origin = CGPoint(x: 40, y: 40)
            let window = NSWindow(
                contentRect: CGRect(origin: origin, size: size),
                styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                backing: .buffered,
                defer: false
            )
            window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 1)
            window.ignoresMouseEvents = true
            window.collectionBehavior = [.transient, .ignoresCycle, .stationary]
            window.appearance = appearance
            window.toolbarStyle = isSettingsWindow ? .unifiedCompact : .unified
            window.titleVisibility = .hidden
            window.contentView = host
            window.orderBack(nil)
            defer { window.orderOut(nil) }

            RunLoop.main.run(until: Date().addingTimeInterval(0.14))
            window.setFrame(CGRect(origin: origin, size: size), display: true)
            RunLoop.main.run(until: Date().addingTimeInterval(0.08))

            let tempURL = FileManager.default.temporaryDirectory
                .appending(path: "dealradar-native-offscreen-\(UUID().uuidString).png")
            defer { try? FileManager.default.removeItem(at: tempURL) }

            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            process.arguments = ["-x", "-o", "-l", "\(window.windowNumber)", tempURL.path]
            do {
                try process.run()
                process.waitUntilExit()
            } catch {
                return
            }
            guard process.terminationStatus == 0,
                  let source = CGImageSourceCreateWithURL(tempURL as CFURL, nil),
                  let rawImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
                return
            }
            if rawImage.width == width && rawImage.height == height {
                capturedImage = rawImage
            } else if let ctx = CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) {
                ctx.interpolationQuality = .high
                ctx.draw(rawImage, in: CGRect(x: 0, y: 0, width: width, height: height))
                capturedImage = ctx.makeImage()
            }
        }
        return capturedImage
    }

    private func verifySnapshots(colorScheme: ColorScheme, appearance: String) throws {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        let macOS = "\(version.majorVersion).\(version.minorVersion)"
        try XCTSkipUnless(Self.referenceMacOS.contains(macOS), "Pixel baselines require macOS 27.3 or 27.4; offscreen rendering is still tested separately.")
        let recording = ProcessInfo.processInfo.environment["DEALRADAR_RECORD_SNAPSHOTS"] == "1"
        let sourceDirectory = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "Snapshots")

        for snapshot in try makeSnapshots() {
            let name = "\(snapshot.name)-\(appearance)"
            let result = try renderWithMetadata(snapshot, colorScheme: colorScheme)
            if snapshot.usesNativeWindowToolbar && !result.usedNativeWindowToolbar {
                // WindowServer capture is unavailable while the Mac screen is locked or in headless CI;
                // preserve the verified native-toolbar baseline instead of overwriting or comparing borderless fallback.
                continue
            }
            let image = result.image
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
            // GPU-composited Liquid Glass windows have minor Metal vibrancy dithering between runs;
            // keep exact 0-pixel matching for CPU-rendered component snapshots.
            let channelTolerance: UInt8 = snapshot.usesNativeWindowToolbar ? 6 : 0
            let maxAllowedChangedPixels = snapshot.usesNativeWindowToolbar
                ? max(64, (actual.width * actual.height) / 400)
                : 0
            let changed = actual.changedPixelCount(from: expected, channelTolerance: channelTolerance)
            if changed > maxAllowedChangedPixels {
                let output = FileManager.default.temporaryDirectory.appending(path: "dealradar-snapshot-\(UUID().uuidString).png")
                try writePNG(image, to: output)
                XCTFail("\(name): \(changed) pixels changed (max \(maxAllowedChangedPixels)). Actual: \(output.path); expected: \(referenceURL.path)")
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

    func changedPixelCount(from other: Self, channelTolerance: UInt8 = 0) -> Int {
        if channelTolerance == 0 {
            return zip(pixels, other.pixels).count { $0 != $1 }
        }
        let tol = Int(channelTolerance)
        return zip(pixels, other.pixels).count { a, b in
            if a == b { return false }
            let dr = abs(Int(a & 0xFF) - Int(b & 0xFF))
            let dg = abs(Int((a >> 8) & 0xFF) - Int((b >> 8) & 0xFF))
            let db = abs(Int((a >> 16) & 0xFF) - Int((b >> 16) & 0xFF))
            let da = abs(Int((a >> 24) & 0xFF) - Int((b >> 24) & 0xFF))
            return dr > tol || dg > tol || db > tol || da > tol
        }
    }
}
