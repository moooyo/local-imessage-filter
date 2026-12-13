import DealRadarCore
import Foundation

public struct WeChatIncrementalSyncBatch: Sendable {
    public let account: WeChatAccountCandidate?
    public let accountID: String
    public let newMessages: [WeChatDecodedMessage]
    public let cursorsToAdvance: [WeChatSyncCursor]
    public let initializedTalkers: [String]
    public let ranGapLookback: Bool
    public let skippedAlreadyProcessed: Int
    /// True when one or more recent (`< 90s`) image messages do not yet have a downloaded `.dat` file on disk
    /// and are holding their talker's cursor so the watcher will re-poll until WeChat finishes downloading them.
    public let hasPendingImages: Bool
    /// Per-shard `(db + wal)` fingerprints captured during this sync pass; committed ONLY after a clean cycle!
    public let shardFingerprints: [String: String]
    public let scannedShardCount: Int
    public let skippedShardCount: Int
    public let keyHash: String
    public let targetUsernames: Set<String>
}

/// Gap-resilient WeChat incremental synchronization & historical replay coordinator.
///
/// Architecture highlights:
/// 1. **Single-pass VFS reads**: opens `contact.db` once and each message shard once per poll via `WeChatSQLCipherVFS`
///    (zero plaintext `.db` copies on disk).
/// 2. **WeChat & DealRadar gap recovery**: monotonic `sort_seq` catch-up + 72-hour gap-safety overlap lookback
///    clamped to `baselineCreateTime` so pre-monitoring chat history is never dumped into AI.
/// 3. **Image-download race protection**: holds a talker's cursor strictly below any recent (`< 90s`) image message
///    whose `.dat` file has not finished downloading yet, preventing silent dropped posters.
/// 4. **Exact cross-source idempotency**: checks `deals` (including tombstones), `associated_sources`, and
///    non-failed `scan_logs` before queuing AI work.
public enum WeChatGapResilientSyncService {
    public static let defaultGapLookbackSeconds: TimeInterval = 72 * 3600
    public static let defaultGapTriggerIdleSeconds: TimeInterval = 120
    public static let imageDownloadGraceSeconds: TimeInterval = 90
    public static let defaultGroupBurstSettleSeconds: TimeInterval = 20

