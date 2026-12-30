import Foundation
import GRDB

extension OfferRepository {
    // MARK: - Mac-Only Flat Offer Consolidation (Merge & Evidence Split)

    /// Local flat evidence absorption: absorbs Offer B into Offer A, promotes richer non-user-locked fields,
    /// reconciles `entitlements.linked_offer_id` and `participations` (under A's deterministic UUIDv5 ID),
    /// and hard-deletes B.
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

            let referenceDay = ISO8601Timestamp.civilDate(from: now)
                ?? CalendarPlanner.civilDate(of: Date(), in: ISO8601Timestamp.shanghaiTimeZone)
            var affectedPeriods = Set<String>()

            // 3. Reconcile entitlements.linked_offer_id (B -> A) and migrate rolling spend batch identities.
            let linkedEntitlements = try EntitlementRecord
                .filter(Column("linked_offer_id") == bId)
                .fetchAll(db)
            var migratedEntitlementIDs = Set<String>()
            for var ent in linkedEntitlements {
                if let period = WalletRepository.nonEmpty(ent.periodKey) {
                    affectedPeriods.insert(period)
                }
                ent.linkedOfferId = aId
                _ = Self.migrateRollingSpendBatches(
                    on: &ent,
                    from: bId,
                    to: aId,
                    asOf: referenceDay,
                    now: now
                )
                try ent.update(db)
                migratedEntitlementIDs.insert(ent.id)
            }
            let existingTargetPools = try EntitlementRecord
                .filter(Column("linked_offer_id") == aId && Column("family") == WalletFamily.allowancePool.rawValue)
                .fetchAll(db)
            for var pool in existingTargetPools where !migratedEntitlementIDs.contains(pool.id) {
                if Self.migrateRollingSpendBatches(
                    on: &pool,
                    from: bId,
                    to: aId,
                    asOf: referenceDay,
                    now: now
                ) {
                    try pool.update(db)
                }
            }

            // 4. Reconcile campaign tracking intent and participations (B -> A under A's deterministic UUIDv5 scope ID)
            let bParts = try ParticipationRecord
                .filter(Column("offer_id") == bId)
                .fetchAll(db)
            let hadTrackingConflict = (target.trackingState.isExplicitlyStopped && absorbed.trackingState.isTracked)
                || (absorbed.trackingState.isExplicitlyStopped && target.trackingState.isTracked)
            let trackingChoice: MergeFieldChoice? = hadTrackingConflict ? resolution?.fieldChoices["tracked_at"] : nil
            target.applyMergedTracking(
                from: absorbed,
                keepTargetOnConflict: trackingChoice.map { $0 == .keepTarget },
                now: now
            )
            try target.update(db)

            var consolidatedParts: [ParticipationRecord] = []
            var participationIDMap: [String: (id: String, subjectHoldingId: String?)] = [:]
            for bPart in bParts {
                affectedPeriods.insert(bPart.periodKey)
                let targetPartID = DeterministicUUID.participationID(
                    offerId: aId,
                    periodKey: bPart.periodKey,
                    subjectHoldingId: bPart.subjectHoldingId
                )
                let existing = try ParticipationRecord.fetchOne(db, key: targetPartID)
                var moved = Self.consolidatePeriod(existing, with: bPart, offer: target, choice: trackingChoice)
                moved.id = targetPartID
                moved.offerId = target.id
                if existing != nil {
                    try WalletRepository.deduplicateConsolidatedAutoSpend(participation: &moved, in: db)
                }
                try moved.save(db)
                consolidatedParts.append(moved)
                participationIDMap[bPart.id] = (targetPartID, moved.subjectHoldingId)
                // Re-point any entitlements referencing B's old participation ID
                try db.execute(
                    sql: "UPDATE entitlements SET linked_participation_id = ? WHERE linked_participation_id = ?",
                    arguments: [targetPartID, bPart.id]
                )
                try bPart.delete(db)
            }
            if target.trackingState.isExplicitlyStopped {
                try WalletRepository.stopAllParticipations(for: target.id, now: now, in: db)
            }
            target = try OfferRecord.fetchOne(db, key: aId) ?? target

