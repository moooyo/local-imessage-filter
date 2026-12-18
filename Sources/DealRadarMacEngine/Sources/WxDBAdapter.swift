import DealRadarAI
import DealRadarCore
import Foundation

// MARK: - Public Configuration, Status & Room Contracts

public enum WxDBAvailability: Equatable, Sendable {
    case available(archiveUID: String, messageCount: Int, articleCount: Int)
    case unconfigured
    case unauthorized
    case unavailable(reason: String)

    public var isAvailable: Bool {
        if case .available = self { return true }
        return false
    }
}

public enum WxDBRoomKind: String, Codable, Hashable, CaseIterable, Sendable {
    case group
    case biz

    public var displayTitle: String {
        switch self {
        case .group: return "微信群聊"
        case .biz: return "公众号"
        }
    }
}

public struct WxDBRoomSelection: Codable, Hashable, Identifiable, Sendable {
    public let roomId: String
    public var title: String
    public var kind: WxDBRoomKind

    public var id: String { roomId }

    public init(roomId: String, title: String, kind: WxDBRoomKind) {
        self.roomId = roomId
        self.title = title
        self.kind = kind
    }
}

public struct WxDBConfig: Equatable, Sendable {
    public var baseURL: URL
    public var apiToken: String?
    public var selectedRooms: [WxDBRoomSelection]

    public init(
        baseURL: URL = URL(string: "http://127.0.0.1:8787")!,
        apiToken: String? = nil,
        selectedRooms: [WxDBRoomSelection] = []
    ) {
        self.baseURL = baseURL
        let trimmed = apiToken?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.apiToken = (trimmed?.isEmpty == false) ? trimmed : nil
        self.selectedRooms = selectedRooms
    }
}

public struct WxDBRoomSummary: Codable, Equatable, Identifiable, Sendable {
    public let roomId: String
    public let title: String
    public let kind: String
    public let messageCount: Int
    public let lastTs: Int64
    public let lastPreview: String?
    public let pinnedTs: Int64?

    public var id: String { roomId }

    public var roomKind: WxDBRoomKind? {
        WxDBRoomKind(rawValue: kind)
    }

    enum CodingKeys: String, CodingKey {
        case roomId = "room_id"
        case title
        case kind
        case messageCount = "message_count"
        case lastTs = "last_ts"
        case lastPreview = "last_preview"
        case pinnedTs = "pinned_ts"
    }

    public init(
        roomId: String,
        title: String,
        kind: String,
        messageCount: Int = 0,
        lastTs: Int64 = 0,
        lastPreview: String? = nil,
        pinnedTs: Int64? = nil
    ) {
        self.roomId = roomId
        self.title = title
        self.kind = kind
        self.messageCount = messageCount
        self.lastTs = lastTs
        self.lastPreview = lastPreview
        self.pinnedTs = pinnedTs
    }
}

public enum WxDBClientError: Error, Equatable, LocalizedError, Sendable {
    case unconfigured
    case unauthorized
    case httpError(statusCode: Int, body: String)
    case invalidResponse(String)

    public var errorDescription: String? {
        switch self {
        case .unconfigured:
            return "尚未配置 wx-db 服务地址。"
        case .unauthorized:
            return "wx-db API Token 无效或缺失（HTTP 401）。"
        case .httpError(let code, let body):
            return "wx-db 请求失败（HTTP \(code)）：\(body.prefix(160))"
        case .invalidResponse(let detail):
            return "wx-db 响应解析失败：\(detail)"
        }
    }
}

// MARK: - Injectable HTTP Transport

public protocol WxDBHTTPTransport: Sendable {
    func perform(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

public struct URLSessionWxDBTransport: WxDBHTTPTransport, Sendable {
    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    public func perform(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw WxDBClientError.invalidResponse("non_http_response")
        }
        return (data, http)
    }
}

// MARK: - WxDBAdapter (Pull-only HTTP Integration, Zero Direct WeChat Access)

/// Pulls user-selected WeChat groups (`wx_group`) and official-account rooms (`wx_official`)
/// from an external `wx-db` HTTP API (`wx-db web`).
/// - Always passes all three keyset cursor parameters `(after_ts, after_seq, after_id)` / `(before_ts, before_seq, before_id)`.
/// - Uses a 5-minute rewind window on live polls paired with `(stream_key, upstream_id = msg_key)` idempotency so
///   out-of-order delayed sync messages are never skipped.
/// - Consumes offline-captured article HTML on `partial` or `complete`, with bounded exponential-backoff + 7-day TTL
///   for `pending` articles (preventing endless retries on unsigned WeChat URLs).
public final class WxDBAdapter: SourceAdapter, @unchecked Sendable {
    public static let liveRewindSeconds: Int64 = 300
    public static let pendingArticleTTLSeconds: Int64 = 7 * 24 * 3600
    public static let maxPendingArticleChecksPerPoll = 16
    private static let maxArticlePlainTextChars = 16_000
    private static let maxPendingArticleAttempts = 12
    private static let offerArticleTitleKeywords: [String] = [
        "立减金", "返现", "满减", "刷卡金", "优惠", "活动", "合集",
        "权益", "开卡", "首刷", "新客", "新户", "达标", "积分", "里程", "领券", "福利",
    ]

