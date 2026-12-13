import Foundation
import GRDB

extension DealRepository {

    // MARK: - One-Shot SQL-Pushed Projections

    public func queryDealSummaries(
        query: DealListQuery,
        now: Date = Date()
    ) async throws -> [DealSummaryRow] {
        try await dbPool.read { db in
            try Self.fetchDealSummaries(in: db, query: query, now: now)
        }
    }

    public func fetchSidebarIssuerCounts(now: Date = Date()) async throws -> [SidebarIssuerCount] {
        try await dbPool.read { db in
            try Self.fetchSidebarIssuerCounts(in: db, now: now)
        }
    }

    public func fetchBucketCounts(now: Date = Date()) async throws -> SidebarBucketCounts {
        try await dbPool.read { db in
            try Self.fetchBucketCounts(in: db, now: now)
        }
    }

    public func fetchAvailableRegionCounts(now: Date = Date()) async throws -> [RegionCountProjection] {
        try await dbPool.read { db in
            try Self.fetchAvailableRegionCounts(in: db, now: now)
        }
    }

    /// Reactive GRDB ValueObservation stream of non-national regional scopes present in active deals,
    /// sorted by active deal count descending so region filter pickers only surface relevant regions.
    public nonisolated func observeAvailableRegionCounts(
        nowProvider: @escaping @Sendable () -> Date = { Date() }
    ) -> AsyncThrowingStream<[RegionCountProjection], Error> {
        let observation = ValueObservation.trackingConstantRegion { db in
            try Self.fetchAvailableRegionCounts(in: db, now: nowProvider())
        }
        return makeStream(from: observation)
    }

    public func fetchDealDetail(id: UUID) async throws -> DealDetailProjection? {
        let attachments = self.attachments
        return try await dbPool.read { db in
            try Self.fetchDealDetail(in: db, id: id, attachments: attachments)
        }
    }

    // MARK: - Reactive GRDB ValueObservation Streams (Dynamic Clock Evaluation)

    /// SQL-pushed list stream; joins `deals_fts` in-SQL when `searchQuery.count >= 3`
    /// and uses escaped `LIKE` fallback for 1-2 character queries.
    /// Evaluates `nowProvider()` inside each observation fetch so midnight expiry never freezes.
    public nonisolated func observeDealSummaries(
        query: DealListQuery,
        nowProvider: @escaping @Sendable () -> Date = { Date() }
    ) -> AsyncThrowingStream<[DealSummaryRow], Error> {
        let observation = ValueObservation.tracking { db in
            try Self.fetchDealSummaries(in: db, query: query, now: nowProvider())
        }
        return makeStream(from: observation)
    }

    /// Single `GROUP BY domain, issuer_name` stream for dynamic sidebar issuer tabs.
    public nonisolated func observeSidebarIssuerCounts(
        nowProvider: @escaping @Sendable () -> Date = { Date() }
    ) -> AsyncThrowingStream<[SidebarIssuerCount], Error> {
        let observation = ValueObservation.trackingConstantRegion { db in
            try Self.fetchSidebarIssuerCounts(in: db, now: nowProvider())
        }
        return makeStream(from: observation)
    }

    /// Single conditional-SUM stream for all sidebar badge counts.
    public nonisolated func observeBucketCounts(
        nowProvider: @escaping @Sendable () -> Date = { Date() }
    ) -> AsyncThrowingStream<SidebarBucketCounts, Error> {
        let observation = ValueObservation.trackingConstantRegion { db in
            try Self.fetchBucketCounts(in: db, now: nowProvider())
        }
        return makeStream(from: observation)
    }

    /// Full relational hydration stream for ONLY the currently inspected deal.
    public nonisolated func observeDealDetail(
        id: UUID
    ) -> AsyncThrowingStream<DealDetailProjection?, Error> {
        let attachments = self.attachments
        let observation = ValueObservation.tracking { db in
            try Self.fetchDealDetail(in: db, id: id, attachments: attachments)
        }
        return makeStream(from: observation)
    }

    /// Reactive queue for pending transaction match confirmations.
    public nonisolated func observePendingTransactionMatches() -> AsyncThrowingStream<[PendingTransactionMatchProjection], Error> {
        let observation = ValueObservation.trackingConstantRegion { db in
            try Self.fetchPendingTransactionMatches(in: db)
        }
        return makeStream(from: observation)
    }