            for moved in consolidatedParts {
                try WalletRepository.syncLinkedRollingPoolsInTransaction(
                    for: target,
                    participation: moved,
                    fallbackCutoff: referenceDay,
                    asOf: referenceDay,
                    origin: .official,
                    now: now,
                    in: db
                )
            }

            // 5. Reassign local receipt facts, reconcile all affected reward scopes, update discovery results, and hard-delete B
            let reassignedPeriods = try ReceiptFact.reassign(
                from: bId,
                to: aId,
                sourceIDs: nil,
                participationIDMap: participationIDMap,
                now: now,
                in: db
            )
            for period in affectedPeriods.subtracting(reassignedPeriods).sorted() {
                try WalletRepository.reconcileRewards(offerId: aId, periodKey: period, now: now, in: db)
            }
            try db.execute(sql: "UPDATE discovery_results SET offer_id = ? WHERE offer_id = ?", arguments: [aId, bId])
            try absorbed.delete(db)
            return target
        }
    }

    /// Rewrites `"spend:\(oldOfferId):<period>[:<holdingId>]"` buckets and
    /// `"rolling-grant:spend:\(oldOfferId):<period>[:<holdingId>]"` ledger entries on a rolling allowance pool
    /// to `newOfferId` during offer merge or split.
    static func migrateRollingSpendBatches(
        on pool: inout EntitlementRecord,
        from oldOfferId: String,
        to newOfferId: String,
        excludedPeriods: Set<String> = [],
        excludedBatchSuffixes: Set<String> = [],
        asOf referenceDay: CivilDate,
        now: String
    ) -> Bool {
        guard pool.family == .allowancePool, pool.usesRollingBatches else { return false }
        let oldBatchPrefix = "spend:\(oldOfferId):"
        let oldLogPrefix = "rolling-grant:spend:\(oldOfferId):"
        var changed = false

        func isExcluded(suffix: String) -> Bool {
            if excludedBatchSuffixes.contains(suffix) { return true }
            let periodKey = suffix.split(separator: ":", maxSplits: 1).first.map(String.init) ?? suffix
            return excludedPeriods.contains(periodKey)
        }

        let existingBuckets = pool.buckets
        let existingNewBatchIDs = Set(existingBuckets.compactMap { bucket -> String? in
            guard bucket.kind == .redeemableExpiry,
                  let bid = bucket.batchID,
                  bid.hasPrefix("spend:\(newOfferId):") else { return nil }
            return bid
        })
        var migratedBuckets: [EntitlementBucket] = []
        migratedBuckets.reserveCapacity(existingBuckets.count)
        for bucket in existingBuckets {
            guard bucket.kind == .redeemableExpiry,
                  let bid = bucket.batchID,
                  bid.hasPrefix(oldBatchPrefix) else {
                migratedBuckets.append(bucket)
                continue
            }
            let suffix = String(bid.dropFirst(oldBatchPrefix.count))
            changed = true
            if isExcluded(suffix: suffix) {
                continue
            }
            let newBatchID = "spend:\(newOfferId):\(suffix)"
            if existingNewBatchIDs.contains(newBatchID) {
                continue
            }
            migratedBuckets.append(
                EntitlementBucket(
                    label: bucket.label,
                    quantity: bucket.quantity,
                    availableFrom: bucket.availableFrom,
                    expiresAt: bucket.expiresAt,
                    kind: bucket.kind,
                    batchID: newBatchID
                )
            )
        }

        let existingLogs = pool.ledger
        var migratedLogs: [EntitlementLogEntry] = []
        migratedLogs.reserveCapacity(existingLogs.count)
        var targetIndexByOriginKey: [String: Int] = [:]
        for log in existingLogs {
            guard let ok = log.originKey, ok.hasPrefix(oldLogPrefix) else {
                if let ok = log.originKey {
                    targetIndexByOriginKey[ok] = migratedLogs.count
                }
                migratedLogs.append(log)
                continue
            }
            let suffix = String(ok.dropFirst(oldLogPrefix.count))
            if isExcluded(suffix: suffix) {
                var tombstoned = log
                if tombstoned.deletedAt == nil {
                    tombstoned.deletedAt = now
                    changed = true
                }
                migratedLogs.append(tombstoned)
                continue
            }
            changed = true
            let newOriginKey = "rolling-grant:spend:\(newOfferId):\(suffix)"
            let rewritten = EntitlementLogEntry(
                originKey: newOriginKey,
                kind: log.kind,
                deltaMinorUnits: log.deltaMinorUnits,
                unit: log.unit,
                effectiveAt: log.effectiveAt,
                origin: log.origin,
                sourceId: log.sourceId,
                sourceBlock: log.sourceBlock,
                createdAt: log.createdAt,
                deletedAt: log.deletedAt
            )
            if let existingIdx = targetIndexByOriginKey[newOriginKey] {
                if migratedLogs[existingIdx].deletedAt != nil && rewritten.deletedAt == nil {
                    migratedLogs[existingIdx] = rewritten
                }
            } else {
                targetIndexByOriginKey[newOriginKey] = migratedLogs.count
                migratedLogs.append(rewritten)
            }
        }

        guard changed else { return false }
        pool.buckets = migratedBuckets
        pool.ledger = migratedLogs
        WalletRepository.syncRollingPoolExpiry(&pool, asOf: referenceDay)
        return true
    }

    /// Move and collision use one rule: merge unrelated data normally while retaining the selected
    /// active plan's tracking and reminder choice as a unit.
    private static func consolidatePeriod(
        _ existing: ParticipationRecord?, with incoming: ParticipationRecord,
        offer: OfferRecord, choice: MergeFieldChoice?
    ) -> ParticipationRecord {
        var result = existing.map { LocalMerge.consolidateParticipation($0, incoming) } ?? incoming
        guard offer.trackingState.isTracked else { return result }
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
                result.trackingSource = selected.trackingSource == .none ? .explicit : selected.trackingSource
                result.reminderLevel = selected.reminderLevel
            }
        }
        if result.trackingEnabled && choice != nil {
            result.trackingSource = .explicit
        }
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
            switch (target.isFieldProtected(key), absorbed.isFieldProtected(key)) {
            case (true, true):
                if target[keyPath: path] == absorbed[keyPath: path] {
                    keepLatestStamp(key)
                } else {
                    resolveConflict(key, path, display: display)
                }
            case (true, false):
                mergedTS[key] = aTS[key]
            case (false, true):
                target[keyPath: path] = absorbed[keyPath: path]
                mergedTS[key] = advanceStamp(key)
            case (false, false):
                break
            }
        }

        func reconcileOptionalDecision<T: Equatable>(
            _ key: String,
            _ path: WritableKeyPath<OfferRecord, T?>,
            trackLock: Bool = false,
            display: (OfferRecord) -> String?
        ) {
            let aVal = target[keyPath: path]
            let bVal = absorbed[keyPath: path]
            let aLocked = trackLock && aTS[key] != nil
            let bLocked = trackLock && bTS[key] != nil
            if aVal == bVal {
                if trackLock { keepLatestStamp(key) }
            } else if aLocked && bLocked {
                resolveConflict(key, path, display: display)
            } else if aLocked {
                mergedTS[key] = aTS[key]
            } else if bLocked {
                target[keyPath: path] = bVal
                mergedTS[key] = advanceStamp(key)
            } else if aVal != nil && bVal == nil {
                // Neither locked; retain target's non-nil value.
            } else if aVal == nil && bVal != nil {
                target[keyPath: path] = bVal
                if trackLock { mergedTS[key] = advanceStamp(key) }
            } else if let picked = resolution?.fieldChoices[key] {
                if picked == .keepAbsorbed { target[keyPath: path] = bVal }
                if trackLock { mergedTS[key] = advanceStamp(key) }
            } else {
                conflicts.append(OfferMergeConflict(
                    field: key,
                    targetValue: display(target),
                    absorbedValue: display(absorbed)
                ))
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

        reconcileOptionalDecision("planning_json", \.planningRules, trackLock: true) { $0.planningJSON }

        // Personal notes: distinct non-empty notes across two offers require explicit resolution via `resolution.userNotes`.
        let aTrim = target.userNotes?.trimmingCharacters(in: .whitespacesAndNewlines)
        let bTrim = absorbed.userNotes?.trimmingCharacters(in: .whitespacesAndNewlines)
        let aHasNote = (aTrim?.isEmpty == false)
        let bHasNote = (bTrim?.isEmpty == false)
        if !aHasNote && !bHasNote {
            // Both empty.
        } else if !aHasNote && bHasNote {
            target.userNotes = absorbed.userNotes
        } else if !bHasNote || aTrim == bTrim {
            // Keep target note.
        } else if let notesChoice = resolution?.userNotes {
            switch notesChoice {
            case .keepTarget: break
            case .keepAbsorbed: target.userNotes = absorbed.userNotes
            case .combine(let separator): target.userNotes = "\(aTrim!)\(separator)\(bTrim!)"
            case .custom(let custom): target.userNotes = custom
            }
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

        // Tracking state conflict check (applied once with participations in mergeOffers).
        let aTrack = target.trackingState
        let bTrack = absorbed.trackingState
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
    static func absorb(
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
        target.attachments = LocalMerge.mergeAttachments(target.attachments, absorbed.attachments)
        target.sourceIds = Array(Set(target.sourceIds + absorbed.sourceIds)).sorted()
        target.entityKeys = Array(Set(target.entityKeys + absorbed.entityKeys)).sorted()
        target.mergeChangeHistory(from: absorbed.changeHistory)
        if allowTermPromotion, !target.isFieldProtected("provider_keys_json"), !absorbed.providerKeys.isEmpty {
            target.providerKeys = target.providerKeys + absorbed.providerKeys
        }

        let changeSourceId = sameSourceRevisionSourceID
            ?? incomingEvidence.first(where: { $0.kind == .official })?.sourceId
            ?? absorbed.sourceIds.first
            ?? incomingEvidence.first?.sourceId

        // 2. Promote richer non-user-locked display fields (filling missing terms, upgrading
        //    community/personal-stub cards with official evidence, or applying newer official / same-source revision amendments)
        if allowTermPromotion {
            func applyPromoted<T: Equatable>(
                _ key: String,
                _ path: WritableKeyPath<OfferRecord, T>,
                value: T,
                display: (T) -> String?
            ) {
                let existing = target[keyPath: path]
                if target.isFieldProtected(key) {
                    if let onBlockedUpdate {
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
                if existing != value {
                    let prevDisplay = display(existing)
                    let nextDisplay = display(value)
                    target[keyPath: path] = value
                    target.appendFieldChange(
                        field: key,
                        previous: prevDisplay,
                        current: nextDisplay,
                        changedAt: now,
                        sourceId: changeSourceId
                    )
                }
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
                applyPromoted("audience", \.audience, value: absorbed.audience) { $0 == .unknown ? nil : $0.rawValue }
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

        target.evidence = LocalMerge.mergeEvidence(
            target.supportedEvidence(from: targetBefore),
            target.supportedEvidence(from: absorbed, promote: allowTermPromotion)
        )

        target.publishedAt = FieldClock.earliest(target.publishedAt, absorbed.publishedAt)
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

    static func refreshEntityKeys(on offer: inout OfferRecord) {
        let currentKeys = IssuerRegistry.extractEntityKeys(
            issuer: offer.issuer,
            title: offer.title,
            text: "\(offer.benefit) \(offer.path ?? "")"
        )
        offer.entityKeys = Array(Set(offer.entityKeys + currentKeys + offer.providerKeys)).sorted()
    }

    static func discoveryResultID(sourceID: String, card: DiscoverCard) -> String {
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
    static func matchingPersonalReceiptStub(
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

    static func computeTermChanges(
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
}
