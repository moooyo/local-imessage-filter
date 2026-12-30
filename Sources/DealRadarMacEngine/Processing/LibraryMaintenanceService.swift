import DealRadarAI
import DealRadarCore
import Foundation
import GRDB

public struct LibraryCleanupReport: Equatable, Sendable {
    public let initialActiveOffers: Int
    public let softDeletedNoiseOffers: Int
    public let normalizedCategories: Int
    public let normalizedDeadlines: Int
    public let normalizedIssuers: Int
    public let mergedDuplicateOffers: Int
    public let softDeletedFalseClaimEntitlements: Int
    public let finalActiveOffers: Int

    public init(
        initialActiveOffers: Int,
        softDeletedNoiseOffers: Int,
        normalizedCategories: Int,
        normalizedDeadlines: Int,
        normalizedIssuers: Int,
        mergedDuplicateOffers: Int,
        softDeletedFalseClaimEntitlements: Int,
        finalActiveOffers: Int
    ) {
        self.initialActiveOffers = initialActiveOffers
        self.softDeletedNoiseOffers = softDeletedNoiseOffers
        self.normalizedCategories = normalizedCategories
        self.normalizedDeadlines = normalizedDeadlines
        self.normalizedIssuers = normalizedIssuers
        self.mergedDuplicateOffers = mergedDuplicateOffers
        self.softDeletedFalseClaimEntitlements = softDeletedFalseClaimEntitlements
        self.finalActiveOffers = finalActiveOffers
    }
}

/// Lossless offline maintenance pass over an existing local library:
/// 1. Re-applies `DiscoverCodec.normalizeAndFilterCard` to non-manual, untouched offers:
///    - Soft-deletes noise offers into the 30-day trash (reversible).
///    - Normalizes unlocked `category`, `deadline`, `canonicalIssuer`, `entityKeys`, and `providerKeys`
///      without recording artificial user-edit locks.
/// 2. Deterministically merges duplicate active offers using `HardCandidateFilter.selectCandidates`
///    + `HardCandidateFilter.deterministicOfferMatch` via `OfferRepository.mergeOffers`.
/// 3. Soft-deletes obvious non-reward `claimable` entitlements (card upgrade marketing / e-commerce gift card binds).
public enum LibraryMaintenanceService {
    @discardableResult
    public static func cleanupExistingLibrary(
        container: DatabaseContainer,
        attachmentStore: AttachmentStore? = nil,
        now: String = ISO8601Timestamp.string()
    ) throws -> LibraryCleanupReport {
        try cleanupExistingLibraryWithSurvivors(container: container, attachmentStore: attachmentStore, now: now).report
    }