    public let streamKey: String = "wxdb:selected"

    private let lock = NSLock()
    private var _config: WxDBConfig?
    private let sourceRepo: SourceRepository?
    private let attachmentStore: AttachmentStore?
    private let transport: any WxDBHTTPTransport
    private let nowProvider: @Sendable () -> Date

    public var config: WxDBConfig? {
        get { lock.withLock { _config } }
        set { lock.withLock { _config = newValue } }
    }

    public init(
        config: WxDBConfig? = nil,
        sourceRepository: SourceRepository? = nil,
        attachmentStore: AttachmentStore? = nil,
        transport: any WxDBHTTPTransport = URLSessionWxDBTransport(),
        nowProvider: @escaping @Sendable () -> Date = { Date() }
    ) {
        self._config = config
        self.sourceRepo = sourceRepository
        self.attachmentStore = attachmentStore
        self.transport = transport
        self.nowProvider = nowProvider
    }

    // MARK: - Health & Room Discovery

    public func checkAvailability() -> WxDBAvailability {
        guard config != nil else { return .unconfigured }
        return .unavailable(reason: "尚未检测 wx-db 连接")
    }

    public func probeStatus() async -> WxDBAvailability {
        guard let cfg = config else { return .unconfigured }
        do {
            let data = try await getJSON(path: "/api/status", queryItems: [], config: cfg, timeout: 6)
            let status = try JSONDecoder().decode(StatusResponse.self, from: data)
            return .available(
                archiveUID: status.archiveUid,
                messageCount: status.messages,
                articleCount: status.articlesTotal
            )
        } catch WxDBClientError.unauthorized {
            return .unauthorized
        } catch {
            return .unavailable(reason: error.localizedDescription)
        }
    }

    /// Lists selectable WeChat groups (`group`) and official accounts (`biz`) from `wx-db`.
    public func listSelectableRooms(query: String? = nil, limitPerKind: Int = 500) async throws -> [WxDBRoomSummary] {
        guard let cfg = config else { throw WxDBClientError.unconfigured }
        let clampedLimit = max(1, min(1000, limitPerKind))
        var results: [WxDBRoomSummary] = []

        for kind in WxDBRoomKind.allCases {
            var items = [
                URLQueryItem(name: "kind", value: kind.rawValue),
                URLQueryItem(name: "limit", value: String(clampedLimit)),
            ]
            if let q = query?.trimmingCharacters(in: .whitespacesAndNewlines), !q.isEmpty {
                items.append(URLQueryItem(name: "q", value: q))
            }
            let data = try await getJSON(path: "/api/rooms", queryItems: items, config: cfg, timeout: 15)
            let page = try JSONDecoder().decode(RoomsPageResponse.self, from: data)
            results.append(contentsOf: page.items)
        }

        return results.sorted { lhs, rhs in
            let lp = (lhs.pinnedTs ?? 0) > 0
            let rp = (rhs.pinnedTs ?? 0) > 0
            if lp != rp { return lp }
            if lhs.lastTs != rhs.lastTs { return lhs.lastTs > rhs.lastTs }
            return lhs.title < rhs.title
        }
    }

    // MARK: - SourceAdapter (Live Poll + Resumable Backfill)

