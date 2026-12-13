import Foundation
import GRDB

extension DealRepository {
    // MARK: - Wallet & Local Transactions (NEVER synced)

    public func loadUserCards(activeOnly: Bool = false) async throws -> [UserCard] {
        try await dbPool.read { db in
            let rows: [UserCardRow]
            if activeOnly {
                rows = try UserCardRow
                    .filter(UserCardRow.CodingKeys.isActive == true)
                    .order(UserCardRow.CodingKeys.issuerName.asc, UserCardRow.CodingKeys.cardLast4.asc)
                    .fetchAll(db)
            } else {
                rows = try UserCardRow
                    .order(UserCardRow.CodingKeys.issuerName.asc, UserCardRow.CodingKeys.cardLast4.asc)
                    .fetchAll(db)
            }
            return rows.map {
                UserCard(
                    id: $0.id,
                    issuerName: $0.issuerName,
                    cardLast4: $0.cardLast4,
                    cardKind: CardKind(rawValue: $0.cardKind) ?? .unknown,
                    network: $0.network,
                    productName: $0.productName,
                    isActive: $0.isActive
                )
            }
        }
    }

    public func upsertUserCard(_ card: UserCard) async throws {
        try await dbPool.write { db in
            let now = Date()
            if let existingID = try String.fetchOne(
                db,
                sql: "SELECT id FROM user_cards WHERE issuer_name = ? AND card_last4 = ? AND id != ?",
                arguments: [card.issuerName, card.cardLast4, card.id.uuidString]
            ) {
                try db.execute(
                    sql: """
                    UPDATE user_cards
                    SET card_kind = ?, network = ?, product_name = ?, is_active = ?, updated_at = ?
                    WHERE id = ?
                    """,
                    arguments: [card.cardKind.rawValue, card.network, card.productName, card.isActive ? 1 : 0, now.timeIntervalSince1970, existingID]
                )
            } else {
                let row = UserCardRow(
                    id: card.id,
                    issuerName: card.issuerName,
                    cardLast4: card.cardLast4,
                    cardKind: card.cardKind.rawValue,
                    network: card.network,
                    productName: card.productName,
                    isActive: card.isActive,
                    createdAt: now,
                    updatedAt: now
                )
                try row.save(db)
            }
        }
        broadcast(.walletChanged)
    }

    public func deleteUserCard(id: UUID) async throws {
        try await dbPool.write { db in
            try db.execute(sql: "DELETE FROM user_cards WHERE id = ?", arguments: [id.uuidString])
        }
        broadcast(.walletChanged)
    }

    public enum TransactionUpsertStatus: Sendable, Equatable {
        case inserted
        case mergedIntoExisting
        case duplicateSourceMessage
    }