    private static func cleanupExistingLibraryWithSurvivors(
        container: DatabaseContainer,
        attachmentStore: AttachmentStore?,
        now: String
    ) throws -> (report: LibraryCleanupReport, survivors: [OfferRecord]) {
        let offerRepo = OfferRepository(container: container)
        let sourceRepo = SourceRepository(container: container)
        let initialOffers = try offerRepo.fetchActiveOffers()
        let initialCount = initialOffers.count

        // Preload sources and active personal references to guard user-touched/referenced offers.
        let allSourceIDs = Array(Set(initialOffers.filter { !$0.isManual }.flatMap(\.sourceIds)))
        let sourcesByID = (try? sourceRepo.fetchSources(ids: allSourceIDs)) ?? [:]
        let referencedOfferIDs = try container.writer.read { try fetchReferencedOfferIDs(in: $0) }

        func isPureCheckoutSource(_ source: SourceRecord) -> Bool {
            guard source.kind != .manual && source.kind != .poster else { return false }
            if !source.rawText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               VisionPosterAnalyzer.isCheckoutScreenText(source.rawText) {
                return true
            }
            if let attachmentStore, !source.assetHashes.isEmpty {
                var checkedAny = false
                for raw in source.assetHashes {
                    let parts = raw.split(separator: ".", maxSplits: 1)
                    guard parts.count == 2 else { continue }
                    let ref = AttachmentRef(sha256: String(parts[0]), ext: String(parts[1]), role: .poster, sourceId: source.id)
                    guard let data = try? attachmentStore.readData(for: ref), !data.isEmpty else { continue }
                    checkedAny = true
                    if !VisionPosterAnalyzer.isCheckoutScreenshot(data, assetHash: ref.sha256) {
                        return false
                    }
                }
                return checkedAny
            }
            return false
        }

        struct Phase1Patch {
            let offerId: String
            let normalized: DiscoverCard
        }

        // Phase 1: Post-filter noise and compute unlocked category / deadline / issuer normalizations.
        var candidateDeleteIDs: [String] = []
        var candidatePatches: [Phase1Patch] = []
        for offer in initialOffers {
            guard !offer.isManual else { continue }
            let draft = DiscoverCard(
                issuer: offer.issuer,
                title: offer.title,
                benefit: offer.benefit,
                category: offer.category,
                audience: offer.audience,
                cadence: offer.cadence,
                deadline: offer.deadline,
                path: offer.path
            )
            let isUserTouched = isOfferRowUserTouched(offer) || referencedOfferIDs.contains(offer.id)
            let backingSources = offer.sourceIds.compactMap { sourcesByID[$0] }

            if !isUserTouched, !backingSources.isEmpty, backingSources.allSatisfy(isPureCheckoutSource) {
                candidateDeleteIDs.append(offer.id)
                continue
            }

            let sourceText = assembleSourceText(from: backingSources)
            let hasPosterImages = !offer.attachments.isEmpty || backingSources.contains { !$0.assetHashes.isEmpty }
            guard let normalized = DiscoverCodec.normalizeAndFilterCard(
                draft,
                receivedAt: offer.publishedAt,
                sourceText: sourceText,
                hasPosterImages: hasPosterImages
            ) else {
                if !isUserTouched {
                    candidateDeleteIDs.append(offer.id)
                }
                continue
            }

            var preview = offer
            var wouldChange = false
            if !offer.isFieldProtected("issuer"), preview.issuer != normalized.issuer {
                preview.issuer = normalized.issuer
                wouldChange = true
            }
            if !offer.isFieldProtected("category"), preview.category != normalized.category {
                preview.category = normalized.category
                wouldChange = true
            }
            if !offer.isFieldProtected("deadline"), preview.deadline != normalized.deadline {
                preview.deadline = normalized.deadline
                wouldChange = true
            }
            let previewCanonical = IssuerRegistry.canonicalName(for: preview.issuer)
            let previewEntityKeys = Array(Set(
                preview.entityKeys + IssuerRegistry.extractEntityKeys(
                    issuer: preview.issuer,
                    title: preview.title,
                    text: "\(preview.benefit) \(preview.path ?? "")"
                )
            )).sorted()
            let previewProviderKeys = Array(OfferVisibility.providerKeys(for: preview)).sorted()
            if preview.canonicalIssuer != previewCanonical
                || preview.entityKeys != previewEntityKeys
                || (!offer.isFieldProtected("provider_keys_json") && preview.providerKeys != previewProviderKeys) {
                wouldChange = true
            }

            if wouldChange {
                candidatePatches.append(Phase1Patch(offerId: offer.id, normalized: normalized))
            }
        }

        var softDeletedNoise = 0
        var normalizedCategories = 0
        var normalizedDeadlines = 0
        var normalizedIssuers = 0
        var actuallyDeletedIDs = Set<String>()
        var skippedInactiveIDs = Set<String>()
        var actuallyUpdatedByID: [String: OfferRecord] = [:]

        if !candidateDeleteIDs.isEmpty || !candidatePatches.isEmpty {
            let deleteIDs = candidateDeleteIDs
            let patches = candidatePatches
            try container.writer.write { db in
                // Re-fetch each latest row inside the write transaction so concurrent user edits,
                // favorites, notes, locks, or new references recorded during OCR are never clobbered.
                for id in deleteIDs {
                    guard let fresh = try OfferRecord.fetchOne(db, key: id), fresh.deletedAt == nil else {
                        skippedInactiveIDs.insert(id)
                        continue
                    }
                    guard !isOfferRowUserTouched(fresh),
                          !(try hasActiveOfferReferences(offerId: id, in: db)) else {
                        continue
                    }
                    try db.execute(
                        sql: "UPDATE offers SET deleted_at = ? WHERE id = ? AND deleted_at IS NULL",
                        arguments: [now, id]
                    )
                    if db.changesCount > 0 {
                        actuallyDeletedIDs.insert(id)
                        softDeletedNoise += 1
                    }
                }

                for patch in patches {
                    guard var fresh = try OfferRecord.fetchOne(db, key: patch.offerId), fresh.deletedAt == nil else {
                        skippedInactiveIDs.insert(patch.offerId)
                        continue
                    }
                    guard !fresh.isManual else { continue }
                    var changed = false
                    if !fresh.isFieldProtected("issuer"), fresh.issuer != patch.normalized.issuer {
                        fresh.issuer = patch.normalized.issuer
                        changed = true
                    }
                    if !fresh.isFieldProtected("category"), fresh.category != patch.normalized.category {
                        fresh.category = patch.normalized.category
                        normalizedCategories += 1
                        changed = true
                    }
                    if !fresh.isFieldProtected("deadline"), fresh.deadline != patch.normalized.deadline {
                        fresh.deadline = patch.normalized.deadline
                        normalizedDeadlines += 1
                        changed = true
                    }

                    let newCanonical = IssuerRegistry.canonicalName(for: fresh.issuer)
                    let newEntityKeys = Array(Set(
                        fresh.entityKeys + IssuerRegistry.extractEntityKeys(
                            issuer: fresh.issuer,
                            title: fresh.title,
                            text: "\(fresh.benefit) \(fresh.path ?? "")"
                        )
                    )).sorted()
                    let newProviderKeys = Array(OfferVisibility.providerKeys(for: fresh)).sorted()

                    if fresh.canonicalIssuer != newCanonical {
                        fresh.canonicalIssuer = newCanonical
                        normalizedIssuers += 1
                        changed = true
                    }
                    if fresh.entityKeys != newEntityKeys {
                        fresh.entityKeys = newEntityKeys
                        changed = true
                    }
                    if !fresh.isFieldProtected("provider_keys_json"), fresh.providerKeys != newProviderKeys {
                        fresh.providerKeys = newProviderKeys
                        changed = true
                    }

                    if changed {
                        try fresh.update(db)
                        actuallyUpdatedByID[fresh.id] = fresh
                    }
                }
            }
        }

        // Phase 2: Deterministic duplicate consolidation reusing Phase 1 survivors + PreparedCandidate index
        // (avoids second full-table SQLite reload and O(N^2) repeated JSONDecoder/extractEntityKeys).
        let excludedIDSet = actuallyDeletedIDs.union(skippedInactiveIDs)
        let remainingOffers = sortedByPreferredMasterOrder(
            initialOffers.compactMap { offer -> OfferRecord? in
                guard !excludedIDSet.contains(offer.id) else { return nil }
                return actuallyUpdatedByID[offer.id] ?? offer
            }
        )

        var survivors: [HardCandidateFilter.PreparedCandidate] = []
        survivors.reserveCapacity(remainingOffers.count)
        var survivorIndicesByEntityKey: [String: [Int]] = [:]
        var survivorIndexByID: [String: Int] = [:]
        var mergedCount = 0

        for candidate in remainingOffers {
            let preparedCandidate = HardCandidateFilter.PreparedCandidate(candidate)
            let relevantSurvivors = collectSurvivors(
                forKeys: preparedCandidate.allEntityKeys,
                survivors: survivors,
                indexByKey: survivorIndicesByEntityKey
            )
            if !relevantSurvivors.isEmpty {
                let target = makeDedupTarget(for: candidate)
                let pool = HardCandidateFilter.selectCandidates(
                    for: target,
                    fromPrepared: relevantSurvivors,
                    mode: .offerDedup
                )
                if let master = HardCandidateFilter.deterministicOfferMatch(
                    for: target,
                    benefit: candidate.benefit,
                    from: pool
                ) {
                    do {
                        let mergedMaster = try offerRepo.mergeOffers(
                            sourceOfferId: candidate.id,
                            into: master.id,
                            now: now
                        )
                        if let loc = survivorIndexByID[mergedMaster.id] {
                            let updatedPrepared = HardCandidateFilter.PreparedCandidate(mergedMaster)
                            survivors[loc] = updatedPrepared
                            indexSurvivor(at: loc, entityKeys: updatedPrepared.allEntityKeys, into: &survivorIndicesByEntityKey)
                        }
                        mergedCount += 1
                        continue
                    } catch {
                        // Preserve offer untouched on personal-field conflict or explicit split boundary.
                    }
                }
            }
            let nextIdx = survivors.count
            survivors.append(preparedCandidate)
            survivorIndexByID[candidate.id] = nextIdx
            indexSurvivor(at: nextIdx, entityKeys: preparedCandidate.allEntityKeys, into: &survivorIndicesByEntityKey)
        }

        // Phase 3: Soft-delete obvious non-reward claimable entitlements (card upgrade marketing / gift card binds)
        // via WalletRepository's voucher-group-aware softDeleteEntitlement path so grouped siblings shrink atomically.
        var softDeletedEntitlements = 0
        let falseClaimIDs: [String] = try container.writer.read { db in
            let claimables = try EntitlementRecord
                .filter(Column("deleted_at") == nil && Column("state") == EntitlementState.claimable.rawValue)
                .fetchAll(db)
            return claimables.compactMap { ent -> String? in
                guard ent.lockedFields.isEmpty else { return nil }
                let text = "\(ent.title) \(ent.valueDisplay)"
                let isUpgradeSpam = (text.contains("白金卡升级资格") || text.contains("升级白金卡") || text.contains("卡升级资格"))
                    && (text.contains("可提额度") || text.contains("查看额度") || text.contains("畅享高端权益"))
                let isGiftCardBind = text.contains("成功绑定") && text.contains("礼品卡")
                return (isUpgradeSpam || isGiftCardBind) ? ent.id : nil
            }
        }
        if !falseClaimIDs.isEmpty {
            let walletRepo = WalletRepository(container: container)
            for entID in falseClaimIDs {
                let stillEligible: Bool = try container.writer.read { db in
                    guard let fresh = try EntitlementRecord.fetchOne(db, key: entID) else { return false }
                    return fresh.deletedAt == nil
                        && fresh.state == .claimable
                        && fresh.lockedFields.isEmpty
                }
                guard stillEligible else { continue }
                do {
                    _ = try walletRepo.softDeleteEntitlement(id: entID, now: now)
                    softDeletedEntitlements += 1
                } catch WriteConflict.inactive, WalletRepositoryError.entitlementNotFound {
                    continue
                }
            }
        }

        let finalCount = survivors.count
        let report = LibraryCleanupReport(
            initialActiveOffers: initialCount,
            softDeletedNoiseOffers: softDeletedNoise,
            normalizedCategories: normalizedCategories,
            normalizedDeadlines: normalizedDeadlines,
            normalizedIssuers: normalizedIssuers,
            mergedDuplicateOffers: mergedCount,
            softDeletedFalseClaimEntitlements: softDeletedEntitlements,
            finalActiveOffers: finalCount
        )
        return (report, survivors.map(\.offer))
    }

