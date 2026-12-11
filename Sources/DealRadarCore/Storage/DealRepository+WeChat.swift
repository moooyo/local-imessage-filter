import Foundation
import GRDB

public enum WeChatConfigMergeService {
    /// Deterministic LWW merge between local and remote `WeChatSyncConfig` (keys + monitored targets).
    /// An uninitialized device (`hlcTimestamp == nil`) always yields to a configured peer, whereas a newer
    /// HLC edit (including intentionally clearing an optional image key or unchecking the last group) wins cleanly.
    public static func merge(local: WeChatSyncConfig, remote: WeChatSyncConfig) -> WeChatSyncConfig {
        let localHLC = local.hlcTimestamp.flatMap(HybridLogicalClock.parse)
        let remoteHLC = remote.hlcTimestamp.flatMap(HybridLogicalClock.parse)
        let localHasPersistedState = (localHLC != nil) && (local.hasValidDBKey || !local.monitoredTargets.isEmpty)
        let remoteHasPersistedState = (remoteHLC != nil) && (remote.hasValidDBKey || !remote.monitoredTargets.isEmpty)

        let remoteWins: Bool
        if localHLC == nil && remoteHLC != nil {
            remoteWins = true
        } else if remoteHLC == nil && localHLC != nil {
            remoteWins = false
        } else if let lh = localHLC, let rh = remoteHLC, lh != rh {
            remoteWins = rh > lh
        } else if remote.updatedAt != local.updatedAt {
            remoteWins = remote.updatedAt > local.updatedAt
        } else if remoteHasPersistedState != localHasPersistedState {
            remoteWins = remoteHasPersistedState
        } else {
            remoteWins = remote.monitoredTargets.count > local.monitoredTargets.count
        }

        var merged = remoteWins ? remote : local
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
                sql: "SELECT account_id, talker, last_sort_seq, last_create_time, last_server_id, baseline_create_time, updated_at FROM wechat_sync_cursors WHERE account_id = ?",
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
                    baselineCreateTime: row["baseline_create_time"] ?? 0,
                    updatedAt: Date(timeIntervalSince1970: row["updated_at"] ?? 0)
                )
            }
            return out
        }
    }

    /// Monotonically advances a talker's sync watermark (never regresses `last_sort_seq`, `last_create_time`, or `baseline_create_time`).
    public func advanceWeChatCursor(_ cursor: WeChatSyncCursor) async throws {
        try await advanceWeChatCursors([cursor])
    }

    public func advanceWeChatCursors(_ cursors: [WeChatSyncCursor]) async throws {
        guard !cursors.isEmpty else { return }
        try await dbPool.write { db in
            for cursor in cursors {
                try db.execute(
                    sql: """
                    INSERT INTO wechat_sync_cursors (account_id, talker, last_sort_seq, last_create_time, last_server_id, baseline_create_time, updated_at)
                    VALUES (?, ?, ?, ?, ?, ?, ?)
                    ON CONFLICT(account_id, talker) DO UPDATE SET
                        last_sort_seq        = MAX(wechat_sync_cursors.last_sort_seq, excluded.last_sort_seq),
                        last_create_time     = MAX(wechat_sync_cursors.last_create_time, excluded.last_create_time),
                        last_server_id       = MAX(wechat_sync_cursors.last_server_id, excluded.last_server_id),
                        baseline_create_time = CASE
                            WHEN wechat_sync_cursors.baseline_create_time > 0 THEN wechat_sync_cursors.baseline_create_time
                            ELSE excluded.baseline_create_time
                        END,
                        updated_at           = excluded.updated_at
                    """,
                    arguments: [
                        cursor.accountID,
                        cursor.talker,
                        cursor.lastSortSeq,
                        cursor.lastCreateTime,
                        cursor.lastServerID,
                        cursor.baselineCreateTime,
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

    /// Loads `WeChatSyncConfig`. In production (`useKeychain: true`), decryption keys live strictly in Keychain
    /// while non-secret metadata (monitored targets, local custom path) is mirrored in `kv_store` with keys stripped.
    public func loadWeChatConfig(useKeychain: Bool = true) async -> WeChatSyncConfig {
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
        if useKeychain {
            if var fromKeychain = KeychainService.loadWeChatConfig() {
                if fromKeychain.customDataDirectoryPath.isEmpty, let dbPath = fromDB?.customDataDirectoryPath, !dbPath.isEmpty {
                    fromKeychain.customDataDirectoryPath = dbPath
                }
                return fromKeychain
            }
        }
        return fromDB ?? WeChatSyncConfig()
    }

    /// Persists `WeChatSyncConfig`: when `useKeychain == true`, secrets (`dbKeyHex`, `imageV2Key`, `imageXorKeyHex`)
    /// are stored EXCLUSIVELY in Keychain (never written in plaintext to `dealradar.sqlite`), while non-secret
    /// metadata is written to `kv_store` and CloudKit E2EE sync is marked dirty.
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

            // Strip secrets before persisting metadata to unencrypted SQLite when Keychain is active.
            var dbSafeCopy = copy
            if useKeychain {
                dbSafeCopy.dbKeyHex = ""
                dbSafeCopy.imageV2Key = ""
                dbSafeCopy.imageXorKeyHex = ""
            }
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(dbSafeCopy)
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

            var dbSafeMerged = merged
            if useKeychain {
                dbSafeMerged.dbKeyHex = ""
                dbSafeMerged.imageV2Key = ""
                dbSafeMerged.imageXorKeyHex = ""
            }
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(dbSafeMerged)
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