    public func pollLive(limit: Int = 100) async throws -> SourcePageResult {
        guard let cfg = config else { throw WxDBClientError.unconfigured }
        guard let sourceRepo else {
            return SourcePageResult(capturedSources: [], rawRowCount: 0, reachedEnd: true)
        }
        guard !cfg.selectedRooms.isEmpty else {
            return SourcePageResult(capturedSources: [], rawRowCount: 0, reachedEnd: true)
        }

        let perRoomLimit = max(1, min(200, limit))
        var captured: [SourceRecord] = []
        var totalRaw = 0
        var reachedEnd = true

        for room in cfg.selectedRooms {
            let liveKey = Self.liveCursorKey(roomId: room.roomId)
            let backfillKey = Self.backfillCursorKey(roomId: room.roomId)
            let existingLive = try sourceRepo.readKV(MessageCursor.self, key: liveKey)

            let rows: [WebMessageRow]
            if let cursor = existingLive {
                // 5-minute rewind window defends against delayed/out-of-order Mac sync uploads;
                // (stream_key, upstream_id = msg_key) keeps capture strictly idempotent.
                let rewindTs = max(0, cursor.sentTs - Self.liveRewindSeconds)
                rows = try await fetchRoomMessages(
                    roomId: room.roomId,
                    queryItems: [
                        URLQueryItem(name: "after_ts", value: String(rewindTs)),
                        URLQueryItem(name: "after_seq", value: "0"),
                        URLQueryItem(name: "after_id", value: "0"),
                        URLQueryItem(name: "limit", value: String(perRoomLimit)),
                    ],
                    config: cfg
                )
            } else {
                // First contact for this room: grab the newest page and seed both live & backfill cursors.
                rows = try await fetchRoomMessages(
                    roomId: room.roomId,
                    queryItems: [
                        URLQueryItem(name: "limit", value: String(perRoomLimit)),
                    ],
                    config: cfg
                )
            }

            totalRaw += rows.count
            if rows.count >= perRoomLimit {
                reachedEnd = false
            }

            var maxCursor = existingLive
            var minCursor: MessageCursor?
            for row in rows {
                let rowCursor = MessageCursor(sentTs: row.sentTs, sortSeq: row.sortSeq, id: row.id)
                if maxCursor == nil || rowCursor > maxCursor! {
                    maxCursor = rowCursor
                }
                if minCursor == nil || rowCursor < minCursor! {
                    minCursor = rowCursor
                }
                if let saved = try await ingestMessage(row, room: room, config: cfg, sourceRepo: sourceRepo) {
                    captured.append(saved)
                }
            }

            let nowISO = ISO8601Timestamp.string(from: nowProvider())
            if let maxCursor {
                try sourceRepo.writeKV(maxCursor, key: liveKey, now: nowISO)
            }
            if existingLive == nil, let minCursor {
                try sourceRepo.writeKV(minCursor, key: backfillKey, now: nowISO)
            }
        }

        let refreshedArticles = try await refreshPendingArticles(config: cfg, sourceRepo: sourceRepo)
        captured.append(contentsOf: refreshedArticles)

        return SourcePageResult(capturedSources: captured, rawRowCount: totalRaw, reachedEnd: reachedEnd)
    }

    public func stepBackfill(pageSize: Int = 100) async throws -> SourcePageResult {
        try await stepBackfill(pageSize: pageSize, minTimestamp: nil)
    }

    /// Walks backward through selected rooms using `before_ts / before_seq / before_id`.
    /// When `minTimestamp` (Unix seconds) is set, messages older than `minTimestamp` are skipped and
    /// each room is marked done as soon as its page reaches across that cutoff.
    public func stepBackfill(pageSize: Int = 100, minTimestamp: Int64?) async throws -> SourcePageResult {
        try await stepBackfill(pageSize: pageSize, groupMinTimestamp: minTimestamp, bizMinTimestamp: minTimestamp)
    }

