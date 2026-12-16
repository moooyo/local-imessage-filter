import Foundation
import GRDB

// MARK: - Short-Lived In-Memory Toast Undo

public struct OfferDeletionUndo: Hashable, Sendable {
    public let offerID: String
    public let expiresAt: Date
    fileprivate let deletionStamp: String
    fileprivate let scope: UUID
}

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
    public var userNotes: MergeNotesChoice?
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
    case undoExpiredOrUnknown
}

/// Manages `offers` persistence: CRUD, Mac-only flat evidence absorption (`mergeOffers`),
/// `splitEvidence`, per-field `user_field_ts_json` protection, trash purge (cascading `participations`
/// while preserving independent `entitlements`), and short-lived in-memory Toast undo.
public final class OfferRepository: Sendable {
    private let db: any DatabaseWriter
    private let undoScope: UUID

    public init(container: DatabaseContainer) {
        db = container.writer
        undoScope = container.undoScope
    }

    private static func activeOffer(_ id: String, in db: Database) throws -> OfferRecord {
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
        return OfferRecord(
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
            attachments: SyncMergeRules.mergeAttachments(attachments, []),
            evidence: [initialEvidence],
            sourceIds: [source.id],
            publishedAt: source.receivedAt,
            syncDirty: true,
            localRevision: 1,
            createdAt: now,
            aiUpdatedAt: now
        )
    }

    public struct DiscoveryChange: Sendable {
        public let previous: OfferRecord?
        public fileprivate(set) var proposed: OfferRecord
        public fileprivate(set) var termChanges: [DiscoveryFieldChange] = []
        fileprivate var newResultIDs: [String] = []

        /// True when an existing offer receives an official replacement for an existing term
        /// or an official update blocked by a user-locked field.
        public var requiresConfirmation: Bool {
            guard previous != nil else { return false }
            return termChanges.contains { $0.blockedByUserLock || ($0.previous != nil && $0.previous != $0.proposed) }
        }
    }

    /// A read-only projection. Commit repeats the same calculation against its own transaction snapshot.
    public func previewDiscovery(
        _ plans: [DiscoveryPlan], source: SourceRecord, entries: [OfferEntry], attachments: [AttachmentRef],
        now: String = ISO8601Timestamp.string()
    ) throws -> [DiscoveryChange] {
        try db.read { db in
            try discoveryChanges(plans, source: source, entries: entries, attachments: attachments, now: now, in: db).changes
        }
    }

