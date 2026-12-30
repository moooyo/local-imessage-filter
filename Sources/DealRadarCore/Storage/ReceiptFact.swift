import Foundation
import GRDB

extension EntitlementRecord {
    func canFoldReceiptPlaceholder(for receipt: ReceiptFact, in db: Database) throws -> Bool {
        guard state == .available, sourceIds == [receipt.sourceID], ledger.isEmpty, attachments.isEmpty,
              lockedFields.isEmpty, unlinkedHoldingIds.isEmpty, rewardMetadata.voucherGroup == nil, (rewardMetadata.fulfillsIds ?? []).isEmpty else { return false }
        return try ReceiptFact.filter(sql: """
            source_id = ? AND id != ? AND EXISTS (SELECT 1 FROM json_each(entitlement_ids) WHERE value = ?)
            """, arguments: [receipt.sourceID, receipt.id, id]).fetchCount(db) == 0
    }
}

/// One source-local decision, not an event history. Business records remain the authority for balances and status.
public struct ReceiptFact: Codable, Sendable, Equatable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "receipt_facts"
    public enum Decision: String, Codable, Sendable { case pending, applied, dismissed, retired }

    public let id: String
    public let sourceID: String
    public internal(set) var sourceRevision: Int
    public let anchor: String
    public let category: FactCategory
    public internal(set) var evidenceOffset: Int?
    public internal(set) var decision: Decision
    public internal(set) var version: Int
    public internal(set) var review: PendingFactItem
    public internal(set) var offerID: String?
    public internal(set) var periodKey: String?
    public internal(set) var holdingID: String?
    public internal(set) var slot: String?
    public internal(set) var participationID: String?
    public internal(set) var logID: String?
    public internal(set) var entitlementIDs: [String]

    enum CodingKeys: String, CodingKey {
        case id, anchor, category, decision, version, slot
        case sourceID = "source_id", sourceRevision = "source_revision", evidenceOffset = "evidence_offset"
        case review = "review_json", offerID = "offer_id", periodKey = "period_key", holdingID = "holding_id"
        case participationID = "participation_id", logID = "log_id", entitlementIDs = "entitlement_ids"
    }

    init(source: SourceRecord, review: PendingFactItem) {
        id = review.id
        sourceID = source.id
        sourceRevision = source.revision
        anchor = review.fact.src.trimmingCharacters(in: .whitespacesAndNewlines)
        category = review.fact.category
        decision = .pending
        version = 1
        self.review = review
        entitlementIDs = []
    }

    mutating func transition(to state: Decision, in db: Database) throws {
        decision = state
        version += 1
        try update(db)
    }

    static func pendingSources(
        activeEntitlements: [EntitlementRecord]? = nil,
        activeHoldings: [HoldingRecord]? = nil,
        in db: Database
    ) throws -> [SourceRecord] {
        var pending = try Self.filter(sql: "decision = 'pending'").order(sql: "rowid").fetchAll(db)
        guard !pending.isEmpty else { return [] }
        var sources = try SourceRecord.fetchAll(db, sql: """
            SELECT * FROM sources WHERE id IN (SELECT source_id FROM receipt_facts WHERE decision = 'pending')
            ORDER BY julianday(received_at) DESC, id
            """)
        try ReceiptConfirmationService.refreshPendingPoolReviews(
            &pending,
            sources: sources,
            activeEntitlements: activeEntitlements,
            activeHoldings: activeHoldings,
            in: db
        )
        let bySource = Dictionary(grouping: pending, by: \.sourceID)
        for i in sources.indices { sources[i].pendingFacts = bySource[sources[i].id]?.map(\.review) ?? [] }
        return sources
    }

    /// A fingerprint is a fast path, not evidence of an additional action.
    static func previous(_ evidence: EvidenceGuard.ResolvedFact, in db: Database) throws -> ReceiptFact? {
        if let exact = try fetchOne(db, key: evidence.key) { return exact }
        let rows = try filter(Column("source_id") == evidence.source.id && Column("anchor") == evidence.anchor
                              && Column("category") == evidence.item.category.rawValue).fetchAll(db)
        let matches = rows.filter { $0.review.fact.matches(evidence, offset: $0.evidenceOffset) }
        guard matches.count <= 1 else { throw WriteConflict.stale("ambiguous_evidence") }
        return matches.first
    }

    func bind(_ grants: inout [EntitlementRecord]) {
        for i in grants.indices {
            grants[i].linkedOfferId = offerID
            grants[i].periodKey = periodKey
            grants[i].linkedParticipationId = participationID
            if let holdingID { grants[i].linkedHoldingIds = [holdingID] }
        }
    }

    static func replaceEntitlementID(_ old: String, with new: String, in db: Database) throws {
        let rows = try filter(sql: "EXISTS (SELECT 1 FROM json_each(entitlement_ids) WHERE value = ?)", arguments: [old])
            .fetchAll(db)
        for var row in rows {
            row.entitlementIDs = row.entitlementIDs.map { $0 == old ? new : $0 }
            row.version += 1
            try row.update(db)
        }
    }

    static func refreshParticipation(for row: EntitlementRecord, in db: Database) throws {
        guard let offer = row.linkedOfferId, let period = row.periodKey else { return }
        try db.execute(sql: """
            UPDATE receipt_facts SET participation_id = ?, holding_id = COALESCE(holding_id, ?), version = version + 1
            WHERE offer_id = ? AND period_key = ? AND participation_id IS NOT ?
              AND EXISTS (SELECT 1 FROM json_each(entitlement_ids) WHERE value = ?)
            """, arguments: [row.linkedParticipationId, row.linkedHoldingIds.count == 1 ? row.linkedHoldingIds.first : nil,
                             offer, period, row.linkedParticipationId, row.id])
    }

    /// Withdraw only the unsupported automatic effect. A log is not enrollment proof,
    /// and a delivered asset survives loss of its campaign association.
    func needsCorrection(_ evidence: EvidenceGuard.ResolvedFact, now: String, in db: Database) throws -> Bool {
        guard let offerID, evidence.item != review.fact,
              var offer = try OfferRecord.fetchOne(db, key: offerID), offer.deletedAt == nil else { return false }
        let combined = review.fact.fillingMissing(from: evidence.item)
        let resolved = EvidenceGuard.ResolvedFact(combined, source: evidence.source)
        if case .rejected = EvidenceGuard.validate(resolved, match: .selected(offerID)) { return false }
        let newCard = CampaignScope.normalizedCardLast4(review.fact.cardLast4) == nil
            && CampaignScope.normalizedCardLast4(combined.cardLast4) != nil
        let newPeriod = review.fact.period == nil && resolved.period != nil && resolved.period != periodKey
        guard newCard || newPeriod else { return false }
        let scope = try CampaignScope(resolved, offer: offer, in: db)
        let cardChanged = newCard && (scope.holdingID == nil || scope.holdingID != holdingID)
        guard cardChanged || newPeriod else { return false }
        var pending = self
        pending.review = .init(id: id, fact: combined, candidateOfferIds: [offerID],
            candidatePeriodKeys: scope.period.map { [$0] } ?? scope.periods, candidateHoldingIds: scope.holdingIDs,
            candidateSlots: scope.slots, createdAt: review.createdAt)
        pending.review.selections = review.selections
        pending.sourceRevision = evidence.source.revision
        let protected = (cardChanged && review.selections.contains(.holding)) || (newPeriod && review.selections.contains(.period))
        pending.review.correction = protected ? .explicitScope : .inferredScope
        if !protected {
            if let participationID, var row = try ParticipationRecord.fetchOne(db, key: participationID) {
                if category == .enrollment {
                    let proofs = try Self.filter(Column("participation_id") == participationID && Column("id") != id
                        && Column("category") == FactCategory.enrollment.rawValue && Column("decision") == "applied").fetchAll(db)
                    if !proofs.contains(where: { $0.slot == slot }), !row.enrollmentLocked {
                        if let slot {
                            let key = "enrollment:" + slot
                            if row.occurrenceStates[key]?.status == .enrolled {
                                row.occurrenceStates[key] = .init(status: .notEnrolled,
                                    updatedAt: FieldClock.next(now, after: row.occurrenceStates[key]?.updatedAt))
                            }
                        } else if row.enrollmentState == .enrolled {
                            row.setPeriodEnrollment(.notEnrolled, at: now)
                        }
                    }
                    if !proofs.contains(where: { $0.sourceID == sourceID }), !row.logs.contains(where: { $0.sourceId == sourceID }) {
                        row.setEnrollmentSource(sourceID, present: false, now: now)
                    }
                    if proofs.isEmpty,
                       !row.enrollmentLocked,
                       row.trackingEnabled,
                       row.trackingSource == .auto,
                       row.reminderLevel == .off,
                       row.personalReminders.allSatisfy({ $0.deletedAt != nil }),
                       row.quotaUseIds.isEmpty {
                        try WalletRepository.revertAutomaticTracking(
                            for: &row,
                            confirmed: row,
                            previous: nil,
                            offer: &offer,
                            previousOfferTrackedAt: nil,
                            now: now,
                            in: db
                        )
                    }
                } else if let logID, let index = row.logs.firstIndex(where: { $0.id == logID && $0.origin == .official }) {
                    guard row.logs[index].deletedAt == nil else { return false }
                    var logs = row.logs
                    logs[index].deletedAt = now
                    row.logs = logs
                    try WalletRepository.syncOfficialSpendProgress(row, now: now, in: db)
                    pending.logID = nil
                }
                if category == .enrollment || logID != nil {
                    try row.update(db)
                }
            }
            let assets = try EntitlementRecord.fetchAll(db, keys: entitlementIDs).filter { $0.deletedAt == nil }
            var scopes = try WalletRepository.detachRewardLinks(for: assets, in: db)
            if let periodKey, !assets.isEmpty {
                scopes.insert(.init(offerId: offerID, periodKey: periodKey))
            }
            for var asset in assets {
                if let holdingID, !asset.unlinkedHoldingIds.contains(holdingID) {
                    asset.linkedHoldingIds.removeAll { $0 == holdingID }
                    asset.unlinkedHoldingIds.append(holdingID)
                }
                asset.linkedParticipationId = nil
                if newPeriod || (cardChanged && holdingID == nil) {
                    asset.periodKey = nil
                }
                WalletRepository.clearRewardLinks(on: &asset)
                try asset.update(db)
            }
            for scope in scopes.sorted(by: { ($0.offerId, $0.periodKey) < ($1.offerId, $1.periodKey) }) {
                try WalletRepository.reconcileRewards(offerId: scope.offerId, periodKey: scope.periodKey, now: now, in: db)
            }
            pending.participationID = nil
            pending.holdingID = nil
            pending.periodKey = nil
            pending.slot = nil
        }
        try pending.transition(to: .pending, in: db)
        return true
    }

    /// Applying supplemental evidence must preserve the posting identity and all user changes.
    func enrich(_ evidence: EvidenceGuard.ResolvedFact, target: OfferRecord?, now: String, in db: Database) throws -> Bool {
        guard evidence.key == id, evidence.period == nil || periodKey == nil || evidence.period == periodKey,
              evidence.item != review.fact || (offerID == nil && target != nil) else { return false }
        var updated = self
        let enriched = review.fact.fillingMissing(from: evidence.item)
        var resolved = EvidenceGuard.ResolvedFact(enriched, source: evidence.source)
        resolved.key = id
        if offerID == nil, !entitlementIDs.isEmpty, !review.selections.contains(.offer),
           !resolved.campaign.isEmpty, let target, !target.splitFromSourceIds.contains(sourceID) {
            let scope = try CampaignScope(resolved, offer: target, in: db)
            if !scope.needsReview, let period = scope.period {
                updated.offerID = target.id
                updated.periodKey = period
                updated.participationID = scope.participation?.id
                updated.holdingID = scope.holdingID
            }
        }
        guard enriched != review.fact || evidence.offset != evidenceOffset || updated.offerID != offerID else { return false }
        let match = updated.offerID.map(EvidenceGuard.OfferMatch.selected) ?? .unresolved([])
        switch EvidenceGuard.validate(resolved, match: match) {
        case .grantEntitlements(var grants):
            guard grants.count == entitlementIDs.count else { return false }
            updated.bind(&grants)
            var appliedAny = false
            for (target, incoming) in zip(entitlementIDs, grants) {
                guard var row = try EntitlementRecord.fetchOne(db, key: target), row.deletedAt == nil else { continue }
                appliedAny = true
                if incoming.storedCode != nil { row = try WalletRepository.resolved(row, in: db) }
                let conflicts = try WalletRepository.lateCredentialMatch(applying: incoming, to: row, in: db).candidates
                if !conflicts.isEmpty {
                    updated.review.fact = enriched
                    updated.sourceRevision = evidence.source.revision
                    let alternatives = try row.canFoldReceiptPlaceholder(for: self, in: db) ? conflicts.map(\.id) : []
                    updated.review.candidateEntitlementIds = [row.id] + alternatives
                    updated.review.correction = .credential
                    try updated.transition(to: .pending, in: db)
                    return true
                }
                try WalletRepository.mergeGrantedEntitlement(&row, from: incoming, in: db, now: now)
            }
            guard appliedAny else { return false }
            if let offer = updated.offerID, let period = updated.periodKey {
                try WalletRepository.reconcileRewards(offerId: offer, periodKey: period, now: now, in: db)
            }
        case .recordProgress(let snapshot):
            if let participationID, var row = try ParticipationRecord.fetchOne(db, key: participationID),
               row.logs.contains(where: { $0.id == logID && $0.deletedAt == nil }) {
                let before = row.logs
                let merged = LocalMerge.mergeProgressLogs(before, [snapshot])
                if merged != before {
                    row.logs = merged
                    try row.update(db)
                    try WalletRepository.syncOfficialSpendProgress(row, now: now, in: db)
                }
            }
        case .confirmEnrollment: break
        default: return false
        }
        if evidenceOffset == nil { updated.evidenceOffset = evidence.offset }
        updated.sourceRevision = evidence.source.revision
        updated.review.fact = enriched
        if updated != self {
            updated.version += 1
            try updated.update(db)
        }
        return false
    }

    /// Narrow both actual ownership (`idx_facts_offer`) and unresolved candidates (`idx_facts_pending`)
    /// using separate indexed lookups instead of an `OR` that degrades SQLite to a full table scan.
    static func referencing(_ offerID: String, in db: Database) throws -> [ReceiptFact] {
        let owned = try filter(Column("offer_id") == offerID).fetchAll(db)
        let pending = try filter(sql: """
            decision = 'pending' AND EXISTS (
                SELECT 1 FROM json_each(review_json, '$.candidateOfferIds') WHERE value = ?
            )
            """, arguments: [offerID]).fetchAll(db)
        if pending.isEmpty { return owned }
        var seen = Set(owned.map(\.id))
        var merged = owned
        for row in pending where seen.insert(row.id).inserted {
            merged.append(row)
        }
        return merged
    }

    @discardableResult
    static func reassign(
        from old: String,
        to new: String,
        sourceIDs: Set<String>?,
        participationIDMap: [String: (id: String, subjectHoldingId: String?)] = [:],
        now: String,
        in db: Database
    ) throws -> Set<String> {
        let rows = try referencing(old, in: db)
        var periods = Set<String>()
        var newPartsByPeriod: [String: [ParticipationRecord]] = [:]
        for var row in rows where sourceIDs?.contains(row.sourceID) != false {
            let item = row.review
            guard row.offerID == old || item.candidateOfferIds.contains(old) else { continue }
            if row.offerID == old {
                row.offerID = new
                if let period = row.periodKey, let oldPID = row.participationID {
                    if let mapped = participationIDMap[oldPID] {
                        row.participationID = mapped.id
                    } else if let stillOld = try ParticipationRecord.fetchOne(db, key: oldPID) {
                        row.participationID = DeterministicUUID.participationID(
                            offerId: new,
                            periodKey: period,
                            subjectHoldingId: stillOld.subjectHoldingId
                        )
                    } else {
                        let candidates: [ParticipationRecord]
                        if let cached = newPartsByPeriod[period] {
                            candidates = cached
                        } else {
                            let fetched = try ParticipationRecord
                                .filter(Column("offer_id") == new && Column("period_key") == period)
                                .fetchAll(db)
                            newPartsByPeriod[period] = fetched
                            candidates = fetched
                        }
                        if let matched = candidates.first(where: {
                            DeterministicUUID.participationID(
                                offerId: old,
                                periodKey: period,
                                subjectHoldingId: $0.subjectHoldingId
                            ) == oldPID
                        }) {
                            row.participationID = matched.id
                        } else {
                            row.participationID = DeterministicUUID.participationID(
                                offerId: new,
                                periodKey: period,
                                subjectHoldingId: WalletRepository.nonEmpty(row.holdingID)
                            )
                        }
                    }
                }
            }
            row.review.candidateOfferIds = Set(item.candidateOfferIds.map { $0 == old ? new : $0 }).sorted()
            row.version += 1
            try row.update(db)
            if let period = row.periodKey { periods.insert(period) }
        }
        for period in periods.sorted() {
            for offer in [old, new] {
                try WalletRepository.reconcileRewards(offerId: offer, periodKey: period, now: now, in: db)
            }
        }
        return periods
    }

    static func retire(offerID: String, in db: Database) throws {
        try retire(offerIDs: [offerID], in: db)
    }

    /// Batch-retires a set of offer IDs using indexed `offer_id IN (...)` (`idx_facts_offer`)
    /// plus `decision = 'pending'` (`idx_facts_pending`) instead of a full-table `OR` scan.
    static func retire(offerIDs: Set<String>, in db: Database) throws {
        guard !offerIDs.isEmpty else { return }
        var rowsByID: [String: ReceiptFact] = [:]
        if offerIDs.count == 1, let single = offerIDs.first {
            for row in try referencing(single, in: db) {
                rowsByID[row.id] = row
            }
        } else {
            let idList = Array(offerIDs)
            let chunkSize = 400
            for start in stride(from: 0, to: idList.count, by: chunkSize) {
                let chunk = Array(idList[start..<min(start + chunkSize, idList.count)])
                let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ",")
                let owned = try ReceiptFact.fetchAll(
                    db,
                    sql: "SELECT * FROM receipt_facts WHERE offer_id IN (\(placeholders))",
                    arguments: StatementArguments(chunk)
                )
                for row in owned { rowsByID[row.id] = row }
            }
            let pending = try ReceiptFact
                .filter(Column("decision") == Decision.pending.rawValue)
                .fetchAll(db)
            for row in pending { rowsByID[row.id] = row }
        }
        for var row in rowsByID.values {
            let matchesOwner = row.offerID.map { offerIDs.contains($0) } ?? false
            let matchesCandidate = row.review.candidateOfferIds.contains { offerIDs.contains($0) }
            guard matchesOwner || matchesCandidate else { continue }
            row.review.candidateOfferIds.removeAll { offerIDs.contains($0) }
            if matchesOwner {
                row.offerID = nil
                row.participationID = nil
            }
            // Close an orphaned review without retiring a separately granted asset.
            if row.review.candidateOfferIds.isEmpty && row.review.candidateEntitlementIds.isEmpty {
                if row.entitlementIDs.isEmpty { row.decision = .retired }
                else if row.decision == .pending { row.decision = .applied }
            }
            try row.transition(to: row.decision, in: db)
        }
    }

    static func retire(entitlementID: String, in db: Database) throws {
        try retire(entitlementIDs: [entitlementID], in: db)
    }

    /// Batch-retires a set of entitlement IDs using indexed `source_id` lookup (`idx_facts_source`)
    /// plus `decision = 'pending'` (`idx_facts_pending`), falling back only if an entitlement lacks recorded `source_ids`.
    static func retire(entitlementIDs: Set<String>, in db: Database) throws {
        guard !entitlementIDs.isEmpty else { return }
        let idList = Array(entitlementIDs)
        let chunkSize = 400
        var candidateSourceIDs: Set<String> = []
        var missingEntitlementSources = false

        for start in stride(from: 0, to: idList.count, by: chunkSize) {
            let chunk = Array(idList[start..<min(start + chunkSize, idList.count)])
            let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ",")
            let entRows = try Row.fetchAll(
                db,
                sql: "SELECT id, source_ids_json FROM entitlements WHERE id IN (\(placeholders))",
                arguments: StatementArguments(chunk)
            )
            if entRows.count < chunk.count {
                missingEntitlementSources = true
            }
            for row in entRows {
                let rawJSON: String = row["source_ids_json"] ?? "[]"
                let sids = CoreJSON.decode([String].self, from: rawJSON, default: [])
                if sids.isEmpty {
                    missingEntitlementSources = true
                } else {
                    candidateSourceIDs.formUnion(sids)
                }
            }
        }

        var rowsByID: [String: ReceiptFact] = [:]
        if missingEntitlementSources {
            // Fallback when an entitlement row was already deleted or created without `source_ids`.
            for row in try ReceiptFact.fetchAll(db, sql: "SELECT * FROM receipt_facts WHERE entitlement_ids != '[]'") {
                rowsByID[row.id] = row
            }
        } else if !candidateSourceIDs.isEmpty {
            let sourceList = Array(candidateSourceIDs)
            for start in stride(from: 0, to: sourceList.count, by: chunkSize) {
                let chunk = Array(sourceList[start..<min(start + chunkSize, sourceList.count)])
                let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ",")
                let facts = try ReceiptFact.fetchAll(
                    db,
                    sql: "SELECT * FROM receipt_facts WHERE source_id IN (\(placeholders)) AND entitlement_ids != '[]'",
                    arguments: StatementArguments(chunk)
                )
                for row in facts { rowsByID[row.id] = row }
            }
        }
        for row in try ReceiptFact.filter(Column("decision") == Decision.pending.rawValue).fetchAll(db) {
            rowsByID[row.id] = row
        }

        for var row in rowsByID.values {
            let hitsApplied = row.entitlementIDs.contains { entitlementIDs.contains($0) }
            let hitsCandidate = row.review.candidateEntitlementIds.contains { entitlementIDs.contains($0) }
            guard hitsApplied || hitsCandidate else { continue }
            let hadAppliedEntitlements = !row.entitlementIDs.isEmpty
            row.entitlementIDs.removeAll { entitlementIDs.contains($0) }
            row.review.candidateEntitlementIds.removeAll { entitlementIDs.contains($0) }
            if row.entitlementIDs.isEmpty && (
                (hitsApplied && hadAppliedEntitlements)
                    || (row.review.candidateOfferIds.isEmpty && row.review.candidateEntitlementIds.isEmpty)
            ) {
                row.decision = .retired
            }
            try row.transition(to: row.decision, in: db)
        }
    }
}

extension SourceRepository {
    public enum FactLookup: Sendable {
        case source(String), offer(String), participation(String), entitlement(String), log(String)
    }

    public func receiptFacts(for lookup: FactLookup) throws -> [ReceiptFact] {
        try db.read { db in
            let query: QueryInterfaceRequest<ReceiptFact>
            switch lookup {
            case .source(let id): query = ReceiptFact.filter(Column("source_id") == id)
            case .offer(let id): query = ReceiptFact.filter(Column("offer_id") == id)
            case .participation(let id): query = ReceiptFact.filter(Column("participation_id") == id)
            case .log(let id): query = ReceiptFact.filter(Column("log_id") == id)
            case .entitlement(let id):
                query = ReceiptFact.filter(sql: """
                    source_id IN (SELECT value FROM entitlements, json_each(entitlements.source_ids_json)
                                  WHERE entitlements.id = ?)
                    AND EXISTS (SELECT 1 FROM json_each(entitlement_ids) WHERE value = ?)
                    """, arguments: [id, id])
            }
            var facts = try query.order(Column("id")).fetchAll(db)
            try ReceiptConfirmationService.refreshPendingPoolReviews(&facts, in: db)
            return facts
        }
    }
}
