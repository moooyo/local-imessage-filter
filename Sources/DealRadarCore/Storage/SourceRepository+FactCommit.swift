import Foundation
import GRDB

extension SourceRepository {
    /// A model match is a proposal against a particular row, not permission to mutate its future contents.
    public struct FactPlan: Sendable {
        let fact: FactReadItem
        let target: OfferRecord?
        let unresolved: [OfferRecord]

        public init(fact: FactReadItem, target: OfferRecord) {
            self.fact = fact
            self.target = target
            self.unresolved = []
        }

        public init(fact: FactReadItem, unresolved: [OfferRecord] = []) {
            self.fact = fact
            self.target = nil
            self.unresolved = unresolved
        }
    }

    /// All effects of the fact lane and its completion marker share one transaction.
    /// Inference and candidate selection must finish before entering this method.
    public func commitFacts(
        _ plans: [FactPlan], source: SourceRecord, now: String = ISO8601Timestamp.string()
    ) throws -> (applied: Int, queued: Int) {
        try db.write { db in
            guard var current = try SourceRecord.fetchOne(db, key: source.id) else {
                throw SourceRepositoryError.sourceNotFound(source.id)
            }
            guard current.revision == source.revision, current.blocksJSON == source.blocksJSON,
                  current.rawText == source.rawText, current.kind == source.kind else { throw WriteConflict.stale("source") }
            if current.factStatus == .done { return (0, 0) }
            guard current.factStatus == .pending else { throw WriteConflict.stale("facts") }
            // Validate all matches before modifying any of them. Favorites and delivery ACKs are independent.
            for plan in plans {
                for base in plan.unresolved + [plan.target].compactMap({ $0 }) {
                    guard let saved = try OfferRecord.fetchOne(db, key: base.id), saved.canStillAbsorb(matched: base),
                          saved.planningJSON == base.planningJSON else { throw WriteConflict.stale("match") }
                }
            }
            var applied = 0, queued = 0
            for plan in plans where plan.fact.category.isPoolReceipt {
                switch try ReceiptConfirmationService.ingestEntitlementReceipt(plan.fact, sourceId: current.id, now: now, undoScope: undoScope, in: db) {
                case .applied: applied += 1
                case .queuedPending: queued += 1
                case .alreadyHandled, .rejected: break
                }
            }
            // Enrollment first: a receipt-only campaign can own progress and rewards in the same batch.
            let candidates = plans.filter { !$0.fact.category.isPoolReceipt }
            let ordered = try Self.observations(candidates, source: current, in: db)
            var batchOwners: [String: Set<String>] = [:]
            var grants: [EntitlementRecord] = []
            var grantFacts: [String] = []
            for observation in ordered {
                let plan = observation.plan, previous = observation.previous
                let evidence = observation.evidence
                let campaign = evidence.campaign
                let ownerKey = IssuerRegistry.canonicalKey(for: plan.fact.issuer) + ":" + campaign.lowercased()
                if let previous {
                    switch previous.decision {
                    case .dismissed, .retired: continue
                    case .applied:
                        guard previous.offerID == nil || plan.target == nil || plan.target?.id == previous.offerID else { continue }
                        if try previous.needsCorrection(evidence, now: now, in: db) {
                            queued += 1
                            continue
                        }
                        if previous.category == .enrollment, let owner = previous.offerID {
                            batchOwners[ownerKey, default: []].insert(owner)
                        }
                        try previous.enrich(evidence, target: plan.target, now: now, in: db)
                        continue
                    case .pending:
                        // A weaker read must not resurrect an inferred enrollment under dispute.
                        if previous.category == .enrollment, previous.offerID != nil,
                           previous.review.fact.cardLast4 != nil, evidence.item.cardLast4 == nil { continue }
                    }
                }
                let key = evidence.key
                var record = ReceiptFact(source: current, review: .init(id: key, fact: plan.fact, createdAt: current.receivedAt))
                record.version = (previous?.version ?? 0) + 1
                record.entitlementIDs = previous?.entitlementIDs ?? []
                record.evidenceOffset = evidence.offset ?? previous?.evidenceOffset
                var target = try plan.target.flatMap { try OfferRecord.fetchOne(db, key: $0.id) }
                var ids = plan.unresolved.map(\.id)
                if target == nil, ids.isEmpty, !campaign.isEmpty, let owners = batchOwners[ownerKey] {
                    if owners.count == 1, let owner = owners.first { target = try OfferRecord.fetchOne(db, key: owner) }
                    else { ids = owners.sorted() }
                }
                // A named, period-specific award can arrive before its enrollment. Give it the
                // same personal owner, without creating or enabling a participation.
                let seed = target == nil && ids.isEmpty && !campaign.isEmpty
                    && ([.enrollment, .progress, .achievement].contains(plan.fact.category) || evidence.period != nil)
                    && !plan.fact.issuer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                let stubID = seed ? DeterministicUUID.make(name: "receipt-offer:" + ownerKey) : nil
                let match: EvidenceGuard.OfferMatch = (target?.id ?? stubID).map { .selected($0) } ?? .unresolved(ids)
                let decision = EvidenceGuard.validate(evidence, match: match)
                if case .rejected = decision { continue }
                if let stubID {
                    switch decision {
                    case .confirmEnrollment, .recordProgress, .grantEntitlements:
                        target = try Self.receiptOffer(id: stubID, evidence: evidence, now: now, in: db)
                        guard target?.deletedAt == nil else { continue }
                    default: continue
                    }
                }
                if case .queueAmbiguousPendingFact(let pending) = decision {
                    record.review = pending
                } else if case .appendCommunityEvidence(let note) = decision {
                    guard var offer = target, !offer.splitFromSourceIds.contains(current.id) else { continue }
                    offer.evidence = SyncMergeRules.mergeEvidence(offer.evidence, [note])
                    offer.sourceIds = Set(offer.sourceIds + [current.id]).sorted()
                    offer.syncDirty = true
                    offer.localRevision += 1
                    try offer.update(db)
                    record.offerID = offer.id
                    record.decision = .applied
                } else if let offer = target {
                    guard !offer.splitFromSourceIds.contains(current.id) else { throw WriteConflict.stale("match") }
                    let scope = try CampaignScope(evidence, offer: offer, in: db)
                    record.offerID = offer.id
                    if let period = scope.period, !scope.needsReview {
                        record.periodKey = period
                        record.holdingID = scope.holdingID
                        record.slot = scope.slot
                        record.participationID = scope.participation?.id
                        switch decision {
                        case .confirmEnrollment:
                            let row = try WalletRepository.applyEnrollment(offerId: offer.id, periodKey: period,
                                subjectHoldingId: scope.holdingID, sourceId: current.id, slot: scope.slot, now: now, in: db)
                            record.participationID = row.id
                            batchOwners[ownerKey, default: []].insert(offer.id)
                        case .recordProgress(let snapshot):
                            let row = try WalletRepository.applyOfficialProgress(offerId: offer.id, periodKey: period,
                                subjectHoldingId: scope.holdingID, snapshot: snapshot, now: now, in: db)
                            record.participationID = row.id
                            record.logID = snapshot.id
                        case .grantEntitlements(var rewards):
                            record.bind(&rewards)
                            grants += rewards
                            grantFacts += Array(repeating: key, count: rewards.count)
                        default: continue
                        }
                        record.decision = .applied
                        if record.logID != nil || record.category == .enrollment {
                            try WalletRepository.reconcileRewards(offerId: offer.id, periodKey: period, now: now, in: db)
                        }
                    } else {
                        record.review = .init(id: key, fact: plan.fact, candidateOfferIds: [offer.id],
                            candidatePeriodKeys: scope.period.map { [$0] } ?? scope.periods, candidateHoldingIds: scope.holdingIDs,
                            candidateSlots: scope.slots, createdAt: current.receivedAt)
                    }
                } else if case .grantEntitlements(let rewards) = decision {
                    record.periodKey = evidence.period
                    grants += rewards
                    grantFacts += Array(repeating: key, count: rewards.count)
                    record.decision = .applied
                } else { continue }
                if record.decision == .pending {
                    // An independent coded asset is real even when its earning period is unresolved.
                    // Keep the association pending; confirmation will bind this exact origin, never reissue it.
                    if plan.fact.category == .awardDelivered, evidence.code != nil, previous?.entitlementIDs.isEmpty != false,
                       case .grantEntitlements(var independent) = EvidenceGuard.validate(evidence, match: .unresolved([])) {
                        for i in independent.indices { independent[i].periodKey = nil }
                        grants += independent
                        grantFacts += Array(repeating: key, count: independent.count)
                    }
                    queued += 1
                } else { applied += 1 }
                try record.save(db)
            }
            if !grants.isEmpty {
                let saved = try WalletRepository.grantEntitlements(grants, in: db, now: now)
                guard saved.count == grantFacts.count else { throw WriteConflict.stale("grant_batch") }
                for (key, group) in Dictionary(grouping: zip(grantFacts, saved), by: { $0.0 }) {
                    guard var record = try ReceiptFact.fetchOne(db, key: key) else { throw WriteConflict.stale("receipt") }
                    record.entitlementIDs = group.map { $0.1.id }
                    if record.decision == .applied, let saved = group.first?.1 {
                        record.participationID = saved.linkedParticipationId
                        if saved.linkedHoldingIds.count == 1 { record.holdingID = saved.linkedHoldingIds.first }
                    }
                    try record.update(db)
                }
            }
            current.factStatus = .done
            current.failureReason = nil
            current.updatedAt = now
            try current.update(db)
            return (applied, queued)
        }
    }