    /// Walks backward through selected rooms with independent Unix-second cutoffs for WeChat groups
    /// (`groupMinTimestamp`) and official accounts (`bizMinTimestamp`).
    public func stepBackfill(
        pageSize: Int = 100,
        groupMinTimestamp: Int64?,
        bizMinTimestamp: Int64?
    ) async throws -> SourcePageResult {
        guard let cfg = config else { throw WxDBClientError.unconfigured }
        guard let sourceRepo else {
            return SourcePageResult(capturedSources: [], rawRowCount: 0, reachedEnd: true)
        }
        guard !cfg.selectedRooms.isEmpty else {
            return SourcePageResult(capturedSources: [], rawRowCount: 0, reachedEnd: true)
        }

        let perRoomLimit = max(1, min(200, pageSize))
        var captured: [SourceRecord] = []
        var totalRaw = 0
        var allRoomsReachedEnd = true

        for room in cfg.selectedRooms {
            let doneKey = Self.backfillDoneKey(roomId: room.roomId)
            if (try sourceRepo.readKV(Bool.self, key: doneKey)) == true {
                continue
            }

            let roomMinTimestamp = (room.kind == .group) ? groupMinTimestamp : bizMinTimestamp
            let backfillKey = Self.backfillCursorKey(roomId: room.roomId)
            let liveKey = Self.liveCursorKey(roomId: room.roomId)
            let cursor = try sourceRepo.readKV(MessageCursor.self, key: backfillKey)

            // If a prior run already walked past the configured cutoff, finalize immediately without extra HTTP calls.
            if let cursor, let roomMinTimestamp, cursor.sentTs < roomMinTimestamp {
                let nowISO = ISO8601Timestamp.string(from: nowProvider())
                try sourceRepo.writeKV(true, key: doneKey, now: nowISO)
                continue
            }

            var queryItems = [URLQueryItem(name: "limit", value: String(perRoomLimit))]
            if let cursor {
                queryItems.append(URLQueryItem(name: "before_ts", value: String(cursor.sentTs)))
                queryItems.append(URLQueryItem(name: "before_seq", value: String(cursor.sortSeq)))
                queryItems.append(URLQueryItem(name: "before_id", value: String(cursor.id)))
            }

            let rows = try await fetchRoomMessages(roomId: room.roomId, queryItems: queryItems, config: cfg)
            totalRaw += rows.count

            var oldest = cursor
            var newest = try sourceRepo.readKV(MessageCursor.self, key: liveKey)
            var reachedCutoff = false

            for row in rows {
                let rowCursor = MessageCursor(sentTs: row.sentTs, sortSeq: row.sortSeq, id: row.id)
                if oldest == nil || rowCursor < oldest! {
                    oldest = rowCursor
                }
                if newest == nil || rowCursor > newest! {
                    newest = rowCursor
                }
                if let roomMinTimestamp, row.sentTs < roomMinTimestamp {
                    reachedCutoff = true
                    continue
                }
                if let saved = try await ingestMessage(row, room: room, config: cfg, sourceRepo: sourceRepo) {
                    captured.append(saved)
                }
            }

            let nowISO = ISO8601Timestamp.string(from: nowProvider())
            if let oldest {
                try sourceRepo.writeKV(oldest, key: backfillKey, now: nowISO)
            }
            if let newest {
                try sourceRepo.writeKV(newest, key: liveKey, now: nowISO)
            }
            if rows.count < perRoomLimit || reachedCutoff {
                try sourceRepo.writeKV(true, key: doneKey, now: nowISO)
            } else {
                allRoomsReachedEnd = false
            }
        }

        let refreshedArticles = (try? await refreshPendingArticles(config: cfg, sourceRepo: sourceRepo)) ?? []
        captured.append(contentsOf: refreshedArticles)

        return SourcePageResult(capturedSources: captured, rawRowCount: totalRaw, reachedEnd: allRoomsReachedEnd)
    }

    // MARK: - Message & Article Ingestion

    private func ingestMessage(
        _ row: WebMessageRow,
        room: WxDBRoomSelection,
        config: WxDBConfig,
        sourceRepo: SourceRepository
    ) async throws -> SourceRecord? {
        guard !row.recalled else { return nil }

        let stream = Self.roomStreamKey(room.roomId)
        let nowDate = nowProvider()
        let nowISO = ISO8601Timestamp.string(from: nowDate)
        let receivedDate = Date(timeIntervalSince1970: TimeInterval(row.sentTs))
        let receivedISO = ISO8601Timestamp.string(from: receivedDate)
        let sourceID = DeterministicUUID.make(name: "wxdb:\(stream):\(row.msgKey)")

        // Skip re-downloading blobs/articles if we already captured this exact upstream message.
        if let existing = try sourceRepo.fetchSource(id: sourceID) {
            _ = existing
            return nil
        }

        var blocks: [SourceBlock] = []
        var blockIndex = 1
        func appendBlock(author: String?, quoted: Bool, text: String) {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            blocks.append(SourceBlock(id: "B\(blockIndex)", author: author ?? room.title, quoted: quoted, text: trimmed))
            blockIndex += 1
        }

        // Preserve quoted speech strictly separated from the sender's own statement (A4 / community-insights).
        if let reply = row.replyPreview, !reply.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            appendBlock(author: reply.senderName, quoted: true, text: reply.text)
        }

        let mainText = row.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let linkURL = row.linkUrl?.trimmingCharacters(in: .whitespacesAndNewlines)
        if !mainText.isEmpty || (linkURL?.isEmpty == false) {
            let combined: String
            if let linkURL, !linkURL.isEmpty, !mainText.contains(linkURL) {
                combined = mainText.isEmpty ? linkURL : "\(mainText)\n\(linkURL)"
            } else {
                combined = mainText
            }
            appendBlock(author: row.senderName.isEmpty ? room.title : row.senderName, quoted: false, text: combined)
        }

        // Download image attachments (posters/screenshots) into local AttachmentStore & retain wx-db OCR excerpts.
        var assetHashes: [String] = []
        for att in row.attachments {
            if let ocr = att.ocrText?.trimmingCharacters(in: .whitespacesAndNewlines), !ocr.isEmpty {
                appendBlock(author: "图片文字", quoted: false, text: ocr)
            }
            if let transcript = att.transcriptText?.trimmingCharacters(in: .whitespacesAndNewlines), !transcript.isEmpty {
                appendBlock(author: row.senderName.isEmpty ? room.title : row.senderName, quoted: false, text: transcript)
            }
            guard att.role == "image",
                  att.slot != "thumb",
                  att.quality != "thumb",
                  let sha = att.blobSha256,
                  !sha.isEmpty,
                  let attachmentStore else { continue }

            if let storedHash = await downloadBlobIfAvailable(sha256: sha, mime: att.mime, filename: att.filename, config: config, store: attachmentStore) {
                if !assetHashes.contains(storedHash) {
                    assetHashes.append(storedHash)
                }
            }
        }

