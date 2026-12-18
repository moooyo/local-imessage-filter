import DealRadarAI
import DealRadarCore
import DealRadarMacEngine
import DealRadarMacUI
import Foundation
import os
import SQLite3
import Testing

@Suite("One-Time Full Initial Backfill")
struct OneTimeBackfillTests {
    private struct NoOpNotificationClient: NotificationCenterClient {
        func pendingRequests() async -> [PendingNotificationSnapshot] { [] }
        func removePendingRequests(withIdentifiers identifiers: [String]) async {}
        func schedule(_ reminder: ScheduledReminder) async throws {}
    }

    private final class MockWxDBTransport: WxDBHTTPTransport, @unchecked Sendable {
        let handler: @Sendable (URLRequest) throws -> (Int, Data)
        init(handler: @escaping @Sendable (URLRequest) throws -> (Int, Data)) {
            self.handler = handler
        }
        func perform(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            let (status, data) = try handler(request)
            let response = HTTPURLResponse(
                url: request.url ?? URL(string: "http://127.0.0.1:8787")!,
                statusCode: status,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/json"]
            )!
            return (data, response)
        }
    }

    private final class HybridDecisionMock: AIDecisionTransport, @unchecked Sendable {
        let count = OSAllocatedUnfairLock(initialState: 0)
        func decide(_ request: AIDecisionRequest) async throws -> AIDecisionResponse {
            count.withLock { $0 += 1 }
            let isNoise = request.input.contains("验证码")
            var answers: [String: AIDecisionAnswer] = [:]
            for q in request.questions {
                switch q {
                case .predicate(let name, _):
                    let p = (name.lowercased().contains("offer") && !isNoise) ? 0.92 : 0.02
                    answers[name] = .predicate(name: name, probability: p)
                case .choice(let name, _, let choices):
                    let noneChoice = choices.first(where: { $0.value == "NONE" })?.value ?? choices.first?.value ?? "NONE"
                    answers[name] = .choice(name: name, choice: noneChoice, confidence: 0.95, probabilities: [noneChoice: 0.95])
                }
            }
            return AIDecisionResponse(answers: answers)
        }
    }

    private final class ConcurrentChatMock: AIInferenceTransport, @unchecked Sendable {
        let metrics = OSAllocatedUnfairLock(initialState: (active: 0, maxActive: 0, calls: 0, batchGateCalls: 0, discoverCalls: 0))

        func probeHealth() async -> OMLXHealthStatus {
            .ready(loadedModels: ["qwen4-35b-a3b"])
        }

        func send(_ request: AIChatRequest) async throws -> AIChatResponse {
            metrics.withLock { m in
                m.active += 1
                m.calls += 1
                if request.schemaName == "batch_joint_gate" { m.batchGateCalls += 1 }
                if request.schemaName == "discover_offers" { m.discoverCalls += 1 }
                m.maxActive = max(m.maxActive, m.active)
            }
            defer {
                metrics.withLock { m in m.active -= 1 }
            }
            // Brief sleep so concurrent tasks overlap measurably.
            try await Task.sleep(for: .milliseconds(35))

            let json: String
            switch request.schemaName {
            case "batch_joint_gate":
                if case .text(let body) = request.userContent {
                    let lines = body.components(separatedBy: .newlines).filter { !$0.isEmpty }
                    let items: [String] = lines.enumerated().map { idx, line in
                        let isNoise = line.contains("验证码")
                        return #"{"id":\#(idx),"hasOffer":\#(isNoise ? "false" : "true"),"hasFact":false}"#
                    }
                    json = #"{"results":[\#(items.joined(separator: ","))]}"#
                } else {
                    json = #"{"results":[]}"#
                }
            case "discover_offers":
                json = #"{"offers":[{"issuer":"招商银行","title":"周五满100减20","benefit":"单笔满100元立减20元","category":"direct_discount","audience":"all","cadence":null,"deadline":"2026-12-31","path":null}]}"#
            case "extract_fit":
                json = #"{"issuer":"招商银行","clauses":[]}"#
            default:
                json = #"[]"#
            }
            return AIChatResponse(content: json, finishReason: "stop")
        }
    }

