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

public struct WxDBRoomPollError: Equatable, Sendable {
    public let roomId: String
    public let roomTitle: String
    public let stage: String
    public let errorDescription: String
    public let isUnauthorized: Bool

    public init(
        roomId: String,
        roomTitle: String,
        stage: String,
        errorDescription: String,
        isUnauthorized: Bool = false
    ) {
        self.roomId = roomId
        self.roomTitle = roomTitle
        self.stage = stage
        self.errorDescription = errorDescription
        self.isUnauthorized = isUnauthorized
    }
}

public struct WxDBPollReport: Sendable {
    public let page: SourcePageResult
    public let roomErrors: [WxDBRoomPollError]

    public var hasErrors: Bool { !roomErrors.isEmpty }

    public init(page: SourcePageResult, roomErrors: [WxDBRoomPollError] = []) {
        self.page = page
        self.roomErrors = roomErrors
    }
}

// MARK: - Injectable HTTP Transport

public protocol WxDBHTTPTransport: Sendable {
    func perform(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

public struct URLSessionWxDBTransport: WxDBHTTPTransport, Sendable {
    private let session: URLSession

    private static let defaultSession: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.httpMaximumConnectionsPerHost = 8
        cfg.urlCache = nil
        cfg.httpCookieStorage = nil
        return URLSession(configuration: cfg)
    }()

    public init(session: URLSession? = nil) {
        self.session = session ?? Self.defaultSession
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
/// - Uses a 30-minute rewind window on live polls plus periodic 24-hour lightweight `msg_key` reconciliation paired with
///   `(stream_key, upstream_id = msg_key)` idempotency so out-of-order delayed sync messages are never skipped.
/// - Tracks `quality == "thumb"` images in `wxdb:pending_images` with exponential backoff + 7-day TTL so messages whose
///   original high-res images arrive asynchronously in `wx-db` are captured once upgraded.
/// - Consumes offline-captured article HTML on `partial` or `complete` (attaching static promo poster `/blob/` images
///   for sparse-text image-heavy articles so 4B VLM can read them), with bounded backoff + 7-day TTL for `pending` articles.
public final class WxDBAdapter: SourceAdapter, @unchecked Sendable {
    public static let liveRewindSeconds: Int64 = 1_800
    public static let maxLiveRewindPagesPerRoom = 20
    public static let reconcileIntervalSeconds: Int64 = 1_800
    public static let reconcileWindowSeconds: Int64 = 24 * 3600
    public static let maxReconcilePagesPerRoom = 25
    public static let pendingArticleTTLSeconds: Int64 = 7 * 24 * 3600
    public static let maxPendingArticleChecksPerPoll = 16
    public static let pendingImageTTLSeconds: Int64 = 7 * 24 * 3600
    public static let maxPendingImageChecksPerPoll = 16
    private static let maxArticlePlainTextChars = 16_000
    private static let sparseArticlePlainTextThreshold = 300
    private static let maxArticlePosterImagesPerArticle = 12
    private static let maxArticlePosterImagesPerSource = 16
    private static let maxPendingArticleAttempts = 12
    private static let maxPendingImageAttempts = 12
    private static let offerArticleTitleKeywords: [String] = [
        "立减金", "立减", "返现", "满减", "刷卡金", "优惠", "活动", "合集",
        "权益", "开卡", "首刷", "新客", "新户", "达标", "积分", "里程", "领券", "券", "福利", "好礼", "礼遇",
    ]

    public let streamKey: String = "wxdb:selected"

    private let lock = NSLock()
    private var _config: WxDBConfig?
    private var _lastPollErrors: [WxDBRoomPollError] = []
    /// Tracks rooms whose last poll past `liveRewindSeconds` saw no new messages, allowing subsequent idle polls
    /// to query the exact cursor `(after_ts, after_seq, after_id)` instead of re-fetching the same 30-minute window forever.
    private var settledCursorByRoom: [String: MessageCursor] = [:]
    /// Last epoch timestamp when a 24-hour lightweight `msg_key` reconciliation ran per room (reset on cold launch).
    private var lastReconcileTsByRoom: [String: Int64] = [:]
    private let sourceRepo: SourceRepository?
    private let attachmentStore: AttachmentStore?
    private let transport: any WxDBHTTPTransport
    private let nowProvider: @Sendable () -> Date

    public var config: WxDBConfig? {
        get { lock.withLock { _config } }
        set { lock.withLock { _config = newValue } }
    }

    /// Per-room / stage errors recorded during the most recent `pollLive`, `pollLiveDetailed`, or `reconcileSelectedRooms` run.
    public var lastPollErrors: [WxDBRoomPollError] {
        lock.withLock { _lastPollErrors }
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

    /// Lists selectable WeChat groups (`group`) and official accounts (`biz`) from `wx-db`,
    /// also surfacing legacy non-`gh_` bank/card official accounts (such as `jinsuiqqcard` or `cmb4008205555`)
    /// that `wx-db` classifies under `kind = person`.
    public func listSelectableRooms(query: String? = nil, limitPerKind: Int = 500) async throws -> [WxDBRoomSummary] {
        guard let cfg = config else { throw WxDBClientError.unconfigured }
        let clampedLimit = max(1, min(1000, limitPerKind))
        var results: [WxDBRoomSummary] = []
        var seenRoomIds: Set<String> = []

        func fetchKind(_ rawKind: String) async throws -> [WxDBRoomSummary] {
            var items = [
                URLQueryItem(name: "kind", value: rawKind),
                URLQueryItem(name: "limit", value: String(clampedLimit)),
            ]
            if let q = query?.trimmingCharacters(in: .whitespacesAndNewlines), !q.isEmpty {
                items.append(URLQueryItem(name: "q", value: q))
            }
            let data = try await getJSON(path: "/api/rooms", queryItems: items, config: cfg, timeout: 15)
            let page = try JSONDecoder().decode(RoomsPageResponse.self, from: data)
            return page.items
        }

        for kind in WxDBRoomKind.allCases {
            for room in try await fetchKind(kind.rawValue) where seenRoomIds.insert(room.roomId).inserted {
                results.append(room)
            }
        }

        // Legacy bank official accounts with custom handles (e.g. `jinsuiqqcard`, `cmb4008205555`) are stored
        // by `wx-db` under `kind = person`. Pull them non-fatally and normalize them to `.biz` so the picker
        // and poller treat them identically to `gh_*` official accounts.
        if let personRooms = try? await fetchKind("person") {
            for room in personRooms where Self.isLegacyOfficialAccount(room) && seenRoomIds.insert(room.roomId).inserted {
                results.append(
                    WxDBRoomSummary(
                        roomId: room.roomId,
                        title: room.title,
                        kind: WxDBRoomKind.biz.rawValue,
                        messageCount: room.messageCount,
                        lastTs: room.lastTs,
                        lastPreview: room.lastPreview,
                        pinnedTs: room.pinnedTs
                    )
                )
            }
        }

        return results.sorted { lhs, rhs in
            let lp = (lhs.pinnedTs ?? 0) > 0
            let rp = (rhs.pinnedTs ?? 0) > 0
            if lp != rp { return lp }
            if lhs.lastTs != rhs.lastTs { return lhs.lastTs > rhs.lastTs }
            return lhs.title < rhs.title
        }
    }

    private static let legacyOfficialTitleKeywords: [String] = [
        "银行", "信用卡", "微信支付", "云闪付", "银联",
    ]

    static func isLegacyOfficialAccount(_ room: WxDBRoomSummary) -> Bool {
        guard room.kind == "person" else { return false }
        let rid = room.roomId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rid.isEmpty,
              !rid.hasPrefix("wxid_"),
              !rid.hasPrefix("unknown:"),
              !rid.contains("@"),
              rid != "notification_messages",
              rid != "notifymessage",
              rid != "weixin" else {
            return false
        }
        let title = room.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return false }
        if let known = IssuerRegistry.matchKnownIssuer(rawIssuer: title),
           known.domain == .bank || known.domain == .payment || known.domain == .cardNetwork {
            return true
        }
        return legacyOfficialTitleKeywords.contains(where: { title.contains($0) })
    }

    // MARK: - SourceAdapter (Live Poll)

    public func pollLive(limit: Int = 100) async throws -> SourcePageResult {
        try await pollLiveDetailed(limit: limit).page
    }

    /// Polls all selected rooms with per-room error isolation so a failure in one room never discards
    /// already-captured sources, pending article trackers, or pending image trackers from other rooms.
    /// Throws only when every room failed completely and zero sources were captured.
    public func pollLiveDetailed(limit: Int = 100) async throws -> WxDBPollReport {
        guard let cfg = config else { throw WxDBClientError.unconfigured }
        guard let sourceRepo else {
            lock.withLock { _lastPollErrors = [] }
            return WxDBPollReport(page: SourcePageResult(capturedSources: [], rawRowCount: 0, reachedEnd: true))
        }
        guard !cfg.selectedRooms.isEmpty else {
            lock.withLock { _lastPollErrors = [] }
            return WxDBPollReport(page: SourcePageResult(capturedSources: [], rawRowCount: 0, reachedEnd: true))
        }

        let perRoomLimit = max(1, min(200, limit))
        var captured: [SourceRecord] = []
        var totalRaw = 0
        var reachedEnd = true

        let nowTs = Int64(nowProvider().timeIntervalSince1970)
        let rooms = cfg.selectedRooms

        let maxRoomConcurrency = min(4, max(1, rooms.count))
        var roomOutcomes: [RoomPollOutcome] = []
        roomOutcomes.reserveCapacity(rooms.count)

        if rooms.count <= 1 {
            for (idx, room) in rooms.enumerated() {
                let outcome = await pollSingleRoom(
                    index: idx,
                    room: room,
                    perRoomLimit: perRoomLimit,
                    nowTs: nowTs,
                    config: cfg,
                    sourceRepo: sourceRepo
                )
                roomOutcomes.append(outcome)
            }
        } else {
            roomOutcomes = await withTaskGroup(of: RoomPollOutcome.self) { group in
                var iterator = rooms.enumerated().makeIterator()
                var inFlight = 0
                var collected: [RoomPollOutcome] = []
                collected.reserveCapacity(rooms.count)
                while inFlight < maxRoomConcurrency, let (idx, room) = iterator.next() {
                    inFlight += 1
                    group.addTask {
                        await self.pollSingleRoom(
                            index: idx,
                            room: room,
                            perRoomLimit: perRoomLimit,
                            nowTs: nowTs,
                            config: cfg,
                            sourceRepo: sourceRepo
                        )
                    }
                }
                while let outcome = await group.next() {
                    inFlight -= 1
                    collected.append(outcome)
                    if let (idx, room) = iterator.next() {
                        inFlight += 1
                        group.addTask {
                            await self.pollSingleRoom(
                                index: idx,
                                room: room,
                                perRoomLimit: perRoomLimit,
                                nowTs: nowTs,
                                config: cfg,
                                sourceRepo: sourceRepo
                            )
                        }
                    }
                }
                return collected.sorted { $0.index < $1.index }
            }
        }

        var allPendingArticles: [PendingArticleSeed] = []
        var allPendingImages: [PendingImageSeed] = []
        var roomErrors: [WxDBRoomPollError] = []
        var succeededLiveRoomCount = 0
        var firstUnderlyingError: (any Error)?
        var sawUnauthorized = false

        for outcome in roomOutcomes {
            totalRaw += outcome.rawCount
            if !outcome.reachedEnd { reachedEnd = false }
            if outcome.liveSucceeded { succeededLiveRoomCount += 1 }
            captured.append(contentsOf: outcome.captured)
            allPendingArticles.append(contentsOf: outcome.pendingArticles)
            allPendingImages.append(contentsOf: outcome.pendingImages)
            roomErrors.append(contentsOf: outcome.errors)
            if outcome.errors.contains(where: \.isUnauthorized) {
                sawUnauthorized = true
            }
            if firstUnderlyingError == nil, let err = outcome.firstUnderlyingError {
                firstUnderlyingError = err
            }
        }

        // Always persist trackers from every room/page that succeeded before attempting pending refreshes.
        try persistPendingArticleTrackers(allPendingArticles, sourceRepo: sourceRepo)
        try persistPendingImageTrackers(allPendingImages, sourceRepo: sourceRepo)

        if !sawUnauthorized || succeededLiveRoomCount > 0 {
            do {
                let refreshedArticles = try await refreshPendingArticles(config: cfg, sourceRepo: sourceRepo)
                captured.append(contentsOf: refreshedArticles)
            } catch {
                roomErrors.append(Self.makePollError(
                    roomId: "*",
                    roomTitle: "Pending Articles",
                    stage: "pending_articles",
                    error: error
                ))
            }

            do {
                let refreshedImages = try await refreshPendingImages(config: cfg, sourceRepo: sourceRepo)
                captured.append(contentsOf: refreshedImages)
            } catch {
                roomErrors.append(Self.makePollError(
                    roomId: "*",
                    roomTitle: "Pending Images",
                    stage: "pending_images",
                    error: error
                ))
            }
        }

        lock.withLock { _lastPollErrors = roomErrors }

        if succeededLiveRoomCount == 0 && captured.isEmpty {
            if sawUnauthorized {
                throw WxDBClientError.unauthorized
            }
            if let firstUnderlyingError {
                throw firstUnderlyingError
            }
        }

        let page = SourcePageResult(
            capturedSources: captured,
            rawRowCount: totalRaw,
            reachedEnd: reachedEnd && roomErrors.isEmpty
        )
        return WxDBPollReport(page: page, roomErrors: roomErrors)
    }

    /// Reconciles all selected rooms from `sinceTs` forward using lightweight ID-only existence checks,
    /// capturing any delayed/out-of-order messages or newly upgraded full-res images missing from `sources`.
    public func reconcileSelectedRooms(
        sinceTs: Int64,
        maxPagesPerRoom: Int = WxDBAdapter.maxReconcilePagesPerRoom
    ) async throws -> [SourceRecord] {
        guard let cfg = config else { throw WxDBClientError.unconfigured }
        guard let sourceRepo, !cfg.selectedRooms.isEmpty else { return [] }

        var captured: [SourceRecord] = []
        var allPendingArticles: [PendingArticleSeed] = []
        var allPendingImages: [PendingImageSeed] = []
        var errors: [WxDBRoomPollError] = []
        var succeededCount = 0
        var firstError: (any Error)?
        var sawUnauthorized = false

        for room in cfg.selectedRooms {
            let outcome = await reconcileSingleRoom(
                room: room,
                sinceTs: sinceTs,
                maxPages: max(1, maxPagesPerRoom),
                config: cfg,
                sourceRepo: sourceRepo
            )
            captured.append(contentsOf: outcome.captured)
            allPendingArticles.append(contentsOf: outcome.pendingArticles)
            allPendingImages.append(contentsOf: outcome.pendingImages)
            if outcome.completedWithoutError {
                succeededCount += 1
            } else if let err = outcome.error {
                let pollErr = Self.makePollError(roomId: room.roomId, roomTitle: room.title, stage: "reconcile", error: err)
                errors.append(pollErr)
                if pollErr.isUnauthorized { sawUnauthorized = true }
                if firstError == nil { firstError = err }
            }
        }

        try persistPendingArticleTrackers(allPendingArticles, sourceRepo: sourceRepo)
        try persistPendingImageTrackers(allPendingImages, sourceRepo: sourceRepo)
        lock.withLock { _lastPollErrors = errors }

        if succeededCount == 0 && captured.isEmpty {
            if sawUnauthorized { throw WxDBClientError.unauthorized }
            if let firstError { throw firstError }
        }
        return captured
    }

    private static func makePollError(
        roomId: String,
        roomTitle: String,
        stage: String,
        error: any Error
    ) -> WxDBRoomPollError {
        WxDBRoomPollError(
            roomId: roomId,
            roomTitle: roomTitle,
            stage: stage,
            errorDescription: error.localizedDescription,
            isUnauthorized: (error as? WxDBClientError) == .unauthorized
        )
    }

    private struct PendingArticleSeed: Sendable {
        let sourceId: String
        let articleId: Int64
        let priority: Int
        let title: String
        let isOfficial: Bool
    }

    private struct PendingImageSeed: Sendable {
        let roomId: String
        let roomTitle: String
        let roomKind: WxDBRoomKind
        let msgKey: String
        let sentTs: Int64
    }

    private struct RoomPollOutcome: Sendable {
        let index: Int
        let captured: [SourceRecord]
        let rawCount: Int
        let reachedEnd: Bool
        let pendingArticles: [PendingArticleSeed]
        let pendingImages: [PendingImageSeed]
        let liveSucceeded: Bool
        let errors: [WxDBRoomPollError]
        let firstUnderlyingError: (any Error)?
    }

    private struct ReconcileRoomOutcome: Sendable {
        let captured: [SourceRecord]
        let pendingArticles: [PendingArticleSeed]
        let pendingImages: [PendingImageSeed]
        let completedWithoutError: Bool
        let error: (any Error)?
    }

    private func pollSingleRoom(
        index: Int,
        room: WxDBRoomSelection,
        perRoomLimit: Int,
        nowTs: Int64,
        config cfg: WxDBConfig,
        sourceRepo: SourceRepository
    ) async -> RoomPollOutcome {
        let liveKey = Self.liveCursorKey(roomId: room.roomId)
        let stream = Self.roomStreamKey(room.roomId)

        var captured: [SourceRecord] = []
        var pendingArticles: [PendingArticleSeed] = []
        var pendingImages: [PendingImageSeed] = []
        var totalRaw = 0
        var roomReachedEnd = true
        var errors: [WxDBRoomPollError] = []
        var firstUnderlyingError: (any Error)?
        var liveSucceeded = false

        do {
            let existingLive = try sourceRepo.readKV(MessageCursor.self, key: liveKey)
            var maxCursor = existingLive
            var lastWrittenCursor = existingLive

            func ingestPage(_ pageRows: [WebMessageRow]) async throws {
                guard !pageRows.isEmpty else { return }
                let pageSourceIDs = pageRows.map { DeterministicUUID.make(name: "wxdb:\(stream):\($0.msgKey)") }
                // ID-only existence query avoids loading multi-KB raw_text/blocks_json across the rewind window.
                let existingIDs = (try? sourceRepo.fetchExistingSourceIDs(ids: pageSourceIDs)) ?? []

                var preparedRecords: [SourceRecord] = []
                for (row, srcID) in zip(pageRows, pageSourceIDs) {
                    let rowCursor = MessageCursor(sentTs: row.sentTs, sortSeq: row.sortSeq, id: row.id)
                    if maxCursor == nil || rowCursor > maxCursor! {
                        maxCursor = rowCursor
                    }
                    if existingIDs.contains(srcID) {
                        continue
                    }
                    let prepared = try await prepareMessageRecord(row, room: room, config: cfg)
                    if let record = prepared.record {
                        preparedRecords.append(record)
                        for art in prepared.pendingArticles {
                            pendingArticles.append(PendingArticleSeed(
                                sourceId: record.id,
                                articleId: art.id,
                                priority: art.priority,
                                title: art.title,
                                isOfficial: room.kind == .biz
                            ))
                        }
                    }
                    if prepared.hasPendingImage {
                        pendingImages.append(PendingImageSeed(
                            roomId: room.roomId,
                            roomTitle: room.title,
                            roomKind: room.kind,
                            msgKey: row.msgKey,
                            sentTs: row.sentTs
                        ))
                    }
                }

                if !preparedRecords.isEmpty {
                    let nowISO = ISO8601Timestamp.string(from: nowProvider())
                    let saved = try sourceRepo.captureSourcesBatch(preparedRecords, now: nowISO)
                    captured.append(contentsOf: saved)
                }

                if let mc = maxCursor, mc != lastWrittenCursor {
                    let nowISO = ISO8601Timestamp.string(from: nowProvider())
                    try sourceRepo.writeKV(mc, key: liveKey, now: nowISO)
                    lastWrittenCursor = mc
                    lock.withLock { _ = settledCursorByRoom.removeValue(forKey: room.roomId) }
                }
            }

            var usedRewindWindow = false
            if let cursor = existingLive {
                let pastRewindWindow = (nowTs - cursor.sentTs) > Self.liveRewindSeconds
                let isSettled = pastRewindWindow && lock.withLock { settledCursorByRoom[room.roomId] == cursor }
                if isSettled {
                    let rows = try await fetchRoomMessages(
                        roomId: room.roomId,
                        queryItems: [
                            URLQueryItem(name: "after_ts", value: String(cursor.sentTs)),
                            URLQueryItem(name: "after_seq", value: String(cursor.sortSeq)),
                            URLQueryItem(name: "after_id", value: String(cursor.id)),
                            URLQueryItem(name: "limit", value: String(perRoomLimit)),
                        ],
                        config: cfg
                    )
                    totalRaw += rows.count
                    roomReachedEnd = rows.count < perRoomLimit
                    try await ingestPage(rows)
                } else {
                    // 30-minute rewind window defends against delayed/out-of-order Mac/iOS sync uploads;
                    // paginate forward when full pages are returned so active groups (>=limit msgs/30min) never starve.
                    usedRewindWindow = true
                    var afterTs = max(0, cursor.sentTs - Self.liveRewindSeconds)
                    var afterSeq: Int64 = 0
                    var afterId: Int64 = 0
                    var pages = 0
                    var pastLiveCount = 0
                    var prevPageCursor: MessageCursor?
                    var jumpedToLive = false

                    while pages < Self.maxLiveRewindPagesPerRoom {
                        pages += 1
                        let pageRows = try await fetchRoomMessages(
                            roomId: room.roomId,
                            queryItems: [
                                URLQueryItem(name: "after_ts", value: String(afterTs)),
                                URLQueryItem(name: "after_seq", value: String(afterSeq)),
                                URLQueryItem(name: "after_id", value: String(afterId)),
                                URLQueryItem(name: "limit", value: String(perRoomLimit)),
                            ],
                            config: cfg
                        )
                        totalRaw += pageRows.count
                        if pageRows.isEmpty {
                            roomReachedEnd = true
                            break
                        }
                        try await ingestPage(pageRows)

                        for row in pageRows {
                            let rowCursor = MessageCursor(sentTs: row.sentTs, sortSeq: row.sortSeq, id: row.id)
                            if rowCursor > cursor {
                                pastLiveCount += 1
                            }
                        }

                        if pageRows.count < perRoomLimit {
                            roomReachedEnd = true
                            break
                        }
                        roomReachedEnd = false
                        guard let last = pageRows.last else { break }
                        let lastCursor = MessageCursor(sentTs: last.sentTs, sortSeq: last.sortSeq, id: last.id)
                        if let prev = prevPageCursor, lastCursor <= prev {
                            break
                        }
                        prevPageCursor = lastCursor

                        if pastLiveCount >= perRoomLimit {
                            break
                        }

                        // Anti-starvation safeguard for extreme bursts (> (maxPages-1)*limit msgs in 30min):
                        // jump the final page directly to `existingLive` so cursor still makes forward progress.
                        if Self.maxLiveRewindPagesPerRoom >= 2,
                           pages == Self.maxLiveRewindPagesPerRoom - 1,
                           lastCursor < cursor,
                           !jumpedToLive {
                            afterTs = cursor.sentTs
                            afterSeq = cursor.sortSeq
                            afterId = cursor.id
                            jumpedToLive = true
                        } else {
                            afterTs = last.sentTs
                            afterSeq = last.sortSeq
                            afterId = last.id
                        }
                    }
                }
            } else {
                // First contact for this room: grab the newest page and seed the live cursor.
                let rows = try await fetchRoomMessages(
                    roomId: room.roomId,
                    queryItems: [
                        URLQueryItem(name: "limit", value: String(perRoomLimit)),
                    ],
                    config: cfg
                )
                totalRaw += rows.count
                roomReachedEnd = rows.count < perRoomLimit
                try await ingestPage(rows)
            }

            liveSucceeded = true

            if usedRewindWindow,
               roomReachedEnd,
               maxCursor == existingLive,
               let cursor = existingLive,
               (nowTs - cursor.sentTs) > Self.liveRewindSeconds {
                lock.withLock { settledCursorByRoom[room.roomId] = cursor }
            }

            // Seed reconcile clock on first contact; on cold launch or every 30 min thereafter, run a lightweight
            // 24-hour `msg_key` diff to catch messages uploaded >30 min out of order (e.g. delayed iOS/Mac sync).
            if existingLive == nil {
                lock.withLock { lastReconcileTsByRoom[room.roomId] = nowTs }
            } else {
                let shouldReconcile = lock.withLock { () -> Bool in
                    guard let last = lastReconcileTsByRoom[room.roomId] else { return true }
                    return (nowTs - last) >= Self.reconcileIntervalSeconds
                }
                if shouldReconcile {
                    let reconcileSince = max(0, nowTs - Self.reconcileWindowSeconds)
                    let reconciled = await reconcileSingleRoom(
                        room: room,
                        sinceTs: reconcileSince,
                        maxPages: Self.maxReconcilePagesPerRoom,
                        config: cfg,
                        sourceRepo: sourceRepo
                    )
                    captured.append(contentsOf: reconciled.captured)
                    pendingArticles.append(contentsOf: reconciled.pendingArticles)
                    pendingImages.append(contentsOf: reconciled.pendingImages)
                    if reconciled.completedWithoutError {
                        lock.withLock { lastReconcileTsByRoom[room.roomId] = nowTs }
                    } else if let reconcileError = reconciled.error {
                        roomReachedEnd = false
                        if firstUnderlyingError == nil { firstUnderlyingError = reconcileError }
                        errors.append(Self.makePollError(
                            roomId: room.roomId,
                            roomTitle: room.title,
                            stage: "reconcile",
                            error: reconcileError
                        ))
                    }
                }
            }
        } catch {
            liveSucceeded = false
            roomReachedEnd = false
            if firstUnderlyingError == nil { firstUnderlyingError = error }
            errors.append(Self.makePollError(
                roomId: room.roomId,
                roomTitle: room.title,
                stage: "live",
                error: error
            ))
        }

        return RoomPollOutcome(
            index: index,
            captured: captured,
            rawCount: totalRaw,
            reachedEnd: roomReachedEnd,
            pendingArticles: pendingArticles,
            pendingImages: pendingImages,
            liveSucceeded: liveSucceeded,
            errors: errors,
            firstUnderlyingError: firstUnderlyingError
        )
    }

    private func reconcileSingleRoom(
        room: WxDBRoomSelection,
        sinceTs: Int64,
        maxPages: Int,
        config cfg: WxDBConfig,
        sourceRepo: SourceRepository
    ) async -> ReconcileRoomOutcome {
        let stream = Self.roomStreamKey(room.roomId)
        let pageLimit = 200
        var afterTs = max(0, sinceTs)
        var afterSeq: Int64 = 0
        var afterId: Int64 = 0

        var captured: [SourceRecord] = []
        var pendingArticles: [PendingArticleSeed] = []
        var pendingImages: [PendingImageSeed] = []
        var pages = 0

        do {
            while pages < maxPages {
                pages += 1
                let rows = try await fetchRoomMessages(
                    roomId: room.roomId,
                    queryItems: [
                        URLQueryItem(name: "after_ts", value: String(afterTs)),
                        URLQueryItem(name: "after_seq", value: String(afterSeq)),
                        URLQueryItem(name: "after_id", value: String(afterId)),
                        URLQueryItem(name: "limit", value: String(pageLimit)),
                    ],
                    config: cfg
                )
                guard !rows.isEmpty else { break }

                let pageSourceIDs = rows.map { DeterministicUUID.make(name: "wxdb:\(stream):\($0.msgKey)") }
                let existingIDs = (try? sourceRepo.fetchExistingSourceIDs(ids: pageSourceIDs)) ?? []

                var preparedRecords: [SourceRecord] = []
                for (row, srcID) in zip(rows, pageSourceIDs) {
                    if existingIDs.contains(srcID) { continue }
                    let prepared = try await prepareMessageRecord(row, room: room, config: cfg)
                    if let record = prepared.record {
                        preparedRecords.append(record)
                        for art in prepared.pendingArticles {
                            pendingArticles.append(PendingArticleSeed(
                                sourceId: record.id,
                                articleId: art.id,
                                priority: art.priority,
                                title: art.title,
                                isOfficial: room.kind == .biz
                            ))
                        }
                    }
                    if prepared.hasPendingImage {
                        pendingImages.append(PendingImageSeed(
                            roomId: room.roomId,
                            roomTitle: room.title,
                            roomKind: room.kind,
                            msgKey: row.msgKey,
                            sentTs: row.sentTs
                        ))
                    }
                }

                if !preparedRecords.isEmpty {
                    let nowISO = ISO8601Timestamp.string(from: nowProvider())
                    let saved = try sourceRepo.captureSourcesBatch(preparedRecords, now: nowISO)
                    captured.append(contentsOf: saved)
                }

                if let last = rows.last {
                    afterTs = last.sentTs
                    afterSeq = last.sortSeq
                    afterId = last.id
                }
                if rows.count < pageLimit { break }
            }
            return ReconcileRoomOutcome(
                captured: captured,
                pendingArticles: pendingArticles,
                pendingImages: pendingImages,
                completedWithoutError: true,
                error: nil
            )
        } catch {
            // Preserve all already-captured pages and pending trackers even if a later page failed.
            return ReconcileRoomOutcome(
                captured: captured,
                pendingArticles: pendingArticles,
                pendingImages: pendingImages,
                completedWithoutError: false,
                error: error
            )
        }
    }

    private func persistPendingArticleTrackers(
        _ seeds: [PendingArticleSeed],
        sourceRepo: SourceRepository
    ) throws {
        guard !seeds.isEmpty else { return }
        let nowDate = nowProvider()
        let nowISO = ISO8601Timestamp.string(from: nowDate)
        let nowEpoch = Int64(nowDate.timeIntervalSince1970)
        var trackers = (try sourceRepo.readKV([PendingArticleTracker].self, key: Self.pendingArticlesKey)) ?? []
        var existingPairs = Set(trackers.map { "\($0.sourceId):\($0.articleId)" })
        var appendedAny = false
        for entry in seeds {
            let pairKey = "\(entry.sourceId):\(entry.articleId)"
            if existingPairs.insert(pairKey).inserted {
                trackers.append(PendingArticleTracker(
                    sourceId: entry.sourceId,
                    articleId: entry.articleId,
                    firstSeenTs: nowEpoch,
                    lastCheckedTs: nowEpoch,
                    attempts: 0,
                    priority: entry.priority,
                    title: entry.title,
                    isOfficial: entry.isOfficial
                ))
                appendedAny = true
            }
        }
        if appendedAny {
            try sourceRepo.writeKV(trackers, key: Self.pendingArticlesKey, now: nowISO)
        }
    }

    private func persistPendingImageTrackers(
        _ seeds: [PendingImageSeed],
        sourceRepo: SourceRepository
    ) throws {
        guard !seeds.isEmpty else { return }
        let nowDate = nowProvider()
        let nowISO = ISO8601Timestamp.string(from: nowDate)
        let nowEpoch = Int64(nowDate.timeIntervalSince1970)
        var trackers = (try sourceRepo.readKV([PendingImageTracker].self, key: Self.pendingImagesKey)) ?? []
        var existingKeys = Set(trackers.map { "\($0.roomId):\($0.msgKey)" })
        var appendedAny = false
        for entry in seeds {
            let key = "\(entry.roomId):\(entry.msgKey)"
            if existingKeys.insert(key).inserted {
                trackers.append(PendingImageTracker(
                    roomId: entry.roomId,
                    roomTitle: entry.roomTitle,
                    roomKind: entry.roomKind,
                    msgKey: entry.msgKey,
                    sentTs: entry.sentTs,
                    firstSeenTs: nowEpoch,
                    lastCheckedTs: nowEpoch,
                    attempts: 0
                ))
                appendedAny = true
            }
        }
        if appendedAny {
            try sourceRepo.writeKV(trackers, key: Self.pendingImagesKey, now: nowISO)
        }
    }

    // MARK: - Message & Article Ingestion

    private struct PreparedMessageOutcome {
        let record: SourceRecord?
        let pendingArticles: [(id: Int64, priority: Int, title: String)]
        let hasPendingImage: Bool
    }

    private func prepareMessageRecord(
        _ row: WebMessageRow,
        room: WxDBRoomSelection,
        config: WxDBConfig
    ) async throws -> PreparedMessageOutcome {
        guard !row.recalled else {
            return PreparedMessageOutcome(record: nil, pendingArticles: [], hasPendingImage: false)
        }

        let stream = Self.roomStreamKey(room.roomId)
        let nowDate = nowProvider()
        let nowISO = ISO8601Timestamp.string(from: nowDate)
        let receivedDate = Date(timeIntervalSince1970: TimeInterval(row.sentTs))
        let receivedISO = ISO8601Timestamp.string(from: receivedDate)
        let sourceID = DeterministicUUID.make(name: "wxdb:\(stream):\(row.msgKey)")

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
        // Track messages whose image attachment is currently only `quality == "thumb"` (or missing `blob_sha256`)
        // so `refreshPendingImages` captures them once wx-db upgrades them to `original`.
        var assetHashes: [String] = []
        var blobJobs: [(index: Int, sha: String, mime: String?, filename: String?)] = []
        var sawPendingThumbImage = false
        for (idx, att) in row.attachments.enumerated() {
            if let ocr = att.ocrText?.trimmingCharacters(in: .whitespacesAndNewlines), !ocr.isEmpty {
                appendBlock(author: "图片文字", quoted: false, text: ocr)
            }
            if let transcript = att.transcriptText?.trimmingCharacters(in: .whitespacesAndNewlines), !transcript.isEmpty {
                appendBlock(author: row.senderName.isEmpty ? room.title : row.senderName, quoted: false, text: transcript)
            }
            guard att.role == "image" else { continue }
            if att.slot == "thumb" || att.quality == "thumb" || (att.blobSha256?.isEmpty ?? true) {
                sawPendingThumbImage = true
                continue
            }
            guard let sha = att.blobSha256, !sha.isEmpty, attachmentStore != nil else { continue }
            blobJobs.append((idx, sha, att.mime, att.filename))
        }
        var hadTransientBlobFailure = false
        if let attachmentStore, !blobJobs.isEmpty {
            if blobJobs.count == 1, let job = blobJobs.first {
                switch await downloadBlobIfAvailable(
                    sha256: job.sha, mime: job.mime, filename: job.filename, config: config, store: attachmentStore
                ) {
                case .stored(let storedHash):
                    assetHashes.append(storedHash)
                case .transientFailure:
                    hadTransientBlobFailure = true
                case .permanentFailure:
                    break
                }
            } else {
                let downloaded: [(Int, BlobDownloadResult)] = await withTaskGroup(of: (Int, BlobDownloadResult).self) { group in
                    var next = 0
                    let limit = min(4, blobJobs.count)
                    func addNext() {
                        guard next < blobJobs.count else { return }
                        let job = blobJobs[next]
                        next += 1
                        group.addTask {
                            let res = await self.downloadBlobIfAvailable(
                                sha256: job.sha, mime: job.mime, filename: job.filename, config: config, store: attachmentStore
                            )
                            return (job.index, res)
                        }
                    }
                    for _ in 0..<limit { addNext() }
                    var collected: [(Int, BlobDownloadResult)] = []
                    while let item = await group.next() {
                        collected.append(item)
                        addNext()
                    }
                    return collected.sorted { $0.0 < $1.0 }
                }
                for (_, result) in downloaded {
                    switch result {
                    case .stored(let h):
                        if !assetHashes.contains(h) {
                            assetHashes.append(h)
                        }
                    case .transientFailure:
                        hadTransientBlobFailure = true
                    case .permanentFailure:
                        break
                    }
                }
            }
        }
        let hasPendingImage = hadTransientBlobFailure || (sawPendingThumbImage && blobJobs.isEmpty)

        // Hydrate linked official-account articles (consumes `partial` or `complete` offline HTML immediately;
        // attaches static promo poster `/blob/` images for sparse-text image-heavy articles so 4B VLM can read them;
        // tracks `pending` articles with exponential backoff + TTL, prioritizing promo/offer titles).
        var pendingArticles: [(id: Int64, priority: Int, title: String)] = []
        let articles = row.articles ?? []
        var articlePosterCount = 0
        for artRef in articles.sorted(by: { $0.itemIndex < $1.itemIndex }) {
            let pub = artRef.publisherName ?? room.title
            if artRef.captureState == "complete" || artRef.captureState == "partial" {
                if let article = try? await fetchArticle(id: artRef.articleId, config: config) {
                    let resolvedTitle = article.title ?? artRef.title
                    let plain = Self.extractPlainText(fromSafeHTML: article.safeHtml)
                    let header = [resolvedTitle, article.canonicalUrl].filter { !$0.isEmpty }.joined(separator: "\n")
                    let body = plain.isEmpty ? header : "\(header)\n\n\(plain)"
                    appendBlock(author: article.publisherName ?? pub, quoted: false, text: body)

                    if let attachmentStore,
                       articlePosterCount < Self.maxArticlePosterImagesPerSource,
                       Self.shouldExtractArticlePosters(
                           plainText: plain,
                           title: resolvedTitle,
                           isOfficial: room.kind == .biz,
                           articleCountInMessage: articles.count
                       ) {
                        let remainingBudget = min(
                            Self.maxArticlePosterImagesPerArticle,
                            Self.maxArticlePosterImagesPerSource - articlePosterCount
                        )
                        let shas = Self.extractArticleBlobSHA256s(fromSafeHTML: article.safeHtml)
                        let posterHashes = await downloadArticlePosterBlobs(
                            shas: shas,
                            config: config,
                            store: attachmentStore,
                            maxCount: remainingBudget
                        )
                        for h in posterHashes where !assetHashes.contains(h) {
                            assetHashes.append(h)
                            articlePosterCount += 1
                        }
                    }
                } else {
                    appendBlock(author: pub, quoted: false, text: "\(artRef.title)\n\(artRef.canonicalUrl)")
                }
            } else {
                appendBlock(author: pub, quoted: false, text: "\(artRef.title)\n\(artRef.canonicalUrl)")
                if artRef.captureState == "pending" {
                    let prio = Self.offerArticleTitleKeywords.contains(where: { artRef.title.contains($0) }) ? 1 : 0
                    pendingArticles.append((artRef.articleId, prio, artRef.title))
                }
            }
        }

        guard !blocks.isEmpty || !assetHashes.isEmpty else {
            return PreparedMessageOutcome(record: nil, pendingArticles: [], hasPendingImage: hasPendingImage)
        }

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

        return PreparedMessageOutcome(record: record, pendingArticles: pendingArticles, hasPendingImage: hasPendingImage)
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

        // Select due trackers up to `maxPendingArticleChecksPerPoll` and fetch them with bounded concurrency (4).
        var dueTrackers: [PendingArticleTracker] = []
        for var item in orderedTrackers {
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
            dueTrackers.append(item)
        }

        let fetchedArticles: [(PendingArticleTracker, RenderedArticleResponse?)] = await withTaskGroup(
            of: (Int, PendingArticleTracker, RenderedArticleResponse?).self
        ) { group in
            var next = 0
            let maxConcurrent = min(4, dueTrackers.count)
            func enqueueNext() {
                guard next < dueTrackers.count else { return }
                let idx = next
                let item = dueTrackers[idx]
                next += 1
                group.addTask {
                    let article = try? await self.fetchArticle(id: item.articleId, config: config)
                    return (idx, item, article)
                }
            }
            for _ in 0..<maxConcurrent { enqueueNext() }
            var results: [(Int, PendingArticleTracker, RenderedArticleResponse?)] = []
            results.reserveCapacity(dueTrackers.count)
            while let row = await group.next() {
                results.append(row)
                enqueueNext()
            }
            return results.sorted { $0.0 < $1.0 }.map { ($0.1, $0.2) }
        }

        for (item, article) in fetchedArticles {
            guard let article else {
                remaining.append(item)
                continue
            }
            if article.captureState == "complete" || article.captureState == "partial" {
                let plain = Self.extractPlainText(fromSafeHTML: article.safeHtml)
                guard let existing = try sourceRepo.fetchSource(id: item.sourceId) else {
                    continue
                }
                let resolvedTitle = article.title ?? item.title ?? ""
                let isOfficial = item.isOfficial ?? (existing.kind == .wxOfficial)
                var posterHashes: [String] = []
                if let attachmentStore,
                   existing.assetHashes.count < Self.maxArticlePosterImagesPerSource,
                   Self.shouldExtractArticlePosters(
                       plainText: plain,
                       title: resolvedTitle,
                       isOfficial: isOfficial,
                       articleCountInMessage: max(1, existing.evidenceBlocks.count)
                   ) {
                    let budget = min(
                        Self.maxArticlePosterImagesPerArticle,
                        Self.maxArticlePosterImagesPerSource - existing.assetHashes.count
                    )
                    let shas = Self.extractArticleBlobSHA256s(fromSafeHTML: article.safeHtml)
                    posterHashes = await downloadArticlePosterBlobs(
                        shas: shas,
                        config: config,
                        store: attachmentStore,
                        maxCount: budget
                    )
                }
                if !plain.isEmpty || !posterHashes.isEmpty {
                    var blocks = existing.evidenceBlocks
                    if !plain.isEmpty {
                        let header = [article.title, article.canonicalUrl].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n")
                        let enriched = "\(header)\n\n\(plain)"
                        blocks.append(SourceBlock(
                            id: "B\(blocks.count + 1)",
                            author: article.publisherName ?? existing.senderId ?? "公众号",
                            quoted: false,
                            text: enriched
                        ))
                    }
                    let mergedText = blocks.map(\.text).joined(separator: "\n\n")
                    let revised = try sourceRepo.updateSourceMaterial(
                        sourceId: existing.id,
                        rawText: mergedText,
                        blocks: blocks,
                        assetHashes: posterHashes.isEmpty ? nil : posterHashes,
                        now: nowISO
                    )
                    updatedSources.append(revised)
                }
            } else if article.captureState == "pending" {
                remaining.append(item)
            }
        }

        if remaining != trackers {
            try sourceRepo.writeKV(remaining, key: Self.pendingArticlesKey, now: nowISO)
        }
        return updatedSources
    }

    /// Checks tracked `quality == "thumb"` image messages subject to exponential backoff and 7-day TTL,
    /// capturing or upgrading the owning `SourceRecord` once `wx-db` upgrades the blob to `original`.
    public func refreshPendingImages(
        config: WxDBConfig,
        sourceRepo: SourceRepository
    ) async throws -> [SourceRecord] {
        guard let trackers = try sourceRepo.readKV([PendingImageTracker].self, key: Self.pendingImagesKey),
              !trackers.isEmpty else {
            return []
        }

        let nowDate = nowProvider()
        let nowTs = Int64(nowDate.timeIntervalSince1970)
        let nowISO = ISO8601Timestamp.string(from: nowDate)

        var updatedSources: [SourceRecord] = []
        var remaining: [PendingImageTracker] = []
        var checksPerformed = 0

        let orderedTrackers = trackers.sorted { $0.firstSeenTs > $1.firstSeenTs }
        var dueTrackers: [PendingImageTracker] = []
        for var item in orderedTrackers {
            if nowTs - item.firstSeenTs >= Self.pendingImageTTLSeconds || item.attempts >= Self.maxPendingImageAttempts {
                continue
            }
            let backoff = Self.backoffSeconds(forAttempt: item.attempts)
            if checksPerformed >= Self.maxPendingImageChecksPerPoll || (nowTs - item.lastCheckedTs) < backoff {
                remaining.append(item)
                continue
            }
            checksPerformed += 1
            item.lastCheckedTs = nowTs
            item.attempts += 1
            dueTrackers.append(item)
        }

        let fetchedRows: [(PendingImageTracker, WebMessageRow?, Bool)] = await withTaskGroup(
            of: (Int, PendingImageTracker, WebMessageRow?, Bool).self
        ) { group in
            var next = 0
            let maxConcurrent = min(4, dueTrackers.count)
            func enqueueNext() {
                guard next < dueTrackers.count else { return }
                let idx = next
                let item = dueTrackers[idx]
                next += 1
                group.addTask {
                    do {
                        let rows = try await self.fetchRoomMessages(
                            roomId: item.roomId,
                            queryItems: [
                                URLQueryItem(name: "after_ts", value: String(max(0, item.sentTs - 1))),
                                URLQueryItem(name: "after_seq", value: "0"),
                                URLQueryItem(name: "after_id", value: "0"),
                                URLQueryItem(name: "limit", value: "50"),
                            ],
                            config: config
                        )
                        let matched = rows.first { $0.msgKey == item.msgKey }
                        return (idx, item, matched, true)
                    } catch {
                        return (idx, item, nil, false)
                    }
                }
            }
            for _ in 0..<maxConcurrent { enqueueNext() }
            var results: [(Int, PendingImageTracker, WebMessageRow?, Bool)] = []
            results.reserveCapacity(dueTrackers.count)
            while let row = await group.next() {
                results.append(row)
                enqueueNext()
            }
            return results.sorted { $0.0 < $1.0 }.map { ($0.1, $0.2, $0.3) }
        }

        var newlyCapturedRecords: [SourceRecord] = []
        var newPendingArticles: [PendingArticleSeed] = []
        for (item, row, fetchedOK) in fetchedRows {
            guard fetchedOK else {
                remaining.append(item)
                continue
            }
            guard let row else {
                continue
            }
            if row.recalled {
                continue
            }
            let room = WxDBRoomSelection(roomId: item.roomId, title: item.roomTitle, kind: item.roomKind)
            let prepared = try await prepareMessageRecord(row, room: room, config: config)
            if prepared.hasPendingImage {
                remaining.append(item)
                continue
            }
            guard let record = prepared.record else {
                continue
            }
            if let existing = try sourceRepo.fetchSource(id: record.id) {
                var mergedBlocks = existing.evidenceBlocks
                for blk in record.blocks where !mergedBlocks.contains(where: { $0.text == blk.text && $0.quoted == blk.quoted }) {
                    mergedBlocks.append(SourceBlock(
                        id: "B\(mergedBlocks.count + 1)",
                        author: blk.author,
                        quoted: blk.quoted,
                        text: blk.text
                    ))
                }
                let mergedText = mergedBlocks.map(\.text).joined(separator: "\n\n")
                let revised = try sourceRepo.updateSourceMaterial(
                    sourceId: existing.id,
                    rawText: mergedText,
                    blocks: mergedBlocks,
                    assetHashes: record.assetHashes.isEmpty ? nil : record.assetHashes,
                    now: nowISO
                )
                if revised.revision > existing.revision {
                    updatedSources.append(revised)
                }
            } else {
                newlyCapturedRecords.append(record)
                for art in prepared.pendingArticles {
                    newPendingArticles.append(PendingArticleSeed(
                        sourceId: record.id,
                        articleId: art.id,
                        priority: art.priority,
                        title: art.title,
                        isOfficial: room.kind == .biz
                    ))
                }
            }
        }

        if !newlyCapturedRecords.isEmpty {
            let saved = try sourceRepo.captureSourcesBatch(newlyCapturedRecords, now: nowISO)
            updatedSources.append(contentsOf: saved)
        }
        try persistPendingArticleTrackers(newPendingArticles, sourceRepo: sourceRepo)

        if remaining != trackers {
            try sourceRepo.writeKV(remaining, key: Self.pendingImagesKey, now: nowISO)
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

    private enum BlobDownloadResult: Sendable {
        case stored(String)
        case transientFailure
        case permanentFailure
    }

    private func downloadBlobIfAvailable(
        sha256: String,
        mime: String?,
        filename: String?,
        config: WxDBConfig,
        store: AttachmentStore
    ) async -> BlobDownloadResult {
        // Deduplicate reposted posters: if this exact sha256 is already stored locally, skip HTTP download & hashing.
        let guessedExt = Self.fileExtension(mime: mime, filename: filename)
        let normalizedSha = sha256.lowercased()
        if store.exists(sha256: normalizedSha, ext: guessedExt) {
            return .stored("\(normalizedSha).\(guessedExt)")
        }
        for candidateExt in ["jpg", "png", "webp", "jpeg"] where candidateExt != guessedExt {
            if store.exists(sha256: normalizedSha, ext: candidateExt) {
                return .stored("\(normalizedSha).\(candidateExt)")
            }
        }
        guard let url = buildURL(path: "/blob/\(sha256)", queryItems: [URLQueryItem(name: "raw", value: "0")], config: config) else {
            return .permanentFailure
        }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.timeoutInterval = 20
        if let token = config.apiToken {
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        let data: Data
        let http: HTTPURLResponse
        do {
            (data, http) = try await transport.perform(req)
        } catch {
            // Timeout, connection refused, network drop, etc. -> retry via `wxdb:pending_images`.
            return .transientFailure
        }
        if http.statusCode == 408 || http.statusCode == 429 || http.statusCode >= 500 {
            return .transientFailure
        }
        guard (200..<300).contains(http.statusCode) else {
            // 404 / 410 and other client errors indicate a permanently absent/invalid blob.
            return .permanentFailure
        }
        guard !data.isEmpty,
              VisionPosterAnalyzer.isDecodableImage(data),
              !VisionPosterAnalyzer.isUnreadableThumbnail(data) else {
            return .permanentFailure
        }
        let ext = Self.fileExtension(mime: http.value(forHTTPHeaderField: "Content-Type") ?? mime, filename: filename)
        guard let ref = try? store.store(data: data, ext: ext, role: .poster, caption: filename) else {
            return .transientFailure
        }
        return .stored("\(ref.sha256).\(ref.ext)")
    }

    private func downloadArticlePosterBlobs(
        shas: [String],
        config: WxDBConfig,
        store: AttachmentStore,
        maxCount: Int
    ) async -> [String] {
        guard !shas.isEmpty, maxCount > 0 else { return [] }
        let candidates = Array(shas.prefix(40))
        let downloaded: [(Int, String)] = await withTaskGroup(of: (Int, String?).self) { group in
            var next = 0
            let concurrency = min(4, candidates.count)
            func addNext() {
                guard next < candidates.count else { return }
                let idx = next
                let sha = candidates[idx]
                next += 1
                group.addTask {
                    let stored = await self.downloadArticlePosterIfContent(sha256: sha, config: config, store: store)
                    return (idx, stored)
                }
            }
            for _ in 0..<concurrency { addNext() }
            var collected: [(Int, String)] = []
            while let (idx, hash) = await group.next() {
                if let hash { collected.append((idx, hash)) }
                addNext()
            }
            return collected.sorted { $0.0 < $1.0 }
        }
        var out: [String] = []
        for (_, h) in downloaded {
            if !out.contains(h) {
                out.append(h)
                if out.count >= maxCount { break }
            }
        }
        return out
    }

    private func downloadArticlePosterIfContent(
        sha256: String,
        config: WxDBConfig,
        store: AttachmentStore
    ) async -> String? {
        let normalizedSha = sha256.lowercased()
        for candidateExt in ["jpg", "png", "webp", "jpeg"] {
            if store.exists(sha256: normalizedSha, ext: candidateExt) {
                let ref = AttachmentRef(sha256: normalizedSha, ext: candidateExt, role: .poster)
                if let data = try? store.readData(for: ref),
                   VisionPosterAnalyzer.isArticleContentPoster(data) {
                    return "\(normalizedSha).\(candidateExt)"
                }
                return nil
            }
        }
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
              VisionPosterAnalyzer.isArticleContentPoster(data) else {
            return nil
        }
        let ext = Self.fileExtension(mime: http.value(forHTTPHeaderField: "Content-Type"), filename: nil)
        guard let ref = try? store.store(data: data, ext: ext, role: .poster) else {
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
    private static let pendingArticlesKey = "wxdb:pending_articles"
    private static let pendingImagesKey = "wxdb:pending_images"

    private static let articleBlobSHARegex = try! NSRegularExpression(
        pattern: #"/blob/([0-9a-fA-F]{64})"#
    )

    static func shouldExtractArticlePosters(
        plainText: String,
        title: String,
        isOfficial: Bool,
        articleCountInMessage: Int
    ) -> Bool {
        let trimmed = plainText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count < sparseArticlePlainTextThreshold else { return false }
        let matchesOfferTitle = offerArticleTitleKeywords.contains { title.contains($0) }
        if matchesOfferTitle { return true }
        return isOfficial && articleCountInMessage <= 1
    }

    public static func extractArticleBlobSHA256s(fromSafeHTML html: String) -> [String] {
        guard !html.isEmpty else { return [] }
        let range = NSRange(html.startIndex..<html.endIndex, in: html)
        var seen = Set<String>()
        var out: [String] = []
        for match in articleBlobSHARegex.matches(in: html, range: range) {
            let cap = match.range(at: 1)
            if cap.location != NSNotFound, let r = Range(cap, in: html) {
                let sha = String(html[r]).lowercased()
                if seen.insert(sha).inserted {
                    out.append(sha)
                }
            }
        }
        return out
    }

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

    private static let scriptStyleHTMLRegex = try! NSRegularExpression(
        pattern: #"(?is)<(script|style)[^>]*>.*?</\1>"#
    )
    private static let blockBoundaryHTMLRegex = try! NSRegularExpression(
        pattern: #"(?i)<br\s*/?>|</(p|div|li|h[1-6]|tr|section|article|blockquote)>"#
    )
    private static let stripTagsHTMLRegex = try! NSRegularExpression(
        pattern: #"<[^>]+>"#
    )
    private static let horizontalWhitespaceRegex = try! NSRegularExpression(
        pattern: #"[ \t\r]+"#
    )
    private static let htmlEntities: [(String, String)] = [
        ("&nbsp;", " "),
        ("&amp;", "&"),
        ("&lt;", "<"),
        ("&gt;", ">"),
        ("&quot;", "\""),
        ("&#39;", "'"),
        ("&apos;", "'"),
        ("&yen;", "¥"),
    ]

    private static let blockTagNames: Set<String> = [
        "br", "p", "div", "section", "li", "tr", "h1", "h2", "h3", "h4", "h5", "h6", "article", "blockquote",
    ]

    /// Converts wx-db's sanitized offline `safe_html` into clean paragraph-separated plain text in a single
    /// streaming pass that stops immediately at `maxArticlePlainTextChars` (avoiding 3x full-document regex copies).
    public static func extractPlainText(fromSafeHTML html: String) -> String {
        guard !html.isEmpty else { return "" }
        var out = ""
        out.reserveCapacity(min(html.utf8.count, maxArticlePlainTextChars * 3))
        var emittedCount = 0
        var pendingSpace = false
        var pendingNewline = false
        var skippingTag: String? = nil

        let scalars = html.unicodeScalars
        var i = scalars.startIndex
        let end = scalars.endIndex

        func emit(_ ch: UnicodeScalar) {
            if ch == "\n" || ch == "\r" {
                pendingNewline = true
                pendingSpace = false
                return
            }
            if ch == " " || ch == "\t" || ch == "\u{00A0}" || ch == "\u{000C}" {
                if emittedCount > 0 && !pendingNewline {
                    pendingSpace = true
                }
                return
            }
            if pendingNewline {
                if emittedCount > 0 {
                    out.append("\n")
                    emittedCount += 1
                }
                pendingNewline = false
                pendingSpace = false
            } else if pendingSpace {
                out.append(" ")
                emittedCount += 1
                pendingSpace = false
            }
            out.unicodeScalars.append(ch)
            emittedCount += 1
        }

        while i < end && emittedCount < maxArticlePlainTextChars {
            let c = scalars[i]
            if c == "<" {
                let tagStart = scalars.index(after: i)
                var tagEnd = tagStart
                while tagEnd < end && scalars[tagEnd] != ">" {
                    tagEnd = scalars.index(after: tagEnd)
                }
                let rawTag = String(scalars[tagStart..<tagEnd])
                let trimmed = rawTag.trimmingCharacters(in: .whitespacesAndNewlines)
                let isClosing = trimmed.hasPrefix("/")
                let nameBody = isClosing ? trimmed.dropFirst() : Substring(trimmed)
                let tagName = nameBody.prefix(while: { $0.isLetter || $0.isNumber }).lowercased()

                if let activeSkip = skippingTag {
                    if isClosing && tagName == activeSkip {
                        skippingTag = nil
                    }
                } else if !isClosing && (tagName == "script" || tagName == "style") {
                    skippingTag = tagName
                } else if blockTagNames.contains(tagName) {
                    pendingNewline = true
                    pendingSpace = false
                }
                i = tagEnd < end ? scalars.index(after: tagEnd) : end
                continue
            }

            if skippingTag != nil {
                i = scalars.index(after: i)
                continue
            }

            if c == "&" {
                var semi = scalars.index(after: i)
                var steps = 0
                while semi < end && scalars[semi] != ";" && steps < 10 {
                    semi = scalars.index(after: semi)
                    steps += 1
                }
                if semi < end && scalars[semi] == ";" {
                    let entity = String(scalars[i...semi])
                    if let (_, replacement) = htmlEntities.first(where: { $0.0 == entity }) {
                        for repScalar in replacement.unicodeScalars {
                            emit(repScalar)
                            if emittedCount >= maxArticlePlainTextChars { break }
                        }
                        i = scalars.index(after: semi)
                        continue
                    }
                }
            }

            emit(c)
            i = scalars.index(after: i)
        }

        if out.count > maxArticlePlainTextChars {
            return String(out.prefix(maxArticlePlainTextChars))
        }
        return out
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
        var title: String?
        var isOfficial: Bool?
    }

    private struct PendingImageTracker: Codable, Equatable, Sendable {
        let roomId: String
        let roomTitle: String
        let roomKind: WxDBRoomKind
        let msgKey: String
        let sentTs: Int64
        let firstSeenTs: Int64
        var lastCheckedTs: Int64
        var attempts: Int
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
