import CoreGraphics
@testable import DealRadarAI
import DealRadarCore
import DealRadarMacEngine
import Foundation
import GRDB
import ImageIO
import Testing
import UniformTypeIdentifiers

@Suite("Poster material unification & backfill campaign cutoff")
struct PosterMaterialAndBackfillCutoffTests {
    private let t1 = "2026-12-18T10:00:00Z"

    private final class RecordingTransport: AIInferenceTransport, @unchecked Sendable {
        private let lock = NSLock()
        private let handler: @Sendable (AIChatRequest) throws -> AIChatResponse
        private var recorded: [AIChatRequest] = []

        init(handler: @escaping @Sendable (AIChatRequest) throws -> AIChatResponse) {
            self.handler = handler
        }

        var requests: [AIChatRequest] { lock.withLock { recorded } }
        func probeHealth() async -> OMLXHealthStatus { .ready(loadedModels: ["mock"]) }
        func send(_ request: AIChatRequest) async throws -> AIChatResponse {
            lock.withLock { recorded.append(request) }
            return try handler(request)
        }
    }

    private func withTempDir(_ body: (URL) async throws -> Void) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("dealradar-poster-cutoff-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try await body(root)
    }

    private func makeQRImageData(payload: String, type: UTType) throws -> Data {
        let cgImg = try #require(QRCodeRenderer.generateCGImage(from: payload, dimension: 240))
        let out = NSMutableData()
        let dest = try #require(CGImageDestinationCreateWithData(out as CFMutableData, type.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, cgImg, nil)
        #expect(CGImageDestinationFinalize(dest))
        return out as Data
    }

    private func makeTwoQRImageData(leftPayload: String, rightPayload: String, type: UTType) throws -> Data {
        let left = try #require(QRCodeRenderer.generateCGImage(from: leftPayload, dimension: 200))
        let right = try #require(QRCodeRenderer.generateCGImage(from: rightPayload, dimension: 200))
        let width = 520
        let height = 280
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let ctx = try #require(CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.draw(left, in: CGRect(x: 30, y: 40, width: 200, height: 200))
        ctx.draw(right, in: CGRect(x: 290, y: 40, width: 200, height: 200))
        let combined = try #require(ctx.makeImage())
        let out = NSMutableData()
        let dest = try #require(CGImageDestinationCreateWithData(out as CFMutableData, type.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, combined, nil)
        #expect(CGImageDestinationFinalize(dest))
        return out as Data
    }

    private func makeChatDB(at url: URL, extraSQL: String) async throws -> DatabaseQueue {
        let queue = try DatabaseQueue(path: url.path)
        try await queue.write { db in
            try db.execute(sql: """
                CREATE TABLE message (ROWID INTEGER PRIMARY KEY, guid TEXT, handle_id INTEGER, text TEXT, attributedBody BLOB, date INTEGER, is_from_me INTEGER);
                CREATE TABLE handle (ROWID INTEGER PRIMARY KEY, id TEXT);
                CREATE TABLE message_attachment_join (message_id INTEGER, attachment_id INTEGER);
                CREATE TABLE attachment (ROWID INTEGER PRIMARY KEY, filename TEXT, mime_type TEXT);
                INSERT INTO handle VALUES (1, '95555');
                \(extraSQL)
            """)
        }
        return queue
    }

    // MARK: - Backfill vs Discovery/Favorites Campaign Cutoff Parity

