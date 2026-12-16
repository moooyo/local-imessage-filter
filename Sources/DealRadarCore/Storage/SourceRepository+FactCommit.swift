import Foundation
import GRDB

extension SourceRepository {
    /// A model match is a proposal against a particular row, not permission to mutate its future contents.
    public struct FactPlan: Sendable {
        let fact: FactReadItem
        let target: OfferRecord?
        let unresolved: [OfferRecord]

        public init(fact: FactReadItem, target: OfferRecord? = nil, unresolved: [OfferRecord] = []) {
            self.fact = fact
            self.target = target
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
                switch try ReceiptConfirmationService.ingestEntitlementReceipt(plan.fact, sourceId: current.id, now: now, in: db) {
                case .applied: applied += 1
                case .queuedPending: queued += 1
                case .alreadyHandled, .rejected: break
                }
            }
            // The pool service can change the shared pending list inside this transaction.
            if plans.contains(where: { $0.fact.category.isPoolReceipt }) {
                guard let updated = try SourceRecord.fetchOne(db, key: source.id) else { throw WriteConflict.inactive }
                current = updated
            }
            var seen = current.appliedFactIds
            var pending = current.pendingFacts
            var grants: [EntitlementRecord] = []
            for plan in plans where !plan.fact.category.isPoolReceipt {
                let fact = plan.fact
                let key = EvidenceGuard.stableFactKey(sourceId: current.id, anchor: fact.src, item: fact)
                guard !seen.contains(key), !current.dismissedFactIds.contains(key) else { continue }
                let result = try Self.applyCampaignFact(plan, source: current, key: key, now: now, in: db)
                switch result {
                case .ignored: continue
                case .pending(let review):
                    pending.removeAll { $0.id == key }
                    pending.append(review)
                    queued += 1
                case .applied(let rewards):
                    grants.append(contentsOf: rewards)
                    pending.removeAll { $0.id == key }
                    seen.insert(key)
                    applied += 1
                }
            }
            // Preserve issuance batches across separate items (for example two independently coded
            // 25-unit vouchers fulfilling a single 50-unit right).
            if !grants.isEmpty { _ = try WalletRepository.grantEntitlements(grants, in: db, now: now) }
            current.appliedFactIds = seen
            current.pendingFacts = pending
            current.factStatus = .done
            current.failureReason = nil
            current.updatedAt = now
            try current.update(db)
            return (applied, queued)
        }
    }

    private enum CampaignEffect {
        case applied([EntitlementRecord]), ignored, pending(PendingFactItem)
    }

    private static func applyCampaignFact(
        _ plan: FactPlan, source: SourceRecord, key: String, now: String, in db: Database
    ) throws -> CampaignEffect {
        let fact = plan.fact
        let campaign = fact.campaignName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        var target = try plan.target.flatMap { try OfferRecord.fetchOne(db, key: $0.id) }
        let ids = plan.unresolved.map(\.id).sorted()
        let stubID = DeterministicUUID.make(name: "receipt-offer:" + IssuerRegistry.canonicalKey(for: fact.issuer) + ":" + campaign.lowercased())
        let canSeed = target == nil && ids.isEmpty && fact.category == .enrollment && !campaign.isEmpty
            && !fact.issuer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let matched = target.map { [$0.id] } ?? (canSeed ? [stubID] : ids)
        let decision = EvidenceGuard.validateFact(fact, source: source, matchedOfferIds: matched, targetOffer: target)
        switch decision {
        case .rejected, .appendEntitlementLog, .appendTargetedEntitlementLog: return .ignored
        case .appendCommunityEvidence(let evidence):
            guard var row = target, !row.splitFromSourceIds.contains(source.id) else { return .ignored }
            row.evidence = SyncMergeRules.mergeEvidence(row.evidence, [evidence])
            row.sourceIds = Array(Set(row.sourceIds + [source.id])).sorted()
            row.syncDirty = true
            row.localRevision += 1
            try row.update(db)
            return .applied([])
        case .queueAmbiguousPendingFact(let review): return .pending(review)
        default: break
        }
        if !ids.isEmpty, target == nil, !campaign.isEmpty {
            return .pending(.init(id: key, fact: fact, candidateOfferIds: ids, createdAt: source.receivedAt))
        }
        var stub: OfferRecord?
        if canSeed {
            if let existing = try OfferRecord.fetchOne(db, key: stubID) {
                guard existing.deletedAt == nil else { return .ignored }
                target = existing
            } else {
                let row = OfferRecord(id: stubID, issuer: fact.issuer,
                    entityKeys: IssuerRegistry.extractEntityKeys(issuer: fact.issuer, title: campaign),
                    title: campaign, benefit: "", category: .taskCampaign,
                    evidence: [.init(sourceId: source.id, blockId: fact.src, kind: .personal,
                                     note: fact.summary, observedAt: source.receivedAt)],
                    sourceIds: [source.id], publishedAt: source.receivedAt, createdAt: now, aiUpdatedAt: now)
                target = row
                stub = row
            }
        }
        guard let target else {
            // Independent grants may exist without any promotion or enrollment.
            guard case .grantEntitlements(let grants) = decision else { return .ignored }
            return .applied(grants)
        }
        guard !target.splitFromSourceIds.contains(source.id) else { throw WriteConflict.stale("match") }
        let scope = try CampaignScope(fact: fact, source: source, offer: target, in: db)
        if let stub { try stub.insert(db) }
        guard let period = scope.period, !scope.needsReview else {
            return .pending(.init(id: key, fact: fact, candidateOfferIds: [target.id],
                                  candidatePeriodKeys: scope.period.map { [$0] } ?? scope.periods, candidateHoldingIds: scope.holdingIDs,
                                  candidateSlots: scope.slots, createdAt: source.receivedAt))
        }
        switch decision {
        case .confirmEnrollment:
            try WalletRepository.applyEnrollment(offerId: target.id, periodKey: period, subjectHoldingId: scope.holdingID,
                                                  sourceId: source.id, slot: scope.slot, now: now, in: db)
        case .recordProgress(_, _, let snapshot):
            try WalletRepository.upsertParticipation(offerId: target.id, periodKey: period, subjectHoldingId: scope.holdingID,
                                                     now: now, in: db) { row in
                row.logs = SyncMergeRules.mergeProgressLogs(row.logs, [snapshot])
                row.sourceIds = Array(Set(row.sourceIds + [source.id])).sorted()
            }
        case .grantEntitlements(var grants):
            for i in grants.indices {
                grants[i].periodKey = period
                grants[i].linkedParticipationId = scope.participation?.id
                if let card = scope.holdingID { grants[i].linkedHoldingIds = [card] }
            }
            return .applied(grants)
        default: return .ignored
        }
        return .applied([])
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

    init(fact: FactReadItem, source: SourceRecord, offer: OfferRecord, in db: Database) throws {
        let rows = try ParticipationRecord.filter(Column("offer_id") == offer.id).fetchAll(db)
        periods = Set(rows.map(\.periodKey)).sorted()
        let explicit = fact.period?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !explicit.isEmpty {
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
            if holdingIDs.isEmpty { holdingIDs = cards.map(\.id).sorted() }
            guard digits.count == 4, cards.count == 1, holdingIDs.contains(cards[0].id) else { needsReview = true; return }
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
        slots = Self.enrollmentSlots(for: offer, period: period)
        if slots.count == 1, let existing = participation?.occurrenceStates["enrollment:" + slots[0]] {
            if existing.status != .enrolled { needsReview = true }
            return
        }
        guard slots.count > 1 else { return }
        let block = source.evidenceBlocks.first { $0.id == fact.src }?.text ?? ""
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

    static func enrollmentSlots(for offer: OfferRecord, period: String) -> [String] {
        CalendarPlanner.resolvedEnrollmentSlots(for: offer, periodKey: period).map(\.slotKey)
    }
}