    /// Inserts a local `TransactionEvent` or merges/enriches an existing paired alert within a sliding time window
    /// (default `±120s`), eliminating fixed 2-minute bucket boundary misses when bank SMS and payment-platform SMS
    /// arrive straddling a minute boundary (e.g., `14:01:59` vs `14:02:01`), and populates `matched_card_id`.
    public func upsertTransactionEventSlidingWindow(
        _ event: TransactionEvent,
        resolvedCardID: UUID? = nil,
        windowSeconds: TimeInterval = 120
    ) async throws -> (event: TransactionEvent, status: TransactionUpsertStatus) {
        let outcome: (event: TransactionEvent, status: TransactionUpsertStatus) = try await dbPool.write { db in
            // 1. Exact sourceMessageID idempotency
            if let existingRow = try TransactionEventRow.fetchOne(
                db,
                sql: "SELECT * FROM transaction_events WHERE source_message_id = ?",
                arguments: [event.sourceMessageID]
            ) {
                return (Self.hydrateTransactionEvent(existingRow), .duplicateSourceMessage)
            }

            // 2. Sliding-window lookup for paired alerts (same amount/currency/direction within ±windowSeconds)
            let lowTime = event.transactionTime.timeIntervalSince1970 - windowSeconds
            let highTime = event.transactionTime.timeIntervalSince1970 + windowSeconds
            let candidates = try TransactionEventRow.fetchAll(
                db,
                sql: """
                SELECT * FROM transaction_events
                WHERE transaction_time BETWEEN ? AND ?
                  AND UPPER(currency) = UPPER(?)
                  AND direction = ?
                  AND ABS(amount - ?) < 0.005
                ORDER BY ABS(transaction_time - ?) ASC
                """,
                arguments: [
                    lowTime,
                    highTime,
                    event.currency,
                    event.direction.rawValue,
                    event.amount,
                    event.transactionTime.timeIntervalSince1970
                ]
            )

            let incomingCanonical = IssuerRegistry.canonicalName(for: event.issuerName)
            let incomingDomain = IssuerRegistry.matchKnownIssuer(rawIssuer: incomingCanonical)?.domain

            if let pairedRow = candidates.first(where: { candidate in
                let candCanonical = IssuerRegistry.canonicalName(for: candidate.issuerName)
                let candDomain = IssuerRegistry.matchKnownIssuer(rawIssuer: candCanonical)?.domain
                let candChannel = PaymentChannel(rawValue: candidate.channel) ?? .unknown

                // Case A: Same canonical issuer and compatible cardLast4 (nil matches anything; both non-nil must match)
                if candCanonical == incomingCanonical {
                    if let c4 = candidate.cardLast4, let i4 = event.cardLast4, !c4.isEmpty, !i4.isEmpty, c4 != i4 {
                        return false
                    }
                    return true
                }

                // Case B: Paired bank/cardNetwork SMS + payment-platform SMS (e.g., 招商银行 + 支付宝 / 微信支付 / 京东支付)
                let isBankAndPaymentPair = (
                    (candDomain == .bank || candDomain == .cardNetwork) && incomingDomain == .payment
                ) || (
                    candDomain == .payment && (incomingDomain == .bank || incomingDomain == .cardNetwork)
                )
                guard isBankAndPaymentPair else { return false }

                if let c4 = candidate.cardLast4, let i4 = event.cardLast4, !c4.isEmpty, !i4.isEmpty, c4 != i4 {
                    return false
                }
                // If both carry specific payment channels, they must agree
                if candChannel.canonicalPaymentIssuerName != nil,
                   event.channel.canonicalPaymentIssuerName != nil,
                   candChannel != event.channel {
                    return false
                }
                return true
            }) {
                // Merge & enrich the paired row while keeping its original `id`, `source_message_id`, and `dedup_hash`
                let existing = Self.hydrateTransactionEvent(pairedRow)
                let candCanonical = IssuerRegistry.canonicalName(for: existing.issuerName)
                let candDomain = IssuerRegistry.matchKnownIssuer(rawIssuer: candCanonical)?.domain

                let mergedIssuer: String = {
                    if candDomain == .payment && (incomingDomain == .bank || incomingDomain == .cardNetwork) {
                        return event.issuerName
                    }
                    return existing.issuerName
                }()
                let mergedLast4 = (existing.cardLast4?.isEmpty == false) ? existing.cardLast4 : event.cardLast4
                let mergedCardKind: CardKind = existing.cardKind != .unknown ? existing.cardKind : event.cardKind
                let mergedChannel: PaymentChannel = {
                    if existing.channel.canonicalPaymentIssuerName != nil { return existing.channel }
                    if event.channel.canonicalPaymentIssuerName != nil { return event.channel }
                    if existing.channel != .unknown { return existing.channel }
                    return event.channel
                }()
                let mergedMerchant: String? = {
                    if let m = existing.merchantName, !m.isEmpty { return m }
                    return event.merchantName
                }()
                let mergedTime = min(existing.transactionTime, event.transactionTime)
                let mergedConfidence = max(existing.confidence, event.confidence)
                let mergedCardID = pairedRow.matchedCardID ?? resolvedCardID

                try db.execute(
                    sql: """
                    UPDATE transaction_events
                    SET issuer_name = ?,
                        card_last4 = ?,
                        card_kind = ?,
                        transaction_time = ?,
                        channel = ?,
                        merchant_name = ?,
                        matched_card_id = ?,
                        confidence = ?
                    WHERE id = ?
                    """,
                    arguments: [
                        mergedIssuer,
                        mergedLast4,
                        mergedCardKind.rawValue,
                        mergedTime.timeIntervalSince1970,
                        mergedChannel.rawValue,
                        mergedMerchant,
                        mergedCardID?.uuidString,
                        mergedConfidence,
                        existing.id.uuidString
                    ]
                )

                var enriched = existing
                enriched.issuerName = mergedIssuer
                enriched.cardLast4 = mergedLast4
                enriched.cardKind = mergedCardKind
                enriched.transactionTime = mergedTime
                enriched.channel = mergedChannel
                enriched.merchantName = mergedMerchant
                enriched.confidence = mergedConfidence
                return (enriched, .mergedIntoExisting)
            }

            // 3. Insert fresh transaction event with resolved `matched_card_id`
            try db.execute(
                sql: """
                INSERT OR IGNORE INTO transaction_events (
                    id, issuer_name, card_last4, card_kind, transaction_time, amount,
                    currency, direction, channel, merchant_name, matched_card_id, source_message_id,
                    dedup_hash, sanitized_snippet, confidence, extraction_method, created_at
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """,
                arguments: [
                    event.id.uuidString,
                    event.issuerName,
                    event.cardLast4,
                    event.cardKind.rawValue,
                    event.transactionTime.timeIntervalSince1970,
                    event.amount,
                    event.currency,
                    event.direction.rawValue,
                    event.channel.rawValue,
                    event.merchantName,
                    resolvedCardID?.uuidString,
                    event.sourceMessageID,
                    event.dedupHash,
                    event.sanitizedSnippet,
                    event.confidence,
                    event.extractionMethod.rawValue,
                    Date().timeIntervalSince1970
                ]
            )
            return (event, db.changesCount > 0 ? .inserted : .duplicateSourceMessage)
        }

        if outcome.status != .duplicateSourceMessage {
            broadcast(.transactionsChanged)
        }
        return outcome
    }

