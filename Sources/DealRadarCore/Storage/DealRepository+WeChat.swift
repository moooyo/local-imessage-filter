import Foundation
import GRDB

public enum WeChatConfigMergeService {
    /// Deterministic LWW merge between local and remote `WeChatSyncConfig`.
    /// - Monitored targets & monitoring toggle follow HLC LWW (`hlcTimestamp == nil` yields to configured peer).
    /// - `credentialsByAccountID` is merged **per accountID** via LWW (`updatedAt`) so multiple Macs with distinct
    ///   `xwechat_files/<account>` installation suffixes preserve their own SQLCipher keys without clobbering each other!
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

        // Merge per-account credentials map union-style (per-account LWW) so Mac A & Mac B keys coexist!
        var combinedCreds = local.credentialsByAccountID
        if !local.accountID.isEmpty, combinedCreds[local.accountID] == nil,
           (!local.dbKeyHex.isEmpty || !local.imageV2Key.isEmpty || !local.imageXorKeyHex.isEmpty) {
            combinedCreds[local.accountID] = WeChatAccountCredentials(
                dbKeyHex: local.dbKeyHex,
                imageV2Key: local.imageV2Key,
                imageXorKeyHex: local.imageXorKeyHex,
                updatedAt: local.updatedAt
            )
        }
        var remoteCreds = remote.credentialsByAccountID
        if !remote.accountID.isEmpty, remoteCreds[remote.accountID] == nil,
           (!remote.dbKeyHex.isEmpty || !remote.imageV2Key.isEmpty || !remote.imageXorKeyHex.isEmpty) {
            remoteCreds[remote.accountID] = WeChatAccountCredentials(
                dbKeyHex: remote.dbKeyHex,
                imageV2Key: remote.imageV2Key,
                imageXorKeyHex: remote.imageXorKeyHex,
                updatedAt: remote.updatedAt
            )
        }
        for (accID, rCred) in remoteCreds {
            if let lCred = combinedCreds[accID] {
                if rCred.updatedAt > lCred.updatedAt || (rCred.updatedAt == lCred.updatedAt && remoteWins) {
                    combinedCreds[accID] = rCred
                }
            } else {
                combinedCreds[accID] = rCred
            }
        }
        merged.credentialsByAccountID = combinedCreds

        // Preserve this Mac's active local accountID & custom path if already chosen locally.
        if !local.accountID.isEmpty {
            merged.accountID = local.accountID
            if let localAccCreds = combinedCreds[local.accountID] {
                merged.dbKeyHex = localAccCreds.dbKeyHex
                merged.imageV2Key = localAccCreds.imageV2Key
                merged.imageXorKeyHex = localAccCreds.imageXorKeyHex
            }
        }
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

