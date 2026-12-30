import Foundation
import GRDB

extension OfferRepository {
    // MARK: - Evidence Split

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
            for rf in offerReceiptFacts where rf.decision == .applied || rf.decision == .pending {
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
                evidenceKeys: splitEvidenceKeys,
                textKeys: splitTextKeys,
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
                attachments: LocalMerge.mergeAttachments(extractedAttachments, []),
                evidence: extractedEvidence,
                splitFromIds: [original.id],
                splitFromSourceIds: remainingSourceIds,
                sourceIds: Array(splitSourceIds).sorted(),
                trackedAt: nil,
                publishedAt: FieldClock.earliest(extractedEvidence.map(\.observedAt)) ?? now,
                createdAt: now,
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

            if !original.isFieldProtected("benefit") {
                let splitExclusiveBenefitKey = !remainingSupportsField("benefit") && !splitExclusiveKeys.isEmpty
                    && !Set(IssuerRegistry.extractEntityKeys(issuer: "", title: "", text: original.benefit)).isDisjoint(with: splitExclusiveKeys)
                if (splitExclusivelySupportsField("benefit") || splitExclusiveBenefitKey),
                   let fallback = remainingEvidence.first(where: { $0.kind == .official && !$0.note.isEmpty })?.note
                    ?? remainingEvidence.first(where: { !$0.note.isEmpty })?.note {
                    original.benefit = fallback
                }
            }
            if !original.isFieldProtected("path"), let path = original.path {
                let splitExclusivePathKey = !remainingSupportsField("path") && !splitExclusiveKeys.isEmpty
                    && !Set(IssuerRegistry.extractEntityKeys(issuer: "", title: "", text: path)).isDisjoint(with: splitExclusiveKeys)
                if splitExclusivelySupportsField("path") || splitExclusivePathKey {
                    original.path = nil
                }
            }
            if !original.isFieldProtected("cadence"), original.cadence != nil, splitExclusivelySupportsField("cadence") {
                original.cadence = nil
            }
            if !original.isFieldProtected("deadline"), original.deadline != nil, splitExclusivelySupportsField("deadline") {
                original.deadline = nil
            }
            if !original.isFieldProtected("audience"), original.audience != .unknown, splitExclusivelySupportsField("audience") {
                original.audience = .unknown
            }
            if !original.isFieldProtected("provider_keys_json"), !original.providerKeys.isEmpty {
                let filtered = original.providerKeys.filter { remainingSupportedKeys.contains($0) }
                if filtered != original.providerKeys {
                    original.providerKeys = filtered
                }
            }
            if let existingFit = original.fitPredicate {
                if existingFit.clauses.isEmpty {
                    if splitExclusivelySupportsField("fit_json") {
                        original.fitPredicate = nil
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
                    }
                }
            }
            original.evidence = remainingEvidence
            original.evidence = original.supportedEvidence(from: original)
            original.entries = EntryNormalizer.mergeAndSort(remainingEntries)
            original.attachments = LocalMerge.mergeAttachments(remainingAttachments, [])
            original.sourceIds = remainingSourceIds
            original.splitFromIds = Array(Set(original.splitFromIds + [newOfferID])).sorted()
            original.splitFromSourceIds = Array(Set(original.splitFromSourceIds + Array(splitSourceIds))).sorted()
            try original.update(db)

            let referenceDay = ISO8601Timestamp.civilDate(from: now)
                ?? CalendarPlanner.civilDate(of: Date(), in: ISO8601Timestamp.shanghaiTimeZone)
            var affectedPeriods = Set<String>()

            // Transfer unambiguous participations once under the split offer's deterministic UUIDv5 scope ID.
            var movedPartIDMap: [String: String] = [:]
            var participationIDMap: [String: (id: String, subjectHoldingId: String?)] = [:]
            var movedParts: [ParticipationRecord] = []
            for part in movingParts {
                affectedPeriods.insert(part.periodKey)
                let newPartID = DeterministicUUID.participationID(
                    offerId: newOfferID,
                    periodKey: part.periodKey,
                    subjectHoldingId: part.subjectHoldingId
                )
                var moved = part
                moved.id = newPartID
                moved.offerId = newOfferID
                try moved.insert(db)
                try part.delete(db)
                movedPartIDMap[part.id] = newPartID
                participationIDMap[part.id] = (newPartID, moved.subjectHoldingId)
                movedParts.append(moved)
            }

            let movedPeriods = Set(movingParts.map(\.periodKey))
            let stayingPeriods = Set(stayingParts.map(\.periodKey))
            let stayingOnlyPeriods = stayingPeriods.subtracting(movedPeriods)
            let batchSuffix: (ParticipationRecord) -> String = { part in
                if let card = part.subjectHoldingId, !card.isEmpty {
                    return "\(part.periodKey):\(card)"
                }
                return part.periodKey
            }
            let stayingOnlySuffixes = Set(stayingParts.map(batchSuffix)).subtracting(movingParts.map(batchSuffix))

            // Re-point unambiguous entitlements in place (single transfer, never duplicated)
            // and migrate rolling spend batch identities onto the split offer.
            for var ent in movingEnts {
                if let period = WalletRepository.nonEmpty(ent.periodKey) {
                    affectedPeriods.insert(period)
                }
                ent.linkedOfferId = newOfferID
                if let oldPID = ent.linkedParticipationId, let newPID = movedPartIDMap[oldPID] {
                    ent.linkedParticipationId = newPID
                }
                _ = Self.migrateRollingSpendBatches(
                    on: &ent,
                    from: offerId,
                    to: newOfferID,
                    excludedPeriods: stayingOnlyPeriods,
                    excludedBatchSuffixes: stayingOnlySuffixes,
                    asOf: referenceDay,
                    now: now
                )
                try ent.update(db)
            }

            if !movedParts.isEmpty {
                for moved in movedParts {
                    try WalletRepository.syncLinkedRollingPoolsInTransaction(
                        for: splitOffer,
                        participation: moved,
                        fallbackCutoff: referenceDay,
                        asOf: referenceDay,
                        origin: .official,
                        now: now,
                        in: db
                    )
                }
                // Clean up or resync rolling pools left behind on `original` for any period/card whose participation moved.
                let stayingRollingPools = try EntitlementRecord
                    .filter(Column("deleted_at") == nil)
                    .filter(Column("family") == WalletFamily.allowancePool.rawValue)
                    .filter(Column("linked_offer_id") == offerId)
                    .fetchAll(db)
                    .filter { $0.usesRollingBatches && !$0.isFormerlyLimitedAllowancePool }
                for pool in stayingRollingPools {
                    for moved in movedParts {
                        let period = moved.periodKey
                        let staleBatchIDs: [String] = {
                            var ids = [WalletRepository.rollingSpendBatchID(
                                offerId: offerId,
                                periodKey: period,
                                subjectHoldingId: moved.subjectHoldingId
                            )]
                            let legacyID = "spend:\(offerId):\(period)"
                            if !ids.contains(legacyID) {
                                let hasCompatibleStaying = stayingParts.contains { part in
                                    guard part.periodKey == period else { return false }
                                    guard let card = part.subjectHoldingId else { return pool.isUnrestrictedAllowancePool }
                                    return pool.isUnrestrictedAllowancePool || pool.linkedHoldingIds.contains(card)
                                }
                                if !hasCompatibleStaying {
                                    ids.append(legacyID)
                                }
                            }
                            return ids
                        }()
                        let hasExactStaying = stayingParts.contains {
                            $0.periodKey == period && $0.subjectHoldingId == moved.subjectHoldingId
                        }
                        if !hasExactStaying {
                            let parts = period.split(separator: "-")
                            let year = (parts.count == 2 ? Int(parts[0]) : nil) ?? referenceDay.year
                            for staleID in staleBatchIDs {
                                let freshPool = try EntitlementRecord.fetchOne(db, key: pool.id) ?? pool
                                let logKey = "rolling-grant:\(staleID)"
                                let hasStaleBatch = freshPool.buckets.contains { $0.kind == .redeemableExpiry && $0.batchID == staleID }
                                    || freshPool.ledger.contains { $0.originKey == logKey && $0.deletedAt == nil }
                                if hasStaleBatch {
                                    try WalletRepository.syncSpendEarnedRollingBatchInTransaction(
                                        entitlementId: pool.id,
                                        batchID: staleID,
                                        label: "",
                                        earnedQuantity: nil,
                                        availableFrom: referenceDay,
                                        expiresAt: referenceDay,
                                        periodYear: year,
                                        asOf: referenceDay,
                                        origin: .official,
                                        now: now,
                                        in: db
                                    )
                                }
                            }
                        }
                    }
                    for period in movedPeriods.sorted() {
                        let compatibleStaying = stayingParts.filter { part in
                            guard part.periodKey == period else { return false }
                            guard let card = part.subjectHoldingId else { return pool.isUnrestrictedAllowancePool }
                            return pool.isUnrestrictedAllowancePool || pool.linkedHoldingIds.contains(card)
                        }
                        for part in compatibleStaying {
                            try WalletRepository.syncLinkedRollingPoolsInTransaction(
                                for: original,
                                participation: part,
                                fallbackCutoff: referenceDay,
                                asOf: referenceDay,
                                origin: .official,
                                now: now,
                                in: db
                            )
                        }
                    }
                }
            }

            // Reassign local receipt facts for split sources and reconcile all affected reward scopes.
            let reassignedPeriods = try ReceiptFact.reassign(
                from: offerId,
                to: newOfferID,
                sourceIDs: splitSourceIds,
                participationIDMap: participationIDMap,
                now: now,
                in: db
            )
            for period in affectedPeriods.subtracting(reassignedPeriods).sorted() {
                for targetOffer in [offerId, newOfferID] {
                    try WalletRepository.reconcileRewards(offerId: targetOffer, periodKey: period, now: now, in: db)
                }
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
        evidenceKeys: Set<String>,
        textKeys: Set<String>,
        extractedEvidence: [OfferEvidence],
        splitSources: [SourceRecord],
        movingEntitlements: [EntitlementRecord]
    ) -> String {
        let origKey = IssuerRegistry.canonicalKey(for: originalIssuer)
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
}
