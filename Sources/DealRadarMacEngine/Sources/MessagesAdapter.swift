import DealRadarAI
import DealRadarCore
import Foundation
import SQLite3

public enum MessagesPermissionStatus: Equatable, Sendable {
    case authorized
    case denied
    case unavailable(String)
}

/// Read-only macOS `~/Library/Messages/chat.db` acquisition adapter.
/// - Dual independent cursors in `local_kv`: `live_high_water_rowid` (forward) & `backfill_floor_rowid` (backward to 0).
/// - Stable `message.guid` persisted as `sources.upstream_id`.
/// - Decodes `message.attributedBody` `typedstream` blobs when `message.text` is empty.
/// - Converts `.heic` posters to PNG, stores originals in `AttachmentStore`, and tracks missing/evicted `.icloud`
///   attachments via bounded `attachment_retry_attempts` (max 2).
public final class MessagesAdapter: SourceAdapter, @unchecked Sendable {
    public static let defaultChatDBURL: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Messages/chat.db")
    public static let maxAttachmentRetryAttempts = SourceRepository.maxAttachmentRetryAttempts
    public static let automaticRetryCooldownSeconds: TimeInterval = 30
    private static let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    public let streamKey: String = "messages:default"
    public let chatDBURL: URL
    private let sourceRepo: SourceRepository
    private let attachmentStore: AttachmentStore
    private struct FileFingerprint: Equatable {
        let ino: UInt64
        let size: Int64
        let mtimeSec: Int
        let mtimeNsec: Int

        static func read(path: String) -> FileFingerprint? {
            var st = Darwin.stat()
            guard fstatat(AT_FDCWD, path, &st, 0) == 0 else { return nil }
            return FileFingerprint(
                ino: st.st_ino,
                size: st.st_size,
                mtimeSec: st.st_mtimespec.tv_sec,
                mtimeNsec: st.st_mtimespec.tv_nsec
            )
        }
    }

    private struct EmptyPollFingerprint: Equatable {
        let cursor: Int64
        let dbFile: FileFingerprint?
        let walFile: FileFingerprint?
    }

    private let statLock = NSLock()
    private var lastEmptyPoll: EmptyPollFingerprint?

    private let monitorQueue = DispatchQueue(label: "dev.moooyo.rewardsfilter.messages.monitor")
    private let ioQueue = DispatchQueue(label: "dev.moooyo.rewardsfilter.messages.io", qos: .utility)
    private var directoryFD: Int32 = -1
    private var fileSource: DispatchSourceFileSystemObject?
    private var pollTimer: DispatchSourceTimer?
    private var debounceWorkItem: DispatchWorkItem?

    public init(
        chatDBURL: URL = MessagesAdapter.defaultChatDBURL,
        sourceRepository: SourceRepository,
        attachmentStore: AttachmentStore
    ) {
        self.chatDBURL = chatDBURL
        self.sourceRepo = sourceRepository
        self.attachmentStore = attachmentStore
    }

    deinit {
        stopMonitoring()
    }

    // MARK: - Permission & Live Monitoring