    /// Top active highlights for macOS MenuBarPopoverView, ordered according to `sortOrder` (defaults to `.newest`).
    public nonisolated func observeMenuBarHighlights(
        limit: Int = 5,
        sortOrder: DealSortOrder = .newest,
        nowProvider: @escaping @Sendable () -> Date = { Date() }
    ) -> AsyncThrowingStream<[DealSummaryRow], Error> {
        let observation = ValueObservation.tracking { db in
            try Self.fetchMenuBarHighlights(in: db, limit: limit, sortOrder: sortOrder, now: nowProvider())
        }
        return makeStream(from: observation)
    }

    /// Archived deals stream for iOS (`done || ignored || effectivelyExpired`), ordered by `updated_at DESC`.
    public nonisolated func observeArchivedDealSummaries(
        nowProvider: @escaping @Sendable () -> Date = { Date() }
    ) -> AsyncThrowingStream<[DealSummaryRow], Error> {
        let observation = ValueObservation.tracking { db in
            try Self.fetchArchivedDealSummaries(in: db, now: nowProvider())
        }
        return makeStream(from: observation)
    }

    /// Cumulative recorded campaign earnings & archived cycle count (single SQL aggregate, zero DealItem hydration).
    public nonisolated func observeCampaignEarningsSummary() -> AsyncThrowingStream<CampaignEarningsSummary, Error> {
        let observation = ValueObservation.trackingConstantRegion { db in
            try Self.fetchCampaignEarningsSummary(in: db)
        }
        return makeStream(from: observation)
    }

    /// One-shot snapshot of dirty sync queue, durable outbox tasks, and local attachment cache footprint.
    public func fetchSyncHealth() async throws -> SyncHealthProjection {
        try await dbPool.read { db in
            try Self.fetchSyncHealth(in: db)
        }
    }

    /// Reactive GRDB ValueObservation stream tracking pending sync count, durable outbox queue, and attachment footprint.
    public nonisolated func observeSyncHealth() -> AsyncThrowingStream<SyncHealthProjection, Error> {
        let observation = ValueObservation.trackingConstantRegion { db in
            try Self.fetchSyncHealth(in: db)
        }
        return makeStream(from: observation)
    }

    /// Reactive GRDB ValueObservation stream for active airline campaigns (`.campaign` rows where `domain = 'airline'`)
    /// surfaced directly inside the Airline Mileage Workspace so users can track segment & mileage challenges seamlessly.
    public nonisolated func observeActiveAirlineCampaigns() -> AsyncThrowingStream<[DealSummaryRow], Error> {
        let observation = ValueObservation.trackingConstantRegion { db in
            let allActive = try Self.fetchDealSummaries(
                in: db,
                query: DealListQuery(destination: .activeCampaigns, sortOrder: .newest),
                now: Date()
            )
            return allActive.filter { $0.domain == .airline }
        }
        return makeStream(from: observation)
    }

