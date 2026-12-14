import Foundation
import GRDB

extension DealRepository {
    // MARK: - Event-Sourced Progress Ledger Mutations

    @discardableResult
    public func appendProgressDelta(
        dealID: UUID,
        signedDelta: Double,
        effectiveAt: Date = Date(),
        origin: ProgressEventOrigin = .manualDelta,
        transactionEventID: UUID? = nil,
        note: String = "",
        sourceLabel: String = "",
        changeOrigin: ChangeOrigin = .localUser
    ) async throws -> (DealItem, DerivedCampaignProgress, HybridLogicalClock) {
        let res = try await appendProgressDeltaReturningEvent(
            dealID: dealID,
            signedDelta: signedDelta,
            effectiveAt: effectiveAt,
            origin: origin,
            transactionEventID: transactionEventID,
            note: note,
            sourceLabel: sourceLabel,
            changeOrigin: changeOrigin
        )
        return (res.deal, res.derived, res.hlc)
    }

    /// Appends a signed progress delta and returns the exact newly inserted `CampaignProgressEvent`
    /// so callers (e.g., transaction match binding) never rely on sorted `progressEvents.first`.
    @discardableResult
    public func appendProgressDeltaReturningEvent(
        dealID: UUID,
        signedDelta: Double,
        effectiveAt: Date = Date(),
        origin: ProgressEventOrigin = .manualDelta,
        transactionEventID: UUID? = nil,
        note: String = "",
        sourceLabel: String = "",
        changeOrigin: ChangeOrigin = .localUser
    ) async throws -> (deal: DealItem, derived: DerivedCampaignProgress, event: CampaignProgressEvent, hlc: HybridLogicalClock) {
        let nodeID = self.nodeID
        let attachments = self.attachments
        let result = try await dbPool.write { db in
            try Self.appendProgressDeltaInTransaction(
                in: db,
                nodeID: nodeID,
                attachments: attachments,
                dealID: dealID,
                signedDelta: signedDelta,
                effectiveAt: effectiveAt,
                origin: origin,
                transactionEventID: transactionEventID,
                note: note,
                sourceLabel: sourceLabel,
                changeOrigin: changeOrigin
            )
        }
        broadcast(.progressUpdated(dealID: dealID, derived: result.derived, origin: changeOrigin))
        return result
    }