    /// Extended library cleanup that runs the deterministic pass first and then invokes the local Decision API
    /// (`d3-flash-oQ4e`) over remaining plausible duplicate pairs to consolidate phrasing-variant historical copies.
    @discardableResult
    public static func cleanupExistingLibraryWithAI(
        container: DatabaseContainer,
        attachmentStore: AttachmentStore? = nil,
        decisionTransport: (any AIDecisionTransport)?,
        now: String = ISO8601Timestamp.string()
    ) async throws -> LibraryCleanupReport {
        let (baseReport, baseSurvivors) = try cleanupExistingLibraryWithSurvivors(
            container: container,
            attachmentStore: attachmentStore,
            now: now
        )
        guard let decisionTransport else { return baseReport }

        let offerRepo = OfferRepository(container: container)
        let activeOffers = sortedByPreferredMasterOrder(baseSurvivors)

        // Stage-1 guarantees distinct known banks/airlines never match each other, so we can consolidate
        // each bank/airline bucket concurrently (up to 4 in-flight Decision API calls) and then run a final
        // lightweight pass for cross-channel offers (payment platforms, card networks, open-world issuers).
        var bankBuckets: [String: [OfferRecord]] = [:]
        var crossChannelOffers: [OfferRecord] = []
        for offer in activeOffers {
            if let known = IssuerRegistry.matchKnownIssuer(rawIssuer: offer.issuer),
               known.domain == .bank || known.domain == .airline {
                bankBuckets[known.key, default: []].append(offer)
            } else {
                crossChannelOffers.append(offer)
            }
        }

        // Partition large bank/airline buckets into independent connected components of the fast lexical/URL
        // plausibility graph so mega-banks (e.g. ABC with 290+ offers) run across all 4 workers in parallel
        // and singleton offers skip AI completely.
        var workUnits: [[OfferRecord]] = []
        for bucket in bankBuckets.values {
            guard bucket.count >= 2 else { continue }
            if bucket.count > 24 {
                let components = splitIntoPlausibleComponents(bucket)
                for comp in components where comp.count >= 2 {
                    workUnits.append(comp)
                }
            } else {
                workUnits.append(bucket)
            }
        }

        // Largest components first to keep concurrency saturated without tail stragglers.
        workUnits.sort { $0.count > $1.count }
        let maxConcurrency = 4
        var aiMergedCount = 0

        aiMergedCount += try await withThrowingTaskGroup(of: Int.self) { group in
            var iterator = workUnits.makeIterator()
            var inFlight = 0
            var total = 0

            while inFlight < maxConcurrency, let unit = iterator.next() {
                inFlight += 1
                group.addTask {
                    try await consolidateOfferGroupWithAI(
                        offers: unit,
                        existingSurvivors: [],
                        offerRepo: offerRepo,
                        decisionTransport: decisionTransport,
                        now: now
                    )
                }
            }
            while let count = try await group.next() {
                inFlight -= 1
                total += count
                if let unit = iterator.next() {
                    inFlight += 1
                    group.addTask {
                        try await consolidateOfferGroupWithAI(
                            offers: unit,
                            existingSurvivors: [],
                            offerRepo: offerRepo,
                            decisionTransport: decisionTransport,
                            now: now
                        )
                    }
                }
            }
            return total
        }

        if !crossChannelOffers.isEmpty {
            let postBankActive = sortedByPreferredMasterOrder(try offerRepo.fetchActiveOffers())
            let crossIDs = Set(crossChannelOffers.map(\.id))
            let bankSurvivors = postBankActive.filter { !crossIDs.contains($0.id) }
            let liveCrossOffers = postBankActive.filter { crossIDs.contains($0.id) }
            aiMergedCount += try await consolidateOfferGroupWithAI(
                offers: liveCrossOffers,
                existingSurvivors: bankSurvivors,
                offerRepo: offerRepo,
                decisionTransport: decisionTransport,
                now: now
            )
        }

        return LibraryCleanupReport(
            initialActiveOffers: baseReport.initialActiveOffers,
            softDeletedNoiseOffers: baseReport.softDeletedNoiseOffers,
            normalizedCategories: baseReport.normalizedCategories,
            normalizedDeadlines: baseReport.normalizedDeadlines,
            normalizedIssuers: baseReport.normalizedIssuers,
            mergedDuplicateOffers: baseReport.mergedDuplicateOffers + aiMergedCount,
            softDeletedFalseClaimEntitlements: baseReport.softDeletedFalseClaimEntitlements,
            finalActiveOffers: max(0, baseReport.finalActiveOffers - aiMergedCount)
        )
    }