    @Test("Backfill fit extraction and discovery visibility share exact exclusive campaign cutoff across timed and date-only deadlines")
    func testBackfillAndVisibilityShareCampaignCutoff() async throws {
        let cases: [(deadline: String, now: String, expectedActive: Bool)] = [
            ("2026-12-01", "2026-12-02T02:00:00Z", false),
            ("2026-12-01T18:00:00+08:00", "2026-12-02T02:00:00Z", false),
            ("2026-12-01T18:00:00+08:00", "2026-12-01T11:00:00Z", false),
            ("2026-12-01", "2026-12-01T15:59:30Z", true),
            ("2026-12-31", "2026-12-02T02:00:00Z", true),
            // Exact exclusive boundary instants
            ("2026-12-01T18:00:00+08:00", "2026-12-01T10:00:00Z", false),
            ("2026-12-01T18:00:00+08:00", "2026-12-01T09:59:59Z", true),
            ("2026-12-01", "2026-12-01T16:00:00Z", false),
            ("长期", "2026-12-02T02:00:00Z", true),
        ]

        try await withTempDir { root in
            let store = try AttachmentStore(libraryRoot: root)
            for (idx, item) in cases.enumerated() {
                let db = try DatabaseContainer(inMemory: true)
                let sources = SourceRepository(container: db)
                let offers = OfferRepository(container: db)
                let transport = RecordingTransport { req in
                    switch req.schemaName {
                    case "discover_offers":
                        return AIChatResponse(content: CoreJSON.encode([
                            DiscoverCard(
                                issuer: "招行",
                                title: "Coffee",
                                benefit: "立减10元",
                                category: .directDiscount,
                                audience: .all,
                                deadline: item.deadline
                            )
                        ]))
                    case "fit_predicate":
                        return AIChatResponse(content: CoreJSON.encode(FitPredicate()))
                    default:
                        return AIChatResponse(content: #"{"match":"NONE"}"#)
                    }
                }
                let src = try sources.captureSource(SourceRecord(
                    id: "s-\(idx)",
                    kind: .messages,
                    streamKey: "test",
                    receivedAt: "2026-11-20T01:00:00Z",
                    factStatus: .done,
                    rawText: "招行 Coffee"
                ))
                let pipe = PipelineOrchestrator(
                    offerRepository: offers,
                    sourceRepository: sources,
                    attachmentStore: store,
                    transport: transport
                )
                let asOf = try #require(ISO8601Timestamp.date(from: item.now))
                _ = try await pipe.processSource(src, priority: .live, now: asOf)

                // Pipeline never deletes ended offers; global search always retains them.
                var saved = try #require(try offers.fetchActiveOffers().first)
                #expect(OfferVisibility.includes(saved, scope: .global, holdings: [], catalogInitialized: true, now: asOf))

                saved.isFavorite = true
                let visibleInFavorites = OfferVisibility.includes(
                    saved,
                    scope: .favorites,
                    holdings: [],
                    catalogInitialized: true,
                    now: asOf
                )
                let fitCalls = transport.requests.filter { $0.schemaName == "fit_predicate" }.count
                #expect(visibleInFavorites == item.expectedActive, "visibility mismatch for deadline=\(item.deadline) now=\(item.now)")
                #expect(fitCalls == (item.expectedActive ? 1 : 0), "backfill fitCalls mismatch for deadline=\(item.deadline) now=\(item.now)")
            }
        }
    }

    @Test("Backfill cutoff honors campaign governing timezone on matched offers and keeps live extraction active")
    func testBackfillCutoffRespectsGoverningTimeZone() async throws {
        try await withTempDir { root in
            let store = try AttachmentStore(libraryRoot: root)
            let checks: [(now: String, expectedActive: Bool)] = [
                // 2026-12-01 23:59:30 EST (already Dec 2 12:59:30 in Asia/Shanghai) -> still active in America/New_York
                ("2026-12-02T04:59:30Z", true),
                // 2026-12-02 00:00:00 EST -> exact exclusive cutoff in America/New_York
                ("2026-12-02T05:00:00Z", false),
            ]
            for (idx, check) in checks.enumerated() {
                let db = try DatabaseContainer(inMemory: true)
                let sources = SourceRepository(container: db)
                let offers = OfferRepository(container: db)
                let seeded = try offers.insertOffer(OfferRecord(
                    id: "offer-ny-\(idx)",
                    issuer: "招行",
                    entityKeys: ["cmb"],
                    title: "北美消费返现",
                    benefit: "满100返10",
                    category: .directDiscount,
                    deadline: "2026-12-01",
                    planningRules: OfferPlanningRules(
                        dropSchedule: DropSchedule(cadence: .daily, hour: 10, minute: 0, timezone: "America/New_York")
                    ),
                    isFavorite: true,
                    publishedAt: "2026-11-25T10:00:00Z"
                ))
                let transport = RecordingTransport { req in
                    switch req.schemaName {
                    case "discover_offers":
                        return AIChatResponse(content: CoreJSON.encode([
                            DiscoverCard(
                                issuer: "招行",
                                title: "北美消费返现",
                                benefit: "满100返10",
                                category: .directDiscount,
                                audience: .all,
                                deadline: "2026-12-01"
                            )
                        ]))
                    case "match_enum":
                        return AIChatResponse(content: #"{"match":"A"}"#)
                    case "fit_predicate":
                        return AIChatResponse(content: CoreJSON.encode(FitPredicate()))
                    default:
                        return AIChatResponse(content: "{}")
                    }
                }
                let src = try sources.captureSource(SourceRecord(
                    id: "s-ny-\(idx)",
                    kind: .messages,
                    streamKey: "test",
                    receivedAt: "2026-11-26T01:00:00Z",
                    factStatus: .done,
                    rawText: "招行北美消费返现"
                ))
                let pipe = PipelineOrchestrator(
                    offerRepository: offers,
                    sourceRepository: sources,
                    attachmentStore: store,
                    transport: transport
                )
                let asOf = try #require(ISO8601Timestamp.date(from: check.now))
                _ = try await pipe.processSource(src, priority: .live, now: asOf)

                #expect(OfferVisibility.includes(seeded, scope: .favorites, holdings: [], catalogInitialized: true, now: asOf) == check.expectedActive)
                let fitCalls = transport.requests.filter { $0.schemaName == "fit_predicate" }.count
                #expect(fitCalls == (check.expectedActive ? 1 : 0))
            }
        }
    }

    // MARK: - Single QR Allocation/Dedup & Non-PNG Poster Reuse

    @Test("JPEG poster preserves raw original on disk, delivers identical PNG bytes to discovery and attribution, and keeps fallback QR codes isolated")
    func testJPEGPosterPreservesOriginalAndSharesPNGAcrossDiscoveryAndAttribution() async throws {
        try await withTempDir { root in
            let db = try DatabaseContainer(inMemory: true)
            let sources = SourceRepository(container: db)
            let offers = OfferRepository(container: db)
            let store = try AttachmentStore(libraryRoot: root)

            let payload1 = "https://promo.bank-demo.invalid/jpeg-coffee"
            let payload2 = "https://promo.bank-demo.invalid/jpeg-cinema"
            let jpeg1 = try makeQRImageData(payload: payload1, type: .jpeg)
            let jpeg2 = try makeQRImageData(payload: payload2, type: .jpeg)
            #expect(jpeg1.prefix(2).elementsEqual([0xFF, 0xD8]))

            let ref1 = try store.store(data: jpeg1, ext: "jpg", role: .poster, sourceId: "s-jpeg")
            let ref2 = try store.store(data: jpeg2, ext: "jpg", role: .poster, sourceId: "s-jpeg")

            // Pre-scan only poster 1 so poster 2 exercises fallback Vision scan without colliding with QR1.
            let preScanned = try VisionPosterAnalyzer.detectSquareQRCodes(in: jpeg1, assetHash: ref1.sha256)
            #expect(preScanned.map(\.id) == ["QR1"])

            let src = try sources.captureSource(SourceRecord(
                id: "s-jpeg",
                kind: .messages,
                streamKey: "demo",
                receivedAt: t1,
                factStatus: .done,
                rawText: "",
                blocks: [SourceBlock(id: "B1", author: "bank", text: "")],
                visionCodes: preScanned,
                assetHashes: [ref1.filename, ref2.filename]
            ))

            let transport = RecordingTransport { req in
                switch req.schemaName {
                case "discover_offers":
                    guard case .multimodalImageAndText(_, let text, _) = req.userContent else {
                        return AIChatResponse(content: "[]")
                    }
                    if text.contains(ref1.filename) {
                        return AIChatResponse(content: CoreJSON.encode([
                            DiscoverCard(issuer: "招行", title: "Coffee", benefit: "立减10元", category: .directDiscount, audience: .all)
                        ]))
                    }
                    return AIChatResponse(content: CoreJSON.encode([
                        DiscoverCard(issuer: "招行", title: "Cinema", benefit: "立减20元", category: .directDiscount, audience: .all)
                    ]))
                case "poster_qr_attribution":
                    guard case .multimodalImageAndText(_, let text, _) = req.userContent else {
                        throw OMLXClientError.decodeFailed("missing_image")
                    }
                    if text.contains("QR1") && !text.contains("QR2") {
                        return AIChatResponse(content: #"{"offers":["Coffee"],"qrEntries":[{"qrId":"QR1","purpose":"enrollment","ownerOffer":"Coffee","isPrimaryAction":true}]}"#)
                    }
                    #expect(text.contains("QR2") && !text.contains("QR1"))
                    return AIChatResponse(content: #"{"offers":["Cinema"],"qrEntries":[{"qrId":"QR2","purpose":"claim","ownerOffer":"Cinema","isPrimaryAction":true}]}"#)
                case "fit_predicate":
                    return AIChatResponse(content: CoreJSON.encode(FitPredicate()))
                default:
                    return AIChatResponse(content: #"{"match":"NONE"}"#)
                }
            }

            let pipe = PipelineOrchestrator(
                offerRepository: offers,
                sourceRepository: sources,
                attachmentStore: store,
                transport: transport
            )
            _ = try await pipe.processSource(src)

            // Raw JPEG originals remain untouched on disk.
            #expect(try store.readData(for: ref1) == jpeg1)
            #expect(try store.readData(for: ref2) == jpeg2)

            let discoverImages: [(String, String)] = transport.requests
                .filter { $0.schemaName == "discover_offers" }
                .compactMap { if case .multimodalImageAndText(let b64, _, let mime) = $0.userContent { return (b64, mime) } else { return nil } }
            let attrImages: [(String, String)] = transport.requests
                .filter { $0.schemaName == "poster_qr_attribution" }
                .compactMap { if case .multimodalImageAndText(let b64, _, let mime) = $0.userContent { return (b64, mime) } else { return nil } }

            #expect(discoverImages.count == 2 && attrImages.count == 2)
            #expect(discoverImages.map(\.0) == attrImages.map(\.0))
            for (b64, mime) in discoverImages {
                #expect(mime == "image/jpeg")
                let decoded = try #require(Data(base64Encoded: b64))
                #expect(VisionPosterAnalyzer.isJPEGData(decoded))
            }

            let saved = try offers.fetchActiveOffers()
            #expect(saved.first { $0.title == "Coffee" }?.entries.map(\.value) == [payload1])
            #expect(saved.first { $0.title == "Cinema" }?.entries.map(\.value) == [payload2])
        }
    }

    @Test("Multi-attachment capture and delayed retry allocate collision-free QR IDs and deduplicate repeated scans")
    func testMultiAttachmentCaptureAndDelayedRetryQRAllocationAndDedup() async throws {
        try await withTempDir { root in
            let chatURL = root.appendingPathComponent("chat.sqlite")
            let p1URL = root.appendingPathComponent("p1.png")
            let p2URL = root.appendingPathComponent("p2.jpg")
            let p3URL = root.appendingPathComponent("p3.png")

            let url1 = "https://promo.bank-demo.invalid/qr-1"
            let url2a = "https://promo.bank-demo.invalid/qr-2a"
            let url2b = "https://promo.bank-demo.invalid/qr-2b"
            let url3 = "https://promo.bank-demo.invalid/qr-3"

            // Only p1 exists during initial capture; p2 (2 QRs) and p3 (1 QR) arrive later.
            try makeQRImageData(payload: url1, type: .png).write(to: p1URL)

            let e1 = p1URL.path.replacingOccurrences(of: "'", with: "''")
            let e2 = p2URL.path.replacingOccurrences(of: "'", with: "''")
            let e3 = p3URL.path.replacingOccurrences(of: "'", with: "''")
            _ = try await makeChatDB(at: chatURL, extraSQL: """
                INSERT INTO message VALUES (10, 'guid-multi-late', 1, '三张海报活动', NULL, 787000000000000000, 0);
                INSERT INTO attachment VALUES
                    (1, '\(e1)', 'image/png'),
                    (2, '\(e2)', 'image/jpeg'),
                    (3, '\(e3)', 'image/png');
                INSERT INTO message_attachment_join VALUES (10, 1), (10, 2), (10, 3);
            """)

            let db = try DatabaseContainer(inMemory: true)
            let sources = SourceRepository(container: db)
            let store = try AttachmentStore(libraryRoot: root.appendingPathComponent("store"))
            let adapter = MessagesAdapter(chatDBURL: chatURL, sourceRepository: sources, attachmentStore: store)

            try sources.writeCursor(key: LocalKVKey.streamLiveCursor(adapter.streamKey), value: 0)
            let initial = try #require((try await adapter.pollLive(limit: 10)).capturedSources.first)
            #expect(initial.attachmentRetryAttempts == 1)
            #expect(initial.assetHashes.count == 1)
            #expect(initial.visionCodes.map(\.id) == ["QR1"])
            #expect(initial.visionCodes.map(\.payload) == [url1])

            // Materialize p2 (2 QRs) and p3 (1 QR) together on retry.
            try makeTwoQRImageData(leftPayload: url2a, rightPayload: url2b, type: .jpeg).write(to: p2URL)
            try makeQRImageData(payload: url3, type: .png).write(to: p3URL)
            #expect(try adapter.retryPendingAttachments() == 1)

            let updated = try #require(try await db.writer.read { try SourceRecord.fetchOne($0, key: initial.id) })
            #expect(updated.revision == 2)
            #expect(updated.attachmentRetryAttempts == 0)
            #expect(updated.assetHashes.count == 3)
            #expect(updated.visionCodes.map(\.id) == ["QR1", "QR2", "QR3", "QR4"])
            #expect(Set(updated.visionCodes.map(\.payload)) == Set([url1, url2a, url2b, url3]))
            #expect(updated.visionCodes.allSatisfy { ($0.assetHash ?? "").isEmpty == false })

            // Re-submitting duplicate codes must not duplicate regions or bump revision.
            let idempotent = try sources.updateAttachmentRetry(
                sourceId: updated.id,
                materializedHashes: updated.assetHashes,
                visionCodes: updated.visionCodes.map {
                    VisionCodeRegion(id: "QR1", kind: $0.kind, payload: $0.payload, bbox: $0.bbox, assetHash: $0.assetHash)
                },
                stillMissing: false
            )
            #expect(idempotent.revision == updated.revision)
            #expect(idempotent.visionCodes == updated.visionCodes)
        }
    }

    @Test("VisionCodeRegion.merging deduplicates per asset, preserves cross-asset isolation, and enforces unambiguous ownership")
    func testVisionCodeRegionCanonicalMergingAndOwnership() {
        let existing = [
            VisionCodeRegion(id: "QR1", payload: "https://example.invalid/a", bbox: [0, 0, 0.2, 0.2], assetHash: "hashA"),
            VisionCodeRegion(id: "QR3", payload: "https://example.invalid/b", bbox: [0.5, 0, 0.2, 0.2], assetHash: "hashA"),
        ]
        let incoming = [
            // Duplicate of QR1 with different incoming id and uppercase assetHash -> must be deduped.
            VisionCodeRegion(id: "QR9", payload: "https://example.invalid/a", bbox: [0, 0, 0.2, 0.2], assetHash: "HASHA"),
            // Same payload & bbox on a DIFFERENT poster -> must be kept as a distinct collision-free ID.
            VisionCodeRegion(id: "QR1", payload: "https://example.invalid/a", bbox: [0, 0, 0.2, 0.2], assetHash: "hashB"),
            // Empty ID -> allocated next sequential ID without colliding with QR3 or QR4.
            VisionCodeRegion(id: "", payload: "https://example.invalid/c", bbox: [0.1, 0.1, 0.2, 0.2], assetHash: "hashB"),
        ]
        let merged = VisionCodeRegion.merging(existing, with: incoming)
        #expect(merged.map(\.id) == ["QR1", "QR3", "QR4", "QR5"])
        #expect(merged[2].assetHash == "hashB" && merged[3].assetHash == "hashB")

        let anchored = VisionCodeRegion(id: "QR1", payload: "https://example.invalid/a", bbox: [0, 0, 0.2, 0.2], assetHash: "HashA")
        let filenameAnchored = VisionCodeRegion(id: "QR2", payload: "https://example.invalid/b", bbox: [0, 0, 0.2, 0.2], assetHash: "hasha.jpg")
        let unanchored = VisionCodeRegion(id: "QR3", payload: "https://example.invalid/c", bbox: [0, 0, 0.2, 0.2], assetHash: nil)

        #expect(anchored.belongsToAsset(hash: "hasha", filename: "hasha.jpg", allowUnanchoredFallback: false))
        #expect(!anchored.belongsToAsset(hash: "hashb", filename: "hashb.jpg", allowUnanchoredFallback: true))
        #expect(filenameAnchored.belongsToAsset(hash: "hasha", filename: "hasha.jpg", allowUnanchoredFallback: false))
        #expect(unanchored.belongsToAsset(hash: "hasha", filename: "hasha.jpg", allowUnanchoredFallback: true))
        #expect(!unanchored.belongsToAsset(hash: "hasha", filename: "hasha.jpg", allowUnanchoredFallback: false))
    }

    @Test("DiscoverCodec and VisionPosterAnalyzer pass through compact JPEG bytes and reuse PosterImageMaterial")
    func testPosterPNGReuseAcrossDiscoveryAndAttribution() async throws {
        let rawJPEG = try makeQRImageData(payload: "https://example.invalid/reuse", type: .jpeg)
        let poster = PosterImageMaterial(assetHash: "p-reuse", filename: "p-reuse.jpg", imageData: rawJPEG)
        #expect(VisionPosterAnalyzer.isJPEGData(poster.imageData))
        #expect(poster.mimeType == "image/jpeg")
        #expect(poster.imageData == rawJPEG)
        let expectedBase64 = poster.imageData.base64EncodedString()

        let transport = RecordingTransport { req in
            switch req.schemaName {
            case "discover_offers":
                return AIChatResponse(content: CoreJSON.encode([
                    DiscoverCard(issuer: "招行", title: "Coffee", benefit: "立减10元", category: .directDiscount, audience: .all)
                ]))
            case "poster_qr_attribution":
                return AIChatResponse(content: #"{"offers":["Coffee"],"qrEntries":[{"qrId":"QR1","purpose":"enrollment","ownerOffer":"Coffee","isPrimaryAction":true}]}"#)
            default:
                return AIChatResponse(content: "{}")
            }
        }

        let src = SourceRecord(id: "s-reuse", kind: .messages, streamKey: "demo", receivedAt: t1, rawText: "")
        _ = try await DiscoverCodec.discover(source: src, posterImages: [poster], transport: transport)
        _ = try await VisionPosterAnalyzer.attributePosterCodes(
            poster: poster,
            visionCodes: [VisionCodeRegion(id: "QR1", payload: "https://example.invalid/reuse", bbox: [0, 0, 0.2, 0.2], assetHash: "p-reuse")],
            transport: transport
        )

        #expect(transport.requests.count == 2)
        for req in transport.requests {
            guard case .multimodalImageAndText(let b64, _, let mime) = req.userContent else {
                Issue.record("Expected multimodal image payload")
                continue
            }
            #expect(mime == "image/jpeg")
            #expect(b64 == expectedBase64)
        }
    }

    @Test("Fit extraction is skipped for already-ended offers while OfferVisibility.hasEnded reports ended")
    func testEndedOffersSkipFitExtraction() async throws {
        try await withTempDir { root in
            let db = try DatabaseContainer(inMemory: true)
            let sources = SourceRepository(container: db)
            let offers = OfferRepository(container: db)
            let store = try AttachmentStore(libraryRoot: root)
            let transport = RecordingTransport { req in
                switch req.schemaName {
                case "discover_offers":
                    return AIChatResponse(content: CoreJSON.encode([
                        DiscoverCard(issuer: "招行", title: "Coffee", benefit: "10", category: .directDiscount, audience: .all, deadline: "2026-12-01T18:00:00+08:00")
                    ]))
                case "fit_predicate":
                    return AIChatResponse(content: CoreJSON.encode(FitPredicate()))
                default:
                    return AIChatResponse(content: #"{"match":"NONE"}"#)
                }
            }
            let src = try sources.captureSource(SourceRecord(
                id: "s-live-expired",
                kind: .messages,
                streamKey: "test",
                receivedAt: "2026-11-20T01:00:00Z",
                factStatus: .done,
                rawText: "招行 Coffee"
            ))
            let pipe = PipelineOrchestrator(
                offerRepository: offers,
                sourceRepository: sources,
                attachmentStore: store,
                transport: transport
            )
            let asOf = try #require(ISO8601Timestamp.date(from: "2026-12-02T02:00:00Z"))
            _ = try await pipe.processSource(src, priority: .live, now: asOf)

            let saved = try #require(try offers.fetchActiveOffers().first)
            #expect(OfferVisibility.hasEnded(saved, now: asOf))
            #expect(transport.requests.filter { $0.schemaName == "fit_predicate" }.count == 0)
        }
    }

    @Test("WxDBAdapter idle poll skips unchanged KV write and settles quiet rooms to exact cursor")
    func testWxDBIdlePollSkipsUnchangedKVWriteAndSettlesToExactCursor() async throws {
        let db = try DatabaseContainer(inMemory: true)
        let sources = SourceRepository(container: db)
        let room = WxDBRoomSelection(roomId: "room-quiet@chatroom", title: "静默群", kind: .group)
        let cfg = WxDBConfig(baseURL: URL(string: "http://127.0.0.1:9999")!, apiToken: "tok", selectedRooms: [room])
        let seedTs: Int64 = 1_700_000_000

        final class QueryRecorder: WxDBHTTPTransport, @unchecked Sendable {
            let lock = NSLock()
            var queries: [[String: String]] = []
            var currentNow: Date
            let firstResponse: Data
            init(firstResponse: Data, initialNow: Date) {
                self.firstResponse = firstResponse
                self.currentNow = initialNow
            }

            func perform(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
                let items = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
                let dict = Dictionary(uniqueKeysWithValues: items.compactMap { item in
                    item.value.map { (item.name, $0) }
                })
                let callIndex = lock.withLock { () -> Int in
                    queries.append(dict)
                    return queries.count
                }
                let resp = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (callIndex == 1 ? firstResponse : Data("[]".utf8), resp)
            }
        }

        let seedRowJSON = Data("""
        [{
          "id": 42, "msg_key": "m-seed-42", "room_id": "room-quiet@chatroom",
          "sender": "wxid_1", "sender_name": "群友", "sent_ts": \(seedTs),
          "sort_seq": 7, "recalled": false, "text": "招行周五满100减20",
          "attachments": [], "reply_preview": null, "articles": null, "link_url": null
        }]
        """.utf8)
        let recorder = QueryRecorder(
            firstResponse: seedRowJSON,
            initialNow: Date(timeIntervalSince1970: TimeInterval(seedTs + 3_600))
        )
        let adapter = WxDBAdapter(
            config: cfg,
            sourceRepository: sources,
            transport: recorder,
            nowProvider: { recorder.lock.withLock { recorder.currentNow } }
        )

        // Poll 1: seeds live cursor on first contact.
        let p1 = try await adapter.pollLive(limit: 50)
        #expect(p1.capturedSources.count == 1)
        let cursorKey = "wxdb:\(room.roomId):live_cursor"
        let seededUpdatedAt = try await db.writer.read { db in
            try String.fetchOne(db, sql: "SELECT updated_at FROM local_kv WHERE key = ?", arguments: [cursorKey])
        }
        #expect(seededUpdatedAt != nil)

        // Advance clock so any redundant KV write would produce a distinct `updated_at`.
        recorder.lock.withLock { recorder.currentNow = Date(timeIntervalSince1970: TimeInterval(seedTs + 7_200)) }

        // Poll 2: first idle poll past 5-min window runs rewind once, skips KV write, and settles cursor.
        _ = try await adapter.pollLive(limit: 50)
        // Poll 3: subsequent idle poll uses exact cursor `(after_ts, after_seq, after_id)`.
        _ = try await adapter.pollLive(limit: 50)

        let captured = recorder.lock.withLock { recorder.queries }
        #expect(captured.count == 3)
        #expect(captured[1]["after_ts"] == String(seedTs - 300))
        #expect(captured[2]["after_ts"] == String(seedTs))
        #expect(captured[2]["after_seq"] == "7")
        #expect(captured[2]["after_id"] == "42")

        let afterIdleUpdatedAt = try await db.writer.read { db in
            try String.fetchOne(db, sql: "SELECT updated_at FROM local_kv WHERE key = ?", arguments: [cursorKey])
        }
        #expect(afterIdleUpdatedAt == seededUpdatedAt)
    }

    @Test("Oversized PNG poster downscales to compact JPEG within maxVLMPosterLongEdge")
    func testOversizedPNGDownscalesToCompactJPEGForVLM() throws {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let ctx = try #require(CGContext(
            data: nil, width: 2400, height: 1200, bitsPerComponent: 8, bytesPerRow: 0,
            space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        ctx.setFillColor(red: 0.9, green: 0.95, blue: 1.0, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: 2400, height: 1200))
        let img = try #require(ctx.makeImage())
        let pngOut = NSMutableData()
        let dest = try #require(CGImageDestinationCreateWithData(pngOut as CFMutableData, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, img, nil)
        #expect(CGImageDestinationFinalize(dest))

        let poster = PosterImageMaterial(assetHash: "big-png", filename: "big.png", imageData: pngOut as Data)
        #expect(poster.mimeType == "image/jpeg")
        #expect(VisionPosterAnalyzer.isJPEGData(poster.imageData))
        let dims = try #require(VisionPosterAnalyzer.pixelDimensions(of: poster.imageData))
        #expect(max(dims.width, dims.height) <= VisionPosterAnalyzer.maxVLMPosterLongEdge)
    }
}
