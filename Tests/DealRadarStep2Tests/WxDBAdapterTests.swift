import CoreGraphics
import DealRadarCore
import DealRadarMacEngine
import Foundation
import ImageIO
import os
import Testing
import UniformTypeIdentifiers

@Suite("wx-db HTTP Pull Adapter")
struct WxDBAdapterTests {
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

    private func makeFixtureEnv() throws -> (DatabaseContainer, SourceRepository, AttachmentStore, URL) {
        let container = try DatabaseContainer(inMemory: true)
        let repo = SourceRepository(container: container)
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("wxdb-test-\(UUID().uuidString)")
        let store = try AttachmentStore(libraryRoot: tempDir)
        return (container, repo, store, tempDir)
    }

    @Test("probeStatus verifies Bearer token and maps 200 vs 401 cleanly")
    func probeStatusAuthAndSuccess() async throws {
        let transport = MockWxDBTransport { req in
            if req.value(forHTTPHeaderField: "Authorization") != "Bearer secret-token" {
                return (401, Data("unauthorized".utf8), [:])
            }
            let json = #"{"archive_uid":"uid-1","messages":12500,"articles_total":180}"#
            return (200, Data(json.utf8), ["Content-Type": "application/json"])
        }

        let adapter = WxDBAdapter(
            config: WxDBConfig(baseURL: URL(string: "http://127.0.0.1:8787")!, apiToken: "wrong"),
            transport: transport
        )
        #expect(await adapter.probeStatus() == .unauthorized)

        adapter.config = WxDBConfig(baseURL: URL(string: "http://127.0.0.1:8787")!, apiToken: "secret-token")
        #expect(await adapter.probeStatus() == .available(archiveUID: "uid-1", messageCount: 12500, articleCount: 180))
    }

    @Test("listSelectableRooms fetches group and biz rooms sorted pinned-first then recency")
    func listSelectableRoomsSorting() async throws {
        let transport = MockWxDBTransport { req in
            let kind = URLComponents(url: req.url!, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "kind" })?.value
            if kind == "group" {
                let json = #"{"total":1,"items":[{"room_id":"100@chatroom","title":"信用卡羊毛群","kind":"group","message_count":320,"last_ts":1700001000,"pinned_ts":null}]}"#
                return (200, Data(json.utf8), [:])
            }
            let json = #"{"total":1,"items":[{"room_id":"gh_cmb","title":"招商银行信用卡","kind":"biz","message_count":45,"last_ts":1700000500,"pinned_ts":1700000900}]}"#
            return (200, Data(json.utf8), [:])
        }

