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
            guard let current = try SourceRecord.fetchOne(db, key: source.id) else {
                throw SourceRepositoryError.sourceNotFound(source.id)
            }
            guard current.revision == source.revision, current.blocksJSON == source.blocksJSON,
                  current.rawText == source.rawText, current.kind == source.kind else { throw WriteConflict.stale("source") }
            if current.factStatus == .done { return (0, 0) }
            guard current.factStatus == .pending else { throw WriteConflict.stale("facts") }
            // Validate all matches before modifying any of them. Independent personal toggles (e.g. favorites) are allowed.
            var matched: [String: OfferRecord] = [:]
            for plan in plans {
                for base in plan.unresolved + [plan.target].compactMap({ $0 }) {
                    if matched[base.id] == nil { matched[base.id] = try OfferRecord.fetchOne(db, key: base.id) }
                    guard let saved = matched[base.id], saved.canStillAbsorb(matched: base),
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
            let (ordered, pairings) = try Self.observations(candidates, source: current, in: db)
            var batchOwners: [String: Set<String>] = [:]
            var grants: [EntitlementRecord] = []
            var grantFacts: [String] = []
            var mergedReconcileScopes = Set<WalletRepository.RewardReconcileScope>()
            for observation in ordered {
                let plan = observation.plan, previous = observation.previous
                var evidence = observation.evidence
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
                        if try previous.enrich(evidence, target: plan.target, now: now, in: db) { queued += 1 }
                        continue
                    case .pending:
                        let combined = previous.review.fact.fillingMissing(from: evidence.item)
                        let weakerScope = (CampaignScope.normalizedCardLast4(previous.review.fact.cardLast4) != nil
                            && CampaignScope.normalizedCardLast4(evidence.item.cardLast4) == nil)
                            || (previous.review.fact.period != nil && evidence.period == nil)
                        if previous.review.correction != nil || weakerScope {
                            if combined != previous.review.fact {
                                var updated = previous
                                updated.review.fact = combined
                                try updated.transition(to: .pending, in: db)
                            }
                            continue
                        }
                        evidence = EvidenceGuard.ResolvedFact(combined, source: current)
                        evidence.key = previous.id
                    }
                }
                let key = evidence.key
                var record = ReceiptFact(source: current, review: .init(id: key, fact: evidence.item, createdAt: current.receivedAt))
                record.version = (previous?.version ?? 0) + 1
                record.entitlementIDs = previous?.entitlementIDs ?? []
                record.evidenceOffset = evidence.offset ?? previous?.evidenceOffset
                var target = try plan.target.flatMap { try OfferRecord.fetchOne(db, key: $0.id) }
                var ids = plan.unresolved.map(\.id)
                if observation.conflictingValue, let selected = target {
                    ids = [selected.id]
                    target = nil
                }
                if target == nil && ids.isEmpty, let previous { ids = previous.review.candidateOfferIds }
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
                var decision = EvidenceGuard.validate(evidence, match: match)
                if case .rejected = decision { continue }
                if let stubID {
                    switch decision {
                    case .confirmEnrollment, .recordProgress, .grantEntitlements:
                        target = try Self.receiptOffer(id: stubID, evidence: evidence, now: now, in: db)
                        if target?.deletedAt != nil {
                            // A trashed campaign cannot own new activity, but an actual delivery still exists.
                            guard evidence.item.category == .awardDelivered else { continue }
                            target = nil
                            decision = EvidenceGuard.validate(evidence, match: .unresolved([]))
                        }
                    default: continue
                    }
                }
                if case .queueAmbiguousPendingFact(let pending) = decision {
                    record.review = pending
                } else if case .appendCommunityEvidence(let note) = decision {
                    guard var offer = target, !offer.splitFromSourceIds.contains(current.id) else { continue }
                    offer.evidence = LocalMerge.mergeEvidence(offer.evidence, [note])
                    offer.sourceIds = Set(offer.sourceIds + [current.id]).sorted()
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
                                subjectHoldingId: scope.holdingID, sourceId: current.id, slot: scope.slot,
                                receivedAt: current.receivedAt, now: now, in: db)
                            record.participationID = row.id
                            batchOwners[ownerKey, default: []].insert(offer.id)
                            record.decision = .applied
                        case .recordProgress(let snapshot):
                            let row = try WalletRepository.applyOfficialProgress(offerId: offer.id, periodKey: period,
                                subjectHoldingId: scope.holdingID, snapshot: snapshot, now: now, in: db)
                            record.participationID = row.id
                            record.logID = snapshot.id
                            record.decision = .applied
                        case .grantEntitlements(var rewards):
                            record.bind(&rewards)
                            record.decision = .applied
                            if try !Self.mergeIntoExistingReceiptEntitlements(
                                rewards, record: &record, reconcileScopes: &mergedReconcileScopes, now: now, in: db
                            ) {
                                grants += rewards
                                grantFacts += Array(repeating: key, count: rewards.count)
                            }
                        default: continue
                        }
                        if record.logID != nil || record.category == .enrollment {
                            try WalletRepository.reconcileRewards(offerId: offer.id, periodKey: period, now: now, in: db)
                        }
                    } else {
                        record.review = .init(id: key, fact: evidence.item, candidateOfferIds: [offer.id],
                            candidatePeriodKeys: scope.period.map { [$0] } ?? scope.periods, candidateHoldingIds: scope.holdingIDs,
                            candidateSlots: scope.slots, createdAt: current.receivedAt)
                    }
                } else if case .grantEntitlements(let rewards) = decision {
                    record.periodKey = evidence.period
                    record.decision = .applied
                    if try !Self.mergeIntoExistingReceiptEntitlements(
                        rewards, record: &record, reconcileScopes: &mergedReconcileScopes, now: now, in: db
                    ) {
                        grants += rewards
                        grantFacts += Array(repeating: key, count: rewards.count)
                    }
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
                let outcomes = try WalletRepository.grantEntitlementsResolvingAmbiguity(grants, in: db, now: now)
                guard outcomes.count == grantFacts.count else { throw WriteConflict.stale("grant_batch") }
                for (key, group) in Dictionary(grouping: zip(grantFacts, outcomes), by: { $0.0 }) {
                    guard var record = try ReceiptFact.fetchOne(db, key: key) else { throw WriteConflict.stale("receipt") }
                    var savedRows: [EntitlementRecord] = []
                    var hitRetired = false
                    for (_, outcome) in group {
                        switch outcome {
                        case .applied(let row): savedRows.append(row)
                        case .retired: hitRetired = true
                        case .ambiguous(let candidates):
                            if record.decision == .applied { applied -= 1; queued += 1 }
                            record.decision = .pending
                            record.review.correction = .credential
                            record.review.candidateEntitlementIds = candidates.map(\.id)
                        }
                    }
                    record.entitlementIDs = savedRows.map(\.id)
                    if hitRetired && savedRows.isEmpty && record.review.correction != .credential {
                        if record.decision == .applied { applied -= 1 }
                        else if record.decision == .pending { queued -= 1 }
                        record.decision = .retired
                        record.offerID = nil
                        record.participationID = nil
                        record.holdingID = nil
                        record.periodKey = nil
                    } else if record.decision == .applied, let saved = savedRows.first {
                        record.participationID = saved.linkedParticipationId
                        if saved.linkedHoldingIds.count == 1 { record.holdingID = saved.linkedHoldingIds.first }
                    }
                    try record.update(db)
                }
            }
            for scope in mergedReconcileScopes.sorted(by: { ($0.offerId, $0.periodKey) < ($1.offerId, $1.periodKey) }) {
                try WalletRepository.reconcileRewards(offerId: scope.offerId, periodKey: scope.periodKey, now: now, in: db)
            }
            // A batch of N new codes changes one owner once, not N copies of an N-member list.
            for evidence in pairings.values {
                try WalletRepository.supplementVoucherGroup(evidence, in: db, now: now)
            }
            try db.execute(
                sql: """
                    UPDATE sources
                    SET fact_status = ?, failure_reason = NULL, updated_at = ?
                    WHERE id = ?
                """,
                arguments: [LaneStatus.done.rawValue, now, current.id]
            )
            return (applied, queued)
        }
    }

    private static func mergeIntoExistingReceiptEntitlements(
        _ rewards: [EntitlementRecord],
        record: inout ReceiptFact,
        reconcileScopes: inout Set<WalletRepository.RewardReconcileScope>,
        now: String,
        in db: Database
    ) throws -> Bool {
        guard !record.entitlementIDs.isEmpty, record.entitlementIDs.count == rewards.count else {
            return false
        }
        var refreshedIDs: [String] = []
        var firstActive: EntitlementRecord?
        for (id, reward) in zip(record.entitlementIDs, rewards) {
            guard var asset = try EntitlementRecord.fetchOne(db, key: id) else {
                return false
            }
            if asset.deletedAt != nil {
                refreshedIDs.append(asset.id)
                continue
            }
            if reward.storedCode != nil {
                asset = try WalletRepository.resolved(asset, in: db)
            }
            let conflicts = try WalletRepository.lateCredentialMatch(applying: reward, to: asset, in: db).candidates
            if !conflicts.isEmpty {
                record.decision = .pending
                record.review.correction = .credential
                let alternatives = try asset.canFoldReceiptPlaceholder(for: record, in: db) ? conflicts.map(\.id) : []
                record.review.candidateEntitlementIds = [asset.id] + alternatives
                return true
            }
            try WalletRepository.mergeGrantedEntitlement(&asset, from: reward, in: db, now: now)
            refreshedIDs.append(asset.id)
            if firstActive == nil { firstActive = asset }
            if let offer = WalletRepository.nonEmpty(asset.linkedOfferId),
               let period = WalletRepository.nonEmpty(asset.periodKey) {
                reconcileScopes.insert(.init(offerId: offer, periodKey: period))
            }
        }
        record.entitlementIDs = refreshedIDs
        if let saved = firstActive {
            if let offer = WalletRepository.nonEmpty(saved.linkedOfferId) {
                record.offerID = offer
            }
            if let period = WalletRepository.nonEmpty(saved.periodKey) {
                record.periodKey = period
            }
            record.participationID = saved.linkedParticipationId
            if saved.linkedHoldingIds.count == 1 {
                record.holdingID = saved.linkedHoldingIds.first
            }
        }
        if let offer = WalletRepository.nonEmpty(record.offerID),
           let period = WalletRepository.nonEmpty(record.periodKey) {
            reconcileScopes.insert(.init(offerId: offer, periodKey: period))
        }
        return true
    }

    private static func receiptOffer(id: String, evidence: EvidenceGuard.ResolvedFact, now: String, in db: Database) throws -> OfferRecord {
        if let row = try OfferRecord.fetchOne(db, key: id) { return row }
        let source = evidence.source, fact = evidence.item
        let row = OfferRecord(id: id, issuer: fact.issuer,
            entityKeys: IssuerRegistry.extractEntityKeys(issuer: fact.issuer, title: evidence.campaign),
            title: evidence.campaign, benefit: "", category: .taskCampaign,
            evidence: [.init(sourceId: source.id, blockId: evidence.anchor, kind: .personal,
                             note: fact.summary, observedAt: source.receivedAt)],
            sourceIds: [source.id], publishedAt: source.receivedAt, createdAt: now)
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
        switch CalendarPlanner.receiptPeriodStatus(for: evidence.period, offer: offer, category: fact.category) {
        case .valid(let explicit):
            period = explicit
        case .invalid:
            needsReview = true
            return
        case .missing:
            // Never invent a new month from a delivery timestamp. Only an existing single valid
            // period containing that day, or a genuinely one-time offer, is safe to infer.
            let effectiveCycle = offer.planningRules?.enrollmentCycle
            let cadence = offer.cadence?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if let day = ISO8601Timestamp.civilDate(from: source.receivedAt, timeZoneIdentifier: source.sourceTimezone),
               let key = periods.first, periods.count == 1,
               CalendarPlanner.isValidReceiptPeriod(key, for: offer, category: fact.category),
               let bounds = CalendarPlanner.periodBounds(for: key), day >= bounds.start, day <= bounds.end {
                period = key
            } else if periods == ["one_time"],
                      CalendarPlanner.isValidReceiptPeriod("one_time", for: offer, category: fact.category) {
                period = "one_time"
            } else if periods.isEmpty,
                      (fact.category == .enrollment && effectiveCycle == .oneTime)
                        || (effectiveCycle == nil && cadence.isEmpty && offer.deadline == nil && offer.planningRules?.periodQuota == nil) {
                period = "one_time"
            }
        }
        guard let period else { needsReview = true; return }
        let inPeriod = rows.filter { $0.periodKey == period }
        holdingIDs = Set(inPeriod.compactMap(\.subjectHoldingId)).sorted()
        if let digits = Self.normalizedCardLast4(fact.cardLast4) {
            let cards = try HoldingRecord.filter(Column("active") == true).fetchAll(db).filter { card in
                card.kind == .card
                    && card.last4?.filter(\.isNumber) == digits
                    && (holdingIDs.contains(card.id)
                        || Self.cardMatchesIssuer(card, rawIssuer: fact.issuer, allowUnsetNetwork: false))
            }
            holdingIDs = cards.map(\.id).sorted()
            guard cards.count == 1 else { needsReview = true; return }
            holdingID = cards[0].id
        } else if inPeriod.count > 1 {
            needsReview = true
        } else {
            holdingID = inPeriod.first?.subjectHoldingId
        }
        participation = inPeriod.first { $0.subjectHoldingId == holdingID }
        guard fact.category == .enrollment else { return }
        if let row = participation, row.enrollmentState != .enrolled, row.enrollmentLocked {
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

    /// Normalizes a receipt's `cardLast4` to exactly 4 ASCII digits; non-4-digit noise becomes `nil`.
    static func normalizedCardLast4(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let digits = raw.filter(\.isNumber)
        return digits.count == 4 ? digits : nil
    }

    /// Matches an active holding against a receipt's issuer, supporting card networks (via `card.network`)
    /// and non-bank payment platforms (e.g. Alipay, WeChat Pay, CloudQuickPass) in addition to issuing banks.
    static func cardMatchesIssuer(
        _ card: HoldingRecord,
        rawIssuer: String,
        allowUnsetNetwork: Bool = false
    ) -> Bool {
        let canonicalIssuer = IssuerRegistry.canonicalName(for: rawIssuer)
        if card.canonicalInstitution == canonicalIssuer {
            return true
        }
        guard card.kind == .card else { return false }
        let knownIssuer = IssuerRegistry.matchKnownIssuer(rawIssuer: rawIssuer)
        let domain = knownIssuer?.domain ?? IssuerRegistry.inferDomain(for: rawIssuer)
        switch domain {
        case .cardNetwork:
            guard let key = knownIssuer?.key, let expectedNetwork = CardNetwork(rawValue: key) else {
                return false
            }
            if let holdingNetwork = card.network {
                return holdingNetwork == expectedNetwork
            }
            return allowUnsetNetwork
        case .payment:
            return true
        case .bank, .airline, .merchant, nil:
            return false
        }
    }

}

extension CalendarPlanner {
    public enum ReceiptPeriodStatus: Hashable, Sendable {
        case missing
        case invalid(String)
        case valid(String)
    }

    public struct ReceiptPeriodResolution: Hashable, Sendable {
        public let modelStatus: ReceiptPeriodStatus
        public let activeCycle: EnrollmentCycle?
        public let needsCycleVerification: Bool
        public let needsManualInput: Bool
        public let effectivePeriod: String?
        public let isValid: Bool
    }

    /// Returns the canonical granularity of a receipt period key, or `nil` when malformed.
    private static func periodGranularity(for key: String) -> EnrollmentCycle? {
        guard key == key.trimmingCharacters(in: .whitespacesAndNewlines),
              !key.isEmpty,
              !key.contains("--"),
              !key.hasSuffix("-"),
              !key.hasPrefix("-") else {
            return nil
        }
        if key == "one_time" { return .oneTime }
        guard periodBounds(for: key) != nil else { return nil }
        let parts = key.split(separator: "-")
        if parts.count == 3 { return .daily }
        if parts.count == 2 {
            if parts[1].hasPrefix("Q") { return .quarterly }
            if parts[1].hasPrefix("W") { return .weekly }
            if parts[1].allSatisfy({ $0.isASCII && $0.isNumber }) { return .monthly }
            return nil
        }
        if parts.count == 1, key.count == 4, key.allSatisfy({ $0.isASCII && $0.isNumber }) {
            return .yearly
        }
        return nil
    }

    static func receiptPeriodStatus(
        for rawPeriod: String?,
        offer: OfferRecord,
        category: FactCategory = .enrollment
    ) -> ReceiptPeriodStatus {
        let trimmed = rawPeriod?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !trimmed.isEmpty else { return .missing }
        return isValidReceiptPeriod(trimmed, for: offer, category: category) ? .valid(trimmed) : .invalid(trimmed)
    }

    /// A missing and an invalid model period convey equally little about the signup cycle.
    /// Keep the picker visible until the user commits, even while previewing a cycle.
    public static func resolveReceiptPeriod(
        modelPeriod: String?, manualInput: String? = nil, for offer: OfferRecord,
        selectedCycle: EnrollmentCycle? = nil, hasExistingParticipation: Bool = false,
        category: FactCategory = .enrollment
    ) -> ReceiptPeriodResolution {
        let rules = offer.planningRules
        let status = receiptPeriodStatus(for: modelPeriod, offer: offer, category: category)
        let confirmed: String? = if case .valid(let key) = status { key } else { nil }
        let cadence = offer.cadence?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let needsCycle = category == .enrollment && !hasExistingParticipation && confirmed == nil
            && rules?.enrollmentCycle == nil && (rules?.enrollmentMode == nil || rules?.enrollmentDeadline == nil)
            && (!cadence.isEmpty || rules?.periodQuota != nil)
        let cycle = selectedCycle ?? rules?.enrollmentCycle
        let automatic = confirmed ?? (category == .enrollment && cycle == .oneTime ? "one_time" : nil)
        let draft = manualInput?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let period = automatic ?? (draft.isEmpty ? nil : draft)
        var preview = offer
        if let selectedCycle {
            var updated = rules ?? OfferPlanningRules()
            updated.enrollmentCycle = selectedCycle
            preview.planningRules = updated
        }
        let valid = (!needsCycle || selectedCycle != nil) && period.map {
            isValidReceiptPeriod($0, for: preview, category: category)
        } == true
        return ReceiptPeriodResolution(modelStatus: status, activeCycle: cycle, needsCycleVerification: needsCycle,
            needsManualInput: automatic == nil, effectivePeriod: period, isValid: valid)
    }

    public static func isValidReceiptPeriod(
        _ key: String,
        for offer: OfferRecord,
        category: FactCategory = .enrollment
    ) -> Bool {
        guard let granularity = periodGranularity(for: key) else { return false }
        if granularity != .oneTime {
            guard let bounds = periodBounds(for: key) else { return false }
            if let deadline = offer.deadline,
               let end = CivilDate(isoString: String(deadline.prefix(10))),
               bounds.start > end {
                return false
            }
        }
        if let verifiedCycle = offer.planningRules?.enrollmentCycle {
            if category == .enrollment {
                return granularity == verifiedCycle
            }
            if verifiedCycle == .oneTime {
                return true
            }
            guard granularity != .oneTime else { return false }
            return granularity.granularityRank <= verifiedCycle.granularityRank
        }
        if granularity == .oneTime {
            let cadence = offer.cadence?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return cadence.isEmpty || cadence == "one_time"
        }
        return true
    }

    public static func enrollmentSlots(for offer: OfferRecord, period: String) -> [String] {
        resolvedEnrollmentSlots(for: offer, periodKey: period).map(\.slotKey)
    }
}