    @discardableResult
    public func insertTransactionEventIfNew(_ event: TransactionEvent) async throws -> Bool {
        let result = try await upsertTransactionEventSlidingWindow(event)
        return result.status == .inserted
    }

    private static func hydrateTransactionEvent(_ row: TransactionEventRow) -> TransactionEvent {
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
    }

    public func loadRecentTransactionEvents(limit: Int = 300) async throws -> [TransactionEvent] {
        try await dbPool.read { db in
            let rows = try TransactionEventRow
                .order(TransactionEventRow.CodingKeys.transactionTime.desc)
                .limit(limit)
                .fetchAll(db)
            return rows.map(Self.hydrateTransactionEvent)
        }
    }

    public func loadTransactionEvents(since startDate: Date, limit: Int = 2000) async throws -> [TransactionEvent] {
        try await dbPool.read { db in
            let rows = try TransactionEventRow.fetchAll(
                db,
                sql: """
                SELECT * FROM transaction_events
                WHERE transaction_time >= ?
                ORDER BY transaction_time ASC
                LIMIT ?
                """,
                arguments: [startDate.timeIntervalSince1970, limit]
            )
            return rows.map(Self.hydrateTransactionEvent)
        }
    }

    public func upsertTransactionMatch(
        _ record: TransactionMatchRecord,
        progressEventID: UUID? = nil
    ) async throws {
        try await dbPool.write { db in
            let now = Date()
            try db.execute(
                sql: """
                INSERT INTO transaction_matches (
                    id, transaction_id, deal_id, period_key, delta_value, unit,
                    status, progress_event_id, matched_at, reason, transaction_dedup_hash, updated_at
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(transaction_id, deal_id, period_key) DO UPDATE SET
                    delta_value = excluded.delta_value,
                    status = excluded.status,
                    progress_event_id = COALESCE(excluded.progress_event_id, transaction_matches.progress_event_id),
                    reason = excluded.reason,
                    updated_at = excluded.updated_at
                """,
                arguments: [
                    record.id.uuidString,
                    record.transactionID.uuidString,
                    record.dealID.uuidString,
                    record.periodKey,
                    record.deltaValue,
                    record.unit.rawValue,
                    record.status.rawValue,
                    progressEventID?.uuidString,
                    record.matchedAt.timeIntervalSince1970,
                    record.reason,
                    record.transactionDedupHash,
                    now.timeIntervalSince1970
                ]
            )
        }
        broadcast(.transactionsChanged)
    }

    public func loadTransactionMatches(forDealID dealID: UUID? = nil) async throws -> [TransactionMatchRecord] {
        try await dbPool.read { db in
            let rows: [TransactionMatchRow]
            if let dealID {
                rows = try TransactionMatchRow
                    .filter(TransactionMatchRow.CodingKeys.dealID == dealID.uuidString)
                    .order(TransactionMatchRow.CodingKeys.matchedAt.desc)
                    .fetchAll(db)
            } else {
                rows = try TransactionMatchRow
                    .order(TransactionMatchRow.CodingKeys.matchedAt.desc)
                    .fetchAll(db)
            }
            return rows.map {
                TransactionMatchRecord(
                    id: $0.id,
                    transactionID: $0.transactionID,
                    dealID: $0.dealID,
                    periodKey: $0.periodKey,
                    deltaValue: $0.deltaValue,
                    unit: ProgressUnit(rawValue: $0.unit) ?? .cny,
                    status: TransactionMatchStatus(rawValue: $0.status) ?? .pendingConfirm,
                    matchedAt: $0.matchedAt,
                    reason: $0.reason,
                    transactionDedupHash: $0.transactionDedupHash
                )
            }
        }
    }

