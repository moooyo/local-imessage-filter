import Foundation
import GRDB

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

    static func pendingSources(in db: Database) throws -> [SourceRecord] {
        let pending = try Self.filter(sql: "decision = 'pending'").order(sql: "rowid").fetchAll(db)
        guard !pending.isEmpty else { return [] }
        let bySource = Dictionary(grouping: pending, by: \.sourceID)
        var sources = try SourceRecord.fetchAll(db, sql: """
            SELECT * FROM sources WHERE id IN (SELECT source_id FROM receipt_facts WHERE decision = 'pending')
            ORDER BY julianday(received_at) DESC, id
            """)
        for i in sources.indices { sources[i].pendingFacts = bySource[sources[i].id]?.map(\.review) ?? [] }
        return sources
    }

    /// The extraction fingerprint seeds a new identity. It is never the only way to recover an existing one.
    static func previous(_ evidence: EvidenceGuard.ResolvedFact, in db: Database) throws -> ReceiptFact? {
        if let exact = try fetchOne(db, key: evidence.key) { return exact }
        let item = evidence.item
        let rows = try filter(Column("source_id") == evidence.source.id && Column("anchor") == evidence.anchor
                              && Column("category") == item.category.rawValue).fetchAll(db)
        let matches = rows.filter { row in
            let old = row.review.fact
            if let offset = evidence.offset, let prior = row.evidenceOffset, prior != offset { return false }
            if let code = old.credentialCode, let other = item.credentialCode, code != other { return false }
            if let amount = old.amount, let other = item.amount, abs(amount) != abs(other) { return false }
            if let unit = old.unit, let other = item.unit, unit != other { return false }
            if let kind = old.progressKind, let other = item.progressKind, kind != other { return false }
            if let kind = old.rewardKind, let other = item.rewardKind, kind != other { return false }
            if let card = old.cardLast4, let other = item.cardLast4, card != other { return false }
            if let period = old.period, let other = item.period, period != other { return false }
            if let name = old.campaignName, let other = item.campaignName,
               name.caseInsensitiveCompare(other) != .orderedSame, row.evidenceOffset == nil { return false }
            return IssuerRegistry.canonicalKey(for: old.issuer) == IssuerRegistry.canonicalKey(for: item.issuer)
        }
        guard matches.count <= 1 else { throw WriteConflict.stale("ambiguous_evidence") }
        if let existing = matches.first, existing.evidenceOffset == nil, evidence.offset != nil,
           evidence.hasMultipleActions {
            // An earlier unlocated action cannot safely choose between several original clauses.
            throw WriteConflict.stale("ambiguous_evidence")
        }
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

    /// Reanalysis may fill missing details on the original effect, never create a second effect.
    func enrich(_ evidence: EvidenceGuard.ResolvedFact, now: String, in db: Database) throws {
        guard evidence.key == id, evidence.item != review.fact,
              evidence.period == nil || periodKey == nil || evidence.period == periodKey else { return }
        if let holdingID, let suffix = evidence.item.cardLast4,
           try HoldingRecord.fetchOne(db, key: holdingID)?.last4 != suffix { throw WriteConflict.stale("holding") }
        let match = offerID.map(EvidenceGuard.OfferMatch.selected) ?? .unresolved([])
        switch EvidenceGuard.validate(evidence, match: match) {
        case .grantEntitlements(let grants):
            guard grants.count == entitlementIDs.count else { throw WriteConflict.stale("reward_quantity") }
            for (target, incoming) in zip(entitlementIDs, grants) {
                guard var row = try EntitlementRecord.fetchOne(db, key: target), row.deletedAt == nil else { continue }
                let before = row
                if row.credentialCode == nil, row.userFieldTimestamps["credential_code"] == nil,
                   let code = incoming.credentialCode {
                    let collision = try EntitlementRecord.filter(Column("credential_code") == code && Column("id") != target
                        && Column("canonical_issuer") == row.canonicalIssuer).fetchCount(db)
                    guard collision == 0 else { throw WriteConflict.stale("credential") }
                    row.credentialCode = code
                }
                if row.expiresAt == nil && row.userFieldTimestamps["expires_at"] == nil { row.expiresAt = incoming.expiresAt }
                if row.expectedPayoutDeadline == nil && row.userFieldTimestamps["expected_payout_deadline"] == nil {
                    row.expectedPayoutDeadline = incoming.expectedPayoutDeadline
                }
                guard before != row else { continue }
                row.systemUpdatedAt = FieldClock.latest(row.systemUpdatedAt, now)
                row.syncDirty = true
                row.localRevision += 1
                try row.update(db)
            }
        case .recordProgress(let fresh):
            if fresh.cutoffDate != nil, let participationID, var row = try ParticipationRecord.fetchOne(db, key: participationID),
               let index = row.logs.firstIndex(where: { $0.id == logID && $0.deletedAt == nil }), row.logs[index].cutoffDate == nil {
                row.logs[index] = fresh
                row.localRevision += 1
                row.syncDirty = true
                try row.update(db)
            }
        case .confirmEnrollment: break
        default: return
        }
        // Retain any newly located evidence, but never degrade an earlier, richer observation.
        var updated = self
        if evidenceOffset == nil { updated.evidenceOffset = evidence.offset }
        updated.sourceRevision = evidence.source.revision
        let old = review.fact, fresh = evidence.item
        let enriched = FactReadItem(src: old.src, category: old.category, polarity: old.polarity, issuer: old.issuer,
            campaignName: old.campaignName ?? fresh.campaignName, summary: old.summary, quantity: old.quantity,
            amount: old.amount, unit: old.unit, progressKind: old.progressKind, cutoffDate: old.cutoffDate ?? fresh.cutoffDate,
            credentialCode: old.credentialCode ?? fresh.credentialCode, expiresAt: old.expiresAt ?? fresh.expiresAt,
            period: old.period ?? fresh.period, cardLast4: old.cardLast4 ?? fresh.cardLast4, rewardKind: old.rewardKind,
            payoutDeadline: old.payoutDeadline ?? fresh.payoutDeadline, evidenceQuote: old.evidenceQuote ?? fresh.evidenceQuote)
        if enriched != old { updated.review = .init(id: id, fact: enriched, createdAt: review.createdAt) }
        if updated != self {
            updated.version += 1
            try updated.update(db)
        }
    }

    static func reassign(from old: String, to new: String, sourceIDs: Set<String>?, now: String, in db: Database) throws {
        let rows = try filter(sql: "offer_id = ? OR decision = 'pending'", arguments: [old]).fetchAll(db)
        var periods = Set<String>()
        for var row in rows where sourceIDs?.contains(row.sourceID) != false {
            let item = row.review
            guard row.offerID == old || item.candidateOfferIds.contains(old) else { continue }
            if row.offerID == old {
                row.offerID = new
                if let period = row.periodKey, row.participationID != nil {
                    row.participationID = DeterministicUUID.participationID(offerId: new, periodKey: period, subjectHoldingId: row.holdingID)
                }
            }
            row.review = item.replacingOffers(Set(item.candidateOfferIds.map { $0 == old ? new : $0 }).sorted())
            row.version += 1
            try row.update(db)
            if let period = row.periodKey { periods.insert(period) }
        }
        for period in periods {
            for offer in [old, new] {
                try WalletRepository.reconcileRewards(offerId: offer, periodKey: period, now: now, in: db)
            }
        }
    }

    static func retire(offerID: String, in db: Database) throws {
        let rows = try filter(sql: "offer_id = ? OR decision = 'pending'", arguments: [offerID]).fetchAll(db)
        for var row in rows where row.offerID == offerID || row.review.candidateOfferIds.contains(offerID) {
            row.review = row.review.replacingOffers(row.review.candidateOfferIds.filter { $0 != offerID })
            if row.offerID == offerID {
                row.offerID = nil
                row.participationID = nil
            }
            let retire = row.entitlementIDs.isEmpty && row.review.candidateOfferIds.isEmpty
            try row.transition(to: retire ? .retired : row.decision, in: db)
        }
    }
}

private extension PendingFactItem {
    func replacingOffers(_ ids: [String]) -> Self {
        .init(id: id, fact: fact, candidateOfferIds: ids, candidateEntitlementIds: candidateEntitlementIds,
              candidatePeriodKeys: candidatePeriodKeys, candidateHoldingIds: candidateHoldingIds,
              candidateSlots: candidateSlots, createdAt: createdAt)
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
            return try query.order(Column("id")).fetchAll(db)
        }
    }
}
