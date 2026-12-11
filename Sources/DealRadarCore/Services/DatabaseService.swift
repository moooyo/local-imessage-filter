import Foundation
import SQLite3

/// Lightweight SQL-projected row for fast list rendering without decoding full JSON payloads.
public struct DealSummaryRow: Identifiable, Hashable, Sendable {
    public let id: UUID
    public let offerKind: OfferKind
    public let domain: DealDomain
    public let issuerName: String
    public let title: String
    public let benefitSummary: String
    public let status: DealStatus
    public let campaignStage: CampaignStage?
    public let expireTime: Date?
    public let discoveredAt: Date
    public let updatedAt: Date

    public init(
        id: UUID,
        offerKind: OfferKind,
        domain: DealDomain,
        issuerName: String,
        title: String,
        benefitSummary: String,
        status: DealStatus,
        campaignStage: CampaignStage?,
        expireTime: Date?,
        discoveredAt: Date,
        updatedAt: Date
    ) {
        self.id = id
        self.offerKind = offerKind
        self.domain = domain
        self.issuerName = issuerName
        self.title = title
        self.benefitSummary = benefitSummary
        self.status = status
        self.campaignStage = campaignStage
        self.expireTime = expireTime
        self.discoveredAt = discoveredAt
        self.updatedAt = updatedAt
    }
}

public struct SidebarIssuerAggregate: Hashable, Sendable {
    public let domain: DealDomain
    public let issuerName: String
    public let activeCount: Int
    public let totalCount: Int

    public init(domain: DealDomain, issuerName: String, activeCount: Int, totalCount: Int) {
        self.domain = domain
        self.issuerName = issuerName
        self.activeCount = activeCount
        self.totalCount = totalCount
    }
}