    public static func fetchIncrementalBatch(
        config: WeChatSyncConfig,
        reader: WeChatDatabaseReader,
        repository: DealRepository,
        forceGapLookback: Bool = false,
        forceAllShards: Bool = false,
        gapLookbackSeconds: TimeInterval = defaultGapLookbackSeconds,
        gapTriggerIdleSeconds: TimeInterval = defaultGapTriggerIdleSeconds,
        groupBurstSettleSeconds: TimeInterval = 0,
        decodeImages: Bool = false,
        now: Date = Date()
    ) async throws -> WeChatIncrementalSyncBatch {
        let account = try WeChatDatabaseReader.resolveAccount(config: config)
        let creds = config.credentials(for: account.id)
        guard creds.hasValidDBKey else {
            throw WeChatReaderError.missingDatabaseKey
        }
        guard !config.monitoredTargets.isEmpty else {
            return WeChatIncrementalSyncBatch(
                account: account,
                accountID: account.id,
                newMessages: [],
                cursorsToAdvance: [],
                initializedTalkers: [],
                ranGapLookback: false,
                skippedAlreadyProcessed: 0,
                hasPendingImages: false,
                shardFingerprints: [:],
                scannedShardCount: 0,
                skippedShardCount: 0,
                keyHash: "",
                targetUsernames: []
            )
        }

        let rawKey = try WeChatSQLCipherDecryptor.parseRawKey(hex: creds.dbKeyHex)
        let existingCursors = try await repository.loadWeChatCursors(accountID: account.id)

        // 1. Initialize baseline cursors for newly monitored talkers.
        let uninitialized = config.monitoredTargets.filter { existingCursors[$0.username] == nil }
        var initializedTalkers: [String] = []
        if !uninitialized.isEmpty {
            let maxMap = try await reader.fetchMaxCursors(for: uninitialized, account: account, rawKey: rawKey)
            var baselines: [WeChatSyncCursor] = []
            let nowUnix = Int64(now.timeIntervalSince1970)
            for target in uninitialized {
                let discovered = maxMap[target.username]
                let baselineFloor = max((discovered?.lastCreateTime ?? 0) + 1, nowUnix)
                let cursor = WeChatSyncCursor(
                    accountID: account.id,
                    talker: target.username,
                    lastSortSeq: discovered?.lastSortSeq ?? 0,
                    lastCreateTime: discovered?.lastCreateTime ?? nowUnix,
                    lastServerID: discovered?.lastServerID ?? 0,
                    baselineCreateTime: baselineFloor,
                    updatedAt: now
                )
                baselines.append(cursor)
                initializedTalkers.append(target.username)
            }
            try await repository.advanceWeChatCursors(baselines)
        }

        let activeTargets = config.monitoredTargets.filter { existingCursors[$0.username] != nil }
        guard !activeTargets.isEmpty else {
            return WeChatIncrementalSyncBatch(
                account: account,
                accountID: account.id,
                newMessages: [],
                cursorsToAdvance: [],
                initializedTalkers: initializedTalkers,
                ranGapLookback: false,
                skippedAlreadyProcessed: 0,
                hasPendingImages: false,
                shardFingerprints: [:],
                scannedShardCount: 0,
                skippedShardCount: 0,
                keyHash: "",
                targetUsernames: []
            )
        }

        // 2. Build single-pass batch queries across all active targets.
        var queries: [WeChatDatabaseReader.TargetIncrementalQuery] = []
        var ranLookback = false
        for target in activeTargets {
            guard let cursor = existingCursors[target.username] else { continue }
            let idleGap = now.timeIntervalSince(cursor.updatedAt)
            if forceGapLookback || idleGap >= gapTriggerIdleSeconds {
                ranLookback = true
                let anchorSeconds = cursor.lastCreateTime > 0
                    ? TimeInterval(cursor.lastCreateTime)
                    : now.timeIntervalSince1970
                let rawLookbackStart = max(0, anchorSeconds - gapLookbackSeconds)
                let clampedStart = cursor.baselineCreateTime > 0
                    ? max(TimeInterval(cursor.baselineCreateTime), rawLookbackStart)
                    : rawLookbackStart
                let fromUnix = Int64(floor(clampedStart))
                let toUnix = Int64(ceil(now.timeIntervalSince1970 + 300))
                queries.append(WeChatDatabaseReader.TargetIncrementalQuery(
                    target: target,
                    afterSortSeq: cursor.lastSortSeq,
                    lookbackFromUnix: fromUnix,
                    lookbackToUnix: toUnix
                ))
            } else {
                queries.append(WeChatDatabaseReader.TargetIncrementalQuery(
                    target: target,
                    afterSortSeq: cursor.lastSortSeq
                ))
            }
        }

        // Single-pass VFS read with per-shard incremental skip (forces all shards on gap lookback or explicit retry!).
        let detailedRead = try await reader.fetchBatchIncrementalDetailed(
            queries: queries,
            account: account,
            config: config,
            rawKey: rawKey,
            decodeImages: decodeImages,
            forceAllShards: forceAllShards || ranLookback
        )
        let messagesByTalker = detailedRead.messagesByTalker

        // 3. Filter against deals (including tombstones & associated_sources) and non-failed scan_logs.
        let dealKeys = await repository.loadDealDeduplicationKeys()
        let logKeys = await repository.loadProcessedNonFailedKeys()
        let knownMessageIDs = dealKeys.messageIDs.union(logKeys.messageIDs)

        var unseenByID: [String: WeChatDecodedMessage] = [:]
        var cursorsToAdvance: [WeChatSyncCursor] = []
        var skippedCount = 0
        var hasPendingImages = false

        for target in activeTargets {
            guard let cursor = existingCursors[target.username] else { continue }
            let candidates = (messagesByTalker[target.username] ?? []).sorted { lhs, rhs in
                if lhs.sortSeq != rhs.sortSeq { return lhs.sortSeq < rhs.sortSeq }
                return lhs.sourceMessageID < rhs.sourceMessageID
            }

            var maxSeq = cursor.lastSortSeq
            var maxCreate = cursor.lastCreateTime
            var maxSrv = cursor.lastServerID
            var blockedByPendingImage = false

            // Live group burst settle: when a fresh group message arrived within `groupBurstSettleSeconds` (e.g. 20s),
            // hold this talker briefly so a follow-up screenshot/path from the same sender lands in the same bundle!
            if groupBurstSettleSeconds > 0 && target.category == .group {
                let unseenNewest = candidates.last { $0.hasAnalyzableContent && !knownMessageIDs.contains($0.sourceMessageID) }
                if let newest = unseenNewest, now.timeIntervalSince(newest.createTime) < groupBurstSettleSeconds {
                    hasPendingImages = true
                    cursorsToAdvance.append(WeChatSyncCursor(
                        accountID: account.id,
                        talker: target.username,
                        lastSortSeq: cursor.lastSortSeq,
                        lastCreateTime: cursor.lastCreateTime,
                        lastServerID: cursor.lastServerID,
                        baselineCreateTime: cursor.baselineCreateTime,
                        updatedAt: cursor.updatedAt
                    ))
                    continue
                }
            }

            for msg in candidates {
                let isImageMessage = (msg.msgType == 3 && msg.imageMD5 != nil)
                let imageReady: Bool
                if isImageMessage {
                    if msg.decodedImagePath != nil {
                        imageReady = true
                    } else {
                        imageReady = await reader.hasDownloadedImageFile(for: msg, account: account)
                    }
                } else {
                    imageReady = true
                }

                // Image-download race grace window: if WeChat wrote the DB row before the `.dat` file finished
                // downloading (< 90s old), hold this talker's cursor here and retry on the next tick!
                if isImageMessage && !imageReady && !knownMessageIDs.contains(msg.sourceMessageID) {
                    let age = now.timeIntervalSince(msg.createTime)
                    if age < imageDownloadGraceSeconds {
                        blockedByPendingImage = true
                        hasPendingImages = true
                        continue
                    } else {
                        // Grace expired with no local `.dat` — skip cleanly rather than spinning forever.
                        if !blockedByPendingImage {
                            maxSeq = max(maxSeq, msg.sortSeq)
                            maxCreate = max(maxCreate, Int64(msg.createTime.timeIntervalSince1970))
                            maxSrv = max(maxSrv, msg.serverID)
                        }
                        continue
                    }
                }

                if !blockedByPendingImage {
                    maxSeq = max(maxSeq, msg.sortSeq)
                    maxCreate = max(maxCreate, Int64(msg.createTime.timeIntervalSince1970))
                    maxSrv = max(maxSrv, msg.serverID)
                }

                guard msg.hasAnalyzableContent else { continue }
                if knownMessageIDs.contains(msg.sourceMessageID) {
                    skippedCount += 1
                    continue
                }
                unseenByID[msg.sourceMessageID] = msg
            }

            // Only advance precomputed cursor up to before any pending image.
            cursorsToAdvance.append(WeChatSyncCursor(
                accountID: account.id,
                talker: target.username,
                lastSortSeq: maxSeq,
                lastCreateTime: maxCreate,
                lastServerID: maxSrv,
                baselineCreateTime: cursor.baselineCreateTime,
                updatedAt: blockedByPendingImage ? cursor.updatedAt : now
            ))
        }

        // Preserve strict `sortSeq ASC` order per talker so contiguous cursor advancement never leaps over failures!
        let sortedNew = unseenByID.values.sorted { lhs, rhs in
            if lhs.talker == rhs.talker && lhs.sortSeq != rhs.sortSeq {
                return lhs.sortSeq < rhs.sortSeq
            }
            if lhs.createTime != rhs.createTime { return lhs.createTime < rhs.createTime }
            if lhs.sortSeq != rhs.sortSeq { return lhs.sortSeq < rhs.sortSeq }
            return lhs.sourceMessageID < rhs.sourceMessageID
        }

        return WeChatIncrementalSyncBatch(
            account: account,
            accountID: account.id,
            newMessages: sortedNew,
            cursorsToAdvance: cursorsToAdvance,
            initializedTalkers: initializedTalkers,
            ranGapLookback: ranLookback,
            skippedAlreadyProcessed: skippedCount,
            hasPendingImages: hasPendingImages,
            shardFingerprints: detailedRead.shardFingerprints,
            scannedShardCount: detailedRead.scannedShardCount,
            skippedShardCount: detailedRead.skippedShardCount,
            keyHash: detailedRead.keyHash,
            targetUsernames: detailedRead.targetUsernames
        )
    }