    internal nonisolated func makeStream<T: Sendable>(
        from observation: ValueObservation<ValueReducers.Fetch<T>>
    ) -> AsyncThrowingStream<T, Error> {
        let pool = self.dbPool
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    for try await value in observation.values(in: pool) {
                        if Task.isCancelled { break }
                        continuation.yield(value)
                    }
                    continuation.finish()
                } catch {
                    if !Task.isCancelled {
                        continuation.finish(throwing: error)
                    } else {
                        continuation.finish()
                    }
                }
            }
            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }

    // MARK: - Core SQL Queries (1:1 Derived Expiration Parity with Swift)

    private static let summarySelectColumnsSQL = """
        d.id,
        d.offer_kind,
        d.domain,
        d.issuer_name,
        d.title,
        d.benefit_summary,
        CASE
            WHEN instr(d.conditions, char(10)) > 0 THEN substr(d.conditions, 1, instr(d.conditions, char(10)) - 1)
            ELSE d.conditions
        END AS first_condition,
        d.lifecycle_state,
        d.expire_time,
        d.raw_time_text,
        d.discovered_at,
        d.updated_at,
        d.is_read,
        d.user_edited,
        d.needs_review,
        d.source_kind,
        d.sender,
        d.source_message_id,
        d.region_scope,
        (SELECT COUNT(*) FROM associated_sources s WHERE s.deal_id = d.id) AS associated_source_count,
        cr.recurrence,
        cr.progress_unit,
        cr.verified_value,
        cr.estimated_delta,
        cr.current_value,
        COALESCE(
            NULLIF(cr.target_value, 0),
            (SELECT MAX(ct.target_value) FROM campaign_tiers ct WHERE ct.deal_id = d.id AND ct.is_deleted = 0),
            0
        ) AS target_value,
        cr.active_period_key,
        (SELECT COUNT(*) FROM transaction_matches tm WHERE tm.deal_id = d.id AND tm.status = 'pendingConfirm') AS pending_match_count,
        (SELECT ae.value FROM action_entries ae
         WHERE ae.deal_id = d.id AND ae.is_deleted = 0
           AND ae.kind IN ('link', 'qrCode')
           AND (ae.value LIKE 'http://%' OR ae.value LIKE 'https://%' OR ae.value LIKE 'www.%')
         ORDER BY CASE WHEN ae.kind = 'link' THEN 0 ELSE 1 END ASC, ae.sort_order ASC
         LIMIT 1) AS primary_link_value,
        (SELECT ae.value FROM action_entries ae
         WHERE ae.deal_id = d.id AND ae.is_deleted = 0
           AND ae.kind IN ('couponCode', 'passphrase')
           AND length(trim(ae.value)) > 0
         ORDER BY ae.sort_order ASC
         LIMIT 1) AS primary_code_value
    """

    internal static func fetchDealSummaries(
        in db: Database,
        query: DealListQuery,
        now: Date
    ) throws -> [DealSummaryRow] {
        if query.destination == .scanLog || query.destination == .failedLogs || query.destination == .mileage {
            return []
        }

        let nowEpoch = now.timeIntervalSince1970
        let in48hEpoch = nowEpoch + 48 * 3600
        let expiredExpr = DealExpirationSQL.isEffectivelyExpiredSQL(nowExpr: ":now")

        var joins: [String] = [
            "LEFT JOIN campaign_rules cr ON cr.deal_id = d.id"
        ]
        var whereClauses: [String] = ["d.is_deleted = 0"]
        var params: [String: (any DatabaseValueConvertible)?] = ["now": nowEpoch]

        // Destination filter
        switch query.destination {
        case .pendingRewards:
            whereClauses.append("d.offer_kind = 'reward'")
            whereClauses.append("d.lifecycle_state = 'available'")
            whereClauses.append("NOT \(expiredExpr)")
        case .activeCampaigns:
            whereClauses.append("d.offer_kind = 'campaign'")
            whereClauses.append("d.lifecycle_state IN ('pending_enrollment', 'in_progress', 'awaiting_payout')")
            whereClauses.append("NOT \(expiredExpr)")
        case .expiringSoon:
            whereClauses.append("d.lifecycle_state IN \(DealExpirationSQL.actionableStatesSQL)")
            whereClauses.append("d.expire_time IS NOT NULL AND d.expire_time > :now AND d.expire_time <= :in48h")
            params["in48h"] = in48hEpoch
        case .completed:
            whereClauses.append("d.lifecycle_state IN \(DealExpirationSQL.terminalDoneStatesSQL)")
        case .allDeals:
            whereClauses.append("NOT \(expiredExpr)")
        case .issuer(let domain, let name):
            whereClauses.append("d.domain = :issuerDomain AND d.issuer_name = :issuerName")
            whereClauses.append("NOT \(expiredExpr)")
            params["issuerDomain"] = domain.rawValue
            params["issuerName"] = name
        case .expired:
            whereClauses.append(expiredExpr)
        case .scanLog, .failedLogs, .mileage:
            return []
        }

        if let offerKindFilter = query.offerKindFilter {
            whereClauses.append("d.offer_kind = :offerKind")
            params["offerKind"] = offerKindFilter.rawValue
        }

        if query.hideCompletedInOverview {
            switch query.destination {
            case .allDeals, .issuer:
                whereClauses.append("d.lifecycle_state IN \(DealExpirationSQL.actionableStatesSQL)")
            default:
                break
            }
        }

        if let sourceFilter = query.sourceFilter {
            switch sourceFilter {
            case .messages:
                whereClauses.append("d.source_kind = 'messages'")
            case .wechatAll:
                whereClauses.append("d.source_kind = 'wechat'")
            case .wechatGroup:
                whereClauses.append("d.source_kind = 'wechat' AND COALESCE(d.source_message_id, '') LIKE '%@chatroom%'")
            case .wechatSubscription:
                whereClauses.append("d.source_kind = 'wechat' AND COALESCE(d.source_message_id, '') NOT LIKE '%@chatroom%'")
            case .manual:
                whereClauses.append("d.source_kind IN ('manualPaste', 'manualImage', 'snippetRescan')")
            }
        }

        switch query.regionFilter {
        case .all:
            break
        case .nationalOnly:
            whereClauses.append("d.region_scope = :nationalScope")
            params["nationalScope"] = RegionExtractor.nationalScope
        case .region(let name, let includeNational):
            let matchedValues = RegionExtractor.matchingRegionValues(for: name, includeNational: includeNational)
            if !matchedValues.isEmpty {
                var placeholders: [String] = []
                for (idx, val) in matchedValues.enumerated() {
                    let key = "regionVal_\(idx)"
                    placeholders.append(":\(key)")
                    params[key] = val
                }
                whereClauses.append("d.region_scope IN (\(placeholders.joined(separator: ", ")))")
            }
        }

        if let allowedBanks = query.allowedBankIssuers, !allowedBanks.isEmpty {
            let sortedBanks = allowedBanks.sorted()
            var placeholders: [String] = []
            for (idx, bank) in sortedBanks.enumerated() {
                let key = "bankIssuer_\(idx)"
                placeholders.append(":\(key)")
                params[key] = bank
            }
            whereClauses.append("(d.domain != 'bank' OR d.issuer_name IN (\(placeholders.joined(separator: ", "))))")
        }

        let trimmedSearch = query.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedSearch.isEmpty {
            if trimmedSearch.count >= 3 {
                joins.append("JOIN deals_fts ON deals_fts.rowid = d.fts_rowid")
                whereClauses.append("deals_fts MATCH :ftsPhrase")
                params["ftsPhrase"] = SchemaMigrations.escapedFTS5Phrase(for: trimmedSearch)
            } else {
                whereClauses.append("""
                (
                    d.issuer_name     LIKE :likePattern ESCAPE '\\' OR
                    d.title           LIKE :likePattern ESCAPE '\\' OR
                    d.benefit_summary LIKE :likePattern ESCAPE '\\' OR
                    d.conditions      LIKE :likePattern ESCAPE '\\' OR
                    d.action_values   LIKE :likePattern ESCAPE '\\' OR
                    d.raw_text        LIKE :likePattern ESCAPE '\\' OR
                    d.ocr_text        LIKE :likePattern ESCAPE '\\'
                )
                """)
                params["likePattern"] = SchemaMigrations.escapedLikePattern(for: trimmedSearch)
            }
        }

        let orderBySQL: String
        switch query.sortOrder {
        case .expiringSoon:
            orderBySQL = """
            CASE WHEN d.lifecycle_state IN \(DealExpirationSQL.terminalDoneStatesSQL) THEN 1 ELSE 0 END ASC,
            CASE WHEN d.expire_time IS NULL THEN 1 ELSE 0 END ASC,
            d.expire_time ASC,
            d.discovered_at DESC
            """
        case .newest:
            orderBySQL = "d.discovered_at DESC"
        }

        let sql = """
        SELECT
        \(summarySelectColumnsSQL)
        FROM deals d
        \(joins.joined(separator: "\n"))
        WHERE \(whereClauses.joined(separator: " AND "))
        ORDER BY \(orderBySQL)
        """

        return try DealSummaryRow.fetchAll(db, sql: sql, arguments: StatementArguments(params))
    }

    internal static func fetchAvailableRegionCounts(
        in db: Database,
        now: Date
    ) throws -> [RegionCountProjection] {
        let expiredExpr = DealExpirationSQL.isEffectivelyExpiredSQL(nowExpr: ":now")
        let sql = """
        SELECT
            d.region_scope,
            COUNT(*) AS active_count
        FROM deals d
        LEFT JOIN campaign_rules cr ON cr.deal_id = d.id
        WHERE d.is_deleted = 0
          AND d.region_scope != :nationalScope
          AND NOT \(expiredExpr)
        GROUP BY d.region_scope
        ORDER BY active_count DESC, d.region_scope ASC
        """
        return try RegionCountProjection.fetchAll(
            db,
            sql: sql,
            arguments: [
                "now": now.timeIntervalSince1970,
                "nationalScope": RegionExtractor.nationalScope
            ]
        )
    }

    internal static func fetchMenuBarHighlights(
        in db: Database,
        limit: Int,
        sortOrder: DealSortOrder = .newest,
        now: Date
    ) throws -> [DealSummaryRow] {
        let nowEpoch = now.timeIntervalSince1970
        let expiredExpr = DealExpirationSQL.isEffectivelyExpiredSQL(nowExpr: ":now")
        let orderBySQL: String
        switch sortOrder {
        case .newest:
            orderBySQL = "d.discovered_at DESC"
        case .expiringSoon:
            orderBySQL = """
            CASE WHEN d.expire_time IS NULL THEN 1 ELSE 0 END ASC,
            d.expire_time ASC,
            d.discovered_at DESC
            """
        }
        let sql = """
        SELECT
        \(summarySelectColumnsSQL)
        FROM deals d
        LEFT JOIN campaign_rules cr ON cr.deal_id = d.id
        WHERE d.is_deleted = 0
          AND d.lifecycle_state IN \(DealExpirationSQL.actionableStatesSQL)
          AND NOT \(expiredExpr)
        ORDER BY \(orderBySQL)
        LIMIT :limit
        """
        return try DealSummaryRow.fetchAll(
            db,
            sql: sql,
            arguments: ["now": nowEpoch, "limit": limit]
        )
    }

    internal static func fetchArchivedDealSummaries(
        in db: Database,
        now: Date
    ) throws -> [DealSummaryRow] {
        let expiredExpr = DealExpirationSQL.isEffectivelyExpiredSQL(nowExpr: ":now")
        let sql = """
        SELECT
        \(summarySelectColumnsSQL)
        FROM deals d
        LEFT JOIN campaign_rules cr ON cr.deal_id = d.id
        WHERE d.is_deleted = 0
          AND (
              d.lifecycle_state IN \(DealExpirationSQL.terminalDoneStatesSQL)
              OR d.lifecycle_state IN \(DealExpirationSQL.ignoredStatesSQL)
              OR \(expiredExpr)
          )
        ORDER BY d.updated_at DESC
        """
        return try DealSummaryRow.fetchAll(db, sql: sql, arguments: ["now": now.timeIntervalSince1970])
    }

    internal static func fetchCampaignEarningsSummary(in db: Database) throws -> CampaignEarningsSummary {
        let row = try Row.fetchOne(
            db,
            sql: """
            SELECT
                COALESCE(SUM(cc.earned_value_cny), 0.0) AS total_earned,
                COUNT(*) AS cycles_count
            FROM campaign_cycles cc
            JOIN deals d ON d.id = cc.deal_id
            WHERE cc.is_deleted = 0 AND d.is_deleted = 0
            """
        )
        return CampaignEarningsSummary(
            totalRecordedEarningsCNY: row?["total_earned"] ?? 0.0,
            completedCyclesCount: row?["cycles_count"] ?? 0
        )
    }

    internal static func fetchSidebarIssuerCounts(
        in db: Database,
        now: Date
    ) throws -> [SidebarIssuerCount] {
        let expiredExpr = DealExpirationSQL.isEffectivelyExpiredSQL(nowExpr: ":now")
        let sql = """
        SELECT
            d.domain,
            d.issuer_name,
            SUM(CASE WHEN d.lifecycle_state IN \(DealExpirationSQL.actionableStatesSQL) THEN 1 ELSE 0 END) AS active_count,
            COUNT(*) AS total_count
        FROM deals d
        LEFT JOIN campaign_rules cr ON cr.deal_id = d.id
        WHERE d.is_deleted = 0
          AND NOT \(expiredExpr)
        GROUP BY d.domain, d.issuer_name
        ORDER BY active_count DESC, total_count DESC, d.issuer_name ASC
        """
        return try SidebarIssuerCount.fetchAll(db, sql: sql, arguments: ["now": now.timeIntervalSince1970])
    }

    internal static func fetchBucketCounts(
        in db: Database,
        now: Date
    ) throws -> SidebarBucketCounts {
        let nowEpoch = now.timeIntervalSince1970
        let in48hEpoch = nowEpoch + 48 * 3600
        let expiredExpr = DealExpirationSQL.isEffectivelyExpiredSQL(nowExpr: ":now")

        let row = try Row.fetchOne(
            db,
            sql: """
            SELECT
                COALESCE(SUM(CASE WHEN d.offer_kind = 'reward' AND d.lifecycle_state = 'available' AND NOT \(expiredExpr) THEN 1 ELSE 0 END), 0) AS pending_rewards,
                COALESCE(SUM(CASE WHEN d.offer_kind = 'campaign' AND d.lifecycle_state IN ('pending_enrollment', 'in_progress', 'awaiting_payout') AND NOT \(expiredExpr) THEN 1 ELSE 0 END), 0) AS active_campaigns,
                COALESCE(SUM(CASE WHEN d.lifecycle_state IN \(DealExpirationSQL.actionableStatesSQL) AND d.expire_time IS NOT NULL AND d.expire_time > :now AND d.expire_time <= :in48h THEN 1 ELSE 0 END), 0) AS expiring_soon,
                COALESCE(SUM(CASE WHEN d.lifecycle_state IN \(DealExpirationSQL.terminalDoneStatesSQL) THEN 1 ELSE 0 END), 0) AS completed,
                COALESCE(SUM(CASE WHEN \(expiredExpr) THEN 1 ELSE 0 END), 0) AS expired,
                COALESCE(SUM(CASE WHEN NOT \(expiredExpr) THEN 1 ELSE 0 END), 0) AS all_deals
            FROM deals d
            LEFT JOIN campaign_rules cr ON cr.deal_id = d.id
            WHERE d.is_deleted = 0
            """,
            arguments: ["now": nowEpoch, "in48h": in48hEpoch]
        )

        let pendingMatches = try Int.fetchOne(
            db,
            sql: "SELECT COUNT(*) FROM transaction_matches WHERE status = 'pendingConfirm'"
        ) ?? 0

        return SidebarBucketCounts(
            pendingRewards: row?["pending_rewards"] ?? 0,
            activeCampaigns: row?["active_campaigns"] ?? 0,
            expiringSoon: row?["expiring_soon"] ?? 0,
            completed: row?["completed"] ?? 0,
            expired: row?["expired"] ?? 0,
            allDeals: row?["all_deals"] ?? 0,
            pendingTransactionMatches: pendingMatches
        )
    }

    internal static func fetchDealDetail(
        in db: Database,
        id: UUID,
        attachments: AttachmentStore
    ) throws -> DealDetailProjection? {
        guard let deal = try DealRelationalMapper.hydrateDeal(id: id, in: db, attachments: attachments),
              !deal.isDeleted else {
            return nil
        }

        let progressEvents = deal.campaign?.progressEvents ?? []
        let derived = deal.campaign?.derivedProgress

        let matchRows = try TransactionMatchRow
            .filter(TransactionMatchRow.CodingKeys.dealID == id.uuidString && TransactionMatchRow.CodingKeys.status == "pendingConfirm")
            .order(TransactionMatchRow.CodingKeys.matchedAt.desc)
            .fetchAll(db)
        let pendingMatches = try hydrateMatchProjections(matchRows, in: db)

        let linkedRewards: [DealSummaryRow]
        if let rewardIDs = deal.campaign?.linkedRewardDealIDs, !rewardIDs.isEmpty {
            let placeholders = rewardIDs.map { _ in "?" }.joined(separator: ", ")
            let sql = """
            SELECT
            \(summarySelectColumnsSQL)
            FROM deals d
            LEFT JOIN campaign_rules cr ON cr.deal_id = d.id
            WHERE d.is_deleted = 0 AND d.id IN (\(placeholders))
            ORDER BY d.discovered_at DESC
            """
            linkedRewards = try DealSummaryRow.fetchAll(
                db,
                sql: sql,
                arguments: StatementArguments(rewardIDs.map(\.uuidString))
            )
        } else {
            linkedRewards = []
        }

        let urls = deal.imageFilePaths.map { URL(fileURLWithPath: $0) }
        return DealDetailProjection(
            deal: deal,
            derivedProgress: derived,
            progressEvents: progressEvents,
            pendingMatches: pendingMatches,
            linkedRewards: linkedRewards,
            attachmentURLs: urls
        )
    }

    internal static func fetchPendingTransactionMatches(
        in db: Database
    ) throws -> [PendingTransactionMatchProjection] {
        let matchRows = try TransactionMatchRow
            .filter(TransactionMatchRow.CodingKeys.status == "pendingConfirm")
            .order(TransactionMatchRow.CodingKeys.matchedAt.desc)
            .fetchAll(db)
        return try hydrateMatchProjections(matchRows, in: db)
    }

    internal static func fetchSyncHealth(in db: Database) throws -> SyncHealthProjection {
        let dirtyCount = try Int.fetchOne(
            db,
            sql: "SELECT COUNT(*) FROM deal_sync_state WHERE sync_dirty = 1"
        ) ?? 0
        let dirtyMileageCount = try Int.fetchOne(
            db,
            sql: "SELECT COUNT(*) FROM mileage_sync_state WHERE sync_dirty = 1"
        ) ?? 0

        let outboxRows = try OutboxTaskRow.order(OutboxTaskRow.CodingKeys.createdAt.asc).fetchAll(db)
        let outboxAttRows = try OutboxTaskAttachmentRow.order(OutboxTaskAttachmentRow.CodingKeys.sortOrder.asc).fetchAll(db)
        let attsByTask = Dictionary(grouping: outboxAttRows, by: \.taskID)
        let outboxTasks = outboxRows.map { row in
            OutboxTaskRecord(
                id: row.id,
                intent: row.intent,
                targetCampaignID: row.targetCampaignID,
                rawText: row.rawText,
                sourceNote: row.sourceNote,
                state: OutboxTaskState(rawValue: row.state) ?? .queued,
                retryCount: row.retryCount,
                lastError: row.lastError,
                attachmentSHAs: (attsByTask[row.id] ?? []).map(\.attachmentSHA256),
                createdAt: row.createdAt,
                updatedAt: row.updatedAt
            )
        }

        let attRow = try Row.fetchOne(
            db,
            sql: "SELECT COUNT(*) AS cnt, COALESCE(SUM(byte_size), 0) AS total_bytes FROM attachments"
        )
        let attachmentCount: Int = attRow?["cnt"] ?? 0
        let attachmentBytes: Int64 = attRow?["total_bytes"] ?? 0

        return SyncHealthProjection(
            dirtyDealsCount: dirtyCount,
            dirtyMileageCount: dirtyMileageCount,
            outboxTasks: outboxTasks,
            attachmentCount: attachmentCount,
            attachmentBytes: attachmentBytes
        )
    }

    private static func hydrateMatchProjections(
        _ matchRows: [TransactionMatchRow],
        in db: Database
    ) throws -> [PendingTransactionMatchProjection] {
        guard !matchRows.isEmpty else { return [] }
        let txnIDs = Set(matchRows.map { $0.transactionID.uuidString })
        let txnRows = try TransactionEventRow
            .filter(txnIDs.contains(TransactionEventRow.CodingKeys.id))
            .fetchAll(db)
        let txnByID: [UUID: TransactionEvent] = Dictionary(uniqueKeysWithValues: txnRows.map { row in
            (
                row.id,
                TransactionEvent(
                    id: row.id,
                    issuerName: row.issuerName,
                    cardLast4: row.cardLast4,
                    cardKind: CardKind(rawValue: row.cardKind) ?? .unknown,
                    transactionTime: row.transactionTime,
                    amount: row.amount,
                    currency: row.currency,
                    direction: TransactionDirection(rawValue: row.direction) ?? .debit,
                    channel: PaymentChannel(rawValue: row.channel) ?? .unknown,
                    merchantName: row.merchantName,
                    sourceMessageID: row.sourceMessageID,
                    dedupHash: row.dedupHash,
                    sanitizedSnippet: row.sanitizedSnippet,
                    confidence: row.confidence,
                    extractionMethod: TransactionExtractionMethod(rawValue: row.extractionMethod) ?? .deterministic
                )
            )
        })

        return matchRows.map { row in
            let match = TransactionMatchRecord(
                id: row.id,
                transactionID: row.transactionID,
                dealID: row.dealID,
                periodKey: row.periodKey,
                deltaValue: row.deltaValue,
                unit: ProgressUnit(rawValue: row.unit) ?? .cny,
                status: TransactionMatchStatus(rawValue: row.status) ?? .pendingConfirm,
                matchedAt: row.matchedAt,
                reason: row.reason,
                transactionDedupHash: row.transactionDedupHash
            )
            return PendingTransactionMatchProjection(match: match, transaction: txnByID[row.transactionID])
        }
    }
}
