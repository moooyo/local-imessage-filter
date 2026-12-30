import Foundation
import NaturalLanguage

public enum SearchTokenFilter: Hashable, Sendable {
    case issuer(String)
    case category(OfferCategory)
    case favoriteOnly
    case fitStatus(FitStatus)
}

public struct SearchHit: Equatable, Sendable {
    public let offer: OfferRecord
    public let score: Double
    public let fitStatus: FitStatus?

    public init(offer: OfferRecord, score: Double, fitStatus: FitStatus? = nil) {
        self.offer = offer
        self.score = score
        self.fitStatus = fitStatus
    }
}

public struct TrackingSearchHit: Equatable, Sendable {
    public let participation: ParticipationRecord
    public let offer: OfferRecord
    public let score: Double

    public init(participation: ParticipationRecord, offer: OfferRecord, score: Double) {
        self.participation = participation
        self.offer = offer
        self.score = score
    }
}

public struct EntitlementSearchHit: Equatable, Sendable {
    public let entitlement: EntitlementRecord
    public let score: Double

    public init(entitlement: EntitlementRecord, score: Double) {
        self.entitlement = entitlement
        self.score = score
    }
}

public struct HoldingSearchHit: Equatable, Sendable {
    public let holding: HoldingRecord
    public let score: Double

    public init(holding: HoldingRecord, score: Double) {
        self.holding = holding
        self.score = score
    }
}

public struct WorkspaceSearchResults: Equatable, Sendable {
    public let offers: [SearchHit]
    public let tracking: [TrackingSearchHit]
    public let entitlements: [EntitlementSearchHit]
    public let holdings: [HoldingSearchHit]

    public init(
        offers: [SearchHit] = [],
        tracking: [TrackingSearchHit] = [],
        entitlements: [EntitlementSearchHit] = [],
        holdings: [HoldingSearchHit] = []
    ) {
        self.offers = offers
        self.tracking = tracking
        self.entitlements = entitlements
        self.holdings = holdings
    }

    public var isEmpty: Bool {
        offers.isEmpty && tracking.isEmpty && entitlements.isEmpty && holdings.isEmpty
    }

    public var totalCount: Int {
        offers.count + tracking.count + entitlements.count + holdings.count
    }
}

/// Offline in-memory search engine for personal libraries (1,000–5,000 offers in 1–3 ms).
/// Combines Apple `NLTokenizer`, `CFStringTransform` Pinyin (full + initials) and Simplified/Traditional
/// normalization, `IssuerRegistry` alias expansion, and a compact domain synonym table.
public final class LocalSearchEngine: @unchecked Sendable {
    public static let domainSynonyms: [[String]] = [
        ["贵宾厅", "龙腾", "休息室", "机场贵宾", "lounge"],
        ["加油", "中石化", "中石油", "油卡", "易捷"],
        ["立减金", "立减", "满减", "微信立减金"],
        ["返现", "刷卡金", "消费返现", "境外返现", "cashback"],
        ["里程", "积分", "航空里程", "亚万", "知音"],
        ["咖啡", "星巴克", "瑞幸", "奶茶"],
        ["接送机", "接机", "送机", "出行"],
        ["酒店", "万豪", "希尔顿", "洲际", "住二送一"],
        ["办卡", "首刷", "新户礼", "开卡礼"],
    ]

    private static let normalizedSynonymsByTerm: [String: [String]] = {
        var map: [String: [String]] = [:]
        for group in domainSynonyms {
            let normalizedGroup = group.map { toSimplifiedLower($0) }
            for term in normalizedGroup {
                let others = normalizedGroup.filter { $0 != term }
                map[term, default: []].append(contentsOf: others)
            }
        }
        return map
    }()

    private struct PreparedQueryTerm {
        let text: String
        let providerKey: String
        let synonyms: [String]
        let isPinyinEligible: Bool
    }

    fileprivate struct IndexedText: Sendable {
        let simplifiedLower: String
        let pinyinFull: String
        let pinyinInitials: String
        let titleLower: String
        let issuerLower: String
        let providerKeys: Set<String>
    }

    fileprivate struct IndexedOffer: Sendable {
        let offer: OfferRecord
        let fitPredicate: FitPredicate?
        let publishedSortKey: String
        let text: IndexedText
    }

    fileprivate struct IndexedTracking: Sendable {
        let participation: ParticipationRecord
        let offer: OfferRecord
        let holding: HoldingRecord?
        let createdSortKey: String
        let text: IndexedText
    }

    fileprivate struct IndexedEntitlement: Sendable {
        let entitlement: EntitlementRecord
        let linkedHoldingSignature: String
        let createdSortKey: String
        let text: IndexedText
    }

    fileprivate struct IndexedHolding: Sendable {
        let holding: HoldingRecord
        let indexedDay: CivilDate
        let text: IndexedText
    }

    public struct PreparedWorkspaceSnapshot: Sendable {
        fileprivate let offers: [IndexedOffer]
        fileprivate let tracking: [IndexedTracking]
        fileprivate let entitlements: [IndexedEntitlement]
        fileprivate let holdings: [IndexedHolding]
        fileprivate let activeHoldings: [HoldingRecord]
    }

    private struct IssuerAliasCacheEntry {
        let simplified: String
        let pinyinFull: String
        let pinyinInitials: String
    }

    private static let issuerAliasCacheLock = NSLock()
    private nonisolated(unsafe) static var issuerAliasCache: [String: IssuerAliasCacheEntry] = [:]

    private static func cachedIssuerAliases(for canonicalIssuer: String) -> IssuerAliasCacheEntry {
        if let hit = issuerAliasCacheLock.withLock({ issuerAliasCache[canonicalIssuer] }) {
            return hit
        }
        let raw = IssuerRegistry.aliases(for: canonicalIssuer).joined(separator: " ")
        let simplified = raw.isEmpty ? "" : toSimplifiedLower(raw)
        let py = raw.isEmpty ? (full: "", initials: "") : toPinyin(raw)
        let entry = IssuerAliasCacheEntry(simplified: simplified, pinyinFull: py.full, pinyinInitials: py.initials)
        issuerAliasCacheLock.withLock {
            issuerAliasCache[canonicalIssuer] = entry
        }
        return entry
    }

