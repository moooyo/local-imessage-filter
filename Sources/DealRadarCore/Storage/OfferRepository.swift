import Foundation
import GRDB

public struct OfferFieldPatch: Sendable {
    public var issuer: String?
    public var providerKeys: [String]?
    public var title: String?
    public var benefit: String?
    public var category: OfferCategory?
    public var audience: AudienceScope?
    public var cadence: String??
    public var deadline: String??
    public var path: String??
    public var planningRules: OfferPlanningRules??

    public init(
        issuer: String? = nil,
        providerKeys: [String]? = nil,
        title: String? = nil,
        benefit: String? = nil,
        category: OfferCategory? = nil,
        audience: AudienceScope? = nil,
        cadence: String?? = nil,
        deadline: String?? = nil,
        path: String?? = nil,
        planningRules: OfferPlanningRules?? = nil
    ) {
        self.issuer = issuer
        self.providerKeys = providerKeys
        self.title = title
        self.benefit = benefit
        self.category = category
        self.audience = audience
        self.cadence = cadence
        self.deadline = deadline
        self.path = path
        self.planningRules = planningRules
    }
}

public struct OfferMergeConflict: Equatable, Hashable, Sendable {
    public let field: String
    public let targetValue: String?
    public let absorbedValue: String?

    public init(field: String, targetValue: String?, absorbedValue: String?) {
        self.field = field
        self.targetValue = targetValue
        self.absorbedValue = absorbedValue
    }
}

public enum MergeFieldChoice: Equatable, Hashable, Sendable {
    case keepTarget
    case keepAbsorbed
}

public enum MergeNotesChoice: Equatable, Hashable, Sendable {
    case keepTarget
    case keepAbsorbed
    case combine(separator: String = "\n\n")
    case custom(String?)
}

public struct OfferMergeResolution: Equatable, Hashable, Sendable {
    /// Sole resolution selector for conflicting `user_notes`; `fieldChoices` does not resolve `user_notes`.
    public var userNotes: MergeNotesChoice?
    /// Per-field resolution for non-notes conflicts keyed by `OfferMergeConflict.field`.
    public var fieldChoices: [String: MergeFieldChoice]

    public init(
        userNotes: MergeNotesChoice? = nil,
        fieldChoices: [String: MergeFieldChoice] = [:]
    ) {
        self.userNotes = userNotes
        self.fieldChoices = fieldChoices
    }
}

public enum OfferRepositoryError: Error, Equatable, Sendable {
    case offerNotFound(String)
    case cannotMergeSameOffer
    case mergeBlockedByExplicitSplit
    case mergePersonalFieldConflict([OfferMergeConflict])
    case noEvidenceSelectedForSplit
    case splitWouldLeaveOfferEmpty
    case splitAmbiguousPersonalEffects(participationIds: [String], entitlementIds: [String])
    case undoExpiredOrUnknown
}

/// Manages `offers` persistence: CRUD, Mac-only flat evidence absorption (`mergeOffers`),
/// `splitEvidence`, per-field `user_field_ts_json` protection, trash purge (cascading `participations`
/// while preserving independent `entitlements`), and short-lived in-memory Toast undo.
public final class OfferRepository: Sendable {
    let db: any DatabaseWriter
    let undoScope: UUID
    private let container: DatabaseContainer

    public var offersVersion: UInt64 {
        container.offersVersion
    }

    public init(container: DatabaseContainer) {
        self.container = container
        db = container.writer
        undoScope = container.undoScope
    }

    static func activeOffer(_ id: String, in db: Database) throws -> OfferRecord {
        guard let offer = try OfferRecord.fetchOne(db, key: id) else { throw OfferRepositoryError.offerNotFound(id) }
        guard offer.deletedAt == nil else { throw WriteConflict.inactive }
        return offer
    }

    // MARK: - Queries

    public func fetchOffer(id: String) throws -> OfferRecord? {
        try db.read { db in
            try OfferRecord.fetchOne(db, key: id)
        }
    }

    public func fetchActiveOffers() throws -> [OfferRecord] {
        try db.read { db in
            try OfferRecord
                .filter(Column("deleted_at") == nil)
                .order(sql: "julianday(published_at) DESC, id ASC")
                .fetchAll(db)
        }
    }

