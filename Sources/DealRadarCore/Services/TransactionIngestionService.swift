import Foundation

/// Input envelope for strictly local SMS transaction ingestion (live polling or historical backfill).
public struct RawTransactionMessage: Sendable {
    public let sender: String
    public let text: String
    public let receivedAt: Date
    public let sourceMessageID: String
    public let rowID: Int64?

    public init(
        sender: String,
        text: String,
        receivedAt: Date,
        sourceMessageID: String,
        rowID: Int64? = nil
    ) {
        self.sender = sender
        self.text = text
        self.receivedAt = receivedAt
        self.sourceMessageID = sourceMessageID
        self.rowID = rowID
    }
}

/// Summary produced by single-message ingestion, historical SMS backfill, or rule-edit re-evaluation.
public struct TransactionIngestionSummary: Equatable, Sendable {
    public var scannedCount: Int
    public var extractedCount: Int
    public var insertedCount: Int
    public var mergedCount: Int
    public var appliedMatchCount: Int
    public var pendingMatchCount: Int

    public var totalProposalCount: Int {
        appliedMatchCount + pendingMatchCount
    }

    public init(
        scannedCount: Int = 0,
        extractedCount: Int = 0,
        insertedCount: Int = 0,
        mergedCount: Int = 0,
        appliedMatchCount: Int = 0,
        pendingMatchCount: Int = 0
    ) {
        self.scannedCount = scannedCount
        self.extractedCount = extractedCount
        self.insertedCount = insertedCount
        self.mergedCount = mergedCount
        self.appliedMatchCount = appliedMatchCount
        self.pendingMatchCount = pendingMatchCount
    }
}

/// Strictly local, source-agnostic transaction ingestion & re-evaluation engine.
///
/// Privacy invariant:
/// - Never invokes Cloud AI or Apple Private Cloud Compute.
/// - Never writes raw SMS text (`sanitizedSnippet`) into `CampaignProgressEvent.note` (only structured
///   metadata summaries like `"招商银行 · *8848 · 支付宝 · 星巴克"`).
/// - Supports live polling, historical SMS backfill, sliding-window (±120s) bank+payment alert merging,
///   and re-evaluation after wallet card or campaign rule edits.
public final class TransactionIngestionService: Sendable {
    public let repository: DealRepository

    public init(repository: DealRepository) {
        self.repository = repository
    }

    /// Ingests a single live message, merging paired bank/payment alerts within ±120s and matching active campaigns.
    @discardableResult
    public func ingestMessage(
        _ message: RawTransactionMessage,
        mode: AutoProgressMode = .pendingConfirm
    ) async -> TransactionIngestionSummary {
        await ingestMessagesBatch([message], mode: mode)
    }

    /// High-throughput (<1ms/msg) local batch ingestion for historical iMessage backfills.
    /// Loads active deals, user cards, and existing matches once per batch.
    @discardableResult
    public func ingestMessagesBatch(
        _ messages: [RawTransactionMessage],
        mode: AutoProgressMode = .pendingConfirm
    ) async -> TransactionIngestionSummary {
        guard !messages.isEmpty else { return TransactionIngestionSummary() }

        let userCards = (try? await repository.loadUserCards()) ?? []
        var activeDeals = (try? await repository.loadAllDeals()) ?? []
        var existingMatches = (try? await repository.loadTransactionMatches()) ?? []

        var summary = TransactionIngestionSummary(scannedCount: messages.count)
        var maxRowID: Int64?

        for message in messages {
            if let rowID = message.rowID {
                maxRowID = max(maxRowID ?? rowID, rowID)
            }
            guard TransactionExtractorService.isCandidateTransactionMessage(sender: message.sender, text: message.text),
                  let extracted = TransactionExtractorService.extract(
                      sender: message.sender,
                      text: message.text,
                      receivedAt: message.receivedAt,
                      sourceMessageID: message.sourceMessageID
                  ) else {
                continue
            }
            summary.extractedCount += 1

            let canonicalIssuer = IssuerRegistry.canonicalName(for: extracted.issuerName)
            let resolvedCard = TransactionCampaignMatcher.resolveCard(
                issuerName: canonicalIssuer,
                cardLast4: extracted.cardLast4,
                userCards: userCards
            )

            guard let upserted = try? await repository.upsertTransactionEventSlidingWindow(
                extracted,
                resolvedCardID: resolvedCard?.id
            ) else {
                continue
            }

            switch upserted.status {
            case .duplicateSourceMessage:
                continue
            case .inserted:
                summary.insertedCount += 1
            case .mergedIntoExisting:
                summary.mergedCount += 1
            }

            // Re-match both freshly inserted events AND enriched merged events (so a newly added channel or
            // bank issuer fans out cleanly to its sibling campaign without double-counting already matched ones).
            let (applied, pending) = await matchAndPersist(
                event: upserted.event,
                activeDeals: &activeDeals,
                userCards: userCards,
                existingMatches: &existingMatches,
                mode: mode
            )
            summary.appliedMatchCount += applied
            summary.pendingMatchCount += pending
        }

        if let maxRowID {
            let previous = await repository.loadLastTransactionRowID() ?? 0
            if maxRowID > previous {
                try? await repository.saveLastTransactionRowID(maxRowID)
            }
        }

        return summary
    }

