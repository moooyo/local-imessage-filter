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

    private nonisolated func makeStream<T: Sendable>(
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

    internal static func fetchDealSummaries(
        in db: Database,
        query: DealListQuery,
        now: Date
    ) throws -> [DealSummaryRow] {
        if query.destination == .scanLog || query.destination == .failedLogs {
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
        case .scanLog, .failedLogs:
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
            whereClauses.append("d.source_kind = :sourceKind")
            params["sourceKind"] = sourceFilter.rawValue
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
            d.id,
            d.offer_kind,
            d.domain,
            d.issuer_name,
            d.title,
            d.benefit_summary,
            d.lifecycle_state,
            d.expire_time,
            d.raw_time_text,
            d.discovered_at,
            d.updated_at,
            d.is_read,
            d.user_edited,
            d.needs_review,
            d.source_kind,
            cr.recurrence,
            cr.progress_unit,
            cr.verified_value,
            cr.estimated_delta,
            cr.current_value,
            cr.target_value,
            cr.active_period_key,
            (SELECT COUNT(*) FROM transaction_matches tm WHERE tm.deal_id = d.id AND tm.status = 'pendingConfirm') AS pending_match_count
        FROM deals d
        \(joins.joined(separator: "\n"))
        WHERE \(whereClauses.joined(separator: " AND "))
        ORDER BY \(orderBySQL)
        """

        return try DealSummaryRow.fetchAll(db, sql: sql, arguments: StatementArguments(params))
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

        let urls = deal.imageFilePaths.map { URL(fileURLWithPath: $0) }
        return DealDetailProjection(
            deal: deal,
            derivedProgress: derived,
            progressEvents: progressEvents,
            pendingMatches: pendingMatches,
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
