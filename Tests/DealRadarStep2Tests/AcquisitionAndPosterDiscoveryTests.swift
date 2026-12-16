import CoreGraphics
import DealRadarAI
import DealRadarCore
import DealRadarMacEngine
import Foundation
import GRDB
import ImageIO
import Testing
import UniformTypeIdentifiers

@Suite("Acquisition cursors & poster discovery regression")
struct AcquisitionAndPosterDiscoveryTests {
    private let t1 = "2026-12-18T10:00:00Z"

    private final class RecordingTransport: AIInferenceTransport, @unchecked Sendable {
        private let lock = NSLock()
        private let handler: @Sendable (AIChatRequest) throws -> AIChatResponse
        private var recorded: [AIChatRequest] = []

        init(handler: @escaping @Sendable (AIChatRequest) throws -> AIChatResponse) { self.handler = handler }
        var requests: [AIChatRequest] { lock.withLock { recorded } }
        func probeHealth() async -> OMLXHealthStatus { .ready(loadedModels: ["mock"]) }
        func send(_ request: AIChatRequest) async throws -> AIChatResponse {
            lock.withLock { recorded.append(request) }
            return try handler(request)
        }
    }

    private struct Harness {
        let db: DatabaseContainer
        let offers: OfferRepository
        let sources: SourceRepository
        let store: AttachmentStore

        init(root: URL) throws {
            db = try DatabaseContainer(inMemory: true)
            offers = OfferRepository(container: db)
            sources = SourceRepository(container: db)
            store = try AttachmentStore(libraryRoot: root)
        }

        func pipeline(_ transport: any AIInferenceTransport) -> PipelineOrchestrator {
            PipelineOrchestrator(
                offerRepository: offers,
                sourceRepository: sources,
                attachmentStore: store,
                transport: transport
            )
        }

        func fetchSource(_ id: String) async throws -> SourceRecord {
            try #require(try await db.writer.read { try SourceRecord.fetchOne($0, key: id) })
        }
    }

    private func withTempDir(_ body: (URL) async throws -> Void) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("dealradar-acq-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try await body(root)
    }