    internal static func appendProgressDeltaInTransaction(
        in db: Database,
        nodeID: String,
        attachments: AttachmentStore,
        dealID: UUID,
        signedDelta: Double,
        effectiveAt: Date,
        origin: ProgressEventOrigin,
        transactionEventID: UUID?,
        note: String,
        sourceLabel: String,
        changeOrigin: ChangeOrigin
    ) throws -> (deal: DealItem, derived: DerivedCampaignProgress, event: CampaignProgressEvent, hlc: HybridLogicalClock) {
        guard var deal = try DealRelationalMapper.hydrateDeal(id: dealID, in: db, attachments: attachments) else {
            throw DealRepositoryError.dealNotFound(dealID)
        }
        let now = Date()
        // Perform inline lazy rollover before appending new delta if recurring period advanced.
        _ = CampaignProgressLedger.rolloverRecurringCampaignIfNeeded(&deal, now: effectiveAt)
        let hlc = try Self.tickHLC(in: db, nodeID: nodeID, now: now)

        var details = deal.campaign ?? CampaignDetails(rewardDescription: deal.benefitSummary)
        let targetPeriodKey = details.recurrence == .oneTime
            ? details.periodKey
            : CampaignCalendar.periodKey(for: details.recurrence, date: effectiveAt, timeZoneID: details.timezoneID)

        let event = CampaignProgressEvent.delta(
            dealID: dealID,
            periodKey: targetPeriodKey,
            signedDelta: signedDelta,
            effectiveAt: effectiveAt,
            origin: origin,
            transactionEventID: transactionEventID,
            note: note,
            sourceLabel: sourceLabel,
            createdAt: now,
            hlcTimestamp: hlc.encodedString
        )
        let eventRow = CampaignProgressEventRow(
            id: event.id,
            dealID: event.dealID,
            periodKey: event.periodKey,
            kind: event.kind.rawValue,
            effectiveAt: event.effectiveAt,
            asOf: nil,
            signedDelta: event.signedDelta,
            authoritativeValue: nil,
            origin: event.origin.rawValue,
            transactionEventID: event.transactionEventID,
            note: event.note,
            sourceLabel: event.sourceLabel,
            isExcluded: false,
            createdAt: event.createdAt,
            hlcTimestamp: event.hlcTimestamp
        )
        try eventRow.insert(db)

        details.progressEvents.insert(event, at: 0)
        let derived = details.recomputeDerivedProgress()
        let currentStage = deal.campaignLifecycle ?? .inProgress
        let nextStage: CampaignLifecycle = {
            if currentStage == .pendingEnrollment && derived.currentValue > 0 {
                return derived.reachedTarget ? .awaitingPayout : .inProgress
            }
            return CampaignProgressLedger.reconcileCampaignLifecycle(current: currentStage, derived: derived)
        }()

        deal.campaign = details
        deal.lifecycle = .campaign(nextStage)
        deal.updatedAt = now
        deal.hlcTimestamp = hlc.encodedString
        deal.userEdited = deal.userEdited || (changeOrigin == .localUser)

        try DealRelationalMapper.writeDealNormalized(
            deal,
            preserveExistingLedger: false,
            hlc: hlc.encodedString,
            markSyncDirty: true,
            in: db
        )
        try Self.appendDealEvent(
            dealID: dealID,
            hlc: hlc.encodedString,
            authority: Self.eventAuthority(for: changeOrigin, progressOrigin: origin),
            payload: .progressEventAppended(
                event: event,
                targetOverride: nil,
                resultingLifecycle: deal.lifecycle
            ),
            createdAt: now,
            in: db
        )
        let hydrated = try DealRelationalMapper.hydrateDeal(id: dealID, in: db, attachments: attachments) ?? deal
        return (hydrated, derived, event, hlc)
    }