    public func checkPermission() -> MessagesPermissionStatus {
        let fd = Darwin.open(chatDBURL.path, O_RDONLY)
        if fd < 0 {
            let err = errno
            if err == ENOENT { return .unavailable("Messages database not found") }
            if err == EACCES || err == EPERM { return .denied }
            return .unavailable("Unable to open Messages database (errno \(err))")
        }
        Darwin.close(fd)

        var db: OpaquePointer?
        let rc = sqlite3_open_v2(chatDBURL.path, &db, SQLITE_OPEN_READONLY, nil)
        defer { if let db { sqlite3_close(db) } }
        guard rc == SQLITE_OK, let db else { return .unavailable("Messages database busy") }
        sqlite3_busy_timeout(db, 2_000)

        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT MAX(ROWID) FROM message;", -1, &stmt, nil) == SQLITE_OK else {
            return .unavailable("Messages database unreadable")
        }
        defer { sqlite3_finalize(stmt) }
        let stepRC = sqlite3_step(stmt)
        if stepRC == SQLITE_ROW || stepRC == SQLITE_DONE || stepRC == SQLITE_BUSY || stepRC == SQLITE_LOCKED {
            return .authorized
        }
        return .denied
    }

    public func startMonitoring(onChange: @escaping @Sendable () -> Void) {
        stopMonitoring()
        let folderURL = chatDBURL.deletingLastPathComponent()
        let fd = Darwin.open(folderURL.path, O_EVTONLY)
        if fd >= 0 {
            directoryFD = fd
            let src = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: fd,
                eventMask: [.write, .extend, .attrib, .rename],
                queue: monitorQueue
            )
            // Coalesce rapid WAL/SHM/attachment FS bursts into a single poll callback.
            src.setEventHandler { [weak self] in
                guard let self else { return }
                self.debounceWorkItem?.cancel()
                let work = DispatchWorkItem { onChange() }
                self.debounceWorkItem = work
                self.monitorQueue.asyncAfter(deadline: .now() + .seconds(1), execute: work)
            }
            src.setCancelHandler { [fd] in Darwin.close(fd) }
            src.resume()
            fileSource = src
        }
        // Fallback safety poll (120s when FS watcher is active, 30s otherwise) with generous timer leeway for energy efficiency.
        let intervalSeconds = (fd >= 0) ? 120 : 30
        let timer = DispatchSource.makeTimerSource(queue: monitorQueue)
        timer.schedule(
            deadline: .now() + .seconds(intervalSeconds),
            repeating: .seconds(intervalSeconds),
            leeway: .seconds(fd >= 0 ? 15 : 5)
        )
        timer.setEventHandler { onChange() }
        timer.resume()
        pollTimer = timer
    }

    public func stopMonitoring() {
        debounceWorkItem?.cancel()
        debounceWorkItem = nil
        fileSource?.cancel()
        fileSource = nil
        directoryFD = -1
        pollTimer?.cancel()
        pollTimer = nil
    }

    // MARK: - Dual-Cursor SourceAdapter Paging

    public func latestRowID() throws -> Int64 {
        try withReadOnlyDB { db in
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, "SELECT COALESCE(MAX(ROWID), 0) FROM message;", -1, &stmt, nil) == SQLITE_OK else {
                throw sqliteError(db)
            }
            defer { sqlite3_finalize(stmt) }
            let stepRC = sqlite3_step(stmt)
            if stepRC == SQLITE_ROW { return sqlite3_column_int64(stmt, 0) }
            if stepRC == SQLITE_DONE { return 0 }
            throw sqliteError(db)
        }
    }

    /// Atomically initializes the live cursor on a brand-new library so live polling watches `> latestRowID`.
    @discardableResult
    public func initializeLiveCursorIfNeeded() throws -> Int64 {
        let liveKey = LocalKVKey.streamLiveCursor(streamKey)
        if let existing = try sourceRepo.readCursor(key: liveKey) {
            return existing
        }
        let maxID = try latestRowID()
        _ = try sourceRepo.initializeLiveCursorIfNeeded(
            liveKey: liveKey,
            latestRowID: maxID
        )
        return (try sourceRepo.readCursor(key: liveKey)) ?? maxID
    }

    public func pollLive(limit: Int = 100) async throws -> SourcePageResult {
        try await withCheckedThrowingContinuation { continuation in
            ioQueue.async {
                do {
                    continuation.resume(returning: try self.pollLiveSync(limit: limit))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private func pollLiveSync(limit: Int) throws -> SourcePageResult {
        // Fast stat()-only check before opening library.sqlite or chat.db: if neither chat.db nor chat.db-wal
        // changed since the previous empty poll, skip SQLite cursor read and chat.db open completely.
        let dbFile = FileFingerprint.read(path: chatDBURL.path)
        let walFile = FileFingerprint.read(path: chatDBURL.path + "-wal")
        if let dbFile,
           let cached = statLock.withLock({ lastEmptyPoll }),
           cached.dbFile == dbFile && cached.walFile == walFile {
            return SourcePageResult(capturedSources: [], rawRowCount: 0, reachedEnd: true)
        }

        let liveKey = LocalKVKey.streamLiveCursor(streamKey)
        let afterRowID = try initializeLiveCursorIfNeeded()

        let currentStat = EmptyPollFingerprint(
            cursor: afterRowID,
            dbFile: dbFile,
            walFile: walFile
        )
        if currentStat.dbFile != nil,
           statLock.withLock({ lastEmptyPoll == currentStat }) {
            return SourcePageResult(capturedSources: [], rawRowCount: 0, reachedEnd: true)
        }

        let (rows, maxRowID) = try fetchInboundRows(
            sql: """
                SELECT m.ROWID, COALESCE(m.guid, ''), COALESCE(h.id, ''), COALESCE(m.text, ''), m.attributedBody, m.date
                FROM message m
                LEFT JOIN handle h ON h.ROWID = m.handle_id
                WHERE m.is_from_me = 0 AND m.ROWID > ?
                ORDER BY m.ROWID ASC
                LIMIT ?;
            """,
            cursor: afterRowID,
            limit: limit
        )

        if rows.isEmpty {
            if currentStat.dbFile != nil {
                statLock.withLock { lastEmptyPoll = currentStat }
            }
            return SourcePageResult(capturedSources: [], rawRowCount: 0, reachedEnd: true)
        }
        statLock.withLock { lastEmptyPoll = nil }

        var prepared: [SourceRecord] = []
        prepared.reserveCapacity(rows.count)
        for row in rows {
            if let source = buildSourceRecord(row: row) {
                prepared.append(source)
            }
        }
        let nextCursor = maxRowID > afterRowID ? maxRowID : nil
        let captured = try sourceRepo.captureSourcesBatch(
            prepared,
            cursorKey: nextCursor != nil ? liveKey : nil,
            cursorValue: nextCursor
        )
        return SourcePageResult(capturedSources: captured, rawRowCount: rows.count, reachedEnd: rows.count < limit)
    }

    /// Re-checks sources with `attachment_retry_attempts` in `1...maxAttachmentRetryAttempts` to pick up delayed
    /// `.icloud` downloads, reusing a single read-only `chat.db` handle across the entire pending batch.
    /// - When `ignoreCooldown` is `false` (automatic background calls), attachments already present on disk are
    ///   materialized immediately, while still-missing attachments whose `updatedAt` is `< automaticRetryCooldownSeconds`
    ///   ago skip consuming a retry attempt so rapid FS watcher bursts never exhaust retries before iCloud finishes.
    /// - Pure-image sources whose attachment row disappeared or whose retries are exhausted settle cleanly to `.skipped`
    ///   instead of looping in `.failed`.
    @discardableResult
    public func retryPendingAttachments(ignoreCooldown: Bool = false, now: Date = Date()) throws -> Int {
        let pending = try sourceRepo.listAttachmentRetrySources()
        guard !pending.isEmpty else { return 0 }

        var guidList: [String] = []
        guidList.reserveCapacity(pending.count)
        for src in pending {
            if let guid = src.upstreamId, !guid.isEmpty {
                guidList.append(guid)
            }
        }

        // Open `chat.db` once for the entire retry batch instead of opening/closing per source.
        var attachmentsByGUID: [String: MessageImageAttachments] = [:]
        if !guidList.isEmpty {
            attachmentsByGUID = try withReadOnlyDB { db in
                var map: [String: MessageImageAttachments] = [:]
                map.reserveCapacity(guidList.count)
                for guid in Set(guidList) {
                    map[guid] = try fetchAttachmentPaths(forMessageGUID: guid, in: db)
                }
                return map
            }
        }

        let nowISO = ISO8601Timestamp.string(from: now)
        var materializedCount = 0

        for src in pending {
            let hasText = !src.rawText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || src.evidenceBlocks.contains { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            let inCooldown: Bool = {
                guard !ignoreCooldown,
                      let updatedDate = ISO8601Timestamp.date(from: src.updatedAt) else {
                    return false
                }
                return now.timeIntervalSince(updatedDate) < Self.automaticRetryCooldownSeconds
            }()

            func settlePureImageSourceIfEmpty(_ updated: SourceRecord) throws {
                guard !hasText && updated.assetHashes.isEmpty else { return }
                let nextDiscover: LaneStatus? = (updated.discoverStatus == .pending || updated.discoverStatus == .failed) ? .skipped : nil
                let nextFact: LaneStatus? = (updated.factStatus == .pending || updated.factStatus == .failed) ? .skipped : nil
                if nextDiscover != nil || nextFact != nil {
                    try sourceRepo.markSourceLaneStatus(
                        sourceId: updated.id,
                        discoverStatus: nextDiscover,
                        factStatus: nextFact,
                        failureReason: nil,
                        expectedRevision: updated.revision,
                        now: nowISO
                    )
                }
            }

            guard let guid = src.upstreamId, !guid.isEmpty else {
                let updated = try sourceRepo.updateAttachmentRetry(sourceId: src.id, stillMissing: false, now: nowISO)
                try settlePureImageSourceIfEmpty(updated)
                continue
            }

            let attachments = attachmentsByGUID[guid] ?? MessageImageAttachments()
            if attachments.isEmpty {
                if inCooldown { continue }
                let updated = try sourceRepo.updateAttachmentRetry(sourceId: src.id, stillMissing: false, now: nowISO)
                try settlePureImageSourceIfEmpty(updated)
                continue
            }

            let existingHashes = Set(src.assetHashes)
            var newHashes: [String] = []
            var newVisionCodes: [VisionCodeRegion] = []
            var anyMissing = attachments.hasUnmaterializedImage
            for path in attachments.paths {
                if FileManager.default.fileExists(atPath: path) {
                    do {
                        let (ref, data) = try ingestImageAttachmentWithData(atPath: path, sourceId: src.id)
                        if !existingHashes.contains(ref.filename) && !newHashes.contains(ref.filename) {
                            newHashes.append(ref.filename)
                            if let detected = try? VisionPosterAnalyzer.detectSquareQRCodes(in: data, assetHash: ref.sha256) {
                                newVisionCodes.append(contentsOf: detected)
                            }
                        }
                    } catch {
                        anyMissing = true
                    }
                } else {
                    anyMissing = true
                }
            }

            if !newHashes.isEmpty || !newVisionCodes.isEmpty {
                let updated = try sourceRepo.updateAttachmentRetry(
                    sourceId: src.id,
                    materializedHashes: newHashes,
                    visionCodes: newVisionCodes,
                    stillMissing: anyMissing,
                    now: nowISO
                )
                if updated.revision > src.revision { materializedCount += 1 }
            } else if anyMissing {
                if inCooldown { continue }
                let updated = try sourceRepo.updateAttachmentRetry(
                    sourceId: src.id,
                    stillMissing: true,
                    now: nowISO
                )
                if updated.attachmentRetryAttempts > Self.maxAttachmentRetryAttempts {
                    try settlePureImageSourceIfEmpty(updated)
                }
            } else {
                let updated = try sourceRepo.updateAttachmentRetry(
                    sourceId: src.id,
                    stillMissing: false,
                    now: nowISO
                )
                if updated.discoverStatus == .failed && !updated.assetHashes.isEmpty {
                    try sourceRepo.markSourceLaneStatus(
                        sourceId: updated.id,
                        discoverStatus: .pending,
                        failureReason: nil,
                        expectedRevision: updated.revision,
                        now: nowISO
                    )
                } else {
                    try settlePureImageSourceIfEmpty(updated)
                }
            }
        }
        return materializedCount
    }

    // MARK: - AttributedBody Parsing (NSKeyedUnarchiver + Apple Legacy typedstream)

    private static let bplistHeader = Data("bplist00".utf8)
    private static let nsStringMarker = Data("NSString".utf8)

    public static func extractText(fromAttributedBody data: Data) -> String? {
        // Only invoke NSKeyedUnarchiver on binary plist archives (`bplist00`); modern macOS Messages
        // stores `typedstream` blobs, avoiding an NSError exception path on ~100% of rows.
        if data.starts(with: bplistHeader),
           let decoded = try? NSKeyedUnarchiver.unarchivedObject(ofClass: NSAttributedString.self, from: data) {
            let trimmed = decoded.string.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }

        guard let markerRange = data.range(of: nsStringMarker) else { return nil }

        var cursor = markerRange.upperBound
        while cursor < data.endIndex && data[cursor] != 0x2B { cursor = data.index(after: cursor) }
        guard cursor < data.endIndex else { return nil }
        cursor = data.index(after: cursor)
        guard cursor < data.endIndex else { return nil }

        let lenByte = data[cursor]
        cursor = data.index(after: cursor)
        let byteLength: Int
        if lenByte < 0x80 {
            byteLength = Int(lenByte)
        } else if lenByte == 0x81, data.distance(from: cursor, to: data.endIndex) >= 2 {
            let b0 = Int(data[cursor])
            let b1 = Int(data[data.index(cursor, offsetBy: 1)])
            byteLength = b0 | (b1 << 8)
            cursor = data.index(cursor, offsetBy: 2)
        } else if lenByte == 0x82, data.distance(from: cursor, to: data.endIndex) >= 4 {
            let b0 = Int(data[cursor])
            let b1 = Int(data[data.index(cursor, offsetBy: 1)])
            let b2 = Int(data[data.index(cursor, offsetBy: 2)])
            let b3 = Int(data[data.index(cursor, offsetBy: 3)])
            byteLength = b0 | (b1 << 8) | (b2 << 16) | (b3 << 24)
            cursor = data.index(cursor, offsetBy: 4)
        } else {
            return nil
        }

        guard byteLength > 0, data.distance(from: cursor, to: data.endIndex) >= byteLength else { return nil }
        let slice = data[cursor..<data.index(cursor, offsetBy: byteLength)]
        let extracted = String(data: slice, encoding: .utf8)?
            .replacingOccurrences(of: "\u{FFFC}", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return (extracted?.isEmpty == false) ? extracted : nil
    }

    public static func date(fromAppleTimestamp raw: Int64) -> Date {
        let seconds: TimeInterval = raw > 1_000_000_000_000 ? Double(raw) / 1_000_000_000.0 : Double(raw)
        return Date(timeIntervalSinceReferenceDate: seconds)
    }

    /// Queries the most recent inbound messages from `chat.db` (read-only) for an airline login SMS
    /// verification code received within `withinSeconds` of `now` and no earlier than `since`.
    public func latestAirlineVerificationCode(
        forIssuer issuerName: String,
        withinSeconds: TimeInterval = 180,
        since: Date? = nil,
        now: Date = Date()
    ) -> AirlineSMSVerificationCodeMatch? {
        guard FileManager.default.isReadableFile(atPath: chatDBURL.path) else { return nil }
        let windowCutoff = now.addingTimeInterval(-max(10, withinSeconds))
        let effectiveCutoff = since.map { max(windowCutoff, $0) } ?? windowCutoff
        let match: AirlineSMSVerificationCodeMatch?? = try? withReadOnlyDB { db -> AirlineSMSVerificationCodeMatch? in
            let sqlWithTapbackFilter = """
                SELECT m.text, m.attributedBody, m.date, COALESCE(h.id, '') AS sender
                FROM message m
                LEFT JOIN handle h ON h.ROWID = m.handle_id
                WHERE m.is_from_me = 0 AND COALESCE(m.associated_message_type, 0) = 0
                ORDER BY m.ROWID DESC
                LIMIT 80;
            """
            let sqlWithoutTapbackColumn = """
                SELECT m.text, m.attributedBody, m.date, COALESCE(h.id, '') AS sender
                FROM message m
                LEFT JOIN handle h ON h.ROWID = m.handle_id
                WHERE m.is_from_me = 0
                ORDER BY m.ROWID DESC
                LIMIT 80;
            """
            var stmt: OpaquePointer?
            let prepared = sqlite3_prepare_v2(db, sqlWithTapbackFilter, -1, &stmt, nil) == SQLITE_OK
                || sqlite3_prepare_v2(db, sqlWithoutTapbackColumn, -1, &stmt, nil) == SQLITE_OK
            guard prepared, let stmt else { return nil }
            defer { sqlite3_finalize(stmt) }
            while sqlite3_step(stmt) == SQLITE_ROW {
                let rawDate = sqlite3_column_int64(stmt, 2)
                let msgDate = Self.date(fromAppleTimestamp: rawDate)
                if msgDate < effectiveCutoff { continue }
                let plainText: String = {
                    if let cText = sqlite3_column_text(stmt, 0) {
                        let s = String(cString: cText).trimmingCharacters(in: .whitespacesAndNewlines)
                        if !s.isEmpty { return s }
                    }
                    if let blob = sqlite3_column_blob(stmt, 1) {
                        let len = Int(sqlite3_column_bytes(stmt, 1))
                        if len > 0, let decoded = Self.extractText(fromAttributedBody: Data(bytes: blob, count: len)) {
                            return decoded
                        }
                    }
                    return ""
                }()
                guard !plainText.isEmpty else { continue }
                let sender = sqlite3_column_text(stmt, 3).map { String(cString: $0) } ?? ""
                if let code = AirlineWebLoginAutomator.extractVerificationCode(
                    fromSMS: plainText,
                    sender: sender,
                    issuerName: issuerName
                ) {
                    return AirlineSMSVerificationCodeMatch(code: code, sender: sender, receivedAt: msgDate)
                }
            }
            return nil
        }
        return match ?? nil
    }

    // MARK: - Private Helpers

    private struct MessageImageAttachments {
        var paths: [String] = []
        var hasUnmaterializedImage: Bool = false

        var isEmpty: Bool { paths.isEmpty && !hasUnmaterializedImage }
    }

    private struct RawMessageRow {
        let rowID: Int64
        let guid: String
        let sender: String
        let text: String
        let date: Date
        let attachmentPaths: [String]
        let hasPendingImageAttachment: Bool
    }

    private func buildSourceRecord(row: RawMessageRow) -> SourceRecord? {
        guard !row.text.isEmpty || !row.attachmentPaths.isEmpty || row.hasPendingImageAttachment else { return nil }
        let sourceID = DeterministicUUID.make(name: "source:\(streamKey):\(row.guid.isEmpty ? String(row.rowID) : row.guid)")
        let receivedISO = ISO8601Timestamp.string(from: row.date)

        var assetHashes: [String] = []
        var visionCodes: [VisionCodeRegion] = []
        var missingAttachment = row.hasPendingImageAttachment

        for path in row.attachmentPaths {
            if FileManager.default.fileExists(atPath: path) {
                do {
                    let (ref, data) = try ingestImageAttachmentWithData(atPath: path, sourceId: sourceID)
                    if !assetHashes.contains(ref.filename) {
                        assetHashes.append(ref.filename)
                        if let detected = try? VisionPosterAnalyzer.detectSquareQRCodes(in: data, assetHash: ref.sha256) {
                            visionCodes = VisionCodeRegion.merging(visionCodes, with: detected)
                        }
                    }
                } catch {
                    missingAttachment = true
                }
            } else {
                missingAttachment = true
            }
        }

        let block = SourceBlock(id: "B1", author: row.sender, quoted: false, text: row.text)
        let nowISO = ISO8601Timestamp.string()
        return SourceRecord(
            id: sourceID,
            kind: .messages,
            streamKey: streamKey,
            upstreamId: row.guid.isEmpty ? String(row.rowID) : row.guid,
            senderId: row.sender,
            receivedAt: receivedISO,
            sourceTimezone: TimeZone.current.identifier,
            discoverStatus: .pending,
            factStatus: .pending,
            attachmentRetryAttempts: missingAttachment ? 1 : 0,
            rawText: row.text,
            blocks: [block],
            visionCodes: visionCodes,
            assetHashes: assetHashes,
            createdAt: nowISO,
            updatedAt: nowISO
        )
    }

    private func ingestImageAttachmentWithData(atPath path: String, sourceId: String) throws -> (AttachmentRef, Data) {
        let url = URL(fileURLWithPath: path)
        let rawData = try Data(contentsOf: url)
        let ext = url.pathExtension.lowercased()
        // Preserve compact originals (including HEIC/JPEG) on disk; VLM downscaling/PNG conversion happens lazily in PosterImageMaterial.
        let finalExt = ext.isEmpty ? "png" : ext
        let ref = try attachmentStore.store(data: rawData, ext: finalExt, role: .poster, sourceId: sourceId)
        return (ref, rawData)
    }

    private func fetchInboundRows(sql: String, cursor: Int64, limit: Int, trackMin: Bool = false) throws -> ([RawMessageRow], Int64) {
        try withReadOnlyDB { db in
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
                throw sqliteError(db)
            }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_int64(stmt, 1, cursor)
            sqlite3_bind_int(stmt, 2, Int32(limit))

            var rows: [(rowID: Int64, guid: String, sender: String, text: String, date: Date)] = []
            var extremeID: Int64 = cursor
            var stepRC = sqlite3_step(stmt)
            while stepRC == SQLITE_ROW {
                let rowID = sqlite3_column_int64(stmt, 0)
                if rows.isEmpty {
                    extremeID = rowID
                } else {
                    extremeID = trackMin ? min(extremeID, rowID) : max(extremeID, rowID)
                }
                let guid = sqlite3_column_text(stmt, 1).map { String(cString: $0) } ?? ""
                let sender = sqlite3_column_text(stmt, 2).map { String(cString: $0) } ?? "未知发件人"
                var text = sqlite3_column_text(stmt, 3).map { String(cString: $0) } ?? ""
                text = text.replacingOccurrences(of: "\u{FFFC}", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
                if text.isEmpty, let blob = sqlite3_column_blob(stmt, 4) {
                    let size = Int(sqlite3_column_bytes(stmt, 4))
                    let data = Data(bytes: blob, count: size)
                    if let extracted = Self.extractText(fromAttributedBody: data) {
                        text = extracted
                    }
                }
                let dt = Self.date(fromAppleTimestamp: sqlite3_column_int64(stmt, 5))
                rows.append((rowID, guid, sender.isEmpty ? "未知发件人" : sender, text, dt))
                stepRC = sqlite3_step(stmt)
            }
            guard stepRC == SQLITE_DONE else { throw sqliteError(db) }
            guard !rows.isEmpty else { return ([], extremeID) }

            let attachmentsByRow = try fetchImageAttachmentsBatch(forRowIDs: rows.map(\.rowID), db: db)
            let result = rows.map { r in
                let att = attachmentsByRow[r.rowID]
                return RawMessageRow(
                    rowID: r.rowID,
                    guid: r.guid,
                    sender: r.sender,
                    text: r.text,
                    date: r.date,
                    attachmentPaths: att?.paths ?? [],
                    hasPendingImageAttachment: att?.hasUnmaterializedImage ?? false
                )
            }
            return (result, extremeID)
        }
    }

    private static let supportedImageExtensions: Set<String> = ["png", "jpg", "jpeg", "heic", "heif", "webp", "gif"]

    private static func expandedImagePath(rawFilename: String, mimeType: String) -> String? {
        let expanded = (rawFilename as NSString).expandingTildeInPath
        let ext = (expanded as NSString).pathExtension.lowercased()
        guard mimeType.lowercased().hasPrefix("image/") || supportedImageExtensions.contains(ext) else { return nil }
        return expanded
    }

    private func fetchImageAttachmentsBatch(forRowIDs rowIDs: [Int64], db: OpaquePointer) throws -> [Int64: MessageImageAttachments] {
        var result: [Int64: MessageImageAttachments] = [:]
        let chunkSize = 500
        var offset = 0
        while offset < rowIDs.count {
            let end = min(offset + chunkSize, rowIDs.count)
            let slice = Array(rowIDs[offset..<end])
            offset = end
            let placeholders = Array(repeating: "?", count: slice.count).joined(separator: ",")
            let sql = """
                SELECT maj.message_id, a.filename, COALESCE(a.mime_type, '')
                FROM attachment a
                INNER JOIN message_attachment_join maj ON maj.attachment_id = a.ROWID
                WHERE maj.message_id IN (\(placeholders));
            """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
                throw sqliteError(db)
            }
            defer { sqlite3_finalize(stmt) }
            for (idx, rid) in slice.enumerated() { sqlite3_bind_int64(stmt, Int32(idx + 1), rid) }
            var stepRC = sqlite3_step(stmt)
            while stepRC == SQLITE_ROW {
                let mid = sqlite3_column_int64(stmt, 0)
                let raw = sqlite3_column_text(stmt, 1).map {
                    String(cString: $0).trimmingCharacters(in: .whitespacesAndNewlines)
                }
                let mime = (sqlite3_column_text(stmt, 2).map { String(cString: $0) } ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .lowercased()
                if let raw, !raw.isEmpty {
                    if let expanded = Self.expandedImagePath(rawFilename: raw, mimeType: mime) {
                        result[mid, default: MessageImageAttachments()].paths.append(expanded)
                    }
                } else if mime.hasPrefix("image/") {
                    result[mid, default: MessageImageAttachments()].hasUnmaterializedImage = true
                }
                stepRC = sqlite3_step(stmt)
            }
            guard stepRC == SQLITE_DONE else { throw sqliteError(db) }
        }
        return result
    }

    private func fetchAttachmentPaths(forMessageGUID guid: String, in db: OpaquePointer) throws -> MessageImageAttachments {
        // Indexed lookup on message(guid) first (avoids OR disjunct that disables guid index).
        let guidSQL = """
            SELECT a.filename, COALESCE(a.mime_type, '')
            FROM message m
            INNER JOIN message_attachment_join maj ON maj.message_id = m.ROWID
            INNER JOIN attachment a ON a.ROWID = maj.attachment_id
            WHERE m.guid = ?;
        """
        let byGuid = try queryAttachmentPaths(db: db, sql: guidSQL) { stmt in
            guid.withCString { cStr in
                _ = sqlite3_bind_text(stmt, 1, cStr, -1, Self.sqliteTransient)
            }
        }
        if !byGuid.isEmpty { return byGuid }

        // Fallback to indexed ROWID PK when guid was empty and ROWID was stored as upstreamId.
        guard let rowID = Int64(guid) else { return MessageImageAttachments() }
        let rowIDSQL = """
            SELECT a.filename, COALESCE(a.mime_type, '')
            FROM message m
            INNER JOIN message_attachment_join maj ON maj.message_id = m.ROWID
            INNER JOIN attachment a ON a.ROWID = maj.attachment_id
            WHERE m.ROWID = ? AND COALESCE(m.guid, '') = '';
        """
        return try queryAttachmentPaths(db: db, sql: rowIDSQL) { stmt in
            sqlite3_bind_int64(stmt, 1, rowID)
        }
    }

    private func queryAttachmentPaths(
        db: OpaquePointer,
        sql: String,
        bind: (OpaquePointer) -> Void
    ) throws -> MessageImageAttachments {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { throw sqliteError(db) }
        defer { sqlite3_finalize(stmt) }
        bind(stmt)
        var attachments = MessageImageAttachments()
        var stepRC = sqlite3_step(stmt)
        while stepRC == SQLITE_ROW {
            let raw = sqlite3_column_text(stmt, 0).map {
                String(cString: $0).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            let mime = (sqlite3_column_text(stmt, 1).map { String(cString: $0) } ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            if let raw, !raw.isEmpty {
                if let expanded = Self.expandedImagePath(rawFilename: raw, mimeType: mime) {
                    attachments.paths.append(expanded)
                }
            } else if mime.hasPrefix("image/") {
                attachments.hasUnmaterializedImage = true
            }
            stepRC = sqlite3_step(stmt)
        }
        guard stepRC == SQLITE_DONE else { throw sqliteError(db) }
        return attachments
    }

    private func withReadOnlyDB<T>(_ body: (OpaquePointer) throws -> T) throws -> T {
        var db: OpaquePointer?
        let rc = sqlite3_open_v2(chatDBURL.path, &db, SQLITE_OPEN_READONLY, nil)
        guard rc == SQLITE_OK, let db else {
            let msg = db.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "Unable to open chat.db"
            if let db { sqlite3_close(db) }
            throw NSError(domain: "DealRadar.Messages", code: Int(rc), userInfo: [NSLocalizedDescriptionKey: msg])
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 2_000)
        return try body(db)
    }

    private static func findSubsequence(_ needle: [UInt8], in haystack: [UInt8]) -> Range<Int>? {
        guard !needle.isEmpty, haystack.count >= needle.count else { return nil }
        for i in 0...(haystack.count - needle.count) {
            if haystack[i..<(i + needle.count)].elementsEqual(needle) {
                return i..<(i + needle.count)
            }
        }
        return nil
    }

    private func sqliteError(_ db: OpaquePointer) -> Error {
        NSError(domain: "DealRadar.Messages", code: 2, userInfo: [
            NSLocalizedDescriptionKey: String(cString: sqlite3_errmsg(db))
        ])
    }
}
