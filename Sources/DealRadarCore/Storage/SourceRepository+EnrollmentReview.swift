import Foundation
import GRDB

public struct EnrollmentReceiptUndo: Hashable, Sendable {
    fileprivate struct CycleMutation: Hashable, Sendable {
        let previousPlanningJSON: String?
        let previousPlanningTimestamp: String?
        let confirmedPlanningJSON: String?
        let confirmedPlanningTimestamp: String?
    }

    fileprivate struct ReboundEntitlement: Hashable, Sendable {
        let entitlementID: String
        let previousHoldingIDs: [String]
    }

    fileprivate let scope: UUID
    fileprivate let version: Int
    fileprivate let revision: Int
    fileprivate let pending: PendingFactItem
    fileprivate let sourceID: String
    fileprivate let previous: ParticipationRecord?
    fileprivate let confirmed: ParticipationRecord
    fileprivate let previousTracking: String?
    fileprivate let slot: String?
    fileprivate let cycleMutation: CycleMutation?
    fileprivate let reboundEntitlements: [ReboundEntitlement]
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
            let originalPlanningJSON = offer.planningJSON
            let originalPlanningTimestamp = offer.userFieldTimestamps["planning_json"]
            let (source, current, saved, reviewed) = try Self.review(
                sourceId, pending, offer, periodKey, holdingID, base,
                verifiedEnrollmentCycle: verifiedEnrollmentCycle, now: now, in: db
            )
            let cycleMutation: EnrollmentReceiptUndo.CycleMutation?
            if current.planningJSON != originalPlanningJSON
                || current.userFieldTimestamps["planning_json"] != originalPlanningTimestamp {
                cycleMutation = .init(
                    previousPlanningJSON: originalPlanningJSON,
                    previousPlanningTimestamp: originalPlanningTimestamp,
                    confirmedPlanningJSON: current.planningJSON,
                    confirmedPlanningTimestamp: current.userFieldTimestamps["planning_json"]
                )
            } else {
                cycleMutation = nil
            }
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
                    row.setPeriodEnrollment(.enrolled, at: source.receivedAt)
                    row.enrollmentLocked = true
                }
                if row.trackingSource == .none && !CalendarPlanner.isCampaignExplicitlyStopped(current) {
                    row.trackingEnabled = true
                    row.trackingSource = .auto
                }
            }
            record.slot = slot
            if slot != nil { record.review.selections.insert(.slot) }
            record.participationID = row.id
            try record.transition(to: .applied, in: db)

            let preUnlinked = try EntitlementRecord.filter(
                Column("deleted_at") == nil
                    && Column("linked_offer_id") == offer.id
                    && Column("period_key") == periodKey
                    && Column("linked_participation_id") == nil
                    && [WalletFamily.voucherInstance.rawValue, WalletFamily.recurringClaimRight.rawValue].contains(Column("family"))
            ).fetchAll(db)
            let preHoldingsByID = Dictionary(uniqueKeysWithValues: preUnlinked.map { ($0.id, $0.linkedHoldingIds) })

            try WalletRepository.reconcileRewards(offerId: offer.id, periodKey: periodKey, now: now, in: db)

            let reboundEntitlements: [EnrollmentReceiptUndo.ReboundEntitlement]
            if !preHoldingsByID.isEmpty {
                let refreshed = try EntitlementRecord.filter(keys: Array(preHoldingsByID.keys)).fetchAll(db)
                reboundEntitlements = refreshed
                    .filter { $0.deletedAt == nil && $0.linkedParticipationId == row.id }
                    .map { .init(entitlementID: $0.id, previousHoldingIDs: preHoldingsByID[$0.id] ?? []) }
                    .sorted { $0.entitlementID < $1.entitlementID }
            } else {
                reboundEntitlements = []
            }

            return EnrollmentReceiptUndo(scope: undoScope, version: record.version, revision: source.revision,
                pending: pending, sourceID: source.id, previous: saved, confirmed: row,
                previousTracking: current.trackedAt, slot: slot,
                cycleMutation: cycleMutation, reboundEntitlements: reboundEntitlements)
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
            if let selectedOffer = WalletRepository.nonEmpty(voucher.linkedOfferId),
               selectedOffer != WalletRepository.nonEmpty(grants[0].linkedOfferId) {
                grants[0].linkedOfferId = selectedOffer
                if let selectedPeriod = WalletRepository.nonEmpty(voucher.periodKey) {
                    grants[0].periodKey = selectedPeriod
                }
                grants[0].linkedParticipationId = voucher.linkedParticipationId
            }
            var provisional: EntitlementRecord?
            let candidates: [EntitlementRecord]
            if let id = record.entitlementIDs.first {
                guard let row = try EntitlementRecord.fetchOne(db, key: id), row.deletedAt == nil,
                      row.storedCode == nil, row.family == .voucherInstance else { throw WriteConflict.stale("credential") }
                guard try WalletRepository.resolved(row, in: db).voucherView == nil else { throw WriteConflict.stale("credential") }
                provisional = row
                if voucher.id != row.id,
                   let selectedOffer = WalletRepository.nonEmpty(voucher.linkedOfferId),
                   selectedOffer != WalletRepository.nonEmpty(row.linkedOfferId) {
                    candidates = [row] + (try WalletRepository.matchCredentialEntitlement(
                        for: grants[0], excludingId: row.id, in: db
                    ).candidates)
                } else {
                    candidates = [row] + (try WalletRepository.lateCredentialMatch(applying: grants[0], to: row, in: db).candidates)
                }
            } else {
                candidates = try WalletRepository.matchCredentialEntitlement(for: grants[0], in: db).candidates
            }
            guard var asset = candidates.first(where: { $0.id == voucher.id }), asset.deletedAt == nil,
                  asset.state == voucher.state, asset.credentialCode == voucher.credentialCode,
                  asset.expiresAt == voucher.expiresAt, asset.logsJSON == voucher.logsJSON,
                  asset.metadataJSON == voucher.metadataJSON, asset.lockedFieldsJSON == voucher.lockedFieldsJSON,
                  asset.unlinkedHoldingIdsJSON == voucher.unlinkedHoldingIdsJSON
            else { throw WriteConflict.stale("credential") }
            if var extra = provisional, extra.id != asset.id {
                // Only an untouched, independently created placeholder can be folded away.
                // Never discard an intervening use, edit or another receipt's ownership.
                guard try extra.canFoldReceiptPlaceholder(for: record, in: db) else { throw WriteConflict.stale("credential") }
                extra.deletedAt = now
                try extra.update(db)
            }
            if provisional?.id == asset.id {
                asset.credentialCode = grants[0].credentialCode
                asset.lockedFields.insert("credential_code")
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
                let row = try WalletRepository.upsertParticipation(
                    offerId: offer.id,
                    periodKey: periodKey,
                    subjectHoldingId: holdingID,
                    now: now,
                    in: db
                ) { rec in
                    var logs = rec.logs
                    if let idx = logs.firstIndex(where: {
                        ($0.id == snapshot.id || $0.mergeKey == snapshot.mergeKey)
                            && $0.origin == .official
                            && $0.deletedAt != nil
                    }) {
                        logs.remove(at: idx)
                        rec.logs = logs
                    }
                    rec.appendProgress(snapshot)
                }
                try WalletRepository.syncOfficialSpendProgress(row, now: now, in: db)
                record.participationID = row.id
                record.logID = snapshot.id
                try WalletRepository.reconcileRewards(offerId: offer.id, periodKey: periodKey, now: now, in: db)
            case .grantEntitlements(var grants):
                record.participationID = saved?.id
                record.bind(&grants)
                if record.entitlementIDs.isEmpty {
                    let granted = try WalletRepository.grantEntitlements(grants, in: db, now: now)
                    record.entitlementIDs = granted.map(\.id)
                    if granted.isEmpty {
                        record.offerID = nil
                        record.participationID = nil
                        record.holdingID = nil
                        record.periodKey = nil
                        try record.transition(to: .retired, in: db)
                        return record
                    }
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
                            asset.unlinkedHoldingIds.removeAll { $0 == holdingID }
                        }
                        try WalletRepository.mergeGrantedEntitlement(&asset, from: grant, in: db, now: now)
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
                ts["planning_json"] = FieldClock.next(now, after: ts["planning_json"])
                current.userFieldTimestamps = ts
                shouldPersistCycle = true
            }
        }
        let saved = try WalletRepository.fetchParticipationByScope(
            offerId: offer.id,
            periodKey: period,
            subjectHoldingId: holdingID,
            in: db
        )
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
              base?.trackingEnabled == saved?.trackingEnabled,
              base?.trackingSource == saved?.trackingSource,
              base?.trackingGeneration == saved?.trackingGeneration,
              base?.enrollmentLocked == saved?.enrollmentLocked
        else { throw WriteConflict.stale("participation") }
        // Existing periods and holdings are suggestions, not a whitelist of legal targets.
        let normalizedLast4 = CampaignScope.normalizedCardLast4(pending.fact.cardLast4)
        if let holdingID {
            guard let card = try HoldingRecord.fetchOne(db, key: holdingID), card.active, card.kind != .region,
                  saved != nil || CampaignScope.cardMatchesIssuer(card, rawIssuer: pending.fact.issuer, allowUnsetNetwork: true),
                  normalizedLast4.map({ digits in
                      card.kind == .card && card.last4?.filter(\.isNumber) == digits
                  }) ?? true else { throw WriteConflict.stale("holding") }
        } else {
            if normalizedLast4 != nil { throw WriteConflict.stale("holding") }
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
                  row.enrollmentLocked == confirmed.enrollmentLocked,
                  row.trackingSource == confirmed.trackingSource,
                  row.trackingGeneration == confirmed.trackingGeneration
            else { throw WriteConflict.stale("receipt") }
            if let slot = undo.slot {
                let key = "enrollment:" + slot
                row.occurrenceStates[key] = OccurrenceState(status: undo.previous?.occurrenceStates[key]?.status ?? .notEnrolled,
                                                           updatedAt: FieldClock.next(now, after: row.occurrenceStates[key]?.updatedAt))
            } else if row.enrollmentState != undo.previous?.enrollmentState {
                row.enrollmentState = undo.previous?.enrollmentState ?? .notEnrolled
                row.enrollmentConfirmedAt = undo.previous?.enrollmentConfirmedAt
                row.enrollmentLocked = undo.previous?.enrollmentLocked ?? false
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
            if let cycle = undo.cycleMutation,
               offer.planningJSON == cycle.confirmedPlanningJSON,
               offer.userFieldTimestamps["planning_json"] == cycle.confirmedPlanningTimestamp {
                offer.planningJSON = cycle.previousPlanningJSON
                var ts = offer.userFieldTimestamps
                if let prevTS = cycle.previousPlanningTimestamp {
                    ts["planning_json"] = prevTS
                } else {
                    ts.removeValue(forKey: "planning_json")
                }
                offer.userFieldTimestamps = ts
                try offer.update(db)
            }
            if undo.previous?.sourceIds.contains(source.id) != true,
               !row.logs.contains(where: { $0.sourceId == source.id }) {
                row.setEnrollmentSource(source.id, present: false, now: now)
            }
            for rebound in undo.reboundEntitlements {
                guard var ent = try EntitlementRecord.fetchOne(db, key: rebound.entitlementID),
                      ent.deletedAt == nil,
                      ent.linkedParticipationId == confirmed.id else { continue }
                ent.linkedParticipationId = nil
                if rebound.previousHoldingIDs.isEmpty,
                   let subject = confirmed.subjectHoldingId,
                   ent.linkedHoldingIds == [subject] {
                    ent.linkedHoldingIds = []
                }
                try ent.update(db)
                try ReceiptFact.refreshParticipation(for: ent, in: db)
                if rebound.previousHoldingIDs.isEmpty, let subject = confirmed.subjectHoldingId {
                    let facts = try ReceiptFact.filter(sql: """
                        offer_id = ? AND period_key = ? AND holding_id = ?
                          AND EXISTS (SELECT 1 FROM json_each(entitlement_ids) WHERE value = ?)
                        """, arguments: [confirmed.offerId, confirmed.periodKey, subject, ent.id]).fetchAll(db)
                    for var rf in facts where !rf.review.selections.contains(.holding)
                        && CampaignScope.normalizedCardLast4(rf.review.fact.cardLast4) == nil {
                        rf.holdingID = nil
                        rf.version += 1
                        try rf.update(db)
                    }
                }
            }
            record.review = undo.pending
            record.participationID = nil
            record.offerID = nil
            record.holdingID = nil
            record.periodKey = nil
            record.slot = nil
            try record.transition(to: .pending, in: db)

            let isEmptyGhost = try undo.previous == nil
                && row.enrollmentState == .notEnrolled
                && !row.trackingEnabled
                && row.trackingSource == .none
                && row.logs.isEmpty
                && row.sourceIds.isEmpty
                && row.personalReminders.isEmpty
                && row.quotaUseIds.isEmpty
                && row.occurrenceStates.values.allSatisfy { $0.status == .notEnrolled }
                && ReceiptFact.filter(Column("participation_id") == row.id).fetchCount(db) == 0
                && EntitlementRecord.filter(Column("linked_participation_id") == row.id).fetchCount(db) == 0
            if isEmptyGhost {
                try row.delete(db)
            } else {
                try row.update(db)
            }
            try WalletRepository.reconcileRewards(offerId: confirmed.offerId, periodKey: confirmed.periodKey, now: now, in: db)
        }
    }
}