    @discardableResult
    public func appendProgressCheckpoint(
        dealID: UUID,
        authoritativeValue: Double,
        asOf: Date = Date(),
        origin: ProgressEventOrigin = .manualCheckpoint,
        targetOverride: Double? = nil,
        note: String = "",
        sourceLabel: String = "",
        forceCompleted: Bool = false,
        changeOrigin: ChangeOrigin = .localUser
    ) async throws -> (DealItem, DerivedCampaignProgress, HybridLogicalClock) {
        let nodeID = self.nodeID
        let attachments = self.attachments
        let result: (DealItem, DerivedCampaignProgress, HybridLogicalClock) = try await dbPool.write { db in
            guard var deal = try DealRelationalMapper.hydrateDeal(id: dealID, in: db, attachments: attachments) else {
                throw DealRepositoryError.dealNotFound(dealID)
            }
            let now = Date()
            _ = CampaignProgressLedger.rolloverRecurringCampaignIfNeeded(&deal, now: now)
            let hlc = try Self.tickHLC(in: db, nodeID: nodeID, now: now)

            var details = deal.campaign ?? CampaignDetails(rewardDescription: deal.benefitSummary)
            if let targetOverride, targetOverride > 0 {
                details.targetValue = targetOverride
                if details.progressUnit == .checklist {
                    details.progressUnit = .cny
                }
            }

            let clamped = max(0, authoritativeValue)
            let resolvedValue = (forceCompleted && details.effectiveTarget > 0 && clamped < details.effectiveTarget)
                ? details.effectiveTarget
                : clamped

            let checkpoint = CampaignProgressEvent.checkpoint(
                dealID: dealID,
                periodKey: details.periodKey,
                authoritativeValue: resolvedValue,
                asOf: asOf,
                origin: origin,
                note: note,
                sourceLabel: sourceLabel,
                createdAt: now,
                hlcTimestamp: hlc.encodedString
            )
            let evRow = CampaignProgressEventRow(
                id: checkpoint.id,
                dealID: checkpoint.dealID,
                periodKey: checkpoint.periodKey,
                kind: checkpoint.kind.rawValue,
                effectiveAt: checkpoint.effectiveAt,
                asOf: checkpoint.asOf,
                signedDelta: nil,
                authoritativeValue: checkpoint.authoritativeValue,
                origin: checkpoint.origin.rawValue,
                transactionEventID: nil,
                note: checkpoint.note,
                sourceLabel: checkpoint.sourceLabel,
                isExcluded: false,
                createdAt: checkpoint.createdAt,
                hlcTimestamp: checkpoint.hlcTimestamp
            )
            try evRow.insert(db)

            details.progressEvents.insert(checkpoint, at: 0)
            let derived = details.recomputeDerivedProgress()
            try Self.reconcilePendingTransactionMatchesCutoff(
                in: db,
                dealID: dealID,
                periodKey: details.periodKey,
                activeCutoff: derived.verifiedAsOf,
                now: now
            )
            let currentStage = deal.campaignLifecycle ?? .inProgress
            let reached = forceCompleted || derived.reachedTarget
            let nextStage: CampaignLifecycle
            if reached && (currentStage == .pendingEnrollment || currentStage == .inProgress) {
                nextStage = .awaitingPayout
            } else if !reached && currentStage == .pendingEnrollment && derived.currentValue > 0 {
                nextStage = .inProgress
            } else {
                nextStage = CampaignProgressLedger.reconcileCampaignLifecycle(current: currentStage, derived: derived)
            }

            deal.campaign = details
            deal.lifecycle = .campaign(nextStage)
            deal.updatedAt = now
            deal.hlcTimestamp = hlc.encodedString
            deal.userEdited = true

            try DealRelationalMapper.writeDealNormalized(
                deal,
                preserveExistingLedger: false,
                hlc: hlc.encodedString,
                markSyncDirty: true,
                in: db
            )
            try Self.appendDealEvent(
                dealID: dealID,
                hlc: hlc.encodedString,
                authority: Self.eventAuthority(for: changeOrigin),
                payload: .progressEventAppended(
                    event: checkpoint,
                    targetOverride: targetOverride,
                    resultingLifecycle: deal.lifecycle
                ),
                createdAt: now,
                in: db
            )
            let hydrated = try DealRelationalMapper.hydrateDeal(id: dealID, in: db, attachments: attachments) ?? deal
            return (hydrated, derived, hlc)
        }
        broadcast(.progressUpdated(dealID: dealID, derived: result.1, origin: changeOrigin))
        return result
    }

