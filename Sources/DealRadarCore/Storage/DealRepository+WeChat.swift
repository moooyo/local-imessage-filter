import Foundation
import GRDB

public enum WeChatConfigMergeService {
    /// Deterministic LWW merge between local and remote `WeChatSyncConfig` (keys + monitored targets).
    /// When the winning side has an empty key while the peer has a valid key, preserves the non-empty key
    /// so partially initialized devices never wipe synced credentials.
    public static func merge(local: WeChatSyncConfig, remote: WeChatSyncConfig) -> WeChatSyncConfig {
        let localConfigured = local.hasValidDBKey || !local.monitoredTargets.isEmpty
        let remoteConfigured = remote.hasValidDBKey || !remote.monitoredTargets.isEmpty

        let remoteWins: Bool
        if remoteConfigured != localConfigured {
            // A configured peer always beats an unconfigured/freshly initialized device (even if local only set a path).
            remoteWins = remoteConfigured
        } else {
            let localHLC = local.hlcTimestamp.flatMap(HybridLogicalClock.parse)
            let remoteHLC = remote.hlcTimestamp.flatMap(HybridLogicalClock.parse)
            if let lh = localHLC, let rh = remoteHLC, lh != rh {
                remoteWins = rh > lh
            } else if remote.updatedAt != local.updatedAt {
                remoteWins = remote.updatedAt > local.updatedAt
            } else {
                remoteWins = remote.monitoredTargets.count > local.monitoredTargets.count
            }
        }

        var merged = remoteWins ? remote : local
        let loser = remoteWins ? local : remote
        if merged.dbKeyHex.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !loser.dbKeyHex.isEmpty {
            merged.dbKeyHex = loser.dbKeyHex
        }
        if merged.imageV2Key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !loser.imageV2Key.isEmpty {
            merged.imageV2Key = loser.imageV2Key
        }
        if merged.imageXorKeyHex.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !loser.imageXorKeyHex.isEmpty {
            merged.imageXorKeyHex = loser.imageXorKeyHex
        }
        if merged.monitoredTargets.isEmpty && !loser.monitoredTargets.isEmpty {
            merged.monitoredTargets = loser.monitoredTargets
        }
        // Keep machine-local custom data directory path local to each Mac.
        if !local.customDataDirectoryPath.isEmpty {
            merged.customDataDirectoryPath = local.customDataDirectoryPath
        }
        merged.monitoredTargets = merged.monitoredTargets.sorted { $0.username < $1.username }
        return merged
    }
}

extension DealRepository {
    private static let weChatSyncSingletonID = "singleton"
    private static let weChatConfigKVKey = "wechat_config_local_backup"

    // MARK: - Persistent Per-Talker Cursors (Zero-Gap Recovery)

    public func loadWeChatCursors(accountID: String) async throws -> [String: WeChatSyncCursor] {
        try await dbPool.read { db in
            let rows = try Row.fetchAll(
                db,
                sql: "SELECT account_id, talker, last_sort_seq, last_create_time, last_server_id, updated_at FROM wechat_sync_cursors WHERE account_id = ?",
                arguments: [accountID]
            )
            var out: [String: WeChatSyncCursor] = [:]
            for row in rows {
                guard let talker: String = row["talker"] else { continue }
                out[talker] = WeChatSyncCursor(
                    accountID: row["account_id"] ?? accountID,
                    talker: talker,
                    lastSortSeq: row["last_sort_seq"] ?? 0,
                    lastCreateTime: row["last_create_time"] ?? 0,
                    lastServerID: row["last_server_id"] ?? 0,
                    updatedAt: Date(timeIntervalSince1970: row["updated_at"] ?? 0)
                )
            }
            return out
        }
    }

