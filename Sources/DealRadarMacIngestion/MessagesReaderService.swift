import AppKit
import DealRadarCore
import Foundation
import SQLite3

public struct IncomingMessage: Identifiable, Sendable {
    public let rowID: Int64
    public let guid: String
    public let sender: String
    public let text: String
    public let date: Date
    public let attachmentPaths: [String]

    public var id: Int64 { rowID }

    public var sourceMessageID: String {
        "messages:\(guid.isEmpty ? String(rowID) : guid)"
    }
}

public enum MessagesPermissionStatus: Equatable, Sendable {
    case authorized
    case denied
    case unavailable(String)
}

public struct MessagePage: Sendable {
    public let messages: [IncomingMessage]
    /// Highest raw SQLite `ROWID` scanned in this page, INCLUDING rows filtered out for empty text/attachments.
    /// Advancing the live-monitoring watermark to `maxScannedRowID` prevents cursor livelocks on bursts of
    /// audio/sticker/system messages.
    public let maxScannedRowID: Int64
    /// Total raw SQLite rows returned by the `LIMIT` query prior to empty-content filtering.
    public let rawRowCount: Int

    public init(messages: [IncomingMessage], maxScannedRowID: Int64, rawRowCount: Int) {
        self.messages = messages
        self.maxScannedRowID = maxScannedRowID
        self.rawRowCount = rawRowCount
    }
}

public final class MessagesReaderService: @unchecked Sendable {
    public static let defaultChatDBURL: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Messages/chat.db")

    private let chatDBURL: URL
    private let monitorQueue = DispatchQueue(label: "com.dealradar.messages.monitor")
    private var directoryFD: Int32 = -1
    private var fileSource: DispatchSourceFileSystemObject?
    private var pollTimer: DispatchSourceTimer?

    public init(chatDBURL: URL = MessagesReaderService.defaultChatDBURL) {
        self.chatDBURL = chatDBURL
    }

    deinit {
        stopMonitoring()
    }

    public func checkPermission() -> MessagesPermissionStatus {
        let fd = Darwin.open(chatDBURL.path, O_RDONLY)
        if fd < 0 {
            let err = errno
            if err == ENOENT {
                return .unavailable("未找到本机「信息」数据库（~/Library/Messages/chat.db）")
            }
            if err == EACCES || err == EPERM {
                return .denied
            }
            return .unavailable("暂时无法打开「信息」数据库（errno \(err)）")
        }
        Darwin.close(fd)

        var db: OpaquePointer?
        let rc = sqlite3_open_v2(chatDBURL.path, &db, SQLITE_OPEN_READONLY, nil)
        defer {
            if let db { sqlite3_close(db) }
        }
        guard rc == SQLITE_OK, let db else {
            return .unavailable("「信息」数据库暂时忙碌，请稍后重试")
        }
        sqlite3_busy_timeout(db, 2_000)
        var stmt: OpaquePointer?
        let queryRC = sqlite3_prepare_v2(db, "SELECT MAX(ROWID) FROM message;", -1, &stmt, nil)
        defer {
            if let stmt { sqlite3_finalize(stmt) }
        }
        guard queryRC == SQLITE_OK else {
            return .unavailable("「信息」数据库暂时不可读（SQLite \(queryRC)）")
        }
        let stepRC = sqlite3_step(stmt)
        if stepRC == SQLITE_ROW || stepRC == SQLITE_DONE {
            return .authorized
        }
        if stepRC == SQLITE_BUSY || stepRC == SQLITE_LOCKED {
            // POSIX open succeeded (FDA is granted); Messages daemon is transiently checkpointing WAL.
            return .authorized
        }
        return .denied
    }

    public static func openFullDiskAccessSettings() {
        let candidates = [
            "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_AllFiles",
            "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles"
        ]
        for raw in candidates {
            if let url = URL(string: raw), NSWorkspace.shared.open(url) {
                return
            }
        }
    }