        let adapter = WxDBAdapter(
            config: WxDBConfig(baseURL: URL(string: "http://127.0.0.1:8787")!, apiToken: "tok"),
            transport: transport
        )
        let rooms = try await adapter.listSelectableRooms()
        #expect(rooms.count == 2)
        // Pinned official account ranks ahead of unpinned group even with earlier last_ts.
        #expect(rooms[0].roomId == "gh_cmb")
        #expect(rooms[1].roomId == "100@chatroom")
    }

    @Test("listSelectableRooms surfaces legacy non-gh_ bank official accounts classified as person and excludes real contacts")
    func listSelectableRoomsIncludesLegacyBankOfficialAccounts() async throws {
        let transport = MockWxDBTransport { req in
            let kind = URLComponents(url: req.url!, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "kind" })?.value
            switch kind {
            case "group":
                return (200, Data(#"{"total":0,"items":[]}"#.utf8), [:])
            case "biz":
                let json = #"{"total":1,"items":[{"room_id":"gh_7288643f1fe1","title":"中信银行信用卡","kind":"biz","message_count":670,"last_ts":1700003000,"pinned_ts":null}]}"#
                return (200, Data(json.utf8), [:])
            case "person":
                let json = """
                {"total":5,"items":[
                  {"room_id":"jinsuiqqcard","title":"农业银行信用卡","kind":"person","message_count":707,"last_ts":1700004000,"pinned_ts":null},
                  {"room_id":"cmb4008205555","title":"招商银行信用卡","kind":"person","message_count":137,"last_ts":1700002000,"pinned_ts":null},
                  {"room_id":"wxid_abc123","title":"农行 春晓","kind":"person","message_count":24,"last_ts":1700005000,"pinned_ts":null},
                  {"room_id":"259849854@openim","title":"建行王安琪","kind":"person","message_count":63,"last_ts":1700006000,"pinned_ts":null},
                  {"room_id":"mcdonalds888","title":"麦当劳","kind":"person","message_count":71,"last_ts":1700007000,"pinned_ts":null}
                ]}
                """
                return (200, Data(json.utf8), [:])
            default:
                return (200, Data(#"{"total":0,"items":[]}"#.utf8), [:])
            }
        }

        let adapter = WxDBAdapter(
            config: WxDBConfig(baseURL: URL(string: "http://127.0.0.1:8787")!, apiToken: "tok"),
            transport: transport
        )
        let rooms = try await adapter.listSelectableRooms()
        #expect(rooms.map(\.roomId) == ["jinsuiqqcard", "gh_7288643f1fe1", "cmb4008205555"])
        #expect(rooms.allSatisfy { $0.roomKind == .biz })
    }

    @Test("pollLive uses 5-minute rewind with all 3 keyset params, deduplicates msg_key, separates quotes, and downloads posters")
    func pollLiveRewindQuotesAndBlobs() async throws {
        let (_, repo, attachments, tempDir) = try makeFixtureEnv()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let samplePNG = try makeValidPNG(width: 600, height: 800)
        let callCounter = OSAllocatedUnfairLock(initialState: 0)

        let transport = MockWxDBTransport { req in
            let path = req.url?.path ?? ""
            if path.hasPrefix("/blob/") {
                return (200, samplePNG, ["Content-Type": "image/png"])
            }
            let count: Int = callCounter.withLock { value in
                value += 1
                return value
            }
            if count == 1 {
                let json = """
                [
                  {
                    "id": 101,
                    "msg_key": "srv:grp:101",
                    "room_id": "100@chatroom",
                    "sender": "wxid_alice",
                    "sender_name": "Alice",
                    "sent_ts": 1700001000,
                    "sort_seq": 2,
                    "recalled": false,
                    "text": "实测招行周五满 100 减 20 还有名额",
                    "reply_preview": {"sender_name": "Bob", "text": "这个活动名额还在吗？"},
                    "attachments": [
                      {"slot": "main", "role": "image", "blob_sha256": "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", "filename": "poster.png", "mime": "image/png", "ocr_text": "周五满100减20"}
                    ]
                  }
                ]
                """
                return (200, Data(json.utf8), [:])
            } else {
                // Second poll returns the old message (within 5-min rewind) PLUS a delayed out-of-order message!
                let json = """
                [
                  {
                    "id": 101,
                    "msg_key": "srv:grp:101",
                    "room_id": "100@chatroom",
                    "sender": "wxid_alice",
                    "sender_name": "Alice",
                    "sent_ts": 1700001000,
                    "sort_seq": 2,
                    "recalled": false,
                    "text": "实测招行周五满 100 减 20 还有名额",
                    "attachments": []
                  },
                  {
                    "id": 105,
                    "msg_key": "srv:grp:105",
                    "room_id": "100@chatroom",
                    "sender": "wxid_carol",
                    "sender_name": "Carol",
                    "sent_ts": 1700000900,
                    "sort_seq": 1,
                    "recalled": false,
                    "text": "补传消息：交行最红星期五已开放报名",
                    "attachments": []
                  }
                ]
                """
                return (200, Data(json.utf8), [:])
            }
        }

        let room = WxDBRoomSelection(roomId: "100@chatroom", title: "卡友群", kind: .group)
        let adapter = WxDBAdapter(
            config: WxDBConfig(baseURL: URL(string: "http://127.0.0.1:8787")!, apiToken: "tok", selectedRooms: [room]),
            sourceRepository: repo,
            attachmentStore: attachments,
            transport: transport
        )

        let first = try await adapter.pollLive(limit: 50)
        #expect(first.capturedSources.count == 1)
        let src1 = first.capturedSources[0]
        #expect(src1.kind == .wxGroup)
        #expect(src1.upstreamId == "srv:grp:101")
        #expect(src1.assetHashes.count == 1)
        #expect(src1.evidenceBlocks.first?.quoted == true)
        #expect(src1.evidenceBlocks.first?.author == "Bob")
        #expect(src1.evidenceBlocks.contains { !$0.quoted && $0.text.contains("招行周五满 100 减 20") })
        #expect(src1.evidenceBlocks.contains { $0.text == "周五满100减20" })

        let second = try await adapter.pollLive(limit: 50)
        // Old msg_key deduplicated; delayed out-of-order msg 105 captured via 5-minute rewind!
        #expect(second.capturedSources.count == 1)
        #expect(second.capturedSources[0].upstreamId == "srv:grp:105")

        // Verify ALL THREE keyset cursor parameters were passed on the second poll.
        let secondMsgReq = transport.requests.last { $0.url?.path.contains("/messages") == true }!
        let q = Dictionary(
            uniqueKeysWithValues: (URLComponents(url: secondMsgReq.url!, resolvingAgainstBaseURL: false)?.queryItems ?? [])
                .map { ($0.name, $0.value ?? "") }
        )
        #expect(q["after_ts"] == String(1700001000 - WxDBAdapter.liveRewindSeconds))
        #expect(q["after_seq"] == "0")
        #expect(q["after_id"] == "0")
    }

    @Test("pending articles upgrade source revision when wx-db reaches partial/complete and respect backoff")
    func pendingArticleUpgradeAndBackfillCursor() async throws {
        let (_, repo, attachments, tempDir) = try makeFixtureEnv()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let clockState = OSAllocatedUnfairLock(initialState: (
            now: Date(timeIntervalSince1970: 1_700_000_000),
            articleState: "pending"
        ))

        let transport = MockWxDBTransport { req in
            let path = req.url?.path ?? ""
            if path.contains("/api/articles/55") {
                let state = clockState.withLock { $0.articleState }
                let html = state == "partial"
                    ? "<article><h1>12月餐饮立减</h1><p>每周五单笔满100元立减20元&amp;限2次。</p></article>"
                    : ""
                let json = """
                {"id":55,"canonical_url":"https://mp.weixin.qq.com/s/abc","publisher_name":"招行信用卡","title":"12月餐饮立减","capture_state":"\(state)","safe_html":"\(html)"}
                """
                return (200, Data(json.utf8), [:])
            }
            // Messages endpoint: return empty on follow-up after_ts poll, 1 message on initial poll.
            if req.url?.query?.contains("after_ts=") == true {
                return (200, Data("[]".utf8), [:])
            }
            let json = """
            [
              {
                "id": 201,
                "msg_key": "srv:biz:201",
                "room_id": "gh_cmb",
                "sender": "gh_cmb",
                "sender_name": "招行信用卡",
                "sent_ts": 1700000000,
                "sort_seq": 1,
                "recalled": false,
                "text": "",
                "attachments": [],
                "articles": [
                  {"article_id": 55, "item_index": 0, "title": "12月餐饮立减", "publisher_name": "招行信用卡", "canonical_url": "https://mp.weixin.qq.com/s/abc", "capture_state": "pending"}
                ]
              }
            ]
            """
            return (200, Data(json.utf8), [:])
        }

        let room = WxDBRoomSelection(roomId: "gh_cmb", title: "招行信用卡", kind: .biz)
        let adapter = WxDBAdapter(
            config: WxDBConfig(baseURL: URL(string: "http://127.0.0.1:8787")!, apiToken: "tok", selectedRooms: [room]),
            sourceRepository: repo,
            attachmentStore: attachments,
            transport: transport,
            nowProvider: { clockState.withLock { $0.now } }
        )

        let p1 = try await adapter.pollLive(limit: 50)
        #expect(p1.capturedSources.count == 1)
        let initial = p1.capturedSources[0]
        #expect(initial.kind == .wxOfficial)
        #expect(initial.revision == 1)

        // Advance past 2-minute initial backoff and flip wx-db article to `partial` (body already archived!).
        clockState.withLock { state in
            state.now = state.now.addingTimeInterval(180)
            state.articleState = "partial"
        }
        let p2 = try await adapter.pollLive(limit: 50)
        #expect(p2.capturedSources.count == 1)
        let upgraded = p2.capturedSources[0]
        #expect(upgraded.id == initial.id)
        #expect(upgraded.revision == 2)
        #expect(upgraded.rawText.contains("每周五单笔满100元立减20元&限2次。"))
    }

    @Test("resolveContextWebURL resolves exact around=id deep link by msg_key and falls back to room URL")
    func resolveContextWebURLDeepLinkAndFallback() async throws {
        let transport = MockWxDBTransport { req in
            let urlStr = req.url?.absoluteString ?? ""
            if urlStr.contains("room_hit") {
                let json = """
                [
                  {
                    "id": 987654,
                    "msg_key": "srv:room_hit@chatroom:555",
                    "room_id": "room_hit@chatroom",
                    "sender": "wxid_a",
                    "sent_ts": 1766000000,
                    "sort_seq": 1,
                    "msg_type": 1,
                    "text": "招行周五满减"
                  }
                ]
                """
                return (200, Data(json.utf8), ["Content-Type": "application/json"])
            }
            return (503, Data("offline".utf8), [:])
        }

        let adapter = WxDBAdapter(
            config: WxDBConfig(baseURL: URL(string: "https://wxdb.zshrc.dev/")!, apiToken: "tok"),
            transport: transport
        )
        let received = ISO8601Timestamp.string(from: Date(timeIntervalSince1970: 1766000000))

        let hitSource = SourceRecord(
            id: "src-1",
            kind: .wxGroup,
            streamKey: "wxdb:room_hit@chatroom",
            upstreamId: "srv:room_hit@chatroom:555",
            receivedAt: received,
            rawText: "招行周五满减"
        )
        let exactURL = await adapter.resolveContextWebURL(for: hitSource)
        #expect(exactURL?.absoluteString == "https://wxdb.zshrc.dev/chat/room_hit%40chatroom?around=987654")

        let missSource = SourceRecord(
            id: "src-2",
            kind: .wxGroup,
            streamKey: "wxdb:room_offline@chatroom",
            upstreamId: "srv:room_offline@chatroom:999",
            receivedAt: received,
            rawText: "离线回退"
        )
        let fallbackURL = await adapter.resolveContextWebURL(for: missSource)
        #expect(fallbackURL?.absoluteString == "https://wxdb.zshrc.dev/chat/room_offline%40chatroom")

        // Non-wxdb sources return nil.
        let smsSource = SourceRecord(
            id: "src-3",
            kind: .messages,
            streamKey: "messages:default",
            upstreamId: "123",
            receivedAt: received,
            rawText: "短信"
        )
        #expect(await adapter.resolveContextWebURL(for: smsSource) == nil)
    }

    @Test("pending_images tracks thumb-only WeChat images and captures them once wx-db upgrades to original")
    func pendingImageUpgradeCapturesFullResPoster() async throws {
        let (_, repo, attachments, tempDir) = try makeFixtureEnv()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let posterPNG = try makeValidPNG(width: 750, height: 1200)
        let sha = String(repeating: "b", count: 64)
        let state = OSAllocatedUnfairLock(initialState: (
            now: Date(timeIntervalSince1970: 1_700_000_000),
            upgraded: false
        ))

        let transport = MockWxDBTransport { req in
            let path = req.url?.path ?? ""
            if path.hasPrefix("/blob/") {
                return (200, posterPNG, ["Content-Type": "image/png"])
            }
            let isUpgraded = state.withLock { $0.upgraded }
            let query = req.url?.query ?? ""
            // Return the pending-image message when polled initially or when refreshed around sent_ts=1700000000.
            if query.contains("after_ts=1699999999") || !query.contains("after_ts=") {
                let quality = isUpgraded ? "original" : "thumb"
                let json = """
                [
                  {
                    "id": 301,
                    "msg_key": "srv:grp:img301",
                    "room_id": "100@chatroom",
                    "sender": "wxid_bob",
                    "sender_name": "Bob",
                    "sent_ts": 1700000000,
                    "sort_seq": 1,
                    "recalled": false,
                    "text": "",
                    "attachments": [
                      {"slot": "main", "role": "image", "quality": "\(quality)", "blob_sha256": "\(sha)", "filename": "promo.png", "mime": "image/png"}
                    ]
                  }
                ]
                """
                return (200, Data(json.utf8), [:])
            }
            return (200, Data("[]".utf8), [:])
        }

        let room = WxDBRoomSelection(roomId: "100@chatroom", title: "卡友群", kind: .group)
        let adapter = WxDBAdapter(
            config: WxDBConfig(baseURL: URL(string: "http://127.0.0.1:8787")!, apiToken: "tok", selectedRooms: [room]),
            sourceRepository: repo,
            attachmentStore: attachments,
            transport: transport,
            nowProvider: { state.withLock { $0.now } }
        )

        // First poll sees only `quality: "thumb"` -> does not create a blurry source, records tracker.
        let p1 = try await adapter.pollLive(limit: 50)
        #expect(p1.capturedSources.isEmpty)

        // Advance past 2-minute backoff and flip wx-db image to `original`.
        state.withLock {
            $0.now = $0.now.addingTimeInterval(180)
            $0.upgraded = true
        }
        let p2 = try await adapter.pollLive(limit: 50)
        #expect(p2.capturedSources.count == 1)
        #expect(p2.capturedSources[0].upstreamId == "srv:grp:img301")
        #expect(p2.capturedSources[0].assetHashes.count == 1)
    }

    @Test("24h reconciliation captures delayed out-of-order messages older than 30-minute rewind window")
    func periodicReconcileCapturesDelayedMessages() async throws {
        let (_, repo, attachments, tempDir) = try makeFixtureEnv()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let nowLock = OSAllocatedUnfairLock(initialState: Date(timeIntervalSince1970: 1_700_010_000))
        let includeDelayed = OSAllocatedUnfairLock(initialState: false)

        let transport = MockWxDBTransport { req in
            let q = Dictionary(
                uniqueKeysWithValues: (URLComponents(url: req.url!, resolvingAgainstBaseURL: false)?.queryItems ?? [])
                    .map { ($0.name, $0.value ?? "") }
            )
            let afterTs = Int64(q["after_ts"] ?? "0") ?? 0
            let showDelayed = includeDelayed.withLock { $0 }
            if !q.keys.contains("after_ts") {
                let json = """
                [{"id":500,"msg_key":"srv:grp:500","room_id":"100@chatroom","sender":"u1","sender_name":"A","sent_ts":1700010000,"sort_seq":1,"recalled":false,"text":"最新消息","attachments":[]}]
                """
                return (200, Data(json.utf8), [:])
            }
            // Delayed message has sent_ts = 1700002000 (8000s older than cursor -> outside 1800s rewind, inside 24h reconcile).
            if showDelayed && afterTs < 1_700_002_000 {
                let json = """
                [
                  {"id":599,"msg_key":"srv:grp:delayed","room_id":"100@chatroom","sender":"u2","sender_name":"B","sent_ts":1700002000,"sort_seq":1,"recalled":false,"text":"延迟2小时同步的建行满减活动","attachments":[]},
                  {"id":500,"msg_key":"srv:grp:500","room_id":"100@chatroom","sender":"u1","sender_name":"A","sent_ts":1700010000,"sort_seq":1,"recalled":false,"text":"最新消息","attachments":[]}
                ]
                """
                return (200, Data(json.utf8), [:])
            }
            return (200, Data("[]".utf8), [:])
        }

        let room = WxDBRoomSelection(roomId: "100@chatroom", title: "卡友群", kind: .group)
        let adapter = WxDBAdapter(
            config: WxDBConfig(baseURL: URL(string: "http://127.0.0.1:8787")!, apiToken: "tok", selectedRooms: [room]),
            sourceRepository: repo,
            attachmentStore: attachments,
            transport: transport,
            nowProvider: { nowLock.withLock { $0 } }
        )

        let p1 = try await adapter.pollLive(limit: 50)
        #expect(p1.capturedSources.map(\.upstreamId) == ["srv:grp:500"])

        // 35 minutes later, a delayed message synced into wx-db with sent_ts 2+ hours earlier.
        includeDelayed.withLock { $0 = true }
        nowLock.withLock { $0 = $0.addingTimeInterval(2_100) }
        let p2 = try await adapter.pollLive(limit: 50)
        #expect(p2.capturedSources.map(\.upstreamId) == ["srv:grp:delayed"])
    }

    @Test("sparse-text official articles attach static promo posters for VLM while filtering GIFs, thin buttons, and undecodable blobs")
    func sparseOfficialArticleExtractsContentPostersOnly() async throws {
        let (_, repo, attachments, tempDir) = try makeFixtureEnv()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let posterSHA = String(repeating: "c", count: 64)
        let buttonSHA = String(repeating: "d", count: 64)
        let gifSHA = String(repeating: "e", count: 64)
        let corruptSHA = String(repeating: "f", count: 64)

        let posterData = try makeValidPNG(width: 750, height: 1100)
        let buttonStripData = try makeValidPNG(width: 750, height: 121)
        let gifHeaderData = Data("GIF89a\u{01}\u{00}\u{01}\u{00}".utf8)
        let rawHEVCData = Data([0x00, 0x00, 0x00, 0x01, 0x40, 0x01, 0x0C, 0x01, 0xFF, 0xFF])

        let transport = MockWxDBTransport { req in
            let path = req.url?.path ?? ""
            if path.contains(posterSHA) { return (200, posterData, ["Content-Type": "image/png"]) }
            if path.contains(buttonSHA) { return (200, buttonStripData, ["Content-Type": "image/png"]) }
            if path.contains(gifSHA) { return (200, gifHeaderData, ["Content-Type": "image/gif"]) }
            if path.contains(corruptSHA) { return (200, rawHEVCData, ["Content-Type": "image/jpeg"]) }
            if path.contains("/api/articles/99") {
                let html = "<article><img src=\\\"/blob/\(gifSHA)\\\"><img src=\\\"/blob/\(posterSHA)\\\"><img src=\\\"/blob/\(buttonSHA)\\\"><img src=\\\"/blob/\(corruptSHA)\\\"><p>以上内容为广告</p></article>"
                let json = """
                {"id":99,"canonical_url":"https://mp.weixin.qq.com/s/ccb","publisher_name":"中国建设银行","title":"建行支付立减金活动合集","capture_state":"complete","safe_html":"\(html)"}
                """
                return (200, Data(json.utf8), [:])
            }
            let json = """
            [
              {
                "id": 401,
                "msg_key": "srv:biz:401",
                "room_id": "gh_ccb",
                "sender": "gh_ccb",
                "sender_name": "中国建设银行",
                "sent_ts": 1700000000,
                "sort_seq": 1,
                "recalled": false,
                "text": "",
                "attachments": [],
                "articles": [
                  {"article_id": 99, "item_index": 0, "title": "建行支付立减金活动合集", "publisher_name": "中国建设银行", "canonical_url": "https://mp.weixin.qq.com/s/ccb", "capture_state": "complete"}
                ]
              }
            ]
            """
            return (200, Data(json.utf8), [:])
        }

        let room = WxDBRoomSelection(roomId: "gh_ccb", title: "中国建设银行", kind: .biz)
        let adapter = WxDBAdapter(
            config: WxDBConfig(baseURL: URL(string: "http://127.0.0.1:8787")!, apiToken: "tok", selectedRooms: [room]),
            sourceRepository: repo,
            attachmentStore: attachments,
            transport: transport
        )

        let res = try await adapter.pollLive(limit: 50)
        #expect(res.capturedSources.count == 1)
        let src = res.capturedSources[0]
        // Only the 750x1100 static poster should be attached (GIF, 750x121 button strip, and corrupt HEVC all filtered out).
        #expect(src.assetHashes.count == 1)
    }
}