    /// Monotonically advances a talker's sync watermark (never regresses `last_sort_seq` or `last_create_time`).
    public func advanceWeChatCursor(_ cursor: WeChatSyncCursor) async throws {
        try await dbPool.write { db in
            try db.execute(
                sql: """
                INSERT INTO wechat_sync_cursors (account_id, talker, last_sort_seq, last_create_time, last_server_id, updated_at)
                VALUES (?, ?, ?, ?, ?, ?)
                ON CONFLICT(account_id, talker) DO UPDATE SET
                    last_sort_seq    = MAX(wechat_sync_cursors.last_sort_seq, excluded.last_sort_seq),
                    last_create_time = MAX(wechat_sync_cursors.last_create_time, excluded.last_create_time),
                    last_server_id   = MAX(wechat_sync_cursors.last_server_id, excluded.last_server_id),
                    updated_at       = excluded.updated_at
                """,
                arguments: [
                    cursor.accountID,
                    cursor.talker,
                    cursor.lastSortSeq,
                    cursor.lastCreateTime,
                    cursor.lastServerID,
                    cursor.updatedAt.timeIntervalSince1970
                ]
            )
        }
    }

    public func advanceWeChatCursors(_ cursors: [WeChatSyncCursor]) async throws {
        guard !cursors.isEmpty else { return }
        try await dbPool.write { db in
            for cursor in cursors {
                try db.execute(
                    sql: """
                    INSERT INTO wechat_sync_cursors (account_id, talker, last_sort_seq, last_create_time, last_server_id, updated_at)
                    VALUES (?, ?, ?, ?, ?, ?)
                    ON CONFLICT(account_id, talker) DO UPDATE SET
                        last_sort_seq    = MAX(wechat_sync_cursors.last_sort_seq, excluded.last_sort_seq),
                        last_create_time = MAX(wechat_sync_cursors.last_create_time, excluded.last_create_time),
                        last_server_id   = MAX(wechat_sync_cursors.last_server_id, excluded.last_server_id),
                        updated_at       = excluded.updated_at
                    """,
                    arguments: [
                        cursor.accountID,
                        cursor.talker,
                        cursor.lastSortSeq,
                        cursor.lastCreateTime,
                        cursor.lastServerID,
                        cursor.updatedAt.timeIntervalSince1970
                    ]
                )
            }
        }
    }

    public func deleteWeChatCursors(accountID: String? = nil) async throws {
        try await dbPool.write { db in
            if let accountID, !accountID.isEmpty {
                try db.execute(sql: "DELETE FROM wechat_sync_cursors WHERE account_id = ?", arguments: [accountID])
            } else {
                try db.execute(sql: "DELETE FROM wechat_sync_cursors")
            }
        }
    }

    // MARK: - WeChat Config Persistence (Local Keychain + Local Backup + CloudKit E2EE Sync State)

    /// Loads `WeChatSyncConfig`, preferring local Keychain and falling back to local DB backup when needed.
    public func loadWeChatConfig(useKeychain: Bool = true) async -> WeChatSyncConfig {
        if useKeychain, let fromKeychain = KeychainService.loadWeChatConfig() {
            return fromKeychain
        }
        let fromDB: WeChatSyncConfig? = try? await dbPool.read { db in
            guard let data = try Data.fetchOne(
                db,
                sql: "SELECT value FROM kv_store WHERE key = ?",
                arguments: [Self.weChatConfigKVKey]
            ) else {
                return nil
            }
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return try? decoder.decode(WeChatSyncConfig.self, from: data)
        }
        return fromDB ?? WeChatSyncConfig()
    }

    /// Persists `WeChatSyncConfig` locally (Keychain + local DB backup) and marks CloudKit E2EE sync dirty.
    @discardableResult
    public func saveWeChatConfig(
        _ config: WeChatSyncConfig,
        markSyncDirty: Bool = true,
        origin: ChangeOrigin = .localUser,
        useKeychain: Bool = true
    ) async throws -> WeChatSyncConfig {
        let nodeID = self.nodeID
        let saved: WeChatSyncConfig = try await dbPool.write { db in
            let now = Date()
            let hlc = try Self.tickHLC(in: db, nodeID: nodeID, now: now)
            var copy = config
            copy.monitoredTargets = copy.monitoredTargets.sorted { $0.username < $1.username }
            copy.updatedAt = CampaignProgressEvent.truncateToWholeSecond(now)
            copy.hlcTimestamp = hlc.encodedString

            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(copy)
            try db.execute(
                sql: "INSERT INTO kv_store (key, value, updated_at) VALUES (?, ?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value, updated_at = excluded.updated_at",
                arguments: [Self.weChatConfigKVKey, data, now.timeIntervalSince1970]
            )
            try db.execute(
                sql: """
                INSERT INTO wechat_sync_state (id, sync_dirty, updated_at) VALUES (?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET sync_dirty = excluded.sync_dirty, updated_at = excluded.updated_at
                """,
                arguments: [Self.weChatSyncSingletonID, markSyncDirty ? 1 : 0, now.timeIntervalSince1970]
            )
            return copy
        }
        if useKeychain {
            try? KeychainService.saveWeChatConfig(saved)
        }
        broadcast(.weChatConfigChanged(origin: origin))
        return saved
    }