    public func latestRowID() throws -> Int64 {
        try withReadOnlyDB { db in
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, "SELECT COALESCE(MAX(ROWID), 0) FROM message;", -1, &stmt, nil) == SQLITE_OK else {
                throw sqliteError(db)
            }
            defer { sqlite3_finalize(stmt) }
            guard sqlite3_step(stmt) == SQLITE_ROW else { return 0 }
            return sqlite3_column_int64(stmt, 0)
        }
    }

    public func countMessages(from startDate: Date, to endDate: Date) throws -> Int {
        let isAllTime = startDate <= Date(timeIntervalSince1970: 0)
        return try withReadOnlyDB { db in
            // Reads ALL incoming messages in chat.db without excluding unknown senders or junk/spam buckets.
            let sql: String
            if isAllTime {
                sql = """
                SELECT COUNT(*) FROM message
                WHERE is_from_me = 0
                  AND COALESCE(associated_message_type, 0) = 0;
                """
            } else {
                sql = """
                SELECT COUNT(*) FROM message
                WHERE is_from_me = 0
                  AND COALESCE(associated_message_type, 0) = 0
                  AND date >= ?1 AND date <= ?2;
                """
            }
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
                throw sqliteError(db)
            }
            defer { sqlite3_finalize(stmt) }
            if !isAllTime {
                sqlite3_bind_int64(stmt, 1, Self.appleNanoseconds(from: startDate))
                sqlite3_bind_int64(stmt, 2, Self.appleNanoseconds(from: endDate))
            }
            guard sqlite3_step(stmt) == SQLITE_ROW else { return 0 }
            return Int(sqlite3_column_int64(stmt, 0))
        }
    }

    public func fetchMessagePage(afterRowID: Int64, limit: Int = 200) throws -> MessagePage {
        try withReadOnlyDB { db in
            // Intentionally queries the full `message` table (including unknown senders and filtered/spam messages).
            let sql = """
            SELECT
                m.ROWID,
                COALESCE(m.guid, ''),
                COALESCE(h.id, ''),
                m.text,
                m.attributedBody,
                m.date
            FROM message m
            LEFT JOIN handle h ON m.handle_id = h.ROWID
            WHERE m.ROWID > ?1
              AND m.is_from_me = 0
              AND COALESCE(m.associated_message_type, 0) = 0
            ORDER BY m.ROWID ASC
            LIMIT ?2;
            """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
                throw sqliteError(db)
            }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_int64(stmt, 1, afterRowID)
            sqlite3_bind_int(stmt, 2, Int32(limit))
            return try readMessagePage(stmt: stmt, db: db, fallbackRowID: afterRowID)
        }
    }

    public func fetchMessagePageAsync(afterRowID: Int64, limit: Int = 200) async throws -> MessagePage {
        try await Task.detached(priority: .userInitiated) {
            try self.fetchMessagePage(afterRowID: afterRowID, limit: limit)
        }.value
    }

    public func fetchMessages(afterRowID: Int64, limit: Int = 200) throws -> [IncomingMessage] {
        try fetchMessagePage(afterRowID: afterRowID, limit: limit).messages
    }

    public func fetchMessagesAsync(afterRowID: Int64, limit: Int = 200) async throws -> [IncomingMessage] {
        try await Task.detached(priority: .userInitiated) {
            try self.fetchMessages(afterRowID: afterRowID, limit: limit)
        }.value
    }

    public func fetchMessagesAsync(from startDate: Date, to endDate: Date, limit: Int = 500_000) async throws -> [IncomingMessage] {
        try await Task.detached(priority: .userInitiated) {
            try self.fetchMessages(from: startDate, to: endDate, limit: limit)
        }.value
    }

    public func fetchMessages(from startDate: Date, to endDate: Date, limit: Int = 500_000) throws -> [IncomingMessage] {
        let isAllTime = startDate <= Date(timeIntervalSince1970: 0)
        return try withReadOnlyDB { db in
            let sql: String
            if isAllTime {
                sql = """
                SELECT
                    m.ROWID,
                    COALESCE(m.guid, ''),
                    COALESCE(h.id, ''),
                    m.text,
                    m.attributedBody,
                    m.date
                FROM message m
                LEFT JOIN handle h ON m.handle_id = h.ROWID
                WHERE m.is_from_me = 0
                  AND COALESCE(m.associated_message_type, 0) = 0
                ORDER BY m.ROWID DESC
                LIMIT ?1;
                """
            } else {
                sql = """
                SELECT
                    m.ROWID,
                    COALESCE(m.guid, ''),
                    COALESCE(h.id, ''),
                    m.text,
                    m.attributedBody,
                    m.date
                FROM message m
                LEFT JOIN handle h ON m.handle_id = h.ROWID
                WHERE m.is_from_me = 0
                  AND COALESCE(m.associated_message_type, 0) = 0
                  AND m.date >= ?1 AND m.date <= ?2
                ORDER BY m.ROWID DESC
                LIMIT ?3;
                """
            }
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
                throw sqliteError(db)
            }
            defer { sqlite3_finalize(stmt) }
            if isAllTime {
                sqlite3_bind_int(stmt, 1, Int32(limit))
            } else {
                sqlite3_bind_int64(stmt, 1, Self.appleNanoseconds(from: startDate))
                sqlite3_bind_int64(stmt, 2, Self.appleNanoseconds(from: endDate))
                sqlite3_bind_int(stmt, 3, Int32(limit))
            }
            return try readMessagePage(stmt: stmt, db: db, fallbackRowID: 0).messages.reversed()
        }
    }

    public func startMonitoring(onChange: @escaping @Sendable () -> Void) {
        stopMonitoring()

        let folderURL = chatDBURL.deletingLastPathComponent()
        let fd = open(folderURL.path, O_EVTONLY)
        if fd >= 0 {
            directoryFD = fd
            let source = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: fd,
                eventMask: [.write, .extend, .attrib, .rename],
                queue: monitorQueue
            )
            source.setEventHandler {
                onChange()
            }
            source.setCancelHandler { [fd] in
                close(fd)
            }
            source.resume()
            fileSource = source
        }

        // Low-frequency fallback timer for WAL writes that don't emit directory events.
        let timer = DispatchSource.makeTimerSource(queue: monitorQueue)
        timer.schedule(deadline: .now() + 8, repeating: 8)
        timer.setEventHandler {
            onChange()
        }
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

    // MARK: - AttributedBody Parsing

    /// Extracts readable UTF-8 text from macOS Messages `attributedBody` binary blob (NSUnarchiver / typedstream).
    public static func extractText(fromAttributedBody data: Data) -> String? {
        if let decoded = try? NSKeyedUnarchiver.unarchivedObject(ofClass: NSAttributedString.self, from: data) {
            let trimmed = decoded.string.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }

        // Parse Apple legacy typedstream format used in chat.db `attributedBody`.
        let bytes = [UInt8](data)
        let nsStringMarker: [UInt8] = Array("NSString".utf8)
        guard let markerRange = findSubsequence(nsStringMarker, in: bytes) else {
            return nil
        }

        var cursor = markerRange.upperBound
        // Advance past class header bytes until `+` (0x2B) length prefix.
        while cursor < bytes.count && bytes[cursor] != 0x2B {
            cursor += 1
        }
        guard cursor + 1 < bytes.count else { return nil }
        cursor += 1 // skip '+'

        let lengthByte = bytes[cursor]
        cursor += 1

        let byteLength: Int
        if lengthByte < 0x80 {
            byteLength = Int(lengthByte)
        } else if lengthByte == 0x81, cursor + 2 <= bytes.count {
            byteLength = Int(bytes[cursor]) | (Int(bytes[cursor + 1]) << 8)
            cursor += 2
        } else if lengthByte == 0x82, cursor + 4 <= bytes.count {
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

    private static func findSubsequence(_ needle: [UInt8], in haystack: [UInt8]) -> Range<Int>? {
        guard !needle.isEmpty, haystack.count >= needle.count else { return nil }
        for i in 0...(haystack.count - needle.count) {
            if haystack[i..<(i + needle.count)].elementsEqual(needle) {
                return i..<(i + needle.count)
            }
        }
        return nil
    }

    // MARK: - Private SQLite Helpers

    private func withReadOnlyDB<T>(_ body: (OpaquePointer) throws -> T) throws -> T {
        var db: OpaquePointer?
        let rc = sqlite3_open_v2(chatDBURL.path, &db, SQLITE_OPEN_READONLY, nil)
        guard rc == SQLITE_OK, let db else {
            let msg = db.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "Unable to open Messages database"
            if let db { sqlite3_close(db) }
            throw NSError(domain: "DealRadar.Messages", code: Int(rc), userInfo: [NSLocalizedDescriptionKey: msg])
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 2000)
        return try body(db)
    }

    private func readMessagePage(stmt: OpaquePointer?, db: OpaquePointer, fallbackRowID: Int64) throws -> MessagePage {
        struct RawRow {
            let rowID: Int64
            let guid: String
            let sender: String
            let text: String
            let date: Date
        }

        var rawRows: [RawRow] = []
        var maxScannedRowID = fallbackRowID
        var stepRC = sqlite3_step(stmt)
        while stepRC == SQLITE_ROW {
            let rowID = sqlite3_column_int64(stmt, 0)
            maxScannedRowID = max(maxScannedRowID, rowID)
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

            let rawDate = sqlite3_column_int64(stmt, 5)
            let date = Self.date(fromAppleTimestamp: rawDate)

            rawRows.append(RawRow(
                rowID: rowID,
                guid: guid,
                sender: sender.isEmpty ? "未知发件人" : sender,
                text: text,
                date: date
            ))
            stepRC = sqlite3_step(stmt)
        }

        // Explicitly reject non-SQLITE_DONE termination so transient locks / IO errors never silently truncate pages.
        guard stepRC == SQLITE_DONE else {
            throw sqliteError(db)
        }

        guard !rawRows.isEmpty else {
            return MessagePage(messages: [], maxScannedRowID: maxScannedRowID, rawRowCount: 0)
        }

        // Batch-load image attachments in chunks of 500 rowIDs to eliminate N+1 SQLite queries.
        let attachmentsByRowID = fetchImageAttachmentsBatch(forMessageRowIDs: rawRows.map(\.rowID), db: db)

        var messages: [IncomingMessage] = []
        messages.reserveCapacity(rawRows.count)
        for row in rawRows {
            let attachments = attachmentsByRowID[row.rowID] ?? []
            if row.text.isEmpty && attachments.isEmpty {
                continue
            }
            messages.append(IncomingMessage(
                rowID: row.rowID,
                guid: row.guid,
                sender: row.sender,
                text: row.text,
                date: row.date,
                attachmentPaths: attachments
            ))
        }
        return MessagePage(messages: messages, maxScannedRowID: maxScannedRowID, rawRowCount: rawRows.count)
    }

    private func fetchImageAttachmentsBatch(forMessageRowIDs rowIDs: [Int64], db: OpaquePointer) -> [Int64: [String]] {
        guard !rowIDs.isEmpty else { return [:] }
        var result: [Int64: [String]] = [:]
        let chunkSize = 500
        let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "heic", "webp", "gif"]

        var offset = 0
        while offset < rowIDs.count {
            let end = min(offset + chunkSize, rowIDs.count)
            let slice = rowIDs[offset..<end]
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

            for (idx, rowID) in slice.enumerated() {
                sqlite3_bind_int64(stmt, Int32(idx + 1), rowID)
            }

            while sqlite3_step(stmt) == SQLITE_ROW {
                let messageID = sqlite3_column_int64(stmt, 0)
                guard let rawPath = sqlite3_column_text(stmt, 1).map({ String(cString: $0) }) else { continue }
                let mime = sqlite3_column_text(stmt, 2).map { String(cString: $0) } ?? ""
                let expanded = (rawPath as NSString).expandingTildeInPath
                let ext = (expanded as NSString).pathExtension.lowercased()
                let isImage = mime.hasPrefix("image/") || imageExtensions.contains(ext)
                if isImage && FileManager.default.fileExists(atPath: expanded) {
                    result[messageID, default: []].append(expanded)
                }
            }
        }
        return result
    }

    public static func appleNanoseconds(from date: Date) -> Int64 {
        let appleReference = Date(timeIntervalSinceReferenceDate: 0)
        return Int64(date.timeIntervalSince(appleReference) * 1_000_000_000)
    }

    public static func date(fromAppleTimestamp raw: Int64) -> Date {
        // Modern macOS stores nanoseconds since 2001-01-01; older builds stored seconds.
        let seconds: TimeInterval = raw > 1_000_000_000_000 ? Double(raw) / 1_000_000_000.0 : Double(raw)
        return Date(timeIntervalSinceReferenceDate: seconds)
    }

    private func sqliteError(_ db: OpaquePointer) -> Error {
        NSError(domain: "DealRadar.Messages", code: 2, userInfo: [
            NSLocalizedDescriptionKey: String(cString: sqlite3_errmsg(db))
        ])
    }
}
