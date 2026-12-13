import Foundation
import GRDB

public enum DealRepositoryError: Error, LocalizedError, Equatable {
    case dealNotFound(UUID)
    case eventNotFound(UUID)
    case matchNotFound(UUID)
    case notACampaign(UUID)

    public var errorDescription: String? {
        switch self {
        case .dealNotFound(let id): "Deal not found: \(id.uuidString)"
        case .eventNotFound(let id): "Progress event not found: \(id.uuidString)"
        case .matchNotFound(let id): "Transaction match not found: \(id.uuidString)"
        case .notACampaign(let id): "Deal is not a campaign: \(id.uuidString)"
        }
    }
}

/// Single cross-platform persistence chokepoint (`actor`) for macOS and iOS.
/// Owns all GRDB writes, transactional HLC ticking, CRDT progress ledger mutations,
/// durable outbox persistence, local wallet/transaction tables, AI calibration feedback,
/// and post-commit `AsyncStream<RepositoryChange>` fan-out.
public actor DealRepository {
    public nonisolated let container: DatabaseContainer
    public nonisolated let dbPool: DatabasePool
    public nonisolated let attachments: AttachmentStore
    public nonisolated let nodeID: String

    private let continuationsLock = NSLock()
    private nonisolated(unsafe) var changeContinuations: [UUID: AsyncStream<RepositoryChange>.Continuation] = [:]

    private static let hlcLastKey = "hlc_last"
    private static let nodeIDKey = "sync_node_id"
    private static let settingsKey = "app_settings"
    private static let lastMessageRowIDKey = "last_message_rowid"
    private static let lastTransactionRowIDKey = "last_transaction_rowid"
    internal static let syncEngineStateKey = "ck_sync_engine_state"

    public nonisolated var databaseURL: URL { container.databaseURL }
    public nonisolated var attachmentsDirectoryURL: URL { container.attachmentsDirectoryURL }

    public nonisolated var fileSizeBytes: Int64 {
        let fm = FileManager.default
        let base = (try? fm.attributesOfItem(atPath: databaseURL.path)[.size] as? NSNumber)?.int64Value ?? 0
        let wal = (try? fm.attributesOfItem(atPath: databaseURL.path + "-wal")[.size] as? NSNumber)?.int64Value ?? 0
        return base + wal
    }

    public init(container: DatabaseContainer) throws {
        self.container = container
        self.dbPool = container.dbPool
        self.attachments = container.attachments
        self.nodeID = try Self.loadOrCreateNodeID(in: container.dbPool)
    }

    public init(databaseURL: URL? = nil, attachmentsDirectoryURL: URL? = nil) throws {
        let container = try DatabaseContainer(
            databaseURL: databaseURL,
            attachmentsDirectoryURL: attachmentsDirectoryURL
        )
        try self.init(container: container)
    }

    // MARK: - Post-Commit Change Stream (Synchronous Zero-Race Registration)

    public nonisolated func changes() -> AsyncStream<RepositoryChange> {
        let token = UUID()
        return AsyncStream(bufferingPolicy: .bufferingNewest(256)) { continuation in
            continuationsLock.withLock {
                changeContinuations[token] = continuation
            }
            continuation.onTermination = { [weak self] _ in
                self?.removeContinuation(token)
            }
        }
    }

    private nonisolated func removeContinuation(_ token: UUID) {
        continuationsLock.withLock {
            _ = changeContinuations.removeValue(forKey: token)
        }
    }

    internal nonisolated func broadcast(_ change: RepositoryChange) {
        let active = continuationsLock.withLock { Array(changeContinuations.values) }
        for continuation in active {
            continuation.yield(change)
        }
    }

    // MARK: - Transactional HLC Helpers

    private static func loadOrCreateNodeID(in pool: DatabasePool) throws -> String {
        try pool.write { db in
            if let existing = try KVStoreRow.filter(KVStoreRow.CodingKeys.key == nodeIDKey).fetchOne(db),
               let str = String(data: existing.value, encoding: .utf8),
               !str.isEmpty {
                return str
            }
            let generated = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(8)).lowercased()
            try KVStoreRow(key: nodeIDKey, value: Data(generated.utf8)).save(db)
            return generated
        }
    }

    internal static func tickHLC(
        in db: Database,
        nodeID: String,
        remoteHint: HybridLogicalClock? = nil,
        now: Date = Date()
    ) throws -> HybridLogicalClock {
        let stored: HybridLogicalClock? = try KVStoreRow
            .filter(KVStoreRow.CodingKeys.key == hlcLastKey)
            .fetchOne(db)
            .flatMap { String(data: $0.value, encoding: .utf8) }
            .flatMap(HybridLogicalClock.parse)

        let next: HybridLogicalClock
        if let remoteHint {
            next = HybridLogicalClock.receive(local: stored, remote: remoteHint, now: now, nodeID: nodeID)
        } else {
            next = HybridLogicalClock.tick(previous: stored, now: now, nodeID: nodeID)
        }
        try KVStoreRow(key: hlcLastKey, value: Data(next.encodedString.utf8), updatedAt: now).save(db)
        return next
    }

    /// Reads the latest persisted HLC clock (useful for concurrency & rollback tests).
    public func currentHLC() async throws -> HybridLogicalClock? {
        try await dbPool.read { db in
            try KVStoreRow
                .filter(KVStoreRow.CodingKeys.key == Self.hlcLastKey)
                .fetchOne(db)
                .flatMap { String(data: $0.value, encoding: .utf8) }
                .flatMap(HybridLogicalClock.parse)
        }
    }

    // MARK: - Reads, Search & Export

    public func loadAllDeals(includeDeleted: Bool = false) async throws -> [DealItem] {
        let attachments = self.attachments
        return try await dbPool.read { db in
            let rows: [DealRow]
            if includeDeleted {
                rows = try DealRow.order(DealRow.CodingKeys.discoveredAt.desc).fetchAll(db)
            } else {
                rows = try DealRow
                    .filter(DealRow.CodingKeys.isDeleted == false)
                    .order(DealRow.CodingKeys.discoveredAt.desc)
                    .fetchAll(db)
            }
            return try DealRelationalMapper.hydrateDeals(rows: rows, in: db, attachments: attachments)
        }
    }

    public func loadDeal(id: UUID) async -> DealItem? {
        let attachments = self.attachments
        return try? await dbPool.read { db in
            try DealRelationalMapper.hydrateDeal(id: id, in: db, attachments: attachments)
        }
    }

    /// Loads ALL known `source_message_id`s and `content_hash`es across active deals, soft-deleted deal tombstones,
    /// and merged `associated_sources` so merged or user-deleted deals are never re-analyzed or resurrected.
    public func loadDealDeduplicationKeys() async -> (messageIDs: Set<String>, contentHashes: Set<String>) {
        (try? await dbPool.read { db in
            let msgIDs = try String.fetchAll(
                db,
                sql: """
                SELECT source_message_id FROM deals WHERE source_message_id IS NOT NULL
                UNION
                SELECT source_message_id FROM associated_sources WHERE source_message_id IS NOT NULL
                """
            )
            let hashes = try String.fetchAll(
                db,
                sql: """
                SELECT content_hash FROM deals WHERE content_hash != ''
                UNION
                SELECT content_hash FROM associated_sources WHERE content_hash != ''
                """
            )
            return (Set(msgIDs), Set(hashes))
        }) ?? ([], [])
    }

    public func hasDealMatching(sourceMessageID: String?, contentHash: String) async -> Bool {
        (try? await dbPool.read { db in
            if let sourceMessageID, !sourceMessageID.isEmpty {
                let exists = try Bool.fetchOne(
                    db,
                    sql: """
                    SELECT EXISTS(
                        SELECT 1 FROM deals WHERE source_message_id = ?
                        UNION ALL
                        SELECT 1 FROM associated_sources WHERE source_message_id = ?
                    )
                    """,
                    arguments: [sourceMessageID, sourceMessageID]
                ) ?? false
                if exists { return true }
            }
            if !contentHash.isEmpty {
                let exists = try Bool.fetchOne(
                    db,
                    sql: """
                    SELECT EXISTS(
                        SELECT 1 FROM deals WHERE content_hash = ?
                        UNION ALL
                        SELECT 1 FROM associated_sources WHERE content_hash = ?
                    )
                    """,
                    arguments: [contentHash, contentHash]
                ) ?? false
                if exists { return true }
            }
            return false
        }) ?? false
    }

    public func loadExpiredDealIDs(now: Date = Date()) async throws -> [UUID] {
        try await dbPool.read { db in
            let expiredExpr = DealExpirationSQL.isEffectivelyExpiredSQL(nowExpr: ":now")
            let ids = try String.fetchAll(
                db,
                sql: """
                SELECT d.id
                FROM deals d
                LEFT JOIN campaign_rules cr ON cr.deal_id = d.id
                WHERE d.is_deleted = 0 AND \(expiredExpr)
                """,
                arguments: ["now": now.timeIntervalSince1970]
            )
            return ids.compactMap(UUID.init(uuidString:))
        }
    }

    public func searchDealIDs(query: String) async -> Set<UUID> {
        (try? await dbPool.read { db in
            let strings = try SchemaMigrations.searchActiveDealIDs(in: db, query: query)
            return Set(strings.compactMap(UUID.init(uuidString:)))
        }) ?? []
    }

    public nonisolated func searchDealIDsSync(query: String) -> Set<UUID> {
        (try? dbPool.read { db in
            let strings = try SchemaMigrations.searchActiveDealIDs(in: db, query: query)
            return Set(strings.compactMap(UUID.init(uuidString:)))
        }) ?? []
    }

    public nonisolated func exportDealsJSON(_ deals: [DealItem]) throws -> Data {
        let prettyEncoder = JSONEncoder()
        prettyEncoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        prettyEncoder.dateEncodingStrategy = .iso8601
        return try prettyEncoder.encode(deals)
    }

    public nonisolated func exportDealsMarkdown(_ deals: [DealItem]) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm"

        var lines: [String] = ["# DealRadar 优惠归档导出", ""]
        for deal in deals {
            lines.append("## [\(deal.offerKind.displayName)] \(deal.issuerName) · \(deal.title)")
            lines.append("- **状态**: \(deal.isEffectivelyExpired() ? "已过期" : deal.lifecycle.displayName) | **所属**: \(deal.domain.displayName)")
            if deal.offerKind == .campaign, let c = deal.campaign {
                lines.append("- **活动进度**: \(deal.lifecycle.displayName) · \(deal.campaignProgressSummaryText)（\(c.recurrence.displayName)）")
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
                lines.append("- **使用方式**:")
                for entry in deal.actionEntries {
                    lines.append("  - \(entry.label): `\(entry.value)`")
                }
            }
            lines.append("")
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - Settings, Cursors & Reset

    public nonisolated func loadSettingsSync() -> AppSettings {
        guard let data = try? dbPool.read({ db in
            try Data.fetchOne(db, sql: "SELECT value FROM kv_store WHERE key = ?", arguments: [Self.settingsKey])
        }),
        let decoded = try? JSONDecoder().decode(AppSettings.self, from: data) else {
            return AppSettings()
        }
        return decoded
    }

    public func loadSettings() async -> AppSettings {
        loadSettingsSync()
    }

    public func saveSettings(_ settings: AppSettings) async throws {
        let data = try JSONEncoder().encode(settings)
        try await saveKV(key: Self.settingsKey, value: data)
        broadcast(.settingsChanged(settings))
    }

    public func loadLastMessageRowID() async -> Int64? {
        guard let data = await loadKV(key: Self.lastMessageRowIDKey),
              let str = String(data: data, encoding: .utf8) else { return nil }
        return Int64(str)
    }

    public func saveLastMessageRowID(_ rowID: Int64) async throws {
        try await saveKV(key: Self.lastMessageRowIDKey, value: Data(String(rowID).utf8))
    }

    public func loadLastTransactionRowID() async -> Int64? {
        guard let data = await loadKV(key: Self.lastTransactionRowIDKey),
              let str = String(data: data, encoding: .utf8) else { return nil }
        return Int64(str)
    }

    public func saveLastTransactionRowID(_ rowID: Int64) async throws {
        try await saveKV(key: Self.lastTransactionRowIDKey, value: Data(String(rowID).utf8))
    }

    public func resetAllData() async throws {
        let clearedMileageIDs: [UUID] = try await dbPool.write { db in
            let mileageIDs = try String.fetchAll(db, sql: "SELECT id FROM mileage_accounts")
                .compactMap(UUID.init(uuidString:))
            try db.execute(sql: """
            DELETE FROM mileage_sync_state;
            DELETE FROM mileage_events;
            DELETE FROM mileage_expiry_batches;
            DELETE FROM mileage_accounts;
            DELETE FROM wechat_sync_cursors;
            DELETE FROM wechat_sync_state;
            DELETE FROM scan_log_attachments;
            DELETE FROM scan_logs;
            DELETE FROM ai_feedback_records;
            DELETE FROM cascade_disagreements;
            DELETE FROM transaction_matches;
            DELETE FROM transaction_events;
            DELETE FROM user_cards;
            DELETE FROM outbox_task_attachments;
            DELETE FROM outbox_tasks;
            DELETE FROM deal_sync_state;
            DELETE FROM deal_attachments;
            DELETE FROM deal_links;
            DELETE FROM associated_sources;
            DELETE FROM action_entries;
            DELETE FROM campaign_progress_events;
            DELETE FROM campaign_cycles;
            DELETE FROM campaign_tiers;
            DELETE FROM campaign_rules;
            DELETE FROM deals;
            DELETE FROM attachments;
            DELETE FROM kv_store WHERE key IN ('last_message_rowid', 'last_transaction_rowid', 'ck_sync_engine_state', 'wechat_config_local_backup')
               OR key LIKE 'mileage_sms_seen:%';
            """)
            return mileageIDs
        }
        _ = try? await attachments.runGarbageCollection(graceInterval: 0)
        broadcast(.dealsSoftDeleted(ids: [], origin: .maintenance))
        broadcast(.mileageAccountsChanged(ids: clearedMileageIDs, origin: .maintenance))
        broadcast(.scanLogsChanged)
        broadcast(.transactionsChanged)
        broadcast(.walletChanged)
    }

    internal func saveKV(key: String, value: Data) async throws {
        try await dbPool.write { db in
            try KVStoreRow(key: key, value: value, updatedAt: Date()).save(db)
        }
    }

    internal func loadKV(key: String) async -> Data? {
        try? await dbPool.read { db in
            try Data.fetchOne(db, sql: "SELECT value FROM kv_store WHERE key = ?", arguments: [key])
        }
    }
}
