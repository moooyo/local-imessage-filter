import Foundation
import GRDB

public struct EnrollmentReceiptUndo: Hashable, Sendable {
    fileprivate let pending: PendingFactItem
    fileprivate let sourceID: String
    fileprivate let previous: ParticipationRecord?
    fileprivate let confirmed: ParticipationRecord
    fileprivate let previousTracking: String?
    fileprivate let slot: String?
}

extension SourceRepository {
    /// Resolve a specific pending enrollment, not whichever period is visible on the device.
    /// The reviewed offer and participation are checked again before consuming the pending fact.
    @discardableResult
    public func confirmPendingEnrollment(
        sourceId: String, pending: PendingFactItem, offer: OfferRecord, periodKey: String,
        holdingID: String? = nil, slot: String? = nil, basedOn base: ParticipationRecord? = nil,
        now: String = ISO8601Timestamp.string()
    ) throws -> EnrollmentReceiptUndo {
        try db.write { db in
            guard var source = try SourceRecord.fetchOne(db, key: sourceId),
                  source.pendingFacts.contains(pending), !source.appliedFactIds.contains(pending.id),
                  pending.fact.category == .enrollment, pending.candidateOfferIds.contains(offer.id),
                  let current = try OfferRecord.fetchOne(db, key: offer.id), current.canStillAbsorb(matched: offer),
                  current.planningJSON == offer.planningJSON,
                  case .confirmEnrollment = EvidenceGuard.validateFact(pending.fact, source: source, match: .selected(current.id))
            else { throw WriteConflict.stale("receipt") }
            let explicit = pending.fact.period?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !periodKey.isEmpty, explicit.isEmpty || explicit == periodKey,
                  pending.candidatePeriodKeys.isEmpty || pending.candidatePeriodKeys.contains(periodKey)
            else { throw WriteConflict.stale("period") }
            let id = DeterministicUUID.participationID(offerId: offer.id, periodKey: periodKey, subjectHoldingId: holdingID)
            let saved = try ParticipationRecord.fetchOne(db, key: id)
            guard base?.id == saved?.id, base?.enrollmentState == saved?.enrollmentState,
                  base?.occurrenceStates == saved?.occurrenceStates,
                  base?.userFieldTimestamps["tracking_enabled"] == saved?.userFieldTimestamps["tracking_enabled"],
                  base?.userFieldTimestamps["enrollment_state"] == saved?.userFieldTimestamps["enrollment_state"]
            else { throw WriteConflict.stale("participation") }
            if let holdingID {
                guard let card = try HoldingRecord.fetchOne(db, key: holdingID), card.active, card.kind != .region,
                      saved != nil || card.canonicalInstitution == IssuerRegistry.canonicalName(for: pending.fact.issuer),
                      pending.fact.cardLast4.map({ suffix in
                          let digits = suffix.filter(\.isNumber)
                          return card.kind == .card && digits.count == 4 && card.last4?.filter(\.isNumber) == digits
                      }) ?? true,
                      pending.candidateHoldingIds.isEmpty || pending.candidateHoldingIds.contains(holdingID)
                else { throw WriteConflict.stale("holding") }
            } else if !pending.candidateHoldingIds.isEmpty || pending.fact.cardLast4 != nil {
                throw WriteConflict.stale("holding")
            }
            if saved == nil, try ParticipationRecord.filter(Column("offer_id") == current.id && Column("period_key") == periodKey).fetchCount(db) > 0 {
                throw WriteConflict.stale("participation")
            }
            let windows = CampaignScope.enrollmentSlots(for: current, period: periodKey)
            if let slot {
                guard windows.contains(slot) else { throw WriteConflict.stale("occurrence") }
            } else if windows.count > 1 { throw WriteConflict.stale("occurrence") }
            let row = try WalletRepository.upsertParticipation(offerId: offer.id, periodKey: periodKey,
                subjectHoldingId: holdingID, now: now, in: db) { row in
                row.sourceIds = Set(row.sourceIds + [source.id]).sorted()
                if let slot {
                    let key = "enrollment:" + slot
                    row.occurrenceStates[key] = .init(status: .enrolled, updatedAt: FieldClock.next(now, after: row.occurrenceStates[key]?.updatedAt))
                } else {
                    row.enrollmentState = .enrolled
                    row.userFieldTimestamps["enrollment_state"] = FieldClock.next(now, after: row.userFieldTimestamps["enrollment_state"])
                }
                if row.userFieldTimestamps["tracking_enabled"] == nil && !CalendarPlanner.isCampaignExplicitlyStopped(current) {
                    row.trackingEnabled = true
                }
            }
            source.pendingFacts.removeAll { $0.id == pending.id }
            source.appliedFactIds.insert(pending.id)
            source.updatedAt = now
            try source.update(db)
            return EnrollmentReceiptUndo(pending: pending, sourceID: source.id, previous: saved, confirmed: row,
                                         previousTracking: current.trackedAt, slot: slot)
        }
    }