    @discardableResult
    public func confirmTransactionMatch(matchID: UUID) async throws -> (DealItem, DerivedCampaignProgress) {
        let nodeID = self.nodeID
        let attachments = self.attachments
        let outcome: (deal: DealItem, derived: DerivedCampaignProgress, didApply: Bool) = try await dbPool.write { db in
            guard let matchRow = try TransactionMatchRow
                .filter(TransactionMatchRow.CodingKeys.id == matchID.uuidString)
                .fetchOne(db) else {
                throw DealRepositoryError.matchNotFound(matchID)
            }
            // Idempotency guard: if already applied/rejected/superseded (e.g., double-tap), do not double-count.
            guard matchRow.status == TransactionMatchStatus.pendingConfirm.rawValue else {
                guard let existingDeal = try DealRelationalMapper.hydrateDeal(id: matchRow.dealID, in: db, attachments: attachments) else {
                    throw DealRepositoryError.dealNotFound(matchRow.dealID)
                }
                let existingDerived = existingDeal.campaign?.derivedProgress ?? DerivedCampaignProgress(
                    periodKey: matchRow.periodKey,
                    verifiedValue: 0,
                    verifiedAsOf: nil,
                    estimatedDelta: 0,
                    currentValue: 0,
                    activeCheckpointID: nil,
                    supersededDeltaIDs: [],
                    postCheckpointDeltaIDs: [],
                    effectiveTarget: 0,
                    reachedTarget: false,
                    reachedTierIDs: []
                )
                return (existingDeal, existingDerived, false)
            }

            let txnRow = try TransactionEventRow
                .filter(TransactionEventRow.CodingKeys.id == matchRow.transactionID.uuidString)
                .fetchOne(db)
            // Build a structured non-SMS summary note so raw bank SMS text (`sanitizedSnippet`)
            // never leaks into `CampaignProgressEvent.note` or CloudKit sync payloads.
            let note: String
            if let txnRow {
                var noteParts: [String] = []
                if let direction = TransactionDirection(rawValue: txnRow.direction), direction.isNegative {
                    noteParts.append(direction.displayName)
                }
                if !txnRow.issuerName.isEmpty {
                    noteParts.append(txnRow.issuerName)
                }
                if let last4 = txnRow.cardLast4, !last4.isEmpty {
                    noteParts.append("*\(last4)")
                }
                if let channel = PaymentChannel(rawValue: txnRow.channel), channel != .unknown {
                    noteParts.append(channel.displayName)
                }
                if let merchant = txnRow.merchantName, !merchant.isEmpty {
                    noteParts.append(merchant)
                }
                note = noteParts.isEmpty ? "已确认消费匹配" : noteParts.joined(separator: " · ")
            } else {
                note = "已确认消费匹配"
            }
            let appended = try Self.appendProgressDeltaInTransaction(
                in: db,
                nodeID: nodeID,
                attachments: attachments,
                dealID: matchRow.dealID,
                signedDelta: matchRow.deltaValue,
                effectiveAt: txnRow?.transactionTime ?? matchRow.matchedAt,
                origin: matchRow.deltaValue < 0 ? .transactionReversalDelta : .confirmedTransactionDelta,
                transactionEventID: matchRow.transactionID,
                note: note,
                sourceLabel: "手动确认入账",
                changeOrigin: .localTransaction
            )
            try db.execute(
                sql: "UPDATE transaction_matches SET status = 'applied', progress_event_id = ?, updated_at = ? WHERE id = ?",
                arguments: [appended.event.id.uuidString, Date().timeIntervalSince1970, matchID.uuidString]
            )
            return (appended.deal, appended.derived, true)
        }
        if outcome.didApply {
            broadcast(.progressUpdated(dealID: outcome.deal.id, derived: outcome.derived, origin: .localTransaction))
            broadcast(.transactionsChanged)
        }
        return (outcome.deal, outcome.derived)
    }

    public func rejectTransactionMatch(matchID: UUID) async throws {
        try await dbPool.write { db in
            try db.execute(
                sql: "UPDATE transaction_matches SET status = 'rejected', updated_at = ? WHERE id = ?",
                arguments: [Date().timeIntervalSince1970, matchID.uuidString]
            )
        }
        broadcast(.transactionsChanged)
    }
}