    /// Commits per-shard fingerprints to `reader` after the caller verifies zero failures, zero cancellations,
    /// and zero pending image downloads so cold historical shards are skipped on subsequent live ticks.
    public static func commitCleanSyncCheckpoints(
        for batch: WeChatIncrementalSyncBatch,
        reader: WeChatDatabaseReader
    ) async {
        guard !batch.shardFingerprints.isEmpty, !batch.hasPendingImages else { return }
        await reader.commitScannedShardFingerprints(
            batch.shardFingerprints,
            accountID: batch.accountID,
            targetUsernames: batch.targetUsernames,
            keyHash: batch.keyHash
        )
    }

    /// Fetches all analyzable messages within `[from, to]` for all monitored WeChat targets in a single shard pass.
    /// When `maxMessages` is provided, keeps the latest `maxMessages` (by `createTime DESC`) so users can safely
    /// dry-run or bound large historical replays without scanning tens of thousands of older rows.
    public static func fetchReplayMessages(
        config: WeChatSyncConfig,
        from startDate: Date,
        to endDate: Date,
        reader: WeChatDatabaseReader,
        decodeImages: Bool = false,
        maxMessages: Int? = nil
    ) async throws -> (account: WeChatAccountCandidate, accountID: String, messages: [WeChatDecodedMessage], totalBeforeCap: Int) {
        let account = try WeChatDatabaseReader.resolveAccount(config: config)
        let creds = config.credentials(for: account.id)
        guard creds.hasValidDBKey else {
            throw WeChatReaderError.missingDatabaseKey
        }
        guard !config.monitoredTargets.isEmpty else {
            return (account, account.id, [], 0)
        }
        let rawKey = try WeChatSQLCipherDecryptor.parseRawKey(hex: creds.dbKeyHex)

        let rawMessages = try await reader.fetchBatchInTimeRange(
            targets: config.monitoredTargets,
            from: startDate,
            to: endDate,
            account: account,
            config: config,
            rawKey: rawKey,
            decodeImages: decodeImages
        )
        let analyzableAll = rawMessages.filter(\.hasAnalyzableContent)
        let totalBeforeCap = analyzableAll.count

        let capped: [WeChatDecodedMessage]
        if let maxMessages, maxMessages > 0, analyzableAll.count > maxMessages {
            // Take the latest `maxMessages` by createTime DESC, then restore chronological/sortSeq order.
            let newestFirst = analyzableAll.sorted { lhs, rhs in
                if lhs.createTime != rhs.createTime { return lhs.createTime > rhs.createTime }
                if lhs.sortSeq != rhs.sortSeq { return lhs.sortSeq > rhs.sortSeq }
                return lhs.sourceMessageID > rhs.sourceMessageID
            }
            capped = Array(newestFirst.prefix(maxMessages))
        } else {
            capped = analyzableAll
        }

        let ordered = capped.sorted { lhs, rhs in
            if lhs.talker == rhs.talker && lhs.sortSeq != rhs.sortSeq {
                return lhs.sortSeq < rhs.sortSeq
            }
            if lhs.createTime != rhs.createTime { return lhs.createTime < rhs.createTime }
            return lhs.sourceMessageID < rhs.sourceMessageID
        }
        return (account, account.id, ordered, totalBeforeCap)
    }
}