    private func createFixtureChatDB(at url: URL) throws {
        var db: OpaquePointer?
        guard sqlite3_open(url.path, &db) == SQLITE_OK, let db else {
            throw NSError(domain: "OneTimeBackfillTests", code: 1)
        }
        defer { sqlite3_close(db) }

        let schema = """
            CREATE TABLE handle (ROWID INTEGER PRIMARY KEY, id TEXT);
            CREATE TABLE message (ROWID INTEGER PRIMARY KEY, guid TEXT, handle_id INTEGER, text TEXT, attributedBody BLOB, date INTEGER, is_from_me INTEGER);
            CREATE TABLE attachment (ROWID INTEGER PRIMARY KEY, filename TEXT, mime_type TEXT);
            CREATE TABLE message_attachment_join (message_id INTEGER, attachment_id INTEGER);
            INSERT INTO handle (ROWID, id) VALUES (1, '95555');
        """
        guard sqlite3_exec(db, schema, nil, nil, nil) == SQLITE_OK else {
            throw NSError(domain: "OneTimeBackfillTests", code: 2)
        }

        // Include SMS spanning 3 years ago (must ALL be captured — no 1-year cutoff on SMS!)
        // plus OTP noise (must be gated out by local decision transport before hitting chat!).
        let now = Date()
        let rows: [(Int64, String, String, Date)] = [
            (1, "sms-old-3y", "【招商银行】3年前活动：周五满100减20", now.addingTimeInterval(-3 * 365 * 86_400)),
            (2, "sms-noise-1", "【招商银行】您的验证码是111222", now.addingTimeInterval(-200 * 86_400)),
            (3, "sms-offer-2", "【招商银行】周五满100减20餐饮立减", now.addingTimeInterval(-30 * 86_400)),
            (4, "sms-offer-3", "【招商银行】周五满100减20外卖专享", now.addingTimeInterval(-10 * 86_400)),
            (5, "sms-offer-4", "【招商银行】周五满100减20商超优惠", now.addingTimeInterval(-5 * 86_400)),
        ]
        for (id, guid, text, dt) in rows {
            let appleNs = Int64(dt.timeIntervalSinceReferenceDate * 1_000_000_000)
            let sql = "INSERT INTO message (ROWID, guid, handle_id, text, attributedBody, date, is_from_me) VALUES (?, ?, 1, ?, NULL, ?, 0);"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
                throw NSError(domain: "OneTimeBackfillTests", code: 3)
            }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_int64(stmt, 1, id)
            sqlite3_bind_text(stmt, 2, (guid as NSString).utf8String, -1, nil)
            sqlite3_bind_text(stmt, 3, (text as NSString).utf8String, -1, nil)
            sqlite3_bind_int64(stmt, 4, appleNs)
            guard sqlite3_step(stmt) == SQLITE_DONE else {
                throw NSError(domain: "OneTimeBackfillTests", code: 4)
            }
        }
    }

    @Test("runOneTimeInitialBackfill captures all SMS + 1-year selected WeChat, drains concurrently with hybrid gate, and auto-restores local mode")
    @MainActor
    func oneTimeBackfillEndToEnd() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("otb-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let chatDBURL = tempDir.appendingPathComponent("chat.db")
        try createFixtureChatDB(at: chatDBURL)

        let container = try DatabaseContainer(inMemory: true)
        let attachmentStore = try AttachmentStore(libraryRoot: tempDir.appendingPathComponent("attachments"))

        let nowTs = Int64(Date().timeIntervalSince1970)
        let recentWxTs = nowTs - 20 * 86_400
        let staleWxTs = nowTs - 90 * 86_400 // Older than 60-day group cutoff -> must be excluded!
        let bizWithinYearTs = nowTs - 180 * 86_400 // Inside 365-day official account cutoff -> must be kept!

        let wxTransport = MockWxDBTransport { req in
            let path = req.url?.path ?? ""
            if path.hasSuffix("/api/status") {
                return (200, Data(#"{"archive_uid":"u1","messages":50,"articles_total":3}"#.utf8))
            }
            if path.contains("gh_cmb") {
                let bizMsgs = """
                [
                  {"id":601,"msg_key":"wx:biz180","room_id":"gh_cmb","sender":"gh_cmb","sender_name":"招行信用卡","sent_ts":\(bizWithinYearTs),"sort_seq":1,"recalled":false,"text":"【招商银行】周五满100减20餐饮立减","attachments":[]}
                ]
                """
                return (200, Data(bizMsgs.utf8))
            }
            let msgs = """
            [
              {"id":502,"msg_key":"wx:recent","room_id":"grp1@chatroom","sender":"u1","sender_name":"群友A","sent_ts":\(recentWxTs),"sort_seq":1,"recalled":false,"text":"招行周五满100减20实测可用","attachments":[]},
              {"id":501,"msg_key":"wx:stale","room_id":"grp1@chatroom","sender":"u2","sender_name":"群友B","sent_ts":\(staleWxTs),"sort_seq":1,"recalled":false,"text":"90天前的旧群聊消息","attachments":[]}
            ]
            """
            return (200, Data(msgs.utf8))
        }

        let decisionMock = HybridDecisionMock()
        let chatMock = ConcurrentChatMock()
        let suiteName = "rf.test.otb.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let runtime = MacEngineRuntime(
            container: container,
            attachmentStore: attachmentStore,
            transport: chatMock,
            decisionTransport: decisionMock,
            wxDBTransport: wxTransport,
            notificationClient: NoOpNotificationClient(),
            chatDBURL: chatDBURL,
            defaults: defaults,
            useSystemKeychain: false
        )

        // Enable temporary remote 4090 concurrency + selected WeChat group.
        await runtime.saveAIPreferences(
            AIRuntimePreferences(
                localBaseURLString: "http://127.0.0.1:8000/v1",
                localChatModel: "Qwen3.5-4B-8bit",
                localDecisionModel: "d3-flash-oQ4e",
                remoteBackfillEnabled: true,
                remoteBaseURLString: "http://10.0.0.250:8080/v1",
                remoteModel: "qwen4-35b-a3b",
                remoteConcurrency: 6
            )
        )
        await runtime.saveWxDBPreferences(
            WxDBRuntimePreferences(
                enabled: true,
                baseURLString: "http://127.0.0.1:8787",
                selectedRooms: [
                    WxDBRoomSelection(roomId: "grp1@chatroom", title: "卡友群", kind: .group),
                    WxDBRoomSelection(roomId: "gh_cmb", title: "招行信用卡", kind: .biz),
                ]
            )
        )

        let result = await runtime.runOneTimeInitialBackfill(weChatGroupLookbackDays: 60, weChatOfficialLookbackDays: 365)

        // Full SMS (5 rows including 3-year-old SMS) + 60-day group (1 row; 90-day excluded) + 1-year biz (1 row at 180d).
        #expect(result.phase == .completed)
        #expect(result.smsCaptured == 5)
        #expect(result.weChatCaptured == 2)
        #expect(result.processedCount == 7)
        #expect(result.failedCount == 0)

        // Remote batch-20 gate screened all 7 text sources in 1 call, dropped the OTP noise,
        // and only dispatched the 6 real offer sources concurrently to Discover!
        let chatMetrics = chatMock.metrics.withLock { $0 }
        #expect(chatMetrics.batchGateCalls == 1)
        #expect(chatMetrics.discoverCalls == 6)
        #expect(chatMetrics.maxActive >= 2)

        // Completion timestamp persisted and remoteBackfillEnabled auto-disabled back to steady-state local oMLX.
        #expect(runtime.oneTimeBackfillCompletedAt != nil)
        #expect(runtime.aiPreferences.remoteBackfillEnabled == false)
    }
}