    public func fetchTrashOffers() throws -> [OfferRecord] {
        try db.read { db in
            try OfferRecord
                .filter(Column("deleted_at") != nil)
                .order(sql: "julianday(deleted_at) DESC, id ASC")
                .fetchAll(db)
        }
    }

    // MARK: - Discovery & AI Enrichment

    /// A plan is transient: inference, matching and attachment work never hold the writer.
    public struct DiscoveryPlan: Sendable {
        public let card: DiscoverCard
        public let target: OfferRecord?
        public let fit: FitPredicate?
        public let scopedEntries: [OfferEntry]?

        public init(
            card: DiscoverCard,
            target: OfferRecord?,
            fit: FitPredicate?,
            scopedEntries: [OfferEntry]? = nil
        ) {
            self.card = card
            self.target = target
            self.fit = fit
            self.scopedEntries = scopedEntries
        }
    }

    public struct DiscoveryFieldChange: Equatable, Hashable, Sendable {
        public let field: String
        public let previous: String?
        public let proposed: String?
        public let blockedByUserLock: Bool

        public init(field: String, previous: String?, proposed: String?, blockedByUserLock: Bool = false) {
            self.field = field
            self.previous = previous
            self.proposed = proposed
            self.blockedByUserLock = blockedByUserLock
        }
    }

    public func discoveryDraft(
        _ card: DiscoverCard, source: SourceRecord, entries: [OfferEntry], attachments: [AttachmentRef],
        now: String = ISO8601Timestamp.string()
    ) -> OfferRecord {
        let entityKeys = IssuerRegistry.extractEntityKeys(
            issuer: card.issuer,
            title: card.title,
            text: "\(card.benefit) \(card.path ?? "")"
        )
        let initialEvidence = OfferEvidence(
            sourceId: source.id,
            blockId: source.blocks.first?.id,
            kind: source.kind == .wxGroup ? .community : .official,
            speaker: source.blocks.first?.author ?? source.senderId,
            note: source.rawText.isEmpty ? "\(card.title)：\(card.benefit)" : source.rawText,
            assetHash: attachments.first?.sha256,
            observedAt: source.receivedAt
        )
        var draft = OfferRecord(
            id: Self.discoveryResultID(sourceID: source.id, card: card),
            issuer: card.issuer,
            entityKeys: entityKeys,
            title: card.title,
            benefit: card.benefit,
            category: card.category,
            audience: card.audience,
            cadence: card.cadence,
            deadline: card.deadline,
            path: card.path,
            entries: EntryNormalizer.mergeAndSort(entries),
            attachments: LocalMerge.mergeAttachments(attachments, []),
            sourceIds: [source.id],
            publishedAt: source.receivedAt,
            createdAt: now
        )
        draft.evidence = [initialEvidence.withSupport(fields: Array(draft.evidenceFields.keys))]
        return draft
    }

    public struct DiscoveryChange: Sendable {
        public let previous: OfferRecord?
        public let proposed: OfferRecord
        public let termChanges: [DiscoveryFieldChange]

        /// True when an existing offer receives an official replacement for an existing term
        /// or an official update blocked by a user-locked field.
        public var requiresConfirmation: Bool {
            guard previous != nil else { return false }
            return termChanges.contains { $0.blockedByUserLock || ($0.previous != nil && $0.previous != $0.proposed) }
        }
    }

    private struct ProjectedOffer {
        let previous: OfferRecord?
        var proposed: OfferRecord
        var newResultIDs: [String] = []
        var appliedSameSourceRevisionUpdate: Bool = false
    }

    /// A read-only projection. Commit repeats the same calculation against its own transaction snapshot.
    public func previewDiscovery(
        _ plans: [DiscoveryPlan], source: SourceRecord, entries: [OfferEntry], attachments: [AttachmentRef],
        now: String = ISO8601Timestamp.string()
    ) throws -> [DiscoveryChange] {
        try db.read { db in
            var blockedByIndex: [Int: [String: DiscoveryFieldChange]] = [:]
            let projection = try projectDiscovery(
                plans, source: source, entries: entries, attachments: attachments, now: now, in: db
            ) { index, change in
                blockedByIndex[index, default: [:]][change.field] = change
            }
            return projection.offers.enumerated().map { index, item in
                DiscoveryChange(
                    previous: item.previous,
                    proposed: item.proposed,
                    termChanges: item.previous.map {
                        Self.computeTermChanges(
                            previous: $0,
                            proposed: item.proposed,
                            blocked: blockedByIndex[index] ?? [:]
                        )
                    } ?? []
                )
            }
        }
    }

