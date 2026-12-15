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

    @discardableResult
    public func commitDiscoveredOffers(
        _ cards: [DiscoverCard],
        source: SourceRecord,
        entries: [OfferEntry] = [],
        attachments: [AttachmentRef] = [],
        now: String = ISO8601Timestamp.string()
    ) throws -> [OfferRecord] {
        try db.write { db in
            var committed: [OfferRecord] = []
            for card in cards {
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
                let offer = OfferRecord(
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
                try offer.insert(db)
                committed.append(offer)
            }
            return committed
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
        now: String = ISO8601Timestamp.string()
    ) throws -> OfferRecord {
        try db.write { db in
            guard var offer = try OfferRecord.fetchOne(db, key: offerId) else {
                throw OfferRepositoryError.offerNotFound(offerId)
            }
            var ts = offer.userFieldTimestamps

            if let v = patch.issuer {
                offer.issuer = v
                offer.canonicalIssuer = IssuerRegistry.canonicalName(for: v)
                ts["issuer"] = now
            }
            if let v = patch.title {
                offer.title = v
                ts["title"] = now
            }
            if let v = patch.benefit {
                offer.benefit = v
                ts["benefit"] = now
            }
            if let v = patch.category {
                offer.category = v
                ts["category"] = now
            }
            if let v = patch.audience {
                offer.audience = v
                ts["audience"] = now
            }
            if let v = patch.cadence {
                offer.cadence = v
                ts["cadence"] = now
            }
            if let v = patch.deadline {
                offer.deadline = v
                ts["deadline"] = now
            }
            if let v = patch.path {
                offer.path = v
                ts["path"] = now
            }
            if let v = patch.planningRules {
                offer.planningRules = v
                ts["planning_json"] = now
            }

            offer.userFieldTimestamps = ts
            offer.syncDirty = true
            offer.localRevision += 1
            try offer.update(db)
            return offer
        }
    }

    @discardableResult
    public func unlockOfferField(offerId: String, fieldKey: String) throws -> OfferRecord {
        try db.write { db in
            guard var offer = try OfferRecord.fetchOne(db, key: offerId) else {
                throw OfferRepositoryError.offerNotFound(offerId)
            }
            var ts = offer.userFieldTimestamps
            ts.removeValue(forKey: fieldKey)
            offer.userFieldTimestamps = ts
            offer.syncDirty = true
            offer.localRevision += 1
            try offer.update(db)
            return offer
        }
    }

    @discardableResult
    public func updateUserNotes(offerId: String, notes: String?, now: String = ISO8601Timestamp.string()) throws -> OfferRecord {
        try db.write { db in
            guard var offer = try OfferRecord.fetchOne(db, key: offerId) else {
                throw OfferRepositoryError.offerNotFound(offerId)
            }
            offer.userNotes = notes
            var ts = offer.userFieldTimestamps
            ts["user_notes"] = now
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
            ts["follow_override"] = now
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
            ts["fit_override"] = now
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
            ts["is_favorite"] = now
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

            if queueRemoteUpload {
                var pending = try LocalKVStore.readCodable([String].self, key: LocalKVKey.pendingAssetUploads, in: db) ?? []
                if !pending.contains(attachment.filename) {
                    pending.append(attachment.filename)
                    try LocalKVStore.writeCodable(pending, key: LocalKVKey.pendingAssetUploads, in: db, now: now)
                }
            }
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

            // Honor explicit user splits
            if target.splitFromIds.contains(bId) || absorbed.splitFromIds.contains(aId) {
                throw OfferRepositoryError.mergeBlockedByExplicitSplit
            }
            let targetBlockedSources = Set(target.splitFromSourceIds)
            if !targetBlockedSources.isDisjoint(with: Set(absorbed.sourceIds)) {
                throw OfferRepositoryError.mergeBlockedByExplicitSplit
            }

            // 1. Absorb arrays via deterministic set union
            target.evidence = mergeEvidence(target.evidence, absorbed.evidence)
            target.entries = EntryNormalizer.mergeAndSort(target.entries + absorbed.entries)
            target.attachments = deduplicateAttachments(target.attachments + absorbed.attachments)
            target.sourceIds = Array(Set(target.sourceIds + absorbed.sourceIds)).sorted()
            target.entityKeys = Array(Set(target.entityKeys + absorbed.entityKeys)).sorted()

            // 2. Promote richer non-user-locked display fields (e.g., filling missing deadline/cadence/path,
            //    or upgrading informal community card with official evidence)
            let absorbedHasOfficial = absorbed.evidence.contains { $0.kind == .official }
            let targetHasOfficial = target.evidence.contains { $0.kind == .official }
            let preferAbsorbed = absorbedHasOfficial && !targetHasOfficial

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
            if !target.isFieldProtected("benefit"), preferAbsorbed, absorbed.benefit.count > target.benefit.count {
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
                    existingA.logs = SyncMergeRules.mergeProgressLogs(existingA.logs, bPart.logs)
                    existingA.quotaUseIds = Array(Set(existingA.quotaUseIds + bPart.quotaUseIds)).sorted()
                    existingA.sourceIds = Array(Set(existingA.sourceIds + bPart.sourceIds)).sorted()
                    if existingA.enrollmentState == .notEnrolled && bPart.enrollmentState == .enrolled {
                        existingA.enrollmentState = .enrolled
                    }
                    existingA.trackingEnabled = existingA.trackingEnabled || bPart.trackingEnabled
                    existingA.aiUpdatedAt = now
                    existingA.syncDirty = true
                    existingA.localRevision += 1
                    try existingA.update(db)
                } else {
                    var moved = bPart
                    moved.id = targetPartID
                    moved.offerId = aId
                    moved.ckSystemFields = nil
                    moved.aiUpdatedAt = now
                    moved.syncDirty = true
                    moved.localRevision = 1
                    try moved.insert(db)
                }
                // Re-point any entitlements referencing B's old participation ID
                try db.execute(
                    sql: "UPDATE entitlements SET linked_participation_id = ?, sync_dirty = 1, local_revision = local_revision + 1 WHERE linked_participation_id = ?",
                    arguments: [targetPartID, bPart.id]
                )
                try bPart.delete(db)
                ckDeletes.append(PendingCKDelete(recordType: "Participation", recordID: bPart.id))
            }

            // 5. Hard-delete absorbed offer B and enqueue CloudKit deletions
            try absorbed.delete(db)
            try LocalKVStore.appendPendingCKDeletes(ckDeletes, in: db, now: now)
            return target
        }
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
            guard !extractedEvidence.isEmpty else {
                throw OfferRepositoryError.noEvidenceSelectedForSplit
            }
            let remainingEvidence = original.evidence.filter { !splitSourceIds.contains($0.sourceId) }
            let extractedEntries = original.entries.filter { $0.sourceId.map { splitSourceIds.contains($0) } ?? false }
            let remainingEntries = original.entries.filter { !($0.sourceId.map { splitSourceIds.contains($0) } ?? false) }
            let extractedAttachments = original.attachments.filter { $0.sourceId.map { splitSourceIds.contains($0) } ?? false }
            let remainingAttachments = original.attachments.filter { !($0.sourceId.map { splitSourceIds.contains($0) } ?? false) }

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
        try db.write { db in
            guard var offer = try OfferRecord.fetchOne(db, key: offerId) else {
                throw OfferRepositoryError.offerNotFound(offerId)
            }
            offer.deletedAt = now
            var ts = offer.userFieldTimestamps
            ts["deleted_at"] = now
            offer.userFieldTimestamps = ts
            offer.syncDirty = true
            offer.localRevision += 1
            try offer.update(db)
        }
        return registerUndo(label: "已移入回收站", ttl: undoTTLSeconds) { [weak self] in
            guard let self else { return }
            _ = try self.restoreOffer(offerId: offerId, now: ISO8601Timestamp.string())
        }
    }

    @discardableResult
    public func restoreOffer(offerId: String, now: String = ISO8601Timestamp.string()) throws -> OfferRecord {
        try db.write { db in
            guard var offer = try OfferRecord.fetchOne(db, key: offerId) else {
                throw OfferRepositoryError.offerNotFound(offerId)
            }
            offer.deletedAt = nil
            var ts = offer.userFieldTimestamps
            ts["deleted_at"] = now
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
        var seen = Set<String>()
        var out: [AttachmentRef] = []
        for item in list where seen.insert(item.sha256).inserted {
            out.append(item)
        }
        return out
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