    private static func consolidateOfferGroupWithAI(
        offers: [OfferRecord],
        existingSurvivors: [OfferRecord],
        offerRepo: OfferRepository,
        decisionTransport: any AIDecisionTransport,
        now: String
    ) async throws -> Int {
        var survivors: [HardCandidateFilter.PreparedCandidate] = []
        survivors.reserveCapacity(existingSurvivors.count + offers.count)
        var survivorIndicesByEntityKey: [String: [Int]] = [:]
        var survivorIndexByID: [String: Int] = [:]
        for existing in existingSurvivors {
            let idx = survivors.count
            let preparedExisting = HardCandidateFilter.PreparedCandidate(existing)
            survivors.append(preparedExisting)
            survivorIndexByID[existing.id] = idx
            indexSurvivor(at: idx, entityKeys: preparedExisting.allEntityKeys, into: &survivorIndicesByEntityKey)
        }

        var mergedCount = 0
        let unusedChat = UnusedChatTransport()

        for candidate in offers {
            try Task.checkCancellation()
            let preparedCandidate = HardCandidateFilter.PreparedCandidate(candidate)
            if candidate.isManual {
                let nextIdx = survivors.count
                survivors.append(preparedCandidate)
                survivorIndexByID[candidate.id] = nextIdx
                indexSurvivor(at: nextIdx, entityKeys: preparedCandidate.allEntityKeys, into: &survivorIndicesByEntityKey)
                continue
            }

            let relevantSurvivors = collectSurvivors(
                forKeys: preparedCandidate.allEntityKeys,
                survivors: survivors,
                indexByKey: survivorIndicesByEntityKey
            )

            var merged = false
            if !relevantSurvivors.isEmpty {
                let target = makeDedupTarget(for: candidate)
                let pool = HardCandidateFilter.selectPreparedCandidates(
                    for: target,
                    fromPrepared: relevantSurvivors,
                    mode: .offerDedup
                )
                let plausible = pool.filter {
                    HardCandidateFilter.isPlausibleAIDedupCandidate(
                        target: target,
                        benefit: candidate.benefit,
                        prepared: $0,
                        targetPrepared: preparedCandidate
                    )
                }.map(\.offer)
                if !plausible.isEmpty {
                    let matchCandidates = plausible.map { cand in
                        MatchCandidate(
                            id: cand.id,
                            summary: HardCandidateFilter.formatMatchSummary(
                                for: cand,
                                sharedSpecificURL: HardCandidateFilter.sharesSpecificCampaignURL(urls: target.urls, with: cand)
                            )
                        )
                    }
                    do {
                        let matchedID = try await MatchCodec.match(
                            targetKind: "discover_offer",
                            sourceKind: .wxGroup,
                            receivedAt: candidate.publishedAt,
                            targetText: HardCandidateFilter.formatMatchSummary(for: candidate),
                            candidates: matchCandidates,
                            transport: unusedChat,
                            decisionTransport: decisionTransport
                        )
                        if let matchedID,
                           let master = plausible.first(where: { $0.id == matchedID }) {
                            do {
                                let mergedMaster = try offerRepo.mergeOffers(
                                    sourceOfferId: candidate.id,
                                    into: master.id,
                                    now: now
                                )
                                if let loc = survivorIndexByID[mergedMaster.id] {
                                    let updatedPrepared = HardCandidateFilter.PreparedCandidate(mergedMaster)
                                    survivors[loc] = updatedPrepared
                                    indexSurvivor(at: loc, entityKeys: updatedPrepared.allEntityKeys, into: &survivorIndicesByEntityKey)
                                }
                                mergedCount += 1
                                merged = true
                            } catch {
                                // Preserve offer untouched on personal-field conflict or explicit split boundary.
                            }
                        }
                    } catch OMLXClientError.networkError {
                        // Local decision server went offline mid-pass: keep completed merges and return cleanly.
                        break
                    } catch {
                        // Skip single decode/transient item error without aborting the pass.
                    }
                }
            }

            if !merged {
                let nextIdx = survivors.count
                survivors.append(preparedCandidate)
                survivorIndexByID[candidate.id] = nextIdx
                indexSurvivor(at: nextIdx, entityKeys: preparedCandidate.allEntityKeys, into: &survivorIndicesByEntityKey)
            }
        }
        return mergedCount
    }