    // MARK: - WeChat Config Persistence (Strict Device-Local Keychain + Scrubbed Metadata + E2EE CloudKit Sync)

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
            if case .loaded(var fromKeychain) = KeychainService.loadWeChatConfigResult() {
                if fromKeychain.customDataDirectoryPath.isEmpty, let dbPath = fromDB?.customDataDirectoryPath, !dbPath.isEmpty {
                    fromKeychain.customDataDirectoryPath = dbPath
                }
                return fromKeychain
            }
        }
        return fromDB ?? WeChatSyncConfig()
    }

    /// Loads `WeChatSyncConfig` strictly for CloudKit upload. Returns `nil` when Keychain access fails so
    /// a temporarily locked Keychain can NEVER upload empty scrubbed keys and overwrite the user's cloud backup!
    public func loadWeChatConfigForSyncUpload(useKeychain: Bool = true) async -> WeChatSyncConfig? {
        if useKeychain {
            switch KeychainService.loadWeChatConfigResult() {
            case .loaded(let config):
                return config
            case .failed:
                return nil
            case .notFound:
                let fromDB = await loadWeChatConfig(useKeychain: false)
                return fromDB.hlcTimestamp != nil ? fromDB : nil
            }
        }
        return await loadWeChatConfig(useKeychain: false)
    }

    /// Persists `WeChatSyncConfig`: writes Keychain FIRST when `useKeychain == true` (throwing on failure so
    /// `kv_store` and `sync_dirty = 1` are never committed without durable secret storage), strips ALL secrets
    /// before writing metadata to SQLite, and marks CloudKit E2EE sync dirty.
    @discardableResult
    public func saveWeChatConfig(
        _ config: WeChatSyncConfig,
        markSyncDirty: Bool = true,
        origin: ChangeOrigin = .localUser,
        useKeychain: Bool = true
    ) async throws -> WeChatSyncConfig {
        let nodeID = self.nodeID
        let now = Date()
        var prepared = config
        prepared.monitoredTargets = prepared.monitoredTargets.sorted { $0.username < $1.username }
        prepared.updatedAt = CampaignProgressEvent.truncateToWholeSecond(now)
        prepared.syncActiveCredentialsIntoMap(now: prepared.updatedAt)

        // Generate the next HLC inside DB write only after Keychain write succeeds cleanly.
        let hlc = try await dbPool.write { db in
            try Self.tickHLC(in: db, nodeID: nodeID, now: now)
        }
        prepared.hlcTimestamp = hlc.encodedString
        let saved = prepared

        if useKeychain {
            try KeychainService.saveWeChatConfig(saved)
        }

        try await dbPool.write { db in
            let dbSafeCopy = useKeychain ? saved.strippingSecrets() : saved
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

    /// HLC-guarded compare-and-clear for `wechat_sync_state.sync_dirty`.
    /// Returns `true` if `sync_dirty` was cleared, or `false` if a concurrent local config save
    /// advanced `hlcTimestamp` beyond `uploadedHLC` while the CloudKit upload was in flight.
    @discardableResult
    public func markWeChatConfigSynced(uploadedHLC: String) async throws -> Bool {
        try await dbPool.write { db in
            let currentHLC: String?
            if let data = try Data.fetchOne(
                db,
                sql: "SELECT value FROM kv_store WHERE key = ?",
                arguments: [Self.weChatConfigKVKey]
            ) {
                let decoder = JSONDecoder()
                decoder.dateDecodingStrategy = .iso8601
                currentHLC = (try? decoder.decode(WeChatSyncConfig.self, from: data))?.hlcTimestamp
            } else {
                currentHLC = nil
            }
            guard HybridLogicalClock.compare(currentHLC, uploadedHLC) != .orderedDescending else {
                return false
            }
            try db.execute(
                sql: "UPDATE wechat_sync_state SET sync_dirty = 0, updated_at = ? WHERE id = ?",
                arguments: [Date().timeIntervalSince1970, Self.weChatSyncSingletonID]
            )
            return true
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

    /// Applies an encrypted remote CloudKit `WeChatSyncConfig` via deterministic per-account LWW merge.
    @discardableResult
    public func applyRemoteWeChatConfig(
        _ remote: WeChatSyncConfig,
        systemFields: Data? = nil,
        useKeychain: Bool = true
    ) async throws -> (merged: WeChatSyncConfig, needsPushBack: Bool) {
        let local = await loadWeChatConfig(useKeychain: useKeychain)
        let merged = WeChatConfigMergeService.merge(local: local, remote: remote)

        // Compare cloud-shared fields (ignoring machine-local custom path & active Mac account pointer).
        var compMerged = merged
        var compRemote = remote
        compMerged.customDataDirectoryPath = ""
        compRemote.customDataDirectoryPath = ""
        compMerged.accountID = ""
        compRemote.accountID = ""
        compMerged.dbKeyHex = ""
        compRemote.dbKeyHex = ""
        compMerged.imageV2Key = ""
        compRemote.imageV2Key = ""
        compMerged.imageXorKeyHex = ""
        compRemote.imageXorKeyHex = ""
        compRemote.monitoredTargets = compRemote.monitoredTargets.sorted { $0.username < $1.username }
        // Also normalize legacy top-level creds into map for fair comparison.
        if !remote.accountID.isEmpty, compRemote.credentialsByAccountID[remote.accountID] == nil,
           (!remote.dbKeyHex.isEmpty || !remote.imageV2Key.isEmpty || !remote.imageXorKeyHex.isEmpty) {
            compRemote.credentialsByAccountID[remote.accountID] = WeChatAccountCredentials(
                dbKeyHex: remote.dbKeyHex,
                imageV2Key: remote.imageV2Key,
                imageXorKeyHex: remote.imageXorKeyHex,
                updatedAt: remote.updatedAt
            )
        }
        let needsPushBack = (compMerged != compRemote)

        if useKeychain {
            try KeychainService.saveWeChatConfig(merged)
        }

        let nodeID = self.nodeID
        try await dbPool.write { db in
            let now = Date()
            if let remoteHLC = remote.hlcTimestamp.flatMap(HybridLogicalClock.parse) {
                _ = try Self.tickHLC(in: db, nodeID: nodeID, remoteHint: remoteHLC, now: now)
            }
            let dbSafeMerged = useKeychain ? merged.strippingSecrets() : merged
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
        }
        broadcast(.weChatConfigChanged(origin: .remoteSync))
        return (merged, needsPushBack)
    }
}