    private func projectDiscovery(
        _ plans: [DiscoveryPlan], source: SourceRecord, entries: [OfferEntry], attachments: [AttachmentRef],
        now: String, in db: Database,
        onBlockedUpdate: ((Int, DiscoveryFieldChange) -> Void)? = nil
    ) throws -> (source: SourceRecord, offers: [ProjectedOffer]) {
        guard let current = try SourceRecord.fetchOne(db, key: source.id) else {
            throw SourceRepositoryError.sourceNotFound(source.id)
        }
        guard current.revision == source.revision else { throw WriteConflict.stale("source") }
        if current.discoverStatus == .done { return (current, []) }
        guard current.discoverStatus == .pending else { throw WriteConflict.stale("discovery") }
        let isNewSourceRevision = current.discoveredRevision > 0 && current.revision > current.discoveredRevision
        var offers: [ProjectedOffer] = []
        var positions: [String: Int] = [:]
        var applied: Set<String> = []
        for plan in plans {
            var draft = discoveryDraft(
                plan.card,
                source: current,
                entries: plan.scopedEntries ?? entries,
                attachments: attachments,
                now: now
            )
            let resultID = draft.id
            guard applied.insert(resultID).inserted else { continue }
            draft.fitPredicate = plan.fit
            if let fit = plan.fit {
                draft.evidence = draft.evidence.map { ev in
                    let fields = (ev.supportedFields ?? []) + ["fit_json"]
                    return ev.withSupport(fields: fields, fitClauses: fit.clauses)
                }
            }
            let result = try Row.fetchOne(db, sql: "SELECT offer_id FROM discovery_results WHERE result_id = ?",
                                          arguments: [resultID])
            let owner: OfferRecord?
            if let result {
                // A retired result cannot be redirected by replay. A split can change the owner.
                guard let id: String = result["offer_id"], let saved = try OfferRecord.fetchOne(db, key: id),
                      saved.deletedAt == nil else { continue }
                owner = saved
                draft.id = id
            } else if let target = plan.target {
                guard let saved = try OfferRecord.fetchOne(db, key: target.id),
                      saved.canStillAbsorb(matched: target) else { throw WriteConflict.stale("match") }
                owner = saved
            } else if let stub = try Self.matchingPersonalReceiptStub(for: plan.card, sourceID: current.id, in: db) {
                owner = stub
            } else {
                owner = nil
            }
            // Multiple cards may contribute to one target. Check matches against the original snapshot,
            // but preview and persist the final combined fields only once per target.
            let id = owner?.id ?? resultID
            let index = positions[id] ?? offers.count
            if index == offers.count {
                positions[id] = index
                offers.append(ProjectedOffer(previous: owner, proposed: owner ?? draft))
            }
            if owner != nil {
                let allowRevisionUpdate = isNewSourceRevision && !offers[index].appliedSameSourceRevisionUpdate
                let reportBlocked: ((DiscoveryFieldChange) -> Void)? = onBlockedUpdate.map { report in
                    { report(index, $0) }
                }
                let usedRevisionUpdate = try Self.absorb(
                    draft,
                    into: &offers[index].proposed,
                    now: now,
                    sameSourceRevisionSourceID: allowRevisionUpdate ? current.id : nil,
                    onBlockedUpdate: reportBlocked
                )
                if usedRevisionUpdate {
                    offers[index].appliedSameSourceRevisionUpdate = true
                }
            }
            if result == nil { offers[index].newResultIDs.append(resultID) }
        }
        return (current, offers)
    }