    private func makeChatDB(at url: URL, extraSQL: String = "") async throws -> DatabaseQueue {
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

    private func makeQRPNGData(payload: String) throws -> Data {
        let cgImg = try #require(QRCodeRenderer.generateCGImage(from: payload, dimension: 240))
        let out = NSMutableData()
        let dest = try #require(CGImageDestinationCreateWithData(out as CFMutableData, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, cgImg, nil)
        #expect(CGImageDestinationFinalize(dest))
        return out as Data
    }

    private func card(_ title: String, benefit: String = "立减10元", issuer: String = "招行") -> DiscoverCard {
        DiscoverCard(issuer: issuer, title: title, benefit: benefit, category: .directDiscount, audience: .all)
    }

    // MARK: - Issue 12: Atomic Cursor Initialization & Missing Backfill Cursor Recovery

    @Test("Interrupted first-launch cursor initialization rolls back atomically and repairs missing backfill cursor")
    func testAtomicCursorInitializationAndMissingBackfillRecovery() async throws {
        try await withTempDir { root in
            let chatURL = root.appendingPathComponent("chat.sqlite")
            let appURL = root.appendingPathComponent("app.sqlite")
            let fixture = try await makeChatDB(at: chatURL, extraSQL: """
                INSERT INTO message VALUES
                    (1, 'M1', 1, 'First', NULL, 700000000, 0),
                    (2, 'M2', 1, 'Second', NULL, 700000001, 0),
                    (3, 'M3', 1, 'Outgoing', NULL, 700000002, 1);
            """)
            let store = try AttachmentStore(libraryRoot: root)

            // 1. Fault on backfill cursor write must roll back live cursor write too.
            do {
                let db = try DatabaseContainer(databaseURL: appURL)
                let sources = SourceRepository(container: db)
                let adapter = MessagesAdapter(chatDBURL: chatURL, sourceRepository: sources, attachmentStore: store)
                try await db.writer.write { db in
                    try db.execute(sql: """
                        CREATE TRIGGER halt_backfill BEFORE INSERT ON local_kv
                        WHEN NEW.key LIKE 'cursor:backfill:%'
                        BEGIN SELECT RAISE(ABORT, 'fixture: backfill cursor write failed'); END;
                    """)
                }
                #expect(throws: DatabaseError.self) { try adapter.initializeCursorsIfNeeded() }
                #expect(try sources.readCursor(key: LocalKVKey.streamLiveCursor(adapter.streamKey)) == nil)
                #expect(try sources.readCursor(key: LocalKVKey.streamBackfillCursor(adapter.streamKey)) == nil)
                try await db.writer.write { try $0.execute(sql: "DROP TRIGGER halt_backfill") }
            }

            let reopened = try DatabaseContainer(databaseURL: appURL)
            let sources = SourceRepository(container: reopened)
            let adapter = MessagesAdapter(chatDBURL: chatURL, sourceRepository: sources, attachmentStore: store)
            try await fixture.write { try $0.execute(sql: "INSERT INTO message VALUES (4, 'M4', 1, 'Third', NULL, 700000003, 0)") }

            let hist = try await adapter.stepBackfill(pageSize: 10)
            let live = try await adapter.pollLive(limit: 10)
            let retry = try await adapter.stepBackfill(pageSize: 10)
            #expect(Set((hist.capturedSources + live.capturedSources).map(\.rawText)) == Set(["First", "Second", "Third"]))
            #expect(hist.reachedEnd && retry.capturedSources.isEmpty)
            #expect(try sources.readCursor(key: LocalKVKey.streamBackfillCursor(adapter.streamKey)) == 0)

            // 2. Partial pre-existing state (live=3, backfill=nil) must repair history instead of returning reachedEnd.
            let memSources = SourceRepository(container: try DatabaseContainer(inMemory: true))
            let repairAdapter = MessagesAdapter(chatDBURL: chatURL, sourceRepository: memSources, attachmentStore: store)
            try memSources.writeCursor(key: LocalKVKey.streamLiveCursor(repairAdapter.streamKey), value: 3)
            let repairedHist = try await repairAdapter.stepBackfill(pageSize: 10)
            let repairedLive = try await repairAdapter.pollLive(limit: 10)
            #expect(repairedHist.capturedSources.map(\.rawText) == ["Second", "First"])
            #expect(repairedLive.capturedSources.map(\.rawText) == ["Third"])
            #expect(try memSources.readCursor(key: LocalKVKey.streamBackfillCursor(repairAdapter.streamKey)) == 0)
        }
    }

    // MARK: - Issue 13: Per-Offer Poster QR Attribution & Zero Fabrication

    @Test("Multi-offer poster scopes QR entries per offer and never fabricates on ambiguity, conflict, or error")
    func testPerOfferPosterQRAttributionAndNoFabrication() async throws {
        try await withTempDir { root in
            // 1. Clean 2-offer attribution: Coffee -> QR1 (enrollment), Cinema -> QR2 (claim).
            let h1 = try Harness(root: root.appendingPathComponent("scoped"))
            try Data("fixture-poster".utf8).write(to: h1.store.fileURL(sha256: "poster", ext: "png"))
            let scopedTransport = RecordingTransport { req in
                switch req.schemaName {
                case "discover_offers":
                    return AIChatResponse(content: CoreJSON.encode([self.card("Coffee"), self.card("Cinema", benefit: "立减20元")]))
                case "poster_qr_attribution":
                    return AIChatResponse(content: #"{"offers":["Coffee","Cinema"],"qrEntries":[{"qrId":"QR1","purpose":"enrollment","ownerOffer":"Coffee","isPrimaryAction":true},{"qrId":"QR2","purpose":"claim","ownerOffer":"Cinema","isPrimaryAction":true}]}"#)
                case "fit_predicate":
                    return AIChatResponse(content: #"{"clauses":[],"exclusions":[],"hasUnmodeledCondition":false}"#)
                default:
                    return AIChatResponse(content: #"{"match":"NONE"}"#)
                }
            }
            let src1 = try h1.sources.captureSource(SourceRecord(
                id: "s-scoped", kind: .messages, streamKey: "demo", receivedAt: t1, factStatus: .done,
                rawText: "Coffee 和 Cinema 活动", blocks: [SourceBlock(id: "B1", author: "bank", text: "Coffee 和 Cinema 活动")],
                visionCodes: [
                    VisionCodeRegion(id: "QR1", payload: "https://example.invalid/QR1", bbox: [0, 0, 0.2, 0.2], assetHash: "poster"),
                    VisionCodeRegion(id: "QR2", payload: "https://example.invalid/QR2", bbox: [0.5, 0, 0.2, 0.2], assetHash: "poster"),
                ],
                assetHashes: ["poster.png"]
            ))
            _ = try await h1.pipeline(scopedTransport).processSource(src1)
            let offers = try h1.offers.fetchActiveOffers().sorted { $0.title < $1.title }
            #expect(offers.map(\.title) == ["Cinema", "Coffee"])
            #expect(offers[0].entries.map { "\($0.value):\($0.purpose.rawValue)" } == ["https://example.invalid/QR2:claim"])
            #expect(offers[1].entries.map { "\($0.value):\($0.purpose.rawValue)" } == ["https://example.invalid/QR1:enrollment"])

            // 2. Contradictory duplicates & hallucinated QR IDs are rejected by VisionPosterAnalyzer.
            let badSanitizer = RecordingTransport { _ in
                AIChatResponse(content: #"{"offers":["周五咖啡"],"qrEntries":[{"qrId":"QR1","purpose":"enrollment","ownerOffer":"周五咖啡","isPrimaryAction":true},{"qrId":"QR1","purpose":"claim","ownerOffer":"周六咖啡","isPrimaryAction":true},{"qrId":"QR99","purpose":"enrollment","ownerOffer":"周五咖啡","isPrimaryAction":true}]}"#)
            }
            let sanitized = try await VisionPosterAnalyzer.attributePosterCodes(
                poster: .init(assetHash: "mock", filename: "mock.png", imageData: Data("mock".utf8)),
                visionCodes: [VisionCodeRegion(id: "QR1", payload: "https://example.invalid/1", bbox: [0, 0, 0.2, 0.2], assetHash: "p")],
                transport: badSanitizer
            )
            #expect(sanitized.qrEntries.isEmpty)

            // 3. Ambiguous ("咖啡"), bare bank ("招行"), unmatched ("贵宾厅"), NONE, or transport error -> 0 entries.
            for simulateError in [false, true] {
                let h = try Harness(root: root.appendingPathComponent("nofab-\(simulateError)"))
                try Data("mock-poster".utf8).write(to: h.store.fileURL(sha256: "p1", ext: "png"))
                let tr = RecordingTransport { req in
                    switch req.schemaName {
                    case "discover_offers":
                        return AIChatResponse(content: CoreJSON.encode([self.card("周五咖啡"), self.card("周六咖啡", benefit: "满20减8")]))
                    case "poster_qr_attribution":
                        if simulateError { throw OMLXClientError.networkError("offline") }
                        return AIChatResponse(content: #"{"offers":["周五咖啡","周六咖啡"],"qrEntries":[{"qrId":"QR1","purpose":"enrollment","ownerOffer":"咖啡","isPrimaryAction":true},{"qrId":"QR2","purpose":"claim","ownerOffer":"招行","isPrimaryAction":true},{"qrId":"QR3","purpose":"enrollment","ownerOffer":"贵宾厅","isPrimaryAction":true},{"qrId":"QR4","purpose":"enrollment","ownerOffer":"NONE","isPrimaryAction":false}]}"#)
                    case "fit_predicate":
                        return AIChatResponse(content: #"{"clauses":[],"exclusions":[],"hasUnmodeledCondition":false}"#)
                    default:
                        return AIChatResponse(content: #"{"match":"NONE"}"#)
                    }
                }
                let s = try h.sources.captureSource(SourceRecord(
                    id: "s-\(simulateError)", kind: .messages, streamKey: "demo", receivedAt: t1, factStatus: .done,
                    rawText: "招行咖啡海报", blocks: [SourceBlock(id: "B1", author: "bank", text: "招行咖啡海报")],
                    visionCodes: (1...4).map {
                        VisionCodeRegion(id: "QR\($0)", payload: "https://example.invalid/\($0)", bbox: [0, 0, 0.2, 0.2], assetHash: "p1")
                    },
                    assetHashes: ["p1.png"]
                ))
                _ = try await h.pipeline(tr).processSource(s)
                let saved = try h.offers.fetchActiveOffers()
                #expect(saved.count == 2)
                #expect(saved.allSatisfy { $0.entries.isEmpty && $0.attachments.map(\.filename) == ["p1.png"] })
            }
        }
    }

    // MARK: - Issue 27: Image-Only, Delayed Attachment Retry, Multi-Image & Explicit Gaps

    @Test("Image-only and multi-image sources deliver every poster to DiscoverCodec and pair each image only with its own QR codes")
    func testImageOnlyAndMultiImageDiscovery() async throws {
        try await withTempDir { root in
            // 1. Pure image (no QR and with QR): DiscoverCodec only succeeds if multimodal bytes are delivered.
            let p1Bytes = Data("poster-one".utf8), p2Bytes = Data("poster-two".utf8)
            let p1B64 = p1Bytes.base64EncodedString(), p2B64 = p2Bytes.base64EncodedString()

            for hasQR in [false, true] {
                let h = try Harness(root: root.appendingPathComponent("img-\(hasQR)"))
                try p1Bytes.write(to: h.store.fileURL(sha256: "p1", ext: "png"))
                let tr = RecordingTransport { req in
                    switch req.schemaName {
                    case "discover_offers":
                        if case .multimodalImageAndText(let b64, _) = req.userContent, b64 == p1B64 {
                            return AIChatResponse(content: CoreJSON.encode([self.card("Coffee")]))
                        }
                        return AIChatResponse(content: "[]")
                    case "poster_qr_attribution":
                        return AIChatResponse(content: #"{"offers":["Coffee"],"qrEntries":[{"qrId":"QR1","purpose":"enrollment","ownerOffer":"Coffee","isPrimaryAction":true}]}"#)
                    case "fit_predicate":
                        return AIChatResponse(content: #"{"clauses":[],"exclusions":[],"hasUnmodeledCondition":false}"#)
                    default:
                        return AIChatResponse(content: #"{"match":"NONE"}"#)
                    }
                }
                let src = try h.sources.captureSource(SourceRecord(
                    id: "s-img", kind: .messages, streamKey: "demo", receivedAt: t1, factStatus: .done,
                    rawText: "", blocks: [SourceBlock(id: "B1", author: "bank", text: "")],
                    visionCodes: hasQR ? [VisionCodeRegion(id: "QR1", payload: "https://example.invalid/pass", bbox: [0, 0, 0.2, 0.2], assetHash: "p1")] : [],
                    assetHashes: ["p1.png"]
                ))
                let out = try await h.pipeline(tr).processSource(src)
                #expect(out.discoveredOfferIds.count == 1)
                let saved = try #require(try h.offers.fetchActiveOffers().first)
                #expect(saved.entries.map(\.value) == (hasQR ? ["https://example.invalid/pass"] : []))
            }

            // 2. Multi-image: both images sent to discover_offers; each poster_qr_attribution gets only its own QR code.
            let hm = try Harness(root: root.appendingPathComponent("multi"))
            try p1Bytes.write(to: hm.store.fileURL(sha256: "p1", ext: "png"))
            try p2Bytes.write(to: hm.store.fileURL(sha256: "p2", ext: "png"))
            let multiTr = RecordingTransport { req in
                switch req.schemaName {
                case "discover_offers":
                    guard case .multimodalImageAndText(let b64, _) = req.userContent else { return AIChatResponse(content: "[]") }
                    if b64 == p1B64 { return AIChatResponse(content: CoreJSON.encode([self.card("Coffee")])) }
                    if b64 == p2B64 { return AIChatResponse(content: CoreJSON.encode([self.card("Cinema", benefit: "满50减20")])) }
                    return AIChatResponse(content: "[]")
                case "poster_qr_attribution":
                    guard case .multimodalImageAndText(let b64, let text) = req.userContent else {
                        throw OMLXClientError.decodeFailed("expected_multimodal")
                    }
                    if b64 == p1B64 {
                        #expect(text.contains("QR1") && !text.contains("QR2"))
                        return AIChatResponse(content: #"{"offers":["Coffee"],"qrEntries":[{"qrId":"QR1","purpose":"enrollment","ownerOffer":"Coffee","isPrimaryAction":true}]}"#)
                    }
                    #expect(b64 == p2B64 && text.contains("QR2") && !text.contains("QR1"))
                    return AIChatResponse(content: #"{"offers":["Cinema"],"qrEntries":[{"qrId":"QR2","purpose":"claim","ownerOffer":"Cinema","isPrimaryAction":true}]}"#)
                case "fit_predicate":
                    return AIChatResponse(content: #"{"clauses":[],"exclusions":[],"hasUnmodeledCondition":false}"#)
                default:
                    return AIChatResponse(content: #"{"match":"NONE"}"#)
                }
            }
            let multiSrc = try hm.sources.captureSource(SourceRecord(
                id: "s-multi", kind: .messages, streamKey: "demo", receivedAt: t1, factStatus: .done,
                rawText: "", blocks: [SourceBlock(id: "B1", author: "bank", text: "")],
                visionCodes: [
                    VisionCodeRegion(id: "QR1", payload: "https://example.invalid/p1", bbox: [0, 0, 0.2, 0.2], assetHash: "p1"),
                    VisionCodeRegion(id: "QR2", payload: "https://example.invalid/p2", bbox: [0, 0, 0.2, 0.2], assetHash: "p2"),
                    // Nil assetHash in multi-image source must be ignored rather than guessed onto an image.
                    VisionCodeRegion(id: "QR3", payload: "https://example.invalid/unanchored", bbox: [0, 0, 0.2, 0.2], assetHash: nil),
                ],
                assetHashes: ["p1.png", "p2.png"]
            ))
            let multiOut = try await hm.pipeline(multiTr).processSource(multiSrc)
            #expect(multiOut.discoveredOfferIds.count == 2)
            #expect(multiTr.requests.filter { $0.schemaName == "discover_offers" }.count == 2)
            #expect(multiTr.requests.filter { $0.schemaName == "poster_qr_attribution" }.count == 2)
            let multiOffers = try hm.offers.fetchActiveOffers()
            #expect(multiOffers.first { $0.title == "Coffee" }?.entries.map(\.value) == ["https://example.invalid/p1"])
            #expect(multiOffers.first { $0.title == "Cinema" }?.entries.map(\.value) == ["https://example.invalid/p2"])
        }
    }

    @Test("Delayed attachment retry runs Vision QR detection and explicit gaps prevent silent done status")
    func testDelayedRetryVisionQRAndExplicitDiscoveryGaps() async throws {
        try await withTempDir { root in
            let chatURL = root.appendingPathComponent("chat.sqlite")
            let delayedPosterURL = root.appendingPathComponent("late-poster.png")
            let qrPayload = "https://promo.bank-demo.invalid/late-enroll"
            let escapedPath = delayedPosterURL.path.replacingOccurrences(of: "'", with: "''")
            _ = try await makeChatDB(at: chatURL, extraSQL: """
                INSERT INTO message VALUES (10, 'guid-img-only', 1, '', NULL, 787000000000000000, 0);
                INSERT INTO attachment VALUES (1, '\(escapedPath)', 'image/png');
                INSERT INTO message_attachment_join VALUES (10, 1);
            """)

            let h = try Harness(root: root.appendingPathComponent("late"))
            let adapter = MessagesAdapter(chatDBURL: chatURL, sourceRepository: h.sources, attachmentStore: h.store)
            let initial = try #require((try await adapter.stepBackfill(pageSize: 10)).capturedSources.first)
            #expect(initial.attachmentRetryAttempts == 1 && initial.assetHashes.isEmpty && initial.visionCodes.isEmpty)

            let tr = RecordingTransport { req in
                switch req.schemaName {
                case "discover_offers":
                    if case .multimodalImageAndText = req.userContent {
                        return AIChatResponse(content: CoreJSON.encode([self.card("延迟海报活动", benefit: "满100返20", issuer: "招商银行")]))
                    }
                    return AIChatResponse(content: "[]")
                case "poster_qr_attribution":
                    return AIChatResponse(content: #"{"offers":["延迟海报活动"],"qrEntries":[{"qrId":"QR1","purpose":"enrollment","ownerOffer":"延迟海报活动","isPrimaryAction":true}]}"#)
                case "fit_predicate":
                    return AIChatResponse(content: #"{"clauses":[],"exclusions":[],"hasUnmodeledCondition":false}"#)
                case "fact_gate":
                    return AIChatResponse(content: #"{"hasFact":false}"#)
                default:
                    return AIChatResponse(content: #"{"match":"NONE"}"#)
                }
            }

            // 1. Before attachment arrives, image-only source fails with explicit gap rather than marking .done.
            await #expect(throws: PipelineDiscoveryError.missingPosterMaterial("pending_attachment_download")) {
                _ = try await h.pipeline(tr).processSource(initial)
            }
            #expect((try await h.fetchSource(initial.id)).discoverStatus == .failed)

            // 2. Materializing a real QR PNG and running retryPendingAttachments populates visionCodes & requeues discovery.
            try makeQRPNGData(payload: qrPayload).write(to: delayedPosterURL)
            #expect(try adapter.retryPendingAttachments() == 1)
            let updated = try await h.fetchSource(initial.id)
            #expect(updated.revision == 2 && updated.discoverStatus == .pending && updated.failureReason == nil)
            #expect(updated.visionCodes.count == 1 && updated.visionCodes[0].payload == qrPayload)

            let out = try await h.pipeline(tr).processSource(updated)
            #expect(out.discoveredOfferIds.count == 1)
            let saved = try #require(try h.offers.fetchOffer(id: out.discoveredOfferIds[0]))
            #expect(saved.entries.map(\.value) == [qrPayload])

            // 3. Unreadable image-only attachment file fails explicitly.
            let missingSrc = try h.sources.captureSource(SourceRecord(
                id: "s-missing", kind: .messages, streamKey: "demo", receivedAt: t1, factStatus: .done,
                rawText: "", blocks: [SourceBlock(id: "B1", author: "bank", text: "")], assetHashes: ["absent.png"]
            ))
            await #expect(throws: PipelineDiscoveryError.missingPosterMaterial("unreadable_attachments:absent.png")) {
                _ = try await h.pipeline(tr).processSource(missingSrc)
            }
            #expect((try await h.fetchSource(missingSrc.id)).discoverStatus == .failed)

            // 4. discover_offers=[] while poster_qr_attribution.offers=["Coffee"] must NOT silently mark .done or fabricate.
            try Data("img-a".utf8).write(to: h.store.fileURL(sha256: "a", ext: "png"))
            let gapTr = RecordingTransport { req in
                switch req.schemaName {
                case "discover_offers": return AIChatResponse(content: "[]")
                case "poster_qr_attribution":
                    return AIChatResponse(content: #"{"offers":["Coffee"],"qrEntries":[{"qrId":"QR1","purpose":"enrollment","ownerOffer":"Coffee","isPrimaryAction":true}]}"#)
                default: return AIChatResponse(content: #"{"match":"NONE"}"#)
                }
            }
            let gapSrc = try h.sources.captureSource(SourceRecord(
                id: "s-gap", kind: .messages, streamKey: "demo", receivedAt: t1, factStatus: .done,
                rawText: "", blocks: [SourceBlock(id: "B1", author: "bank", text: "")],
                visionCodes: [VisionCodeRegion(id: "QR1", payload: "https://example.invalid/pass", bbox: [0, 0, 0.2, 0.2], assetHash: "a")],
                assetHashes: ["a.png"]
            ))
            await #expect(throws: PipelineDiscoveryError.incompletePosterDiscovery(offers: ["Coffee"])) {
                _ = try await h.pipeline(gapTr).processSource(gapSrc)
            }
            let failedGap = try await h.fetchSource(gapSrc.id)
            #expect(failedGap.discoverStatus == .failed && failedGap.failureReason?.contains("Coffee") == true)
            #expect((try h.offers.fetchActiveOffers()).count == 1) // Only the delayed offer from step 2 exists.
        }
    }
}
