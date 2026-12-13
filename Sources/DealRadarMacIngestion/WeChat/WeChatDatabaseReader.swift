import CryptoKit
import Darwin
import DealRadarCore
import Foundation

public enum WeChatReaderError: Error, LocalizedError {
    case accountNotFound(String)
    case missingDatabaseKey
    case databaseNotAccessible(String)

    public var errorDescription: String? {
        switch self {
        case .accountNotFound(let msg): msg
        case .missingDatabaseKey: "请先在「设置 → 微信监听」填写 64 位十六进制微信数据库密钥"
        case .databaseNotAccessible(let msg): msg
        }
    }
}

/// Strictly read-only, **zero-plaintext-on-disk** macOS WeChat 4.1.7+ (`xwechat_files`) database reader.
///
/// Powered by `WeChatSQLCipherVFS` (`"dealradar_wx_ro"`), which decrypts individual 4096-byte SQLCipher 4
/// pages on demand directly from WeChat's `.db` and `-wal` files via `pread()` without ever writing unencrypted
/// copies of WeChat databases to disk.
public actor WeChatDatabaseReader {
    public static let defaultXWeChatRootURL: URL = {
        #if os(macOS)
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Containers/com.tencent.xinWeChat/Data/Documents/xwechat_files", isDirectory: true)
        #else
        return FileManager.default.temporaryDirectory.appendingPathComponent("xwechat_files", isDirectory: true)
        #endif
    }()

    private let decodedImageCacheURL: URL
    private var cachedXorKeyByAccount: [String: UInt8] = [:]
    private var cachedAutoV2KeyByAccount: [String: Data] = [:]

    // Contact display-name cache keyed by accountID -> (fingerprint, keyHash, names)
    private var cachedContactNamesByAccount: [String: (fingerprint: String, keyHash: String, names: [String: String])] = [:]
    // Per-shard clean scan checkpoints keyed by accountID -> (keyHash, targets, shardRelativePath -> fingerprint)
    private var cleanShardCheckpointsByAccount: [String: (keyHash: String, targets: Set<String>, shards: [String: String])] = [:]

    public init(cacheRootURL: URL? = nil) {
        let base = cacheRootURL ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
            .appendingPathComponent("DealRadar/WeChatCache", isDirectory: true)
        self.decodedImageCacheURL = base.appendingPathComponent("DecodedImages", isDirectory: true)
        // Best-effort purge of any legacy plaintext `DecryptedDBs` directory left from pre-VFS builds.
        let legacyPlaintextDir = base.appendingPathComponent("DecryptedDBs", isDirectory: true)
        if FileManager.default.fileExists(atPath: legacyPlaintextDir.path) {
            try? FileManager.default.removeItem(at: legacyPlaintextDir)
        }
    }

    // MARK: - Account Discovery

    public static func discoverAccounts(customRootPath: String = "") -> [WeChatAccountCandidate] {
        let fm = FileManager.default
        let rootURL: URL
        if !customRootPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let candidate = URL(fileURLWithPath: (customRootPath as NSString).expandingTildeInPath, isDirectory: true)
            if fm.fileExists(atPath: candidate.appendingPathComponent("db_storage/message/message_0.db").path) {
                let dirName = candidate.lastPathComponent
                return [
                    WeChatAccountCandidate(
                        id: dirName,
                        baseWxid: normalizeBaseWxid(dirName: dirName, loginRoot: nil),
                        directoryURL: candidate,
                        dbStorageURL: candidate.appendingPathComponent("db_storage", isDirectory: true),
                        isMostRecent: true
                    )
                ]
            }
            rootURL = candidate
        } else {
            rootURL = defaultXWeChatRootURL
        }

        guard let children = try? fm.contentsOfDirectory(
            at: rootURL,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        let loginRoot = rootURL.appendingPathComponent("all_users/login", isDirectory: true)
        let activeLoginName = newestActiveLoginFolderName(in: loginRoot)

        var accounts: [WeChatAccountCandidate] = []
        for dir in children {
            guard dir.lastPathComponent != "all_users" else { continue }
            let dbStorage = dir.appendingPathComponent("db_storage", isDirectory: true)
            let msg0 = dbStorage.appendingPathComponent("message/message_0.db")
            guard fm.fileExists(atPath: msg0.path) else { continue }
            let dirName = dir.lastPathComponent
            let baseWxid = normalizeBaseWxid(dirName: dirName, loginRoot: loginRoot)
            let isRecent = (activeLoginName != nil) && (dirName == activeLoginName || baseWxid == activeLoginName)
            accounts.append(WeChatAccountCandidate(
                id: dirName,
                baseWxid: baseWxid,
                directoryURL: dir,
                dbStorageURL: dbStorage,
                isMostRecent: isRecent
            ))
        }

        return accounts.sorted { lhs, rhs in
            if lhs.isMostRecent != rhs.isMostRecent { return lhs.isMostRecent }
            let lMtime = statMetadata(lhs.dbStorageURL.appendingPathComponent("message/message_0.db-wal"))?.mtimeNanos
                ?? statMetadata(lhs.dbStorageURL.appendingPathComponent("message/message_0.db"))?.mtimeNanos ?? 0
            let rMtime = statMetadata(rhs.dbStorageURL.appendingPathComponent("message/message_0.db-wal"))?.mtimeNanos
                ?? statMetadata(rhs.dbStorageURL.appendingPathComponent("message/message_0.db"))?.mtimeNanos ?? 0
            if lMtime != rMtime { return lMtime > rMtime }
            return lhs.id < rhs.id
        }
    }

    public static func resolveAccount(config: WeChatSyncConfig) throws -> WeChatAccountCandidate {
        let accounts = discoverAccounts(customRootPath: config.customDataDirectoryPath)
        guard !accounts.isEmpty else {
            throw WeChatReaderError.accountNotFound("未检测到本机微信 4.x 数据目录（请确认已授予「完全磁盘访问权限」并登录过微信 4.1.7+）")
        }
        let targetID = config.accountID.trimmingCharacters(in: .whitespacesAndNewlines)
        if !targetID.isEmpty,
           let matched = accounts.first(where: { $0.id == targetID || $0.baseWxid == targetID }) {
            return matched
        }
        return accounts[0]
    }

    public func clearDecryptedCache(for accountID: String? = nil) {
        let fm = FileManager.default
        if let accountID, !accountID.isEmpty {
            cachedXorKeyByAccount.removeValue(forKey: accountID)
            cachedAutoV2KeyByAccount.removeValue(forKey: accountID)
            cachedContactNamesByAccount.removeValue(forKey: accountID)
            cleanShardCheckpointsByAccount.removeValue(forKey: accountID)
        } else {
            try? fm.removeItem(at: decodedImageCacheURL)
            cachedXorKeyByAccount.removeAll()
            cachedAutoV2KeyByAccount.removeAll()
            cachedContactNamesByAccount.removeAll()
            cleanShardCheckpointsByAccount.removeAll()
        }
    }

    // MARK: - Connection Test & Session / Contact Enumeration

    public struct ConnectionTestSummary: Sendable {
        public let accountID: String
        public let groupCount: Int
        public let subscriptionCount: Int
        public let messageShardCount: Int
    }

    /// Validates that the user-provided 64-char DB key cleanly decrypts `contact.db`, `session.db`, and `message_0.db`
    /// directly in memory via `WeChatSQLCipherVFS` (zero plaintext files written).
    public func testConnection(config: WeChatSyncConfig) throws -> ConnectionTestSummary {
        let account = try Self.resolveAccount(config: config)
        let creds = config.credentials(for: account.id)
        let rawKey = try WeChatSQLCipherDecryptor.parseRawKey(hex: creds.dbKeyHex)
        let sessions = try loadSessionsAndContacts(account: account, rawKey: rawKey)
        let shards = discoverMessageShards(dbStorageURL: account.dbStorageURL)
        if let firstShard = shards.first {
            let db = try WeChatReadOnlySQLite(sourceDBURL: firstShard.sourceURL, rawKey: rawKey)
            _ = try db.query("SELECT count(*) AS cnt FROM sqlite_master")
        }
        return ConnectionTestSummary(
            accountID: account.id,
            groupCount: sessions.filter { $0.category == .group }.count,
            subscriptionCount: sessions.filter { $0.category == .subscription }.count,
            messageShardCount: shards.count
        )
    }

    /// Loads and categorizes all WeChat groups (`@chatroom`), subscription/official accounts (`gh_*` / verified biz),
    /// and recent direct sessions for the Settings target picker UI.
    public func loadSessionsAndContacts(
        account: WeChatAccountCandidate,
        rawKey: Data
    ) throws -> [WeChatSessionSummary] {
        let contactSource = account.dbStorageURL.appendingPathComponent("contact/contact.db")
        let sessionSource = account.dbStorageURL.appendingPathComponent("session/session.db")

        let contactsByUsername = try readContactsMap(sourceURL: contactSource, rawKey: rawKey)
        let sessionsByUsername: [String: SessionInfo] = FileManager.default.fileExists(atPath: sessionSource.path)
            ? (try? readSessionsMap(sourceURL: sessionSource, rawKey: rawKey)) ?? [:]
            : [:]

        var allUsernames = Set(contactsByUsername.keys)
        allUsernames.formUnion(sessionsByUsername.keys)

        let ignoredSystemHolders: Set<String> = [
            "brandsessionholder", "brandservicesessionholder", "notifymessage",
            "newsapp", "floatbottle", "fmessage", "medianote", "qmessage", "qqmail",
            "tmessage", "weixin", "filehelper", "mphelper"
        ]

        var results: [WeChatSessionSummary] = []
        results.reserveCapacity(allUsernames.count)

        for username in allUsernames {
            let trimmed = username.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, !ignoredSystemHolders.contains(trimmed.lowercased()) else { continue }
            let contact = contactsByUsername[trimmed]
            let session = sessionsByUsername[trimmed]

            let category: WeChatChatCategory
            if trimmed.hasSuffix("@chatroom") {
                category = .group
            } else if trimmed.hasPrefix("gh_") || (contact?.verifyFlag ?? 0) != 0 {
                category = .subscription
            } else {
                category = .direct
            }

            let remark = contact?.remark ?? ""
            let nickName = contact?.nickName ?? ""
            let alias = contact?.alias ?? ""
            let displayName = [remark, nickName, alias, trimmed].first(where: { !$0.isEmpty }) ?? trimmed

            if category == .group && displayName == trimmed && session == nil {
                continue
            }

            results.append(WeChatSessionSummary(
                username: trimmed,
                displayName: displayName,
                remark: remark,
                nickName: nickName,
                alias: alias,
                category: category,
                avatarURL: contact?.avatarURL,
                lastActivityAt: session?.lastActivityAt,
                lastSummary: session?.summary ?? ""
            ))
        }

        return results.sorted { lhs, rhs in
            let lt = lhs.lastActivityAt?.timeIntervalSince1970 ?? 0
            let rt = rhs.lastActivityAt?.timeIntervalSince1970 ?? 0
            if lt != rt { return lt > rt }
            return lhs.displayName.localizedCompare(rhs.displayName) == .orderedAscending
        }
    }

    // MARK: - Lightweight POSIX `stat()` Change Fingerprinting (Off `@MainActor`)

    /// Actor-isolated helper so the watcher checks file changes off `@MainActor`.
    public func computeChangeFingerprint(config: WeChatSyncConfig) -> String {
        guard let account = try? Self.resolveAccount(config: config) else { return "" }
        return Self.computeDirectoryChangeFingerprint(dbStorageURL: account.dbStorageURL)
    }

    /// Computes a nanosecond-accurate POSIX `stat()` fingerprint `(mtime_ns, size, inode)` across `message/`
    /// and `session/` `.db` & `-wal` files in <0.2ms so unchanged poll ticks do zero crypto work.
    public static func computeDirectoryChangeFingerprint(dbStorageURL: URL) -> String {
        let fm = FileManager.default
        var parts: [String] = []
        for sub in ["message", "session"] {
            let dir = dbStorageURL.appendingPathComponent(sub, isDirectory: true)
            guard let files = try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            ) else {
                continue
            }
            for file in files.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                let name = file.lastPathComponent
                guard name.hasSuffix(".db") || name.hasSuffix(".db-wal") else { continue }
                guard let meta = statMetadata(file) else { continue }
                parts.append("\(sub)/\(name):\(meta.mtimeNanos):\(meta.size):\(meta.inode)")
            }
        }
        return parts.joined(separator: "|")
    }

    // MARK: - Single-Pass Batch & Single-Target Message Queries

    public struct TargetIncrementalQuery: Sendable {
        public let target: WeChatMonitoredTarget
        public let afterSortSeq: Int64
        public let lookbackFromUnix: Int64?
        public let lookbackToUnix: Int64?

        public init(
            target: WeChatMonitoredTarget,
            afterSortSeq: Int64,
            lookbackFromUnix: Int64? = nil,
            lookbackToUnix: Int64? = nil
        ) {
            self.target = target
            self.afterSortSeq = afterSortSeq
            self.lookbackFromUnix = lookbackFromUnix
            self.lookbackToUnix = lookbackToUnix
        }
    }

    public struct BatchIncrementalResult: Sendable {
        public let messagesByTalker: [String: [WeChatDecodedMessage]]
        public let shardFingerprints: [String: String]
        public let scannedShardCount: Int
        public let skippedShardCount: Int
        public let keyHash: String
        public let targetUsernames: Set<String>
    }

    /// Commits per-shard file fingerprints ONLY after the caller finishes a sync cycle cleanly
    /// (zero AI failures, zero cancellations, zero pending image downloads) so failed or partial cycles
    /// always re-scan cleanly on retry.
    public func commitScannedShardFingerprints(
        _ fingerprints: [String: String],
        accountID: String,
        targetUsernames: Set<String>,
        keyHash: String
    ) {
        cleanShardCheckpointsByAccount[accountID] = (
            keyHash: keyHash,
            targets: targetUsernames,
            shards: fingerprints
        )
    }

    /// Single-pass batch incremental fetch across ALL monitored targets with per-shard incremental skipping:
    /// - Reuses cached `contact.db` display names whenever `contact.db` / `-wal` hasn't changed.
    /// - Skips opening cold historical shards whose `(db + wal)` `lstat` fingerprint matches the last cleanly
    ///   committed sync checkpoint (unless `forceAllShards == true`, targets changed, or key changed).
    public func fetchBatchIncrementalDetailed(
        queries: [TargetIncrementalQuery],
        account: WeChatAccountCandidate,
        config: WeChatSyncConfig,
        rawKey: Data,
        decodeImages: Bool = false,
        forceAllShards: Bool = false
    ) throws -> BatchIncrementalResult {
        let keyHash = Self.sha256Hex(rawKey)
        let targetUsernames = Set(queries.map(\.target.username))
        guard !queries.isEmpty else {
            return BatchIncrementalResult(
                messagesByTalker: [:],
                shardFingerprints: [:],
                scannedShardCount: 0,
                skippedShardCount: 0,
                keyHash: keyHash,
                targetUsernames: targetUsernames
            )
        }

        let shards = discoverMessageShards(dbStorageURL: account.dbStorageURL)
        let checkpoint = cleanShardCheckpointsByAccount[account.id]
        let canSkipUnchangedShards = !forceAllShards
            && checkpoint?.keyHash == keyHash
            && checkpoint?.targets == targetUsernames

        var currentFingerprints: [String: String] = [:]
        currentFingerprints.reserveCapacity(shards.count)
        var shardsToOpen: [ShardFile] = []
        var skippedCount = 0

        for shard in shards {
            let fp = Self.filePairFingerprint(sourceDBURL: shard.sourceURL)
            currentFingerprints[shard.relativePath] = fp
            if canSkipUnchangedShards, let prevFP = checkpoint?.shards[shard.relativePath], !fp.isEmpty, prevFP == fp {
                skippedCount += 1
            } else {
                shardsToOpen.append(shard)
            }
        }

        var collectedByTalker: [String: [WeChatDecodedMessage]] = [:]
        for q in queries { collectedByTalker[q.target.username] = [] }

        if !shardsToOpen.isEmpty {
            let contactNames = (try? loadContactDisplayNames(account: account, rawKey: rawKey, keyHash: keyHash)) ?? [:]
            for shard in shardsToOpen {
                let db = try WeChatReadOnlySQLite(sourceDBURL: shard.sourceURL, rawKey: rawKey)
                let hasName2Id = try db.tableExists("Name2Id")
                for q in queries {
                    let tableName = "Msg_\(WeChatImageDecoder.md5Hex(q.target.username))"
                    guard try db.tableExists(tableName) else { continue }

                    let afterRows = try readRowsFromOpenShard(
                        db: db,
                        hasName2Id: hasName2Id,
                        tableName: tableName,
                        target: q.target,
                        whereClause: "m.sort_seq > ?",
                        bindings: [.int64(q.afterSortSeq)],
                        orderBy: "m.sort_seq ASC, m.create_time ASC, m.server_id ASC",
                        limit: nil,
                        contactNames: contactNames
                    )
                    collectedByTalker[q.target.username, default: []].append(contentsOf: afterRows)

                    if let fromUnix = q.lookbackFromUnix, let toUnix = q.lookbackToUnix {
                        let lookbackRows = try readRowsFromOpenShard(
                            db: db,
                            hasName2Id: hasName2Id,
                            tableName: tableName,
                            target: q.target,
                            whereClause: "m.create_time >= ? AND m.create_time <= ?",
                            bindings: [.int64(fromUnix), .int64(toUnix)],
                            orderBy: "m.sort_seq ASC, m.create_time ASC, m.server_id ASC",
                            limit: nil,
                            contactNames: contactNames
                        )
                        collectedByTalker[q.target.username, default: []].append(contentsOf: lookbackRows)
                    }
                }
            }
        }

        var result: [String: [WeChatDecodedMessage]] = [:]
        for (talker, msgs) in collectedByTalker {
            let sorted = deduplicateAndSort(msgs)
            result[talker] = decodeImages
                ? attachDecodedImages(to: sorted, account: account, config: config)
                : sorted
        }
        return BatchIncrementalResult(
            messagesByTalker: result,
            shardFingerprints: currentFingerprints,
            scannedShardCount: shardsToOpen.count,
            skippedShardCount: skippedCount,
            keyHash: keyHash,
            targetUsernames: targetUsernames
        )
    }

    public func fetchBatchIncremental(
        queries: [TargetIncrementalQuery],
        account: WeChatAccountCandidate,
        config: WeChatSyncConfig,
        rawKey: Data,
        decodeImages: Bool = false
    ) throws -> [String: [WeChatDecodedMessage]] {
        try fetchBatchIncrementalDetailed(
            queries: queries,
            account: account,
            config: config,
            rawKey: rawKey,
            decodeImages: decodeImages,
            forceAllShards: true
        ).messagesByTalker
    }

    /// Single-pass batch historical replay across ALL monitored targets within `[startDate, endDate]`.
    public func fetchBatchInTimeRange(
        targets: [WeChatMonitoredTarget],
        from startDate: Date,
        to endDate: Date,
        account: WeChatAccountCandidate,
        config: WeChatSyncConfig,
        rawKey: Data,
        decodeImages: Bool = false
    ) throws -> [WeChatDecodedMessage] {
        guard !targets.isEmpty else { return [] }
        let startUnix = Int64(floor(startDate.timeIntervalSince1970))
        let endUnix = Int64(ceil(endDate.timeIntervalSince1970))
        let shards = discoverMessageShards(dbStorageURL: account.dbStorageURL)
        let contactNames = (try? loadContactDisplayNames(account: account, rawKey: rawKey)) ?? [:]

        var collected: [WeChatDecodedMessage] = []
        for shard in shards {
            let db = try WeChatReadOnlySQLite(sourceDBURL: shard.sourceURL, rawKey: rawKey)
            let hasName2Id = try db.tableExists("Name2Id")
            for target in targets {
                let tableName = "Msg_\(WeChatImageDecoder.md5Hex(target.username))"
                guard try db.tableExists(tableName) else { continue }
                let rows = try readRowsFromOpenShard(
                    db: db,
                    hasName2Id: hasName2Id,
                    tableName: tableName,
                    target: target,
                    whereClause: "m.create_time >= ? AND m.create_time <= ?",
                    bindings: [.int64(startUnix), .int64(endUnix)],
                    orderBy: "m.create_time ASC, m.sort_seq ASC, m.server_id ASC",
                    limit: nil,
                    contactNames: contactNames
                )
                collected.append(contentsOf: rows)
            }
        }

        let sorted = deduplicateAndSort(collected)
        return decodeImages ? attachDecodedImages(to: sorted, account: account, config: config) : sorted
    }

    /// Returns the highest `(sortSeq, createTime, serverID)` across all message shards for each talker.
    public func fetchMaxCursors(
        for targets: [WeChatMonitoredTarget],
        account: WeChatAccountCandidate,
        rawKey: Data
    ) throws -> [String: WeChatSyncCursor] {
        guard !targets.isEmpty else { return [:] }
        let shards = discoverMessageShards(dbStorageURL: account.dbStorageURL)
        var out: [String: WeChatSyncCursor] = [:]

        for shard in shards {
            let db = try WeChatReadOnlySQLite(sourceDBURL: shard.sourceURL, rawKey: rawKey)
            for target in targets {
                let tableName = "Msg_\(WeChatImageDecoder.md5Hex(target.username))"
                guard try db.tableExists(tableName) else { continue }
                let rows = try db.query("SELECT MAX(sort_seq) AS max_seq, MAX(create_time) AS max_ts, MAX(server_id) AS max_srv FROM [\(tableName)]")
                if let row = rows.first {
                    let seq = row.int64("max_seq") ?? 0
                    let ts = row.int64("max_ts") ?? 0
                    let srv = row.int64("max_srv") ?? 0
                    if let existing = out[target.username] {
                        out[target.username] = WeChatSyncCursor(
                            accountID: account.id,
                            talker: target.username,
                            lastSortSeq: max(existing.lastSortSeq, seq),
                            lastCreateTime: max(existing.lastCreateTime, ts),
                            lastServerID: max(existing.lastServerID, srv),
                            updatedAt: Date()
                        )
                    } else {
                        out[target.username] = WeChatSyncCursor(
                            accountID: account.id,
                            talker: target.username,
                            lastSortSeq: seq,
                            lastCreateTime: ts,
                            lastServerID: srv,
                            updatedAt: Date()
                        )
                    }
                }
            }
        }
        return out
    }

    /// Convenience single-target `sort_seq > afterSortSeq` fetch.
    public func fetchMessagesAfter(
        target: WeChatMonitoredTarget,
        afterSortSeq: Int64,
        account: WeChatAccountCandidate,
        config: WeChatSyncConfig,
        rawKey: Data,
        decodeImages: Bool = true
    ) throws -> [WeChatDecodedMessage] {
        let map = try fetchBatchIncremental(
            queries: [TargetIncrementalQuery(target: target, afterSortSeq: afterSortSeq)],
            account: account,
            config: config,
            rawKey: rawKey,
            decodeImages: decodeImages
        )
        return map[target.username] ?? []
    }

    /// Convenience single-target `[fromDate, toDate]` fetch.
    public func fetchMessagesInTimeRange(
        target: WeChatMonitoredTarget,
        from startDate: Date,
        to endDate: Date,
        account: WeChatAccountCandidate,
        config: WeChatSyncConfig,
        rawKey: Data,
        decodeImages: Bool = true
    ) throws -> [WeChatDecodedMessage] {
        try fetchBatchInTimeRange(
            targets: [target],
            from: startDate,
            to: endDate,
            account: account,
            config: config,
            rawKey: rawKey,
            decodeImages: decodeImages
        )
    }

    /// Fetches the latest N decoded messages for a talker (used by the Settings picker preview button).
    public func fetchLatestPreview(
        target: WeChatMonitoredTarget,
        limit: Int = 5,
        account: WeChatAccountCandidate,
        config: WeChatSyncConfig,
        rawKey: Data
    ) throws -> [WeChatDecodedMessage] {
        let shards = discoverMessageShards(dbStorageURL: account.dbStorageURL)
        let contactNames = (try? loadContactDisplayNames(account: account, rawKey: rawKey)) ?? [:]
        let tableName = "Msg_\(WeChatImageDecoder.md5Hex(target.username))"

        var collected: [WeChatDecodedMessage] = []
        for shard in shards {
            let db = try WeChatReadOnlySQLite(sourceDBURL: shard.sourceURL, rawKey: rawKey)
            guard try db.tableExists(tableName) else { continue }
            let hasName2Id = try db.tableExists("Name2Id")
            let rows = try readRowsFromOpenShard(
                db: db,
                hasName2Id: hasName2Id,
                tableName: tableName,
                target: target,
                whereClause: "1 = 1",
                bindings: [],
                orderBy: "m.create_time DESC, m.sort_seq DESC",
                limit: limit * 2,
                contactNames: contactNames
            )
            collected.append(contentsOf: rows)
        }
        let sortedDesc = deduplicateAndSort(collected).reversed()
        return Array(sortedDesc.prefix(limit))
    }

    /// Decodes the `.dat` image for a single message on demand (called AFTER idempotency skip check so
    /// already-processed image messages never burn CPU/disk I/O).
    public func decodeImageData(
        for msg: WeChatDecodedMessage,
        account: WeChatAccountCandidate,
        config: WeChatSyncConfig
    ) -> Data? {
        guard let md5 = msg.imageMD5 else { return nil }
        guard let datURL = WeChatImageDecoder.resolveImageFile(
            accountDirectoryURL: account.directoryURL,
            talker: msg.talker,
            md5: md5
        ) else {
            return nil
        }

        let creds = config.credentials(for: account.id)
        let v2Key: Data? = WeChatImageDecoder.parseV2AESKey(creds.imageV2Key) ?? {
            if let cached = cachedAutoV2KeyByAccount[account.id] { return cached }
            if let auto = WeChatImageDecoder.discoverAutoV2AESKey(accountDirectoryURL: account.directoryURL, baseWxid: account.baseWxid) {
                cachedAutoV2KeyByAccount[account.id] = auto
                return auto
            }
            return nil
        }()

        let explicitXor = WeChatImageDecoder.parseXorKey(creds.imageXorKeyHex)
        let xorKey: UInt8 = explicitXor ?? {
            if let cached = cachedXorKeyByAccount[account.id] { return cached }
            let talkerAttachDir = account.directoryURL
                .appendingPathComponent("msg/attach", isDirectory: true)
                .appendingPathComponent(WeChatImageDecoder.md5Hex(msg.talker), isDirectory: true)
            let accountAttachDir = account.directoryURL.appendingPathComponent("msg/attach", isDirectory: true)
            if let detected = WeChatImageDecoder.detectXorKey(in: talkerAttachDir)
                ?? WeChatImageDecoder.detectXorKey(in: accountAttachDir) {
                cachedXorKeyByAccount[account.id] = detected
                return detected
            }
            return WeChatImageDecoder.defaultXorKey
        }()

        guard let rawDat = try? Data(contentsOf: datURL),
              let decoded = WeChatImageDecoder.decodeDat(rawDat, v2AESKey: v2Key, xorKey: xorKey),
              decoded.format != .wxgf && decoded.format != .unknown else {
            return nil
        }
        return decoded.data
    }

    /// Checks whether a local `.dat` image file already exists on disk for `(talker, md5)`.
    public func hasDownloadedImageFile(for msg: WeChatDecodedMessage, account: WeChatAccountCandidate) -> Bool {
        guard let md5 = msg.imageMD5 else { return false }
        return WeChatImageDecoder.resolveImageFile(
            accountDirectoryURL: account.directoryURL,
            talker: msg.talker,
            md5: md5
        ) != nil
    }

    // MARK: - Internal Shard Discovery & SQL Readers

    private struct ShardFile {
        let sourceURL: URL
        let relativePath: String
    }

    private func discoverMessageShards(dbStorageURL: URL) -> [ShardFile] {
        let fm = FileManager.default
        var shards: [ShardFile] = []

        let msgDir = dbStorageURL.appendingPathComponent("message", isDirectory: true)
        if let files = try? fm.contentsOfDirectory(at: msgDir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
            for file in files.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                let name = file.lastPathComponent
                guard name.hasSuffix(".db") else { continue }
                let stem = String(name.dropLast(3))
                if stem.hasPrefix("message_") && stem.dropFirst("message_".count).allSatisfy(\.isNumber) {
                    shards.append(ShardFile(sourceURL: file, relativePath: "message/\(name)"))
                } else if stem.hasPrefix("biz_message") {
                    shards.append(ShardFile(sourceURL: file, relativePath: "message/\(name)"))
                }
            }
        }

        let bizDir = dbStorageURL.appendingPathComponent("biz", isDirectory: true)
        if let files = try? fm.contentsOfDirectory(at: bizDir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
            for file in files.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                let name = file.lastPathComponent
                if name.hasSuffix(".db") && name.contains("message") {
                    shards.append(ShardFile(sourceURL: file, relativePath: "biz/\(name)"))
                }
            }
        }

        return shards
    }

    private func loadContactDisplayNames(
        account: WeChatAccountCandidate,
        rawKey: Data,
        keyHash: String? = nil
    ) throws -> [String: String] {
        let contactSource = account.dbStorageURL.appendingPathComponent("contact/contact.db")
        let resolvedKeyHash = keyHash ?? Self.sha256Hex(rawKey)
        let fp = Self.filePairFingerprint(sourceDBURL: contactSource)
        if let cached = cachedContactNamesByAccount[account.id],
           !fp.isEmpty, cached.fingerprint == fp, cached.keyHash == resolvedKeyHash {
            return cached.names
        }
        let contacts = try readContactsMap(sourceURL: contactSource, rawKey: rawKey)
        var names: [String: String] = [:]
        names.reserveCapacity(contacts.count)
        for (username, info) in contacts {
            let display = [info.remark, info.nickName, info.alias, username].first(where: { !$0.isEmpty }) ?? username
            names[username] = display
        }
        if !fp.isEmpty {
            cachedContactNamesByAccount[account.id] = (fingerprint: fp, keyHash: resolvedKeyHash, names: names)
        }
        return names
    }

    private static func filePairFingerprint(sourceDBURL: URL) -> String {
        let dbMeta = statMetadata(sourceDBURL)
        let walMeta = statMetadata(URL(fileURLWithPath: sourceDBURL.path + "-wal"))
        let dbPart = dbMeta.map { "\($0.mtimeNanos):\($0.size):\($0.inode)" } ?? "none"
        let walPart = walMeta.map { "\($0.mtimeNanos):\($0.size):\($0.inode)" } ?? "none"
        return "\(dbPart)|\(walPart)"
    }

    private static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private struct ContactInfo {
        let remark: String
        let nickName: String
        let alias: String
        let verifyFlag: Int
        let avatarURL: String?
    }

    private func readContactsMap(sourceURL: URL, rawKey: Data) throws -> [String: ContactInfo] {
        let db = try WeChatReadOnlySQLite(sourceDBURL: sourceURL, rawKey: rawKey)
        guard try db.tableExists("contact") else { return [:] }
        let cols = try db.tableColumns("contact")
        let hasSmallHead = cols.contains("small_head_url")
        let hasBigHead = cols.contains("big_head_url")
        let hasVerify = cols.contains("verify_flag")

        let avatarExpr: String = {
            if hasSmallHead && hasBigHead { return "COALESCE(NULLIF(small_head_url, ''), NULLIF(big_head_url, ''))" }
            if hasSmallHead { return "NULLIF(small_head_url, '')" }
            if hasBigHead { return "NULLIF(big_head_url, '')" }
            return "NULL"
        }()
        let verifyExpr = hasVerify ? "COALESCE(verify_flag, 0)" : "0"

        let rows = try db.query("""
            SELECT username,
                   COALESCE(remark, '') AS remark,
                   COALESCE(nick_name, '') AS nick_name,
                   COALESCE(alias, '') AS alias,
                   \(verifyExpr) AS verify_flag,
                   \(avatarExpr) AS avatar_url
            FROM contact
            """)
        var map: [String: ContactInfo] = [:]
        for row in rows {
            guard let username = row.string("username"), !username.isEmpty else { continue }
            map[username] = ContactInfo(
                remark: row.string("remark") ?? "",
                nickName: row.string("nick_name") ?? "",
                alias: row.string("alias") ?? "",
                verifyFlag: Int(row.int64("verify_flag") ?? 0),
                avatarURL: row.string("avatar_url")
            )
        }
        return map
    }

    private struct SessionInfo {
        let lastActivityAt: Date?
        let summary: String
    }

    private func readSessionsMap(sourceURL: URL, rawKey: Data) throws -> [String: SessionInfo] {
        let db = try WeChatReadOnlySQLite(sourceDBURL: sourceURL, rawKey: rawKey)
        guard try db.tableExists("SessionTable") else { return [:] }
        let rows = try db.query("""
            SELECT username, sort_timestamp, summary
            FROM SessionTable
            ORDER BY sort_timestamp DESC, username ASC
            LIMIT 10000
            """)
        var map: [String: SessionInfo] = [:]
        for row in rows {
            guard let username = row.string("username"), !username.isEmpty else { continue }
            let ts = row.int64("sort_timestamp")
            let date = ts.flatMap { $0 > 0 ? Date(timeIntervalSince1970: TimeInterval($0)) : nil }
            let rawSummary = row.data("summary")
            var summary = WeChatMessageDecoder.decodeContentString(rawSummary, wcdbCT: nil)
            if username.hasSuffix("@chatroom") {
                summary = WeChatMessageDecoder.stripGroupSenderPrefix(
                    from: summary,
                    talker: username,
                    fallbackSender: ""
                ).body
            }
            map[username] = SessionInfo(
                lastActivityAt: date,
                summary: summary.trimmingCharacters(in: .whitespacesAndNewlines)
            )
        }
        return map
    }

    private func readRowsFromOpenShard(
        db: WeChatReadOnlySQLite,
        hasName2Id: Bool,
        tableName: String,
        target: WeChatMonitoredTarget,
        whereClause: String,
        bindings: [WeChatReadOnlySQLite.BindValue],
        orderBy: String,
        limit: Int?,
        contactNames: [String: String]
    ) throws -> [WeChatDecodedMessage] {
        let cols = try db.tableColumns(tableName)
        let hasWCDBCT = cols.contains("WCDB_CT_message_content")
        let hasCompress = cols.contains("compress_content")
        let hasPacked = cols.contains("packed_info_data")

        let senderJoin = hasName2Id ? "LEFT JOIN Name2Id n ON m.real_sender_id = n.rowid" : ""
        let senderExpr = hasName2Id ? "COALESCE(n.user_name, '')" : "''"
        let wcdbExpr = hasWCDBCT ? "m.WCDB_CT_message_content" : "NULL"
        let compressExpr = hasCompress ? "m.compress_content" : "NULL"
        let packedExpr = hasPacked ? "m.packed_info_data" : "NULL"
        let limitSQL = limit.map { "LIMIT \($0)" } ?? ""

        let sql = """
        SELECT m.sort_seq,
               m.server_id,
               m.local_type,
               \(senderExpr) AS sender_name,
               m.create_time,
               m.message_content,
               \(compressExpr) AS compress_content,
               \(wcdbExpr) AS wcdb_ct,
               \(packedExpr) AS packed_info_data
        FROM [\(tableName)] m
        \(senderJoin)
        WHERE \(whereClause)
        ORDER BY \(orderBy)
        \(limitSQL)
        """

        let rows = try db.query(sql, bindings: bindings)
        var out: [WeChatDecodedMessage] = []
        for row in rows {
            let sortSeq = row.int64("sort_seq") ?? 0
            let serverID = row.int64("server_id") ?? 0
            let localType = row.int64("local_type") ?? 0
            let sender = row.string("sender_name") ?? ""
            let createTime = row.int64("create_time") ?? 0
            let contentData = row.data("message_content")
            let compressData = row.data("compress_content")
            let wcdbCT = row.int64("wcdb_ct")
            let packedData = row.data("packed_info_data")

            let decoded = WeChatMessageDecoder.decodeRow(
                talker: target.username,
                talkerDisplayName: target.displayName,
                talkerCategory: target.category,
                sortSeq: sortSeq,
                serverID: serverID,
                localType: localType,
                senderFromName2Id: sender,
                createTimeUnix: createTime,
                messageContentData: contentData,
                compressContentData: compressData,
                wcdbCT: wcdbCT,
                packedInfoData: packedData,
                resolveSenderDisplayName: { contactNames[$0] ?? $0 }
            )
            out.append(contentsOf: decoded)
        }
        return out
    }

    private func attachDecodedImages(
        to messages: [WeChatDecodedMessage],
        account: WeChatAccountCandidate,
        config: WeChatSyncConfig
    ) -> [WeChatDecodedMessage] {
        guard messages.contains(where: { $0.imageMD5 != nil }) else { return messages }
        try? FileManager.default.createDirectory(
            at: decodedImageCacheURL,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )

        return messages.map { msg in
            guard let md5 = msg.imageMD5,
                  let datURL = WeChatImageDecoder.resolveImageFile(
                      accountDirectoryURL: account.directoryURL,
                      talker: msg.talker,
                      md5: md5
                  ),
                  let imageData = decodeImageData(for: msg, account: account, config: config) else {
                return msg
            }
            let fmt = WeChatImageDecoder.detectImageFormat(imageData)
            guard fmt != .wxgf && fmt != .unknown else { return msg }
            // Key by `<md5>_<datStem>.<ext>` so an HD `_h.dat` upgrade never collides with a cached `_t.dat` thumbnail!
            let datStem = datURL.deletingPathExtension().lastPathComponent
            let outFile = decodedImageCacheURL.appendingPathComponent("\(datStem).\(fmt.fileExtension)")
            if !FileManager.default.fileExists(atPath: outFile.path) {
                try? imageData.write(to: outFile, options: .atomic)
                try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: outFile.path)
            }
            var copy = msg
            copy.decodedImagePath = outFile.path
            return copy
        }
    }

    private func deduplicateAndSort(_ messages: [WeChatDecodedMessage]) -> [WeChatDecodedMessage] {
        var seen = Set<String>()
        var unique: [WeChatDecodedMessage] = []
        unique.reserveCapacity(messages.count)
        for msg in messages {
            if seen.insert(msg.sourceMessageID).inserted {
                unique.append(msg)
            }
        }
        return unique.sorted { lhs, rhs in
            if lhs.sortSeq != rhs.sortSeq { return lhs.sortSeq < rhs.sortSeq }
            if lhs.createTime != rhs.createTime { return lhs.createTime < rhs.createTime }
            return lhs.sourceMessageID < rhs.sourceMessageID
        }
    }

    // MARK: - Path & POSIX `stat()` Helpers

    private struct FileStatMeta {
        let mtimeNanos: Int64
        let size: Int64
        let inode: UInt64
    }

    private static func statMetadata(_ url: URL) -> FileStatMeta? {
        var st = stat()
        guard Darwin.lstat(url.path, &st) == 0 else { return nil }
        let nanos = Int64(st.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(st.st_mtimespec.tv_nsec)
        return FileStatMeta(mtimeNanos: nanos, size: Int64(st.st_size), inode: UInt64(st.st_ino))
    }

    private static func normalizeBaseWxid(dirName: String, loginRoot: URL?) -> String {
        guard let under = dirName.lastIndex(of: "_") else { return dirName }
        let suffix = String(dirName[dirName.index(after: under)...])
        guard suffix.count == 4, suffix.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else {
            return dirName
        }
        let prefix = String(dirName[..<under])
        if prefix.hasPrefix("wxid_") && prefix.count > 5 {
            return prefix
        }
        if let loginRoot, FileManager.default.fileExists(atPath: loginRoot.appendingPathComponent(prefix).path) {
            return prefix
        }
        return dirName
    }

    private static func newestActiveLoginFolderName(in loginRoot: URL) -> String? {
        let fm = FileManager.default
        guard let dirs = try? fm.contentsOfDirectory(
            at: loginRoot,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return nil
        }
        var best: (name: String, mtime: Int64)?
        for dir in dirs {
            let wal = dir.appendingPathComponent("key_info.db-wal")
            let db = dir.appendingPathComponent("key_info.db")
            let mtime = statMetadata(wal)?.mtimeNanos ?? statMetadata(db)?.mtimeNanos
            if let mtime, best == nil || mtime > best!.mtime {
                best = (dir.lastPathComponent, mtime)
            }
        }
        return best?.name
    }
}