    /// The immutable source revision is the unit of retry, not the model's output order.
    /// When `knownOfferIDs` is supplied by concurrent pipeline workers and this commit would insert at least
    /// one new offer, verifies inside the write transaction that no concurrently inserted active offer shares
    /// an entity key with the new offer; if one appeared mid-flight, throws `WriteConflict.stale("concurrent_insert")`
    /// so the caller can run dedup against just the delta without re-running extraction.
    public func commitDiscovery(
        _ plans: [DiscoveryPlan], source: SourceRecord, entries: [OfferEntry], attachments: [AttachmentRef],
        knownOfferIDs: Set<String>? = nil,
        now: String = ISO8601Timestamp.string()
    ) throws -> (created: [String], merged: [String]) {
        try db.write { db in
            let projection = try projectDiscovery(plans, source: source, entries: entries, attachments: attachments, now: now, in: db)
            let current = projection.source
            if current.discoverStatus == .done { return ([], []) }

            if let knownOfferIDs {
                let newItems = projection.offers.filter { $0.previous == nil }
                if !newItems.isEmpty {
                    let newKeys = Set(newItems.flatMap { $0.proposed.entityKeys })
                    if !newKeys.isEmpty {
                        // Covering index scan on `idx_offers_active_published_jd` (zero main-table reads);
                        // only fetch `entity_keys_json` for the 0..few delta IDs inserted mid-flight.
                        let activeIDs = try String.fetchAll(
                            db,
                            sql: "SELECT id FROM offers WHERE deleted_at IS NULL"
                        )
                        let deltaIDs = activeIDs.filter { !knownOfferIDs.contains($0) }
                        if !deltaIDs.isEmpty {
                            let chunkSize = 400
                            for start in stride(from: 0, to: deltaIDs.count, by: chunkSize) {
                                let chunk = Array(deltaIDs[start..<min(start + chunkSize, deltaIDs.count)])
                                let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ",")
                                let deltaRows = try Row.fetchAll(
                                    db,
                                    sql: "SELECT entity_keys_json FROM offers WHERE id IN (\(placeholders))",
                                    arguments: StatementArguments(chunk)
                                )
                                for row in deltaRows {
                                    let rawJSON: String = row["entity_keys_json"] ?? "[]"
                                    let keys = CoreJSON.decode([String].self, from: rawJSON, default: [])
                                    if !newKeys.isDisjoint(with: keys) {
                                        throw WriteConflict.stale("concurrent_insert")
                                    }
                                }
                            }
                        }
                    }
                }
            }

            var created: [String] = [], merged: [String] = []
            for item in projection.offers {
                let row = item.proposed
                if item.previous == nil {
                    try row.insert(db)
                    created.append(row.id)
                } else {
                    try row.update(db)
                    merged.append(row.id)
                }
                for resultID in item.newResultIDs {
                    try db.execute(sql: "INSERT INTO discovery_results(result_id, source_id, offer_id) VALUES (?, ?, ?)",
                                   arguments: [resultID, current.id, row.id])
                }
            }
            try db.execute(
                sql: """
                    UPDATE sources
                    SET discovered_revision = ?, discover_status = ?, failure_reason = NULL, updated_at = ?
                    WHERE id = ?
                """,
                arguments: [current.revision, LaneStatus.done.rawValue, now, current.id]
            )
            return (created, merged)
        }
    }

    /// Zero-AI repost fast path: attaches a duplicate forwarded source's evidence & attachments onto the
    /// already-discovered active offers from a recent identical source, marking the new source's Discover lane done.
    /// Returns the attached offer IDs (or `nil` if every target offer was deleted or explicitly split away,
    /// signaling the caller to fall back to normal extraction).
    public func attachDuplicateSourceEvidence(
        source: SourceRecord,
        toOfferIds offerIds: [String],
        attachments: [AttachmentRef],
        now: String = ISO8601Timestamp.string()
    ) throws -> [String]? {
        try db.write { db in
            guard let current = try SourceRecord.fetchOne(db, key: source.id) else {
                throw SourceRepositoryError.sourceNotFound(source.id)
            }
            guard current.revision == source.revision else { throw WriteConflict.stale("source") }
            if current.discoverStatus == .done { return [] }
            guard current.discoverStatus == .pending else { throw WriteConflict.stale("discovery") }

            var attachedIDs: [String] = []
            if !offerIds.isEmpty {
                let evidence = OfferEvidence(
                    sourceId: current.id,
                    blockId: current.blocks.first?.id,
                    kind: current.kind == .wxGroup ? .community : .official,
                    speaker: current.blocks.first?.author ?? current.senderId,
                    note: current.rawText,
                    assetHash: attachments.first?.sha256,
                    observedAt: current.receivedAt
                )
                for offerId in offerIds {
                    guard var offer = try OfferRecord.fetchOne(db, key: offerId),
                          offer.deletedAt == nil,
                          !offer.splitFromSourceIds.contains(current.id) else {
                        continue
                    }
                    offer.evidence = LocalMerge.mergeEvidence(offer.evidence, [evidence])
                    offer.attachments = LocalMerge.mergeAttachments(offer.attachments, attachments)
                    offer.sourceIds = Array(Set(offer.sourceIds + [current.id])).sorted()
                    offer.publishedAt = FieldClock.earliest(offer.publishedAt, current.receivedAt)
                    try offer.update(db)

                    let resultID = DeterministicUUID.make(name: "dup-source:\(current.id):\(offer.id)")
                    try db.execute(
                        sql: "INSERT OR IGNORE INTO discovery_results(result_id, source_id, offer_id) VALUES (?, ?, ?)",
                        arguments: [resultID, current.id, offer.id]
                    )
                    attachedIDs.append(offer.id)
                }
                if attachedIDs.isEmpty {
                    return nil
                }
            }

            try db.execute(
                sql: """
                    UPDATE sources
                    SET discovered_revision = ?, discover_status = ?, failure_reason = NULL, updated_at = ?
                    WHERE id = ?
                """,
                arguments: [current.revision, LaneStatus.done.rawValue, now, current.id]
            )
            return attachedIDs
        }
    }

    @discardableResult
    public func insertOffer(_ offer: OfferRecord) throws -> OfferRecord {
        try db.write { db in
            var rec = offer
            rec.canonicalIssuer = IssuerRegistry.canonicalName(for: rec.issuer)
            if rec.entityKeys.isEmpty {
                rec.entityKeys = IssuerRegistry.extractEntityKeys(
                    issuer: rec.issuer,
                    title: rec.title,
                    text: "\(rec.benefit) \(rec.path ?? "")"
                )
            }
            rec.evidence = LocalMerge.mergeEvidence(rec.evidence, [])
            rec.entries = EntryNormalizer.mergeAndSort(rec.entries)
            rec.attachments = LocalMerge.mergeAttachments(rec.attachments, [])
            try rec.insert(db)
            return rec
        }
    }

    /// AI enrichment update: updates `fit_json` and any non-user-protected Pass 1 fields,
    /// NEVER touching `user_field_ts_json` or `user_notes`.
    @discardableResult
    public func applyAIEnrichment(
        offerId: String,
        fitPredicate: FitPredicate? = nil,
        updatedTitle: String? = nil,
        updatedBenefit: String? = nil,
        updatedCadence: String? = nil,
        updatedDeadline: String? = nil,
        updatedPath: String? = nil,
        newEntries: [OfferEntry] = [],
        newAttachments: [AttachmentRef] = [],
        newEvidence: [OfferEvidence] = [],
        now: String = ISO8601Timestamp.string()
    ) throws -> OfferRecord {
        try db.write { db in
            var offer = try Self.activeOffer(offerId, in: db)
            let incoming = newEvidence.map(\.sourceId) + newEntries.flatMap(\.sourceIDs) + newAttachments.flatMap(\.sourceIDs)
            guard Set(offer.splitFromSourceIds).isDisjoint(with: incoming) else {
                throw OfferRepositoryError.mergeBlockedByExplicitSplit
            }
            let changeSourceId = newEvidence.first?.sourceId
                ?? newEntries.first?.sourceId
                ?? newAttachments.first?.sourceId
            if let v = updatedTitle, !offer.isFieldProtected("title") {
                let prev = offer.title
                offer.title = v
                offer.appendFieldChange(field: "title", previous: prev, current: v, changedAt: now, sourceId: changeSourceId)
            }
            if let v = updatedBenefit, !offer.isFieldProtected("benefit") {
                let prev = offer.benefit
                offer.benefit = v
                offer.appendFieldChange(field: "benefit", previous: prev, current: v, changedAt: now, sourceId: changeSourceId)
            }
            if let v = updatedCadence, !offer.isFieldProtected("cadence") {
                let prev = offer.cadence
                offer.cadence = v
                offer.appendFieldChange(field: "cadence", previous: prev, current: v, changedAt: now, sourceId: changeSourceId)
            }
            if let v = updatedDeadline, !offer.isFieldProtected("deadline") {
                let prev = offer.deadline
                offer.deadline = v
                offer.appendFieldChange(field: "deadline", previous: prev, current: v, changedAt: now, sourceId: changeSourceId)
            }
            if let v = updatedPath, !offer.isFieldProtected("path") {
                let prev = offer.path
                offer.path = v
                offer.appendFieldChange(field: "path", previous: prev, current: v, changedAt: now, sourceId: changeSourceId)
            }
            if let fitPredicate {
                let (reconciled, _) = OfferVisibility.reconciledFitPredicate(
                    fitPredicate,
                    for: offer
                )
                offer.fitPredicate = reconciled
            }
            Self.refreshEntityKeys(on: &offer)

            if !newEntries.isEmpty {
                offer.entries = EntryNormalizer.mergeAndSort(offer.entries + newEntries)
            }
            if !newAttachments.isEmpty {
                offer.attachments = LocalMerge.mergeAttachments(offer.attachments, newAttachments)
            }
            if !newEvidence.isEmpty {
                offer.evidence = LocalMerge.mergeEvidence(offer.evidence, newEvidence)
                let srcIds = offer.sourceIds + newEvidence.map(\.sourceId)
                offer.sourceIds = Array(Set(srcIds)).sorted()
            }

            try offer.update(db)
            return offer
        }
    }

    @discardableResult
    public func appendOfferEvidence(
        offerId: String,
        evidence: [OfferEvidence],
        entries: [OfferEntry] = [],
        attachments: [AttachmentRef] = [],
        now: String = ISO8601Timestamp.string()
    ) throws -> OfferRecord {
        try applyAIEnrichment(
            offerId: offerId,
            newEntries: entries,
            newAttachments: attachments,
            newEvidence: evidence,
            now: now
        )
    }

    // MARK: - User Mutations (Per-Field user_field_ts_json Locking)

    @discardableResult
    public func updateOfferFields(
        offerId: String,
        patch: OfferFieldPatch,
        basedOn base: OfferRecord,
        now: String = ISO8601Timestamp.string()
    ) throws -> OfferRecord {
        try db.write { db in
            var offer = try Self.activeOffer(offerId, in: db)
            var ts = offer.userFieldTimestamps
            func apply<T: Equatable>(_ value: T?, _ key: String, _ path: WritableKeyPath<OfferRecord, T>) throws {
                guard let value else { return }
                if base.id != offer.id || base[keyPath: path] != offer[keyPath: path]
                    || base.userFieldTimestamps[key] != ts[key] {
                    throw WriteConflict.stale(key)
                }
                offer[keyPath: path] = value
                ts[key] = FieldClock.next(now, after: ts[key])
            }
            let previousIssuer = offer.issuer
            try apply(patch.issuer, "issuer", \.issuer)
            try apply(patch.providerKeys, "provider_keys_json", \.providerKeys)
            offer.canonicalIssuer = IssuerRegistry.canonicalName(for: offer.issuer)
            try apply(patch.title, "title", \.title)
            try apply(patch.benefit, "benefit", \.benefit)
            try apply(patch.category, "category", \.category)
            try apply(patch.audience, "audience", \.audience)
            try apply(patch.cadence, "cadence", \.cadence)
            try apply(patch.deadline, "deadline", \.deadline)
            try apply(patch.path, "path", \.path)
            try apply(patch.planningRules, "planning_json", \.planningRules)
            offer.userFieldTimestamps = ts

            if patch.issuer != nil, let existingFit = offer.fitPredicate {
                let (reconciledFit, wasReconciled) = OfferVisibility.reconciledFitPredicate(
                    existingFit,
                    for: offer,
                    previousIssuer: previousIssuer
                )
                if wasReconciled {
                    offer.fitPredicate = reconciledFit
                    offer.evidence = offer.supportedEvidence(from: offer)
                }
            }
            Self.refreshEntityKeys(on: &offer)

            try offer.update(db)
            return offer
        }
    }

    @discardableResult
    public func unlockOfferField(
        offerId: String, fieldKey: String, basedOn base: OfferRecord, now: String = ISO8601Timestamp.string()
    ) throws -> OfferRecord {
        try db.write { db in
            var offer = try Self.activeOffer(offerId, in: db)
            var ts = offer.userFieldTimestamps
            guard base.id == offer.id,
                  let expected = base.userFieldTimestamps[fieldKey], expected == ts[fieldKey] else {
                throw WriteConflict.stale(fieldKey)
            }
            guard ["issuer", "provider_keys_json", "title", "benefit", "category", "audience", "cadence", "deadline", "path", "planning_json"].contains(fieldKey),
                  ts.removeValue(forKey: fieldKey) != nil else { return offer }
            offer.userFieldTimestamps = ts
            try offer.update(db)
            return offer
        }
    }

    private func editUserField(
        _ id: String, key: String?, now: String, edit: (inout OfferRecord) throws -> Void
    ) throws -> OfferRecord {
        try db.write { db in
            var offer = try Self.activeOffer(id, in: db)
            try edit(&offer)
            if let key {
                var stamps = offer.userFieldTimestamps
                stamps[key] = FieldClock.next(now, after: stamps[key])
                offer.userFieldTimestamps = stamps
            }
            try offer.update(db)
            return offer
        }
    }

    @discardableResult
    public func updateUserNotes(offerId: String, notes: String?, basedOn base: OfferRecord, now: String = ISO8601Timestamp.string()) throws -> OfferRecord {
        try editUserField(offerId, key: nil, now: now) { offer in
            guard base.id == offer.id, base.userNotes == offer.userNotes else { throw WriteConflict.stale("user_notes") }
            offer.userNotes = notes
        }
    }

    @discardableResult
    public func saveOnDemandSummary(offerId: String, markdown: String, now: String = ISO8601Timestamp.string()) throws -> OfferRecord {
        try db.write { db in
            var offer = try Self.activeOffer(offerId, in: db)
            offer.aiSummaryMarkdown = markdown
            try offer.update(db)
            return offer
        }
    }

    @discardableResult
    public func setDismissed(offerId: String, dismissed: Bool, now: String = ISO8601Timestamp.string()) throws -> OfferRecord {
        try editUserField(offerId, key: "is_dismissed", now: now) { $0.isDismissed = dismissed }
    }

    @discardableResult
    public func setFitOverride(offerId: String, override: FitOverride?, now: String = ISO8601Timestamp.string()) throws -> OfferRecord {
        try editUserField(offerId, key: nil, now: now) { $0.fitOverride = override }
    }

    @discardableResult
    public func setFavorite(offerId: String, isFavorite: Bool, now: String = ISO8601Timestamp.string()) throws -> OfferRecord {
        try editUserField(offerId, key: "is_favorite", now: now) { $0.isFavorite = isFavorite }
    }

    @discardableResult
    public func attachMedia(offerId: String, attachment: AttachmentRef, now: String = ISO8601Timestamp.string()) throws -> OfferRecord {
        try db.write { db in
            var offer = try Self.activeOffer(offerId, in: db)
            let merged = LocalMerge.mergeAttachments(offer.attachments, [attachment])
            guard merged != offer.attachments else { return offer }
            offer.attachments = merged
            try offer.update(db)
            return offer
        }
    }
}

extension OfferRecord {
    /// Ignore independent personal actions (e.g. favorites) while a match is in flight.
    func canStillAbsorb(matched base: OfferRecord) -> Bool {
        let current = userFieldTimestamps, previous = base.userFieldTimestamps
        // A lock can change the proposed result without changing the text being reviewed.
        guard ["issuer", "title", "benefit", "deadline", "cadence", "path", "audience", "category", "provider_keys_json"].allSatisfy({
            current[$0] == previous[$0]
        }) else { return false }
        return deletedAt == nil && base.deletedAt == nil && issuer == base.issuer && title == base.title
            && benefit == base.benefit && category == base.category && audience == base.audience
            && cadence == base.cadence && deadline == base.deadline && path == base.path
            && providerKeysJSON == base.providerKeysJSON
            && fitJSON == base.fitJSON && entriesJSON == base.entriesJSON && entityKeysJSON == base.entityKeysJSON
            && splitFromIdsJSON == base.splitFromIdsJSON && splitFromSourceIdsJSON == base.splitFromSourceIdsJSON
            && evidenceJSON == base.evidenceJSON && publishedAt == base.publishedAt
    }
}