    private static func receiptOffer(id: String, evidence: EvidenceGuard.ResolvedFact, now: String, in db: Database) throws -> OfferRecord {
        if let row = try OfferRecord.fetchOne(db, key: id) { return row }
        let source = evidence.source, fact = evidence.item
        let row = OfferRecord(id: id, issuer: fact.issuer,
            entityKeys: IssuerRegistry.extractEntityKeys(issuer: fact.issuer, title: evidence.campaign),
            title: evidence.campaign, benefit: "", category: .taskCampaign,
            evidence: [.init(sourceId: source.id, blockId: evidence.anchor, kind: .personal,
                             note: fact.summary, observedAt: source.receivedAt)],
            sourceIds: [source.id], publishedAt: source.receivedAt, createdAt: now, aiUpdatedAt: now)
        try row.insert(db)
        return row
    }
}

/// An offer match never proves a particular period, card or signup window.
struct CampaignScope {
    var period: String?
    var holdingID: String?
    var slot: String?
    var participation: ParticipationRecord?
    var periods: [String] = []
    var holdingIDs: [String] = []
    var slots: [String] = []
    var needsReview = false

    init(_ evidence: EvidenceGuard.ResolvedFact, offer: OfferRecord, in db: Database) throws {
        let fact = evidence.item, source = evidence.source
        let rows = try ParticipationRecord.filter(Column("offer_id") == offer.id).fetchAll(db)
        var periodSet = Set(rows.map(\.periodKey))
        if evidence.period == nil, [.awardPromised, .awardDelivered].contains(fact.category) {
            let unsettled = try EntitlementRecord.filter(Column("linked_offer_id") == offer.id && Column("deleted_at") == nil
                && [EntitlementState.claimable.rawValue, EntitlementState.promised.rawValue].contains(Column("state"))).fetchAll(db)
            periodSet.formUnion(unsettled.compactMap(\.periodKey))
        }
        periods = periodSet.sorted()
        if let explicit = evidence.period {
            guard CalendarPlanner.isValidReceiptPeriod(explicit, for: offer) else { needsReview = true; return }
            period = explicit
        } else if let day = ISO8601Timestamp.civilDate(from: source.receivedAt, timeZoneIdentifier: source.sourceTimezone) {
            // Never invent a new month from a delivery timestamp. Only an existing single
            // period containing that day, or a genuinely one-time offer, is safe to infer.
            if let key = periods.first, periods.count == 1,
               let bounds = CalendarPlanner.periodBounds(for: key), day >= bounds.start, day <= bounds.end {
                period = key
            } else if periods == ["one_time"] || (periods.isEmpty && offer.cadence == nil && offer.deadline == nil) {
                period = "one_time"
            }
        }
        guard let period else { needsReview = true; return }
        let inPeriod = rows.filter { $0.periodKey == period }
        holdingIDs = Set(inPeriod.compactMap(\.subjectHoldingId)).sorted()
        if let raw = fact.cardLast4, !raw.isEmpty {
            let digits = raw.filter(\.isNumber)
            let cards = try HoldingRecord.filter(Column("active") == true).fetchAll(db).filter {
                $0.kind == .card && $0.last4?.filter(\.isNumber) == digits &&
                ($0.canonicalInstitution == IssuerRegistry.canonicalName(for: fact.issuer) || holdingIDs.contains($0.id))
            }
            holdingIDs = cards.map(\.id).sorted()
            guard digits.count == 4, cards.count == 1 else { needsReview = true; return }
            holdingID = cards[0].id
        } else if inPeriod.count > 1 {
            needsReview = true
        } else {
            holdingID = inPeriod.first?.subjectHoldingId
        }
        participation = inPeriod.first { $0.subjectHoldingId == holdingID }
        guard fact.category == .enrollment else { return }
        if let row = participation, row.enrollmentState != .enrolled, row.userFieldTimestamps["enrollment_state"] != nil {
            needsReview = true
        }
        slots = CalendarPlanner.enrollmentSlots(for: offer, period: period)
        if slots.count == 1, let existing = participation?.occurrenceStates["enrollment:" + slots[0]] {
            if existing.status != .enrolled { needsReview = true }
            return
        }
        guard slots.count > 1 else { return }
        let block = evidence.actionText.split(whereSeparator: { "。；;！!?？\n".contains($0) })
            .filter { $0.contains("报名") || $0.contains("登记") || $0.lowercased().contains("signup") }
            .joined(separator: " ")
        let matching = slots.filter { key in
            guard let day = CivilDate(isoString: String(key.prefix(10))) else { return false }
            let pattern = "(?<![0-9])(?:\(day.isoString)|0?\(day.month)(?:月0?\(day.day)日|/0?\(day.day)))(?![0-9])"
            return block.range(of: pattern, options: .regularExpression) != nil
        }
        guard matching.count == 1 else { needsReview = true; return }
        slot = matching[0]
        if let status = participation?.occurrenceStates["enrollment:" + matching[0]]?.status,
           status != .enrolled { needsReview = true }
    }

}

extension CalendarPlanner {
    public static func isValidReceiptPeriod(_ key: String, for offer: OfferRecord) -> Bool {
        if key == "one_time" { return offer.cadence == nil || offer.cadence == "one_time" }
        guard key == key.trimmingCharacters(in: .whitespacesAndNewlines), !key.contains("--"),
              !key.hasSuffix("-"), !key.hasPrefix("-"), let bounds = CalendarPlanner.periodBounds(for: key) else { return false }
        if let deadline = offer.deadline, let end = CivilDate(isoString: String(deadline.prefix(10))) {
            return bounds.start <= end
        }
        return true
    }

    public static func enrollmentSlots(for offer: OfferRecord, period: String) -> [String] {
        resolvedEnrollmentSlots(for: offer, periodKey: period).map(\.slotKey)
    }
}
