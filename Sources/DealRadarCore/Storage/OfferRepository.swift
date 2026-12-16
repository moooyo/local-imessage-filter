import Foundation
import GRDB

// MARK: - Short-Lived In-Memory Toast Undo

public struct UndoToken: Equatable, Hashable, Sendable {
    public let id: String
    public let label: String
    public let expiresAt: Date

    public init(id: String = UUID().uuidString, label: String, expiresAt: Date) {
        self.id = id
        self.label = label
        self.expiresAt = expiresAt
    }
}

public struct OfferFieldPatch: Sendable {
    public var issuer: String?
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
public final class OfferRepository: @unchecked Sendable {
    private let db: any DatabaseWriter
    private let undoLock = NSLock()
    private var undoActions: [String: (expiresAt: Date, rollback: @Sendable () throws -> Void)] = [:]

    public init(container: DatabaseContainer) {
        self.db = container.writer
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
            attachments: deduplicateAttachments(attachments),
            evidence: [initialEvidence],
            sourceIds: [source.id],
            publishedAt: source.receivedAt,
            syncDirty: true,
            localRevision: 1,
            createdAt: now,
            aiUpdatedAt: now
        )
    }

    /// The immutable source revision is the unit of retry, not the model's output order.
    public func commitDiscovery(
        _ plans: [DiscoveryPlan], source: SourceRecord, entries: [OfferEntry], attachments: [AttachmentRef],
        now: String = ISO8601Timestamp.string()
    ) throws -> (created: [String], merged: [String]) {
        try db.write { db in
            guard var current = try SourceRecord.fetchOne(db, key: source.id) else {
                throw SourceRepositoryError.sourceNotFound(source.id)
            }
            guard current.revision == source.revision else { throw WriteConflict.stale("source") }
            if current.discoverStatus == .done { return ([], []) }
            guard current.discoverStatus == .pending else { throw WriteConflict.stale("discovery") }
            // Resolve every owner against the same pre-write snapshot. Multiple cards may
            // legitimately contribute evidence to one target within this transaction.
            var work: [(draft: OfferRecord, owner: String?, known: Bool)] = []
            var applied: Set<String> = []
            for plan in plans {
                var draft = discoveryDraft(plan.card, source: current, entries: entries, attachments: attachments, now: now)
                guard applied.insert(draft.id).inserted else { continue }
                draft.fitPredicate = plan.fit
                if let result = try Row.fetchOne(db, sql: "SELECT offer_id FROM discovery_results WHERE result_id = ?",
                                                arguments: [draft.id]) {
                    // Deletion retires only this output. A later model guess cannot redirect it.
                    guard let owner: String = result["offer_id"],
                          let saved = try OfferRecord.fetchOne(db, key: owner), saved.deletedAt == nil else { continue }
                    work.append((draft, owner, true))
                } else {
                    if let target = plan.target {
                        guard let latest = try OfferRecord.fetchOne(db, key: target.id),
                              latest.canStillAbsorb(matched: target) else { throw WriteConflict.stale("match") }
                    }
                    work.append((draft, plan.target?.id, false))
                }
            }
            var created: [String] = [], merged: [String] = []
            for (draft, owner, known) in work {
                if let owner {
                    var contribution = draft
                    // On replay, the material belongs to the post-split owner, not the old draft ID.
                    if known { contribution.id = owner }
                    try absorbDiscovery(contribution, into: owner, in: db, now: now)
                    merged.append(owner)
                } else {
                    try draft.insert(db)
                    created.append(draft.id)
                }
                if !known {
                    try db.execute(sql: "INSERT INTO discovery_results(result_id, source_id, offer_id) VALUES (?, ?, ?)",
                                   arguments: [draft.id, current.id, owner ?? draft.id])
                }
            }
            if !work.isEmpty { try LocalKVStore.queueAssets(attachments, in: db, now: now) }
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
            rec.entries = EntryNormalizer.mergeAndSort(rec.entries)
            rec.attachments = deduplicateAttachments(rec.attachments)
            rec.syncDirty = true
            rec.localRevision = max(1, rec.localRevision)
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
            guard var offer = try OfferRecord.fetchOne(db, key: offerId) else {
                throw OfferRepositoryError.offerNotFound(offerId)
            }
            let incoming = newEvidence.map(\.sourceId) + newEntries.compactMap(\.sourceId) + newAttachments.flatMap(\.sourceIDs)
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
                offer.attachments = deduplicateAttachments(offer.attachments + newAttachments)
            }
            if !newEvidence.isEmpty {
                offer.evidence = mergeEvidence(offer.evidence, newEvidence)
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
            guard var offer = try OfferRecord.fetchOne(db, key: offerId) else {
                throw OfferRepositoryError.offerNotFound(offerId)
            }
            guard offer.deletedAt == nil else { throw WriteConflict.inactive }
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
            guard var offer = try OfferRecord.fetchOne(db, key: offerId) else {
                throw OfferRepositoryError.offerNotFound(offerId)
            }
            var ts = offer.userFieldTimestamps
            guard offer.deletedAt == nil, base.id == offer.id,
                  let expected = base.userFieldTimestamps[fieldKey], expected == ts[fieldKey] else {
                throw WriteConflict.stale(fieldKey)
            }
            guard ["issuer", "title", "benefit", "category", "audience", "cadence", "deadline", "path", "planning_json"].contains(fieldKey),
                  let lock = ts.removeValue(forKey: fieldKey) else { return offer }
            ts["unlock:" + fieldKey] = FieldClock.next(now, after: lock)
            offer.userFieldTimestamps = ts
            offer.syncDirty = true
            offer.localRevision += 1
            try offer.update(db)
            return offer
        }
    }

