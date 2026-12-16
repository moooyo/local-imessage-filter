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
            attachments: SyncMergeRules.mergeAttachments(attachments, []),
            sourceIds: [source.id],
            publishedAt: source.receivedAt,
            syncDirty: true,
            localRevision: 1,
            createdAt: now,
            aiUpdatedAt: now
        )
        draft.evidence = [initialEvidence.withSupport(fields: Array(draft.evidenceFields.keys), providers: draft.providerKeys)]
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
                    return ev.withSupport(fields: fields, providers: ev.supportedProviders, fitClauses: fit.clauses)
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
    public func commitDiscovery(
        _ plans: [DiscoveryPlan], source: SourceRecord, entries: [OfferEntry], attachments: [AttachmentRef],
        now: String = ISO8601Timestamp.string()
    ) throws -> (created: [String], merged: [String]) {
        try db.write { db in
            let projection = try projectDiscovery(plans, source: source, entries: entries, attachments: attachments, now: now, in: db)
            var current = projection.source
            if current.discoverStatus == .done { return ([], []) }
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
            if !projection.offers.isEmpty { try LocalKVStore.queueAssets(attachments, in: db, now: now) }
            current.discoveredRevision = current.revision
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
            if let v = updatedTitle, !offer.isFieldProtected("title") { offer.title = v }
            if let v = updatedBenefit, !offer.isFieldProtected("benefit") { offer.benefit = v }
            if let v = updatedCadence, !offer.isFieldProtected("cadence") { offer.cadence = v }
            if let v = updatedDeadline, !offer.isFieldProtected("deadline") { offer.deadline = v }
            if let v = updatedPath, !offer.isFieldProtected("path") { offer.path = v }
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
                    offer.aiUpdatedAt = FieldClock.next(now, after: offer.aiUpdatedAt)
                }
            }
            Self.refreshEntityKeys(on: &offer)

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
            try Self.ensureNotExplicitlySplit(target, absorbed)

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

            // 4. Reconcile campaign tracking intent and participations (B -> A under A's deterministic UUIDv5 scope ID)
            var ckDeletes: [PendingCKDelete] = [PendingCKDelete(recordType: "Offer", recordID: bId)]
            let aParts = try ParticipationRecord
                .filter(Column("offer_id") == aId)
                .fetchAll(db)
            let bParts = try ParticipationRecord
                .filter(Column("offer_id") == bId)
                .fetchAll(db)
            let latestPlanClock = (aParts + bParts).compactMap(\.latestPlanClock).reduce(nil as String?, FieldClock.latest)
            let hadTrackingConflict = (target.campaignTrackingState.isExplicitlyStopped && absorbed.campaignTrackingState.isTracked)
                || (absorbed.campaignTrackingState.isExplicitlyStopped && target.campaignTrackingState.isTracked)
            let trackingChoice: MergeFieldChoice? = hadTrackingConflict ? resolution?.fieldChoices["tracked_at"] : nil
            target.applyMergedTracking(
                from: absorbed,
                keepTargetOnConflict: trackingChoice.map { $0 == .keepTarget },
                latestParticipationClock: latestPlanClock,
                now: now
            )
            try target.update(db)

            for bPart in bParts {
                let targetPartID = DeterministicUUID.participationID(
                    offerId: aId,
                    periodKey: bPart.periodKey,
                    subjectHoldingId: bPart.subjectHoldingId
                )
                let existing = try ParticipationRecord.fetchOne(db, key: targetPartID)
                var moved = Self.consolidatePeriod(existing, with: bPart, offer: target, choice: trackingChoice, now: now)
                moved.id = targetPartID
                moved.offerId = target.id
                moved.ckSystemFields = existing?.ckSystemFields
                moved.aiUpdatedAt = now
                moved.syncDirty = true
                moved.localRevision = (existing?.localRevision ?? 0) + 1
                try moved.save(db)
                // Re-point any entitlements referencing B's old participation ID
                try db.execute(
                    sql: "UPDATE entitlements SET linked_participation_id = ?, system_updated_at = ?, sync_dirty = 1, local_revision = local_revision + 1 WHERE linked_participation_id = ?",
                    arguments: [targetPartID, now, bPart.id]
                )
                try bPart.delete(db)
                ckDeletes.append(PendingCKDelete(recordType: "Participation", recordID: bPart.id))
            }
            try WalletRepository.reconcileCampaignTracking(target, in: db)
            target = try OfferRecord.fetchOne(db, key: aId) ?? target

            // 5. Reassign local receipt facts, discovery results, hard-delete absorbed offer B and enqueue CloudKit deletions
            try ReceiptFact.reassign(from: bId, to: aId, sourceIDs: nil, now: now, in: db)
            try db.execute(sql: "UPDATE discovery_results SET offer_id = ? WHERE offer_id = ?", arguments: [aId, bId])
            try absorbed.delete(db)
            try LocalKVStore.appendPendingCKDeletes(ckDeletes, in: db, now: now)
            return target
        }
    }

    /// Move and collision use one rule. Merge unrelated data normally, but retain the selected
    /// active plan as a unit: a reminder from the losing stop cannot mute the selected period.
    private static func consolidatePeriod(
        _ existing: ParticipationRecord?, with incoming: ParticipationRecord,
        offer: OfferRecord, choice: MergeFieldChoice?, now: String
    ) -> ParticipationRecord {
        var result = existing.map { SyncMergeRules.mergeParticipation(local: $0, remote: incoming) } ?? incoming
        guard offer.campaignTrackingState.isTracked else { return result }
        let boundary = FieldClock.latest(offer.effectiveTrackingStoppedAt, offer.effectiveTrackingJoinedAt)
        let latest = FieldClock.latest(result.latestPlanClock, boundary)
        var stamps = result.userFieldTimestamps
        var selectedIncoming = false
        if let existing {
            let selected: ParticipationRecord?
            switch choice {
            case .keepTarget: selected = existing
            case .keepAbsorbed: selected = incoming
            case nil: selected = existing.trackingEnabled == incoming.trackingEnabled ? nil
                : (existing.trackingEnabled ? existing : incoming)
            }
            if let selected, selected.trackingEnabled {
                result.trackingEnabled = true
                result.reminderLevel = selected.reminderLevel
                let selectedStamps = selected.userFieldTimestamps
                for key in ParticipationRecord.trackingFields { stamps[key] = selectedStamps[key] }
                selectedIncoming = selected.id == incoming.id
                result.userFieldTimestamps = stamps
            }
        }
        guard result.trackingEnabled else { return result }
        let join = offer.campaignTrackingState.explicitJoin
        let stopped = offer.effectiveTrackingStoppedAt
        let needsRecovery = stopped.map {
            !WalletRepository.participationSurvivesStop(result, stoppedAt: $0, resumedAt: join)
        } ?? false
        if selectedIncoming || needsRecovery || (existing == nil && stopped != nil) {
            let resolved = FieldClock.next(now, after: latest)
            if stamps["explicit_join"] != nil || choice != nil {
                stamps["explicit_join"] = resolved
                stamps["tracking_enabled"] = resolved
            } else if stamps["tracking_enabled"] != nil || existing?.userFieldTimestamps["tracking_enabled"] != nil {
                stamps["tracking_enabled"] = resolved
            } else {
                stamps["auto_tracked_at"] = resolved
            }
            if existing != nil { stamps["reminder_level"] = resolved }
        }
        if let join, stamps["explicit_join"] == nil,
           FieldClock.key(FieldClock.latest(stamps["tracking_enabled"], stamps["auto_tracked_at"])) >= FieldClock.key(join) {
            stamps["campaign_join_at"] = FieldClock.latest(stamps["campaign_join_at"], join)
        }
        result.userFieldTimestamps = stamps
        return result
    }

    private static func ensureNotExplicitlySplit(_ target: OfferRecord, _ absorbed: OfferRecord) throws {
        if target.splitFromIds.contains(absorbed.id)
            || absorbed.splitFromIds.contains(target.id)
            || !Set(target.splitFromSourceIds).isDisjoint(with: absorbed.sourceIds)
            || !Set(absorbed.splitFromSourceIds).isDisjoint(with: target.sourceIds) {
            throw OfferRepositoryError.mergeBlockedByExplicitSplit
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

        func keepLatestStamp(_ key: String) {
            if let latest = FieldClock.latest(aTS[key], bTS[key]) {
                mergedTS[key] = latest
            }
        }

        func advanceStamp(_ key: String) -> String {
            FieldClock.next(now, after: FieldClock.latest(aTS[key], bTS[key]))
        }

        func resolveConflict<T>(
            _ key: String,
            _ path: WritableKeyPath<OfferRecord, T>,
            display: (OfferRecord) -> String?
        ) {
            if let picked = resolution?.fieldChoices[key] {
                if picked == .keepAbsorbed { target[keyPath: path] = absorbed[keyPath: path] }
                mergedTS[key] = advanceStamp(key)
            } else {
                conflicts.append(OfferMergeConflict(
                    field: key,
                    targetValue: display(target),
                    absorbedValue: display(absorbed)
                ))
            }
        }

        func reconcileLockedField<T: Equatable>(
            _ key: String,
            _ path: WritableKeyPath<OfferRecord, T>,
            display: (OfferRecord) -> String?
        ) {
            let unlockKey = "unlock:" + key
            switch (target.isFieldProtected(key), absorbed.isFieldProtected(key)) {
            case (true, true):
                mergedTS.removeValue(forKey: unlockKey)
                if target[keyPath: path] == absorbed[keyPath: path] {
                    keepLatestStamp(key)
                } else {
                    resolveConflict(key, path, display: display)
                }
            case (true, false):
                mergedTS.removeValue(forKey: unlockKey)
                mergedTS[key] = aTS[key]
            case (false, true):
                mergedTS.removeValue(forKey: unlockKey)
                target[keyPath: path] = absorbed[keyPath: path]
                mergedTS[key] = advanceStamp(key)
            case (false, false):
                keepLatestStamp(unlockKey)
            }
        }

        func reconcileOptionalDecision<T: Equatable>(
            _ key: String,
            _ path: WritableKeyPath<OfferRecord, T?>,
            stampTargetOnlyWhenTimestamped: Bool = false,
            display: (OfferRecord) -> String?
        ) {
            let aVal = target[keyPath: path]
            let bVal = absorbed[keyPath: path]
            if aVal == bVal {
                keepLatestStamp(key)
            } else if aVal != nil && bVal == nil {
                if !stampTargetOnlyWhenTimestamped || aTS[key] != nil || bTS[key] != nil {
                    mergedTS[key] = advanceStamp(key)
                }
            } else if aVal == nil && bVal != nil {
                target[keyPath: path] = bVal
                mergedTS[key] = advanceStamp(key)
            } else {
                resolveConflict(key, path, display: display)
            }
        }

        func reconcileBoolDecision(_ key: String, _ path: WritableKeyPath<OfferRecord, Bool>) {
            if target[keyPath: path] == absorbed[keyPath: path] {
                keepLatestStamp(key)
            } else if aTS[key] != nil && bTS[key] != nil {
                resolveConflict(key, path) { String($0[keyPath: path]) }
            } else {
                // Non-conflicting: preserve explicit true from whichever offer carried it.
                target[keyPath: path] = true
                mergedTS[key] = advanceStamp(key)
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

        reconcileOptionalDecision("planning_json", \.planningRules, stampTargetOnlyWhenTimestamped: true) { $0.planningJSON }

        // Personal notes: distinct non-empty notes across two offers require explicit resolution via `resolution.userNotes`.
        let aTrim = target.userNotes?.trimmingCharacters(in: .whitespacesAndNewlines)
        let bTrim = absorbed.userNotes?.trimmingCharacters(in: .whitespacesAndNewlines)
        let aHasNote = (aTrim?.isEmpty == false)
        let bHasNote = (bTrim?.isEmpty == false)
        if !aHasNote && !bHasNote {
            keepLatestStamp("user_notes")
        } else if !aHasNote && bHasNote {
            target.userNotes = absorbed.userNotes
            mergedTS["user_notes"] = advanceStamp("user_notes")
        } else if !bHasNote || aTrim == bTrim {
            mergedTS["user_notes"] = advanceStamp("user_notes")
        } else if let notesChoice = resolution?.userNotes {
            switch notesChoice {
            case .keepTarget: break
            case .keepAbsorbed: target.userNotes = absorbed.userNotes
            case .combine(let separator): target.userNotes = "\(aTrim!)\(separator)\(bTrim!)"
            case .custom(let custom): target.userNotes = custom
            }
            mergedTS["user_notes"] = advanceStamp("user_notes")
        } else {
            conflicts.append(OfferMergeConflict(
                field: "user_notes",
                targetValue: target.userNotes,
                absorbedValue: absorbed.userNotes
            ))
        }

        reconcileOptionalDecision("fit_override", \.fitOverride) { $0.fitOverride?.rawValue }
        reconcileBoolDecision("is_favorite", \.isFavorite)
        reconcileBoolDecision("is_dismissed", \.isDismissed)

        // Tracking state conflict check (canonical clocks are applied once with participations in mergeOffers).
        let aTrack = target.campaignTrackingState
        let bTrack = absorbed.campaignTrackingState
        if (aTrack.isExplicitlyStopped && bTrack.isTracked) || (bTrack.isExplicitlyStopped && aTrack.isTracked),
           resolution?.fieldChoices["tracked_at"] == nil {
            conflicts.append(OfferMergeConflict(
                field: "tracked_at",
                targetValue: target.trackedAt,
                absorbedValue: absorbed.trackedAt
            ))
        }

        if !conflicts.isEmpty {
            throw OfferRepositoryError.mergePersonalFieldConflict(conflicts.sorted { $0.field < $1.field })
        }
        target.userFieldTimestamps = mergedTS
    }

    @discardableResult
    private static func absorb(
        _ absorbed: OfferRecord,
        into target: inout OfferRecord,
        now: String,
        sameSourceRevisionSourceID: String? = nil,
        onBlockedUpdate: ((DiscoveryFieldChange) -> Void)? = nil
    ) throws -> Bool {
        // Honor explicit user splits
        try ensureNotExplicitlySplit(target, absorbed)

        let existingEvidence = target.evidence
        let incomingEvidence = absorbed.evidence
        let targetBefore = target

        let targetLatestOfficial = latestTimestamp(in: existingEvidence.filter { $0.kind == .official })
        let absorbedLatestOfficial = latestTimestamp(in: incomingEvidence.filter { $0.kind == .official })
        let targetHasOfficial = targetLatestOfficial != nil
        let absorbedHasOfficial = absorbedLatestOfficial != nil
        let targetIsCommunityOnly = !existingEvidence.isEmpty && existingEvidence.allSatisfy { $0.kind == .community }
        let targetIsPersonalOnly = !existingEvidence.isEmpty && existingEvidence.allSatisfy { $0.kind == .personal }
        let absorbedIsCommunityOnly = !absorbedHasOfficial && incomingEvidence.contains { $0.kind == .community }

        // Community-only reports stay traceable in evidence/entries/attachments
        // without filling or overwriting official or personal-stub terms.
        let allowTermPromotion = !absorbedIsCommunityOnly || targetIsCommunityOnly
        let upgradeNonOfficial = absorbedHasOfficial && !targetHasOfficial
        let newerOfficialAmendment: Bool = {
            guard let incoming = absorbedLatestOfficial, let existing = targetLatestOfficial else { return false }
            return FieldClock.key(incoming) > FieldClock.key(existing)
        }()
        let sameSourceOfficialRevision = Self.isSameSourceRevision(
            revisionSourceID: sameSourceRevisionSourceID,
            kind: .official,
            targetEvidence: existingEvidence,
            absorbedEvidence: incomingEvidence
        )
        let sameSourceCommunityRevision = targetIsCommunityOnly && absorbedIsCommunityOnly
            && Self.isSameSourceRevision(
                revisionSourceID: sameSourceRevisionSourceID,
                kind: .community,
                targetEvidence: existingEvidence,
                absorbedEvidence: incomingEvidence
            )
        let sameSourceRevisionAmendment = sameSourceOfficialRevision || sameSourceCommunityRevision
        let preferAbsorbedTerms = upgradeNonOfficial || newerOfficialAmendment || sameSourceRevisionAmendment

        // 1. Absorb arrays via deterministic set union (evidence support is reconciled after field promotion)
        target.entries = EntryNormalizer.mergeAndSort(target.entries + absorbed.entries)
        target.attachments = SyncMergeRules.mergeAttachments(target.attachments, absorbed.attachments)
        target.sourceIds = Array(Set(target.sourceIds + absorbed.sourceIds)).sorted()
        target.entityKeys = Array(Set(target.entityKeys + absorbed.entityKeys)).sorted()
        if allowTermPromotion, !target.isFieldProtected("provider_keys_json"), !absorbed.providerKeys.isEmpty {
            target.providerKeys = target.providerKeys + absorbed.providerKeys
        }

        // 2. Promote richer non-user-locked display fields (filling missing terms, upgrading
        //    community/personal-stub cards with official evidence, or applying newer official / same-source revision amendments)
        if allowTermPromotion {
            func applyPromoted<T: Equatable>(
                _ key: String,
                _ path: WritableKeyPath<OfferRecord, T>,
                value: T,
                display: (T) -> String?
            ) {
                if target.isFieldProtected(key) {
                    if let onBlockedUpdate {
                        let existing = target[keyPath: path]
                        if existing != value {
                            onBlockedUpdate(DiscoveryFieldChange(
                                field: key,
                                previous: display(existing),
                                proposed: display(value),
                                blockedByUserLock: true
                            ))
                        }
                    }
                    return
                }
                target[keyPath: path] = value
            }

            func promoteOptional(_ key: String, _ path: WritableKeyPath<OfferRecord, String?>) {
                guard let value = absorbed[keyPath: path], !value.isEmpty,
                      target[keyPath: path] == nil || preferAbsorbedTerms else { return }
                applyPromoted(key, path, value: value) { $0 }
            }
            promoteOptional("deadline", \.deadline)
            promoteOptional("cadence", \.cadence)
            promoteOptional("path", \.path)

            if preferAbsorbedTerms, !absorbed.benefit.isEmpty {
                applyPromoted("benefit", \.benefit, value: absorbed.benefit) { $0 }
            }

            if absorbed.audience != .unknown, target.audience == .unknown || preferAbsorbedTerms {
                applyPromoted("audience", \.audience, value: absorbed.audience) { $0.rawValue }
            }

            if targetIsPersonalOnly && absorbedHasOfficial {
                applyPromoted("category", \.category, value: absorbed.category) { $0.rawValue }
                if !absorbed.title.isEmpty {
                    applyPromoted("title", \.title, value: absorbed.title) { $0 }
                }
            } else if sameSourceRevisionAmendment {
                if !absorbed.title.isEmpty,
                   Self.isExclusivelySupportedByRevisionSource(
                    "title", revisionSourceID: sameSourceRevisionSourceID, in: existingEvidence
                   ) {
                    applyPromoted("title", \.title, value: absorbed.title) { $0 }
                }
                if Self.isExclusivelySupportedByRevisionSource(
                    "category", revisionSourceID: sameSourceRevisionSourceID, in: existingEvidence
                ) {
                    applyPromoted("category", \.category, value: absorbed.category) { $0.rawValue }
                }
            }

            if let incomingFit = absorbed.fitPredicate, target.fitPredicate == nil || preferAbsorbedTerms {
                let absorbedIssuerKey = IssuerRegistry.canonicalKey(for: absorbed.issuer)
                let targetIssuerKey = IssuerRegistry.canonicalKey(for: target.issuer)
                let prevIssuer = absorbedIssuerKey != targetIssuerKey ? absorbed.issuer : nil
                let (reconciledFit, wasReconciled) = OfferVisibility.reconciledFitPredicate(
                    incomingFit,
                    for: target,
                    previousIssuer: prevIssuer
                )
                if wasReconciled {
                    if let onBlockedUpdate {
                        let incomingJSON = CoreJSON.encode(incomingFit)
                        if target.fitJSON != incomingJSON {
                            onBlockedUpdate(DiscoveryFieldChange(
                                field: "fit_json",
                                previous: target.fitJSON,
                                proposed: incomingJSON,
                                blockedByUserLock: true
                            ))
                        }
                    }
                    if target.fitPredicate == nil {
                        target.fitPredicate = reconciledFit
                    }
                } else {
                    target.fitPredicate = incomingFit
                }
            } else if let existingFit = target.fitPredicate {
                let (reconciledFit, wasReconciled) = OfferVisibility.reconciledFitPredicate(
                    existingFit,
                    for: target
                )
                if wasReconciled {
                    target.fitPredicate = reconciledFit
                }
            }

            Self.refreshEntityKeys(on: &target)
        }

        target.evidence = SyncMergeRules.mergeEvidence(
            target.supportedEvidence(from: targetBefore),
            target.supportedEvidence(from: absorbed, promote: allowTermPromotion)
        )

        target.publishedAt = FieldClock.earliest(target.publishedAt, absorbed.publishedAt)

        target.aiUpdatedAt = now
        target.syncDirty = true
        target.localRevision += 1
        return sameSourceRevisionAmendment
    }

    private static func isExclusivelySupportedByRevisionSource(
        _ field: String,
        revisionSourceID: String?,
        in evidence: [OfferEvidence]
    ) -> Bool {
        guard let revisionSourceID else { return false }
        if evidence.contains(where: { $0.sourceId != revisionSourceID && $0.supportedFields?.contains(field) == true }) {
            return false
        }
        let forSource = evidence.filter { $0.sourceId == revisionSourceID }
        guard !forSource.isEmpty else { return false }
        if forSource.contains(where: { $0.supportedFields != nil }) {
            return forSource.contains { $0.supportedFields?.contains(field) == true }
        }
        return evidence.allSatisfy { $0.sourceId == revisionSourceID }
    }

    private static func isSameSourceRevision(
        revisionSourceID: String?,
        kind: EvidenceKind,
        targetEvidence: [OfferEvidence],
        absorbedEvidence: [OfferEvidence]
    ) -> Bool {
        guard let revisionSourceID else { return false }
        let incomingForSource = absorbedEvidence.filter { $0.kind == kind && $0.sourceId == revisionSourceID }
        let existingForSource = targetEvidence.filter { $0.kind == kind && $0.sourceId == revisionSourceID }
        guard !incomingForSource.isEmpty, !existingForSource.isEmpty,
              let incomingLatest = latestTimestamp(in: incomingForSource),
              let existingLatest = latestTimestamp(in: targetEvidence.filter { $0.kind == kind }),
              FieldClock.key(incomingLatest) == FieldClock.key(existingLatest) else {
            return false
        }
        let incomingSpeakers = Set(incomingForSource.map { $0.speaker?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" })
        let existingSpeakers = Set(existingForSource.map { $0.speaker?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" })
        guard incomingSpeakers == existingSpeakers else { return false }
        let hasOtherAtOrAfter = targetEvidence.contains {
            $0.kind == kind && $0.sourceId != revisionSourceID
                && FieldClock.key($0.observedAt) >= FieldClock.key(incomingLatest)
        }
        return !hasOtherAtOrAfter
    }

    private static func latestTimestamp(in evidence: [OfferEvidence]) -> String? {
        evidence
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
    /// Migrates unambiguously attributed single-side participations, entitlements, and local receipt facts once,
    /// blocks unresolved multi-source personal effects atomically, prevents hollow empty shells,
    /// and rederives providers for both resulting offers.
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
            guard !remainingEvidence.isEmpty else {
                throw OfferRepositoryError.splitWouldLeaveOfferEmpty
            }
            let remainingSourceIds = Array(
                Set(original.sourceIds.filter { !splitSourceIds.contains($0) } + remainingEvidence.map(\.sourceId))
            ).sorted()

            // Classify personal effects linked to the original offer before mutating any rows.
            let origParts = try ParticipationRecord
                .filter(Column("offer_id") == offerId)
                .fetchAll(db)
            let origPartIDs = Set(origParts.map(\.id))

            let linkedEntitlements: [EntitlementRecord] = try {
                if origPartIDs.isEmpty {
                    return try EntitlementRecord
                        .filter(Column("linked_offer_id") == offerId)
                        .fetchAll(db)
                }
                return try EntitlementRecord
                    .filter(Column("linked_offer_id") == offerId || origPartIDs.contains(Column("linked_participation_id")))
                    .fetchAll(db)
            }()

            let offerReceiptFacts = try ReceiptFact
                .filter(Column("offer_id") == offerId)
                .fetchAll(db)
            var factSourcesByPartID: [String: Set<String>] = [:]
            var factSourcesByEntID: [String: Set<String>] = [:]
            for rf in offerReceiptFacts where rf.decision == .applied {
                if let pid = rf.participationID {
                    factSourcesByPartID[pid, default: []].insert(rf.sourceID)
                }
                for eid in rf.entitlementIDs {
                    factSourcesByEntID[eid, default: []].insert(rf.sourceID)
                }
            }

            var movingParts: [ParticipationRecord] = []
            var stayingParts: [ParticipationRecord] = []
            var ambiguousPartIDs = Set<String>()

            for part in origParts {
                var sources = Set(part.sourceIds)
                sources.formUnion(part.logs.compactMap(\.sourceId))
                sources.formUnion(factSourcesByPartID[part.id] ?? [])
                let splitOverlap = sources.intersection(splitSourceIds)
                let remainingOverlap = sources.subtracting(splitSourceIds)
                if splitOverlap.isEmpty {
                    stayingParts.append(part)
                } else if remainingOverlap.isEmpty {
                    let hasUnattributedManualLog = part.logs.contains { $0.sourceId == nil && $0.deletedAt == nil }
                    if hasUnattributedManualLog {
                        ambiguousPartIDs.insert(part.id)
                    } else {
                        movingParts.append(part)
                    }
                } else {
                    ambiguousPartIDs.insert(part.id)
                }
            }

            var movingEnts: [EntitlementRecord] = []
            var stayingEnts: [EntitlementRecord] = []
            var ambiguousEntIDs = Set<String>()

            for ent in linkedEntitlements {
                var sources = Set(ent.sourceIds)
                sources.formUnion(ent.logs.compactMap(\.sourceId))
                sources.formUnion(factSourcesByEntID[ent.id] ?? [])
                let splitOverlap = sources.intersection(splitSourceIds)
                let remainingOverlap = sources.subtracting(splitSourceIds)
                if splitOverlap.isEmpty {
                    stayingEnts.append(ent)
                } else if remainingOverlap.isEmpty {
                    movingEnts.append(ent)
                } else {
                    ambiguousEntIDs.insert(ent.id)
                }
            }

            let movingPartIDs = Set(movingParts.map(\.id))
            let stayingPartIDs = Set(stayingParts.map(\.id))
            let movingEntIDs = Set(movingEnts.map(\.id))
            let stayingEntIDs = Set(stayingEnts.map(\.id))

            for ent in movingEnts {
                if let pid = ent.linkedParticipationId, stayingPartIDs.contains(pid) || ambiguousPartIDs.contains(pid) {
                    ambiguousEntIDs.insert(ent.id)
                    if stayingPartIDs.contains(pid) { ambiguousPartIDs.insert(pid) }
                }
                let settled = Set((ent.rewardMetadata.fulfillsIds ?? []) + (ent.rewardMetadata.fulfilledByIds ?? []))
                if !settled.isDisjoint(with: stayingEntIDs.union(ambiguousEntIDs)) {
                    ambiguousEntIDs.insert(ent.id)
                }
            }
            for ent in stayingEnts {
                if let pid = ent.linkedParticipationId, movingPartIDs.contains(pid) || ambiguousPartIDs.contains(pid) {
                    ambiguousEntIDs.insert(ent.id)
                    if movingPartIDs.contains(pid) { ambiguousPartIDs.insert(pid) }
                }
                let settled = Set((ent.rewardMetadata.fulfillsIds ?? []) + (ent.rewardMetadata.fulfilledByIds ?? []))
                if !settled.isDisjoint(with: movingEntIDs.union(ambiguousEntIDs)) {
                    ambiguousEntIDs.insert(ent.id)
                }
            }

            if !ambiguousPartIDs.isEmpty || !ambiguousEntIDs.isEmpty {
                throw OfferRepositoryError.splitAmbiguousPersonalEffects(
                    participationIds: ambiguousPartIDs.sorted(),
                    entitlementIds: ambiguousEntIDs.sorted()
                )
            }

            let entries = original.entries
            let extractedEntries = entries.compactMap { $0.keepingSources(splitSourceIds) }
            let remainingEntries = entries.compactMap { $0.removingSources(splitSourceIds) }
            let extractedAttachments = original.attachments.compactMap { ref in
                ref.sourceIDs.isEmpty ? nil : ref.attributed(to: ref.sourceIDs.intersection(splitSourceIds))
            }
            let remainingAttachments = original.attachments.compactMap { $0.attributed(to: $0.sourceIDs.subtracting(splitSourceIds)) }

            let splitSources = try SourceRecord
                .filter(splitSourceIds.contains(Column("id")))
                .fetchAll(db)
            let remainingSources = try SourceRecord
                .filter(remainingSourceIds.contains(Column("id")))
                .fetchAll(db)

            let splitEvidenceKeys = Self.derivedKeys(
                evidence: extractedEvidence,
                sources: splitSources,
                entitlements: movingEnts
            )
            let splitTextKeys = Set(IssuerRegistry.extractEntityKeys(
                issuer: "",
                title: newTitle ?? "",
                text: newBenefit ?? ""
            ))
            let splitMaterialKeys = splitEvidenceKeys.union(splitTextKeys)

            let remainingEvidenceKeys = Self.derivedKeys(
                evidence: remainingEvidence,
                sources: remainingSources,
                entitlements: stayingEnts
            )
            let origChannel = original.planningRules?.paymentChannel?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let origIssuerKey = IssuerRegistry.canonicalKey(for: original.issuer)
            // Traceable remaining-side evidence, field-level support, and user locks prove remaining ownership;
            // unlocked generated terms copied from a mis-merged source must not circularly justify themselves.
            let lockedText = [
                original.isFieldProtected("benefit") ? original.benefit : "",
                original.isFieldProtected("path") ? (original.path ?? "") : "",
                original.isFieldProtected("planning_json") ? origChannel : "",
            ].joined(separator: " ")
            var remainingSupportedKeys = remainingEvidenceKeys.union(IssuerRegistry.extractEntityKeys(
                issuer: original.isFieldProtected("issuer") ? original.issuer : "",
                title: original.isFieldProtected("title") ? original.title : "",
                text: lockedText
            ))
            remainingSupportedKeys.formUnion(remainingEvidence.compactMap(\.supportedProviders).flatMap { $0 })
            if original.isFieldProtected("provider_keys_json") {
                remainingSupportedKeys.formUnion(original.providerKeys)
            }
            if !origIssuerKey.isEmpty {
                let remainingHasExplicitIssuerSupport = remainingEvidence.contains { $0.supportedFields?.contains("issuer") == true }
                let remainingHasVisualMedia = remainingSources.contains { $0.kind == .poster || !$0.assetHashes.isEmpty }
                    || remainingEvidence.contains { $0.assetHash != nil }
                    || !remainingAttachments.isEmpty
                let remainingContradictsIssuer = !remainingEvidenceKeys.isEmpty && !remainingEvidenceKeys.contains(origIssuerKey)
                if remainingHasExplicitIssuerSupport
                    || ((remainingEvidenceKeys.isEmpty || remainingHasVisualMedia) && !remainingContradictsIssuer) {
                    remainingSupportedKeys.insert(origIssuerKey)
                }
            }
            let splitExclusiveKeys = splitMaterialKeys.subtracting(remainingSupportedKeys)

            let splitIssuer = Self.inferSplitIssuer(
                originalIssuer: original.issuer,
                newTitle: newTitle,
                newBenefit: newBenefit,
                extractedEvidence: extractedEvidence,
                splitSources: splitSources,
                movingEntitlements: movingEnts
            )
            let splitCanonicalIssuer = IssuerRegistry.canonicalName(for: splitIssuer)
            let splitIssuerKey = IssuerRegistry.canonicalKey(for: splitIssuer)

            let splitTitle = newTitle ?? original.title
            let splitBenefit = newBenefit ?? (extractedEvidence.first?.note ?? original.benefit)
            let splitPath: String? = {
                guard let path = original.path else { return nil }
                if splitIssuerKey != origIssuerKey, !origIssuerKey.isEmpty {
                    let pathKeys = Set(IssuerRegistry.extractEntityKeys(issuer: "", title: "", text: path))
                    if pathKeys.contains(origIssuerKey) && !pathKeys.contains(splitIssuerKey) {
                        return nil
                    }
                }
                return path
            }()

            let splitVisibleKeys = Set(IssuerRegistry.extractEntityKeys(
                issuer: splitIssuer,
                title: splitTitle,
                text: "\(splitBenefit) \(splitPath ?? "")"
            ))
            let splitSupportedKeys = splitMaterialKeys.union(splitVisibleKeys)
            let splitProviderKeys: [String] = original.providerKeys.isEmpty
                ? []
                : original.providerKeys.filter { splitSupportedKeys.contains($0) }
            let splitEntityKeys = Array(splitVisibleKeys.union(splitProviderKeys)).sorted()

            let newOfferID = UUID().uuidString
            var splitOffer = OfferRecord(
                id: newOfferID,
                issuer: splitIssuer,
                canonicalIssuer: splitCanonicalIssuer,
                entityKeys: splitEntityKeys,
                providerKeys: splitProviderKeys,
                title: splitTitle,
                benefit: splitBenefit,
                category: original.category,
                audience: original.audience,
                cadence: original.cadence,
                deadline: original.deadline,
                path: splitPath,
                entries: EntryNormalizer.mergeAndSort(extractedEntries),
                attachments: SyncMergeRules.mergeAttachments(extractedAttachments, []),
                evidence: extractedEvidence,
                splitFromIds: [original.id],
                splitFromSourceIds: remainingSourceIds,
                sourceIds: Array(splitSourceIds).sorted(),
                trackedAt: nil,
                publishedAt: FieldClock.earliest(extractedEvidence.map(\.observedAt)) ?? now,
                syncDirty: true,
                localRevision: 1,
                createdAt: now,
                aiUpdatedAt: now,
                userFieldTs: [:]
            )
            splitOffer.evidence = splitOffer.supportedEvidence(from: splitOffer)
            OfferRecord.applySplitTrackingState(
                remaining: &original,
                splitOff: &splitOffer,
                stayingParts: stayingParts,
                movingParts: movingParts,
                now: now
            )
            try splitOffer.insert(db)
            for sourceID in splitSourceIds {
                try db.execute(sql: "UPDATE discovery_results SET offer_id = ? WHERE offer_id = ? AND source_id = ?",
                               arguments: [newOfferID, offerId, sourceID])
            }

            // Rederive remaining offer terms and eligibility using current-source field support, remaining evidence,
            // and user locks, removing only fields and qualification branches exclusively tied to split-off sources.
            let allRemainingTracked = remainingEvidence.allSatisfy { $0.supportedFields != nil }
            func remainingSupportsField(_ key: String) -> Bool {
                remainingEvidence.contains { $0.supportedFields?.contains(key) == true }
            }
            func splitExclusivelySupportsField(_ key: String) -> Bool {
                allRemainingTracked
                    && !remainingSupportsField(key)
                    && extractedEvidence.contains { $0.supportedFields?.contains(key) == true }
            }

            var remainingAICleaned = false
            if !original.isFieldProtected("benefit") {
                let splitExclusiveBenefitKey = !remainingSupportsField("benefit") && !splitExclusiveKeys.isEmpty
                    && !Set(IssuerRegistry.extractEntityKeys(issuer: "", title: "", text: original.benefit)).isDisjoint(with: splitExclusiveKeys)
                if (splitExclusivelySupportsField("benefit") || splitExclusiveBenefitKey),
                   let fallback = remainingEvidence.first(where: { $0.kind == .official && !$0.note.isEmpty })?.note
                    ?? remainingEvidence.first(where: { !$0.note.isEmpty })?.note {
                    original.benefit = fallback
                    remainingAICleaned = true
                }
            }
            if !original.isFieldProtected("path"), let path = original.path {
                let splitExclusivePathKey = !remainingSupportsField("path") && !splitExclusiveKeys.isEmpty
                    && !Set(IssuerRegistry.extractEntityKeys(issuer: "", title: "", text: path)).isDisjoint(with: splitExclusiveKeys)
                if splitExclusivelySupportsField("path") || splitExclusivePathKey {
                    original.path = nil
                    remainingAICleaned = true
                }
            }
            if !original.isFieldProtected("cadence"), original.cadence != nil, splitExclusivelySupportsField("cadence") {
                original.cadence = nil
                remainingAICleaned = true
            }
            if !original.isFieldProtected("deadline"), original.deadline != nil, splitExclusivelySupportsField("deadline") {
                original.deadline = nil
                remainingAICleaned = true
            }
            if !original.isFieldProtected("audience"), original.audience != .unknown, splitExclusivelySupportsField("audience") {
                original.audience = .unknown
                remainingAICleaned = true
            }
            if !original.isFieldProtected("provider_keys_json"), !original.providerKeys.isEmpty {
                let filtered = original.providerKeys.filter { remainingSupportedKeys.contains($0) }
                if filtered != original.providerKeys {
                    original.providerKeys = filtered
                    remainingAICleaned = true
                }
            }
            if let existingFit = original.fitPredicate {
                if existingFit.clauses.isEmpty {
                    if splitExclusivelySupportsField("fit_json") {
                        original.fitPredicate = nil
                        remainingAICleaned = true
                    }
                } else {
                    let keptClauses = existingFit.clauses.filter { clause in
                        if remainingEvidence.contains(where: { $0.supportedFitClauses?.contains(clause) == true }) {
                            return true
                        }
                        if allRemainingTracked,
                           extractedEvidence.contains(where: { $0.supportedFitClauses?.contains(clause) == true }) {
                            return false
                        }
                        if !splitExclusiveKeys.isEmpty {
                            let bankKey = clause.bank.map(IssuerRegistry.canonicalKey) ?? ""
                            if !bankKey.isEmpty {
                                return !splitExclusiveKeys.contains(bankKey)
                            }
                            if let net = clause.network {
                                return !splitExclusiveKeys.contains(net.rawValue)
                            }
                        }
                        return !splitExclusivelySupportsField("fit_json")
                    }
                    if keptClauses != existingFit.clauses {
                        original.fitPredicate = keptClauses.isEmpty
                            ? nil
                            : FitPredicate(
                                clauses: keptClauses,
                                exclusions: existingFit.exclusions,
                                hasUnmodeledCondition: existingFit.hasUnmodeledCondition,
                                unknownNotes: existingFit.unknownNotes
                            )
                        remainingAICleaned = true
                    }
                }
            }
            if remainingAICleaned {
                original.aiUpdatedAt = FieldClock.next(now, after: original.aiUpdatedAt)
            }

            original.evidence = remainingEvidence
            original.evidence = original.supportedEvidence(from: original)
            original.entries = EntryNormalizer.mergeAndSort(remainingEntries)
            original.attachments = SyncMergeRules.mergeAttachments(remainingAttachments, [])
            original.sourceIds = remainingSourceIds
            original.splitFromIds = Array(Set(original.splitFromIds + [newOfferID])).sorted()
            original.splitFromSourceIds = Array(Set(original.splitFromSourceIds + Array(splitSourceIds))).sorted()
            original.syncDirty = true
            original.localRevision += 1
            try original.update(db)

            // Transfer unambiguous participations once under the split offer's deterministic UUIDv5 scope ID.
            var ckDeletes: [PendingCKDelete] = []
            var movedPartIDMap: [String: String] = [:]
            for part in movingParts {
                let newPartID = DeterministicUUID.participationID(
                    offerId: newOfferID,
                    periodKey: part.periodKey,
                    subjectHoldingId: part.subjectHoldingId
                )
                var moved = part
                moved.id = newPartID
                moved.offerId = newOfferID
                moved.ckSystemFields = nil
                moved.aiUpdatedAt = now
                moved.syncDirty = true
                moved.localRevision = 1
                try moved.insert(db)
                try part.delete(db)
                movedPartIDMap[part.id] = newPartID
                ckDeletes.append(PendingCKDelete(recordType: "Participation", recordID: part.id))
            }

            // Re-point unambiguous entitlements in place (single transfer, never duplicated).
            for var ent in movingEnts {
                ent.linkedOfferId = newOfferID
                if let oldPID = ent.linkedParticipationId, let newPID = movedPartIDMap[oldPID] {
                    ent.linkedParticipationId = newPID
                }
                ent.systemUpdatedAt = now
                ent.syncDirty = true
                ent.localRevision += 1
                try ent.update(db)
            }

            // Reassign local receipt facts for split sources after business record moves.
            try ReceiptFact.reassign(from: offerId, to: newOfferID, sourceIDs: splitSourceIds, now: now, in: db)

            if !ckDeletes.isEmpty {
                try LocalKVStore.appendPendingCKDeletes(ckDeletes, in: db, now: now)
            }

            return (original, splitOffer)
        }
    }

    private static func derivedKeys(
        evidence: [OfferEvidence],
        sources: [SourceRecord],
        entitlements: [EntitlementRecord]
    ) -> Set<String> {
        var keys = Set<String>()
        for ev in evidence {
            if let speaker = ev.speaker, let matched = IssuerRegistry.matchSenderShortcode(speaker) {
                keys.insert(matched.key)
            }
            keys.formUnion(IssuerRegistry.extractEntityKeys(issuer: "", title: "", text: ev.note))
        }
        for src in sources {
            if let sender = src.senderId, let matched = IssuerRegistry.matchSenderShortcode(sender) {
                keys.insert(matched.key)
            }
            keys.formUnion(IssuerRegistry.extractEntityKeys(issuer: "", title: "", text: src.rawText))
        }
        for ent in entitlements {
            let key = IssuerRegistry.canonicalKey(for: ent.issuer)
            if !key.isEmpty { keys.insert(key) }
        }
        keys.remove("")
        return keys
    }

    private static func inferSplitIssuer(
        originalIssuer: String,
        newTitle: String?,
        newBenefit: String?,
        extractedEvidence: [OfferEvidence],
        splitSources: [SourceRecord],
        movingEntitlements: [EntitlementRecord]
    ) -> String {
        let origKey = IssuerRegistry.canonicalKey(for: originalIssuer)
        let evidenceKeys = derivedKeys(evidence: extractedEvidence, sources: splitSources, entitlements: movingEntitlements)
        let textKeys = Set(IssuerRegistry.extractEntityKeys(issuer: "", title: newTitle ?? "", text: newBenefit ?? ""))
        let allSplitKeys = evidenceKeys.union(textKeys)

        if !origKey.isEmpty, allSplitKeys.contains(origKey) {
            return originalIssuer
        }

        let entIssuerKeys = Set(movingEntitlements.map { IssuerRegistry.canonicalKey(for: $0.issuer) }.filter { !$0.isEmpty })
        if entIssuerKeys.count == 1, let onlyKey = entIssuerKeys.first {
            return IssuerRegistry.matchKnownIssuer(rawIssuer: onlyKey)?.canonicalName
                ?? movingEntitlements.first!.canonicalIssuer
        }

        let senderKeys = Set(
            splitSources.compactMap { $0.senderId.flatMap(IssuerRegistry.matchSenderShortcode)?.key }
            + extractedEvidence.compactMap { $0.speaker.flatMap(IssuerRegistry.matchSenderShortcode)?.key }
        )
        if senderKeys.count == 1, let onlyKey = senderKeys.first,
           let known = IssuerRegistry.matchKnownIssuer(rawIssuer: onlyKey) {
            return known.canonicalName
        }

        func pickUnique(from keys: Set<String>) -> String? {
            let known = keys.compactMap { IssuerRegistry.matchKnownIssuer(rawIssuer: $0) }
            for domain in [IssuerDomain.bank, .airline, .payment, .cardNetwork, .merchant] {
                let matches = known.filter { $0.domain == domain }
                if matches.count == 1 { return matches[0].canonicalName }
                if matches.count > 1 { return nil }
            }
            return nil
        }
        if let picked = pickUnique(from: textKeys) { return picked }
        if let picked = pickUnique(from: evidenceKeys) { return picked }

        return originalIssuer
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
                try ReceiptFact.retire(offerID: offer.id, in: db)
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
        guard ["title", "benefit", "deadline", "cadence", "path", "audience", "category", "provider_keys_json"].allSatisfy({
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
