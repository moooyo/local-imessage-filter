import Foundation
import GRDB

public struct EnrollmentReceiptUndo: Hashable, Sendable {
    fileprivate let scope: UUID
    fileprivate let version: Int
    fileprivate let revision: Int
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
        verifiedEnrollmentCycle: EnrollmentCycle? = nil,
        now: String = ISO8601Timestamp.string()
    ) throws -> EnrollmentReceiptUndo {
        guard pending.fact.category == .enrollment else { throw WriteConflict.stale("receipt") }
        return try db.write { db in
            let (source, current, saved, reviewed) = try Self.review(
                sourceId, pending, offer, periodKey, holdingID, base,
                verifiedEnrollmentCycle: verifiedEnrollmentCycle, now: now, in: db
            )
            var record = reviewed
            let windows = CalendarPlanner.enrollmentSlots(for: current, period: periodKey)
            let slot = slot ?? windows.first.flatMap { key in
                windows.count == 1 && saved?.occurrenceStates["enrollment:" + key] != nil ? key : nil
            }
            if let slot {
                guard windows.contains(slot) else { throw WriteConflict.stale("occurrence") }
            } else if windows.count > 1 { throw WriteConflict.stale("occurrence") }
            let row = try WalletRepository.upsertParticipation(offerId: offer.id, periodKey: periodKey,
                subjectHoldingId: holdingID, now: now, in: db) { row in
                row.setEnrollmentSource(source.id, present: true, now: now)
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
            record.slot = slot
            if slot != nil { record.review.selections.insert(.slot) }
            record.participationID = row.id
            try record.transition(to: .applied, in: db)
            try WalletRepository.reconcileRewards(offerId: offer.id, periodKey: periodKey, now: now, in: db)
            return EnrollmentReceiptUndo(scope: undoScope, version: record.version, revision: source.revision,
                pending: pending, sourceID: source.id, previous: saved, confirmed: row,
                previousTracking: current.trackedAt, slot: slot)
        }
    }

    /// Select an existing unit, not an offer, when several vouchers have the same credential.
    public func confirmVoucherMatch(_ pending: PendingFactItem, basedOn voucher: EntitlementRecord,
                                    now: String = ISO8601Timestamp.string()) throws {
        try db.write { db in
            guard var record = try ReceiptFact.fetchOne(db, key: pending.id), record.decision == .pending,
                  record.review == pending, pending.correction == .credential, record.entitlementIDs.count <= 1,
                  pending.candidateEntitlementIds.contains(voucher.id),
                  let source = try SourceRecord.fetchOne(db, key: record.sourceID), source.revision == record.sourceRevision,
                  case .grantEntitlements(var grants) = EvidenceGuard.validate(.init(pending.fact, source: source), match: .unresolved([])),
                  grants.count == 1 else { throw WriteConflict.stale("receipt") }
            record.bind(&grants)
            var provisional: EntitlementRecord?
            let candidates: [EntitlementRecord]
            if let id = record.entitlementIDs.first {
                guard let row = try EntitlementRecord.fetchOne(db, key: id), row.deletedAt == nil,
                      row.storedCode == nil, row.family == .voucherInstance else { throw WriteConflict.stale("credential") }
                guard try WalletRepository.resolved(row, in: db).voucherView == nil else { throw WriteConflict.stale("credential") }
                provisional = row
                candidates = [row] + (try WalletRepository.lateCredentialMatch(applying: grants[0], to: row, in: db).candidates)
            } else {
                candidates = try WalletRepository.matchCredentialEntitlement(for: grants[0], in: db).candidates
            }
            guard var asset = candidates.first(where: { $0.id == voucher.id }), asset.deletedAt == nil,
                  asset.localRevision == voucher.localRevision, asset.state == voucher.state,
                  asset.credentialCode == voucher.credentialCode else { throw WriteConflict.stale("credential") }
            if var extra = provisional, extra.id != asset.id {
                // Only an untouched, independently created placeholder can be folded away.
                // Never discard an intervening use, edit or another receipt's ownership.
                guard try extra.canFoldReceiptPlaceholder(for: record, in: db) else { throw WriteConflict.stale("credential") }
                extra.deletedAt = now
                extra.userFieldTimestamps["deleted_at"] = now
                extra.localRevision += 1
                extra.syncDirty = true
                try extra.update(db)
            }
            if provisional?.id == asset.id {
                asset.credentialCode = grants[0].credentialCode
                asset.userFieldTimestamps["credential_code"] = FieldClock.next(now, after: asset.userFieldTimestamps["credential_code"])
            }
            try WalletRepository.mergeGrantedEntitlement(&asset, from: grants[0], in: db, now: now)
            record.entitlementIDs = [asset.id]
            record.offerID = asset.linkedOfferId
            record.periodKey = asset.periodKey
            record.participationID = asset.linkedParticipationId
            if asset.linkedHoldingIds.count == 1 { record.holdingID = asset.linkedHoldingIds[0] }
            record.review.correction = nil
            record.review.candidateEntitlementIds = []
            if let offer = record.offerID, let period = record.periodKey {
                try WalletRepository.reconcileRewards(offerId: offer, periodKey: period, now: now, in: db)
            }
            try record.transition(to: .applied, in: db)
        }
    }

    /// Resolve a progress or award receipt without manufacturing an enrollment.
    @discardableResult
    public func confirmPendingCampaignFact(
        sourceId: String, pending: PendingFactItem, offer: OfferRecord, periodKey: String,
        holdingID: String? = nil, basedOn base: ParticipationRecord? = nil, now: String = ISO8601Timestamp.string()
    ) throws -> ReceiptFact {
        try db.write { db in
            let (source, current, saved, reviewed) = try Self.review(sourceId, pending, offer, periodKey, holdingID, base, in: db)
            var record = reviewed
            var evidence = EvidenceGuard.ResolvedFact(pending.fact, source: source)
            evidence.key = record.id
            switch EvidenceGuard.validate(evidence, match: .selected(current.id)) {
            case .recordProgress(let snapshot):
                let row = try WalletRepository.applyOfficialProgress(offerId: offer.id, periodKey: periodKey,
                    subjectHoldingId: holdingID, snapshot: snapshot, now: now, in: db)
                record.participationID = row.id
                record.logID = snapshot.id
                try WalletRepository.reconcileRewards(offerId: offer.id, periodKey: periodKey, now: now, in: db)
            case .grantEntitlements(var grants):
                record.participationID = saved?.id
                record.bind(&grants)
                if record.entitlementIDs.isEmpty {
                    record.entitlementIDs = try WalletRepository.grantEntitlements(grants, in: db, now: now).map(\.id)
                } else {
                    guard record.entitlementIDs.count == grants.count else { throw WriteConflict.stale("receipt") }
                    for (id, grant) in zip(record.entitlementIDs, grants) {
                        guard var asset = try EntitlementRecord.fetchOne(db, key: id), asset.deletedAt == nil,
                              asset.linkedOfferId == nil || asset.linkedOfferId == current.id else { throw WriteConflict.stale("receipt") }
                        if grant.storedCode != nil { asset = try WalletRepository.resolved(asset, in: db) }
                        guard case .none = try WalletRepository.lateCredentialMatch(applying: grant, to: asset, in: db)
                        else { throw WriteConflict.stale("credential") }
                        if let holdingID, asset.linkedHoldingIds.isEmpty {
                            asset.linkedHoldingIds = [holdingID]
                            let field = "link:" + holdingID
                            asset.userFieldTimestamps[field] = FieldClock.next(now, after: asset.userFieldTimestamps[field])
                        }
                        try WalletRepository.mergeGrantedEntitlement(&asset, from: grant, in: db,
                            now: FieldClock.next(now, after: asset.systemUpdatedAt))
                    }
                    try WalletRepository.reconcileRewards(offerId: offer.id, periodKey: periodKey, now: now, in: db)
                }
            default: throw WriteConflict.stale("receipt")
            }
            try record.transition(to: .applied, in: db)
            return record
        }
    }

    private static func review(
        _ sourceID: String, _ pending: PendingFactItem, _ offer: OfferRecord, _ period: String,
        _ holdingID: String?, _ base: ParticipationRecord?,
        verifiedEnrollmentCycle: EnrollmentCycle? = nil,
        now: String = ISO8601Timestamp.string(),
        in db: Database
    ) throws -> (SourceRecord, OfferRecord, ParticipationRecord?, ReceiptFact) {
        guard let source = try SourceRecord.fetchOne(db, key: sourceID),
              var record = try ReceiptFact.fetchOne(db, key: pending.id), record.decision == .pending,
              record.sourceID == sourceID, record.review == pending, record.sourceRevision == source.revision,
              !pending.conflictsWithSelection, pending.candidateEntitlementIds.isEmpty,
              pending.candidateOfferIds.contains(offer.id),
              var current = try OfferRecord.fetchOne(db, key: offer.id), current.canStillAbsorb(matched: offer),
              current.planningJSON == offer.planningJSON,
              current.userFieldTimestamps["planning_json"] == offer.userFieldTimestamps["planning_json"],
              current.userFieldTimestamps["unlock:planning_json"] == offer.userFieldTimestamps["unlock:planning_json"],
              !current.splitFromSourceIds.contains(sourceID)
        else { throw WriteConflict.stale("receipt") }
        let evidence = EvidenceGuard.ResolvedFact(pending.fact, source: source)
        let category = pending.fact.category
        if category == .enrollment {
            guard case .confirmEnrollment = EvidenceGuard.validate(evidence, match: .selected(current.id)) else {
                throw WriteConflict.stale("receipt")
            }
        }
        var shouldPersistCycle = false
        if let verifiedEnrollmentCycle {
            // The inline picker can resolve uncertainty, not rewrite a verified rule or valid receipt.
            guard current.planningRules?.enrollmentCycle == nil || current.planningRules?.enrollmentCycle == verifiedEnrollmentCycle
            else { throw WriteConflict.stale("period") }
            if case .valid(let key) = CalendarPlanner.receiptPeriodStatus(for: evidence.period, offer: current), key != period {
                throw WriteConflict.stale("period")
            }
            var rules = current.planningRules ?? OfferPlanningRules()
            if rules.enrollmentCycle != verifiedEnrollmentCycle {
                rules.enrollmentCycle = verifiedEnrollmentCycle
                current.planningRules = rules
                var ts = current.userFieldTimestamps
                let unlock = ts.removeValue(forKey: "unlock:planning_json")
                ts["planning_json"] = FieldClock.next(now, after: ts["planning_json"] ?? unlock)
                current.userFieldTimestamps = ts
                current.syncDirty = true
                current.localRevision += 1
                shouldPersistCycle = true
            }
        }
        let id = DeterministicUUID.participationID(offerId: offer.id, periodKey: period, subjectHoldingId: holdingID)
        let saved = try ParticipationRecord.fetchOne(db, key: id)
        let periodResolution = CalendarPlanner.resolveReceiptPeriod(
            modelPeriod: evidence.period,
            manualInput: period,
            for: current,
            hasExistingParticipation: saved != nil,
            category: category
        )
        guard periodResolution.isValid, periodResolution.effectivePeriod == period else {
            throw WriteConflict.stale("period")
        }
        guard base?.id == saved?.id, base?.enrollmentState == saved?.enrollmentState,
              base?.occurrenceStates == saved?.occurrenceStates,
              base?.userFieldTimestamps["tracking_enabled"] == saved?.userFieldTimestamps["tracking_enabled"],
              base?.userFieldTimestamps["enrollment_state"] == saved?.userFieldTimestamps["enrollment_state"]
        else { throw WriteConflict.stale("participation") }
        // Existing periods and holdings are suggestions, not a whitelist of legal targets.
        if let holdingID {
            guard let card = try HoldingRecord.fetchOne(db, key: holdingID), card.active, card.kind != .region,
                  saved != nil || card.canonicalInstitution == IssuerRegistry.canonicalName(for: pending.fact.issuer),
                  pending.fact.cardLast4.map({ suffix in
                      let digits = suffix.filter(\.isNumber)
                      return card.kind == .card && digits.count == 4 && card.last4?.filter(\.isNumber) == digits
                  }) ?? true else { throw WriteConflict.stale("holding") }
        } else {
            if pending.fact.cardLast4 != nil { throw WriteConflict.stale("holding") }
            if saved == nil, try ParticipationRecord.filter(Column("offer_id") == current.id && Column("period_key") == period)
                .fetchCount(db) > 0 { throw WriteConflict.stale("holding") }
        }
        if shouldPersistCycle {
            try current.update(db)
        }
        record.review.selections = [.offer, .period]
        if holdingID != nil { record.review.selections.insert(.holding) }
        record.review.correction = nil
        record.offerID = current.id
        record.periodKey = period
        record.holdingID = holdingID
        return (source, current, saved, record)
    }

    /// Reopen only this decision. Do not revert an intervening enrollment or a different period.
    public func undoPendingEnrollment(_ undo: EnrollmentReceiptUndo, now: String = ISO8601Timestamp.string()) throws {
        try db.write { db in
            let confirmed = undo.confirmed
            guard undo.scope == undoScope, let source = try SourceRecord.fetchOne(db, key: undo.sourceID),
                  source.revision == undo.revision, var record = try ReceiptFact.fetchOne(db, key: undo.pending.id),
                  record.sourceID == source.id, record.version == undo.version, record.decision == .applied,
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
            try WalletRepository.revertAutomaticTracking(
                for: &row,
                confirmed: confirmed,
                previous: undo.previous,
                offer: &offer,
                previousOfferTrackedAt: undo.previousTracking,
                now: now,
                in: db
            )
            if undo.previous?.sourceIds.contains(source.id) != true,
               !row.logs.contains(where: { $0.sourceId == source.id }) {
                row.setEnrollmentSource(source.id, present: false, now: now)
            }
            row.syncDirty = true
            row.localRevision += 1
            try row.update(db)
            record.review = undo.pending
            record.participationID = nil
            record.offerID = nil
            record.holdingID = nil
            record.periodKey = nil
            record.slot = nil
            try record.transition(to: .pending, in: db)
        }
    }
}
