import CoreGraphics
import DealRadarAI
import DealRadarCore
import Foundation
import ImageIO
import SQLite3
import UniformTypeIdentifiers
#if canImport(AppKit)
import AppKit
#endif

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

    public let streamKey: String = "messages:default"
    public let chatDBURL: URL
    private let sourceRepo: SourceRepository
    private let attachmentStore: AttachmentStore
    private let monitorQueue = DispatchQueue(label: "dev.moooyo.rewardsfilter.messages.monitor")
    private var directoryFD: Int32 = -1
    private var fileSource: DispatchSourceFileSystemObject?
    private var pollTimer: DispatchSourceTimer?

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
            src.setEventHandler { onChange() }
            src.setCancelHandler { [fd] in Darwin.close(fd) }
            src.resume()
            fileSource = src
        }
        let timer = DispatchSource.makeTimerSource(queue: monitorQueue)
        timer.schedule(deadline: .now() + 8, repeating: 8)
        timer.setEventHandler { onChange() }
        timer.resume()
        pollTimer = timer
    }

    public func stopMonitoring() {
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
            return sqlite3_step(stmt) == SQLITE_ROW ? sqlite3_column_int64(stmt, 0) : 0
        }
    }

    /// Atomically initializes both cursors on a brand-new library so live watches `> latestRowID`
    /// while backfill walks backward from `latestRowID + 1` down to `0`.
    public func initializeCursorsIfNeeded() throws {
        let liveKey = LocalKVKey.streamLiveCursor(streamKey)
        let backfillKey = LocalKVKey.streamBackfillCursor(streamKey)
        if try sourceRepo.readCursor(key: liveKey) != nil,
           try sourceRepo.readCursor(key: backfillKey) != nil {
            return
        }
        let maxID = try latestRowID()
        _ = try sourceRepo.initializeStreamCursorsIfNeeded(
            liveKey: liveKey,
            backfillKey: backfillKey,
            latestRowID: maxID
        )
    }

    public func pollLive(limit: Int = 100, selectionGeneration: Int64 = 0) async throws -> SourcePageResult {
        try initializeCursorsIfNeeded()
        let liveKey = LocalKVKey.streamLiveCursor(streamKey)
        let afterRowID = (try sourceRepo.readCursor(key: liveKey)) ?? 0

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

        var captured: [SourceRecord] = []
        for row in rows {
            if let source = try buildAndCaptureSource(row: row, cursorKey: liveKey, cursorValue: row.rowID) {
                captured.append(source)
            }
        }
        if maxRowID > afterRowID {
            try sourceRepo.writeCursor(key: liveKey, value: maxRowID)
        }
        return SourcePageResult(capturedSources: captured, rawRowCount: rows.count, reachedEnd: rows.count < limit)
    }

    public func stepBackfill(pageSize: Int = 100, selectionGeneration: Int64 = 0) async throws -> SourcePageResult {
        try initializeCursorsIfNeeded()
        let backfillKey = LocalKVKey.streamBackfillCursor(streamKey)
        guard let floorRowID = try sourceRepo.readCursor(key: backfillKey) else {
            throw NSError(
                domain: "DealRadar.Messages",
                code: 3,
                userInfo: [NSLocalizedDescriptionKey: "Backfill cursor missing after initialization"]
            )
        }
        guard floorRowID > 1 else {
            return SourcePageResult(capturedSources: [], rawRowCount: 0, reachedEnd: true)
        }

        let (rows, minRowID) = try fetchInboundRows(
            sql: """
                SELECT m.ROWID, COALESCE(m.guid, ''), COALESCE(h.id, ''), COALESCE(m.text, ''), m.attributedBody, m.date
                FROM message m
                LEFT JOIN handle h ON h.ROWID = m.handle_id
                WHERE m.is_from_me = 0 AND m.ROWID < ?
                ORDER BY m.ROWID DESC
                LIMIT ?;
            """,
            cursor: floorRowID,
            limit: pageSize,
            trackMin: true
        )

        var captured: [SourceRecord] = []
        for row in rows {
            if let source = try buildAndCaptureSource(row: row, cursorKey: nil, cursorValue: nil) {
                captured.append(source)
            }
        }

        let reachedEnd = rows.count < pageSize || minRowID <= 1
        let nextFloor: Int64 = reachedEnd ? 0 : minRowID
        try sourceRepo.writeCursor(key: backfillKey, value: nextFloor)
        return SourcePageResult(capturedSources: captured, rawRowCount: rows.count, reachedEnd: reachedEnd)
    }

    /// Re-checks sources with `attachment_retry_attempts` in `1...2` to pick up delayed `.icloud` downloads,
    /// running the same image ingestion and Vision QR detection as initial capture.
    @discardableResult
    public func retryPendingAttachments() throws -> Int {
        let pending = try sourceRepo.listAttachmentRetrySources()
        guard !pending.isEmpty else { return 0 }

        var materializedCount = 0
        for src in pending {
            guard let guid = src.upstreamId, !guid.isEmpty else {
                _ = try sourceRepo.updateAttachmentRetry(sourceId: src.id, stillMissing: false)
                continue
            }
            let paths = try fetchAttachmentPaths(forMessageGUID: guid)
            let existingHashes = Set(src.assetHashes)
            var newHashes: [String] = []
            var newVisionCodes: [VisionCodeRegion] = []
            var anyMissing = false
            for path in paths {
                if FileManager.default.fileExists(atPath: path) {
                    do {
                        let (ref, data) = try ingestImageAttachmentWithData(atPath: path, sourceId: src.id)
                        if !existingHashes.contains(ref.filename) && !newHashes.contains(ref.filename) {
                            newHashes.append(ref.filename)
                            appendDetectedQRCodes(
                                in: data,
                                assetHash: ref.sha256,
                                into: &newVisionCodes,
                                existingCodeCount: src.visionCodes.count
                            )
                        }
                    } catch {
                        anyMissing = true
                    }
                } else {
                    anyMissing = true
                }
            }
            let updated = try sourceRepo.updateAttachmentRetry(
                sourceId: src.id,
                materializedHashes: newHashes,
                visionCodes: newVisionCodes,
                stillMissing: anyMissing
            )
            if updated.revision > src.revision { materializedCount += 1 }
        }
        return materializedCount
    }

    // MARK: - AttributedBody Parsing (NSKeyedUnarchiver + Apple Legacy typedstream)

    public static func extractText(fromAttributedBody data: Data) -> String? {
        if let decoded = try? NSKeyedUnarchiver.unarchivedObject(ofClass: NSAttributedString.self, from: data) {
            let trimmed = decoded.string.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }

        let bytes = [UInt8](data)
        let marker: [UInt8] = Array("NSString".utf8)
        guard let markerRange = findSubsequence(marker, in: bytes) else { return nil }

        var cursor = markerRange.upperBound
        while cursor < bytes.count && bytes[cursor] != 0x2B { cursor += 1 }
        guard cursor + 1 < bytes.count else { return nil }
        cursor += 1

        let lenByte = bytes[cursor]
        cursor += 1
        let byteLength: Int
        if lenByte < 0x80 {
            byteLength = Int(lenByte)
        } else if lenByte == 0x81, cursor + 2 <= bytes.count {
            byteLength = Int(bytes[cursor]) | (Int(bytes[cursor + 1]) << 8)
            cursor += 2
        } else if lenByte == 0x82, cursor + 4 <= bytes.count {
            byteLength = Int(bytes[cursor])
                | (Int(bytes[cursor + 1]) << 8)
                | (Int(bytes[cursor + 2]) << 16)
                | (Int(bytes[cursor + 3]) << 24)
            cursor += 4
        } else {
            return nil
        }

        guard byteLength > 0, cursor + byteLength <= bytes.count else { return nil }
        let slice = Data(bytes[cursor..<(cursor + byteLength)])
        let extracted = String(data: slice, encoding: .utf8)?
            .replacingOccurrences(of: "\u{FFFC}", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return (extracted?.isEmpty == false) ? extracted : nil
    }

    public static func date(fromAppleTimestamp raw: Int64) -> Date {
        let seconds: TimeInterval = raw > 1_000_000_000_000 ? Double(raw) / 1_000_000_000.0 : Double(raw)
        return Date(timeIntervalSinceReferenceDate: seconds)
    }

    // MARK: - Private Helpers

    private struct RawMessageRow {
        let rowID: Int64
        let guid: String
        let sender: String
        let text: String
        let date: Date
        let attachmentPaths: [String]
    }

    private func buildAndCaptureSource(row: RawMessageRow, cursorKey: String?, cursorValue: Int64?) throws -> SourceRecord? {
        guard !row.text.isEmpty || !row.attachmentPaths.isEmpty else { return nil }
        let sourceID = DeterministicUUID.make(name: "source:\(streamKey):\(row.guid.isEmpty ? String(row.rowID) : row.guid)")
        let receivedISO = ISO8601Timestamp.string(from: row.date)

        var assetHashes: [String] = []
        var visionCodes: [VisionCodeRegion] = []
        var missingAttachment = false

        for path in row.attachmentPaths {
            if FileManager.default.fileExists(atPath: path) {
                do {
                    let (ref, data) = try ingestImageAttachmentWithData(atPath: path, sourceId: sourceID)
                    if !assetHashes.contains(ref.filename) {
                        assetHashes.append(ref.filename)
                        appendDetectedQRCodes(
                            in: data,
                            assetHash: ref.sha256,
                            into: &visionCodes,
                            existingCodeCount: 0
                        )
                    }
                } catch {
                    missingAttachment = true
                }
            } else {
                missingAttachment = true
            }
        }

        let block = SourceBlock(id: "B1", author: row.sender, quoted: false, text: row.text)
        let source = SourceRecord(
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
            createdAt: ISO8601Timestamp.string(),
            updatedAt: ISO8601Timestamp.string()
        )
        return try sourceRepo.captureSource(source, cursorKey: cursorKey, cursorValue: cursorValue)
    }

    private func appendDetectedQRCodes(
        in data: Data,
        assetHash: String,
        into visionCodes: inout [VisionCodeRegion],
        existingCodeCount: Int
    ) {
        guard let codes = try? VisionPosterAnalyzer.detectSquareQRCodes(in: data, assetHash: assetHash) else {
            return
        }
        let baseIndex = existingCodeCount + visionCodes.count
        for (i, code) in codes.enumerated() {
            visionCodes.append(
                VisionCodeRegion(
                    id: "QR\(baseIndex + i + 1)",
                    kind: code.kind,
                    payload: code.payload,
                    bbox: code.bbox,
                    assetHash: assetHash
                )
            )
        }
    }

    private func ingestImageAttachment(atPath path: String, sourceId: String) throws -> AttachmentRef {
        try ingestImageAttachmentWithData(atPath: path, sourceId: sourceId).0
    }

    private func ingestImageAttachmentWithData(atPath path: String, sourceId: String) throws -> (AttachmentRef, Data) {
        let url = URL(fileURLWithPath: path)
        let rawData = try Data(contentsOf: url)
        let ext = url.pathExtension.lowercased()
        if ext == "heic" || ext == "heif" {
            if let png = convertImageToPNG(rawData) {
                let ref = try attachmentStore.store(data: png, ext: "png", role: .poster, sourceId: sourceId)
                return (ref, png)
            }
        }
        let finalExt = ext.isEmpty ? "png" : ext
        let ref = try attachmentStore.store(data: rawData, ext: finalExt, role: .poster, sourceId: sourceId)
        return (ref, rawData)
    }

    private func convertImageToPNG(_ data: Data) -> Data? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
            return nil
        }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out as CFMutableData, UTType.png.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(dest, cgImage, nil)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return out as Data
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

            let attachmentsByRow = fetchImageAttachmentsBatch(forRowIDs: rows.map(\.rowID), db: db)
            let result = rows.map { r in
                RawMessageRow(
                    rowID: r.rowID,
                    guid: r.guid,
                    sender: r.sender,
                    text: r.text,
                    date: r.date,
                    attachmentPaths: attachmentsByRow[r.rowID] ?? []
                )
            }
            return (result, extremeID)
        }
    }

    private func fetchImageAttachmentsBatch(forRowIDs rowIDs: [Int64], db: OpaquePointer) -> [Int64: [String]] {
        var result: [Int64: [String]] = [:]
        let imageExts: Set<String> = ["png", "jpg", "jpeg", "heic", "heif", "webp", "gif"]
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
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { continue }
            defer { sqlite3_finalize(stmt) }
            for (idx, rid) in slice.enumerated() { sqlite3_bind_int64(stmt, Int32(idx + 1), rid) }
            while sqlite3_step(stmt) == SQLITE_ROW {
                let mid = sqlite3_column_int64(stmt, 0)
                guard let raw = sqlite3_column_text(stmt, 1).map({ String(cString: $0) }) else { continue }
                let mime = sqlite3_column_text(stmt, 2).map { String(cString: $0) } ?? ""
                let expanded = (raw as NSString).expandingTildeInPath
                let ext = (expanded as NSString).pathExtension.lowercased()
                if mime.hasPrefix("image/") || imageExts.contains(ext) {
                    result[mid, default: []].append(expanded)
                }
            }
        }
        return result
    }

    private func fetchAttachmentPaths(forMessageGUID guid: String) throws -> [String] {
        try withReadOnlyDB { db in
            let sql = """
                SELECT a.filename, COALESCE(a.mime_type, '')
                FROM message m
                INNER JOIN message_attachment_join maj ON maj.message_id = m.ROWID
                INNER JOIN attachment a ON a.ROWID = maj.attachment_id
                WHERE m.guid = ? OR (COALESCE(m.guid, '') = '' AND CAST(m.ROWID AS TEXT) = ?);
            """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { throw sqliteError(db) }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_text(stmt, 1, (guid as NSString).utf8String, -1, nil)
            sqlite3_bind_text(stmt, 2, (guid as NSString).utf8String, -1, nil)
            let imageExts: Set<String> = ["png", "jpg", "jpeg", "heic", "heif", "webp", "gif"]
            var paths: [String] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                guard let raw = sqlite3_column_text(stmt, 0).map({ String(cString: $0) }) else { continue }
                let mime = sqlite3_column_text(stmt, 1).map { String(cString: $0) } ?? ""
                let expanded = (raw as NSString).expandingTildeInPath
                let ext = (expanded as NSString).pathExtension.lowercased()
                if mime.hasPrefix("image/") || imageExts.contains(ext) {
                    paths.append(expanded)
                }
            }
            return paths
        }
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