    @discardableResult
    public func setProgressEventExcluded(
        dealID: UUID,
        eventID: UUID,
        isExcluded: Bool
    ) async throws -> (DealItem, DerivedCampaignProgress, HybridLogicalClock) {
        let nodeID = self.nodeID
        let attachments = self.attachments
        let result: (DealItem, DerivedCampaignProgress, HybridLogicalClock) = try await dbPool.write { db in
            guard var deal = try DealRelationalMapper.hydrateDeal(id: dealID, in: db, attachments: attachments),
                  var details = deal.campaign,
                  let evIdx = details.progressEvents.firstIndex(where: { $0.id == eventID }) else {
                throw DealRepositoryError.eventNotFound(eventID)
            }
            let now = Date()
            let hlc = try Self.tickHLC(in: db, nodeID: nodeID, now: now)

            try db.execute(
                sql: """
                UPDATE campaign_progress_events
                SET is_excluded = ?, hlc_timestamp = ?
                WHERE id = ? AND deal_id = ?
                """,
                arguments: [isExcluded ? 1 : 0, hlc.encodedString, eventID.uuidString, dealID.uuidString]
            )

            if details.progressEvents[evIdx].transactionEventID != nil {
                try db.execute(
                    sql: """
                    UPDATE transaction_matches
                    SET status = ?, updated_at = ?
                    WHERE progress_event_id = ?
                    """,
                    arguments: [isExcluded ? "reverted" : "applied", now.timeIntervalSince1970, eventID.uuidString]
                )
            }

            details.progressEvents[evIdx].isExcluded = isExcluded
            details.progressEvents[evIdx].hlcTimestamp = hlc.encodedString
            let derived = details.recomputeDerivedProgress()
            if details.progressEvents[evIdx].kind == .checkpoint {
                try Self.reconcilePendingTransactionMatchesCutoff(
                    in: db,
                    dealID: dealID,
                    periodKey: details.periodKey,
                    activeCutoff: derived.verifiedAsOf,
                    now: now
                )
            }
            let nextStage = CampaignProgressLedger.reconcileCampaignLifecycle(
                current: deal.campaignLifecycle ?? .inProgress,
                derived: derived
            )

            deal.campaign = details
            deal.lifecycle = .campaign(nextStage)
            deal.updatedAt = now
            deal.hlcTimestamp = hlc.encodedString

            try DealRelationalMapper.writeDealNormalized(
                deal,
                preserveExistingLedger: false,
                hlc: hlc.encodedString,
                markSyncDirty: true,
                in: db
            )
            try Self.appendDealEvent(
                dealID: dealID,
                hlc: hlc.encodedString,
                authority: .userAuthoritative,
                payload: .progressEventExclusionSet(
                    eventID: eventID,
                    isExcluded: isExcluded,
                    resultingLifecycle: deal.lifecycle
                ),
                createdAt: now,
                in: db
            )
            let hydrated = try DealRelationalMapper.hydrateDeal(id: dealID, in: db, attachments: attachments) ?? deal
            return (hydrated, derived, hlc)
        }
        broadcast(.progressUpdated(dealID: dealID, derived: result.1, origin: .localUser))
        return result
    }

    @discardableResult
    public func replaceCheckpointCutoff(
        dealID: UUID,
        oldEventID: UUID,
        newAsOf: Date
    ) async throws -> (DealItem, DerivedCampaignProgress, HybridLogicalClock) {
        let nodeID = self.nodeID
        let attachments = self.attachments
        let result: (DealItem, DerivedCampaignProgress, HybridLogicalClock) = try await dbPool.write { db in
            guard var deal = try DealRelationalMapper.hydrateDeal(id: dealID, in: db, attachments: attachments),
                  var details = deal.campaign else {
                throw DealRepositoryError.dealNotFound(dealID)
            }
            let now = Date()
            let hlcExclude = try Self.tickHLC(in: db, nodeID: nodeID, now: now)
            let hlcNew = try Self.tickHLC(in: db, nodeID: nodeID, now: now)

            guard CampaignProgressLedger.replaceCheckpointCutoff(
                events: &details.progressEvents,
                oldEventID: oldEventID,
                newAsOf: newAsOf,
                hlcExclude: hlcExclude.encodedString,
                hlcNew: hlcNew.encodedString,
                now: now
            ) != nil else {
                throw DealRepositoryError.eventNotFound(oldEventID)
            }

            let derived = details.recomputeDerivedProgress()
            try Self.reconcilePendingTransactionMatchesCutoff(
                in: db,
                dealID: dealID,
                periodKey: details.periodKey,
                activeCutoff: derived.verifiedAsOf,
                now: now
            )
            let nextStage = CampaignProgressLedger.reconcileCampaignLifecycle(
                current: deal.campaignLifecycle ?? .inProgress,
                derived: derived
            )
            deal.campaign = details
            deal.lifecycle = .campaign(nextStage)
            deal.updatedAt = now
            deal.hlcTimestamp = hlcNew.encodedString

            try DealRelationalMapper.writeDealNormalized(
                deal,
                preserveExistingLedger: false,
                hlc: hlcNew.encodedString,
                markSyncDirty: true,
                in: db
            )
            let hydrated = try DealRelationalMapper.hydrateDeal(id: dealID, in: db, attachments: attachments) ?? deal
            return (hydrated, derived, hlcNew)
        }
        broadcast(.progressUpdated(dealID: dealID, derived: result.1, origin: .localUser))
        return result
    }

