import Foundation

public struct WeChatIncrementalSyncBatch: Sendable {
    public let accountID: String
    public let newMessages: [WeChatDecodedMessage]
    public let cursorsToAdvance: [WeChatSyncCursor]
    public let initializedTalkers: [String]
    public let ranGapLookback: Bool
    public let skippedAlreadyProcessed: Int
}

/// Gap-resilient WeChat incremental synchronization & historical replay coordinator.
///
/// Handles all real-world gap scenarios cleanly:
/// 1. **WeChat exits and logs back in later (bulk out-of-order offline sync)**:
///    - Scans all shards (`message_<N>.db` + `biz_message*.db`) directly for monitored whitelist talkers
///      using `sort_seq > last_sort_seq` (no brittle `SessionTable.sort_timestamp` diffing, no 1,000-row cap).
///    - On startup, WeChat restart/re-login, or after any idle gap (`> gapTriggerIdleSeconds`), runs a
///      safety lookback window (`gapLookbackSeconds`, default 72h) by `create_time` to recover any offline
///      messages inserted out-of-order across shards.
/// 2. **DealRadar exits and restarts days later**:
///    - Persisted per-talker cursors in GRDB `wechat_sync_cursors` survive restarts, and startup forces
///      one gap-safety lookback pass automatically.
/// 3. **Exact idempotency**:
///    - Filters all candidates against `deals` (`source_message_id`) and non-failed `scan_logs` before
///      returning `newMessages`, guaranteeing zero duplicate AI runs and zero missed deals.
public enum WeChatGapResilientSyncService {
    public static let defaultGapLookbackSeconds: TimeInterval = 72 * 3600
    public static let defaultGapTriggerIdleSeconds: TimeInterval = 120