public final class DatabaseService: @unchecked Sendable {
    private let dbURL: URL
    private let queue = DispatchQueue(label: "com.dealradar.database")
    private var db: OpaquePointer?
    private var localNodeID: String = ""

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
        try execute("PRAGMA foreign_keys = ON;")
        try execute("PRAGMA busy_timeout = 3000;")
    }

    private static let currentSchemaVersion = 7

    private func migrate() throws {
        try execute("""
        CREATE TABLE IF NOT EXISTS kv_store (
            key TEXT PRIMARY KEY,
            value BLOB NOT NULL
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
        CREATE TABLE IF NOT EXISTS deals (
            id TEXT PRIMARY KEY,
            discovered_at REAL NOT NULL,
            status TEXT NOT NULL,
            source_message_id TEXT,
            content_hash TEXT,
            payload BLOB NOT NULL
        );
        """)

        let storedVersion = loadKVSync(key: "schema_version")
            .flatMap { String(data: $0, encoding: .utf8) }
            .flatMap(Int.init) ?? 1

        // Ensure relational columns exist on `deals` (additive migration preserves existing local data).
        try ensureColumnExists(table: "deals", column: "offer_kind", definition: "TEXT NOT NULL DEFAULT 'reward'")
        try ensureColumnExists(table: "deals", column: "domain", definition: "TEXT NOT NULL DEFAULT 'bank'")
        try ensureColumnExists(table: "deals", column: "issuer_name", definition: "TEXT NOT NULL DEFAULT ''")
        try ensureColumnExists(table: "deals", column: "title", definition: "TEXT NOT NULL DEFAULT ''")
        try ensureColumnExists(table: "deals", column: "benefit_summary", definition: "TEXT NOT NULL DEFAULT ''")
        try ensureColumnExists(table: "deals", column: "campaign_stage", definition: "TEXT")
        try ensureColumnExists(table: "deals", column: "expire_time", definition: "REAL")
        try ensureColumnExists(table: "deals", column: "updated_at", definition: "REAL NOT NULL DEFAULT 0")
        try ensureColumnExists(table: "deals", column: "hlc_timestamp", definition: "TEXT")
        try ensureColumnExists(table: "deals", column: "is_deleted", definition: "INTEGER NOT NULL DEFAULT 0")
        try ensureColumnExists(table: "deals", column: "deleted_at", definition: "REAL")
        try ensureColumnExists(table: "deals", column: "merged_into_id", definition: "TEXT")
        try ensureColumnExists(table: "deals", column: "sync_dirty", definition: "INTEGER NOT NULL DEFAULT 1")
        try ensureColumnExists(table: "deals", column: "ck_system_fields", definition: "BLOB")
        try ensureColumnExists(table: "deals", column: "ck_image_manifest", definition: "BLOB")
        try ensureColumnExists(table: "deals", column: "user_edited", definition: "INTEGER NOT NULL DEFAULT 0")
        try ensureColumnExists(table: "deals", column: "source_kind", definition: "TEXT NOT NULL DEFAULT 'messages'")

        // Durable outbox for iPhone -> Mac CloudKit RemoteInboxTask offloading (survives offline & app termination).
        try execute("""
        CREATE TABLE IF NOT EXISTS remote_inbox_outbox (
            id TEXT PRIMARY KEY,
            created_at REAL NOT NULL,
            payload BLOB NOT NULL
        );
        """)

        // Strictly local-only tables for "My Wallet" cards & transaction SMS auto-progress (never synced to CloudKit).
        try execute("""
        CREATE TABLE IF NOT EXISTS user_cards (
            id TEXT PRIMARY KEY,
            issuer_name TEXT NOT NULL,
            card_last4 TEXT NOT NULL,
            card_kind TEXT NOT NULL,
            network TEXT,
            product_name TEXT NOT NULL,
            is_active INTEGER NOT NULL DEFAULT 1,
            payload BLOB NOT NULL
        );
        """)
        try execute("""
        CREATE TABLE IF NOT EXISTS transaction_events (
            id TEXT PRIMARY KEY,
            issuer_name TEXT NOT NULL,
            card_last4 TEXT,
            transaction_time REAL NOT NULL,
            amount REAL NOT NULL,
            currency TEXT NOT NULL,
            direction TEXT NOT NULL,
            channel TEXT NOT NULL,
            source_message_id TEXT,
            dedup_hash TEXT NOT NULL,
            payload BLOB NOT NULL
        );
        """)
        try execute("""
        CREATE TABLE IF NOT EXISTS transaction_matches (
            id TEXT PRIMARY KEY,
            transaction_id TEXT NOT NULL,
            deal_id TEXT NOT NULL,
            period_key TEXT NOT NULL,
            delta_value REAL NOT NULL,
            status TEXT NOT NULL,
            matched_at REAL NOT NULL,
            payload BLOB NOT NULL,
            UNIQUE(transaction_id, deal_id, period_key)
        );
        """)
        try execute("CREATE UNIQUE INDEX IF NOT EXISTS idx_txn_source_msg ON transaction_events(source_message_id) WHERE source_message_id IS NOT NULL;")
        try execute("CREATE INDEX IF NOT EXISTS idx_txn_dedup_hash ON transaction_events(dedup_hash);")
        try execute("CREATE INDEX IF NOT EXISTS idx_txn_issuer_time ON transaction_events(issuer_name, transaction_time DESC);")
        try execute("CREATE INDEX IF NOT EXISTS idx_txn_matches_deal ON transaction_matches(deal_id, matched_at DESC);")

        // Ensure stable per-database HLC node identifier.
        if let existingNodeData = loadKVSync(key: "hlc_node_id"),
           let existingNode = String(data: existingNodeData, encoding: .utf8),
           !existingNode.isEmpty {
            self.localNodeID = existingNode
        } else {
            let generated = String(UUID().uuidString.prefix(8)).lowercased()
            self.localNodeID = generated
            try saveKVSync(key: "hlc_node_id", value: Data(generated.utf8))
        }

        // Relational child tables for indexed lookup by voucher code / link / campaign progress history.
        try execute("""
        CREATE TABLE IF NOT EXISTS deal_action_entries (
            id TEXT PRIMARY KEY,
            deal_id TEXT NOT NULL,
            kind TEXT NOT NULL,
            label TEXT NOT NULL,
            value TEXT NOT NULL,
            is_short_url INTEGER NOT NULL DEFAULT 0,
            verified_in_source INTEGER NOT NULL DEFAULT 1,
            image_path TEXT,
            FOREIGN KEY (deal_id) REFERENCES deals(id) ON DELETE CASCADE
        );
        """)
        try execute("""
        CREATE TABLE IF NOT EXISTS deal_progress_entries (
            id TEXT PRIMARY KEY,
            deal_id TEXT NOT NULL,
            timestamp REAL NOT NULL,
            value_after REAL NOT NULL,
            delta REAL,
            note TEXT NOT NULL,
            source_label TEXT NOT NULL,
            FOREIGN KEY (deal_id) REFERENCES deals(id) ON DELETE CASCADE
        );
        """)
        try execute("""
        CREATE TABLE IF NOT EXISTS deal_campaign_cycles (
            id TEXT PRIMARY KEY,
            deal_id TEXT NOT NULL,
            period_key TEXT NOT NULL,
            completed_at REAL NOT NULL,
            final_value REAL NOT NULL,
            target_value REAL NOT NULL,
            stage_at_close TEXT NOT NULL,
            earned_value_cny REAL,
            earned_summary TEXT NOT NULL,
            note TEXT NOT NULL,
            FOREIGN KEY (deal_id) REFERENCES deals(id) ON DELETE CASCADE
        );
        """)

        // Native SQLite FTS5 trigram index for fast CJK + ASCII substring full-text search.
        try execute("""
        CREATE VIRTUAL TABLE IF NOT EXISTS deals_fts USING fts5(
            deal_id UNINDEXED,
            issuer_name,
            title,
            benefit_summary,
            raw_text,
            action_values,
            tokenize='trigram'
        );
        """)

        try execute("CREATE INDEX IF NOT EXISTS idx_deals_discovered ON deals(discovered_at DESC);")
        try execute("CREATE INDEX IF NOT EXISTS idx_deals_domain_issuer ON deals(domain, issuer_name, status);")
        try execute("CREATE INDEX IF NOT EXISTS idx_deals_status_expire ON deals(status, expire_time);")
        try execute("CREATE INDEX IF NOT EXISTS idx_deals_source_msg ON deals(source_message_id);")
        try execute("CREATE INDEX IF NOT EXISTS idx_deals_content_hash ON deals(content_hash);")
        try execute("CREATE INDEX IF NOT EXISTS idx_deals_sync ON deals(is_deleted, sync_dirty, updated_at DESC);")
        try execute("CREATE INDEX IF NOT EXISTS idx_action_entries_deal ON deal_action_entries(deal_id);")
        try execute("CREATE INDEX IF NOT EXISTS idx_action_entries_value ON deal_action_entries(value);")
        try execute("CREATE INDEX IF NOT EXISTS idx_progress_entries_deal ON deal_progress_entries(deal_id, timestamp DESC);")
        try execute("CREATE INDEX IF NOT EXISTS idx_campaign_cycles_deal ON deal_campaign_cycles(deal_id, completed_at DESC);")
        try execute("CREATE INDEX IF NOT EXISTS idx_logs_timestamp ON scan_logs(timestamp DESC);")
        try execute("CREATE INDEX IF NOT EXISTS idx_logs_outcome_ts ON scan_logs(outcome, timestamp DESC);")

        if storedVersion < Self.currentSchemaVersion {
            // Backfill relational columns, child tables, and FTS5 index from existing deal payloads.
            let existingDeals = try loadAllDealsSync()
            if !existingDeals.isEmpty {
                try execute("BEGIN IMMEDIATE;")
                do {
                    for deal in existingDeals {
                        try upsertDealSync(deal, manageTransaction: false)
                    }
                    try execute("COMMIT;")
                } catch {
                    try? execute("ROLLBACK;")
                    throw error
                }
            }
            try saveKVSync(key: "schema_version", value: Data("\(Self.currentSchemaVersion)".utf8))
        }
    }

    private func ensureColumnExists(table: String, column: String, definition: String) throws {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "PRAGMA table_info(\(table));", -1, &stmt, nil) == SQLITE_OK else {
            throw lastError()
        }
        defer { sqlite3_finalize(stmt) }

        var exists = false
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let cStr = sqlite3_column_text(stmt, 1), String(cString: cStr) == column {
                exists = true
                break
            }
        }
        if !exists {
            try execute("ALTER TABLE \(table) ADD COLUMN \(column) \(definition);")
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
            try loadAllDealsSync()
        }
    }

    private func loadAllDealsSync(includeDeleted: Bool = false) throws -> [DealItem] {
        let sql = includeDeleted
            ? "SELECT payload FROM deals ORDER BY discovered_at DESC;"
            : "SELECT payload FROM deals WHERE is_deleted = 0 ORDER BY discovered_at DESC;"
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

    /// Relational SQL query filtering directly on indexed columns without decoding unrelated rows.
    public func queryDeals(
        domain: DealDomain? = nil,
        issuerName: String? = nil,
        status: DealStatus? = nil,
        offerKind: OfferKind? = nil,
        includeDeleted: Bool = false
    ) throws -> [DealItem] {
        try queue.sync {
            var clauses: [String] = includeDeleted ? [] : ["is_deleted = 0"]
            var bindings: [String] = []

            if let domain {
                clauses.append("domain = ?")
                bindings.append(domain.rawValue)
            }
            if let issuerName {
                clauses.append("issuer_name = ?")
                bindings.append(issuerName)
            }
            if let status {
                clauses.append("status = ?")
                bindings.append(status.rawValue)
            }
            if let offerKind {
                clauses.append("offer_kind = ?")
                bindings.append(offerKind.rawValue)
            }

            let whereSQL = clauses.isEmpty ? "" : "WHERE " + clauses.joined(separator: " AND ")
            let sql = "SELECT payload FROM deals \(whereSQL) ORDER BY discovered_at DESC;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
                throw lastError()
            }
            defer { sqlite3_finalize(stmt) }

            for (idx, value) in bindings.enumerated() {
                bindText(stmt, index: Int32(idx + 1), value: value)
            }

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

    /// Full-text search across issuer, title, benefit summary, raw text, and action entries using FTS5 trigram.
    /// Automatically handles 1–2 character CJK/ASCII queries via `LIKE` fallback since trigram requires >=3 chars.
    public func searchDealIDs(query: String) -> Set<UUID> {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        return queue.sync {
            let tokens = trimmed
                .components(separatedBy: .whitespacesAndNewlines)
                .filter { !$0.isEmpty }
            guard !tokens.isEmpty else { return [] }

            let canUseTrigram = tokens.allSatisfy { $0.count >= 3 }
            var stmt: OpaquePointer?

            if canUseTrigram {
                let ftsExpr = tokens
                    .map { "\"\($0.replacingOccurrences(of: "\"", with: "\"\""))\"" }
                    .joined(separator: " AND ")
                let sql = "SELECT deal_id FROM deals_fts WHERE deals_fts MATCH ?1;"
                guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
                bindText(stmt, index: 1, value: ftsExpr)
            } else {
                // Short 1–2 char query (e.g. "招行", "50"): scan FTS text columns with LIKE.
                let pattern = "%\(trimmed)%"
                let sql = """
                SELECT deal_id FROM deals_fts
                WHERE issuer_name LIKE ?1
                   OR title LIKE ?1
                   OR benefit_summary LIKE ?1
                   OR raw_text LIKE ?1
                   OR action_values LIKE ?1;
                """
                guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
                bindText(stmt, index: 1, value: pattern)
            }

            defer { sqlite3_finalize(stmt) }
            var ids = Set<UUID>()
            while sqlite3_step(stmt) == SQLITE_ROW {
                if let cStr = sqlite3_column_text(stmt, 0),
                   let uuid = UUID(uuidString: String(cString: cStr)) {
                    ids.insert(uuid)
                }
            }
            return ids
        }
    }

    /// SQL-projected summary query reading indexed columns directly without decoding full JSON payloads.
    public func queryDealSummaries(
        domain: DealDomain? = nil,
        status: DealStatus? = nil,
        offerKind: OfferKind? = nil,
        limit: Int = 500
    ) throws -> [DealSummaryRow] {
        try queue.sync {
            var clauses: [String] = ["is_deleted = 0"]
            var bindings: [String] = []

            if let domain {
                clauses.append("domain = ?")
                bindings.append(domain.rawValue)
            }
            if let status {
                clauses.append("status = ?")
                bindings.append(status.rawValue)
            }
            if let offerKind {
                clauses.append("offer_kind = ?")
                bindings.append(offerKind.rawValue)
            }

            let whereSQL = "WHERE " + clauses.joined(separator: " AND ")
            let sql = """
            SELECT id, offer_kind, domain, issuer_name, title, benefit_summary,
                   status, campaign_stage, expire_time, discovered_at, updated_at
            FROM deals
            \(whereSQL)
            ORDER BY discovered_at DESC
            LIMIT ?;
            """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { throw lastError() }
            defer { sqlite3_finalize(stmt) }

            for (idx, value) in bindings.enumerated() {
                bindText(stmt, index: Int32(idx + 1), value: value)
            }
            sqlite3_bind_int(stmt, Int32(bindings.count + 1), Int32(limit))

            var rows: [DealSummaryRow] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                guard let idStr = sqlite3_column_text(stmt, 0),
                      let uuid = UUID(uuidString: String(cString: idStr)),
                      let kindStr = sqlite3_column_text(stmt, 1),
                      let kind = OfferKind(rawValue: String(cString: kindStr)),
                      let domainStr = sqlite3_column_text(stmt, 2),
                      let dom = DealDomain(rawValue: String(cString: domainStr)),
                      let issuerStr = sqlite3_column_text(stmt, 3),
                      let titleStr = sqlite3_column_text(stmt, 4),
                      let benefitStr = sqlite3_column_text(stmt, 5),
                      let statusStr = sqlite3_column_text(stmt, 6),
                      let st = DealStatus(rawValue: String(cString: statusStr)) else {
                    continue
                }
                let stage: CampaignStage? = sqlite3_column_text(stmt, 7).flatMap { CampaignStage(rawValue: String(cString: $0)) }
                let expire: Date? = sqlite3_column_type(stmt, 8) == SQLITE_NULL ? nil : Date(timeIntervalSince1970: sqlite3_column_double(stmt, 8))
                let discovered = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 9))
                let updated = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 10))
                rows.append(DealSummaryRow(
                    id: uuid,
                    offerKind: kind,
                    domain: dom,
                    issuerName: String(cString: issuerStr),
                    title: String(cString: titleStr),
                    benefitSummary: String(cString: benefitStr),
                    status: st,
                    campaignStage: stage,
                    expireTime: expire,
                    discoveredAt: discovered,
                    updatedAt: updated
                ))
            }
            return rows
        }
    }

    /// SQL-pushed `GROUP BY` sidebar aggregation avoiding full-table JSON decoding.
    public func fetchSidebarIssuerCounts() throws -> [SidebarIssuerAggregate] {
        try queue.sync {
            let sql = """
            SELECT domain, issuer_name,
                   SUM(CASE WHEN status = 'unused' AND COALESCE(campaign_stage, '') != 'completed' THEN 1 ELSE 0 END) AS active_count,
                   COUNT(*) AS total_count
            FROM deals
            WHERE is_deleted = 0 AND status != 'expired'
            GROUP BY domain, issuer_name
            ORDER BY active_count DESC, total_count DESC, issuer_name ASC;
            """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { throw lastError() }
            defer { sqlite3_finalize(stmt) }

            var result: [SidebarIssuerAggregate] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                guard let domStr = sqlite3_column_text(stmt, 0),
                      let dom = DealDomain(rawValue: String(cString: domStr)),
                      let issuerStr = sqlite3_column_text(stmt, 1) else {
                    continue
                }
                result.append(SidebarIssuerAggregate(
                    domain: dom,
                    issuerName: String(cString: issuerStr),
                    activeCount: Int(sqlite3_column_int64(stmt, 2)),
                    totalCount: Int(sqlite3_column_int64(stmt, 3))
                ))
            }
            return result
        }
    }

    /// Resolves any redirect tombstone chain (`merged_into_id`) to the canonical surviving deal UUID.
    public func resolveCanonicalDealID(for id: UUID) -> UUID {
        queue.sync {
            CrossDeviceDedupService.resolveCanonicalID(for: id) { current in
                let sql = "SELECT merged_into_id FROM deals WHERE id = ?1 LIMIT 1;"
                var stmt: OpaquePointer?
                guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
                defer { sqlite3_finalize(stmt) }
                bindText(stmt, index: 1, value: current.uuidString)
                guard sqlite3_step(stmt) == SQLITE_ROW, let cStr = sqlite3_column_text(stmt, 0) else {
                    return nil
                }
                return UUID(uuidString: String(cString: cStr))
            }
        }
    }

    /// Runs deterministic post-sync cross-device deduplication across active deals,
    /// persisting merged canonical winners and redirect tombstones (`merged_into_id`) atomically.
    @discardableResult
    public func applyCrossDeviceDedup(now: Date = Date()) throws -> [CrossDeviceDedupService.MergeDirective] {
        try queue.sync {
            let activeDeals = try loadAllDealsSync(includeDeleted: false)
            let directives = CrossDeviceDedupService.findMergeDirectives(
                in: activeDeals,
                now: now,
                nodeID: localNodeID
            )
            guard !directives.isEmpty else { return [] }

            try execute("BEGIN IMMEDIATE;")
            do {
                for directive in directives {
                    try upsertDealSync(directive.winner, manageTransaction: false, markSyncDirty: true)
                    try upsertDealSync(directive.loserTombstone, manageTransaction: false, markSyncDirty: true)
                }
                try execute("COMMIT;")
                return directives
            } catch {
                try? execute("ROLLBACK;")
                throw error
            }
        }
    }

    public func upsertDeal(_ deal: DealItem, markSyncDirty: Bool = true) throws {
        try queue.sync {
            try upsertDealSync(deal, manageTransaction: true, markSyncDirty: markSyncDirty)
        }
    }

    private func upsertDealSync(_ deal: DealItem, manageTransaction: Bool, markSyncDirty: Bool = true) throws {
        if manageTransaction {
            try execute("BEGIN IMMEDIATE;")
        }
        do {
            var normalized = deal
            if markSyncDirty {
                let now = Date()
                normalized.updatedAt = max(normalized.updatedAt, now)
                let prevHLC = normalized.hlcTimestamp.flatMap(HybridLogicalClock.parse)
                let nextHLC = HybridLogicalClock.tick(previous: prevHLC, now: now, nodeID: localNodeID)
                normalized.hlcTimestamp = nextHLC.encodedString
            }
            let data = try encoder.encode(normalized)
            let sql = """
            INSERT INTO deals (
                id, offer_kind, domain, issuer_name, title, benefit_summary,
                status, campaign_stage, expire_time, discovered_at, updated_at,
                hlc_timestamp, is_deleted, deleted_at, merged_into_id, sync_dirty,
                user_edited, source_kind, source_message_id, content_hash, payload
            )
            VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13, ?14, ?15, ?16, ?17, ?18, ?19, ?20, ?21)
            ON CONFLICT(id) DO UPDATE SET
                offer_kind = excluded.offer_kind,
                domain = excluded.domain,
                issuer_name = excluded.issuer_name,
                title = excluded.title,
                benefit_summary = excluded.benefit_summary,
                status = excluded.status,
                campaign_stage = excluded.campaign_stage,
                expire_time = excluded.expire_time,
                discovered_at = excluded.discovered_at,
                updated_at = excluded.updated_at,
                hlc_timestamp = excluded.hlc_timestamp,
                is_deleted = excluded.is_deleted,
                deleted_at = excluded.deleted_at,
                merged_into_id = excluded.merged_into_id,
                sync_dirty = excluded.sync_dirty,
                user_edited = excluded.user_edited,
                source_kind = excluded.source_kind,
                source_message_id = excluded.source_message_id,
                content_hash = excluded.content_hash,
                payload = excluded.payload;
            """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
                throw lastError()
            }
            defer { sqlite3_finalize(stmt) }

            let dealID = normalized.id.uuidString
            bindText(stmt, index: 1, value: dealID)
            bindText(stmt, index: 2, value: normalized.offerKind.rawValue)
            bindText(stmt, index: 3, value: normalized.domain.rawValue)
            bindText(stmt, index: 4, value: normalized.issuerName)
            bindText(stmt, index: 5, value: normalized.title)
            bindText(stmt, index: 6, value: normalized.benefitSummary)
            bindText(stmt, index: 7, value: normalized.status.rawValue)
            bindOptionalText(stmt, index: 8, value: normalized.campaign?.stage.rawValue)
            if let expireTime = normalized.expireTime {
                sqlite3_bind_double(stmt, 9, expireTime.timeIntervalSince1970)
            } else {
                sqlite3_bind_null(stmt, 9)
            }
            sqlite3_bind_double(stmt, 10, normalized.discoveredAt.timeIntervalSince1970)
            sqlite3_bind_double(stmt, 11, normalized.updatedAt.timeIntervalSince1970)
            bindOptionalText(stmt, index: 12, value: normalized.hlcTimestamp)
            sqlite3_bind_int(stmt, 13, normalized.isDeleted ? 1 : 0)
            if let deletedAt = normalized.deletedAt {
                sqlite3_bind_double(stmt, 14, deletedAt.timeIntervalSince1970)
            } else {
                sqlite3_bind_null(stmt, 14)
            }
            bindOptionalText(stmt, index: 15, value: normalized.mergedIntoID?.uuidString)
            sqlite3_bind_int(stmt, 16, markSyncDirty ? 1 : 0)
            sqlite3_bind_int(stmt, 17, normalized.userEdited ? 1 : 0)
            bindText(stmt, index: 18, value: normalized.sourceKind.rawValue)
            bindOptionalText(stmt, index: 19, value: normalized.sourceMessageID)
            bindText(stmt, index: 20, value: normalized.contentHash)
            bindBlob(stmt, index: 21, data: data)

            guard sqlite3_step(stmt) == SQLITE_DONE else {
                throw lastError()
            }

            try syncActionEntriesSync(for: normalized)
            try syncProgressEntriesSync(for: normalized)
            try syncCampaignCyclesSync(for: normalized)
            if normalized.isDeleted {
                try deleteByDealIDSync(table: "deals_fts", dealID: dealID)
            } else {
                try syncFTSSync(for: normalized)
            }

            if manageTransaction {
                try execute("COMMIT;")
            }
        } catch {
            if manageTransaction {
                try? execute("ROLLBACK;")
            }
            throw error
        }
    }

    private func syncActionEntriesSync(for deal: DealItem) throws {
        let dealID = deal.id.uuidString
        try deleteByDealIDSync(table: "deal_action_entries", dealID: dealID)
        guard !deal.actionEntries.isEmpty else { return }

        let sql = """
        INSERT INTO deal_action_entries (id, deal_id, kind, label, value, is_short_url, verified_in_source, image_path)
        VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8);
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { throw lastError() }
        defer { sqlite3_finalize(stmt) }

        for entry in deal.actionEntries {
            sqlite3_reset(stmt)
            sqlite3_clear_bindings(stmt)
            bindText(stmt, index: 1, value: entry.id.uuidString)
            bindText(stmt, index: 2, value: dealID)
            bindText(stmt, index: 3, value: entry.kind.rawValue)
            bindText(stmt, index: 4, value: entry.label)
            bindText(stmt, index: 5, value: entry.value)
            sqlite3_bind_int(stmt, 6, entry.isShortURL ? 1 : 0)
            sqlite3_bind_int(stmt, 7, entry.verifiedInSource ? 1 : 0)
            bindOptionalText(stmt, index: 8, value: entry.imagePath)
            guard sqlite3_step(stmt) == SQLITE_DONE else { throw lastError() }
        }
    }

    private func syncProgressEntriesSync(for deal: DealItem) throws {
        let dealID = deal.id.uuidString
        try deleteByDealIDSync(table: "deal_progress_entries", dealID: dealID)
        guard let history = deal.campaign?.progressHistory, !history.isEmpty else { return }

        let sql = """
        INSERT INTO deal_progress_entries (id, deal_id, timestamp, value_after, delta, note, source_label)
        VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7);
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { throw lastError() }
        defer { sqlite3_finalize(stmt) }

        for entry in history {
            sqlite3_reset(stmt)
            sqlite3_clear_bindings(stmt)
            bindText(stmt, index: 1, value: entry.id.uuidString)
            bindText(stmt, index: 2, value: dealID)
            sqlite3_bind_double(stmt, 3, entry.timestamp.timeIntervalSince1970)
            sqlite3_bind_double(stmt, 4, entry.valueAfter)
            if let delta = entry.delta {
                sqlite3_bind_double(stmt, 5, delta)
            } else {
                sqlite3_bind_null(stmt, 5)
            }
            bindText(stmt, index: 6, value: entry.note)
            bindText(stmt, index: 7, value: entry.sourceLabel)
            guard sqlite3_step(stmt) == SQLITE_DONE else { throw lastError() }
        }
    }

    private func syncCampaignCyclesSync(for deal: DealItem) throws {
        let dealID = deal.id.uuidString
        try deleteByDealIDSync(table: "deal_campaign_cycles", dealID: dealID)
        guard let cycles = deal.campaign?.completedCycles, !cycles.isEmpty else { return }

        let sql = """
        INSERT INTO deal_campaign_cycles (
            id, deal_id, period_key, completed_at, final_value, target_value,
            stage_at_close, earned_value_cny, earned_summary, note
        )
        VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10);
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { throw lastError() }
        defer { sqlite3_finalize(stmt) }

        for cycle in cycles {
            sqlite3_reset(stmt)
            sqlite3_clear_bindings(stmt)
            bindText(stmt, index: 1, value: cycle.id.uuidString)
            bindText(stmt, index: 2, value: dealID)
            bindText(stmt, index: 3, value: cycle.periodKey)
            sqlite3_bind_double(stmt, 4, cycle.completedAt.timeIntervalSince1970)
            sqlite3_bind_double(stmt, 5, cycle.finalValue)
            sqlite3_bind_double(stmt, 6, cycle.targetValue)
            bindText(stmt, index: 7, value: cycle.stageAtClose.rawValue)
            if let earned = cycle.earnedValueCNY {
                sqlite3_bind_double(stmt, 8, earned)
            } else {
                sqlite3_bind_null(stmt, 8)
            }
            bindText(stmt, index: 9, value: cycle.earnedSummary)
            bindText(stmt, index: 10, value: cycle.note)
            guard sqlite3_step(stmt) == SQLITE_DONE else { throw lastError() }
        }
    }

    private func syncFTSSync(for deal: DealItem) throws {
        let dealID = deal.id.uuidString
        try deleteByDealIDSync(table: "deals_fts", dealID: dealID)

        let sql = """
        INSERT INTO deals_fts (deal_id, issuer_name, title, benefit_summary, raw_text, action_values)
        VALUES (?1, ?2, ?3, ?4, ?5, ?6);
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { throw lastError() }
        defer { sqlite3_finalize(stmt) }

        let benefitPlusReward = [deal.benefitSummary, deal.campaign?.rewardDescription ?? ""]
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        let actionValues = deal.actionEntries.map(\.value).filter { !$0.isEmpty }.joined(separator: " ")

        bindText(stmt, index: 1, value: dealID)
        bindText(stmt, index: 2, value: deal.issuerName)
        bindText(stmt, index: 3, value: deal.title)
        bindText(stmt, index: 4, value: benefitPlusReward)
        bindText(stmt, index: 5, value: deal.rawText)
        bindText(stmt, index: 6, value: actionValues)
        guard sqlite3_step(stmt) == SQLITE_DONE else { throw lastError() }
    }

    private func deleteByDealIDSync(table: String, dealID: String) throws {
        let sql = "DELETE FROM \(table) WHERE deal_id = ?1;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { throw lastError() }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: dealID)
        guard sqlite3_step(stmt) == SQLITE_DONE else { throw lastError() }
    }

    /// Soft-deletes a deal as a sync tombstone so deletions propagate across Mac & iPhone via CloudKit,
    /// while immediately hiding it from normal queries and FTS5 search.
    /// Pass `markSyncDirty: false` when applying a deletion fetched from CloudKit to avoid push-back loops.
    public func deleteDeal(id: UUID, deletedAt: Date = Date(), markSyncDirty: Bool = true) throws {
        try queue.sync {
            try execute("BEGIN IMMEDIATE;")
            do {
                let dealID = id.uuidString
                if var existing = loadDealByIDSync(dealID) {
                    existing.isDeleted = true
                    existing.deletedAt = deletedAt
                    existing.updatedAt = max(existing.updatedAt, deletedAt)
                    try upsertDealSync(existing, manageTransaction: false, markSyncDirty: markSyncDirty)
                } else {
                    try deleteByDealIDSync(table: "deals_fts", dealID: dealID)
                }
                try execute("COMMIT;")
            } catch {
                try? execute("ROLLBACK;")
                throw error
            }
        }
    }

    /// Returns all deals (including soft-deleted tombstones) pending upload to CloudKit.
    public func loadDirtyDeals() throws -> [DealItem] {
        try queue.sync {
            let sql = "SELECT payload FROM deals WHERE sync_dirty = 1 ORDER BY updated_at ASC;"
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

    /// Marks deals as synced after CloudKit confirms persistence.
    public func markDealsSynced(ids: [UUID]) throws {
        guard !ids.isEmpty else { return }
        try queue.sync {
            try execute("BEGIN IMMEDIATE;")
            do {
                let sql = "UPDATE deals SET sync_dirty = 0 WHERE id = ?1;"
                var stmt: OpaquePointer?
                guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { throw lastError() }
                defer { sqlite3_finalize(stmt) }
                for id in ids {
                    sqlite3_reset(stmt)
                    sqlite3_clear_bindings(stmt)
                    bindText(stmt, index: 1, value: id.uuidString)
                    guard sqlite3_step(stmt) == SQLITE_DONE else { throw lastError() }
                }
                try execute("COMMIT;")
            } catch {
                try? execute("ROLLBACK;")
                throw error
            }
        }
    }

    /// Merges an incoming remote deal using `SyncMergeService` and persists it without re-marking it dirty
    /// unless local changes were preserved that the remote side hasn't seen yet.
    @discardableResult
    public func applyRemoteDeal(_ remote: DealItem) throws -> DealItem {
        try queue.sync {
            let dealID = remote.id.uuidString
            let resolved: DealItem
            let needsPushBack: Bool
            if let local = loadDealByIDSync(dealID) {
                resolved = SyncMergeService.merge(local: local, remote: remote)
                var resolvedForDiff = resolved
                var remoteForDiff = remote
                if remote.hlcTimestamp == nil {
                    // Legacy v1 peers do not emit HLC timestamps; don't push back solely for local HLC metadata.
                    resolvedForDiff.hlcTimestamp = nil
                    remoteForDiff.hlcTimestamp = nil
                }
                // Normalize sub-second date precision to whole seconds (matching ISO-8601 JSON encoding)
                // so sub-second rounding differences never trigger spurious CloudKit push-back loops.
                func truncSec(_ d: Date) -> Date { Date(timeIntervalSince1970: floor(d.timeIntervalSince1970)) }
                resolvedForDiff.discoveredAt = truncSec(resolvedForDiff.discoveredAt)
                remoteForDiff.discoveredAt = truncSec(remoteForDiff.discoveredAt)
                resolvedForDiff.updatedAt = truncSec(resolvedForDiff.updatedAt)
                remoteForDiff.updatedAt = truncSec(remoteForDiff.updatedAt)
                resolvedForDiff.deletedAt = resolvedForDiff.deletedAt.map(truncSec)
                remoteForDiff.deletedAt = remoteForDiff.deletedAt.map(truncSec)
                needsPushBack = (resolvedForDiff != remoteForDiff)
            } else {
                resolved = remote
                needsPushBack = false
            }
            try upsertDealSync(resolved, manageTransaction: true, markSyncDirty: needsPushBack)
            return resolved
        }
    }

    /// Physically purges already-synced tombstones older than `cutoff` to keep local SQLite compact.
    @discardableResult
    public func purgeSyncedTombstones(olderThan cutoff: Date) throws -> Int {
        try queue.sync {
            let sql = "DELETE FROM deals WHERE is_deleted = 1 AND sync_dirty = 0 AND COALESCE(deleted_at, updated_at) < ?1;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { throw lastError() }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_double(stmt, 1, cutoff.timeIntervalSince1970)
            guard sqlite3_step(stmt) == SQLITE_DONE else { throw lastError() }
            return Int(sqlite3_changes(db))
        }
    }

    /// Loads a single deal by UUID (including soft-deleted tombstones) for CloudKit sync operations.
    public func loadDeal(id: UUID) -> DealItem? {
        queue.sync {
            loadDealByIDSync(id.uuidString)
        }
    }

    /// Saves archived CloudKit `CKRecord` system fields (`recordChangeTag`, etc.) for accurate conflict detection.
    public func saveCloudKitSystemFields(_ data: Data?, for dealID: UUID) throws {
        try queue.sync {
            let sql = "UPDATE deals SET ck_system_fields = ?1 WHERE id = ?2;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { throw lastError() }
            defer { sqlite3_finalize(stmt) }
            if let data {
                bindBlob(stmt, index: 1, data: data)
            } else {
                sqlite3_bind_null(stmt, 1)
            }
            bindText(stmt, index: 2, value: dealID.uuidString)
            guard sqlite3_step(stmt) == SQLITE_DONE else { throw lastError() }
        }
    }

    /// Loads archived CloudKit `CKRecord` system fields for a deal, if previously synced.
    public func loadCloudKitSystemFields(for dealID: UUID) -> Data? {
        queue.sync {
            let sql = "SELECT ck_system_fields FROM deals WHERE id = ?1 LIMIT 1;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, index: 1, value: dealID.uuidString)
            guard sqlite3_step(stmt) == SQLITE_ROW, let bytes = sqlite3_column_blob(stmt, 0) else {
                return nil
            }
            let count = Int(sqlite3_column_bytes(stmt, 0))
            return Data(bytes: bytes, count: count)
        }
    }

    /// Saves the last CloudKit-synced `imageManifestJSON` bytes for a deal so unchanged assets are not re-uploaded.
    public func saveSyncedImageManifest(_ data: Data?, for dealID: UUID) throws {
        try queue.sync {
            let sql = "UPDATE deals SET ck_image_manifest = ?1 WHERE id = ?2;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { throw lastError() }
            defer { sqlite3_finalize(stmt) }
            if let data {
                bindBlob(stmt, index: 1, data: data)
            } else {
                sqlite3_bind_null(stmt, 1)
            }
            bindText(stmt, index: 2, value: dealID.uuidString)
            guard sqlite3_step(stmt) == SQLITE_DONE else { throw lastError() }
        }
    }

    /// Loads the last CloudKit-synced `imageManifestJSON` bytes for a deal, if any.
    public func loadSyncedImageManifest(for dealID: UUID) -> Data? {
        queue.sync {
            let sql = "SELECT ck_image_manifest FROM deals WHERE id = ?1 LIMIT 1;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, index: 1, value: dealID.uuidString)
            guard sqlite3_step(stmt) == SQLITE_ROW, let bytes = sqlite3_column_blob(stmt, 0) else {
                return nil
            }
            let count = Int(sqlite3_column_bytes(stmt, 0))
            return Data(bytes: bytes, count: count)
        }
    }

    // MARK: - Durable Remote Inbox Outbox

    /// Persists an outbound `RemoteInboxTask` payload so iPhone -> Mac offloads survive offline periods and app termination.
    public func saveOutboundInboxTaskPayload(id: UUID, createdAt: Date, payload: Data) throws {
        try queue.sync {
            let sql = """
            INSERT INTO remote_inbox_outbox (id, created_at, payload)
            VALUES (?1, ?2, ?3)
            ON CONFLICT(id) DO UPDATE SET
                created_at = excluded.created_at,
                payload = excluded.payload;
            """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { throw lastError() }
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, index: 1, value: id.uuidString)
            sqlite3_bind_double(stmt, 2, createdAt.timeIntervalSince1970)
            bindBlob(stmt, index: 3, data: payload)
            guard sqlite3_step(stmt) == SQLITE_DONE else { throw lastError() }
        }
    }

    /// Loads all pending outbound inbox task payloads ordered oldest-first.
    public func loadOutboundInboxTaskPayloads() throws -> [(id: UUID, payload: Data)] {
        try queue.sync {
            let sql = "SELECT id, payload FROM remote_inbox_outbox ORDER BY created_at ASC;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { throw lastError() }
            defer { sqlite3_finalize(stmt) }
            var results: [(id: UUID, payload: Data)] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                guard let idStr = sqlite3_column_text(stmt, 0),
                      let uuid = UUID(uuidString: String(cString: idStr)),
                      let bytes = sqlite3_column_blob(stmt, 1) else {
                    continue
                }
                let count = Int(sqlite3_column_bytes(stmt, 1))
                results.append((uuid, Data(bytes: bytes, count: count)))
            }
            return results
        }
    }

    /// Loads a single outbound inbox task payload by UUID.
    public func loadOutboundInboxTaskPayload(id: UUID) -> Data? {
        queue.sync {
            let sql = "SELECT payload FROM remote_inbox_outbox WHERE id = ?1 LIMIT 1;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, index: 1, value: id.uuidString)
            guard sqlite3_step(stmt) == SQLITE_ROW, let bytes = sqlite3_column_blob(stmt, 0) else {
                return nil
            }
            let count = Int(sqlite3_column_bytes(stmt, 0))
            return Data(bytes: bytes, count: count)
        }
    }

    /// Removes an outbound inbox task once CloudKit confirms upload.
    public func deleteOutboundInboxTask(id: UUID) throws {
        try queue.sync {
            let sql = "DELETE FROM remote_inbox_outbox WHERE id = ?1;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { throw lastError() }
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, index: 1, value: id.uuidString)
            guard sqlite3_step(stmt) == SQLITE_DONE else { throw lastError() }
        }
    }

    /// Removes unreferenced files in `attachmentsDirectoryURL` that are no longer referenced by any live deal,
    /// unsynced tombstone, or caller-supplied `extraReferencedPaths`. Skips recently created files to avoid races.
    @discardableResult
    public func purgeOrphanedAttachments(
        extraReferencedPaths: Set<String> = [],
        minAgeSeconds: TimeInterval = 300
    ) -> Int {
        let referencedNames: Set<String> = queue.sync {
            var names = Set<String>()
            for path in extraReferencedPaths {
                names.insert(URL(fileURLWithPath: path).lastPathComponent)
            }
            let allDeals = (try? loadAllDealsSync(includeDeleted: true)) ?? []
            for deal in allDeals {
                for path in deal.imageFilePaths {
                    names.insert(URL(fileURLWithPath: path).lastPathComponent)
                }
                for entry in deal.actionEntries {
                    if let path = entry.imagePath {
                        names.insert(URL(fileURLWithPath: path).lastPathComponent)
                    }
                }
            }
            return names
        }

        let dir = attachmentsDirectoryURL
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.creationDateKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return 0
        }

        let now = Date()
        var removed = 0
        for fileURL in urls {
            guard !referencedNames.contains(fileURL.lastPathComponent) else { continue }
            if minAgeSeconds > 0,
               let values = try? fileURL.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey]),
               let fileDate = values.contentModificationDate ?? values.creationDate,
               now.timeIntervalSince(fileDate) < minAgeSeconds {
                continue
            }
            if (try? FileManager.default.removeItem(at: fileURL)) != nil {
                removed += 1
            }
        }
        return removed
    }

    /// Saves/loads serialized `CKSyncEngine.State` bytes in `kv_store`.
    public func saveSyncEngineState(_ data: Data) throws {
        try saveKV(key: "ck_sync_engine_state", value: data)
    }

    public func loadSyncEngineState() -> Data? {
        loadKV(key: "ck_sync_engine_state")
    }

    private func loadDealByIDSync(_ idString: String) -> DealItem? {
        let sql = "SELECT payload FROM deals WHERE id = ?1 LIMIT 1;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: idString)
        guard sqlite3_step(stmt) == SQLITE_ROW, let bytes = sqlite3_column_blob(stmt, 0) else {
            return nil
        }
        let count = Int(sqlite3_column_bytes(stmt, 0))
        return try? decoder.decode(DealItem.self, from: Data(bytes: bytes, count: count))
    }

    public func deleteExpiredDeals() throws -> Int {
        try queue.sync {
            try execute("BEGIN IMMEDIATE;")
            do {
                let now = Date()
                let sql = "SELECT id FROM deals WHERE status = 'expired' AND is_deleted = 0;"
                var stmt: OpaquePointer?
                guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { throw lastError() }
                var expiredIDs: [String] = []
                while sqlite3_step(stmt) == SQLITE_ROW {
                    if let cStr = sqlite3_column_text(stmt, 0) {
                        expiredIDs.append(String(cString: cStr))
                    }
                }
                sqlite3_finalize(stmt)

                for dealID in expiredIDs {
                    if var existing = loadDealByIDSync(dealID) {
                        existing.isDeleted = true
                        existing.deletedAt = now
                        existing.updatedAt = max(existing.updatedAt, now)
                        try upsertDealSync(existing, manageTransaction: false, markSyncDirty: true)
                    }
                }
                try execute("COMMIT;")
                return expiredIDs.count
            } catch {
                try? execute("ROLLBACK;")
                throw error
            }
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

    public func saveLastTransactionRowID(_ rowID: Int64) throws {
        try saveKV(key: "last_txn_rowid", value: Data("\(rowID)".utf8))
    }

    public func loadLastTransactionRowID() -> Int64? {
        guard let data = loadKV(key: "last_txn_rowid"),
              let str = String(data: data, encoding: .utf8) else {
            return nil
        }
        return Int64(str)
    }

    // MARK: - Local-Only Wallet Cards & Transaction Auto-Progress Persistence

    public func upsertUserCard(_ card: UserCard) throws {
        try queue.sync {
            let data = try encoder.encode(card)
            let sql = """
            INSERT INTO user_cards (id, issuer_name, card_last4, card_kind, network, product_name, is_active, payload)
            VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8)
            ON CONFLICT(id) DO UPDATE SET
                issuer_name = excluded.issuer_name,
                card_last4 = excluded.card_last4,
                card_kind = excluded.card_kind,
                network = excluded.network,
                product_name = excluded.product_name,
                is_active = excluded.is_active,
                payload = excluded.payload;
            """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { throw lastError() }
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, index: 1, value: card.id.uuidString)
            bindText(stmt, index: 2, value: card.issuerName)
            bindText(stmt, index: 3, value: card.cardLast4)
            bindText(stmt, index: 4, value: card.cardKind.rawValue)
            bindOptionalText(stmt, index: 5, value: card.network)
            bindText(stmt, index: 6, value: card.productName)
            sqlite3_bind_int(stmt, 7, card.isActive ? 1 : 0)
            bindBlob(stmt, index: 8, data: data)
            guard sqlite3_step(stmt) == SQLITE_DONE else { throw lastError() }
        }
    }

    public func loadUserCards(activeOnly: Bool = false) throws -> [UserCard] {
        try queue.sync {
            let sql = activeOnly
                ? "SELECT payload FROM user_cards WHERE is_active = 1 ORDER BY issuer_name ASC, card_last4 ASC;"
                : "SELECT payload FROM user_cards ORDER BY issuer_name ASC, card_last4 ASC;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { throw lastError() }
            defer { sqlite3_finalize(stmt) }
            var items: [UserCard] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                if let bytes = sqlite3_column_blob(stmt, 0) {
                    let data = Data(bytes: bytes, count: Int(sqlite3_column_bytes(stmt, 0)))
                    if let decoded = try? decoder.decode(UserCard.self, from: data) {
                        items.append(decoded)
                    }
                }
            }
            return items
        }
    }

    public func deleteUserCard(id: UUID) throws {
        try queue.sync {
            let sql = "DELETE FROM user_cards WHERE id = ?1;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { throw lastError() }
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, index: 1, value: id.uuidString)
            guard sqlite3_step(stmt) == SQLITE_DONE else { throw lastError() }
        }
    }

    /// Persists a locally extracted `TransactionEvent` idempotently (ignores duplicate `source_message_id`).
    @discardableResult
    public func insertTransactionEventIfNew(_ event: TransactionEvent) throws -> Bool {
        try queue.sync {
            let data = try encoder.encode(event)
            let sql = """
            INSERT OR IGNORE INTO transaction_events (
                id, issuer_name, card_last4, transaction_time, amount, currency,
                direction, channel, source_message_id, dedup_hash, payload
            )
            VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11);
            """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { throw lastError() }
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, index: 1, value: event.id.uuidString)
            bindText(stmt, index: 2, value: event.issuerName)
            bindOptionalText(stmt, index: 3, value: event.cardLast4)
            sqlite3_bind_double(stmt, 4, event.transactionTime.timeIntervalSince1970)
            sqlite3_bind_double(stmt, 5, event.amount)
            bindText(stmt, index: 6, value: event.currency)
            bindText(stmt, index: 7, value: event.direction.rawValue)
            bindText(stmt, index: 8, value: event.channel.rawValue)
            bindText(stmt, index: 9, value: event.sourceMessageID)
            bindText(stmt, index: 10, value: event.dedupHash)
            bindBlob(stmt, index: 11, data: data)
            guard sqlite3_step(stmt) == SQLITE_DONE else { throw lastError() }
            return sqlite3_changes(db) > 0
        }
    }

    public func loadRecentTransactionEvents(limit: Int = 200) throws -> [TransactionEvent] {
        try queue.sync {
            let sql = "SELECT payload FROM transaction_events ORDER BY transaction_time DESC LIMIT ?1;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { throw lastError() }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_int(stmt, 1, Int32(limit))
            var items: [TransactionEvent] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                if let bytes = sqlite3_column_blob(stmt, 0) {
                    let data = Data(bytes: bytes, count: Int(sqlite3_column_bytes(stmt, 0)))
                    if let decoded = try? decoder.decode(TransactionEvent.self, from: data) {
                        items.append(decoded)
                    }
                }
            }
            return items
        }
    }

    public func upsertTransactionMatch(_ record: TransactionMatchRecord) throws {
        try queue.sync {
            let data = try encoder.encode(record)
            let sql = """
            INSERT INTO transaction_matches (id, transaction_id, deal_id, period_key, delta_value, status, matched_at, payload)
            VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8)
            ON CONFLICT(transaction_id, deal_id, period_key) DO UPDATE SET
                status = excluded.status,
                delta_value = excluded.delta_value,
                matched_at = excluded.matched_at,
                payload = excluded.payload;
            """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { throw lastError() }
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, index: 1, value: record.id.uuidString)
            bindText(stmt, index: 2, value: record.transactionID.uuidString)
            bindText(stmt, index: 3, value: record.dealID.uuidString)
            bindText(stmt, index: 4, value: record.periodKey)
            sqlite3_bind_double(stmt, 5, record.deltaValue)
            bindText(stmt, index: 6, value: record.status.rawValue)
            sqlite3_bind_double(stmt, 7, record.matchedAt.timeIntervalSince1970)
            bindBlob(stmt, index: 8, data: data)
            guard sqlite3_step(stmt) == SQLITE_DONE else { throw lastError() }
        }
    }

    public func loadTransactionMatches(forDealID dealID: UUID? = nil) throws -> [TransactionMatchRecord] {
        try queue.sync {
            let sql = dealID == nil
                ? "SELECT payload FROM transaction_matches ORDER BY matched_at DESC;"
                : "SELECT payload FROM transaction_matches WHERE deal_id = ?1 ORDER BY matched_at DESC;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { throw lastError() }
            defer { sqlite3_finalize(stmt) }
            if let dealID {
                bindText(stmt, index: 1, value: dealID.uuidString)
            }
            var items: [TransactionMatchRecord] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                if let bytes = sqlite3_column_blob(stmt, 0) {
                    let data = Data(bytes: bytes, count: Int(sqlite3_column_bytes(stmt, 0)))
                    if let decoded = try? decoder.decode(TransactionMatchRecord.self, from: data) {
                        items.append(decoded)
                    }
                }
            }
            return items
        }
    }

    public func resetAllData() throws {
        try queue.sync {
            try execute("BEGIN IMMEDIATE;")
            do {
                try execute("DELETE FROM deals_fts;")
                try execute("DELETE FROM deal_action_entries;")
                try execute("DELETE FROM deal_progress_entries;")
                try execute("DELETE FROM deal_campaign_cycles;")
                try execute("DELETE FROM deals;")
                try execute("DELETE FROM scan_logs;")
                try execute("DELETE FROM remote_inbox_outbox;")
                try execute("DELETE FROM transaction_matches;")
                try execute("DELETE FROM transaction_events;")
                try execute("DELETE FROM user_cards;")
                try execute("DELETE FROM kv_store WHERE key IN ('last_message_rowid', 'last_txn_rowid');")
                try execute("COMMIT;")
            } catch {
                try? execute("ROLLBACK;")
                throw error
            }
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
                if !c.completedCycles.isEmpty {
                    let earnedTotal = c.totalRecordedEarningsCNY
                    let earnedSuffix = earnedTotal > 0 ? String(format: "，累计收益 ¥%.2f", earnedTotal) : ""
                    lines.append("- **历史周期**: 已归档 \(c.completedCycles.count) 期\(earnedSuffix)")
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