        // Hydrate linked official-account articles (consumes `partial` or `complete` offline HTML immediately;
        // tracks `pending` articles with exponential backoff + TTL, prioritizing promo/offer titles).
        var pendingArticles: [(id: Int64, priority: Int)] = []
        let articles = row.articles ?? []
        for artRef in articles.sorted(by: { $0.itemIndex < $1.itemIndex }) {
            let pub = artRef.publisherName ?? room.title
            if artRef.captureState == "complete" || artRef.captureState == "partial" {
                if let article = try? await fetchArticle(id: artRef.articleId, config: config) {
                    let plain = Self.extractPlainText(fromSafeHTML: article.safeHtml)
                    let header = [article.title ?? artRef.title, article.canonicalUrl].filter { !$0.isEmpty }.joined(separator: "\n")
                    let body = plain.isEmpty ? header : "\(header)\n\n\(plain)"
                    appendBlock(author: article.publisherName ?? pub, quoted: false, text: body)
                } else {
                    appendBlock(author: pub, quoted: false, text: "\(artRef.title)\n\(artRef.canonicalUrl)")
                }
            } else {
                appendBlock(author: pub, quoted: false, text: "\(artRef.title)\n\(artRef.canonicalUrl)")
                if artRef.captureState == "pending" {
                    let prio = Self.offerArticleTitleKeywords.contains(where: { artRef.title.contains($0) }) ? 1 : 0
                    pendingArticles.append((artRef.articleId, prio))
                }
            }
        }

        guard !blocks.isEmpty || !assetHashes.isEmpty else { return nil }

        let rawText = blocks.map(\.text).joined(separator: "\n\n")
        let kind: SourceKind = (room.kind == .biz) ? .wxOfficial : .wxGroup
        let senderLabel: String = {
            if room.kind == .biz { return room.title }
            if !row.senderName.isEmpty { return "\(room.title) · \(row.senderName)" }
            return row.sender.isEmpty ? room.title : "\(room.title) · \(row.sender)"
        }()

        let record = SourceRecord(
            id: sourceID,
            kind: kind,
            streamKey: stream,
            upstreamId: row.msgKey,
            senderId: senderLabel,
            receivedAt: receivedISO,
            sourceTimezone: TimeZone.current.identifier,
            discoverStatus: .pending,
            factStatus: .pending,
            rawText: rawText,
            blocks: blocks,
            assetHashes: assetHashes,
            createdAt: nowISO,
            updatedAt: nowISO
        )

        let saved = try sourceRepo.captureSource(record, now: nowISO)

        if !pendingArticles.isEmpty {
            let nowTs = Int64(nowDate.timeIntervalSince1970)
            var trackers = (try sourceRepo.readKV([PendingArticleTracker].self, key: Self.pendingArticlesKey)) ?? []
            for entry in pendingArticles {
                if !trackers.contains(where: { $0.sourceId == saved.id && $0.articleId == entry.id }) {
                    trackers.append(PendingArticleTracker(
                        sourceId: saved.id,
                        articleId: entry.id,
                        firstSeenTs: nowTs,
                        lastCheckedTs: nowTs,
                        attempts: 0,
                        priority: entry.priority
                    ))
                }
            }
            try sourceRepo.writeKV(trackers, key: Self.pendingArticlesKey, now: nowISO)
        }

        return saved
    }