    @inline(__always)
    private static func literalContains(_ haystack: String, _ needle: String) -> Bool {
        haystack.range(of: needle, options: .literal) != nil
    }

    private let lock = NSLock()
    private var committedGeneration: UInt64 = 0
    private var index: [IndexedOffer] = []
    private var trackingIndex: [IndexedTracking] = []
    private var entitlementIndex: [IndexedEntitlement] = []
    private var holdingIndex: [IndexedHolding] = []
    private var holdingsSnapshot: [HoldingRecord] = []

    public init(offers: [OfferRecord] = []) {
        rebuild(with: offers)
    }

    public func rebuild(with offers: [OfferRecord]) {
        let previousByID = lock.withLock {
            Dictionary(uniqueKeysWithValues: self.index.map { ($0.offer.id, $0) })
        }
        let built = offers
            .filter { $0.deletedAt == nil }
            .map { offer -> IndexedOffer in
                if let cached = previousByID[offer.id], cached.offer == offer {
                    return cached
                }
                return buildEntry(for: offer)
            }
        lock.withLock {
            self.index = built
        }
    }

    public func advanceGeneration(_ generation: UInt64) {
        lock.withLock {
            if generation > self.committedGeneration {
                self.committedGeneration = generation
            }
        }
    }

    /// Builds an immutable workspace index off `@MainActor` without mutating the live engine until
    /// `commitPreparedWorkspace(_:generation:)` runs atomically alongside `WorkspaceStore` state swaps.
    public func prepareWorkspace(
        offers: [OfferRecord],
        participations: [ParticipationRecord],
        entitlements: [EntitlementRecord],
        holdings: [HoldingRecord],
        generation: UInt64? = nil,
        asOf referenceDate: CivilDate = CalendarPlanner.civilDate(of: Date(), in: .autoupdatingCurrent)
    ) -> PreparedWorkspaceSnapshot? {
        let (prevOffers, prevTracking, prevEntitlements, prevHoldings, alreadyStale) = lock.withLock {
            let stale = generation.map { $0 < self.committedGeneration } ?? false
            return (
                Dictionary(uniqueKeysWithValues: self.index.map { ($0.offer.id, $0) }),
                Dictionary(uniqueKeysWithValues: self.trackingIndex.map { ($0.participation.id, $0) }),
                Dictionary(uniqueKeysWithValues: self.entitlementIndex.map { ($0.entitlement.id, $0) }),
                Dictionary(uniqueKeysWithValues: self.holdingIndex.map { ($0.holding.id, $0) }),
                stale
            )
        }
        guard !alreadyStale else { return nil }

        let activeOffers = offers.filter { $0.deletedAt == nil }
        let activeOffersByID = Dictionary(uniqueKeysWithValues: activeOffers.map { ($0.id, $0) })
        let activeHoldings = holdings.filter(\.active)
        let holdingsByID = Dictionary(uniqueKeysWithValues: activeHoldings.map { ($0.id, $0) })

        let builtOffers = activeOffers.map { offer -> IndexedOffer in
            if let cached = prevOffers[offer.id], cached.offer == offer {
                return cached
            }
            return buildEntry(for: offer)
        }
        let builtOffersByID = Dictionary(uniqueKeysWithValues: builtOffers.map { ($0.offer.id, $0) })

        let builtTracking: [IndexedTracking] = participations.compactMap { part in
            guard part.enrollmentState != .skipped,
                  part.trackingEnabled || part.enrollmentState == .enrolled,
                  let offer = activeOffersByID[part.offerId],
                  !offer.trackingState.isExplicitlyStopped else { return nil }
            let linkedHolding = part.subjectHoldingId.flatMap { holdingsByID[$0] }
            if let cached = prevTracking[part.id],
               cached.participation == part,
               cached.offer == offer,
               cached.holding == linkedHolding {
                return cached
            }
            return buildTrackingEntry(
                participation: part,
                offer: offer,
                indexedOffer: builtOffersByID[offer.id],
                holding: linkedHolding
            )
        }
        let builtEntitlements = entitlements
            .filter { $0.deletedAt == nil }
            .map { ent -> IndexedEntitlement in
                let sig = Self.linkedHoldingSignature(for: ent, holdingsByID: holdingsByID)
                if let cached = prevEntitlements[ent.id],
                   cached.entitlement == ent,
                   cached.linkedHoldingSignature == sig {
                    return cached
                }
                return buildEntitlementEntry(for: ent, holdingsByID: holdingsByID, holdingSignature: sig)
            }
        let builtHoldings = activeHoldings.map { holding -> IndexedHolding in
            if let cached = prevHoldings[holding.id],
               cached.holding == holding,
               cached.indexedDay == referenceDate {
                return cached
            }
            return buildHoldingEntry(for: holding, asOf: referenceDate)
        }
        return PreparedWorkspaceSnapshot(
            offers: builtOffers,
            tracking: builtTracking,
            entitlements: builtEntitlements,
            holdings: builtHoldings,
            activeHoldings: activeHoldings
        )
    }

    public func commitPreparedWorkspace(_ prepared: PreparedWorkspaceSnapshot, generation: UInt64? = nil) {
        lock.withLock {
            if let generation {
                guard generation >= self.committedGeneration else { return }
                self.committedGeneration = generation
            }
            self.index = prepared.offers
            self.trackingIndex = prepared.tracking
            self.entitlementIndex = prepared.entitlements
            self.holdingIndex = prepared.holdings
            self.holdingsSnapshot = prepared.activeHoldings
        }
    }

