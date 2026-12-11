import CryptoKit
import Foundation
import GRDB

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

/// Strictly read-only macOS WeChat 4.1.7+ (`xwechat_files`) database reader with incremental SQLCipher 4
/// decryption cache, atomic WAL patching, hot shard discovery (`message_<N>.db` + `biz_message*.db`),
/// contact/session categorization, and on-demand `.dat` image decryption.
public actor WeChatDatabaseReader {
    public static let defaultXWeChatRootURL: URL = {
        #if os(macOS)
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Containers/com.tencent.xinWeChat/Data/Documents/xwechat_files", isDirectory: true)
        #else
        return FileManager.default.temporaryDirectory.appendingPathComponent("xwechat_files", isDirectory: true)
        #endif
    }()

    private let cacheRootURL: URL
    private let decodedImageCacheURL: URL
    private var cachedXorKeyByAccount: [String: UInt8] = [:]
    private var cachedAutoV2KeyByAccount: [String: Data] = [:]

    public init(cacheRootURL: URL? = nil) {
        let base = cacheRootURL ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
            .appendingPathComponent("DealRadar/WeChatCache", isDirectory: true)
        self.cacheRootURL = base.appendingPathComponent("DecryptedDBs", isDirectory: true)
        self.decodedImageCacheURL = base.appendingPathComponent("DecodedImages", isDirectory: true)
    }

    // MARK: - Account Discovery

    public static func discoverAccounts(customRootPath: String = "") -> [WeChatAccountCandidate] {
        let fm = FileManager.default
        let rootURL: URL
        if !customRootPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let candidate = URL(fileURLWithPath: (customRootPath as NSString).expandingTildeInPath, isDirectory: true)
            // Accept either an `xwechat_files` root OR a direct account directory containing `db_storage/`.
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
            let lMtime = fileMTimeNanos(lhs.dbStorageURL.appendingPathComponent("message/message_0.db-wal"))
                ?? fileMTimeNanos(lhs.dbStorageURL.appendingPathComponent("message/message_0.db")) ?? 0
            let rMtime = fileMTimeNanos(rhs.dbStorageURL.appendingPathComponent("message/message_0.db-wal"))
                ?? fileMTimeNanos(rhs.dbStorageURL.appendingPathComponent("message/message_0.db")) ?? 0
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

    // MARK: - Incremental Decryption & Atomic WAL Patch Cache

    /// Ensures the decrypted cache copy of `sourceDBURL` (including any committed WAL frames) is up to date.
    public func ensureDecryptedDatabase(
        sourceDBURL: URL,
        accountID: String,
        relativeCachePath: String,
        rawKey: Data
    ) throws -> URL {
        let fm = FileManager.default
        guard fm.fileExists(atPath: sourceDBURL.path) else {
            throw WeChatReaderError.databaseNotAccessible("未找到微信数据库文件：\(sourceDBURL.lastPathComponent)")
        }

        let dstURL = cacheRootURL
            .appendingPathComponent(accountID, isDirectory: true)
            .appendingPathComponent(relativeCachePath)
        let dbMTimeSidecar = dstURL.appendingPathExtension("mtime")
        let keyHashSidecar = dstURL.appendingPathExtension("keyhash")
        let walMTimeSidecar = dstURL.appendingPathExtension("wal_mtime")
        let walFailedSidecar = dstURL.appendingPathExtension("wal_failed")
        let saltSidecar = dstURL.appendingPathExtension("salt")

        let currentDBMTime = Self.fileMTimeNanos(sourceDBURL) ?? 0
        let currentKeyHash = SHA256.hash(data: rawKey).map { String(format: "%02x", $0) }.joined()
        let cachedDBMTime = (try? String(contentsOf: dbMTimeSidecar, encoding: .utf8)).flatMap(Int64.init)
        let cachedKeyHash = try? String(contentsOf: keyHashSidecar, encoding: .utf8)
        var dbSalt: Data?

        if !fm.fileExists(atPath: dstURL.path) || cachedDBMTime != currentDBMTime || cachedKeyHash != currentKeyHash {
            do {
                let salt = try WeChatSQLCipherDecryptor.decryptDatabaseFile(
                    sourceURL: sourceDBURL,
                    destinationURL: dstURL,
                    rawKey: rawKey
                )
                dbSalt = salt
                try? salt.write(to: saltSidecar, options: .atomic)
            } catch WeChatDecryptError.alreadyPlaintext {
                dbSalt = nil
                try? fm.removeItem(at: saltSidecar)
            }
            try? String(currentDBMTime).write(to: dbMTimeSidecar, atomically: true, encoding: .utf8)
            try? currentKeyHash.write(to: keyHashSidecar, atomically: true, encoding: .utf8)
            try? fm.removeItem(at: walMTimeSidecar)
            try? fm.removeItem(at: walFailedSidecar)
        } else {
            dbSalt = try? Data(contentsOf: saltSidecar)
            if dbSalt == nil {
                dbSalt = try? WeChatSQLCipherDecryptor.readDatabaseSalt(from: sourceDBURL)
                if let dbSalt {
                    try? dbSalt.write(to: saltSidecar, options: .atomic)
                }
            }
        }

        // Apply WAL patch incrementally whenever `<sourceDB>-wal` exists and changed.
        let walURL = URL(fileURLWithPath: sourceDBURL.path + "-wal")
        if fm.fileExists(atPath: walURL.path), let salt = dbSalt {
            let currentWALMTime = Self.fileMTimeNanos(walURL) ?? 0
            let cachedWALMTime = (try? String(contentsOf: walMTimeSidecar, encoding: .utf8)).flatMap(Int64.init)
            let failSignature = "\(currentDBMTime):\(currentWALMTime)"
            let lastFailSignature = try? String(contentsOf: walFailedSidecar, encoding: .utf8)

            if cachedWALMTime != currentWALMTime && lastFailSignature != failSignature {
                do {
                    _ = try WeChatSQLCipherDecryptor.patchWAL(
                        walURL: walURL,
                        intoDecryptedDB: dstURL,
                        dbSalt: salt,
                        rawKey: rawKey
                    )
                    try? String(currentWALMTime).write(to: walMTimeSidecar, atomically: true, encoding: .utf8)
                    try? fm.removeItem(at: walFailedSidecar)
                } catch let err as WeChatDecryptError {
                    switch err {
                    case .hmacVerificationFailed, .aesDecryptFailed, .invalidWALHeader:
                        // Content failure on this exact (db, wal) pair: avoid spinning until either file changes.
                        try? failSignature.write(to: walFailedSidecar, atomically: true, encoding: .utf8)
                    default:
                        break
                    }
                } catch {
                    // Transient I/O race while WeChat is writing WAL: retry next cycle without marking failed.
                }
            }
        }
        return dstURL
    }

    public func clearDecryptedCache(for accountID: String? = nil) {
        let fm = FileManager.default
        if let accountID, !accountID.isEmpty {
            try? fm.removeItem(at: cacheRootURL.appendingPathComponent(accountID, isDirectory: true))
            cachedXorKeyByAccount.removeValue(forKey: accountID)
            cachedAutoV2KeyByAccount.removeValue(forKey: accountID)
        } else {
            try? fm.removeItem(at: cacheRootURL)
            try? fm.removeItem(at: decodedImageCacheURL)
            cachedXorKeyByAccount.removeAll()
            cachedAutoV2KeyByAccount.removeAll()
        }
    }

    // MARK: - Connection Test & Session / Contact Enumeration

    public struct ConnectionTestSummary: Sendable {
        public let accountID: String
        public let groupCount: Int
        public let subscriptionCount: Int
        public let messageShardCount: Int
    }

    /// Validates that the user-provided 64-char DB key cleanly decrypts `contact.db`, `session.db`, and `message_0.db`.
    public func testConnection(config: WeChatSyncConfig) throws -> ConnectionTestSummary {
        let rawKey = try WeChatSQLCipherDecryptor.parseRawKey(hex: config.dbKeyHex)
        let account = try Self.resolveAccount(config: config)
        let sessions = try loadSessionsAndContacts(account: account, rawKey: rawKey)
        let shards = discoverMessageShards(dbStorageURL: account.dbStorageURL)
        if let firstShard = shards.first {
            _ = try ensureDecryptedDatabase(
                sourceDBURL: firstShard.sourceURL,
                accountID: account.id,
                relativeCachePath: firstShard.relativePath,
                rawKey: rawKey
            )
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

        let contactDBURL = try ensureDecryptedDatabase(
            sourceDBURL: contactSource,
            accountID: account.id,
            relativeCachePath: "contact/contact.db",
            rawKey: rawKey
        )
        let sessionDBURL: URL? = FileManager.default.fileExists(atPath: sessionSource.path)
            ? try? ensureDecryptedDatabase(
                sourceDBURL: sessionSource,
                accountID: account.id,
                relativeCachePath: "session/session.db",
                rawKey: rawKey
            )
            : nil

        let contactsByUsername = try readContactsMap(from: contactDBURL)
        let sessionsByUsername = try sessionDBURL.map(readSessionsMap(from:)) ?? [:]

        var allUsernames = Set(contactsByUsername.keys)
        allUsernames.formUnion(sessionsByUsername.keys)

        // Filter out internal system holders that aren't real groups/official accounts.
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

            // Skip unnamed raw `@chatroom` entries with zero session history to keep the picker clean.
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

    // MARK: - Message Fetching (Incremental `afterSortSeq`, Gap Lookback, and Historical Replay)

    /// Computes a lightweight fingerprint across `db_storage/message/` and `session/` `.db` & `-wal` mtimes
    /// so the polling watcher can skip work in <0.2ms when WeChat hasn't written anything new.
    public static func computeDirectoryChangeFingerprint(dbStorageURL: URL) -> String {
        let fm = FileManager.default
        var parts: [String] = []
        for sub in ["message", "session"] {
            let dir = dbStorageURL.appendingPathComponent(sub, isDirectory: true)
            guard let files = try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey],
                options: [.skipsHiddenFiles]
            ) else {
                continue
            }
            for file in files.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                let name = file.lastPathComponent
                guard name.hasSuffix(".db") || name.hasSuffix(".db-wal") else { continue }
                let mtime = fileMTimeNanos(file) ?? 0
                let size = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                parts.append("\(sub)/\(name):\(mtime):\(size)")
            }
        }
        return parts.joined(separator: "|")
    }

    /// Returns the highest `(sortSeq, createTime, serverID)` across all message shards for each talker.
    /// Used to initialize watermarks cleanly when a user enables a new WeChat group or subscription account.
    public func fetchMaxCursors(
        for targets: [WeChatMonitoredTarget],
        account: WeChatAccountCandidate,
        rawKey: Data
    ) throws -> [String: WeChatSyncCursor] {
        guard !targets.isEmpty else { return [:] }
        let shards = try decryptedMessageShards(account: account, rawKey: rawKey)
        var out: [String: WeChatSyncCursor] = [:]

        for shardURL in shards {
            let queue = try openReadOnlySQLite(at: shardURL)
            try queue.read { db in
                for target in targets {
                    let tableName = "Msg_\(WeChatImageDecoder.md5Hex(target.username))"
                    guard try tableExists(tableName, in: db) else { continue }
                    if let row = try Row.fetchOne(
                        db,
                        sql: "SELECT MAX(sort_seq) AS max_seq, MAX(create_time) AS max_ts, MAX(server_id) AS max_srv FROM [\(tableName)]"
                    ) {
                        let seq: Int64 = row["max_seq"] ?? 0
                        let ts: Int64 = row["max_ts"] ?? 0
                        let srv: Int64 = row["max_srv"] ?? 0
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
        }
        return out
    }

    /// Fetches all new decoded messages for `target` with `sort_seq > afterSortSeq` across ALL shards
    /// (paginating internally until drained so large offline bursts after WeChat restarts are never truncated).
    public func fetchMessagesAfter(
        target: WeChatMonitoredTarget,
        afterSortSeq: Int64,
        account: WeChatAccountCandidate,
        config: WeChatSyncConfig,
        rawKey: Data,
        decodeImages: Bool = true
    ) throws -> [WeChatDecodedMessage] {
        let shards = try decryptedMessageShards(account: account, rawKey: rawKey)
        let contactNames = (try? loadContactDisplayNames(account: account, rawKey: rawKey)) ?? [:]
        let tableName = "Msg_\(WeChatImageDecoder.md5Hex(target.username))"

        var collected: [WeChatDecodedMessage] = []
        for shardURL in shards {
            let queue = try openReadOnlySQLite(at: shardURL)
            let shardMsgs = try readRowsFromShard(
                queue: queue,
                tableName: tableName,
                target: target,
                whereClause: "m.sort_seq > ?",
                arguments: [afterSortSeq],
                orderBy: "m.sort_seq ASC, m.create_time ASC, m.server_id ASC",
                limit: nil,
                contactNames: contactNames
            )
            collected.append(contentsOf: shardMsgs)
        }

        let sorted = deduplicateAndSort(collected)
        if decodeImages {
            return attachDecodedImages(to: sorted, account: account, config: config)
        }
        return sorted
    }

    /// Fetches all decoded messages for `target` within `[fromDate, toDate]` across ALL shards.
    /// Used both for historical replay (`RescanSheet`) and the 72-hour gap-safety overlap lookback.
    public func fetchMessagesInTimeRange(
        target: WeChatMonitoredTarget,
        from startDate: Date,
        to endDate: Date,
        account: WeChatAccountCandidate,
        config: WeChatSyncConfig,
        rawKey: Data,
        decodeImages: Bool = true
    ) throws -> [WeChatDecodedMessage] {
        let startUnix = Int64(floor(startDate.timeIntervalSince1970))
        let endUnix = Int64(ceil(endDate.timeIntervalSince1970))
        let shards = try decryptedMessageShards(account: account, rawKey: rawKey)
        let contactNames = (try? loadContactDisplayNames(account: account, rawKey: rawKey)) ?? [:]
        let tableName = "Msg_\(WeChatImageDecoder.md5Hex(target.username))"

        var collected: [WeChatDecodedMessage] = []
        for shardURL in shards {
            let queue = try openReadOnlySQLite(at: shardURL)
            let shardMsgs = try readRowsFromShard(
                queue: queue,
                tableName: tableName,
                target: target,
                whereClause: "m.create_time >= ? AND m.create_time <= ?",
                arguments: [startUnix, endUnix],
                orderBy: "m.create_time ASC, m.sort_seq ASC, m.server_id ASC",
                limit: nil,
                contactNames: contactNames
            )
            collected.append(contentsOf: shardMsgs)
        }

        let sorted = deduplicateAndSort(collected)
        if decodeImages {
            return attachDecodedImages(to: sorted, account: account, config: config)
        }
        return sorted
    }

    /// Fetches the latest N decoded messages for a talker (used by the Settings picker preview button).
    public func fetchLatestPreview(
        target: WeChatMonitoredTarget,
        limit: Int = 5,
        account: WeChatAccountCandidate,
        config: WeChatSyncConfig,
        rawKey: Data
    ) throws -> [WeChatDecodedMessage] {
        let shards = try decryptedMessageShards(account: account, rawKey: rawKey)
        let contactNames = (try? loadContactDisplayNames(account: account, rawKey: rawKey)) ?? [:]
        let tableName = "Msg_\(WeChatImageDecoder.md5Hex(target.username))"

        var collected: [WeChatDecodedMessage] = []
        for shardURL in shards {
            let queue = try openReadOnlySQLite(at: shardURL)
            let shardMsgs = try readRowsFromShard(
                queue: queue,
                tableName: tableName,
                target: target,
                whereClause: "1 = 1",
                arguments: [],
                orderBy: "m.create_time DESC, m.sort_seq DESC",
                limit: limit * 2,
                contactNames: contactNames
            )
            collected.append(contentsOf: shardMsgs)
        }
        let sortedDesc = deduplicateAndSort(collected).reversed()
        return Array(sortedDesc.prefix(limit))
    }

    // MARK: - Internal Shard Discovery & SQL Readers

    private struct ShardFile {
        let sourceURL: URL
        let relativePath: String
    }

    private func discoverMessageShards(dbStorageURL: URL) -> [ShardFile] {
        let fm = FileManager.default
        var shards: [ShardFile] = []

        // Primary shards: `message/message_<N>.db` and any `message/biz_message*.db`.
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

        // Also check sibling `biz/` directory if present on newer WeChat 4.x builds.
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

    /// Propagates decryption/I/O errors cleanly so wrong keys or locked shards never silently
    /// corrupt baseline cursors to `0` or skip messages in hot shards.
    private func decryptedMessageShards(account: WeChatAccountCandidate, rawKey: Data) throws -> [URL] {
        let shards = discoverMessageShards(dbStorageURL: account.dbStorageURL)
        var urls: [URL] = []
        urls.reserveCapacity(shards.count)
        for shard in shards {
            let decrypted = try ensureDecryptedDatabase(
                sourceDBURL: shard.sourceURL,
                accountID: account.id,
                relativeCachePath: shard.relativePath,
                rawKey: rawKey
            )
            urls.append(decrypted)
        }
        return urls
    }

    private func loadContactDisplayNames(account: WeChatAccountCandidate, rawKey: Data) throws -> [String: String] {
        let contactSource = account.dbStorageURL.appendingPathComponent("contact/contact.db")
        let contactURL = try ensureDecryptedDatabase(
            sourceDBURL: contactSource,
            accountID: account.id,
            relativeCachePath: "contact/contact.db",
            rawKey: rawKey
        )
        let contacts = try readContactsMap(from: contactURL)
        var names: [String: String] = [:]
        for (username, info) in contacts {
            let display = [info.remark, info.nickName, info.alias, username].first(where: { !$0.isEmpty }) ?? username
            names[username] = display
        }
        return names
    }

    private struct ContactInfo {
        let remark: String
        let nickName: String
        let alias: String
        let verifyFlag: Int
        let avatarURL: String?
    }

    private func readContactsMap(from dbURL: URL) throws -> [String: ContactInfo] {
        let queue = try openReadOnlySQLite(at: dbURL)
        return try queue.read { db in
            guard try tableExists("contact", in: db) else { return [:] }
            let cols = Set(try String.fetchAll(db, sql: "SELECT name FROM pragma_table_info('contact')"))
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

            let rows = try Row.fetchAll(db, sql: """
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
                guard let username: String = row["username"], !username.isEmpty else { continue }
                map[username] = ContactInfo(
                    remark: row["remark"] ?? "",
                    nickName: row["nick_name"] ?? "",
                    alias: row["alias"] ?? "",
                    verifyFlag: row["verify_flag"] ?? 0,
                    avatarURL: row["avatar_url"]
                )
            }
            return map
        }
    }

    private struct SessionInfo {
        let lastActivityAt: Date?
        let summary: String
    }

    private func readSessionsMap(from dbURL: URL) throws -> [String: SessionInfo] {
        let queue = try openReadOnlySQLite(at: dbURL)
        return try queue.read { db in
            guard try tableExists("SessionTable", in: db) else { return [:] }
            let rows = try Row.fetchAll(db, sql: """
                SELECT username, sort_timestamp, summary
                FROM SessionTable
                ORDER BY sort_timestamp DESC, username ASC
                LIMIT 10000
                """)
            var map: [String: SessionInfo] = [:]
            for row in rows {
                guard let username: String = row["username"], !username.isEmpty else { continue }
                let ts: Int64? = row["sort_timestamp"]
                let date = ts.flatMap { $0 > 0 ? Date(timeIntervalSince1970: TimeInterval($0)) : nil }
                let rawSummary: Data? = row["summary"]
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
    }

    private func readRowsFromShard(
        queue: DatabaseQueue,
        tableName: String,
        target: WeChatMonitoredTarget,
        whereClause: String,
        arguments: [DatabaseValueConvertible],
        orderBy: String,
        limit: Int?,
        contactNames: [String: String]
    ) throws -> [WeChatDecodedMessage] {
        try queue.read { db in
            guard try tableExists(tableName, in: db) else { return [] }
            let cols = Set(try String.fetchAll(db, sql: "SELECT name FROM pragma_table_info('\(tableName)')"))
            let hasName2Id = try tableExists("Name2Id", in: db)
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

            let rows = try Row.fetchAll(db, sql: sql, arguments: StatementArguments(arguments))
            var out: [WeChatDecodedMessage] = []
            for row in rows {
                let sortSeq: Int64 = row["sort_seq"] ?? 0
                let serverID: Int64 = row["server_id"] ?? 0
                let localType: Int64 = row["local_type"] ?? 0
                let sender: String = row["sender_name"] ?? ""
                let createTime: Int64 = row["create_time"] ?? 0
                let contentData: Data? = row["message_content"]
                let compressData: Data? = row["compress_content"]
                let wcdbCT: Int64? = row["wcdb_ct"]
                let packedData: Data? = row["packed_info_data"]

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
    }

    private func attachDecodedImages(
        to messages: [WeChatDecodedMessage],
        account: WeChatAccountCandidate,
        config: WeChatSyncConfig
    ) -> [WeChatDecodedMessage] {
        guard messages.contains(where: { $0.imageMD5 != nil }) else { return messages }
        try? FileManager.default.createDirectory(at: decodedImageCacheURL, withIntermediateDirectories: true)

        let v2Key: Data? = WeChatImageDecoder.parseV2AESKey(config.imageV2Key) ?? {
            if let cached = cachedAutoV2KeyByAccount[account.id] { return cached }
            if let auto = WeChatImageDecoder.discoverAutoV2AESKey(accountDirectoryURL: account.directoryURL, baseWxid: account.baseWxid) {
                cachedAutoV2KeyByAccount[account.id] = auto
                return auto
            }
            return nil
        }()

        let explicitXor = WeChatImageDecoder.parseXorKey(config.imageXorKeyHex)

        return messages.map { msg in
            guard let md5 = msg.imageMD5 else { return msg }
            guard let datURL = WeChatImageDecoder.resolveImageFile(
                accountDirectoryURL: account.directoryURL,
                talker: msg.talker,
                md5: md5
            ) else {
                return msg
            }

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
                // Transient fallback without poisoning `cachedXorKeyByAccount`.
                return WeChatImageDecoder.defaultXorKey
            }()

            guard let rawDat = try? Data(contentsOf: datURL),
                  let decoded = WeChatImageDecoder.decodeDat(rawDat, v2AESKey: v2Key, xorKey: xorKey),
                  decoded.format != .wxgf && decoded.format != .unknown else {
                return msg
            }

            let outFile = decodedImageCacheURL.appendingPathComponent("\(md5).\(decoded.format.fileExtension)")
            if !FileManager.default.fileExists(atPath: outFile.path) {
                try? decoded.data.write(to: outFile, options: .atomic)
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

    private func openReadOnlySQLite(at url: URL) throws -> DatabaseQueue {
        var config = Configuration()
        config.readonly = true
        return try DatabaseQueue(path: url.path, configuration: config)
    }

    private func tableExists(_ name: String, in db: Database) throws -> Bool {
        try Int.fetchOne(
            db,
            sql: "SELECT COUNT(*) FROM sqlite_master WHERE type = 'table' AND name = ?",
            arguments: [name]
        ) ?? 0 > 0
    }

    // MARK: - Path & File Helpers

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
            let mtime = fileMTimeNanos(wal) ?? fileMTimeNanos(db)
            if let mtime, best == nil || mtime > best!.mtime {
                best = (dir.lastPathComponent, mtime)
            }
        }
        return best?.name
    }

    private static func fileMTimeNanos(_ url: URL) -> Int64? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let date = attrs[.modificationDate] as? Date else {
            return nil
        }
        return Int64(date.timeIntervalSince1970 * 1_000_000_000)
    }
}