    /// Checks tracked `pending` articles subject to exponential backoff and 7-day TTL,
    /// upgrading the owning `SourceRecord` revision once `partial` or `complete` HTML lands.
    public func refreshPendingArticles(
        config: WxDBConfig,
        sourceRepo: SourceRepository
    ) async throws -> [SourceRecord] {
        guard let trackers = try sourceRepo.readKV([PendingArticleTracker].self, key: Self.pendingArticlesKey),
              !trackers.isEmpty else {
            return []
        }

        let nowDate = nowProvider()
        let nowTs = Int64(nowDate.timeIntervalSince1970)
        let nowISO = ISO8601Timestamp.string(from: nowDate)

        var updatedSources: [SourceRecord] = []
        var remaining: [PendingArticleTracker] = []
        var checksPerformed = 0

        // Check offer-titled articles before routine news so bank promo roundups never starve behind news feeds.
        let orderedTrackers = trackers.sorted { lhs, rhs in
            let lp = lhs.priority ?? 0
            let rp = rhs.priority ?? 0
            if lp != rp { return lp > rp }
            return lhs.firstSeenTs > rhs.firstSeenTs
        }

        for var item in orderedTrackers {
            // Drop expired or exhausted trackers (e.g. ~2% unsigned long URLs skipped by wx-db scheduler).
            if nowTs - item.firstSeenTs >= Self.pendingArticleTTLSeconds || item.attempts >= Self.maxPendingArticleAttempts {
                continue
            }

            let backoff = Self.backoffSeconds(forAttempt: item.attempts)
            if checksPerformed >= Self.maxPendingArticleChecksPerPoll || (nowTs - item.lastCheckedTs) < backoff {
                remaining.append(item)
                continue
            }

            checksPerformed += 1
            item.lastCheckedTs = nowTs
            item.attempts += 1

            guard let article = try? await fetchArticle(id: item.articleId, config: config) else {
                remaining.append(item)
                continue
            }

            if article.captureState == "complete" || article.captureState == "partial" {
                let plain = Self.extractPlainText(fromSafeHTML: article.safeHtml)
                if !plain.isEmpty, let existing = try sourceRepo.fetchSource(id: item.sourceId) {
                    var blocks = existing.evidenceBlocks
                    let header = [article.title, article.canonicalUrl].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n")
                    let enriched = "\(header)\n\n\(plain)"
                    blocks.append(SourceBlock(
                        id: "B\(blocks.count + 1)",
                        author: article.publisherName ?? existing.senderId ?? "公众号",
                        quoted: false,
                        text: enriched
                    ))
                    let mergedText = blocks.map(\.text).joined(separator: "\n\n")
                    let revised = try sourceRepo.updateSourceMaterial(
                        sourceId: existing.id,
                        rawText: mergedText,
                        blocks: blocks,
                        now: nowISO
                    )
                    updatedSources.append(revised)
                }
                // Captured — remove from pending tracker.
            } else if article.captureState == "pending" {
                remaining.append(item)
            }
            // Terminal `blocked` / `failed` states are dropped without endless polling.
        }

        if remaining != trackers {
            try sourceRepo.writeKV(remaining, key: Self.pendingArticlesKey, now: nowISO)
        }
        return updatedSources
    }

    // MARK: - HTTP Helpers

    private func fetchRoomMessages(
        roomId: String,
        queryItems: [URLQueryItem],
        config: WxDBConfig
    ) async throws -> [WebMessageRow] {
        let encodedRoom = roomId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? roomId
        let data = try await getJSON(path: "/api/rooms/\(encodedRoom)/messages", queryItems: queryItems, config: config, timeout: 20)
        return try JSONDecoder().decode([WebMessageRow].self, from: data)
    }

    private func fetchArticle(id: Int64, config: WxDBConfig) async throws -> RenderedArticleResponse {
        let data = try await getJSON(path: "/api/articles/\(id)", queryItems: [], config: config, timeout: 15)
        return try JSONDecoder().decode(RenderedArticleResponse.self, from: data)
    }