    /// Re-evaluates stored local `transaction_events` from the last `days` days against current active campaigns
    /// (or a single `targetDealID`), ideal after adding a wallet card or editing a campaign's auto-match rules.
    @discardableResult
    public func reEvaluateRecentTransactions(
        days: Int = 30,
        targetDealID: UUID? = nil,
        mode: AutoProgressMode = .pendingConfirm,
        now: Date = Date()
    ) async -> TransactionIngestionSummary {
        let clampedDays = max(1, min(365, days))
        let since = Calendar.current.date(byAdding: .day, value: -clampedDays, to: now) ?? now.addingTimeInterval(-Double(clampedDays) * 86400)
        let recentEvents = (try? await repository.loadTransactionEvents(since: since)) ?? []
        guard !recentEvents.isEmpty else { return TransactionIngestionSummary() }

        let userCards = (try? await repository.loadUserCards()) ?? []
        var activeDeals = (try? await repository.loadAllDeals()) ?? []
        if let targetDealID {
            activeDeals = activeDeals.filter { $0.id == targetDealID }
        }
        guard !activeDeals.isEmpty else {
            return TransactionIngestionSummary(scannedCount: recentEvents.count)
        }
        var existingMatches = (try? await repository.loadTransactionMatches()) ?? []

        var summary = TransactionIngestionSummary(
            scannedCount: recentEvents.count,
            extractedCount: recentEvents.count
        )

        for event in recentEvents {
            let (applied, pending) = await matchAndPersist(
                event: event,
                activeDeals: &activeDeals,
                userCards: userCards,
                existingMatches: &existingMatches,
                mode: mode
            )
            summary.appliedMatchCount += applied
            summary.pendingMatchCount += pending
        }
        return summary
    }

    // MARK: - Internal Persistence Helper

    private func matchAndPersist(
        event: TransactionEvent,
        activeDeals: inout [DealItem],
        userCards: [UserCard],
        existingMatches: inout [TransactionMatchRecord],
        mode: AutoProgressMode
    ) async -> (applied: Int, pending: Int) {
        let proposals = TransactionCampaignMatcher.match(
            transaction: event,
            against: activeDeals,
            userCards: userCards,
            existingMatches: existingMatches,
            mode: mode
        )
        guard !proposals.isEmpty else { return (0, 0) }

        var appliedCount = 0
        var pendingCount = 0

        for proposal in proposals {
            let record = TransactionMatchRecord(
                transactionID: event.id,
                dealID: proposal.dealID,
                periodKey: proposal.periodKey,
                deltaValue: proposal.deltaValue,
                unit: proposal.unit,
                status: proposal.recommendedStatus,
                matchedAt: event.transactionTime,
                reason: proposal.reason,
                transactionDedupHash: event.dedupHash
            )

            if proposal.recommendedStatus == .applied {
                let structuredNote = Self.buildStructuredProgressNote(for: event)
                if let res = try? await repository.appendProgressDeltaReturningEvent(
                    dealID: proposal.dealID,
                    signedDelta: proposal.deltaValue,
                    effectiveAt: event.transactionTime,
                    origin: proposal.deltaValue < 0 ? .transactionReversalDelta : .autoTransactionDelta,
                    transactionEventID: event.id,
                    note: structuredNote,
                    sourceLabel: proposal.deltaValue < 0 ? "自动冲正" : "自动入账",
                    changeOrigin: .localTransaction
                ) {
                    try? await repository.upsertTransactionMatch(record, progressEventID: res.event.id)
                    existingMatches.append(record)
                    if let idx = activeDeals.firstIndex(where: { $0.id == proposal.dealID }) {
                        activeDeals[idx] = res.deal
                    }
                    appliedCount += 1
                }
            } else if proposal.recommendedStatus == .pendingConfirm {
                try? await repository.upsertTransactionMatch(record)
                existingMatches.append(record)
                pendingCount += 1
            }
        }

        return (appliedCount, pendingCount)
    }

    /// Builds a strictly non-SMS metadata note safe for CloudKit E2EE progress ledgers.
    public static func buildStructuredProgressNote(for event: TransactionEvent) -> String {
        var noteParts: [String] = []
        if event.direction.isNegative { noteParts.append(event.direction.displayName) }
        noteParts.append(event.issuerName)
        if let last4 = event.cardLast4, !last4.isEmpty { noteParts.append("*\(last4)") }
        if event.channel != .unknown { noteParts.append(event.channel.displayName) }
        if let merchant = event.merchantName, !merchant.isEmpty { noteParts.append(merchant) }
        return noteParts.isEmpty ? "自动消费匹配" : noteParts.joined(separator: " · ")
    }
}