    // MARK: - Helpers

    private static func isOfferRowUserTouched(_ offer: OfferRecord) -> Bool {
        if offer.isManual || offer.isFavorite || offer.trackingState != .untracked || !offer.userFieldTimestamps.isEmpty {
            return true
        }
        if !(offer.userNotes?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true) {
            return true
        }
        if offer.fitOverride != nil {
            return true
        }
        return false
    }

    private static func fetchReferencedOfferIDs(in db: Database) throws -> Set<String> {
        var ids = Set<String>()
        ids.formUnion(try String.fetchAll(db, sql: "SELECT DISTINCT offer_id FROM participations"))
        ids.formUnion(try String.fetchAll(
            db,
            sql: "SELECT DISTINCT linked_offer_id FROM entitlements WHERE linked_offer_id IS NOT NULL AND deleted_at IS NULL"
        ))
        ids.formUnion(try String.fetchAll(
            db,
            sql: "SELECT DISTINCT offer_id FROM receipt_facts WHERE offer_id IS NOT NULL AND decision IN ('pending', 'applied')"
        ))
        return ids
    }

    private static func hasActiveOfferReferences(offerId: String, in db: Database) throws -> Bool {
        if try Int.fetchOne(db, sql: "SELECT 1 FROM participations WHERE offer_id = ? LIMIT 1", arguments: [offerId]) != nil {
            return true
        }
        if try Int.fetchOne(
            db,
            sql: "SELECT 1 FROM entitlements WHERE linked_offer_id = ? AND deleted_at IS NULL LIMIT 1",
            arguments: [offerId]
        ) != nil {
            return true
        }
        if try Int.fetchOne(
            db,
            sql: "SELECT 1 FROM receipt_facts WHERE offer_id = ? AND decision IN ('pending', 'applied') LIMIT 1",
            arguments: [offerId]
        ) != nil {
            return true
        }
        return false
    }