    @discardableResult
    public func updateUserNotes(offerId: String, notes: String?, basedOn base: OfferRecord, now: String = ISO8601Timestamp.string()) throws -> OfferRecord {
        try db.write { db in
            guard var offer = try OfferRecord.fetchOne(db, key: offerId) else {
                throw OfferRepositoryError.offerNotFound(offerId)
            }
            guard offer.deletedAt == nil else { throw WriteConflict.inactive }
            guard base.id == offer.id, base.userNotes == offer.userNotes else { throw WriteConflict.stale("user_notes") }
            offer.userNotes = notes
            var ts = offer.userFieldTimestamps
            ts["user_notes"] = FieldClock.next(now, after: ts["user_notes"])
            offer.userFieldTimestamps = ts
            offer.syncDirty = true
            offer.localRevision += 1
            try offer.update(db)
            return offer
        }
    }

    @discardableResult
    public func saveOnDemandSummary(offerId: String, markdown: String, now: String = ISO8601Timestamp.string()) throws -> OfferRecord {
        try db.write { db in
            guard var offer = try OfferRecord.fetchOne(db, key: offerId) else {
                throw OfferRepositoryError.offerNotFound(offerId)
            }
            offer.aiSummaryMarkdown = markdown
            offer.aiUpdatedAt = now
            offer.syncDirty = true
            offer.localRevision += 1
            try offer.update(db)
            return offer
        }
    }

    @discardableResult
    public func setFollowOverride(offerId: String, override: FollowOverride?, now: String = ISO8601Timestamp.string()) throws -> OfferRecord {
        try db.write { db in
            guard var offer = try OfferRecord.fetchOne(db, key: offerId) else {
                throw OfferRepositoryError.offerNotFound(offerId)
            }
            offer.followOverride = override
            var ts = offer.userFieldTimestamps
            ts["follow_override"] = FieldClock.next(now, after: ts["follow_override"])
            offer.userFieldTimestamps = ts
            offer.syncDirty = true
            offer.localRevision += 1
            try offer.update(db)
            return offer
        }
    }

    @discardableResult
    public func setFitOverride(offerId: String, override: FitOverride?, now: String = ISO8601Timestamp.string()) throws -> OfferRecord {
        try db.write { db in
            guard var offer = try OfferRecord.fetchOne(db, key: offerId) else {
                throw OfferRepositoryError.offerNotFound(offerId)
            }
            offer.fitOverride = override
            var ts = offer.userFieldTimestamps
            ts["fit_override"] = FieldClock.next(now, after: ts["fit_override"])
            offer.userFieldTimestamps = ts
            offer.syncDirty = true
            offer.localRevision += 1
            try offer.update(db)
            return offer
        }
    }

    @discardableResult
    public func setFavorite(offerId: String, isFavorite: Bool, now: String = ISO8601Timestamp.string()) throws -> OfferRecord {
        try db.write { db in
            guard var offer = try OfferRecord.fetchOne(db, key: offerId) else {
                throw OfferRepositoryError.offerNotFound(offerId)
            }
            offer.isFavorite = isFavorite
            var ts = offer.userFieldTimestamps
            ts["is_favorite"] = FieldClock.next(now, after: ts["is_favorite"])
            offer.userFieldTimestamps = ts
            offer.syncDirty = true
            offer.localRevision += 1
            try offer.update(db)
            return offer
        }
    }