    private func downloadBlobIfAvailable(
        sha256: String,
        mime: String?,
        filename: String?,
        config: WxDBConfig,
        store: AttachmentStore
    ) async -> String? {
        guard let url = buildURL(path: "/blob/\(sha256)", queryItems: [URLQueryItem(name: "raw", value: "0")], config: config) else {
            return nil
        }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.timeoutInterval = 20
        if let token = config.apiToken {
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        guard let (data, http) = try? await transport.perform(req),
              (200..<300).contains(http.statusCode),
              !data.isEmpty,
              !VisionPosterAnalyzer.isUnreadableThumbnail(data) else {
            return nil
        }
        let ext = Self.fileExtension(mime: http.value(forHTTPHeaderField: "Content-Type") ?? mime, filename: filename)
        guard let ref = try? store.store(data: data, ext: ext, role: .poster, caption: filename) else {
            return nil
        }
        return "\(ref.sha256).\(ref.ext)"
    }

    private func getJSON(
        path: String,
        queryItems: [URLQueryItem],
        config: WxDBConfig,
        timeout: TimeInterval
    ) async throws -> Data {
        guard let url = buildURL(path: path, queryItems: queryItems, config: config) else {
            throw WxDBClientError.invalidResponse("invalid_url:\(path)")
        }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.timeoutInterval = timeout
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if let token = config.apiToken {
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }

        let (data, http) = try await transport.perform(req)
        if http.statusCode == 401 {
            throw WxDBClientError.unauthorized
        }
        guard (200..<300).contains(http.statusCode) else {
            let snippet = String(data: data.prefix(256), encoding: .utf8) ?? ""
            throw WxDBClientError.httpError(statusCode: http.statusCode, body: snippet)
        }
        return data
    }

    private func buildURL(path: String, queryItems: [URLQueryItem], config: WxDBConfig) -> URL? {
        var base = config.baseURL.absoluteString
        while base.hasSuffix("/") { base.removeLast() }
        let normalizedPath = path.hasPrefix("/") ? path : "/\(path)"
        guard var components = URLComponents(string: base + normalizedPath) else { return nil }
        if !queryItems.isEmpty {
            components.queryItems = queryItems
        }
        return components.url
    }

    // MARK: - Static Utilities

    public static func roomStreamKey(_ roomId: String) -> String { "wxdb:\(roomId)" }

    public static func roomId(fromStreamKey streamKey: String) -> String? {
        guard streamKey.hasPrefix("wxdb:") else { return nil }
        let raw = String(streamKey.dropFirst("wxdb:".count))
        guard !raw.isEmpty, raw != "selected" else { return nil }
        return raw
    }

    /// Resolves a direct `wx-db` Web UI deep link for a `wxdb:` source:
    /// `{baseURL}/chat/{room_id}?around={message_id}` when the numeric `message_id` can be resolved
    /// from `(room_id, msg_key, sent_ts)`, falling back to `{baseURL}/chat/{room_id}` if offline or missing.
    public func resolveContextWebURL(for source: SourceRecord) async -> URL? {
        guard let cfg = config, let roomId = Self.roomId(fromStreamKey: source.streamKey) else {
            return nil
        }
        let segmentAllowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        let encodedRoom = roomId.addingPercentEncoding(withAllowedCharacters: segmentAllowed) ?? roomId
        let chatPath = "/chat/\(encodedRoom)"
        let fallbackURL = buildURL(path: chatPath, queryItems: [], config: cfg)

        guard let msgKey = source.upstreamId, !msgKey.isEmpty,
              let receivedDate = ISO8601Timestamp.date(from: source.receivedAt) else {
            return fallbackURL
        }

        let sentTs = Int64(receivedDate.timeIntervalSince1970)
        let queryItems = [
            URLQueryItem(name: "after_ts", value: String(max(0, sentTs - 2))),
            URLQueryItem(name: "after_seq", value: "0"),
            URLQueryItem(name: "after_id", value: "0"),
            URLQueryItem(name: "limit", value: "50"),
        ]
        struct MessageIDRow: Decodable {
            let id: Int64
            let msgKey: String
            enum CodingKeys: String, CodingKey {
                case id
                case msgKey = "msg_key"
            }
        }

        do {
            let apiRoom = roomId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? roomId
            let data = try await getJSON(
                path: "/api/rooms/\(apiRoom)/messages",
                queryItems: queryItems,
                config: cfg,
                timeout: 4
            )
            let rows = try JSONDecoder().decode([MessageIDRow].self, from: data)
            if let match = rows.first(where: { $0.msgKey == msgKey }) {
                return buildURL(
                    path: chatPath,
                    queryItems: [URLQueryItem(name: "around", value: String(match.id))],
                    config: cfg
                ) ?? fallbackURL
            }
        } catch {
            // Fall back cleanly to the room view URL.
        }
        return fallbackURL
    }

    private static func liveCursorKey(roomId: String) -> String { "wxdb:\(roomId):live_cursor" }
    private static func backfillCursorKey(roomId: String) -> String { "wxdb:\(roomId):backfill_cursor" }
    private static func backfillDoneKey(roomId: String) -> String { "wxdb:\(roomId):backfill_done" }
    private static let pendingArticlesKey = "wxdb:pending_articles"

    static func backoffSeconds(forAttempt attempt: Int) -> Int64 {
        switch attempt {
        case ...0: return 120          // 2 min
        case 1: return 600             // 10 min
        case 2: return 1800            // 30 min
        case 3: return 3600            // 1 hour
        case 4: return 10_800          // 3 hours
        default: return 21_600         // 6 hours
        }
    }

    /// Converts wx-db's sanitized offline `safe_html` into clean paragraph-separated plain text for AI analysis.
    public static func extractPlainText(fromSafeHTML html: String) -> String {
        guard !html.isEmpty else { return "" }
        var text = html
        // Drop script/style content defensively.
        text = text.replacingOccurrences(
            of: #"(?is)<(script|style)[^>]*>.*?</\1>"#,
            with: "",
            options: .regularExpression
        )
        // Preserve semantic block boundaries as newlines.
        text = text.replacingOccurrences(
            of: #"(?i)<br\s*/?>|</(p|div|li|h[1-6]|tr|section|article|blockquote)>"#,
            with: "\n",
            options: .regularExpression
        )
        // Strip remaining HTML tags.
        text = text.replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
        // Decode common HTML entities.
        let entities: [(String, String)] = [
            ("&nbsp;", " "),
            ("&amp;", "&"),
            ("&lt;", "<"),
            ("&gt;", ">"),
            ("&quot;", "\""),
            ("&#39;", "'"),
            ("&apos;", "'"),
            ("&yen;", "¥"),
        ]
        for (entity, replacement) in entities {
            text = text.replacingOccurrences(of: entity, with: replacement)
        }
        // Normalize horizontal whitespace and collapse excessive blank lines.
        let lines = text
            .components(separatedBy: .newlines)
            .map { $0.replacingOccurrences(of: #"[ \t\r]+"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        let joined = lines.joined(separator: "\n")
        if joined.count > maxArticlePlainTextChars {
            return String(joined.prefix(maxArticlePlainTextChars))
        }
        return joined
    }

    private static func fileExtension(mime: String?, filename: String?) -> String {
        if let mime = mime?.lowercased() {
            if mime.contains("png") { return "png" }
            if mime.contains("jpeg") || mime.contains("jpg") { return "jpg" }
            if mime.contains("webp") { return "webp" }
            if mime.contains("gif") { return "gif" }
        }
        if let filename {
            let ext = URL(fileURLWithPath: filename).pathExtension.lowercased()
            if ["png", "jpg", "jpeg", "webp", "gif"].contains(ext) { return ext }
        }
        return "jpg"
    }

    // MARK: - Private Wire Models (Matched 1:1 to wx-db Rust Structs)

    private struct MessageCursor: Codable, Equatable, Comparable, Sendable {
        let sentTs: Int64
        let sortSeq: Int64
        let id: Int64

        static func < (lhs: MessageCursor, rhs: MessageCursor) -> Bool {
            if lhs.sentTs != rhs.sentTs { return lhs.sentTs < rhs.sentTs }
            if lhs.sortSeq != rhs.sortSeq { return lhs.sortSeq < rhs.sortSeq }
            return lhs.id < rhs.id
        }
    }

    private struct PendingArticleTracker: Codable, Equatable, Sendable {
        let sourceId: String
        let articleId: Int64
        let firstSeenTs: Int64
        var lastCheckedTs: Int64
        var attempts: Int
        var priority: Int?
    }

    private struct StatusResponse: Decodable {
        let archiveUid: String
        let messages: Int
        let articlesTotal: Int

        enum CodingKeys: String, CodingKey {
            case archiveUid = "archive_uid"
            case messages
            case articlesTotal = "articles_total"
        }
    }

    private struct RoomsPageResponse: Decodable {
        let total: Int
        let items: [WxDBRoomSummary]
    }

    private struct AttachmentRow: Decodable {
        let slot: String
        let role: String
        let quality: String?
        let blobSha256: String?
        let filename: String?
        let mime: String?
        let ocrText: String?
        let transcriptText: String?

        enum CodingKeys: String, CodingKey {
            case slot
            case role
            case quality
            case blobSha256 = "blob_sha256"
            case filename
            case mime
            case ocrText = "ocr_text"
            case transcriptText = "transcript_text"
        }
    }

    private struct ReplyPreview: Decodable {
        let senderName: String
        let text: String

        enum CodingKeys: String, CodingKey {
            case senderName = "sender_name"
            case text
        }
    }

    private struct MessageArticleRef: Decodable {
        let articleId: Int64
        let itemIndex: Int64
        let title: String
        let publisherName: String?
        let canonicalUrl: String
        let captureState: String

        enum CodingKeys: String, CodingKey {
            case articleId = "article_id"
            case itemIndex = "item_index"
            case title
            case publisherName = "publisher_name"
            case canonicalUrl = "canonical_url"
            case captureState = "capture_state"
        }
    }

    private struct WebMessageRow: Decodable {
        let id: Int64
        let msgKey: String
        let roomId: String
        let sender: String
        let senderName: String
        let sentTs: Int64
        let sortSeq: Int64
        let recalled: Bool
        let text: String
        let attachments: [AttachmentRow]
        let replyPreview: ReplyPreview?
        let articles: [MessageArticleRef]?
        let linkUrl: String?

        enum CodingKeys: String, CodingKey {
            case id
            case msgKey = "msg_key"
            case roomId = "room_id"
            case sender
            case senderName = "sender_name"
            case sentTs = "sent_ts"
            case sortSeq = "sort_seq"
            case recalled
            case text
            case attachments
            case replyPreview = "reply_preview"
            case articles
            case linkUrl = "link_url"
        }
    }

    private struct RenderedArticleResponse: Decodable {
        let id: Int64
        let canonicalUrl: String
        let publisherName: String?
        let title: String?
        let captureState: String
        let safeHtml: String

        enum CodingKeys: String, CodingKey {
            case id
            case canonicalUrl = "canonical_url"
            case publisherName = "publisher_name"
            case title
            case captureState = "capture_state"
            case safeHtml = "safe_html"
        }
    }
}