    private static func assembleSourceText(from sources: [SourceRecord]) -> String? {
        var parts: [String] = []
        for src in sources {
            let raw = src.rawText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !raw.isEmpty {
                parts.append(raw)
                continue
            }
            let joinedBlocks = src.evidenceBlocks
                .map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .joined(separator: "\n")
            if !joinedBlocks.isEmpty {
                parts.append(joinedBlocks)
            }
        }
        return parts.isEmpty ? nil : parts.joined(separator: "\n")
    }

    private struct UnusedChatTransport: AIInferenceTransport {
        func probeHealth() async -> OMLXHealthStatus { .offline(reason: "unused") }
        func send(_ request: AIChatRequest) async throws -> AIChatResponse {
            throw OMLXClientError.decisionModelUnconfigured
        }
    }

    private static func deadlineSortKey(_ deadline: String?) -> String {
        let trimmed = deadline?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmed.isEmpty { return "" }
        if CalendarPlanner.isLongTermDeadline(trimmed) { return "9999-12-31" }
        return trimmed
    }

    /// Decorate-sort-undecorate to compute `deadlineSortKey` and `sourceIds.count` once per offer
    /// instead of decoding `source_ids_json` O(N log N) times inside the sort comparator.
    private static func sortedByPreferredMasterOrder(_ offers: [OfferRecord]) -> [OfferRecord] {
        offers
            .map { (offer: $0, deadlineKey: deadlineSortKey($0.deadline), sourceCount: $0.sourceIds.count) }
            .sorted { lhs, rhs in
                if lhs.deadlineKey != rhs.deadlineKey { return lhs.deadlineKey > rhs.deadlineKey }
                if lhs.sourceCount != rhs.sourceCount { return lhs.sourceCount > rhs.sourceCount }
                if lhs.offer.publishedAt != rhs.offer.publishedAt { return lhs.offer.publishedAt > rhs.offer.publishedAt }
                if lhs.offer.benefit.count != rhs.offer.benefit.count { return lhs.offer.benefit.count > rhs.offer.benefit.count }
                return lhs.offer.id < rhs.offer.id
            }
            .map(\.offer)
    }