    /// Reopen only this decision. Do not revert an intervening enrollment or a different period.
    public func undoPendingEnrollment(_ undo: EnrollmentReceiptUndo, now: String = ISO8601Timestamp.string()) throws {
        try db.write { db in
            let confirmed = undo.confirmed
            guard var source = try SourceRecord.fetchOne(db, key: undo.sourceID),
                  source.appliedFactIds.contains(undo.pending.id),
                  var row = try ParticipationRecord.fetchOne(db, key: confirmed.id),
                  var offer = try OfferRecord.fetchOne(db, key: confirmed.offerId), offer.deletedAt == nil,
                  row.enrollmentState == confirmed.enrollmentState, row.occurrenceStates == confirmed.occurrenceStates,
                  row.sourceIds == confirmed.sourceIds, row.trackingEnabled == confirmed.trackingEnabled,
                  row.userFieldTimestamps["enrollment_state"] == confirmed.userFieldTimestamps["enrollment_state"],
                  row.userFieldTimestamps["tracking_enabled"] == confirmed.userFieldTimestamps["tracking_enabled"]
            else { throw WriteConflict.stale("receipt") }
            if let slot = undo.slot {
                let key = "enrollment:" + slot
                row.occurrenceStates[key] = OccurrenceState(status: undo.previous?.occurrenceStates[key]?.status ?? .notEnrolled,
                                                           updatedAt: FieldClock.next(now, after: row.occurrenceStates[key]?.updatedAt))
            } else if row.enrollmentState != undo.previous?.enrollmentState {
                row.enrollmentState = undo.previous?.enrollmentState ?? .notEnrolled
                row.userFieldTimestamps["enrollment_state"] = FieldClock.next(now, after: row.userFieldTimestamps["enrollment_state"])
            }
            if row.trackingEnabled && undo.previous?.trackingEnabled != true {
                guard row.reminderLevel == confirmed.reminderLevel, row.personalReminders == confirmed.personalReminders,
                      row.logs == confirmed.logs else { throw WriteConflict.stale("tracking") }
                row.trackingEnabled = false
                row.userFieldTimestamps["tracking_enabled"] = FieldClock.next(now, after: row.userFieldTimestamps["tracking_enabled"])
                let others = try ParticipationRecord.filter(Column("offer_id") == offer.id && Column("id") != row.id
                                                            && Column("tracking_enabled") == true).fetchCount(db)
                if others == 0 && undo.previousTracking == nil {
                    offer.trackedAt = nil
                    offer.userFieldTimestamps["tracked_at"] = FieldClock.next(now, after: offer.userFieldTimestamps["tracked_at"])
                    offer.syncDirty = true
                    offer.localRevision += 1
                    try offer.update(db)
                }
            }
            row.syncDirty = true
            row.localRevision += 1
            try row.update(db)
            source.appliedFactIds.remove(undo.pending.id)
            source.pendingFacts.append(undo.pending)
            source.updatedAt = now
            try source.update(db)
        }
    }
}