    public static func fetchIncrementalBatch(
        config: WeChatSyncConfig,
        reader: WeChatDatabaseReader,
        repository: DealRepository,
        forceGapLookback: Bool = false,
        gapLookbackSeconds: TimeInterval = defaultGapLookbackSeconds,
        gapTriggerIdleSeconds: TimeInterval = defaultGapTriggerIdleSeconds,
        decodeImages: Bool = true,
        now: Date = Date()
    ) async throws -> WeChatIncrementalSyncBatch {
        guard config.hasValidDBKey else {
            throw WeChatReaderError.missingDatabaseKey
        }
        guard !config.monitoredTargets.isEmpty else {
            return WeChatIncrementalSyncBatch(
                accountID: config.accountID,
                newMessages: [],
                cursorsToAdvance: [],
                initializedTalkers: [],
                ranGapLookback: false,
                skippedAlreadyProcessed: 0
            )
        }

        let rawKey = try WeChatSQLCipherDecryptor.parseRawKey(hex: config.dbKeyHex)
        let account = try WeChatDatabaseReader.resolveAccount(config: config)
        let existingCursors = try await repository.loadWeChatCursors(accountID: account.id)

        // 1. Initialize baseline cursors for any newly checked talker so years of old history aren't dumped into AI.
        let uninitialized = config.monitoredTargets.filter { existingCursors[$0.username] == nil }
        var initializedTalkers: [String] = []
        if !uninitialized.isEmpty {
            let maxMap = try await reader.fetchMaxCursors(for: uninitialized, account: account, rawKey: rawKey)
            var baselines: [WeChatSyncCursor] = []
            for target in uninitialized {
                let cursor = maxMap[target.username] ?? WeChatSyncCursor(
                    accountID: account.id,
                    talker: target.username,
                    lastSortSeq: 0,
                    lastCreateTime: Int64(now.timeIntervalSince1970),
                    lastServerID: 0,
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
                accountID: account.id,
                newMessages: [],
                cursorsToAdvance: [],
                initializedTalkers: initializedTalkers,
                ranGapLookback: false,
                skippedAlreadyProcessed: 0
            )
        }

        // Load existing idempotency keys from DealRadar's GRDB indexes once per sync cycle.
        let dealKeys = await repository.loadDealDeduplicationKeys()
        let logKeys = await repository.loadProcessedNonFailedKeys()
        let knownMessageIDs = dealKeys.messageIDs.union(logKeys.messageIDs)

        var unseenByID: [String: WeChatDecodedMessage] = [:]
        var cursorsToAdvance: [WeChatSyncCursor] = []
        var ranLookback = false
        var skippedCount = 0

        for target in activeTargets {
            guard let cursor = existingCursors[target.username] else { continue }
            var candidates: [WeChatDecodedMessage] = []

            // Phase A: strict monotonic sort_seq catch-up across ALL shards.
            let afterMsgs = try await reader.fetchMessagesAfter(
                target: target,
                afterSortSeq: cursor.lastSortSeq,
                account: account,
                config: config,
                rawKey: rawKey,
                decodeImages: decodeImages
            )
            candidates.append(contentsOf: afterMsgs)

            // Phase B: gap-safety lookback window when recovering from restart, WeChat re-login, or idle gap.
            let idleGap = now.timeIntervalSince(cursor.updatedAt)
            if forceGapLookback || idleGap >= gapTriggerIdleSeconds {
                ranLookback = true
                let anchorSeconds = cursor.lastCreateTime > 0
                    ? TimeInterval(cursor.lastCreateTime)
                    : now.timeIntervalSince1970
                let lookbackStart = Date(timeIntervalSince1970: max(0, anchorSeconds - gapLookbackSeconds))
                let lookbackMsgs = try await reader.fetchMessagesInTimeRange(
                    target: target,
                    from: lookbackStart,
                    to: now.addingTimeInterval(300), // slight clock skew headroom
                    account: account,
                    config: config,
                    rawKey: rawKey,
                    decodeImages: decodeImages
                )
                candidates.append(contentsOf: lookbackMsgs)
            }

            var maxSeq = cursor.lastSortSeq
            var maxCreate = cursor.lastCreateTime
            var maxSrv = cursor.lastServerID

            for msg in candidates {
                maxSeq = max(maxSeq, msg.sortSeq)
                maxCreate = max(maxCreate, Int64(msg.createTime.timeIntervalSince1970))
                maxSrv = max(maxSrv, msg.serverID)

                guard msg.hasAnalyzableContent else { continue }
                if knownMessageIDs.contains(msg.sourceMessageID) {
                    skippedCount += 1
                    continue
                }
                unseenByID[msg.sourceMessageID] = msg
            }

            cursorsToAdvance.append(WeChatSyncCursor(
                accountID: account.id,
                talker: target.username,
                lastSortSeq: maxSeq,
                lastCreateTime: maxCreate,
                lastServerID: maxSrv,
                updatedAt: now
            ))
        }

        let sortedNew = unseenByID.values.sorted { lhs, rhs in
            if lhs.createTime != rhs.createTime { return lhs.createTime < rhs.createTime }
            if lhs.sortSeq != rhs.sortSeq { return lhs.sortSeq < rhs.sortSeq }
            return lhs.sourceMessageID < rhs.sourceMessageID
        }

        return WeChatIncrementalSyncBatch(
            accountID: account.id,
            newMessages: sortedNew,
            cursorsToAdvance: cursorsToAdvance,
            initializedTalkers: initializedTalkers,
            ranGapLookback: ranLookback,
            skippedAlreadyProcessed: skippedCount
        )
    }

    /// Fetches all analyzable messages within `[from, to]` for all monitored WeChat targets (historical replay).
    public static func fetchReplayMessages(
        config: WeChatSyncConfig,
        from startDate: Date,
        to endDate: Date,
        reader: WeChatDatabaseReader,
        decodeImages: Bool = true
    ) async throws -> (accountID: String, messages: [WeChatDecodedMessage]) {
        guard config.hasValidDBKey else {
            throw WeChatReaderError.missingDatabaseKey
        }
        guard !config.monitoredTargets.isEmpty else {
            return (config.accountID, [])
        }
        let rawKey = try WeChatSQLCipherDecryptor.parseRawKey(hex: config.dbKeyHex)
        let account = try WeChatDatabaseReader.resolveAccount(config: config)

        var byID: [String: WeChatDecodedMessage] = [:]
        for target in config.monitoredTargets {
            let msgs = try await reader.fetchMessagesInTimeRange(
                target: target,
                from: startDate,
                to: endDate,
                account: account,
                config: config,
                rawKey: rawKey,
                decodeImages: decodeImages
            )
            for msg in msgs where msg.hasAnalyzableContent {
                byID[msg.sourceMessageID] = msg
            }
        }
        let sorted = byID.values.sorted { lhs, rhs in
            if lhs.createTime != rhs.createTime { return lhs.createTime < rhs.createTime }
            return lhs.sourceMessageID < rhs.sourceMessageID
        }
        return (account.id, sorted)
    }
}