    public func isWeChatConfigSyncDirty() async -> Bool {
        (try? await dbPool.read { db in
            (try Int.fetchOne(
                db,
                sql: "SELECT sync_dirty FROM wechat_sync_state WHERE id = ?",
                arguments: [Self.weChatSyncSingletonID]
            ) ?? 0) != 0
        }) ?? false
    }

    public func markWeChatConfigSynced() async throws {
        try await dbPool.write { db in
            try db.execute(
                sql: "UPDATE wechat_sync_state SET sync_dirty = 0, updated_at = ? WHERE id = ?",
                arguments: [Date().timeIntervalSince1970, Self.weChatSyncSingletonID]
            )
        }
    }

    public func saveWeChatConfigCloudKitSystemFields(_ data: Data) async throws {
        try await dbPool.write { db in
            try db.execute(
                sql: """
                INSERT INTO wechat_sync_state (id, sync_dirty, ck_system_fields, updated_at)
                VALUES (?, 0, ?, ?)
                ON CONFLICT(id) DO UPDATE SET ck_system_fields = excluded.ck_system_fields, updated_at = excluded.updated_at
                """,
                arguments: [Self.weChatSyncSingletonID, data, Date().timeIntervalSince1970]
            )
        }
    }

    public func loadWeChatConfigCloudKitSystemFields() async -> Data? {
        try? await dbPool.read { db in
            try Data.fetchOne(
                db,
                sql: "SELECT ck_system_fields FROM wechat_sync_state WHERE id = ?",
                arguments: [Self.weChatSyncSingletonID]
            )
        }
    }

    /// Applies an encrypted remote CloudKit `WeChatSyncConfig` via LWW merge without looping push-backs.
    @discardableResult
    public func applyRemoteWeChatConfig(
        _ remote: WeChatSyncConfig,
        systemFields: Data? = nil,
        useKeychain: Bool = true
    ) async throws -> (merged: WeChatSyncConfig, needsPushBack: Bool) {
        let local = await loadWeChatConfig(useKeychain: useKeychain)
        let nodeID = self.nodeID
        let outcome: (merged: WeChatSyncConfig, needsPushBack: Bool) = try await dbPool.write { db in
            let now = Date()
            if let remoteHLC = remote.hlcTimestamp.flatMap(HybridLogicalClock.parse) {
                _ = try Self.tickHLC(in: db, nodeID: nodeID, remoteHint: remoteHLC, now: now)
            }
            let merged = WeChatConfigMergeService.merge(local: local, remote: remote)
            var compMerged = merged
            var compRemote = remote
            compMerged.customDataDirectoryPath = ""
            compRemote.customDataDirectoryPath = ""
            compRemote.monitoredTargets = compRemote.monitoredTargets.sorted { $0.username < $1.username }
            let needsPushBack = (compMerged != compRemote)

            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(merged)
            try db.execute(
                sql: "INSERT INTO kv_store (key, value, updated_at) VALUES (?, ?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value, updated_at = excluded.updated_at",
                arguments: [Self.weChatConfigKVKey, data, now.timeIntervalSince1970]
            )
            try db.execute(
                sql: """
                INSERT INTO wechat_sync_state (id, sync_dirty, ck_system_fields, updated_at)
                VALUES (?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET
                    sync_dirty = excluded.sync_dirty,
                    ck_system_fields = COALESCE(excluded.ck_system_fields, wechat_sync_state.ck_system_fields),
                    updated_at = excluded.updated_at
                """,
                arguments: [Self.weChatSyncSingletonID, needsPushBack ? 1 : 0, systemFields, now.timeIntervalSince1970]
            )
            return (merged, needsPushBack)
        }
        if useKeychain {
            try? KeychainService.saveWeChatConfig(outcome.merged)
        }
        broadcast(.weChatConfigChanged(origin: .remoteSync))
        return outcome
    }
}
