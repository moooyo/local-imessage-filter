import CoreGraphics
import DealRadarAI
@testable import DealRadarCore
import DealRadarMacEngine
import Foundation
import GRDB
import ImageIO
import os
import SQLite3
import Testing
import UniformTypeIdentifiers

@Suite("Capture, Attachment Retry, Pipeline Concurrency & Maintenance Reliability")
struct CaptureAndPipelineReliabilityTests {
    // MARK: - Test Doubles & Fixtures

    private final class MockWxDBTransport: WxDBHTTPTransport, @unchecked Sendable {
        private let lock = NSLock()
        private var recordedRequests: [URLRequest] = []
        private let handler: @Sendable (URLRequest) throws -> (Int, Data, [String: String])

        init(handler: @escaping @Sendable (URLRequest) throws -> (Int, Data, [String: String])) {
            self.handler = handler
        }

        var requests: [URLRequest] { lock.withLock { recordedRequests } }

        func perform(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            lock.withLock { recordedRequests.append(request) }
            let (status, data, headers) = try handler(request)
            let url = request.url ?? URL(string: "http://127.0.0.1:8787")!
            let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
            return (data, response)
        }
    }

    private final class ScriptedChatTransport: AIInferenceTransport, @unchecked Sendable {
        private let handler: @Sendable (AIChatRequest) async throws -> AIChatResponse

        init(_ handler: @escaping @Sendable (AIChatRequest) async throws -> AIChatResponse) {
            self.handler = handler
        }

        func probeHealth() async -> OMLXHealthStatus { .ready(loadedModels: ["Qwen3.5-4B-8bit"]) }

        func send(_ request: AIChatRequest) async throws -> AIChatResponse {
            try await handler(request)
        }
    }

    private final class ScriptedDecisionTransport: AIDecisionTransport, @unchecked Sendable {
        private let handler: @Sendable (AIDecisionRequest) async throws -> AIDecisionResponse

        init(_ handler: @escaping @Sendable (AIDecisionRequest) async throws -> AIDecisionResponse) {
            self.handler = handler
        }

        func decide(_ request: AIDecisionRequest) async throws -> AIDecisionResponse {
            try await handler(request)
        }
    }

    private func makeValidPNG(width: Int = 600, height: Int = 800) throws -> Data {
        let cs = CGColorSpaceCreateDeviceRGB()
        let ctx = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        let img = try #require(ctx.makeImage())
        let out = NSMutableData()
        let dest = try #require(CGImageDestinationCreateWithData(out as CFMutableData, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, img, nil)
        #expect(CGImageDestinationFinalize(dest))
        return out as Data
    }

    private func makeEnv() throws -> (
        container: DatabaseContainer,
        sourceRepo: SourceRepository,
        offerRepo: OfferRepository,
        walletRepo: WalletRepository,
        store: AttachmentStore,
        tempDir: URL
    ) {
        let container = try DatabaseContainer(inMemory: true)
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("sliceb-\(UUID().uuidString)")
        let store = try AttachmentStore(libraryRoot: tempDir)
        return (
            container,
            SourceRepository(container: container),
            OfferRepository(container: container),
            WalletRepository(container: container),
            store,
            tempDir
        )
    }

    private func createChatDB(at url: URL, extraSQL: String) throws {
        var db: OpaquePointer?
        #expect(sqlite3_open(url.path, &db) == SQLITE_OK)
        defer { sqlite3_close(db) }
        let baseSQL = """
            CREATE TABLE handle (ROWID INTEGER PRIMARY KEY, id TEXT);
            CREATE TABLE message (ROWID INTEGER PRIMARY KEY, guid TEXT, handle_id INTEGER, text TEXT, attributedBody BLOB, date INTEGER, is_from_me INTEGER);
            CREATE TABLE attachment (ROWID INTEGER PRIMARY KEY, filename TEXT, mime_type TEXT);
            CREATE TABLE message_attachment_join (message_id INTEGER, attachment_id INTEGER);
            INSERT INTO handle VALUES (1, '95555');
            \(extraSQL)
        """
        #expect(sqlite3_exec(db, baseSQL, nil, nil, nil) == SQLITE_OK)
    }

    private func execChatDB(at url: URL, sql: String) throws {
        var db: OpaquePointer?
        #expect(sqlite3_open(url.path, &db) == SQLITE_OK)
        defer { sqlite3_close(db) }
        #expect(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
    }

    private func queryParams(from request: URLRequest) -> [String: String] {
        Dictionary(
            uniqueKeysWithValues: (URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? [])
                .map { ($0.name, $0.value ?? "") }
        )
    }

    // MARK: - 1. WxDBAdapter Fixes

    @Test("WxDBAdapter paginates forward across 30-minute rewind window so active groups (>=limit msgs) never starve")
    func wxdbRewindPaginationPreventsStarvation() async throws {
        let env = try makeEnv()
        defer { try? FileManager.default.removeItem(at: env.tempDir) }

        let baseTs: Int64 = 1_700_010_000
        // 25 old messages (IDs 1..25) + 20 new messages (IDs 26..45) all within 120 seconds (< 1800s rewind window).
        struct Row { let id: Int64; let ts: Int64; let text: String }
        let oldRows = (1...25).map { i in Row(id: Int64(i), ts: baseTs + Int64(i), text: "旧消息 \(i)") }
        let newRows = (26...45).map { i in Row(id: Int64(i), ts: baseTs + Int64(i), text: "招行新活动 \(i)") }
        let includeNew = OSAllocatedUnfairLock(initialState: false)

        let transport = MockWxDBTransport { req in
            let q = self.queryParams(from: req)
            let limit = Int(q["limit"] ?? "10") ?? 10
            let dataset = includeNew.withLock { $0 ? (oldRows + newRows) : oldRows }
            let slice: [Row]
            if let afterTsStr = q["after_ts"], let afterTs = Int64(afterTsStr) {
                let afterSeq = Int64(q["after_seq"] ?? "0") ?? 0
                let afterId = Int64(q["after_id"] ?? "0") ?? 0
                let filtered = dataset.filter { row in
                    if row.ts != afterTs { return row.ts > afterTs }
                    if 1 != afterSeq { return 1 > afterSeq }
                    return row.id > afterId
                }
                slice = Array(filtered.prefix(limit))
            } else {
                // First contact returns newest `limit` rows (IDs 16..25).
                slice = Array(dataset.suffix(limit))
            }
            let items = slice.map { row in
                """
                {"id":\(row.id),"msg_key":"srv:busy:\(row.id)","room_id":"busy@chatroom","sender":"u1","sender_name":"A","sent_ts":\(row.ts),"sort_seq":1,"recalled":false,"text":"\(row.text)","attachments":[]}
                """
            }
            return (200, Data("[\(items.joined(separator: ","))]".utf8), [:])
        }

        let room = WxDBRoomSelection(roomId: "busy@chatroom", title: "活跃卡友群", kind: .group)
        let adapter = WxDBAdapter(
            config: WxDBConfig(baseURL: URL(string: "http://127.0.0.1:8787")!, apiToken: "tok", selectedRooms: [room]),
            sourceRepository: env.sourceRepo,
            attachmentStore: env.store,
            transport: transport,
            nowProvider: { Date(timeIntervalSince1970: TimeInterval(baseTs + 60)) }
        )

        // Seed live cursor at ID 25 with limit = 10.
        let p1 = try await adapter.pollLive(limit: 10)
        #expect(p1.capturedSources.count == 10)

        // Now 25 old rows + 20 new rows sit in the 30-min rewind window with limit = 10.
        // Without pagination, page 1 (IDs 1..10) would starve forever.
        includeNew.withLock { $0 = true }
        let p2 = try await adapter.pollLive(limit: 10)
        let capturedIDs2 = Set(p2.capturedSources.compactMap(\.upstreamId))
        // Must paginate past ID 25 and capture IDs 26..40 (stopping once pastLiveCount >= 10 with reachedEnd == false).
        #expect(capturedIDs2.contains("srv:busy:26"))
        #expect(capturedIDs2.contains("srv:busy:40"))
        #expect(p2.reachedEnd == false)

        // Next poll picks up remaining new messages (IDs 41..45) and reaches end.
        let p3 = try await adapter.pollLive(limit: 10)
        let capturedIDs3 = Set(p3.capturedSources.compactMap(\.upstreamId))
        #expect(capturedIDs3.contains("srv:busy:41"))
        #expect(capturedIDs3.contains("srv:busy:45"))
        #expect(p3.reachedEnd == true)
    }