    public func rebuildWorkspace(
        offers: [OfferRecord],
        participations: [ParticipationRecord],
        entitlements: [EntitlementRecord],
        holdings: [HoldingRecord],
        generation: UInt64? = nil,
        asOf referenceDate: CivilDate = CalendarPlanner.civilDate(of: Date(), in: .autoupdatingCurrent)
    ) {
        guard let prepared = prepareWorkspace(
            offers: offers,
            participations: participations,
            entitlements: entitlements,
            holdings: holdings,
            generation: generation,
            asOf: referenceDate
        ) else { return }
        commitPreparedWorkspace(prepared, generation: generation)
    }

    /// Incrementally updates only the tracking index (and optionally one offer) without re-scanning all offers/entitlements.
    public func rebuildParticipations(
        _ participations: [ParticipationRecord],
        offersByID: [String: OfferRecord],
        generation: UInt64? = nil
    ) {
        let (prevOffersByID, prevTracking, prevHoldings) = lock.withLock {
            (
                Dictionary(uniqueKeysWithValues: self.index.map { ($0.offer.id, $0) }),
                Dictionary(uniqueKeysWithValues: self.trackingIndex.map { ($0.participation.id, $0) }),
                Dictionary(uniqueKeysWithValues: self.holdingsSnapshot.map { ($0.id, $0) })
            )
        }
        let builtTracking: [IndexedTracking] = participations.compactMap { part in
            guard part.enrollmentState != .skipped,
                  part.trackingEnabled || part.enrollmentState == .enrolled,
                  let offer = offersByID[part.offerId],
                  !offer.trackingState.isExplicitlyStopped else { return nil }
            let linkedHolding = part.subjectHoldingId.flatMap { prevHoldings[$0] }
            if let cached = prevTracking[part.id],
               cached.participation == part,
               cached.offer == offer,
               cached.holding == linkedHolding {
                return cached
            }
            return buildTrackingEntry(
                participation: part,
                offer: offer,
                indexedOffer: prevOffersByID[offer.id],
                holding: linkedHolding
            )
        }
        lock.withLock {
            if let generation {
                guard generation >= self.committedGeneration else { return }
                self.committedGeneration = generation
            }
            self.trackingIndex = builtTracking
        }
    }

    /// Incrementally updates a single offer (and any tracking entries referencing it) without rebuilding
    /// the entire workspace index. Heavy text/pinyin indexing runs outside `lock` so UI searches never stall.
    public func upsertOffer(_ offer: OfferRecord, generation: UInt64? = nil) {
        let newEntry: IndexedOffer? = (offer.deletedAt == nil) ? buildEntry(for: offer) : nil
        let existingTrackingTargets: [(participation: ParticipationRecord, holding: HoldingRecord?)] = lock.withLock {
            guard offer.deletedAt == nil, !offer.trackingState.isExplicitlyStopped else { return [] }
            return self.trackingIndex
                .filter { $0.offer.id == offer.id }
                .map { ($0.participation, $0.holding) }
        }
        let rebuiltTrackingByPartID: [String: IndexedTracking] = Dictionary(
            uniqueKeysWithValues: existingTrackingTargets.map { target in
                (
                    target.participation.id,
                    buildTrackingEntry(
                        participation: target.participation,
                        offer: offer,
                        indexedOffer: newEntry,
                        holding: target.holding
                    )
                )
            }
        )
        lock.withLock {
            if let generation {
                guard generation >= self.committedGeneration else { return }
                self.committedGeneration = generation
            }
            if let idx = self.index.firstIndex(where: { $0.offer.id == offer.id }) {
                if let newEntry {
                    self.index[idx] = newEntry
                } else {
                    self.index.remove(at: idx)
                }
            } else if let newEntry {
                self.index.append(newEntry)
            }

            if offer.deletedAt != nil || offer.trackingState.isExplicitlyStopped {
                self.trackingIndex.removeAll { $0.offer.id == offer.id }
            } else {
                for i in self.trackingIndex.indices where self.trackingIndex[i].offer.id == offer.id {
                    let existing = self.trackingIndex[i]
                    if let prebuilt = rebuiltTrackingByPartID[existing.participation.id] {
                        self.trackingIndex[i] = prebuilt
                    } else {
                        self.trackingIndex[i] = buildTrackingEntry(
                            participation: existing.participation,
                            offer: offer,
                            indexedOffer: newEntry,
                            holding: existing.holding
                        )
                    }
                }
            }
        }
    }

    /// Incrementally updates a single entitlement without rebuilding the entire workspace index.
    /// Text/pinyin indexing runs outside `lock` so concurrent UI searches never block.
    public func upsertEntitlement(_ entitlement: EntitlementRecord, generation: UInt64? = nil) {
        if entitlement.deletedAt != nil {
            lock.withLock {
                if let generation {
                    guard generation >= self.committedGeneration else { return }
                    self.committedGeneration = generation
                }
                self.entitlementIndex.removeAll { $0.entitlement.id == entitlement.id }
            }
            return
        }
        let holdingsSnap = lock.withLock { self.holdingsSnapshot }
        let holdingsByID = Dictionary(uniqueKeysWithValues: holdingsSnap.map { ($0.id, $0) })
        let sig = Self.linkedHoldingSignature(for: entitlement, holdingsByID: holdingsByID)
        let built = buildEntitlementEntry(for: entitlement, holdingsByID: holdingsByID, holdingSignature: sig)
        lock.withLock {
            if let generation {
                guard generation >= self.committedGeneration else { return }
                self.committedGeneration = generation
            }
            if let idx = self.entitlementIndex.firstIndex(where: { $0.entitlement.id == entitlement.id }) {
                self.entitlementIndex[idx] = built
            } else {
                self.entitlementIndex.append(built)
            }
        }
    }

