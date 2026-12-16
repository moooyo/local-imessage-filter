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

public enum OfferRepositoryError: Error, Equatable, Sendable {
    case offerNotFound(String)
    case cannotMergeSameOffer
    case mergeBlockedByExplicitSplit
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
                .order(Column("published_at").desc)
                .fetchAll(db)
        }
    }

    public func fetchTrashOffers() throws -> [OfferRecord] {
        try db.read { db in
            try OfferRecord
                .filter(Column("deleted_at") != nil)
                .order(Column("deleted_at").desc)
                .fetchAll(db)
        }
    }

    // MARK: - Discovery & AI Enrichment

    /// A plan is transient: inference, matching and attachment work never hold the writer.
    public struct DiscoveryPlan: Sendable {
        let card: DiscoverCard
        let target: OfferRecord?
        let fit: FitPredicate?

        public init(card: DiscoverCard, target: OfferRecord?, fit: FitPredicate?) {
            self.card = card
            self.target = target
            self.fit = fit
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
            id: DeterministicUUID.make(name: "discovery:" + CoreJSON.encode([source.id, CoreJSON.encode(card)])),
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
        fileprivate var newResultIDs: [String] = []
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
        var positions: [String: Int] = [:]
        var applied: Set<String> = []
        for plan in plans {
            var draft = discoveryDraft(plan.card, source: current, entries: entries, attachments: attachments, now: now)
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
            if owner != nil { try Self.absorb(draft, into: &changes[index].proposed, now: now) }
            if result == nil { changes[index].newResultIDs.append(resultID) }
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
    @discardableResult
    public func mergeOffers(
        sourceOfferId bId: String,
        into aId: String,
        now: String = ISO8601Timestamp.string()
    ) throws -> OfferRecord {
        guard bId != aId else { throw OfferRepositoryError.cannotMergeSameOffer }

        return try db.write { db in
            var target = try Self.activeOffer(aId, in: db)
            let absorbed = try Self.activeOffer(bId, in: db)

            // This is an explicit merge of distinct IDs, not a replay of an AI draft.
            let reconciled = SyncMergeRules.mergeOffer(local: target, remote: absorbed)
            // Never replace unstamped terms just because the other card was extracted later.
            // Carry explicit field decisions, including an unlock on a previously protected field.
            func carry<T>(_ key: String, _ path: WritableKeyPath<OfferRecord, T>) {
                if reconciled.isFieldProtected(key) { target[keyPath: path] = reconciled[keyPath: path] }
            }
            carry("issuer", \.issuer)
            carry("provider_keys_json", \.providerKeysJSON)
            target.canonicalIssuer = IssuerRegistry.canonicalName(for: target.issuer)
            carry("title", \.title)
            carry("benefit", \.benefit)
            carry("category", \.category)
            carry("audience", \.audience)
            carry("deadline", \.deadline)
            carry("cadence", \.cadence)
            carry("path", \.path)
            target.trackedAt = reconciled.trackedAt
            target.isFavorite = reconciled.isFavorite
            target.userNotes = reconciled.userNotes
            target.isDismissed = reconciled.isDismissed
            target.fitOverride = reconciled.fitOverride
            target.planningJSON = reconciled.planningJSON
            target.userFieldTimestamps = reconciled.userFieldTimestamps
            target.splitFromIds = reconciled.splitFromIds
            target.splitFromSourceIds = reconciled.splitFromSourceIds
            try Self.absorb(absorbed, into: &target, now: now)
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

    private static func absorb(_ absorbed: OfferRecord, into target: inout OfferRecord, now: String) throws {
        // Honor explicit user splits
        if target.splitFromIds.contains(absorbed.id) || absorbed.splitFromIds.contains(target.id) {
            throw OfferRepositoryError.mergeBlockedByExplicitSplit
        }
        let targetBlockedSources = Set(target.splitFromSourceIds)
        if !targetBlockedSources.isDisjoint(with: absorbed.sourceIds)
            || !Set(absorbed.splitFromSourceIds).isDisjoint(with: target.sourceIds) {
            throw OfferRepositoryError.mergeBlockedByExplicitSplit
        }

        let absorbedHasOfficial = absorbed.evidence.contains { $0.kind == .official }
        let targetHasOfficial = target.evidence.contains { $0.kind == .official }
        let preferAbsorbed = absorbedHasOfficial && !targetHasOfficial

        // 1. Absorb arrays via deterministic set union
        target.evidence = SyncMergeRules.mergeEvidence(target.evidence, absorbed.evidence)
        target.entries = EntryNormalizer.mergeAndSort(target.entries + absorbed.entries)
        target.attachments = SyncMergeRules.mergeAttachments(target.attachments, absorbed.attachments)
        target.sourceIds = Array(Set(target.sourceIds + absorbed.sourceIds)).sorted()
        target.entityKeys = Array(Set(target.entityKeys + absorbed.entityKeys)).sorted()
        if !target.isFieldProtected("provider_keys_json"), !absorbed.providerKeys.isEmpty {
            target.providerKeys = target.providerKeys + absorbed.providerKeys
        }

        // 2. Promote richer non-user-locked display fields (e.g., filling missing deadline/cadence/path,
        //    or upgrading informal community card with official evidence)
        func promote(_ key: String, _ path: WritableKeyPath<OfferRecord, String?>) {
            guard !target.isFieldProtected(key), let value = absorbed[keyPath: path],
                  target[keyPath: path] == nil || preferAbsorbed else { return }
            target[keyPath: path] = value
        }
        promote("deadline", \.deadline)
        promote("cadence", \.cadence)
        promote("path", \.path)
        if !target.isFieldProtected("benefit"), preferAbsorbed, !absorbed.benefit.isEmpty {
            target.benefit = absorbed.benefit
        }
        if target.fitPredicate == nil || (preferAbsorbed && absorbed.fitPredicate != nil) {
            target.fitPredicate = absorbed.fitPredicate
        }
        target.publishedAt = FieldClock.earliest(target.publishedAt, absorbed.publishedAt)

        target.aiUpdatedAt = now
        target.syncDirty = true
        target.localRevision += 1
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

private extension OfferRecord {
    /// Ignore delivery bookkeeping and independent personal actions while a match is in flight.
    func canStillAbsorb(matched base: OfferRecord) -> Bool {
        let current = userFieldTimestamps, previous = base.userFieldTimestamps
        // A lock can change the proposed result without changing the text being reviewed.
        guard ["benefit", "deadline", "cadence", "path"].allSatisfy({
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