    private static func makeDedupTarget(for candidate: OfferRecord) -> CandidateTarget {
        CandidateTarget(
            issuer: candidate.issuer,
            title: candidate.title,
            text: "\(candidate.benefit) \(candidate.path ?? "")",
            category: candidate.category,
            deadline: candidate.deadline,
            urls: candidate.entries.filter { $0.kind == .url }.map(\.value),
            receivedAt: candidate.publishedAt,
            sourceId: candidate.sourceIds.first,
            excludeOfferIds: [candidate.id]
        )
    }

    private static func indexSurvivor(
        at index: Int,
        entityKeys: Set<String>,
        into indexByKey: inout [String: [Int]]
    ) {
        for key in entityKeys {
            if indexByKey[key]?.last != index {
                indexByKey[key, default: []].append(index)
            }
        }
    }

    private static func collectSurvivors(
        forKeys keys: Set<String>,
        survivors: [HardCandidateFilter.PreparedCandidate],
        indexByKey: [String: [Int]]
    ) -> [HardCandidateFilter.PreparedCandidate] {
        var seen = Set<Int>()
        var result: [HardCandidateFilter.PreparedCandidate] = []
        for key in keys {
            guard let indices = indexByKey[key] else { continue }
            for idx in indices where seen.insert(idx).inserted {
                result.append(survivors[idx])
            }
        }
        return result
    }