    public func search(
        query: String,
        tokens: [SearchTokenFilter] = [],
        scope: OfferScope = .global,
        holdings: [HoldingRecord] = [],
        catalogInitialized: Bool = false,
        includeIneligible: Bool = false,
        ignoredSeriesKeys: Set<String> = [],
        now: Date = Date()
    ) -> [SearchHit] {
        let snapshot = lock.withLock { self.index }
        let queryTerms = prepareQueryTerms(query)
        return searchOffers(
            snapshot: snapshot,
            queryTerms: queryTerms,
            tokens: tokens,
            scope: scope,
            holdings: holdings,
            catalogInitialized: catalogInitialized,
            includeIneligible: includeIneligible,
            ignoredSeriesKeys: ignoredSeriesKeys,
            now: now
        )
    }

    public func searchWorkspace(
        query: String,
        tokens: [SearchTokenFilter] = [],
        scope: OfferScope = .global,
        catalogInitialized: Bool = false,
        includeIneligible: Bool = false,
        ignoredSeriesKeys: Set<String> = [],
        now: Date = Date()
    ) -> WorkspaceSearchResults {
        let (offersSnap, trackingSnap, entitlementsSnap, holdingsSnap, rawHoldings) = lock.withLock {
            (self.index, self.trackingIndex, self.entitlementIndex, self.holdingIndex, self.holdingsSnapshot)
        }
        let queryTerms = prepareQueryTerms(query)

        let issuerFilterKeys: [String] = tokens.compactMap {
            if case .issuer(let raw) = $0 { return IssuerRegistry.canonicalKey(for: raw) }
            return nil
        }

        let offerHits = searchOffers(
            snapshot: offersSnap,
            queryTerms: queryTerms,
            tokens: tokens,
            issuerFilterKeys: issuerFilterKeys,
            scope: scope,
            holdings: rawHoldings,
            catalogInitialized: catalogInitialized,
            includeIneligible: includeIneligible,
            ignoredSeriesKeys: ignoredSeriesKeys,
            now: now
        )

        var trackingPairs: [(hit: TrackingSearchHit, sortKey: String)] = []
        for entry in trackingSnap {
            guard matchesOfferTokenFilters(
                offer: entry.offer,
                providerKeys: entry.text.providerKeys,
                tokens: tokens,
                issuerFilterKeys: issuerFilterKeys,
                holdings: rawHoldings,
                catalogInitialized: catalogInitialized,
                evaluatedFit: nil
            ) else { continue }
            guard let score = scoreAllTerms(queryTerms, against: entry.text) else { continue }
            trackingPairs.append((TrackingSearchHit(participation: entry.participation, offer: entry.offer, score: score), entry.createdSortKey))
        }
        trackingPairs.sort { lhs, rhs in
            if lhs.hit.score != rhs.hit.score { return lhs.hit.score > rhs.hit.score }
            if lhs.hit.participation.periodKey != rhs.hit.participation.periodKey {
                return lhs.hit.participation.periodKey > rhs.hit.participation.periodKey
            }
            return lhs.sortKey == rhs.sortKey ? lhs.hit.participation.id < rhs.hit.participation.id : lhs.sortKey > rhs.sortKey
        }
        let trackingHits = trackingPairs.map(\.hit)

        let hasOfferOnlyTokens = tokens.contains {
            switch $0 {
            case .issuer: return false
            case .category, .favoriteOnly, .fitStatus: return true
            }
        }

        var entitlementPairs: [(hit: EntitlementSearchHit, expiresAt: String?, sortKey: String)] = []
        var holdingHits: [HoldingSearchHit] = []
        if !hasOfferOnlyTokens {
            for entry in entitlementsSnap {
                guard issuerFilterKeys.allSatisfy({ !$0.isEmpty && entry.text.providerKeys.contains($0) }) else {
                    continue
                }
                guard let score = scoreAllTerms(queryTerms, against: entry.text) else { continue }
                entitlementPairs.append((
                    EntitlementSearchHit(entitlement: entry.entitlement, score: score),
                    entry.entitlement.expiresAt,
                    entry.createdSortKey
                ))
            }
            entitlementPairs.sort { lhs, rhs in
                if lhs.hit.score != rhs.hit.score { return lhs.hit.score > rhs.hit.score }
                switch (lhs.expiresAt, rhs.expiresAt) {
                case let (l?, r?) where l != r: return l < r
                case (_?, nil): return true
                case (nil, _?): return false
                default: break
                }
                return lhs.sortKey == rhs.sortKey ? lhs.hit.entitlement.id < rhs.hit.entitlement.id : lhs.sortKey > rhs.sortKey
            }

            for entry in holdingsSnap {
                guard issuerFilterKeys.allSatisfy({ !$0.isEmpty && entry.text.providerKeys.contains($0) }) else {
                    continue
                }
                guard let score = scoreAllTerms(queryTerms, against: entry.text) else { continue }
                holdingHits.append(HoldingSearchHit(holding: entry.holding, score: score))
            }
            holdingHits.sort { lhs, rhs in
                if lhs.score != rhs.score { return lhs.score > rhs.score }
                if lhs.holding.canonicalInstitution != rhs.holding.canonicalInstitution {
                    return lhs.holding.canonicalInstitution < rhs.holding.canonicalInstitution
                }
                if lhs.holding.name != rhs.holding.name { return lhs.holding.name < rhs.holding.name }
                return lhs.holding.id < rhs.holding.id
            }
        }

        return WorkspaceSearchResults(
            offers: offerHits,
            tracking: trackingHits,
            entitlements: entitlementPairs.map(\.hit),
            holdings: holdingHits
        )
    }