    /// Synchronizes `pendingConfirm` <-> `superseded` transaction matches against the active checkpoint cutoff.
    /// Moving a cutoff earlier (e.g., T+1 bank settlement lag) reopens post-cutoff matches for confirmation;
    /// moving it later or adding a newer checkpoint supersedes matches covered by the snapshot.
    private static func reconcilePendingTransactionMatchesCutoff(
        in db: Database,
        dealID: UUID,
        periodKey: String,
        activeCutoff: Date?,
        now: Date
    ) throws {
        let nowEpoch = now.timeIntervalSince1970
        if let cutoff = activeCutoff {
            let cutoffEpoch = cutoff.timeIntervalSince1970
            try db.execute(
                sql: """
                UPDATE transaction_matches
                SET status = 'superseded', updated_at = ?
                WHERE deal_id = ?
                  AND period_key = ?
                  AND status = 'pendingConfirm'
                  AND matched_at <= ?
                """,
                arguments: [nowEpoch, dealID.uuidString, periodKey, cutoffEpoch]
            )
            try db.execute(
                sql: """
                UPDATE transaction_matches
                SET status = 'pendingConfirm', updated_at = ?
                WHERE deal_id = ?
                  AND period_key = ?
                  AND status = 'superseded'
                  AND matched_at > ?
                """,
                arguments: [nowEpoch, dealID.uuidString, periodKey, cutoffEpoch]
            )
        } else {
            try db.execute(
                sql: """
                UPDATE transaction_matches
                SET status = 'pendingConfirm', updated_at = ?
                WHERE deal_id = ?
                  AND period_key = ?
                  AND status = 'superseded'
                """,
                arguments: [nowEpoch, dealID.uuidString, periodKey]
            )
        }
    }

    @discardableResult
    public func advanceCampaignToNextPeriod(
        dealID: UUID,
        earnedValueCNY: Double? = nil,
        earnedSummary: String = "",
        note: String = ""
    ) async throws -> (DealItem, HybridLogicalClock) {
        let nodeID = self.nodeID
        let attachments = self.attachments
        let result: (DealItem, HybridLogicalClock) = try await dbPool.write { db in
            guard var deal = try DealRelationalMapper.hydrateDeal(id: dealID, in: db, attachments: attachments),
                  var details = deal.campaign else {
                throw DealRepositoryError.notACampaign(dealID)
            }
            let now = Date()
            let hlc = try Self.tickHLC(in: db, nodeID: nodeID, now: now)
            let summaryText = earnedSummary.trimmingCharacters(in: .whitespacesAndNewlines)
            let cycle = CampaignCycleRecord(
                id: CampaignCalendar.deterministicCycleID(dealID: dealID, periodKey: details.periodKey),
                periodKey: details.periodKey,
                completedAt: now,
                finalValue: details.currentValue,
                targetValue: details.effectiveTarget,
                lifecycleAtClose: deal.campaignLifecycle ?? .inProgress,
                earnedValueCNY: earnedValueCNY.flatMap { $0 > 0 ? $0 : nil },
                earnedSummary: summaryText.isEmpty ? details.rewardDescription : summaryText,
                note: note.trimmingCharacters(in: .whitespacesAndNewlines)
            )
            details.completedCycles.removeAll { $0.periodKey == cycle.periodKey }
            details.completedCycles.insert(cycle, at: 0)

            let nextPeriod = CampaignCalendar.periodKey(for: details.recurrence, date: now, timeZoneID: details.timezoneID)
            details.periodKey = nextPeriod
            let seed = CampaignProgressEvent.checkpoint(
                dealID: dealID,
                periodKey: nextPeriod,
                authoritativeValue: 0,
                asOf: now,
                origin: .cycleSeedCheckpoint,
                note: "已归档 \(cycle.periodKey)，开启新周期 \(nextPeriod)",
                sourceLabel: "周期重置",
                createdAt: now,
                hlcTimestamp: hlc.encodedString
            )
            details.progressEvents.insert(seed, at: 0)
            details.recomputeDerivedProgress()
            deal.campaign = details
            deal.lifecycle = .campaign(.inProgress)
            deal.updatedAt = now
            deal.hlcTimestamp = hlc.encodedString
            deal.userEdited = true

            try DealRelationalMapper.writeDealNormalized(
                deal,
                preserveExistingLedger: false,
                hlc: hlc.encodedString,
                markSyncDirty: true,
                in: db
            )
            let hydrated = try DealRelationalMapper.hydrateDeal(id: dealID, in: db, attachments: attachments) ?? deal
            return (hydrated, hlc)
        }
        broadcast(.dealsUpserted(ids: [dealID], origin: .localUser))
        return result
    }

