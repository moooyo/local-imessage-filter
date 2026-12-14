import Foundation

/// Cross-platform application coordinator for deal lifecycle transitions, campaign progress ledger mutations,
/// and consistent AI feedback recording across both macOS (`DealStore`) and iOS (`IOSDealStore`).
public final class DealMutationCoordinator: Sendable {
    public let repository: DealRepository

    public init(repository: DealRepository) {
        self.repository = repository
    }

    /// Transitions a deal's lifecycle and records an `.ignored` `AIFeedbackRecord` consistently on both macOS and iOS.
    @discardableResult
    public func transitionLifecycle(
        dealID: UUID,
        to lifecycle: DealLifecycle,
        explicitRestore: Bool = false
    ) async -> DealItem? {
        guard let (persisted, _) = try? await repository.transitionLifecycle(
            dealID: dealID,
            to: lifecycle,
            explicitRestore: explicitRestore
        ) else {
            return nil
        }

        if lifecycle.isIgnored {
            let snippet = persisted.rawText.isEmpty ? persisted.title : persisted.rawText
            try? await repository.recordAIFeedback(AIFeedbackRecord(
                dealID: persisted.id,
                snippet: snippet,
                isDeal: false,
                issuerName: persisted.issuerName,
                domain: persisted.domain,
                offerKind: persisted.offerKind,
                correctionKind: .ignored
            ))
        }
        return persisted
    }

    /// Toggles the user-authoritative prerequisite enrollment status (`.requiresEnrollment` AST checklist)
    /// and replicates it across devices via the append-only `domain_events` stream.
    @discardableResult
    public func setEnrollmentCompleted(dealID: UUID, isCompleted: Bool) async -> DealItem? {
        guard let (persisted, _) = try? await repository.setEnrollmentCompleted(
            dealID: dealID,
            isCompleted: isCompleted
        ) else {
            return nil
        }
        return persisted
    }

    /// Converts a deal between `.campaign` and `.reward` and records a `.reclassified` AI feedback calibration row.
    @discardableResult
    public func convertOfferKind(dealID: UUID, to kind: OfferKind) async -> DealItem? {
        guard let (persisted, _) = try? await repository.convertOfferKind(dealID: dealID, to: kind) else {
            return nil
        }
        let snippet = persisted.rawText.isEmpty ? persisted.title : persisted.rawText
        try? await repository.recordAIFeedback(AIFeedbackRecord(
            dealID: persisted.id,
            snippet: snippet,
            isDeal: true,
            issuerName: persisted.issuerName,
            domain: persisted.domain,
            offerKind: persisted.offerKind,
            correctionKind: .reclassified
        ))
        return persisted
    }

    @discardableResult
    public func setCampaignProgressCheckpoint(
        dealID: UUID,
        currentValue: Double,
        targetOverride: Double? = nil,
        note: String = "",
        sourceLabel: String = "手动校准",
        origin: ProgressEventOrigin = .manualCheckpoint,
        asOf: Date = Date(),
        forceCompleted: Bool = false
    ) async -> DerivedCampaignProgress? {
        guard let (_, derived, _) = try? await repository.appendProgressCheckpoint(
            dealID: dealID,
            authoritativeValue: currentValue,
            asOf: asOf,
            origin: origin,
            targetOverride: targetOverride,
            note: note,
            sourceLabel: sourceLabel,
            forceCompleted: forceCompleted
        ) else {
            return nil
        }
        return derived
    }

    @discardableResult
    public func addCampaignProgressDelta(
        dealID: UUID,
        delta: Double,
        note: String = "",
        sourceLabel: String = "手动记账"
    ) async -> DerivedCampaignProgress? {
        guard let (_, derived, _) = try? await repository.appendProgressDelta(
            dealID: dealID,
            signedDelta: delta,
            effectiveAt: Date(),
            origin: .manualDelta,
            note: note,
            sourceLabel: sourceLabel
        ) else {
            return nil
        }
        return derived
    }

    public func setProgressEventExcluded(dealID: UUID, eventID: UUID, isExcluded: Bool) async {
        _ = try? await repository.setProgressEventExcluded(
            dealID: dealID,
            eventID: eventID,
            isExcluded: isExcluded
        )
    }

    @discardableResult
    public func replaceCheckpointCutoff(
        dealID: UUID,
        checkpointEventID: UUID,
        newAsOf: Date
    ) async -> DerivedCampaignProgress? {
        guard let (_, derived, _) = try? await repository.replaceCheckpointCutoff(
            dealID: dealID,
            oldEventID: checkpointEventID,
            newAsOf: newAsOf
        ) else {
            return nil
        }
        return derived
    }

    public func advanceCampaignToNextPeriod(
        dealID: UUID,
        earnedValueCNY: Double? = nil,
        earnedSummary: String = "",
        note: String = ""
    ) async {
        _ = try? await repository.advanceCampaignToNextPeriod(
            dealID: dealID,
            earnedValueCNY: earnedValueCNY,
            earnedSummary: earnedSummary,
            note: note
        )
    }

    public func deleteCampaignCycle(dealID: UUID, cycleID: UUID) async {
        _ = try? await repository.deleteCampaignCycle(dealID: dealID, cycleID: cycleID)
    }

    public func softDeleteDeals(ids: [UUID]) async {
        _ = try? await repository.softDeleteDeals(ids: ids)
    }
}