    private func prepareQueryTerms(_ query: String) -> [PreparedQueryTerm] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return tokenizeQuery(trimmed).map { term in
            PreparedQueryTerm(
                text: term,
                providerKey: IssuerRegistry.canonicalKey(for: term),
                synonyms: Self.normalizedSynonymsByTerm[term] ?? [],
                isPinyinEligible: term.allSatisfy(\.isASCII) && term.count >= 2
            )
        }
    }

    private func searchOffers(
        snapshot: [IndexedOffer],
        queryTerms: [PreparedQueryTerm],
        tokens: [SearchTokenFilter],
        issuerFilterKeys: [String]? = nil,
        scope: OfferScope,
        holdings: [HoldingRecord],
        catalogInitialized: Bool,
        includeIneligible: Bool,
        ignoredSeriesKeys: Set<String>,
        now: Date
    ) -> [SearchHit] {
        let resolvedIssuerKeys = issuerFilterKeys ?? tokens.compactMap {
            if case .issuer(let raw) = $0 { return IssuerRegistry.canonicalKey(for: raw) }
            return nil
        }
        let hasFitToken = tokens.contains {
            if case .fitStatus = $0 { return true }
            return false
        }

        var hits: [(hit: SearchHit, sortKey: String)] = []
        for entry in snapshot {
            // When a text query is active, score text first so 95%+ of non-matching offers
            // skip visibility/fit JSON decoding completely.
            var totalScore = 1.0
            if !queryTerms.isEmpty {
                guard let matchedScore = scoreAllTerms(queryTerms, against: entry.text) else { continue }
                totalScore = matchedScore
            }

            let offer = entry.offer
            var cachedFit: FitStatus?
            func resolveFit() -> FitStatus {
                if let cachedFit { return cachedFit }
                let computed = FitEvaluator.evaluate(
                    offer: offer,
                    predicate: entry.fitPredicate,
                    holdings: holdings,
                    catalogInitialized: catalogInitialized
                )
                cachedFit = computed
                return computed
            }

            let precomputedFit: FitStatus? = (hasFitToken && offer.isDismissed == (scope == .dismissed))
                ? resolveFit()
                : nil

            guard OfferVisibility.includes(
                offer,
                scope: scope,
                holdings: holdings,
                catalogInitialized: catalogInitialized,
                includeIneligible: includeIneligible,
                ignoredSeriesKeys: ignoredSeriesKeys,
                providerKeys: entry.text.providerKeys,
                now: now,
                evaluatedFit: precomputedFit,
                predecodedPredicate: .some(entry.fitPredicate)
            ) else { continue }
            if !matchesOfferTokenFilters(
                offer: offer,
                providerKeys: entry.text.providerKeys,
                tokens: tokens,
                issuerFilterKeys: resolvedIssuerKeys,
                holdings: holdings,
                catalogInitialized: catalogInitialized,
                evaluatedFit: precomputedFit
            ) {
                continue
            }

            if !queryTerms.isEmpty && offer.isFavorite {
                totalScore += 2.0
            }
            let hitFit = resolveFit()
            hits.append((SearchHit(offer: offer, score: totalScore, fitStatus: hitFit), entry.publishedSortKey))
        }

        hits.sort { lhs, rhs in
            if lhs.hit.score != rhs.hit.score { return lhs.hit.score > rhs.hit.score }
            return lhs.sortKey == rhs.sortKey ? lhs.hit.offer.id < rhs.hit.offer.id : lhs.sortKey > rhs.sortKey
        }
        return hits.map(\.hit)
    }

    private func scoreAllTerms(_ queryTerms: [PreparedQueryTerm], against text: IndexedText) -> Double? {
        if queryTerms.isEmpty { return 1.0 }
        var total = 0.0
        for term in queryTerms {
            let score = scoreTerm(term, against: text)
            if score <= 0 { return nil }
            total += score
        }
        return total
    }

    // MARK: - Normalization & Tokenization

    public static func toSimplifiedLower(_ text: String) -> String {
        let mutable = NSMutableString(string: text)
        CFStringTransform(mutable, nil, "Traditional-Simplified" as CFString, false)
        return (mutable as String).lowercased()
    }

    public static func toPinyin(_ text: String) -> (full: String, initials: String) {
        // Normalize common Chinese bank polyphone "行" (háng vs. default CFStringTransform xíng)
        // so queries like "zhaohang", "gonghang", "yinhang" match reliably.
        let polyphoneFixed: String
        if text.contains("行") {
            polyphoneFixed = text
                .replacingOccurrences(of: "银行", with: "银航")
                .replacingOccurrences(of: "招行", with: "招航")
                .replacingOccurrences(of: "工行", with: "工航")
                .replacingOccurrences(of: "建行", with: "建航")
                .replacingOccurrences(of: "农行", with: "农航")
                .replacingOccurrences(of: "中行", with: "中航")
                .replacingOccurrences(of: "交行", with: "交航")
                .replacingOccurrences(of: "上行", with: "上航")
        } else {
            polyphoneFixed = text
        }
        let mutable = NSMutableString(string: polyphoneFixed)
        CFStringTransform(mutable, nil, kCFStringTransformToLatin, false)
        CFStringTransform(mutable, nil, kCFStringTransformStripCombiningMarks, false)
        let latin = (mutable as String).lowercased()
        let words = latin.split { !$0.isLetter && !$0.isNumber }
        let full = words.joined()
        let initials = String(words.compactMap(\.first))
        return (full, initials)
    }

    private func buildEntry(for offer: OfferRecord) -> IndexedOffer {
        let currentCanonicalIssuer = IssuerRegistry.canonicalName(for: offer.issuer)
        let fitPredicate = offer.fitPredicate
        let providerKeys = OfferVisibility.providerKeys(for: offer, fitPredicate: fitPredicate)
        let cachedAliases = Self.cachedIssuerAliases(for: currentCanonicalIssuer)
        let providerNames = providerKeys
            .compactMap { IssuerRegistry.matchKnownIssuer(rawIssuer: $0)?.canonicalName }
            .sorted()
            .joined(separator: " ")
        let paymentChannel = offer.planningRules?.paymentChannel ?? ""

        // Convert each distinct segment once rather than running 3 overlapping Traditional-Simplified passes.
        let issuerHeaderSimple = Self.toSimplifiedLower("\(offer.issuer) \(currentCanonicalIssuer)")
        let issuerSimple = cachedAliases.simplified.isEmpty
            ? issuerHeaderSimple
            : "\(issuerHeaderSimple) \(cachedAliases.simplified)"
        let titleOnlySimple = Self.toSimplifiedLower(offer.title)
        let titleSimple = "\(issuerHeaderSimple) \(titleOnlySimple)"
        let restBlob = [
            providerNames,
            paymentChannel,
            offer.benefit,
            offer.cadence ?? "",
            offer.path ?? "",
            offer.userNotes ?? "",
            offer.evidence.map(\.note).joined(separator: " "),
        ].joined(separator: " ")
        let restSimple = Self.toSimplifiedLower(restBlob)
        let simplified = "\(issuerSimple) \(titleOnlySimple) \(restSimple)"

        // Reuse cached per-issuer alias pinyin instead of converting bank alias lists 300+ times.
        let dynamicPy = Self.toPinyin(
            "\(offer.issuer) \(currentCanonicalIssuer) \(providerNames) \(paymentChannel) \(offer.title) \(offer.benefit)"
        )
        let pyFull = cachedAliases.pinyinFull.isEmpty ? dynamicPy.full : "\(dynamicPy.full)\(cachedAliases.pinyinFull)"
        let pyInitials = cachedAliases.pinyinInitials.isEmpty ? dynamicPy.initials : "\(dynamicPy.initials)\(cachedAliases.pinyinInitials)"

        return IndexedOffer(
            offer: offer,
            fitPredicate: fitPredicate,
            publishedSortKey: FieldClock.key(offer.publishedAt),
            text: IndexedText(
                simplifiedLower: simplified,
                pinyinFull: pyFull,
                pinyinInitials: pyInitials,
                titleLower: titleSimple,
                issuerLower: issuerSimple,
                providerKeys: providerKeys
            )
        )
    }

    private func buildTrackingEntry(
        participation: ParticipationRecord,
        offer: OfferRecord,
        indexedOffer: IndexedOffer?,
        holding: HoldingRecord?
    ) -> IndexedTracking {
        let currentCanonicalIssuer = IssuerRegistry.canonicalName(for: offer.issuer)
        var providerKeys = indexedOffer?.text.providerKeys ?? OfferVisibility.providerKeys(for: offer)
        if let holding {
            let instKey = IssuerRegistry.canonicalKey(for: holding.institution)
            if !instKey.isEmpty { providerKeys.insert(instKey) }
            if let net = holding.network { providerKeys.insert(net.rawValue) }
        }
        let logLabels = participation.logs
            .filter { $0.deletedAt == nil }
            .map { log in
                if let val = log.value { return "\(log.label) \(val.formattedString)" }
                return log.label
            }
            .joined(separator: " ")
        let reminderLabels = participation.personalReminders
            .filter { $0.deletedAt == nil }
            .compactMap(\.label)
            .joined(separator: " ")
        let holdingBlob = holding.map { "\($0.institution) \($0.canonicalInstitution) \($0.name) \($0.last4 ?? "")" } ?? ""
        let periodLower = participation.periodKey.lowercased()

        if let base = indexedOffer?.text {
            let extraSimple = Self.toSimplifiedLower("\(holdingBlob) \(logLabels) \(reminderLabels)")
            let extraPy = Self.toPinyin("\(holdingBlob) \(logLabels)")
            return IndexedTracking(
                participation: participation,
                offer: offer,
                holding: holding,
                createdSortKey: FieldClock.key(participation.createdAt),
                text: IndexedText(
                    simplifiedLower: "\(base.simplifiedLower) \(periodLower) \(extraSimple)",
                    pinyinFull: extraPy.full.isEmpty ? base.pinyinFull : "\(base.pinyinFull)\(extraPy.full)",
                    pinyinInitials: extraPy.initials.isEmpty ? base.pinyinInitials : "\(base.pinyinInitials)\(extraPy.initials)",
                    titleLower: "\(base.titleLower) \(periodLower)",
                    issuerLower: base.issuerLower,
                    providerKeys: providerKeys
                )
            )
        }

        let cachedAliases = Self.cachedIssuerAliases(for: currentCanonicalIssuer)
        let providerNames = providerKeys
            .compactMap { IssuerRegistry.matchKnownIssuer(rawIssuer: $0)?.canonicalName }
            .sorted()
            .joined(separator: " ")
        let issuerHeaderSimple = Self.toSimplifiedLower("\(offer.issuer) \(currentCanonicalIssuer)")
        let issuerSimple = cachedAliases.simplified.isEmpty ? issuerHeaderSimple : "\(issuerHeaderSimple) \(cachedAliases.simplified)"
        let titleOnlySimple = Self.toSimplifiedLower(offer.title)
        let titleSimple = "\(issuerHeaderSimple) \(titleOnlySimple) \(periodLower)"
        let restSimple = Self.toSimplifiedLower(
            [providerNames, offer.benefit, holdingBlob, logLabels, reminderLabels, offer.userNotes ?? ""].joined(separator: " ")
        )
        let dynamicPy = Self.toPinyin(
            "\(offer.issuer) \(currentCanonicalIssuer) \(providerNames) \(offer.title) \(offer.benefit) \(holdingBlob) \(logLabels)"
        )
        return IndexedTracking(
            participation: participation,
            offer: offer,
            holding: holding,
            createdSortKey: FieldClock.key(participation.createdAt),
            text: IndexedText(
                simplifiedLower: "\(issuerSimple) \(titleOnlySimple) \(periodLower) \(restSimple)",
                pinyinFull: cachedAliases.pinyinFull.isEmpty ? dynamicPy.full : "\(dynamicPy.full)\(cachedAliases.pinyinFull)",
                pinyinInitials: cachedAliases.pinyinInitials.isEmpty ? dynamicPy.initials : "\(dynamicPy.initials)\(cachedAliases.pinyinInitials)",
                titleLower: titleSimple,
                issuerLower: issuerSimple,
                providerKeys: providerKeys
            )
        )
    }

    private static func linkedHoldingSignature(
        for entitlement: EntitlementRecord,
        holdingsByID: [String: HoldingRecord]
    ) -> String {
        guard entitlement.linkedHoldingIdsJSON != "[]" else { return "" }
        return entitlement.linkedHoldingIds
            .compactMap { holdingsByID[$0] }
            .map { "\($0.id):\($0.institution):\($0.name):\($0.last4 ?? "")" }
            .joined(separator: "|")
    }

    private func buildEntitlementEntry(
        for entitlement: EntitlementRecord,
        holdingsByID: [String: HoldingRecord],
        holdingSignature: String
    ) -> IndexedEntitlement {
        let currentCanonicalIssuer = IssuerRegistry.canonicalName(for: entitlement.issuer)
        let cachedAliases = Self.cachedIssuerAliases(for: currentCanonicalIssuer)
        var providerKeys = Set(
            [
                IssuerRegistry.canonicalKey(for: entitlement.issuer),
                IssuerRegistry.canonicalKey(for: entitlement.canonicalIssuer),
                IssuerRegistry.canonicalKey(for: currentCanonicalIssuer),
            ].filter { !$0.isEmpty }
        )
        providerKeys.formUnion(
            IssuerRegistry.extractEntityKeys(
                issuer: entitlement.issuer,
                title: entitlement.title,
                text: entitlement.valueDisplay
            )
        )
        let linkedHoldingsBlob = entitlement.linkedHoldingIds
            .compactMap { holdingsByID[$0] }
            .map { "\($0.institution) \($0.canonicalInstitution) \($0.name) \($0.last4 ?? "")" }
            .joined(separator: " ")
        let airlineBlob: String
        if entitlement.family == .pointsMilesAccount {
            let meta = entitlement.airlineMetadata
            let bucketText = entitlement.buckets.map(\.label).joined(separator: " ")
            airlineBlob = [meta.programName ?? "", meta.eliteTier ?? "", meta.memberNumber ?? "", bucketText].joined(separator: " ")
        } else {
            airlineBlob = ""
        }

        let issuerHeaderSimple = Self.toSimplifiedLower("\(entitlement.issuer) \(entitlement.canonicalIssuer) \(currentCanonicalIssuer)")
        let issuerSimple = cachedAliases.simplified.isEmpty ? issuerHeaderSimple : "\(issuerHeaderSimple) \(cachedAliases.simplified)"
        let titleBodySimple = Self.toSimplifiedLower("\(entitlement.title) \(entitlement.valueDisplay)")
        let titleSimple = "\(Self.toSimplifiedLower("\(entitlement.issuer) \(currentCanonicalIssuer)")) \(titleBodySimple)"
        let restSimple = Self.toSimplifiedLower(
            [
                entitlement.credentialCode ?? "",
                entitlement.periodKey ?? "",
                entitlement.family.rawValue,
                entitlement.state.rawValue,
                airlineBlob,
                linkedHoldingsBlob,
            ].joined(separator: " ")
        )
        let dynamicPy = Self.toPinyin(
            "\(entitlement.issuer) \(currentCanonicalIssuer) \(entitlement.title) \(entitlement.valueDisplay) \(airlineBlob) \(linkedHoldingsBlob)"
        )
        return IndexedEntitlement(
            entitlement: entitlement,
            linkedHoldingSignature: holdingSignature,
            createdSortKey: FieldClock.key(entitlement.createdAt),
            text: IndexedText(
                simplifiedLower: "\(issuerSimple) \(titleBodySimple) \(restSimple)",
                pinyinFull: cachedAliases.pinyinFull.isEmpty ? dynamicPy.full : "\(dynamicPy.full)\(cachedAliases.pinyinFull)",
                pinyinInitials: cachedAliases.pinyinInitials.isEmpty ? dynamicPy.initials : "\(dynamicPy.initials)\(cachedAliases.pinyinInitials)",
                titleLower: titleSimple,
                issuerLower: issuerSimple,
                providerKeys: providerKeys
            )
        )
    }

    private func buildHoldingEntry(for holding: HoldingRecord, asOf today: CivilDate) -> IndexedHolding {
        let currentCanonicalInstitution = IssuerRegistry.canonicalName(for: holding.institution)
        let cachedAliases = Self.cachedIssuerAliases(for: currentCanonicalInstitution)
        var providerKeys = Set(
            [
                IssuerRegistry.canonicalKey(for: holding.institution),
                IssuerRegistry.canonicalKey(for: holding.canonicalInstitution),
                IssuerRegistry.canonicalKey(for: currentCanonicalInstitution),
            ].filter { !$0.isEmpty }
        )
        if let network = holding.network {
            providerKeys.insert(network.rawValue)
        }
        let networkLabel: String = switch holding.network {
        case .unionpay: "银联 unionpay"
        case .visa: "visa 维萨"
        case .mastercard: "mastercard 万事达"
        case .amex: "amex 运通 美国运通"
        case .jcb: "jcb"
        case nil: ""
        }
        let tierLabel: String = switch holding.tier {
        case .classic: "普卡 classic"
        case .gold: "金卡 gold"
        case .platinum: "白金 白金卡 platinum"
        case .infinite: "无限 无限卡 钻石 infinite"
        case nil: ""
        }
        let cardTypeLabel: String = switch holding.cardType {
        case .credit: "信用卡 credit"
        case .debit: "借记卡 储蓄卡 debit"
        case nil: ""
        }

        let annualFeeLabel: String = {
            guard holding.kind == .card, let fee = holding.annualFee else { return "" }
            switch fee.policy {
            case .free:
                return "年费 免年费 终身免年费"
            case .charged:
                let waived = fee.isWaivedForCurrentCycle(asOf: today)
                let due = fee.nextBillingDate(asOf: today)
                let dueText = due.map { "\($0.isoString) \($0.year)年\($0.month)月\($0.day)日 \($0.month)月\($0.day)日" } ?? ""
                return [
                    "年费",
                    fee.formattedAmount,
                    fee.currency.rawValue,
                    fee.formattedWaiverSummary ?? "",
                    waived ? "本轮已免 已免年费" : "本轮未免 未免年费",
                    dueText,
                ].joined(separator: " ")
            }
        }()

        let issuerHeaderSimple = Self.toSimplifiedLower("\(holding.institution) \(holding.canonicalInstitution) \(currentCanonicalInstitution)")
        let issuerSimple = cachedAliases.simplified.isEmpty ? issuerHeaderSimple : "\(issuerHeaderSimple) \(cachedAliases.simplified)"
        let nameSimple = Self.toSimplifiedLower(holding.name)
        let titleSimple = "\(Self.toSimplifiedLower("\(holding.institution) \(currentCanonicalInstitution)")) \(nameSimple)"
        let restSimple = Self.toSimplifiedLower(
            [
                holding.kind.rawValue,
                networkLabel,
                tierLabel,
                cardTypeLabel,
                holding.last4 ?? "",
                holding.region ?? "",
                annualFeeLabel,
            ].joined(separator: " ")
        )
        let dynamicPy = Self.toPinyin(
            "\(holding.institution) \(currentCanonicalInstitution) \(holding.name) \(networkLabel) \(tierLabel) \(cardTypeLabel)"
        )
        return IndexedHolding(
            holding: holding,
            indexedDay: today,
            text: IndexedText(
                simplifiedLower: "\(issuerSimple) \(nameSimple) \(restSimple)",
                pinyinFull: cachedAliases.pinyinFull.isEmpty ? dynamicPy.full : "\(dynamicPy.full)\(cachedAliases.pinyinFull)",
                pinyinInitials: cachedAliases.pinyinInitials.isEmpty ? dynamicPy.initials : "\(dynamicPy.initials)\(cachedAliases.pinyinInitials)",
                titleLower: titleSimple,
                issuerLower: issuerSimple,
                providerKeys: providerKeys
            )
        )
    }

    private func tokenizeQuery(_ query: String) -> [String] {
        guard !query.isEmpty else { return [] }
        let simplified = Self.toSimplifiedLower(query)
        let whitespaceParts = simplified.split(whereSeparator: \.isWhitespace).map(String.init)
        var terms: [String] = []

        for part in whitespaceParts {
            // Keep short 1–4 char tokens intact so 2-char CJK like "招行", "返现", "油卡" or ASCII "cmb" match directly.
            if part.count <= 4 || part.allSatisfy(\.isASCII) {
                terms.append(part)
                continue
            }
            let tokenizer = NLTokenizer(unit: .word)
            tokenizer.string = part
            var subTokens: [String] = []
            tokenizer.enumerateTokens(in: part.startIndex..<part.endIndex) { range, _ in
                let tok = String(part[range]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !tok.isEmpty { subTokens.append(tok) }
                return true
            }
            if subTokens.isEmpty {
                terms.append(part)
            } else {
                terms.append(contentsOf: subTokens)
            }
        }
        return terms
    }

    private func scoreTerm(_ term: PreparedQueryTerm, against entry: IndexedText) -> Double {
        var best = 0.0

        // 1. Direct literal substring match (strings are already simplified & lowercased; avoids Unicode grapheme-cluster scans)
        if Self.literalContains(entry.issuerLower, term.text) {
            return 30.0 // Highest possible tier; short-circuit immediately.
        } else if Self.literalContains(entry.titleLower, term.text) {
            best = 25.0
        } else if Self.literalContains(entry.simplifiedLower, term.text) {
            best = 15.0
        }

        // 2. Unified indexed provider key match (covers issuer aliases, payment channels, fit banks, and explicit keys)
        if !term.providerKey.isEmpty && entry.providerKeys.contains(term.providerKey) {
            return 28.0 // Exceeds synonyms (max 20) and pinyin (max 18).
        }

        // Remaining stages cap at 20.0 (synonyms) and 18.0 (pinyin); skip if already >= 20.0.
        if best >= 20.0 {
            return best
        }

        // 3. Domain synonym expansion (e.g., "贵宾厅" <-> "龙腾", "加油" <-> "中石化")
        if !term.synonyms.isEmpty {
            for norm in term.synonyms {
                if Self.literalContains(entry.titleLower, norm) {
                    return 20.0
                } else if best < 12.0 && Self.literalContains(entry.simplifiedLower, norm) {
                    best = 12.0
                }
            }
        }

        // 4. ASCII Pinyin full / initial match (e.g., "zhaohang", "zh", "fanxian", "fx")
        if term.isPinyinEligible && best < 18.0 {
            if Self.literalContains(entry.pinyinFull, term.text) {
                best = 18.0
            } else if best < 14.0 && Self.literalContains(entry.pinyinInitials, term.text) {
                best = 14.0
            }
        }

        return best
    }

    private func matchesOfferTokenFilters(
        offer: OfferRecord,
        providerKeys: Set<String>,
        tokens: [SearchTokenFilter],
        issuerFilterKeys: [String],
        holdings: [HoldingRecord],
        catalogInitialized: Bool,
        evaluatedFit: FitStatus?
    ) -> Bool {
        for key in issuerFilterKeys {
            if key.isEmpty || !providerKeys.contains(key) {
                return false
            }
        }
        for token in tokens {
            switch token {
            case .issuer:
                continue
            case .category(let cat):
                if offer.category != cat { return false }
            case .favoriteOnly:
                if !offer.isFavorite { return false }
            case .fitStatus(let expected):
                let actual = evaluatedFit ?? FitEvaluator.evaluate(
                    offer: offer,
                    holdings: holdings,
                    catalogInitialized: catalogInitialized
                )
                if actual != expected { return false }
            }
        }
        return true
    }
}