    @discardableResult
    public func attachMedia(offerId: String, attachment: AttachmentRef, queueRemoteUpload: Bool = false, now: String = ISO8601Timestamp.string()) throws -> OfferRecord {
        try db.write { db in
            guard var offer = try OfferRecord.fetchOne(db, key: offerId) else {
                throw OfferRepositoryError.offerNotFound(offerId)
            }
            offer.attachments = deduplicateAttachments(offer.attachments + [attachment])
            offer.syncDirty = true
            offer.localRevision += 1
            try offer.update(db)

            if queueRemoteUpload { try LocalKVStore.queueAssets([attachment], in: db, now: now) }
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
            guard var target = try OfferRecord.fetchOne(db, key: aId) else {
                throw OfferRepositoryError.offerNotFound(aId)
            }
            guard let absorbed = try OfferRecord.fetchOne(db, key: bId) else {
                throw OfferRepositoryError.offerNotFound(bId)
            }

            // This is an explicit merge of distinct IDs, not a replay of an AI draft.
            let reconciled = SyncMergeRules.mergeOffer(local: target, remote: absorbed)
            // Never replace unstamped terms just because the other card was extracted later.
            // Carry explicit field decisions, including an unlock on a previously protected field.
            func carry<T>(_ key: String, _ path: WritableKeyPath<OfferRecord, T>) {
                if reconciled.isFieldProtected(key) { target[keyPath: path] = reconciled[keyPath: path] }
            }
            carry("issuer", \.issuer)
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
            target.followOverride = reconciled.followOverride
            target.fitOverride = reconciled.fitOverride
            target.planningJSON = reconciled.planningJSON
            target.userFieldTimestamps = reconciled.userFieldTimestamps
            target.splitFromIds = reconciled.splitFromIds
            target.splitFromSourceIds = reconciled.splitFromSourceIds
            try absorb(absorbed, into: &target, in: db, now: now)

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

    private func absorbDiscovery(_ draft: OfferRecord, into id: String, in db: Database, now: String) throws {
        guard var target = try OfferRecord.fetchOne(db, key: id), target.deletedAt == nil else {
            throw OfferRepositoryError.offerNotFound(id)
        }
        try absorb(draft, into: &target, in: db, now: now)
    }

    private func absorb(_ absorbed: OfferRecord, into target: inout OfferRecord, in db: Database, now: String) throws {
        guard target.deletedAt == nil, absorbed.deletedAt == nil else { throw WriteConflict.inactive }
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
        target.evidence = mergeEvidence(target.evidence, absorbed.evidence)
        target.entries = EntryNormalizer.mergeAndSort(target.entries + absorbed.entries)
        target.attachments = deduplicateAttachments(target.attachments + absorbed.attachments)
        target.sourceIds = Array(Set(target.sourceIds + absorbed.sourceIds)).sorted()
        target.entityKeys = Array(Set(target.entityKeys + absorbed.entityKeys)).sorted()

        // 2. Promote richer non-user-locked display fields (e.g., filling missing deadline/cadence/path,
        //    or upgrading informal community card with official evidence)
        if !target.isFieldProtected("deadline") {
            if target.deadline == nil || (preferAbsorbed && absorbed.deadline != nil) {
                target.deadline = absorbed.deadline
            }
        }
        if !target.isFieldProtected("cadence") {
            if target.cadence == nil || (preferAbsorbed && absorbed.cadence != nil) {
                target.cadence = absorbed.cadence
            }
        }
        if !target.isFieldProtected("path") {
            if target.path == nil || (preferAbsorbed && absorbed.path != nil) {
                target.path = absorbed.path
            }
        }
        if !target.isFieldProtected("benefit"), preferAbsorbed, !absorbed.benefit.isEmpty {
            target.benefit = absorbed.benefit
        }
        if target.fitPredicate == nil || (preferAbsorbed && absorbed.fitPredicate != nil) {
            target.fitPredicate = absorbed.fitPredicate
        }
        if target.publishedAt > absorbed.publishedAt {
            target.publishedAt = absorbed.publishedAt
        }

        target.aiUpdatedAt = now
        target.syncDirty = true
        target.localRevision += 1
        try target.update(db)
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
            guard var original = try OfferRecord.fetchOne(db, key: offerId) else {
                throw OfferRepositoryError.offerNotFound(offerId)
            }

            let extractedEvidence = original.evidence.filter { splitSourceIds.contains($0.sourceId) }
            guard !extractedEvidence.isEmpty, Set(extractedEvidence.map(\.sourceId)) == splitSourceIds else {
                throw OfferRepositoryError.noEvidenceSelectedForSplit
            }
            let remainingEvidence = original.evidence.filter { !splitSourceIds.contains($0.sourceId) }
            let extractedEntries = original.entries.filter { $0.sourceId.map { splitSourceIds.contains($0) } ?? false }
            let remainingEntries = original.entries.filter { !($0.sourceId.map { splitSourceIds.contains($0) } ?? false) }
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
                title: newTitle ?? original.title,
                benefit: newBenefit ?? (extractedEvidence.first?.note ?? original.benefit),
                category: original.category,
                audience: original.audience,
                cadence: original.cadence,
                deadline: original.deadline,
                path: original.path,
                entries: EntryNormalizer.mergeAndSort(extractedEntries),
                attachments: deduplicateAttachments(extractedAttachments),
                evidence: extractedEvidence,
                splitFromIds: [original.id],
                splitFromSourceIds: original.sourceIds.filter { !splitSourceIds.contains($0) },
                sourceIds: Array(splitSourceIds).sorted(),
                publishedAt: extractedEvidence.map(\.observedAt).min() ?? now,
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
            original.attachments = deduplicateAttachments(remainingAttachments)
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
    ) throws -> UndoToken {
        let stamp = try db.write { db in
            guard var offer = try OfferRecord.fetchOne(db, key: offerId) else {
                throw OfferRepositoryError.offerNotFound(offerId)
            }
            guard offer.deletedAt == nil else { throw WriteConflict.inactive }
            offer.deletedAt = now
            var ts = offer.userFieldTimestamps
            ts["deleted_at"] = FieldClock.next(now, after: ts["deleted_at"])
            offer.userFieldTimestamps = ts
            offer.syncDirty = true
            offer.localRevision += 1
            try offer.update(db)
            return ts["deleted_at"]
        }
        return registerUndo(label: "已移入回收站", ttl: undoTTLSeconds) { [weak self] in
            guard let self else { return }
            _ = try self.restoreOffer(offerId: offerId, expectedDeletion: stamp)
        }
    }

    @discardableResult
    public func restoreOffer(
        offerId: String, expectedDeletion: String? = nil, now: String = ISO8601Timestamp.string()
    ) throws -> OfferRecord {
        try db.write { db in
            guard var offer = try OfferRecord.fetchOne(db, key: offerId) else {
                throw OfferRepositoryError.offerNotFound(offerId)
            }
            if let expectedDeletion, expectedDeletion != offer.userFieldTimestamps["deleted_at"] {
                throw WriteConflict.stale("deleted_at")
            }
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

    /// Hard-deletes trash offers whose `deleted_at` is older than `cutoffISO` (default: 30 days ago),
    /// cascading deletion to linked `participations` while strictly preserving independent owned `entitlements` (Q1/B6).
    @discardableResult
    public func purgeExpiredTrash(olderThan cutoffDate: Date, now: String = ISO8601Timestamp.string()) throws -> Int {
        let cutoffISO = ISO8601Timestamp.string(from: cutoffDate)
        return try db.write { db in
            let expiredOffers = try OfferRecord
                .filter(Column("deleted_at") != nil && Column("deleted_at") <= cutoffISO)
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

    public func registerUndo(label: String, ttl: TimeInterval = 8, rollback: @escaping @Sendable () throws -> Void) -> UndoToken {
        let token = UndoToken(label: label, expiresAt: Date().addingTimeInterval(ttl))
        undoLock.withLock {
            // Prune expired tokens opportunistically
            let now = Date()
            undoActions = undoActions.filter { $0.value.expiresAt > now }
            undoActions[token.id] = (token.expiresAt, rollback)
        }
        return token
    }

    public func performUndo(_ token: UndoToken) throws {
        let action: (@Sendable () throws -> Void)? = undoLock.withLock {
            guard let entry = undoActions.removeValue(forKey: token.id), entry.expiresAt > Date() else {
                return nil
            }
            return entry.rollback
        }
        guard let action else {
            throw OfferRepositoryError.undoExpiredOrUnknown
        }
        try action()
    }

    // MARK: - Helpers

    private func deduplicateAttachments(_ list: [AttachmentRef]) -> [AttachmentRef] {
        SyncMergeRules.mergeAttachments(list, [])
    }

    private func mergeEvidence(_ existing: [OfferEvidence], _ incoming: [OfferEvidence]) -> [OfferEvidence] {
        var byKey: [String: OfferEvidence] = [:]
        var keys: [String] = []
        for item in existing + incoming {
            if byKey[item.dedupKey] == nil {
                keys.append(item.dedupKey)
            }
            byKey[item.dedupKey] = item
        }
        return keys.compactMap { byKey[$0] }.sorted { $0.observedAt < $1.observedAt }
    }
}

private extension OfferRecord {
    /// Ignore delivery bookkeeping and independent personal actions while a match is in flight.
    func canStillAbsorb(matched base: OfferRecord) -> Bool {
        deletedAt == nil && base.deletedAt == nil && issuer == base.issuer && title == base.title
            && benefit == base.benefit && category == base.category && audience == base.audience
            && cadence == base.cadence && deadline == base.deadline && path == base.path
            && fitJSON == base.fitJSON && entriesJSON == base.entriesJSON && entityKeysJSON == base.entityKeysJSON
            && splitFromIdsJSON == base.splitFromIdsJSON && splitFromSourceIdsJSON == base.splitFromSourceIdsJSON
            && evidenceJSON == base.evidenceJSON && publishedAt == base.publishedAt
    }
}