    @Test("WxDBAdapter isolates per-room failures in pollLive and preserves succeeded rooms' sources and pending trackers")
    func wxdbMultiRoomFailureIsolation() async throws {
        let env = try makeEnv()
        defer { try? FileManager.default.removeItem(at: env.tempDir) }

        let shaThumb = String(repeating: "a", count: 64)
        let failAll = OSAllocatedUnfairLock(initialState: false)

        let transport = MockWxDBTransport { req in
            let path = req.url?.path ?? ""
            if failAll.withLock({ $0 }) {
                return (503, Data("down".utf8), [:])
            }
            if path.contains("roomB") {
                return (500, Data("roomB_exploded".utf8), [:])
            }
            let json = """
            [
              {
                "id": 10,
                "msg_key": "srv:roomA:10",
                "room_id": "roomA@chatroom",
                "sender": "u1",
                "sender_name": "Alice",
                "sent_ts": 1700001000,
                "sort_seq": 1,
                "recalled": false,
                "text": "招行周五满100减20",
                "attachments": [],
                "articles": [
                  {"article_id": 77, "item_index": 0, "title": "建行立减金合集", "publisher_name": "建行", "canonical_url": "https://mp.weixin.qq.com/s/77", "capture_state": "pending"}
                ]
              },
              {
                "id": 11,
                "msg_key": "srv:roomA:11",
                "room_id": "roomA@chatroom",
                "sender": "u2",
                "sender_name": "Bob",
                "sent_ts": 1700001001,
                "sort_seq": 1,
                "recalled": false,
                "text": "",
                "attachments": [
                  {"slot": "main", "role": "image", "quality": "thumb", "blob_sha256": "\(shaThumb)", "filename": "t.png", "mime": "image/png"}
                ]
              }
            ]
            """
            return (200, Data(json.utf8), [:])
        }

        let roomA = WxDBRoomSelection(roomId: "roomA@chatroom", title: "正常群A", kind: .group)
        let roomB = WxDBRoomSelection(roomId: "roomB@chatroom", title: "故障群B", kind: .group)
        let adapter = WxDBAdapter(
            config: WxDBConfig(baseURL: URL(string: "http://127.0.0.1:8787")!, apiToken: "tok", selectedRooms: [roomA, roomB]),
            sourceRepository: env.sourceRepo,
            attachmentStore: env.store,
            transport: transport,
            nowProvider: { Date(timeIntervalSince1970: 1_700_001_010) }
        )

        let report = try await adapter.pollLiveDetailed(limit: 50)
        #expect(report.page.capturedSources.map(\.upstreamId) == ["srv:roomA:10"])
        #expect(report.page.reachedEnd == false)
        #expect(report.roomErrors.count == 1)
        #expect(report.roomErrors[0].roomId == "roomB@chatroom")
        #expect(report.roomErrors[0].stage == "live")
        #expect(adapter.lastPollErrors == report.roomErrors)

        // Verify Room A's pending article & pending image trackers were persisted despite Room B failing!
        struct ArticleTrackerProbe: Codable { let articleId: Int64 }
        struct ImageTrackerProbe: Codable { let msgKey: String }
        let savedArticles = try env.sourceRepo.readKV([ArticleTrackerProbe].self, key: "wxdb:pending_articles") ?? []
        let savedImages = try env.sourceRepo.readKV([ImageTrackerProbe].self, key: "wxdb:pending_images") ?? []
        #expect(savedArticles.map(\.articleId) == [77])
        #expect(savedImages.map(\.msgKey) == ["srv:roomA:11"])

        // When ALL rooms fail and nothing is captured, pollLive still throws so runtime can mark wx-db unavailable.
        failAll.withLock { $0 = true }
        await #expect(throws: WxDBClientError.self) {
            _ = try await adapter.pollLive(limit: 50)
        }
    }

    @Test("WxDBAdapter 24h reconcile preserves page-1 captures/trackers on page-2 failure and does not advance reconcile clock")
    func wxdbReconcilePartialCaptureAndClockRetry() async throws {
        let env = try makeEnv()
        defer { try? FileManager.default.removeItem(at: env.tempDir) }

        let nowLock = OSAllocatedUnfairLock(initialState: Date(timeIntervalSince1970: 1_700_020_000))
        let failPage2 = OSAllocatedUnfairLock(initialState: true)
        let reconcilePage1Calls = OSAllocatedUnfairLock(initialState: 0)

        let transport = MockWxDBTransport { req in
            let q = self.queryParams(from: req)
            guard let afterTsStr = q["after_ts"], let afterTs = Int64(afterTsStr) else {
                // First contact
                let json = #"[{"id":900,"msg_key":"srv:r:900","room_id":"r@chatroom","sender":"u","sender_name":"A","sent_ts":1700020000,"sort_seq":1,"recalled":false,"text":"初始消息","attachments":[]}]"#
                return (200, Data(json.utf8), [:])
            }
            let afterId = Int64(q["after_id"] ?? "0") ?? 0
            // Reconcile queries start 24h earlier (`after_ts` around 1699935700) with limit 200.
            if q["limit"] == "200" {
                if afterId == 0 {
                    reconcilePage1Calls.withLock { $0 += 1 }
                    // Return a full 200-row page so reconcile requests page 2; row 1 is a delayed message with pending article.
                    var rows: [String] = [
                        """
                        {"id":1,"msg_key":"srv:r:delayed-p1","room_id":"r@chatroom","sender":"u","sender_name":"B","sent_ts":\(afterTs + 10),"sort_seq":1,"recalled":false,"text":"第1页延迟活动","attachments":[],"articles":[{"article_id":88,"item_index":0,"title":"工行立减金","publisher_name":"工行","canonical_url":"https://mp.weixin.qq.com/s/88","capture_state":"pending"}]}
                        """
                    ]
                    for i in 2...200 {
                        rows.append("""
                        {"id":\(i),"msg_key":"srv:r:pad:\(i)","room_id":"r@chatroom","sender":"u","sender_name":"P","sent_ts":\(afterTs + Int64(10 + i)),"sort_seq":1,"recalled":false,"text":"","attachments":[]}
                        """)
                    }
                    return (200, Data("[\(rows.joined(separator: ","))]".utf8), [:])
                } else {
                    if failPage2.withLock({ $0 }) {
                        return (502, Data("page2_failed".utf8), [:])
                    }
                    let json = """
                    [{"id":201,"msg_key":"srv:r:delayed-p2","room_id":"r@chatroom","sender":"u","sender_name":"C","sent_ts":\(afterTs + 1),"sort_seq":1,"recalled":false,"text":"第2页恢复捕获","attachments":[]}]
                    """
                    return (200, Data(json.utf8), [:])
                }
            }
            return (200, Data("[]".utf8), [:])
        }

        let room = WxDBRoomSelection(roomId: "r@chatroom", title: "对账群", kind: .group)
        let adapter = WxDBAdapter(
            config: WxDBConfig(baseURL: URL(string: "http://127.0.0.1:8787")!, apiToken: "tok", selectedRooms: [room]),
            sourceRepository: env.sourceRepo,
            attachmentStore: env.store,
            transport: transport,
            nowProvider: { nowLock.withLock { $0 } }
        )

        _ = try await adapter.pollLive(limit: 50)

        // Advance 35 min -> triggers 24h reconcile; page 1 succeeds, page 2 returns 502.
        nowLock.withLock { $0 = $0.addingTimeInterval(2_100) }
        let report1 = try await adapter.pollLiveDetailed(limit: 50)
        #expect(report1.page.capturedSources.map(\.upstreamId) == ["srv:r:delayed-p1"])
        #expect(report1.roomErrors.contains { $0.stage == "reconcile" && $0.roomId == "r@chatroom" })

        struct ArticleTrackerProbe: Codable { let articleId: Int64 }
        let savedArticles = try env.sourceRepo.readKV([ArticleTrackerProbe].self, key: "wxdb:pending_articles") ?? []
        #expect(savedArticles.map(\.articleId) == [88])

        // Only 60 seconds later (well inside 30-min reconcileIntervalSeconds), because previous reconcile failed,
        // `lastReconcileTsByRoom` was NOT advanced, so reconcile retries immediately and captures page 2!
        failPage2.withLock { $0 = false }
        nowLock.withLock { $0 = $0.addingTimeInterval(60) }
        let report2 = try await adapter.pollLiveDetailed(limit: 50)
        #expect(reconcilePage1Calls.withLock { $0 } == 2)
        #expect(report2.page.capturedSources.map(\.upstreamId) == ["srv:r:delayed-p2"])
        #expect(report2.roomErrors.isEmpty)

        // Another 60 seconds later, reconcile clock HAS advanced so it does NOT re-run reconcile immediately.
        nowLock.withLock { $0 = $0.addingTimeInterval(60) }
        _ = try await adapter.pollLiveDetailed(limit: 50)
        #expect(reconcilePage1Calls.withLock { $0 } == 2)
    }

    @Test("WxDBAdapter retries transient /blob/ failures on quality==original via pending_images while ignoring permanent 404/410")
    func wxdbTransientVsPermanentBlobFailures() async throws {
        let env = try makeEnv()
        defer { try? FileManager.default.removeItem(at: env.tempDir) }

        let posterPNG = try makeValidPNG(width: 720, height: 1080)
        let sha503 = String(repeating: "1", count: 64)
        let shaTimeout = String(repeating: "2", count: 64)
        let sha404 = String(repeating: "3", count: 64)
        let sha410 = String(repeating: "4", count: 64)

        let state = OSAllocatedUnfairLock(initialState: (
            now: Date(timeIntervalSince1970: 1_700_000_000),
            recovered: false
        ))

        let transport = MockWxDBTransport { req in
            let path = req.url?.path ?? ""
            let isRecovered = state.withLock { $0.recovered }
            if path.contains(sha503) {
                return isRecovered ? (200, posterPNG, ["Content-Type": "image/png"]) : (503, Data("busy".utf8), [:])
            }
            if path.contains(shaTimeout) {
                if !isRecovered { throw URLError(.timedOut) }
                return (200, posterPNG, ["Content-Type": "image/png"])
            }
            if path.contains(sha404) { return (404, Data("not_found".utf8), [:]) }
            if path.contains(sha410) { return (410, Data("gone".utf8), [:]) }

            let query = req.url?.query ?? ""
            if !query.contains("after_ts=") || query.contains("after_ts=1699999999") {
                let json = """
                [
                  {"id":1,"msg_key":"srv:img:503","room_id":"g@chatroom","sender":"u","sender_name":"A","sent_ts":1700000000,"sort_seq":1,"recalled":false,"text":"","attachments":[{"slot":"main","role":"image","quality":"original","blob_sha256":"\(sha503)","filename":"a.png","mime":"image/png"}]},
                  {"id":2,"msg_key":"srv:img:timeout","room_id":"g@chatroom","sender":"u","sender_name":"A","sent_ts":1700000000,"sort_seq":2,"recalled":false,"text":"","attachments":[{"slot":"main","role":"image","quality":"original","blob_sha256":"\(shaTimeout)","filename":"b.png","mime":"image/png"}]},
                  {"id":3,"msg_key":"srv:img:404","room_id":"g@chatroom","sender":"u","sender_name":"A","sent_ts":1700000000,"sort_seq":3,"recalled":false,"text":"","attachments":[{"slot":"main","role":"image","quality":"original","blob_sha256":"\(sha404)","filename":"c.png","mime":"image/png"}]},
                  {"id":4,"msg_key":"srv:img:410","room_id":"g@chatroom","sender":"u","sender_name":"A","sent_ts":1700000000,"sort_seq":4,"recalled":false,"text":"","attachments":[{"slot":"main","role":"image","quality":"original","blob_sha256":"\(sha410)","filename":"d.png","mime":"image/png"}]}
                ]
                """
                return (200, Data(json.utf8), [:])
            }
            return (200, Data("[]".utf8), [:])
        }

        let room = WxDBRoomSelection(roomId: "g@chatroom", title: "海报群", kind: .group)
        let adapter = WxDBAdapter(
            config: WxDBConfig(baseURL: URL(string: "http://127.0.0.1:8787")!, apiToken: "tok", selectedRooms: [room]),
            sourceRepository: env.sourceRepo,
            attachmentStore: env.store,
            transport: transport,
            nowProvider: { state.withLock { $0.now } }
        )

        // Poll 1: none download yet, but ONLY transient 503 + timeout are queued in `wxdb:pending_images` (not 404/410).
        let p1 = try await adapter.pollLive(limit: 50)
        #expect(p1.capturedSources.isEmpty)
        struct ImageTrackerProbe: Codable { let msgKey: String }
        let queued = try env.sourceRepo.readKV([ImageTrackerProbe].self, key: "wxdb:pending_images") ?? []
        #expect(Set(queued.map(\.msgKey)) == Set(["srv:img:503", "srv:img:timeout"]))

        // Advance past 2-min backoff and recover `/blob/` -> both transient originals are captured and queue drains.
        state.withLock {
            $0.now = $0.now.addingTimeInterval(180)
            $0.recovered = true
        }
        let p2 = try await adapter.pollLive(limit: 50)
        #expect(Set(p2.capturedSources.compactMap(\.upstreamId)) == Set(["srv:img:503", "srv:img:timeout"]))
        #expect(p2.capturedSources.allSatisfy { $0.assetHashes.count == 1 })
        let remaining = try env.sourceRepo.readKV([ImageTrackerProbe].self, key: "wxdb:pending_images") ?? []
        #expect(remaining.isEmpty)
    }

    // MARK: - 2. MessagesAdapter & SourceRepository Pending-Queue Fixes

    @Test("MessagesAdapter tracks NULL-filename image attachments, excludes awaiting-download sources from pending queue, and materializes later")
    func messagesNullFilenameImageAndPendingQueueExclusion() async throws {
        let env = try makeEnv()
        defer { try? FileManager.default.removeItem(at: env.tempDir) }

        let chatURL = env.tempDir.appendingPathComponent("chat.db")
        let posterURL = env.tempDir.appendingPathComponent("imagent-downloaded.png")
        try createChatDB(at: chatURL, extraSQL: """
            INSERT INTO message VALUES (10, 'guid-null-img', 1, '', NULL, 787000000000000000, 0);
            INSERT INTO attachment VALUES (1, NULL, 'image/png');
            INSERT INTO message_attachment_join VALUES (10, 1);
        """)

        let adapter = MessagesAdapter(chatDBURL: chatURL, sourceRepository: env.sourceRepo, attachmentStore: env.store)
        try env.sourceRepo.writeCursor(key: LocalKVKey.streamLiveCursor(adapter.streamKey), value: 0)

        let page = try await adapter.pollLive(limit: 10)
        #expect(page.capturedSources.count == 1)
        let captured = try #require(page.capturedSources.first)
        #expect(captured.upstreamId == "guid-null-img")
        #expect(captured.attachmentRetryAttempts == 1)
        #expect(captured.assetHashes.isEmpty)
        #expect(try env.sourceRepo.hasPendingAttachmentRetries() == true)

        // Awaiting-download pure-image source must NOT spin `processPendingQueue`.
        #expect(try env.sourceRepo.hasPendingSources() == false)
        #expect(try env.sourceRepo.fetchPendingSources().isEmpty)

        // While filename is STILL NULL, calling retryPendingAttachments(ignoreCooldown: true) keeps it missing (1 -> 2), not cleared to 0.
        #expect(try adapter.retryPendingAttachments(ignoreCooldown: true) == 0)
        let afterFirstRetry = try #require(try env.sourceRepo.fetchSource(id: captured.id))
        #expect(afterFirstRetry.attachmentRetryAttempts == 2)

        // Now `imagent` writes the file and updates `attachment.filename`.
        try (try makeValidPNG()).write(to: posterURL)
        let escaped = posterURL.path.replacingOccurrences(of: "'", with: "''")
        try execChatDB(at: chatURL, sql: "UPDATE attachment SET filename = '\(escaped)' WHERE ROWID = 1;")

        #expect(try adapter.retryPendingAttachments() == 1)
        let materialized = try #require(try env.sourceRepo.fetchSource(id: captured.id))
        #expect(materialized.attachmentRetryAttempts == 0)
        #expect(materialized.assetHashes.count == 1)
        #expect(materialized.discoverStatus == .pending)
        // Once materialized, pending queue sees it immediately!
        #expect(try env.sourceRepo.hasPendingSources() == true)
        #expect(try env.sourceRepo.fetchPendingSources().map(\.id) == [captured.id])
    }

    @Test("MessagesAdapter retryPendingAttachments enforces 30s cooldown on automatic retries, respects ignoreCooldown, and settles exhausted/disappeared pure images cleanly")
    func messagesRetryCooldownAndCleanSettlement() async throws {
        let env = try makeEnv()
        defer { try? FileManager.default.removeItem(at: env.tempDir) }

        let chatURL = env.tempDir.appendingPathComponent("chat.db")
        let missingPath = env.tempDir.appendingPathComponent("never-arrives.png").path.replacingOccurrences(of: "'", with: "''")
        try createChatDB(at: chatURL, extraSQL: """
            INSERT INTO message VALUES (10, 'guid-exhaust', 1, '', NULL, 787000000000000000, 0);
            INSERT INTO attachment VALUES (1, '\(missingPath)', 'image/png');
            INSERT INTO message_attachment_join VALUES (10, 1);
            INSERT INTO message VALUES (20, 'guid-vanished', 1, '', NULL, 787000000000000000, 0);
            INSERT INTO attachment VALUES (2, '\(missingPath)', 'image/png');
            INSERT INTO message_attachment_join VALUES (20, 2);
        """)

        let adapter = MessagesAdapter(chatDBURL: chatURL, sourceRepository: env.sourceRepo, attachmentStore: env.store)
        try env.sourceRepo.writeCursor(key: LocalKVKey.streamLiveCursor(adapter.streamKey), value: 0)
        let captured = try await adapter.pollLive(limit: 10).capturedSources
        #expect(captured.count == 2)
        let exhaustSrc = try #require(captured.first { $0.upstreamId == "guid-exhaust" })
        let vanishedSrc = try #require(captured.first { $0.upstreamId == "guid-vanished" })
        let t0 = try #require(ISO8601Timestamp.date(from: exhaustSrc.updatedAt))

        // Delete attachment row for `guid-vanished` from chat.db so `paths` is empty.
        try execChatDB(at: chatURL, sql: "DELETE FROM message_attachment_join WHERE message_id = 20;")

        // Automatic call 5 seconds later (< 30s cooldown): neither source consumes a retry attempt or settles prematurely.
        #expect(try adapter.retryPendingAttachments(ignoreCooldown: false, now: t0.addingTimeInterval(5)) == 0)
        #expect(try env.sourceRepo.fetchSource(id: exhaustSrc.id)?.attachmentRetryAttempts == 1)
        #expect(try env.sourceRepo.fetchSource(id: vanishedSrc.id)?.attachmentRetryAttempts == 1)

        // Manual button press (`ignoreCooldown: true`) 6 seconds later:
        // - `exhaustSrc` advances 1 -> 2
        // - `vanishedSrc` sees empty paths, clears retryAttempts to 0, and settles cleanly to `.skipped` (NOT `.failed`!).
        #expect(try adapter.retryPendingAttachments(ignoreCooldown: true, now: t0.addingTimeInterval(6)) == 0)
        let exhaustMid = try #require(try env.sourceRepo.fetchSource(id: exhaustSrc.id))
        #expect(exhaustMid.attachmentRetryAttempts == 2)
        #expect(exhaustMid.discoverStatus == .pending)

        let vanishedSettled = try #require(try env.sourceRepo.fetchSource(id: vanishedSrc.id))
        #expect(vanishedSettled.attachmentRetryAttempts == 0)
        #expect(vanishedSettled.discoverStatus == .skipped)
        #expect(vanishedSettled.factStatus == .skipped)
        #expect(vanishedSettled.failureReason == nil)

        // Automatic call 40 seconds after the manual retry (> 30s cooldown):
        // `exhaustSrc` advances 2 -> 3 (exhausted) and settles cleanly to `.skipped` without entering `.failed` loop!
        #expect(try adapter.retryPendingAttachments(ignoreCooldown: false, now: t0.addingTimeInterval(46)) == 0)
        let exhaustFinal = try #require(try env.sourceRepo.fetchSource(id: exhaustSrc.id))
        #expect(exhaustFinal.attachmentRetryAttempts == MessagesAdapter.maxAttachmentRetryAttempts + 1)
        #expect(exhaustFinal.discoverStatus == .skipped)
        #expect(exhaustFinal.factStatus == .skipped)
        #expect(exhaustFinal.failureReason == nil)
        #expect(try env.sourceRepo.fetchFailedSources().isEmpty)
        #expect(try env.sourceRepo.hasPendingSources() == false)
    }

    @Test("MessagesAdapter throws on SQLite attachment query error instead of silently zeroing retry attempts")
    func messagesThrowsOnSQLiteAttachmentError() async throws {
        let env = try makeEnv()
        defer { try? FileManager.default.removeItem(at: env.tempDir) }

        let chatURL = env.tempDir.appendingPathComponent("chat.db")
        let missingPath = env.tempDir.appendingPathComponent("missing.png").path.replacingOccurrences(of: "'", with: "''")
        try createChatDB(at: chatURL, extraSQL: """
            INSERT INTO message VALUES (10, 'guid-err', 1, '带图短信', NULL, 787000000000000000, 0);
            INSERT INTO attachment VALUES (1, '\(missingPath)', 'image/png');
            INSERT INTO message_attachment_join VALUES (10, 1);
        """)

        let adapter = MessagesAdapter(chatDBURL: chatURL, sourceRepository: env.sourceRepo, attachmentStore: env.store)
        try env.sourceRepo.writeCursor(key: LocalKVKey.streamLiveCursor(adapter.streamKey), value: 0)
        let src = try #require((try await adapter.pollLive(limit: 10)).capturedSources.first)
        #expect(src.attachmentRetryAttempts == 1)

        // Break attachment table to simulate SQLite query failure during retry.
        try execChatDB(at: chatURL, sql: "DROP TABLE attachment;")
        #expect(throws: Error.self) {
            _ = try adapter.retryPendingAttachments(ignoreCooldown: true)
        }
        // Retry attempts must remain untouched (NOT zeroed to 0!).
        #expect(try env.sourceRepo.fetchSource(id: src.id)?.attachmentRetryAttempts == 1)
    }

    @Test("SourceRepository.updateSourceMaterial syncs pending receipt_facts.source_revision so receipts stay confirmable")
    func updateSourceMaterialSyncsPendingReceiptRevision() async throws {
        let env = try makeEnv()
        defer { try? FileManager.default.removeItem(at: env.tempDir) }

        let t0 = "2026-12-10T08:00:00Z"
        let src = try env.sourceRepo.captureSource(SourceRecord(
            id: "src-material-upgrade",
            kind: .messages,
            streamKey: "messages:default",
            upstreamId: "guid-mat-1",
            senderId: "95555",
            receivedAt: t0,
            rawText: "您已成功报名招行12月消费达标活动",
            blocks: [SourceBlock(id: "B1", author: "95555", text: "您已成功报名招行12月消费达标活动")]
        ), now: t0)

        let offer = try env.offerRepo.insertOffer(OfferRecord(
            id: "offer-cmb-dec",
            issuer: "招商银行",
            title: "12月消费达标活动",
            benefit: "满10000返100",
            category: .taskCampaign,
            cadence: "每月1次",
            deadline: "2026-12-31",
            publishedAt: t0,
            createdAt: t0
        ))

        let enrollFact = FactReadItem(
            src: "B1",
            category: .enrollment,
            polarity: .confirmed,
            issuer: "招商银行",
            campaignName: "12月消费达标活动",
            summary: "已报名招行12月消费达标活动",
            evidenceQuote: "您已成功报名招行12月消费达标活动"
        )
        // Queue as ambiguous pending receipt at revision 1.
        let (_, queued) = try env.sourceRepo.commitFacts([.init(fact: enrollFact, unresolved: [offer])], source: src, now: t0)
        #expect(queued == 1)

        // Simulate delayed wx-db article hydration upgrading source revision 1 -> 2.
        let upgraded = try env.sourceRepo.updateSourceMaterial(
            sourceId: src.id,
            rawText: src.rawText + "\n\n文章正文：活动细则",
            blocks: src.blocks + [SourceBlock(id: "B2", author: "招行信用卡", text: "文章正文：活动细则")],
            assetHashes: nil,
            now: "2026-12-10T08:05:00Z"
        )
        #expect(upgraded.revision == 2)

        // Pending receipt MUST remain confirmable without throwing `WriteConflict.stale("receipt")`!
        let pendingSource = try #require(try env.sourceRepo.fetchSourcesWithPendingFacts().first)
        let pendingItem = try #require(pendingSource.pendingFacts.first)
        _ = try env.sourceRepo.confirmPendingEnrollment(
            sourceId: upgraded.id,
            pending: pendingItem,
            offer: offer,
            periodKey: "2026-12",
            verifiedEnrollmentCycle: .monthly,
            now: "2026-12-10T08:06:00Z"
        )
        #expect(try env.sourceRepo.fetchSourcesWithPendingFacts().isEmpty)
    }

    // MARK: - 3. PipelineOrchestrator Fixes

    @Test("PipelineOrchestrator defers awaiting-attachment pure-image sources as pending and preserves pending state on transient oMLX offline errors")
    func pipelineDefersPendingAttachmentAndTransientOfflineErrors() async throws {
        let env = try makeEnv()
        defer { try? FileManager.default.removeItem(at: env.tempDir) }

        let t0 = "2026-12-15T09:00:00Z"
        let awaitingImg = try env.sourceRepo.captureSource(SourceRecord(
            id: "src-awaiting-img",
            kind: .messages,
            streamKey: "messages:default",
            upstreamId: "guid-await",
            receivedAt: t0,
            attachmentRetryAttempts: 1,
            rawText: "",
            blocks: [SourceBlock(id: "B1", author: "95555", text: "")],
            assetHashes: []
        ), now: t0)

        let offlineChat = ScriptedChatTransport { _ in
            throw OMLXClientError.networkError("Could not connect to the server.")
        }
        let pipeline = PipelineOrchestrator(
            offerRepository: env.offerRepo,
            sourceRepository: env.sourceRepo,
            walletRepository: env.walletRepo,
            attachmentStore: env.store,
            transport: offlineChat
        )

        // 1. Awaiting-download pure-image source returns deferred outcome without marking `.failed`.
        let deferred = try await pipeline.processSource(awaitingImg)
        #expect(deferred.deferredAwaitingAttachment == true)
        let afterDefer = try #require(try env.sourceRepo.fetchSource(id: awaitingImg.id))
        #expect(afterDefer.discoverStatus == .pending)
        #expect(afterDefer.factStatus == .pending)
        #expect(afterDefer.failureReason == nil)

        // 2. Transient oMLX networkError during Discover leaves source `.pending` and rethrows.
        let textSrc = try env.sourceRepo.captureSource(SourceRecord(
            id: "src-offline-discover",
            kind: .messages,
            streamKey: "messages:default",
            upstreamId: "guid-off-1",
            receivedAt: t0,
            rawText: "【招商银行】12月消费满5000返100元刷卡金，立即报名",
            blocks: [SourceBlock(id: "B1", author: "95555", text: "【招商银行】12月消费满5000返100元刷卡金，立即报名")]
        ), now: t0)

        await #expect(throws: OMLXClientError.self) {
            _ = try await pipeline.processSource(textSrc)
        }
        let afterOfflineDiscover = try #require(try env.sourceRepo.fetchSource(id: textSrc.id))
        #expect(afterOfflineDiscover.discoverStatus == .pending)
        #expect(afterOfflineDiscover.failureReason == nil)

        // 3. Transient URLError during JointGate leaves source `.pending` and rethrows.
        let offlineDecision = ScriptedDecisionTransport { _ in
            throw URLError(.cannotConnectToHost)
        }
        let hybridPipeline = PipelineOrchestrator(
            offerRepository: env.offerRepo,
            sourceRepository: env.sourceRepo,
            walletRepository: env.walletRepo,
            attachmentStore: env.store,
            transport: offlineChat,
            decisionTransport: offlineDecision
        )
        await #expect(throws: URLError.self) {
            _ = try await hybridPipeline.processSource(textSrc)
        }
        let afterOfflineGate = try #require(try env.sourceRepo.fetchSource(id: textSrc.id))
        #expect(afterOfflineGate.discoverStatus == .pending)
        #expect(afterOfflineGate.factStatus == .pending)
        #expect(afterOfflineGate.failureReason == nil)

        // 4. Verify offline error classifier distinguishes offline/network vs permanent decode errors.
        #expect(PipelineOrchestrator.isTransientOfflineError(OMLXClientError.networkError("refused")) == true)
        #expect(PipelineOrchestrator.isTransientOfflineError(URLError(.timedOut)) == true)
        #expect(PipelineOrchestrator.isTransientOfflineError(OMLXClientError.httpError(statusCode: 503, body: "")) == true)
        #expect(PipelineOrchestrator.isTransientOfflineError(OMLXClientError.decodeFailed("bad_json")) == false)
        #expect(PipelineOrchestrator.isTransientOfflineError(OMLXClientError.httpError(statusCode: 400, body: "")) == false)
    }

    @Test("PipelineOrchestrator retries commitDiscovery when matched target is trashed mid-flight, retries commitFacts on stale match, and exposes enrollmentAppliedOfferIds")
    func pipelineWriteConflictRetriesAndEnrollmentOutcome() async throws {
        let env = try makeEnv()
        defer { try? FileManager.default.removeItem(at: env.tempDir) }

        let t0 = "2026-12-12T10:00:00Z"

        // Case A: Matched discovery target is soft-deleted mid-flight -> retry filters `deletedAt == nil` and inserts a new offer.
        let trashedTarget = try env.offerRepo.insertOffer(OfferRecord(
            id: "offer-trashed-midflight",
            issuer: "中国工商银行",
            title: "爱购周末满100减20",
            benefit: "每周六日消费满100立减20元",
            category: .directDiscount,
            deadline: "2026-12-31",
            publishedAt: t0,
            createdAt: t0
        ))
        let discoverSrc = try env.sourceRepo.captureSource(SourceRecord(
            id: "src-discover-conflict",
            kind: .wxGroup,
            streamKey: "wxdb:room:1",
            upstreamId: "u-disc-1",
            receivedAt: t0,
            factStatus: .done,
            rawText: "工行爱购周末活动，每周六日消费满100立减20元，截止2026-12-31",
            blocks: [SourceBlock(id: "B1", author: "群友", text: "工行爱购周末活动，每周六日消费满100立减20元，截止2026-12-31")]
        ), now: t0)

        let offerRepoA = env.offerRepo
        let didTrashTarget = OSAllocatedUnfairLock(initialState: false)
        let discoverTransport = ScriptedChatTransport { req in
            switch req.schemaName {
            case "discover_offers":
                let card = DiscoverCard(
                    issuer: "中国工商银行",
                    title: "爱购周末满100减20",
                    benefit: "每周六日消费满100立减20元",
                    category: .directDiscount,
                    audience: .all,
                    cadence: "每周六日",
                    deadline: "2026-12-31",
                    path: "工银e生活"
                )
                return AIChatResponse(content: #"{"offers":\#(CoreJSON.encode([card]))}"#)
            case "fit_predicate":
                // Trash the matched target AFTER Match picked it and BEFORE commitDiscovery runs!
                let shouldTrash = didTrashTarget.withLock { v -> Bool in
                    if v { return false }
                    v = true
                    return true
                }
                if shouldTrash {
                    _ = try offerRepoA.softDeleteOffer(offerId: trashedTarget.id, now: t0)
                }
                return AIChatResponse(content: #"{"clauses":[],"exclusions":[],"hasUnmodeledCondition":false}"#)
            default:
                return AIChatResponse(content: #"{"match":"\#(trashedTarget.id)"}"#)
            }
        }
        let discPipeline = PipelineOrchestrator(
            offerRepository: env.offerRepo,
            sourceRepository: env.sourceRepo,
            walletRepository: env.walletRepo,
            attachmentStore: env.store,
            transport: discoverTransport
        )
        let discOutcome = try await discPipeline.processSource(discoverSrc)
        #expect(discOutcome.discoveredOfferIds.count == 1)
        #expect(discOutcome.discoveredOfferIds[0] != trashedTarget.id)
        #expect(try env.sourceRepo.fetchSource(id: discoverSrc.id)?.discoverStatus == .done)

        // Case B: Personal enrollment SMS hits `WriteConflict.stale("match")` during `commitFacts` because
        // a concurrent worker updated the matched offer; retry refreshes the target, commits cleanly, and
        // reports the newly enrolled offer ID in `SourceProcessingOutcome.enrollmentAppliedOfferIds`!
        let enrollOffer = try env.offerRepo.insertOffer(OfferRecord(
            id: "offer-abc-enroll",
            issuer: "中国农业银行",
            title: "浓情相伴消费达标",
            benefit: "当月累计消费满8888元返50元刷卡金",
            category: .taskCampaign,
            deadline: "2026-12-31",
            planningRules: OfferPlanningRules(enrollmentMode: .manual, enrollmentCycle: .monthly),
            publishedAt: t0,
            createdAt: t0
        ))
        let enrollSrc = try env.sourceRepo.captureSource(SourceRecord(
            id: "src-enroll-conflict",
            kind: .messages,
            streamKey: "messages:default",
            upstreamId: "guid-enroll-1",
            senderId: "95599",
            receivedAt: t0,
            discoverStatus: .done,
            rawText: "【中国农业银行】您已报名成功2026年12月浓情相伴消费达标活动。",
            blocks: [SourceBlock(id: "B1", author: "95599", text: "【中国农业银行】您已报名成功2026年12月浓情相伴消费达标活动。")]
        ), now: t0)

        let offerRepoB = env.offerRepo
        let didMutateEnrollOffer = OSAllocatedUnfairLock(initialState: false)
        let factTransport = ScriptedChatTransport { req in
            switch req.schemaName {
            case "fact_read":
                let fact = FactReadItem(
                    src: "B1",
                    category: .enrollment,
                    polarity: .confirmed,
                    issuer: "中国农业银行",
                    campaignName: "浓情相伴消费达标",
                    summary: "已报名2026年12月浓情相伴消费达标活动",
                    period: "2026-12",
                    evidenceQuote: "您已报名成功2026年12月浓情相伴消费达标活动"
                )
                return AIChatResponse(content: #"{"facts":\#(CoreJSON.encode([fact]))}"#)
            default:
                // Mutate matched offer concurrently right as Match returns so initial `commitFacts` throws `WriteConflict.stale("match")`.
                let shouldMutate = didMutateEnrollOffer.withLock { v -> Bool in
                    if v { return false }
                    v = true
                    return true
                }
                if shouldMutate {
                    _ = try offerRepoB.applyAIEnrichment(
                        offerId: enrollOffer.id,
                        newEvidence: [OfferEvidence(sourceId: "other-src", kind: .community, note: "并发补充", observedAt: t0)],
                        now: t0
                    )
                }
                return AIChatResponse(content: #"{"match":"A"}"#)
            }
        }
        let factPipeline = PipelineOrchestrator(
            offerRepository: env.offerRepo,
            sourceRepository: env.sourceRepo,
            walletRepository: env.walletRepo,
            attachmentStore: env.store,
            transport: factTransport
        )
        let factOutcome = try await factPipeline.processSource(enrollSrc)
        #expect(factOutcome.factsApplied == 1)
        #expect(factOutcome.enrollmentAppliedOfferIds == [enrollOffer.id])
        #expect(try env.sourceRepo.fetchSource(id: enrollSrc.id)?.factStatus == .done)
    }

    @Test(".poster manual import parity exempts .poster from duplicate short-circuit and checkout-screen filtering")
    func posterManualImportParity() async throws {
        let env = try makeEnv()
        defer { try? FileManager.default.removeItem(at: env.tempDir) }

        let t0 = "2026-12-18T12:00:00Z"
        let checkoutText = "¥3000 选择支付方式 抖音支付 最近使用过 农业银行储蓄卡 （1671） 银联62卡首绑立减5元"
        _ = try env.sourceRepo.captureSource(SourceRecord(
            id: "src-wx-done",
            kind: .wxGroup,
            streamKey: "wxdb:room:1",
            receivedAt: t0,
            discoverStatus: .done,
            factStatus: .done,
            rawText: checkoutText
        ), now: t0)

        let posterSrc = try env.sourceRepo.captureSource(SourceRecord(
            id: "src-poster-manual",
            kind: .poster,
            streamKey: "manual:import",
            upstreamId: "src-poster-manual",
            receivedAt: t0,
            rawText: checkoutText,
            blocks: [SourceBlock(id: "B1", author: "手动导入", text: checkoutText)]
        ), now: t0)

        // 1. SourceRepository repost short-circuit must exempt `.poster`.
        #expect(try env.sourceRepo.findRecentIdenticalDiscoveredSource(for: posterSrc) == nil)

        // 2. LibraryMaintenanceService must exempt offers backed by `.poster` from `isPureCheckoutSource`.
        let posterOffer = try env.offerRepo.insertOffer(OfferRecord(
            id: "offer-from-poster",
            issuer: "中国农业银行",
            title: "农行储蓄卡首绑立减5元",
            benefit: "首绑立减5元",
            category: .directDiscount,
            audience: .newCustomer,
            cadence: "限1次",
            deadline: "2026-12-31",
            path: "抖音支付绑定农行储蓄卡",
            sourceIds: [posterSrc.id],
            publishedAt: t0,
            createdAt: t0
        ))
        let report = try LibraryMaintenanceService.cleanupExistingLibrary(container: env.container, now: t0)
        #expect(report.softDeletedNoiseOffers == 0)
        #expect(try env.offerRepo.fetchOffer(id: posterOffer.id)?.deletedAt == nil)
    }

    // MARK: - 4. LibraryMaintenanceService Phase 1 & Phase 3 Fixes

    @Test("LibraryMaintenanceService Phase 1 preserves official bank-URL offers, protects user-touched/referenced offers, and merges only unlocked columns onto fresh rows")
    func maintenancePhase1BankURLAndProtectionGuards() async throws {
        let env = try makeEnv()
        defer { try? FileManager.default.removeItem(at: env.tempDir) }

        let now = "2026-12-20T02:00:00Z"

        // 1. Legitimate official bank-URL offer (bare discount title, no path/deadline, backed by ccb.com URL in source).
        let ccbSrc = try env.sourceRepo.captureSource(SourceRecord(
            id: "src-ccb-url",
            kind: .wxGroup,
            streamKey: "wxdb:room:1",
            receivedAt: now,
            rawText: "建行官方活动入口 https://m3.ccb.com/promo/123 微信立减10元"
        ), now: now)
        let bankURLOffer = try env.offerRepo.insertOffer(OfferRecord(
            id: "offer-ccb-url",
            issuer: "中国建设银行",
            title: "建行立减10元",
            benefit: "立减10元",
            category: .directDiscount,
            sourceIds: [ccbSrc.id],
            publishedAt: now,
            createdAt: now
        ))

        // 2. Noise offers that are user-touched or referenced via userNotes, fitOverride, participation, entitlement, receipt_fact -> ALL MUST SURVIVE!
        let notedNoise = try env.offerRepo.insertOffer(OfferRecord(
            id: "noise-noted", issuer: "未明确银行", title: "测试活动", benefit: "领50元",
            category: .taskCampaign, userNotes: "我自己记的备注", publishedAt: now, createdAt: now
        ))
        let fitOverrideNoise = try env.offerRepo.insertOffer(OfferRecord(
            id: "noise-fit", issuer: "未明确银行", title: "测试活动2", benefit: "领50元",
            category: .taskCampaign, fitOverride: .eligible, publishedAt: now, createdAt: now
        ))
        let partNoise = try env.offerRepo.insertOffer(OfferRecord(
            id: "noise-part", issuer: "未明确银行", title: "测试活动3", benefit: "领50元",
            category: .taskCampaign, publishedAt: now, createdAt: now
        ))
        // Participation row itself must protect the offer even while offers.tracking_state == 'untracked'.
        try await env.container.writer.write { db in
            let part = ParticipationRecord(
                offerId: partNoise.id,
                periodKey: "2026-12",
                enrollmentState: .enrolled,
                trackingEnabled: true,
                trackingSource: .explicit,
                createdAt: now
            )
            try part.insert(db)
        }

        let entNoise = try env.offerRepo.insertOffer(OfferRecord(
            id: "noise-ent", issuer: "未明确银行", title: "测试活动4", benefit: "领50元",
            category: .taskCampaign, publishedAt: now, createdAt: now
        ))
        _ = try env.walletRepo.grantEntitlements([EntitlementRecord(
            id: "ent-linked",
            originKey: "test:linked-noise",
            family: .voucherInstance,
            issuer: "招商银行",
            title: "20元立减金",
            valueDisplay: "¥20",
            linkedOfferId: entNoise.id,
            state: .available
        )], now: now)

        let factNoise = try env.offerRepo.insertOffer(OfferRecord(
            id: "noise-fact", issuer: "未明确银行", title: "测试活动5", benefit: "领50元",
            category: .taskCampaign, publishedAt: now, createdAt: now
        ))
        let factSrc = try env.sourceRepo.captureSource(SourceRecord(
            id: "src-ref-fact", kind: .messages, streamKey: "messages:default", receivedAt: now,
            rawText: "已报名测试活动5", blocks: [SourceBlock(id: "B1", author: "bank", text: "已报名测试活动5")]
        ), now: now)
        let refFact = FactReadItem(src: "B1", category: .enrollment, polarity: .confirmed, issuer: "未明确银行", campaignName: "测试活动5", summary: "已报名")
        try await env.container.writer.write { db in
            let reviewJSON = CoreJSON.encode(PendingFactItem(id: "rf-1", fact: refFact, candidateOfferIds: [factNoise.id], createdAt: now))
            try db.execute(sql: """
                INSERT INTO receipt_facts(id, source_id, source_revision, anchor, category, decision, version, review_json, offer_id, entitlement_ids)
                VALUES ('rf-1', ?, 1, 'B1', 'enrollment', 'applied', 1, ?, ?, '[]')
            """, arguments: [factSrc.id, reviewJSON, factNoise.id])
        }

        // 3. Truly untouched noise offer -> SHOULD be soft-deleted.
        let untouchedNoise = try env.offerRepo.insertOffer(OfferRecord(
            id: "noise-untouched", issuer: "未明确银行", title: "垃圾广告", benefit: "领50元",
            category: .taskCampaign, publishedAt: now, createdAt: now
        ))

        // 4. Offer with locked deadline and unlocked miscategorized category -> only unlocked category normalizes.
        let lockedOffer = try env.offerRepo.insertOffer(OfferRecord(
            id: "offer-locked-dl",
            issuer: "农行",
            title: "京东周三双倍积分",
            benefit: "每周三京东支付享2倍积分",
            category: .taskCampaign,
            deadline: "2026-12月",
            userNotes: "保留我的备注",
            publishedAt: now,
            createdAt: now,
            userFieldTs: ["deadline": now]
        ))

        let report = try LibraryMaintenanceService.cleanupExistingLibrary(container: env.container, now: now)
        #expect(report.softDeletedNoiseOffers == 1)
        #expect(try env.offerRepo.fetchOffer(id: untouchedNoise.id)?.deletedAt != nil)

        // All 6 guarded offers MUST survive!
        for protectedID in [bankURLOffer.id, notedNoise.id, fitOverrideNoise.id, partNoise.id, entNoise.id, factNoise.id] {
            #expect(try env.offerRepo.fetchOffer(id: protectedID)?.deletedAt == nil)
        }

        // Locked deadline preserved, unlocked category & canonicalIssuer normalized, userNotes intact!
        let updatedLocked = try #require(try env.offerRepo.fetchOffer(id: lockedOffer.id))
        #expect(updatedLocked.category == .pointsBonus)
        #expect(updatedLocked.canonicalIssuer == "中国农业银行")
        #expect(updatedLocked.deadline == "2026-12月")
        #expect(updatedLocked.userNotes == "保留我的备注")
    }

    @Test("LibraryMaintenanceService Phase 3 shrinks voucher groups atomically via WalletRepository.softDeleteEntitlement")
    func maintenancePhase3ShrinksVoucherGroupAtomically() async throws {
        let env = try makeEnv()
        defer { try? FileManager.default.removeItem(at: env.tempDir) }

        let now = "2026-12-20T03:00:00Z"
        let keepID = DeterministicUUID.entitlementID(originKey: "test:vg:keep")
        let spamID = DeterministicUUID.entitlementID(originKey: "test:vg:spam")
        let membersSorted = [keepID, spamID].sorted()
        let group = RewardMetadata.VoucherGroup(
            revision: 1,
            members: membersSorted,
            codes: ["CODE-1", "CODE-2"],
            assignments: [spamID: "CODE-2"]
        )

        var keepMeta = RewardMetadata()
        keepMeta.voucherGroup = group
        var spamMeta = RewardMetadata()
        spamMeta.voucherGroup = group

        var keepEnt = EntitlementRecord(
            id: keepID,
            originKey: "test:vg:keep",
            family: .voucherInstance,
            issuer: "中信银行",
            title: "星巴克大杯券",
            valueDisplay: "1张",
            issuanceBatchId: "batch-vg-1",
            state: .available,
            createdAt: now
        )
        keepEnt.rewardMetadata = keepMeta
        var spamEnt = EntitlementRecord(
            id: spamID,
            originKey: "test:vg:spam",
            family: .voucherInstance,
            issuer: "中信银行",
            title: "成功绑定电商礼品卡",
            valueDisplay: "礼品卡",
            issuanceBatchId: "batch-vg-1",
            state: .claimable,
            createdAt: now
        )
        spamEnt.rewardMetadata = spamMeta
        _ = try env.walletRepo.grantEntitlements([keepEnt, spamEnt], now: now)

        let report = try LibraryMaintenanceService.cleanupExistingLibrary(container: env.container, now: now)
        #expect(report.softDeletedFalseClaimEntitlements == 1)

        // Verify spamEnt is soft-deleted AND keepEnt's voucherGroup was atomically shrunk & CODE-2 retired!
        let active = try env.walletRepo.fetchActiveEntitlements()
        #expect(active.map(\.id) == [keepID])
        let survivingGroup = try #require(active.first?.rewardMetadata.voucherGroup)
        #expect(survivingGroup.members == [keepID])
        #expect(survivingGroup.revision == 2)
        #expect(survivingGroup.retiredCodeSet.contains("CODE-2"))
        #expect(survivingGroup.assignments[spamID] == nil)
    }
}