    @discardableResult
    public func deleteCampaignCycle(dealID: UUID, cycleID: UUID) async throws -> (DealItem, HybridLogicalClock) {
        let nodeID = self.nodeID
        let attachments = self.attachments
        let result: (DealItem, HybridLogicalClock) = try await dbPool.write { db in
            let now = Date()
            let hlc = try Self.tickHLC(in: db, nodeID: nodeID, now: now)
            try db.execute(
                sql: "UPDATE campaign_cycles SET is_deleted = 1, hlc_timestamp = ? WHERE id = ? AND deal_id = ?",
                arguments: [hlc.encodedString, cycleID.uuidString, dealID.uuidString]
            )
            try db.execute(
                sql: "UPDATE deals SET updated_at = ?, hlc_timestamp = ? WHERE id = ?",
                arguments: [now.timeIntervalSince1970, hlc.encodedString, dealID.uuidString]
            )
            try db.execute(
                sql: "UPDATE deal_sync_state SET sync_dirty = 1 WHERE deal_id = ?",
                arguments: [dealID.uuidString]
            )
            guard let hydrated = try DealRelationalMapper.hydrateDeal(id: dealID, in: db, attachments: attachments) else {
                throw DealRepositoryError.dealNotFound(dealID)
            }
            return (hydrated, hlc)
        }
        broadcast(.dealsUpserted(ids: [dealID], origin: .localUser))
        return result
    }

    @discardableResult
    public func rolloverRecurringCampaignsIfNeeded(now: Date = Date()) async throws -> [UUID] {
        let nodeID = self.nodeID
        let attachments = self.attachments
        let rolledIDs: [UUID] = try await dbPool.write { db in
            let candidateRows = try DealRow.fetchAll(
                db,
                sql: """
                SELECT d.*
                FROM deals d
                JOIN campaign_rules cr ON cr.deal_id = d.id
                WHERE d.is_deleted = 0
                  AND d.offer_kind = 'campaign'
                  AND d.lifecycle_state != 'ignored'
                  AND cr.recurrence != 'one_time'
                  AND (d.expire_time IS NULL OR d.expire_time >= ?)
                """,
                arguments: [now.timeIntervalSince1970]
            )
            let hydrated = try DealRelationalMapper.hydrateDeals(rows: candidateRows, in: db, attachments: attachments)
            var changedIDs: [UUID] = []
            for var deal in hydrated {
                if CampaignProgressLedger.rolloverRecurringCampaignIfNeeded(&deal, now: now) {
                    let hlc = try Self.tickHLC(in: db, nodeID: nodeID, now: now)
                    deal.hlcTimestamp = hlc.encodedString
                    try DealRelationalMapper.writeDealNormalized(
                        deal,
                        preserveExistingLedger: false,
                        hlc: hlc.encodedString,
                        markSyncDirty: true,
                        in: db
                    )
                    changedIDs.append(deal.id)
                }
            }
            return changedIDs
        }
        if !rolledIDs.isEmpty {
            broadcast(.dealsUpserted(ids: rolledIDs, origin: .rollover))
        }
        return rolledIDs
    }
}
