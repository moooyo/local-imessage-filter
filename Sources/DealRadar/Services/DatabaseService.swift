import Foundation
import SQLite3

public final class DatabaseService: @unchecked Sendable {
    private let dbURL: URL
    private let queue = DispatchQueue(label: "com.dealradar.database")
    private var db: OpaquePointer?

    private let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    private let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    public init(databaseURL: URL? = nil) throws {
        if let databaseURL {
            self.dbURL = databaseURL
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            let folder = appSupport.appendingPathComponent("DealRadar", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            self.dbURL = folder.appendingPathComponent("dealradar.sqlite")
        }

        try openDatabase()
        try migrate()
    }

    deinit {
        if let db {
            sqlite3_close(db)
        }
    }

    public var fileSizeBytes: Int64 {
        (try? FileManager.default.attributesOfItem(atPath: dbURL.path)[.size] as? Int64) ?? 0
    }

    public var attachmentsDirectoryURL: URL {
        let folder = dbURL.deletingLastPathComponent().appendingPathComponent("Attachments", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private func openDatabase() throws {
        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(dbURL.path, &handle, flags, nil) == SQLITE_OK, let handle else {
            let message = handle.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "Unknown SQLite error"
            throw NSError(domain: "DealRadar.Database", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
        }
        self.db = handle
        try execute("PRAGMA journal_mode = WAL;")
        try execute("PRAGMA synchronous = NORMAL;")
        try execute("PRAGMA busy_timeout = 3000;")
    }

    private static let currentSchemaVersion = 2

    private func migrate() throws {
        try execute("""
        CREATE TABLE IF NOT EXISTS deals (
            id TEXT PRIMARY KEY,
            discovered_at REAL NOT NULL,
            status TEXT NOT NULL,
            source_message_id TEXT,
            content_hash TEXT,
            payload BLOB NOT NULL
        );
        """)
        try execute("""
        CREATE TABLE IF NOT EXISTS scan_logs (
            id TEXT PRIMARY KEY,
            timestamp REAL NOT NULL,
            outcome TEXT NOT NULL,
            source_message_id TEXT,
            content_hash TEXT,
            payload BLOB NOT NULL
        );
        """)
        try execute("""
        CREATE TABLE IF NOT EXISTS kv_store (
            key TEXT PRIMARY KEY,
            value BLOB NOT NULL
        );
        """)
        try execute("CREATE INDEX IF NOT EXISTS idx_deals_discovered ON deals(discovered_at DESC);")
        try execute("CREATE INDEX IF NOT EXISTS idx_logs_timestamp ON scan_logs(timestamp DESC);")

        // Reset stale pre-release dev rows when the DealItem schema version changes.
        let storedVersion = loadKVSync(key: "schema_version").flatMap { String(data: $0, encoding: .utf8) }.flatMap(Int.init) ?? 1
        if storedVersion < Self.currentSchemaVersion {
            try execute("DELETE FROM deals;")
            try execute("DELETE FROM scan_logs;")
            try execute("DELETE FROM kv_store WHERE key = 'last_message_rowid';")
            try saveKVSync(key: "schema_version", value: Data("\(Self.currentSchemaVersion)".utf8))
        }
    }

    private func execute(_ sql: String) throws {
        var errMsg: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(db, sql, nil, nil, &errMsg) != SQLITE_OK {
            let message = errMsg.map { String(cString: $0) } ?? "SQLite exec error"
            sqlite3_free(errMsg)
            throw NSError(domain: "DealRadar.Database", code: 2, userInfo: [NSLocalizedDescriptionKey: message])
        }
    }

    // MARK: - Deals

    public func loadAllDeals() throws -> [DealItem] {
        try queue.sync {
            let sql = "SELECT payload FROM deals ORDER BY discovered_at DESC;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
                throw lastError()
            }
            defer { sqlite3_finalize(stmt) }

            var items: [DealItem] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                if let bytes = sqlite3_column_blob(stmt, 0) {
                    let count = Int(sqlite3_column_bytes(stmt, 0))
                    let data = Data(bytes: bytes, count: count)
                    if let decoded = try? decoder.decode(DealItem.self, from: data) {
                        items.append(decoded)
                    }
                }
            }
            return items
        }
    }

    public func upsertDeal(_ deal: DealItem) throws {
        try queue.sync {
            let data = try encoder.encode(deal)
            let sql = """
            INSERT INTO deals (id, discovered_at, status, source_message_id, content_hash, payload)
            VALUES (?1, ?2, ?3, ?4, ?5, ?6)
            ON CONFLICT(id) DO UPDATE SET
                discovered_at = excluded.discovered_at,
                status = excluded.status,
                source_message_id = excluded.source_message_id,
                content_hash = excluded.content_hash,
                payload = excluded.payload;
            """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
                throw lastError()
            }
            defer { sqlite3_finalize(stmt) }

            bindText(stmt, index: 1, value: deal.id.uuidString)
            sqlite3_bind_double(stmt, 2, deal.discoveredAt.timeIntervalSince1970)
            bindText(stmt, index: 3, value: deal.status.rawValue)
            bindOptionalText(stmt, index: 4, value: deal.sourceMessageID)
            bindText(stmt, index: 5, value: deal.contentHash)
            bindBlob(stmt, index: 6, data: data)

            guard sqlite3_step(stmt) == SQLITE_DONE else {
                throw lastError()
            }
        }
    }

    public func deleteDeal(id: UUID) throws {
        try queue.sync {
            let sql = "DELETE FROM deals WHERE id = ?1;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
                throw lastError()
            }
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, index: 1, value: id.uuidString)
            guard sqlite3_step(stmt) == SQLITE_DONE else {
                throw lastError()
            }
        }
    }

    public func deleteExpiredDeals() throws -> Int {
        try queue.sync {
            let sql = "DELETE FROM deals WHERE status = 'expired';"
            try execute(sql)
            return Int(sqlite3_changes(db))
        }
    }

    // MARK: - Scan Logs

    public func loadAllScanLogs(limit: Int = 500) throws -> [ScanLogEntry] {
        try queue.sync {
            let sql = "SELECT payload FROM scan_logs ORDER BY timestamp DESC LIMIT ?1;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
                throw lastError()
            }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_int(stmt, 1, Int32(limit))

            var entries: [ScanLogEntry] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                if let bytes = sqlite3_column_blob(stmt, 0) {
                    let count = Int(sqlite3_column_bytes(stmt, 0))
                    let data = Data(bytes: bytes, count: count)
                    if let decoded = try? decoder.decode(ScanLogEntry.self, from: data) {
                        entries.append(decoded)
                    }
                }
            }
            return entries
        }
    }

    public func loadFailedScanLogs(limit: Int = 500) throws -> [ScanLogEntry] {
        try queue.sync {
            let sql = "SELECT payload FROM scan_logs WHERE outcome = 'failed' ORDER BY timestamp DESC LIMIT ?1;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
                throw lastError()
            }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_int(stmt, 1, Int32(limit))

            var entries: [ScanLogEntry] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                if let bytes = sqlite3_column_blob(stmt, 0) {
                    let count = Int(sqlite3_column_bytes(stmt, 0))
                    let data = Data(bytes: bytes, count: count)
                    if let decoded = try? decoder.decode(ScanLogEntry.self, from: data) {
                        entries.append(decoded)
                    }
                }
            }
            return entries
        }
    }

    public func countFailedScanLogs() -> Int {
        queue.sync {
            let sql = "SELECT COUNT(*) FROM scan_logs WHERE outcome = 'failed';"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
                return 0
            }
            defer { sqlite3_finalize(stmt) }
            guard sqlite3_step(stmt) == SQLITE_ROW else { return 0 }
            return Int(sqlite3_column_int64(stmt, 0))
        }
    }

    /// Returns all previously scanned non-failed message IDs and content hashes across the entire SQLite log table,
    /// ensuring large multi-month/1-year rescans can resume accurately without re-scanning past the 500-item UI cache.
    public func loadProcessedNonFailedKeys() -> (messageIDs: Set<String>, contentHashes: Set<String>) {
        queue.sync {
            let sql = "SELECT source_message_id, content_hash FROM scan_logs WHERE outcome != 'failed';"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
                return ([], [])
            }
            defer { sqlite3_finalize(stmt) }

            var ids = Set<String>()
            var hashes = Set<String>()
            while sqlite3_step(stmt) == SQLITE_ROW {
                if let cStr = sqlite3_column_text(stmt, 0) {
                    let id = String(cString: cStr)
                    if !id.isEmpty { ids.insert(id) }
                }
                if let cStr = sqlite3_column_text(stmt, 1) {
                    let hash = String(cString: cStr)
                    if !hash.isEmpty { hashes.insert(hash) }
                }
            }
            return (ids, hashes)
        }
    }

    public func upsertScanLog(_ entry: ScanLogEntry) throws {
        try queue.sync {
            let data = try encoder.encode(entry)
            let sql = """
            INSERT INTO scan_logs (id, timestamp, outcome, source_message_id, content_hash, payload)
            VALUES (?1, ?2, ?3, ?4, ?5, ?6)
            ON CONFLICT(id) DO UPDATE SET
                timestamp = excluded.timestamp,
                outcome = excluded.outcome,
                source_message_id = excluded.source_message_id,
                content_hash = excluded.content_hash,
                payload = excluded.payload;
            """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
                throw lastError()
            }
            defer { sqlite3_finalize(stmt) }

            bindText(stmt, index: 1, value: entry.id.uuidString)
            sqlite3_bind_double(stmt, 2, entry.timestamp.timeIntervalSince1970)
            bindText(stmt, index: 3, value: entry.outcome.rawValue)
            bindOptionalText(stmt, index: 4, value: entry.sourceMessageID)
            bindText(stmt, index: 5, value: entry.contentHash)
            bindBlob(stmt, index: 6, data: data)

            guard sqlite3_step(stmt) == SQLITE_DONE else {
                throw lastError()
            }
        }
    }

    public func upsertScanLogs(_ entries: [ScanLogEntry]) throws {
        guard !entries.isEmpty else { return }
        try queue.sync {
            try execute("BEGIN IMMEDIATE;")
            do {
                let sql = """
                INSERT INTO scan_logs (id, timestamp, outcome, source_message_id, content_hash, payload)
                VALUES (?1, ?2, ?3, ?4, ?5, ?6)
                ON CONFLICT(id) DO UPDATE SET
                    timestamp = excluded.timestamp,
                    outcome = excluded.outcome,
                    source_message_id = excluded.source_message_id,
                    content_hash = excluded.content_hash,
                    payload = excluded.payload;
                """
                var stmt: OpaquePointer?
                guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
                    throw lastError()
                }
                defer { sqlite3_finalize(stmt) }

                for entry in entries {
                    let data = try encoder.encode(entry)
                    sqlite3_reset(stmt)
                    sqlite3_clear_bindings(stmt)
                    bindText(stmt, index: 1, value: entry.id.uuidString)
                    sqlite3_bind_double(stmt, 2, entry.timestamp.timeIntervalSince1970)
                    bindText(stmt, index: 3, value: entry.outcome.rawValue)
                    bindOptionalText(stmt, index: 4, value: entry.sourceMessageID)
                    bindText(stmt, index: 5, value: entry.contentHash)
                    bindBlob(stmt, index: 6, data: data)
                    guard sqlite3_step(stmt) == SQLITE_DONE else {
                        throw lastError()
                    }
                }
                try execute("COMMIT;")
            } catch {
                try? execute("ROLLBACK;")
                throw error
            }
        }
    }

    // MARK: - Key-Value Settings & Cursor

    public func saveSettings(_ settings: AppSettings) throws {
        let data = try encoder.encode(settings)
        try saveKV(key: "app_settings", value: data)
    }

    public func loadSettings() -> AppSettings {
        guard let data = loadKV(key: "app_settings"),
              let decoded = try? decoder.decode(AppSettings.self, from: data) else {
            return AppSettings()
        }
        return decoded
    }

    public func saveLastMessageRowID(_ rowID: Int64) throws {
        let data = Data("\(rowID)".utf8)
        try saveKV(key: "last_message_rowid", value: data)
    }

    public func loadLastMessageRowID() -> Int64? {
        guard let data = loadKV(key: "last_message_rowid"),
              let str = String(data: data, encoding: .utf8) else {
            return nil
        }
        return Int64(str)
    }

    public func resetAllData() throws {
        try queue.sync {
            try execute("DELETE FROM deals;")
            try execute("DELETE FROM scan_logs;")
            try execute("DELETE FROM kv_store WHERE key = 'last_message_rowid';")
        }
    }

    // MARK: - Export

    public func exportDealsJSON(_ deals: [DealItem]) throws -> Data {
        let prettyEncoder = JSONEncoder()
        prettyEncoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        prettyEncoder.dateEncodingStrategy = .iso8601
        return try prettyEncoder.encode(deals)
    }

    public func exportDealsMarkdown(_ deals: [DealItem]) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm"

        var lines: [String] = ["# DealRadar 优惠归档导出", ""]
        for deal in deals {
            lines.append("## [\(deal.offerKind.displayName)] \(deal.issuerName) · \(deal.title)")
            lines.append("- **状态**: \(deal.status.displayName) | **所属**: \(deal.domain.displayName)")
            if deal.offerKind == .campaign, let c = deal.campaign {
                lines.append("- **活动进度**: \(c.stage.displayName) · \(c.progressSummaryText)（\(c.recurrence.displayName)）")
                if !c.rewardDescription.isEmpty {
                    lines.append("- **达标奖励**: \(c.rewardDescription)")
                }
                if !c.payoutTiming.isEmpty {
                    lines.append("- **发放说明**: \(c.payoutTiming)")
                }
            }
            if !deal.benefitSummary.isEmpty {
                lines.append("- **优惠力度**: \(deal.benefitSummary)")
            }
            if let expire = deal.expireTime {
                lines.append("- **截止时间**: \(formatter.string(from: expire))")
            } else if !deal.rawTimeText.isEmpty {
                lines.append("- **时间说明**: \(deal.rawTimeText)")
            }
            if !deal.actionEntries.isEmpty {
                lines.append("- **参与入口**:")
                for entry in deal.actionEntries {
                    lines.append("  - [\(entry.kind.displayName)] \(entry.value)")
                }
            }
            if !deal.conditions.isEmpty {
                lines.append("- **使用条件**: \(deal.conditions.joined(separator: "；"))")
            }
            lines.append("")
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - Helpers

    private func saveKV(key: String, value: Data) throws {
        try queue.sync {
            try saveKVSync(key: key, value: value)
        }
    }

    private func saveKVSync(key: String, value: Data) throws {
        let sql = """
        INSERT INTO kv_store (key, value) VALUES (?1, ?2)
        ON CONFLICT(key) DO UPDATE SET value = excluded.value;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw lastError()
        }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: key)
        bindBlob(stmt, index: 2, data: value)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw lastError()
        }
    }

    private func loadKV(key: String) -> Data? {
        queue.sync {
            loadKVSync(key: key)
        }
    }

    private func loadKVSync(key: String) -> Data? {
        let sql = "SELECT value FROM kv_store WHERE key = ?1;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: key)
        guard sqlite3_step(stmt) == SQLITE_ROW,
              let bytes = sqlite3_column_blob(stmt, 0) else {
            return nil
        }
        let count = Int(sqlite3_column_bytes(stmt, 0))
        return Data(bytes: bytes, count: count)
    }

    private func bindText(_ stmt: OpaquePointer?, index: Int32, value: String) {
        sqlite3_bind_text(stmt, index, value, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
    }

    private func bindOptionalText(_ stmt: OpaquePointer?, index: Int32, value: String?) {
        if let value {
            bindText(stmt, index: index, value: value)
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    private func bindBlob(_ stmt: OpaquePointer?, index: Int32, data: Data) {
        _ = data.withUnsafeBytes { rawBuffer in
            sqlite3_bind_blob(stmt, index, rawBuffer.baseAddress, Int32(data.count), unsafeBitCast(-1, to: sqlite3_destructor_type.self))
        }
    }

    private func lastError() -> Error {
        let message = db.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "Unknown SQLite error"
        return NSError(domain: "DealRadar.Database", code: 3, userInfo: [NSLocalizedDescriptionKey: message])
    }
}