    private func discoveryChanges(
        _ plans: [DiscoveryPlan], source: SourceRecord, entries: [OfferEntry], attachments: [AttachmentRef],
        now: String, in db: Database
    ) throws -> (source: SourceRecord, changes: [DiscoveryChange]) {
        guard let current = try SourceRecord.fetchOne(db, key: source.id) else {
            throw SourceRepositoryError.sourceNotFound(source.id)
        }
        guard current.revision == source.revision else { throw WriteConflict.stale("source") }
        if current.discoverStatus == .done { return (current, []) }
        guard current.discoverStatus == .pending else { throw WriteConflict.stale("discovery") }
        var changes: [DiscoveryChange] = []
        var blockedByIndex: [Int: [String: DiscoveryFieldChange]] = [:]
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
            let index = positions[id] ?? changes.count
            if index == changes.count {
                positions[id] = index
                changes.append(DiscoveryChange(previous: owner, proposed: owner ?? draft))
            }
            if owner != nil {
                var blocked = blockedByIndex[index] ?? [:]
                try Self.absorb(draft, into: &changes[index].proposed, now: now, blockedUpdates: &blocked)
                blockedByIndex[index] = blocked
            }
            if result == nil { changes[index].newResultIDs.append(resultID) }
        }
        for idx in changes.indices {
            if let previous = changes[idx].previous {
                changes[idx].termChanges = Self.computeTermChanges(
                    previous: previous,
                    proposed: changes[idx].proposed,
                    blocked: blockedByIndex[idx] ?? [:]
                )
            }
        }
        return (current, changes)
    }

    /// The immutable source revision is the unit of retry, not the model's output order.
    public func commitDiscovery(
        _ plans: [DiscoveryPlan], source: SourceRecord, entries: [OfferEntry], attachments: [AttachmentRef],
        now: String = ISO8601Timestamp.string()
    ) throws -> (created: [String], merged: [String]) {
        try db.write { db in
            let projection = try discoveryChanges(plans, source: source, entries: entries, attachments: attachments, now: now, in: db)
            var current = projection.source
            if current.discoverStatus == .done { return ([], []) }
            var created: [String] = [], merged: [String] = []
            for change in projection.changes {
                let row = change.proposed
                if change.previous == nil {
                    try row.insert(db)
                    created.append(row.id)
                } else {
                    try row.update(db)
                    merged.append(row.id)
                }
                for resultID in change.newResultIDs {
                    try db.execute(sql: "INSERT INTO discovery_results(result_id, source_id, offer_id) VALUES (?, ?, ?)",
                                   arguments: [resultID, current.id, row.id])
                }
            }
            if !projection.changes.isEmpty { try LocalKVStore.queueAssets(attachments, in: db, now: now) }
            current.discoverStatus = .done
            current.failureReason = nil
            current.updatedAt = now
            try current.update(db)
            return (created, merged)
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
            rec.evidence = SyncMergeRules.mergeEvidence(rec.evidence, [])
            rec.entries = EntryNormalizer.mergeAndSort(rec.entries)
            rec.attachments = SyncMergeRules.mergeAttachments(rec.attachments, [])
            rec.syncDirty = true
            rec.localRevision = max(1, rec.localRevision)
            try rec.insert(db)
            try LocalKVStore.queueAssets(rec.attachments, in: db, now: rec.createdAt)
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
            if let fitPredicate {
                offer.fitPredicate = fitPredicate
            }
            if let v = updatedTitle, !offer.isFieldProtected("title") { offer.title = v }
            if let v = updatedBenefit, !offer.isFieldProtected("benefit") { offer.benefit = v }
            if let v = updatedCadence, !offer.isFieldProtected("cadence") { offer.cadence = v }
            if let v = updatedDeadline, !offer.isFieldProtected("deadline") { offer.deadline = v }
            if let v = updatedPath, !offer.isFieldProtected("path") { offer.path = v }
            Self.refreshEntityKeys(on: &offer)

            if !newEntries.isEmpty {
                offer.entries = EntryNormalizer.mergeAndSort(offer.entries + newEntries)
            }
            if !newAttachments.isEmpty {
                try LocalKVStore.queueAssets(newAttachments, in: db, now: now)
                offer.attachments = SyncMergeRules.mergeAttachments(offer.attachments, newAttachments)
            }
            if !newEvidence.isEmpty {
                offer.evidence = SyncMergeRules.mergeEvidence(offer.evidence, newEvidence)
                let srcIds = offer.sourceIds + newEvidence.map(\.sourceId)
                offer.sourceIds = Array(Set(srcIds)).sorted()
            }

            offer.aiUpdatedAt = now
            offer.syncDirty = true
            offer.localRevision += 1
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
                    || base.userFieldTimestamps[key] != ts[key]
                    || base.userFieldTimestamps["unlock:" + key] != ts["unlock:" + key] {
                    throw WriteConflict.stale(key)
                }
                offer[keyPath: path] = value
                let unlock = ts.removeValue(forKey: "unlock:" + key)
                ts[key] = FieldClock.next(now, after: ts[key] ?? unlock)
            }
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
            Self.refreshEntityKeys(on: &offer)

            offer.userFieldTimestamps = ts
            offer.syncDirty = true
            offer.localRevision += 1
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
                  let lock = ts.removeValue(forKey: fieldKey) else { return offer }
            ts["unlock:" + fieldKey] = FieldClock.next(now, after: lock)
            offer.userFieldTimestamps = ts
            offer.syncDirty = true
            offer.localRevision += 1
            try offer.update(db)
            return offer
        }
    }

    private func editUserField(
        _ id: String, key: String, now: String, edit: (inout OfferRecord) throws -> Void
    ) throws -> OfferRecord {
        try db.write { db in
            var offer = try Self.activeOffer(id, in: db)
            try edit(&offer)
            var stamps = offer.userFieldTimestamps
            stamps[key] = FieldClock.next(now, after: stamps[key])
            offer.userFieldTimestamps = stamps
            offer.syncDirty = true
            offer.localRevision += 1
            try offer.update(db)
            return offer
        }
    }

    @discardableResult
    public func updateUserNotes(offerId: String, notes: String?, basedOn base: OfferRecord, now: String = ISO8601Timestamp.string()) throws -> OfferRecord {
        try editUserField(offerId, key: "user_notes", now: now) { offer in
            guard base.id == offer.id, base.userNotes == offer.userNotes else { throw WriteConflict.stale("user_notes") }
            offer.userNotes = notes
        }
    }

    @discardableResult
    public func saveOnDemandSummary(offerId: String, markdown: String, now: String = ISO8601Timestamp.string()) throws -> OfferRecord {
        try db.write { db in
            var offer = try Self.activeOffer(offerId, in: db)
            offer.aiSummaryMarkdown = markdown
            offer.aiUpdatedAt = now
            offer.syncDirty = true
            offer.localRevision += 1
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
        try editUserField(offerId, key: "fit_override", now: now) { $0.fitOverride = override }
    }

    @discardableResult
    public func setFavorite(offerId: String, isFavorite: Bool, now: String = ISO8601Timestamp.string()) throws -> OfferRecord {
        try editUserField(offerId, key: "is_favorite", now: now) { $0.isFavorite = isFavorite }
    }

    @discardableResult
    public func attachMedia(offerId: String, attachment: AttachmentRef, now: String = ISO8601Timestamp.string()) throws -> OfferRecord {
        try db.write { db in
            var offer = try Self.activeOffer(offerId, in: db)
            let merged = SyncMergeRules.mergeAttachments(offer.attachments, [attachment])
            guard merged != offer.attachments else { return offer }
            offer.attachments = merged
            offer.syncDirty = true
            offer.localRevision += 1
            try offer.update(db)

            try LocalKVStore.queueAssets([attachment], in: db, now: now)
            return offer
        }
    }

    // MARK: - Mac-Only Flat Offer Consolidation (Merge & Evidence Split)

    /// Mac-only flat evidence absorption: absorbs Offer B into Offer A, promotes richer non-user-locked fields,
    /// reconciles `entitlements.linked_offer_id` and `participations` (under A's deterministic UUIDv5 ID),
    /// and hard-deletes B (enqueueing CloudKit deletion).
    /// Surfaces conflicting non-empty personal decisions explicitly via `OfferRepositoryError.mergePersonalFieldConflict`
    /// unless an explicit `resolution` is supplied.
    @discardableResult
    public func mergeOffers(
        sourceOfferId bId: String,
        into aId: String,
        resolution: OfferMergeResolution? = nil,
        now: String = ISO8601Timestamp.string()
    ) throws -> OfferRecord {
        guard bId != aId else { throw OfferRepositoryError.cannotMergeSameOffer }

        return try db.write { db in
            var target = try Self.activeOffer(aId, in: db)
            let absorbed = try Self.activeOffer(bId, in: db)

            // Check explicit splits before reconciling personal decisions.
            if target.splitFromIds.contains(absorbed.id) || absorbed.splitFromIds.contains(target.id)
                || !Set(target.splitFromSourceIds).isDisjoint(with: absorbed.sourceIds)
                || !Set(absorbed.splitFromSourceIds).isDisjoint(with: target.sourceIds) {
                throw OfferRepositoryError.mergeBlockedByExplicitSplit
            }

            // Reconcile distinct-offer personal decisions without silently dropping a conflicting choice.
            try Self.reconcilePersonalFieldsForMerge(
                absorbed: absorbed,
                into: &target,
                resolution: resolution,
                now: now
            )

            target.splitFromIds = Array(Set(target.splitFromIds + absorbed.splitFromIds)).sorted()
            target.splitFromSourceIds = Array(Set(target.splitFromSourceIds + absorbed.splitFromSourceIds)).sorted()
            Self.refreshEntityKeys(on: &target)
            var ignoredBlocked: [String: DiscoveryFieldChange] = [:]
            try Self.absorb(absorbed, into: &target, now: now, blockedUpdates: &ignoredBlocked)
            try target.update(db)

            // 3. Reconcile entitlements.linked_offer_id (B -> A)
            let linkedEntitlements = try EntitlementRecord
                .filter(Column("linked_offer_id") == bId)
                .fetchAll(db)
            for var ent in linkedEntitlements {
                ent.linkedOfferId = aId
                ent.systemUpdatedAt = now
                ent.syncDirty = true
                ent.localRevision += 1
                try ent.update(db)
            }

            // 4. Reconcile participations (B -> A under A's deterministic UUIDv5 scope ID)
            var ckDeletes: [PendingCKDelete] = [PendingCKDelete(recordType: "Offer", recordID: bId)]
            let bParts = try ParticipationRecord
                .filter(Column("offer_id") == bId)
                .fetchAll(db)
            for bPart in bParts {
                let targetPartID = DeterministicUUID.participationID(
                    offerId: aId,
                    periodKey: bPart.periodKey,
                    subjectHoldingId: bPart.subjectHoldingId
                )
                if var existingA = try ParticipationRecord.fetchOne(db, key: targetPartID) {
                    let systemFields = existingA.ckSystemFields
                    existingA = SyncMergeRules.mergeParticipation(local: existingA, remote: bPart)
                    existingA.ckSystemFields = systemFields
                    if target.trackedAt == nil, target.userFieldTimestamps["tracked_at"] != nil {
                        existingA.trackingEnabled = false
                        existingA.reminderLevel = .off
                    }
                    existingA.aiUpdatedAt = now
                    existingA.syncDirty = true
                    existingA.localRevision += 1
                    try existingA.update(db)
                } else {
                    var moved = bPart
                    moved.id = targetPartID
                    moved.offerId = aId
                    moved.ckSystemFields = nil
                    if target.trackedAt == nil, target.userFieldTimestamps["tracked_at"] != nil {
                        moved.trackingEnabled = false
                        moved.reminderLevel = .off
                    }
                    moved.aiUpdatedAt = now
                    moved.syncDirty = true
                    moved.localRevision = 1
                    try moved.insert(db)
                }
                // Re-point any entitlements referencing B's old participation ID
                try db.execute(
                    sql: "UPDATE entitlements SET linked_participation_id = ?, system_updated_at = ?, sync_dirty = 1, local_revision = local_revision + 1 WHERE linked_participation_id = ?",
                    arguments: [targetPartID, now, bPart.id]
                )
                try bPart.delete(db)
                ckDeletes.append(PendingCKDelete(recordType: "Participation", recordID: bPart.id))
            }

            // 5. Hard-delete absorbed offer B and enqueue CloudKit deletions
            try db.execute(sql: "UPDATE discovery_results SET offer_id = ? WHERE offer_id = ?", arguments: [aId, bId])
            try absorbed.delete(db)
            try LocalKVStore.appendPendingCKDeletes(ckDeletes, in: db, now: now)
            return target
        }
    }

    private static func reconcilePersonalFieldsForMerge(
        absorbed: OfferRecord,
        into target: inout OfferRecord,
        resolution: OfferMergeResolution?,
        now: String
    ) throws {
        let aTS = target.userFieldTimestamps
        let bTS = absorbed.userFieldTimestamps
        var mergedTS = aTS
        var conflicts: [OfferMergeConflict] = []

        func choice(for key: String) -> MergeFieldChoice? {
            resolution?.fieldChoices[key]
        }

        func advanceStamp(_ key: String) -> String {
            FieldClock.next(now, after: FieldClock.latest(aTS[key], bTS[key]))
        }

        func reconcileLockedField<T: Equatable>(
            _ key: String,
            _ path: WritableKeyPath<OfferRecord, T>,
            display: (OfferRecord) -> String?
        ) {
            let aLocked = target.isFieldProtected(key)
            let bLocked = absorbed.isFieldProtected(key)
            let unlockKey = "unlock:" + key
            switch (aLocked, bLocked) {
            case (true, true):
                mergedTS.removeValue(forKey: unlockKey)
                if target[keyPath: path] == absorbed[keyPath: path] {
                    mergedTS[key] = FieldClock.latest(aTS[key], bTS[key])
                } else if let picked = choice(for: key) {
                    if picked == .keepAbsorbed { target[keyPath: path] = absorbed[keyPath: path] }
                    mergedTS[key] = advanceStamp(key)
                } else {
                    conflicts.append(OfferMergeConflict(
                        field: key,
                        targetValue: display(target),
                        absorbedValue: display(absorbed)
                    ))
                }
            case (true, false):
                mergedTS.removeValue(forKey: unlockKey)
                mergedTS[key] = aTS[key]
            case (false, true):
                mergedTS.removeValue(forKey: unlockKey)
                target[keyPath: path] = absorbed[keyPath: path]
                mergedTS[key] = advanceStamp(key)
            case (false, false):
                if let latestUnlock = FieldClock.latest(aTS[unlockKey], bTS[unlockKey]) {
                    mergedTS[unlockKey] = latestUnlock
                }
            }
        }

        reconcileLockedField("issuer", \.issuer) { $0.issuer }
        reconcileLockedField("provider_keys_json", \.providerKeysJSON) { $0.providerKeysJSON }
        target.canonicalIssuer = IssuerRegistry.canonicalName(for: target.issuer)
        reconcileLockedField("title", \.title) { $0.title }
        reconcileLockedField("benefit", \.benefit) { $0.benefit }
        reconcileLockedField("category", \.category) { $0.category.rawValue }
        reconcileLockedField("audience", \.audience) { $0.audience.rawValue }
        reconcileLockedField("deadline", \.deadline) { $0.deadline }
        reconcileLockedField("cadence", \.cadence) { $0.cadence }
        reconcileLockedField("path", \.path) { $0.path }

        // User-confirmed planning rules
        if target.planningRules == absorbed.planningRules {
            if let latest = FieldClock.latest(aTS["planning_json"], bTS["planning_json"]) {
                mergedTS["planning_json"] = latest
            }
        } else if target.planningRules != nil && absorbed.planningRules == nil {
            if aTS["planning_json"] != nil || bTS["planning_json"] != nil {
                mergedTS["planning_json"] = advanceStamp("planning_json")
            }
        } else if target.planningRules == nil && absorbed.planningRules != nil {
            target.planningRules = absorbed.planningRules
            mergedTS["planning_json"] = advanceStamp("planning_json")
        } else if let picked = choice(for: "planning_json") {
            if picked == .keepAbsorbed { target.planningRules = absorbed.planningRules }
            mergedTS["planning_json"] = advanceStamp("planning_json")
        } else {
            conflicts.append(OfferMergeConflict(
                field: "planning_json",
                targetValue: target.planningJSON,
                absorbedValue: absorbed.planningJSON
            ))
        }

        // Personal notes: distinct non-empty notes across two offers require explicit resolution
        let aTrim = target.userNotes?.trimmingCharacters(in: .whitespacesAndNewlines)
        let bTrim = absorbed.userNotes?.trimmingCharacters(in: .whitespacesAndNewlines)
        let aHasNote = (aTrim?.isEmpty == false)
        let bHasNote = (bTrim?.isEmpty == false)
        if !aHasNote && !bHasNote {
            if let latest = FieldClock.latest(aTS["user_notes"], bTS["user_notes"]) {
                mergedTS["user_notes"] = latest
            }
        } else if aHasNote && !bHasNote {
            mergedTS["user_notes"] = advanceStamp("user_notes")
        } else if !aHasNote && bHasNote {
            target.userNotes = absorbed.userNotes
            mergedTS["user_notes"] = advanceStamp("user_notes")
        } else if aTrim == bTrim {
            mergedTS["user_notes"] = advanceStamp("user_notes")
        } else {
            let notesChoice: MergeNotesChoice? = resolution?.userNotes ?? choice(for: "user_notes").map {
                $0 == .keepTarget ? .keepTarget : .keepAbsorbed
            }
            switch notesChoice {
            case .keepTarget:
                mergedTS["user_notes"] = advanceStamp("user_notes")
            case .keepAbsorbed:
                target.userNotes = absorbed.userNotes
                mergedTS["user_notes"] = advanceStamp("user_notes")
            case .combine(let separator):
                target.userNotes = "\(aTrim!)\(separator)\(bTrim!)"
                mergedTS["user_notes"] = advanceStamp("user_notes")
            case .custom(let custom):
                target.userNotes = custom
                mergedTS["user_notes"] = advanceStamp("user_notes")
            case nil:
                conflicts.append(OfferMergeConflict(
                    field: "user_notes",
                    targetValue: target.userNotes,
                    absorbedValue: absorbed.userNotes
                ))
            }
        }

        // Fit override
        if target.fitOverride == absorbed.fitOverride {
            if let latest = FieldClock.latest(aTS["fit_override"], bTS["fit_override"]) {
                mergedTS["fit_override"] = latest
            }
        } else if target.fitOverride != nil && absorbed.fitOverride == nil {
            mergedTS["fit_override"] = advanceStamp("fit_override")
        } else if target.fitOverride == nil && absorbed.fitOverride != nil {
            target.fitOverride = absorbed.fitOverride
            mergedTS["fit_override"] = advanceStamp("fit_override")
        } else if let picked = choice(for: "fit_override") {
            if picked == .keepAbsorbed { target.fitOverride = absorbed.fitOverride }
            mergedTS["fit_override"] = advanceStamp("fit_override")
        } else {
            conflicts.append(OfferMergeConflict(
                field: "fit_override",
                targetValue: target.fitOverride?.rawValue,
                absorbedValue: absorbed.fitOverride?.rawValue
            ))
        }

        // Boolean user decisions: favorite & dismissal
        func reconcileBoolDecision(_ key: String, _ path: WritableKeyPath<OfferRecord, Bool>) {
            if target[keyPath: path] == absorbed[keyPath: path] {
                if let latest = FieldClock.latest(aTS[key], bTS[key]) {
                    mergedTS[key] = latest
                }
            } else if aTS[key] != nil && bTS[key] != nil {
                if let picked = choice(for: key) {
                    if picked == .keepAbsorbed { target[keyPath: path] = absorbed[keyPath: path] }
                    mergedTS[key] = advanceStamp(key)
                } else {
                    conflicts.append(OfferMergeConflict(
                        field: key,
                        targetValue: String(target[keyPath: path]),
                        absorbedValue: String(absorbed[keyPath: path])
                    ))
                }
            } else {
                // Non-conflicting: preserve explicit true from whichever offer carried it.
                target[keyPath: path] = true
                mergedTS[key] = advanceStamp(key)
            }
        }
        reconcileBoolDecision("is_favorite", \.isFavorite)
        reconcileBoolDecision("is_dismissed", \.isDismissed)

        // Tracking state
        if target.trackedAt == absorbed.trackedAt {
            if let latest = FieldClock.latest(aTS["tracked_at"], bTS["tracked_at"]) {
                mergedTS["tracked_at"] = latest
            }
        } else if let aTracked = target.trackedAt, let bTracked = absorbed.trackedAt {
            target.trackedAt = FieldClock.earliest(aTracked, bTracked)
            mergedTS["tracked_at"] = advanceStamp("tracked_at")
        } else {
            let nilSideStopped = (target.trackedAt == nil && aTS["tracked_at"] != nil)
                || (absorbed.trackedAt == nil && bTS["tracked_at"] != nil)
            if nilSideStopped {
                if let picked = choice(for: "tracked_at") {
                    if picked == .keepAbsorbed { target.trackedAt = absorbed.trackedAt }
                    mergedTS["tracked_at"] = advanceStamp("tracked_at")
                } else {
                    conflicts.append(OfferMergeConflict(
                        field: "tracked_at",
                        targetValue: target.trackedAt,
                        absorbedValue: absorbed.trackedAt
                    ))
                }
            } else {
                target.trackedAt = target.trackedAt ?? absorbed.trackedAt
                mergedTS["tracked_at"] = advanceStamp("tracked_at")
            }
        }

        if !conflicts.isEmpty {
            throw OfferRepositoryError.mergePersonalFieldConflict(conflicts.sorted { $0.field < $1.field })
        }
        target.userFieldTimestamps = mergedTS
    }

    private static func absorb(
        _ absorbed: OfferRecord,
        into target: inout OfferRecord,
        now: String,
        blockedUpdates: inout [String: DiscoveryFieldChange]
    ) throws {
        // Honor explicit user splits
        if target.splitFromIds.contains(absorbed.id) || absorbed.splitFromIds.contains(target.id) {
            throw OfferRepositoryError.mergeBlockedByExplicitSplit
        }
        let targetBlockedSources = Set(target.splitFromSourceIds)
        if !targetBlockedSources.isDisjoint(with: absorbed.sourceIds)
            || !Set(absorbed.splitFromSourceIds).isDisjoint(with: target.sourceIds) {
            throw OfferRepositoryError.mergeBlockedByExplicitSplit
        }

        let targetLatestOfficial = latestOfficialTimestamp(in: target.evidence)
        let absorbedLatestOfficial = latestOfficialTimestamp(in: absorbed.evidence)
        let targetHasOfficial = targetLatestOfficial != nil
        let absorbedHasOfficial = absorbedLatestOfficial != nil
        let targetIsCommunityOnly = !target.evidence.isEmpty && target.evidence.allSatisfy { $0.kind == .community }
        let targetIsPersonalOnly = !target.evidence.isEmpty && target.evidence.allSatisfy { $0.kind == .personal }
        let absorbedIsCommunityOnly = !absorbedHasOfficial && absorbed.evidence.contains { $0.kind == .community }

        // Community-only reports stay traceable in evidence/entries/attachments
        // without filling or overwriting official or personal-stub terms.
        let allowTermPromotion = !absorbedIsCommunityOnly || targetIsCommunityOnly
        let upgradeNonOfficial = absorbedHasOfficial && !targetHasOfficial
        let newerOfficialAmendment: Bool = {
            guard let incoming = absorbedLatestOfficial, let existing = targetLatestOfficial else { return false }
            return FieldClock.key(incoming) > FieldClock.key(existing)
        }()
        let preferAbsorbedOfficial = upgradeNonOfficial || newerOfficialAmendment

        // 1. Absorb arrays via deterministic set union
        target.evidence = SyncMergeRules.mergeEvidence(target.evidence, absorbed.evidence)
        target.entries = EntryNormalizer.mergeAndSort(target.entries + absorbed.entries)
        target.attachments = SyncMergeRules.mergeAttachments(target.attachments, absorbed.attachments)
        target.sourceIds = Array(Set(target.sourceIds + absorbed.sourceIds)).sorted()
        target.entityKeys = Array(Set(target.entityKeys + absorbed.entityKeys)).sorted()
        if allowTermPromotion, !target.isFieldProtected("provider_keys_json"), !absorbed.providerKeys.isEmpty {
            target.providerKeys = target.providerKeys + absorbed.providerKeys
        }

        // 2. Promote richer non-user-locked display fields (filling missing terms, upgrading
        //    community/personal-stub cards with official evidence, or applying newer official amendments)
        if allowTermPromotion {
            func promoteOptional(_ key: String, _ path: WritableKeyPath<OfferRecord, String?>) {
                guard let value = absorbed[keyPath: path], !value.isEmpty else { return }
                let existing = target[keyPath: path]
                guard existing == nil || preferAbsorbedOfficial else { return }
                if target.isFieldProtected(key) {
                    if existing != value {
                        blockedUpdates[key] = DiscoveryFieldChange(
                            field: key,
                            previous: existing,
                            proposed: value,
                            blockedByUserLock: true
                        )
                    }
                    return
                }
                target[keyPath: path] = value
            }
            promoteOptional("deadline", \.deadline)
            promoteOptional("cadence", \.cadence)
            promoteOptional("path", \.path)

            if preferAbsorbedOfficial, !absorbed.benefit.isEmpty {
                if target.isFieldProtected("benefit") {
                    if target.benefit != absorbed.benefit {
                        blockedUpdates["benefit"] = DiscoveryFieldChange(
                            field: "benefit",
                            previous: target.benefit,
                            proposed: absorbed.benefit,
                            blockedByUserLock: true
                        )
                    }
                } else {
                    target.benefit = absorbed.benefit
                }
            }

            if absorbed.audience != .unknown, target.audience == .unknown || preferAbsorbedOfficial {
                if target.isFieldProtected("audience") {
                    if target.audience != absorbed.audience {
                        blockedUpdates["audience"] = DiscoveryFieldChange(
                            field: "audience",
                            previous: target.audience.rawValue,
                            proposed: absorbed.audience.rawValue,
                            blockedByUserLock: true
                        )
                    }
                } else {
                    target.audience = absorbed.audience
                }
            }

            if targetIsPersonalOnly && absorbedHasOfficial {
                if target.isFieldProtected("category") {
                    if target.category != absorbed.category {
                        blockedUpdates["category"] = DiscoveryFieldChange(
                            field: "category",
                            previous: target.category.rawValue,
                            proposed: absorbed.category.rawValue,
                            blockedByUserLock: true
                        )
                    }
                } else {
                    target.category = absorbed.category
                }
                if !absorbed.title.isEmpty, !target.isFieldProtected("title") {
                    target.title = absorbed.title
                }
            }

            if let incomingFit = absorbed.fitPredicate, target.fitPredicate == nil || preferAbsorbedOfficial {
                target.fitPredicate = incomingFit
            }

            Self.refreshEntityKeys(on: &target)
        }

        target.publishedAt = FieldClock.earliest(target.publishedAt, absorbed.publishedAt)

        target.aiUpdatedAt = now
        target.syncDirty = true
        target.localRevision += 1
    }

    private static func latestOfficialTimestamp(in evidence: [OfferEvidence]) -> String? {
        evidence
            .filter { $0.kind == .official }
            .map(\.observedAt)
            .reduce(nil as String?) { current, next in
                FieldClock.latest(current, next)
            }
    }

    private static func refreshEntityKeys(on offer: inout OfferRecord) {
        let currentKeys = IssuerRegistry.extractEntityKeys(
            issuer: offer.issuer,
            title: offer.title,
            text: "\(offer.benefit) \(offer.path ?? "")"
        )
        offer.entityKeys = Array(Set(offer.entityKeys + currentKeys + offer.providerKeys)).sorted()
    }

    private static func discoveryResultID(sourceID: String, card: DiscoverCard) -> String {
        let keyParts = [
            sourceID,
            canonicalIssuerIdentity(card.issuer),
            normalizeIdentityText(card.title),
            normalizeIdentityText(card.benefit),
            card.category.rawValue,
            card.audience.rawValue,
            normalizeIdentityText(card.cadence),
            normalizeIdentityText(card.deadline),
            normalizeIdentityText(card.path),
        ]
        return DeterministicUUID.make(name: "discovery:" + CoreJSON.encode(keyParts))
    }

    private static func canonicalIssuerIdentity(_ rawIssuer: String) -> String {
        if let known = IssuerRegistry.matchKnownIssuer(rawIssuer: rawIssuer) {
            return known.key
        }
        let normalized = normalizeIdentityText(rawIssuer)
        if let known = IssuerRegistry.matchKnownIssuer(rawIssuer: normalized) {
            return known.key
        }
        return normalized
    }

    /// Normalizes superficial punctuation, whitespace, case, and full-width character variants
    /// without collapsing distinct numbers, decimal points, percentages, or currency symbols.
    private static func normalizeIdentityText(_ raw: String?) -> String {
        guard let raw else { return "" }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let folded = trimmed.precomposedStringWithCompatibilityMapping.lowercased()
        let scalars = Array(folded.unicodeScalars)
        var kept: [Unicode.Scalar] = []
        kept.reserveCapacity(scalars.count)
        for idx in scalars.indices {
            let scalar = scalars[idx]
            if CharacterSet.alphanumerics.contains(scalar)
                || scalar == "%" || scalar == "‰"
                || scalar.properties.generalCategory == .currencySymbol {
                kept.append(scalar)
            } else if scalar == ".",
                      idx > 0, idx + 1 < scalars.count,
                      CharacterSet.decimalDigits.contains(scalars[idx - 1]),
                      CharacterSet.decimalDigits.contains(scalars[idx + 1]) {
                kept.append(scalar)
            }
        }
        return kept.isEmpty ? folded : String(String.UnicodeScalarView(kept))
    }

    /// Reconnects an unmatched discovery card to a receipt-created personal stub with the exact
    /// same canonical issuer and trimmed title, without absorbing genuinely distinct offers.
    private static func matchingPersonalReceiptStub(
        for card: DiscoverCard,
        sourceID: String,
        in db: Database
    ) throws -> OfferRecord? {
        let issuerKey = IssuerRegistry.canonicalKey(for: card.issuer)
        let trimmedTitle = card.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !issuerKey.isEmpty, !trimmedTitle.isEmpty else { return nil }
        let stubID = DeterministicUUID.make(name: "receipt-offer:" + issuerKey + ":" + trimmedTitle)
        guard let saved = try OfferRecord.fetchOne(db, key: stubID),
              saved.deletedAt == nil,
              !saved.evidence.isEmpty,
              saved.evidence.allSatisfy({ $0.kind == .personal }),
              IssuerRegistry.canonicalKey(for: saved.issuer) == issuerKey,
              saved.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == trimmedTitle,
              !saved.splitFromSourceIds.contains(sourceID) else {
            return nil
        }
        return saved
    }

    private static func computeTermChanges(
        previous: OfferRecord,
        proposed: OfferRecord,
        blocked: [String: DiscoveryFieldChange]
    ) -> [DiscoveryFieldChange] {
        var result: [DiscoveryFieldChange] = []
        var seenFields: Set<String> = []

        func record(_ field: String, _ old: String?, _ new: String?) {
            if old != new {
                result.append(DiscoveryFieldChange(field: field, previous: old, proposed: new, blockedByUserLock: false))
                seenFields.insert(field)
            }
        }

        record("title", previous.title, proposed.title)
        record("benefit", previous.benefit, proposed.benefit)
        record("category", previous.category.rawValue, proposed.category.rawValue)
        record("audience", previous.audience == .unknown ? nil : previous.audience.rawValue,
               proposed.audience == .unknown ? nil : proposed.audience.rawValue)
        record("deadline", previous.deadline, proposed.deadline)
        record("cadence", previous.cadence, proposed.cadence)
        record("path", previous.path, proposed.path)
        record("fit_json", previous.fitJSON, proposed.fitJSON)

        for key in blocked.keys.sorted() where !seenFields.contains(key) {
            if let item = blocked[key] {
                result.append(item)
            }
        }
        return result
    }

    /// Splits selected `sourceIds` out of Offer A into a brand-new independent Offer C,
    /// recording mutual `split_from_ids_json` and `split_from_source_ids_json` so Match/reanalysis never re-merge them.
    @discardableResult
    public func splitEvidence(
        from offerId: String,
        sourceIds splitSourceIds: Set<String>,
        newTitle: String? = nil,
        newBenefit: String? = nil,
        now: String = ISO8601Timestamp.string()
    ) throws -> (remaining: OfferRecord, splitOff: OfferRecord) {
        guard !splitSourceIds.isEmpty else {
            throw OfferRepositoryError.noEvidenceSelectedForSplit
        }

        return try db.write { db in
            var original = try Self.activeOffer(offerId, in: db)

            let extractedEvidence = original.evidence.filter { splitSourceIds.contains($0.sourceId) }
            guard !extractedEvidence.isEmpty, Set(extractedEvidence.map(\.sourceId)) == splitSourceIds else {
                throw OfferRepositoryError.noEvidenceSelectedForSplit
            }
            let remainingEvidence = original.evidence.filter { !splitSourceIds.contains($0.sourceId) }
            let entries = original.entries
            let extractedEntries = entries.compactMap { $0.keepingSources(splitSourceIds) }
            let remainingEntries = entries.compactMap { $0.removingSources(splitSourceIds) }
            let extractedAttachments = original.attachments.compactMap { ref in
                ref.sourceIDs.isEmpty ? nil : ref.attributed(to: ref.sourceIDs.intersection(splitSourceIds))
            }
            let remainingAttachments = original.attachments.compactMap { $0.attributed(to: $0.sourceIDs.subtracting(splitSourceIds)) }

            let newOfferID = UUID().uuidString
            let splitOffer = OfferRecord(
                id: newOfferID,
                issuer: original.issuer,
                canonicalIssuer: original.canonicalIssuer,
                entityKeys: original.entityKeys,
                providerKeys: original.providerKeys,
                title: newTitle ?? original.title,
                benefit: newBenefit ?? (extractedEvidence.first?.note ?? original.benefit),
                category: original.category,
                audience: original.audience,
                cadence: original.cadence,
                deadline: original.deadline,
                path: original.path,
                entries: EntryNormalizer.mergeAndSort(extractedEntries),
                attachments: SyncMergeRules.mergeAttachments(extractedAttachments, []),
                evidence: extractedEvidence,
                splitFromIds: [original.id],
                splitFromSourceIds: original.sourceIds.filter { !splitSourceIds.contains($0) },
                sourceIds: Array(splitSourceIds).sorted(),
                publishedAt: FieldClock.earliest(extractedEvidence.map(\.observedAt)) ?? now,
                syncDirty: true,
                localRevision: 1,
                createdAt: now,
                aiUpdatedAt: now
            )
            try splitOffer.insert(db)
            for sourceID in splitSourceIds {
                try db.execute(sql: "UPDATE discovery_results SET offer_id = ? WHERE offer_id = ? AND source_id = ?",
                               arguments: [newOfferID, offerId, sourceID])
            }

            original.evidence = remainingEvidence
            original.entries = EntryNormalizer.mergeAndSort(remainingEntries)
            original.attachments = SyncMergeRules.mergeAttachments(remainingAttachments, [])
            original.sourceIds = original.sourceIds.filter { !splitSourceIds.contains($0) }
            original.splitFromIds = Array(Set(original.splitFromIds + [newOfferID])).sorted()
            original.splitFromSourceIds = Array(Set(original.splitFromSourceIds + Array(splitSourceIds))).sorted()
            original.syncDirty = true
            original.localRevision += 1
            try original.update(db)

            return (original, splitOffer)
        }
    }

    // MARK: - Trash, Restore, Purge & In-Memory Toast Undo

    @discardableResult
    public func softDeleteOffer(
        offerId: String,
        now: String = ISO8601Timestamp.string(),
        undoTTLSeconds: TimeInterval = 8
    ) throws -> OfferDeletionUndo {
        try db.write { db in
            var offer = try Self.activeOffer(offerId, in: db)
            offer.deletedAt = now
            var ts = offer.userFieldTimestamps
            let stamp = FieldClock.next(now, after: ts["deleted_at"])
            ts["deleted_at"] = stamp
            offer.userFieldTimestamps = ts
            offer.syncDirty = true
            offer.localRevision += 1
            try offer.update(db)
            return OfferDeletionUndo(offerID: offerId, expiresAt: Date().addingTimeInterval(undoTTLSeconds),
                                     deletionStamp: stamp, scope: undoScope)
        }
    }

    public func performUndo(_ token: OfferDeletionUndo) throws {
        guard token.scope == undoScope, token.expiresAt > Date() else { throw OfferRepositoryError.undoExpiredOrUnknown }
        _ = try restoreOffer(offerId: token.offerID, expectedDeletion: token.deletionStamp, now: ISO8601Timestamp.string())
    }

    @discardableResult
    public func restoreOffer(offerId: String, now: String = ISO8601Timestamp.string()) throws -> OfferRecord {
        try restoreOffer(offerId: offerId, expectedDeletion: nil, now: now)
    }

    private func restoreOffer(offerId: String, expectedDeletion: String?, now: String) throws -> OfferRecord {
        try db.write { db in
            guard var offer = try OfferRecord.fetchOne(db, key: offerId) else {
                throw OfferRepositoryError.offerNotFound(offerId)
            }
            if let expectedDeletion, expectedDeletion != offer.userFieldTimestamps["deleted_at"] {
                throw WriteConflict.stale("deleted_at")
            }
            guard offer.deletedAt != nil else { throw WriteConflict.inactive }
            offer.deletedAt = nil
            var ts = offer.userFieldTimestamps
            ts["deleted_at"] = FieldClock.next(now, after: ts["deleted_at"])
            offer.userFieldTimestamps = ts
            offer.syncDirty = true
            offer.localRevision += 1
            try offer.update(db)
            return offer
        }
    }

    /// Hard-deletes trash offers at or before the supplied retention cutoff,
    /// cascading deletion to linked `participations` while strictly preserving independent owned `entitlements` (Q1/B6).
    @discardableResult
    public func purgeExpiredTrash(olderThan cutoffDate: Date, now: String = ISO8601Timestamp.string()) throws -> Int {
        let cutoffISO = ISO8601Timestamp.string(from: cutoffDate)
        return try db.write { db in
            let expiredOffers = try OfferRecord
                .filter(sql: "deleted_at IS NOT NULL AND julianday(deleted_at) <= julianday(?)", arguments: [cutoffISO])
                .fetchAll(db)
            guard !expiredOffers.isEmpty else { return 0 }

            var deletes: [PendingCKDelete] = []
            for offer in expiredOffers {
                let parts = try ParticipationRecord
                    .filter(Column("offer_id") == offer.id)
                    .fetchAll(db)
                for part in parts {
                    try part.delete(db)
                    deletes.append(PendingCKDelete(recordType: "Participation", recordID: part.id))
                }
                // Independent owned entitlements are NEVER cascade-deleted (only leave linked_offer_id tolerant / intact).
                try offer.delete(db)
                deletes.append(PendingCKDelete(recordType: "Offer", recordID: offer.id))
            }
            try LocalKVStore.appendPendingCKDeletes(deletes, in: db, now: now)
            return expiredOffers.count
        }
    }
}

extension OfferRecord {
    /// Ignore delivery bookkeeping and independent personal actions while a match is in flight.
    func canStillAbsorb(matched base: OfferRecord) -> Bool {
        let current = userFieldTimestamps, previous = base.userFieldTimestamps
        // A lock can change the proposed result without changing the text being reviewed.
        guard ["benefit", "deadline", "cadence", "path", "audience", "category", "provider_keys_json"].allSatisfy({
            current[$0] == previous[$0] && current["unlock:" + $0] == previous["unlock:" + $0]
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