    /// Partitions a large same-bank bucket into independent connected components under the fast
    /// `HardCandidateFilter` plausibility graph so mega-banks parallelize across workers and singletons skip AI.
    private static func splitIntoPlausibleComponents(_ bucket: [OfferRecord]) -> [[OfferRecord]] {
        let count = bucket.count
        guard count >= 2 else { return [bucket] }
        let prepared = bucket.map { HardCandidateFilter.PreparedCandidate($0) }
        var indexByID: [String: Int] = [:]
        indexByID.reserveCapacity(count)
        for (idx, offer) in bucket.enumerated() {
            indexByID[offer.id] = idx
        }

        var parent = Array(0..<count)
        func find(_ x: Int) -> Int {
            var cur = x
            while parent[cur] != cur {
                parent[cur] = parent[parent[cur]]
                cur = parent[cur]
            }
            return cur
        }
        func unite(_ a: Int, _ b: Int) {
            let ra = find(a), rb = find(b)
            if ra != rb { parent[ra] = rb }
        }

        for (idx, offer) in bucket.enumerated() {
            guard !offer.isManual else { continue }
            let target = makeDedupTarget(for: offer)
            let pool = HardCandidateFilter.selectPreparedCandidates(
                for: target,
                fromPrepared: prepared,
                mode: .offerDedup
            )
            let targetPrepared = prepared[idx]
            for cand in pool where HardCandidateFilter.isPlausibleAIDedupCandidate(
                target: target,
                benefit: offer.benefit,
                prepared: cand,
                targetPrepared: targetPrepared
            ) {
                if let otherIdx = indexByID[cand.offer.id] {
                    unite(idx, otherIdx)
                }
            }
        }

        var grouped: [Int: [OfferRecord]] = [:]
        for (idx, offer) in bucket.enumerated() {
            grouped[find(idx), default: []].append(offer)
        }
        return Array(grouped.values)
    }
}
