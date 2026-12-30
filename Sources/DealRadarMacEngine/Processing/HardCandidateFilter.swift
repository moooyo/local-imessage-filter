import DealRadarAI
import DealRadarCore
import Foundation
import NaturalLanguage
import os

public enum CandidateFilterMode: String, Sendable {
    case offerDedup
    case factAttribution
}

public struct CandidateTarget: Sendable {
    public let issuer: String
    public let title: String
    public let text: String
    public let category: OfferCategory?
    public let cardType: CardType?
    public let region: String?
    public let deadline: String?
    public let urls: [String]
    public let receivedAt: String
    public let sourceId: String?
    public let excludeOfferIds: Set<String>

    public init(
        issuer: String,
        title: String,
        text: String,
        category: OfferCategory? = nil,
        cardType: CardType? = nil,
        region: String? = nil,
        deadline: String? = nil,
        urls: [String] = [],
        receivedAt: String = ISO8601Timestamp.string(),
        sourceId: String? = nil,
        excludeOfferIds: Set<String> = []
    ) {
        self.issuer = issuer
        self.title = title
        self.text = text
        self.category = category
        self.cardType = cardType
        self.region = region
        self.deadline = deadline
        self.urls = urls
        self.receivedAt = receivedAt
        self.sourceId = sourceId
        self.excludeOfferIds = excludeOfferIds
    }
}

/// Decoupled 3-stage dedup/attribution candidate recall funnel (independent of user search):
/// - Stage 1: Deterministic `entity_keys` intersection + mode window (`offerDedup`: 60d / overlapping;
///   `factAttribution`: 120d cross-month payouts) + hard exclusions (debit vs. credit, conflicting region,
///   `split_from_ids_json`, `split_from_source_ids_json`).
/// - Stage 2: If Stage 1 pool has <= 8 candidates, pass ALL candidates directly to 4B Match (100% recall);
///   when > 8 exist, rank by 5 independent signals and take Top 8.
public enum HardCandidateFilter {
    public static let maxMatchCandidates = 8

    /// Pre-decoded Stage-1 candidate metadata avoiding repeated `JSONDecoder`, `extractEntityKeys`,
    /// `ISO8601DateFormatter`, and region scans across multi-card articles and `LibraryMaintenanceService`.
    /// Stage-2 / plausibility lexical features (`normTitle`, 2-grams, numeric fingerprints) are lazily computed
    /// once per candidate under a lightweight lock so unused candidates pay zero extra cost while repeated
    /// comparisons in large bank buckets (`O(M^2)`) become O(1) cache hits.
    public struct PreparedCandidate: Sendable {
        final class LexicalCache: @unchecked Sendable {
            private struct State {
                var normTitle: String?
                var titleGrams: Set<String>?
                var stage2Nums: Set<String>?
                var stage2Grams: Set<String>?
                var titleBenefitNums: Set<String>?
                var prefix100Grams: Set<String>?
            }
            private let lock = OSAllocatedUnfairLock(initialState: State())

            func normTitle(for offer: OfferRecord) -> String {
                if let cached = lock.withLock({ $0.normTitle }) { return cached }
                let computed = HardCandidateFilter.normalizeTitleForComparison(offer.title, issuer: offer.issuer)
                return lock.withLock { state in
                    if let existing = state.normTitle { return existing }
                    state.normTitle = computed
                    return computed
                }
            }

            func titleGrams(for offer: OfferRecord) -> Set<String> {
                if let cached = lock.withLock({ $0.titleGrams }) { return cached }
                let norm = normTitle(for: offer)
                let computed = norm.isEmpty ? Set<String>() : HardCandidateFilter.extractCJK2GramsAndTokens(norm)
                return lock.withLock { state in
                    if let existing = state.titleGrams { return existing }
                    state.titleGrams = computed
                    return computed
                }
            }

            func stage2Nums(for offer: OfferRecord) -> Set<String> {
                if let cached = lock.withLock({ $0.stage2Nums }) { return cached }
                let normalized = HardCandidateFilter.normalizeChineseNumerals("\(offer.title) \(offer.benefit) \(offer.cadence ?? "")")
                let computed = HardCandidateFilter.extractNumericFingerprintsNormalized(normalized)
                return lock.withLock { state in
                    if let existing = state.stage2Nums { return existing }
                    state.stage2Nums = computed
                    return computed
                }
            }

            func stage2Grams(for offer: OfferRecord) -> Set<String> {
                if let cached = lock.withLock({ $0.stage2Grams }) { return cached }
                let normalized = HardCandidateFilter.normalizeChineseNumerals("\(offer.title) \(offer.benefit)")
                let computed = HardCandidateFilter.extractCJK2GramsAndTokens(normalized)
                return lock.withLock { state in
                    if let existing = state.stage2Grams { return existing }
                    state.stage2Grams = computed
                    return computed
                }
            }

            func titleBenefitNums(for offer: OfferRecord) -> Set<String> {
                if let cached = lock.withLock({ $0.titleBenefitNums }) { return cached }
                let normalized = HardCandidateFilter.normalizeChineseNumerals("\(offer.title) \(offer.benefit)")
                let computed = HardCandidateFilter.extractNumericFingerprintsNormalized(normalized)
                return lock.withLock { state in
                    if let existing = state.titleBenefitNums { return existing }
                    state.titleBenefitNums = computed
                    return computed
                }
            }

            func prefix100Grams(for offer: OfferRecord) -> Set<String> {
                if let cached = lock.withLock({ $0.prefix100Grams }) { return cached }
                let normalized = HardCandidateFilter.normalizeChineseNumerals("\(offer.title) \(String(offer.benefit.prefix(100)))")
                let computed = HardCandidateFilter.extractCJK2GramsAndTokens(normalized)
                return lock.withLock { state in
                    if let existing = state.prefix100Grams { return existing }
                    state.prefix100Grams = computed
                    return computed
                }
            }
        }

        public let offer: OfferRecord
        let canonicalIssuerKey: String
        let primaryIssuerDomain: IssuerDomain?
        let sourceIds: Set<String>
        let splitFromSourceIds: Set<String>
        let splitFromIds: Set<String>
        let providers: Set<String>
        public let allEntityKeys: Set<String>
        let issuerProtected: Bool
        let cardType: CardType?
        let explicitRegion: String?
        let publishedDate: Date?
        let isLongTerm: Bool
        let deadlineEndDate: Date?
        let specificCampaignURLs: Set<String>
        let genericURLs: Set<String>
        let lexicalCache: LexicalCache

        func normTitle() -> String { lexicalCache.normTitle(for: offer) }
        func titleGrams() -> Set<String> { lexicalCache.titleGrams(for: offer) }
        func stage2Nums() -> Set<String> { lexicalCache.stage2Nums(for: offer) }
        func stage2Grams() -> Set<String> { lexicalCache.stage2Grams(for: offer) }
        func titleBenefitNums() -> Set<String> { lexicalCache.titleBenefitNums(for: offer) }
        func prefix100Grams() -> Set<String> { lexicalCache.prefix100Grams(for: offer) }

        public init(_ offer: OfferRecord) {
            self.offer = offer
            let matchedIssuer = IssuerRegistry.matchKnownIssuer(rawIssuer: offer.issuer)
            self.canonicalIssuerKey = matchedIssuer?.key ?? IssuerRegistry.canonicalKey(for: offer.issuer)
            self.primaryIssuerDomain = matchedIssuer?.domain ?? IssuerRegistry.inferDomain(for: offer.issuer)
            self.sourceIds = Set(offer.sourceIds)
            self.splitFromSourceIds = Set(offer.splitFromSourceIds)
            self.splitFromIds = Set(offer.splitFromIds)
            let currentKeys = IssuerRegistry.extractEntityKeys(
                issuer: offer.issuer,
                title: offer.title,
                text: "\(offer.benefit) \(offer.path ?? "")"
            )
            let prov = Set(currentKeys).union(offer.providerKeys)
            self.providers = prov
            self.allEntityKeys = prov.union(offer.entityKeys)
            self.issuerProtected = offer.isFieldProtected("issuer")
            self.cardType = HardCandidateFilter.inferOfferCardType(offer)
            self.explicitRegion = HardCandidateFilter.inferExplicitRegion(from: "\(offer.title) \(offer.benefit) \(offer.path ?? "")")
            self.publishedDate = ISO8601Timestamp.date(from: offer.publishedAt)
            self.isLongTerm = CalendarPlanner.isLongTermDeadline(offer.deadline)
            self.deadlineEndDate = offer.deadline.flatMap { raw -> Date? in
                guard let parsed = CalendarPlanner.parseDeadline(raw) else { return nil }
                switch parsed {
                case .dateOnly(let civil):
                    return civil.date(hour: 23, minute: 59)
                case .timed(let instant):
                    return instant
                }
            }

            var specific = Set<String>()
            var generic = Set<String>()
            for entry in offer.entries {
                if entry.kind == .url {
                    let norm = EntryNormalizer.normalizeURL(entry.value)
                    if HardCandidateFilter.isSpecificCampaignURL(norm) {
                        specific.insert(norm)
                    } else if !norm.isEmpty {
                        generic.insert(norm)
                    }
                } else if !entry.value.isEmpty {
                    specific.insert(entry.value)
                }
            }
            self.specificCampaignURLs = specific
            self.genericURLs = generic
            self.lexicalCache = LexicalCache()
        }
    }

    public static func prepareCandidates(
        _ allOffers: [OfferRecord],
        includeDeleted: Bool = false
    ) -> [PreparedCandidate] {
        allOffers.compactMap { offer in
            (includeDeleted || offer.deletedAt == nil) ? PreparedCandidate(offer) : nil
        }
    }

    public static func selectCandidates(
        for target: CandidateTarget,
        from allOffers: [OfferRecord],
        mode: CandidateFilterMode
    ) -> [OfferRecord] {
        selectCandidates(for: target, fromPrepared: prepareCandidates(allOffers), mode: mode)
    }

    public static func selectCandidates(
        for target: CandidateTarget,
        fromPrepared prepared: [PreparedCandidate],
        mode: CandidateFilterMode
    ) -> [OfferRecord] {
        selectPreparedCandidates(for: target, fromPrepared: prepared, mode: mode).map(\.offer)
    }

    public static func selectPreparedCandidates(
        for target: CandidateTarget,
        fromPrepared prepared: [PreparedCandidate],
        mode: CandidateFilterMode
    ) -> [PreparedCandidate] {
        let targetKeys = Set(
            IssuerRegistry.extractEntityKeys(issuer: target.issuer, title: target.title, text: target.text)
        )
        guard !targetKeys.isEmpty else { return [] }
        let targetMatchedIssuer = IssuerRegistry.matchKnownIssuer(rawIssuer: target.issuer)
        let targetPrimaryKey = targetMatchedIssuer?.key ?? IssuerRegistry.canonicalKey(for: target.issuer)
        let targetPrimaryDomain = targetMatchedIssuer?.domain ?? IssuerRegistry.inferDomain(for: target.issuer)

        let targetDate = ISO8601Timestamp.date(from: target.receivedAt) ?? Date()
        let windowDays: Double = (mode == .offerDedup) ? 60.0 : 120.0
        let targetIsUndated = (target.deadline?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        let targetNormTitleForDedup = (mode == .offerDedup)
            ? normalizeTitleForComparison(target.title, issuer: target.issuer)
            : ""
        let targetNormTitleForWindow = targetIsUndated ? targetNormTitleForDedup : ""
        let targetTitleGramsForWindow = targetNormTitleForWindow.isEmpty
            ? Set<String>()
            : extractCJK2GramsAndTokens(targetNormTitleForWindow)
        let targetCardType = target.cardType ?? inferCardType(from: "\(target.title) \(target.text)")
        let targetRegion = target.region ?? inferExplicitRegion(from: "\(target.title) \(target.text)")
        let factTargetBankKey: String? = (mode == .factAttribution && targetPrimaryDomain == .bank && !targetPrimaryKey.isEmpty)
            ? targetPrimaryKey
            : nil

        // Stage 1: Deterministic entity-set pool + hard exclusions
        let stage1: [PreparedCandidate] = prepared.filter { entry in
            let cand = entry.offer
            guard !target.excludeOfferIds.contains(cand.id) else { return false }

            // Explicit user split exclusions
            if let sid = target.sourceId, entry.splitFromSourceIds.contains(sid) {
                return false
            }
            if !entry.splitFromIds.isEmpty, !target.excludeOfferIds.isDisjoint(with: entry.splitFromIds) {
                return false
            }

            // Exclude unrelated banks in factAttribution whenever both target and candidate carry disjoint
            // explicit bank keys (and keep honoring user-protected issuer corrections against stale aliases).
            if let bankKey = factTargetBankKey {
                if entry.issuerProtected, !entry.providers.contains(bankKey) {
                    return false
                }
                if entry.primaryIssuerDomain == .bank,
                   entry.canonicalIssuerKey != bankKey,
                   !entry.providers.contains(bankKey) {
                    return false
                }
            }

            // Prevent payment-rail keys (wechatpay, alipay, unionpay, cloudquickpass) from flooding
            // offer dedup candidates with completely unrelated banks or airlines.
            if mode == .offerDedup,
               let tDomain = targetPrimaryDomain,
               (tDomain == .bank || tDomain == .airline),
               entry.primaryIssuerDomain == tDomain,
               entry.canonicalIssuerKey != targetPrimaryKey,
               !entry.providers.contains(targetPrimaryKey) {
                return false
            }

            guard !targetKeys.isDisjoint(with: entry.allEntityKeys) else { return false }

            // Debit vs. credit conflict when both sides explicitly specify card type
            if let tType = targetCardType, let cType = entry.cardType, tType != cType {
                return false
            }

            // Incompatible regional branches when both sides explicitly name a city/province
            if let tReg = targetRegion, let cReg = entry.explicitRegion, tReg != cReg {
                return false
            }

            // Distinct explicit campaign deadlines represent separate campaign rounds (e.g. Oct vs Dec,
            // or Wave 1 vs Wave 2 within the same month) and stay separate cards so each round floats
            // to Discovery on arrival and renders its own calendar cutoff.
            // Same-source revisions (e.g. delayed .icloud poster correcting an earlier text-only deadline)
            // remain eligible to update the offer produced by the same source.
            let isSameSourceRevision = target.sourceId.map { entry.sourceIds.contains($0) } ?? false
            if mode == .offerDedup, !isSameSourceRevision, !deadlinesCompatibleForDedup(target.deadline, cand.deadline) {
                let allowClaimGracePass = !targetPrimaryKey.isEmpty
                    && entry.canonicalIssuerKey == targetPrimaryKey
                    && !targetNormTitleForDedup.isEmpty
                    && entry.normTitle() == targetNormTitleForDedup
                    && deadlinesWithinClaimGraceGap(target.deadline, cand.deadline)
                if !allowClaimGracePass {
                    return false
                }
            }

            // Time window check (known long-term validity, undated recurring/standing offers in factAttribution,
            // overlapping deadline, recent 60d / 120d, or title-gated evergreen recall for offerDedup).
            if entry.isLongTerm { return true }
            let candIsUndated = cand.deadline?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true
            if mode == .factAttribution,
               candIsUndated,
               (!(cand.cadence?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
                    || Self.isStandingUndatedOffer(cand)) {
                return true
            }
            if let candPub = entry.publishedDate {
                let deltaDays = abs(targetDate.timeIntervalSince(candPub)) / 86_400.0
                if deltaDays <= windowDays { return true }
                if mode == .offerDedup,
                   targetIsUndated,
                   !targetNormTitleForWindow.isEmpty,
                   candIsUndated,
                   Self.isStandingUndatedOffer(cand) {
                    let candNormTitle = entry.normTitle()
                    if candNormTitle == targetNormTitleForWindow {
                        return true
                    }
                    if deltaDays <= 180.0 && !candNormTitle.isEmpty {
                        let candGrams = entry.titleGrams()
                        if blendedSimilarity(targetTitleGramsForWindow, candGrams) >= 0.55 {
                            return true
                        }
                    }
                }
            }
            let postDeadlineGraceDays: Double = (mode == .factAttribution) ? windowDays : 35.0
            if let dlDate = entry.deadlineEndDate, targetDate <= dlDate.addingTimeInterval(postDeadlineGraceDays * 86_400) {
                return true
            }
            return false
        }

        // Stage 2: Small-pool full pass-through (<= 8 => 100% recall)
        if stage1.count <= maxMatchCandidates {
            return stage1.sorted { $0.offer.publishedAt > $1.offer.publishedAt }
        }

        // Large-pool multi-signal ranking -> Top 8
        var targetSpecificURLs = Set<String>()
        var targetGenericURLs = Set<String>()
        for raw in target.urls {
            let norm = EntryNormalizer.normalizeURL(raw)
            if isSpecificCampaignURL(norm) {
                targetSpecificURLs.insert(norm)
            } else if !norm.isEmpty {
                targetGenericURLs.insert(norm)
            }
        }
        let targetNormTitle = !targetNormTitleForWindow.isEmpty
            ? targetNormTitleForWindow
            : normalizeTitleForComparison(target.title, issuer: target.issuer)
        let targetTitleGrams = !targetNormTitleForWindow.isEmpty
            ? targetTitleGramsForWindow
            : (targetNormTitle.isEmpty ? Set<String>() : extractCJK2GramsAndTokens(targetNormTitle))
        let targetCanonText = normalizeChineseNumerals("\(target.title) \(target.text)")
        let targetNums = extractNumericFingerprintsNormalized(targetCanonText)
        let targetGrams = extractCJK2GramsAndTokens(targetCanonText)

        let scored: [(entry: PreparedCandidate, score: Double)] = stage1.map { entry in
            let cand = entry.offer
            var score = 0.0

            // Signal 1: Exact normalized campaign URL match (+100 specific landing page, +15 roundup/article URL)
            if !targetSpecificURLs.isEmpty && !targetSpecificURLs.isDisjoint(with: entry.specificCampaignURLs) {
                score += 100.0
            } else if !targetGenericURLs.isEmpty && !targetGenericURLs.isDisjoint(with: entry.genericURLs) {
                score += 15.0
            }

            // Signal 2: Same canonical issuer (+40) — keeps same-bank matches ahead of cross-channel candidates
            if !targetPrimaryKey.isEmpty, entry.canonicalIssuerKey == targetPrimaryKey {
                score += 40.0
            }

            // Signal 3: Dedicated normalized title similarity (+45 exact, +0...35 fuzzy)
            if !targetNormTitle.isEmpty {
                let candNormTitle = entry.normTitle()
                if candNormTitle == targetNormTitle {
                    score += 45.0
                } else if !targetTitleGrams.isEmpty && !candNormTitle.isEmpty {
                    let candTitleGrams = entry.titleGrams()
                    score += 35.0 * blendedSimilarity(targetTitleGrams, candTitleGrams)
                }
            }

            // Signal 4: Proportional numeric fingerprint overlap (+0...25, excluding date month/day digits)
            if !targetNums.isEmpty {
                let candNums = entry.stage2Nums()
                if !candNums.isEmpty {
                    score += 25.0 * blendedSimilarity(targetNums, candNums)
                }
            }

            // Signal 5: Combined title+benefit n-gram similarity (+0...30, Jaccard + containment blend)
            if !targetGrams.isEmpty {
                let candGrams = entry.stage2Grams()
                if !candGrams.isEmpty {
                    score += 30.0 * blendedSimilarity(targetGrams, candGrams)
                }
            }

            // Signal 6: Same category tie-breaker (+8; kept modest because timed_drop/task_campaign/direct_discount often oscillate)
            if let tCat = target.category, cand.category == tCat {
                score += 8.0
            }

            // Signal 7: Time / deadline proximity (+0...10)
            if let cPub = entry.publishedDate {
                let days = abs(targetDate.timeIntervalSince(cPub)) / 86_400.0
                score += max(0.0, 10.0 * (1.0 - min(days, windowDays) / windowDays))
            }

            return (entry, score)
        }

        return scored
            .sorted { lhs, rhs in
                if lhs.score != rhs.score { return lhs.score > rhs.score }
                return lhs.entry.offer.publishedAt > rhs.entry.offer.publishedAt
            }
            .prefix(maxMatchCandidates)
            .map(\.entry)
    }

    public static func formatMatchSummary(
        for offer: OfferRecord,
        sharedSpecificURL: Bool = false
    ) -> String {
        var parts = ["[\(offer.canonicalIssuer)] \(offer.title) | \(offer.benefit)"]
        if let path = offer.path?.trimmingCharacters(in: .whitespacesAndNewlines), !path.isEmpty {
            parts.append("路径:\(String(path.prefix(40)))")
        }
        if let cad = offer.cadence, !cad.isEmpty { parts.append("周期:\(cad)") }
        if let dl = offer.deadline, !dl.isEmpty { parts.append("截止:\(dl)") }
        parts.append("发布:\(offer.publishedAt.prefix(10))")
        if sharedSpecificURL { parts.append("同活动链接") }
        return parts.joined(separator: " · ")
    }

    /// Distinguishes specific bank/coupon campaign landing URLs from multi-offer roundup articles
    /// (e.g. WeChat official account articles `mp.weixin.qq.com/s?...`) or bare homepages.
    public static func isSpecificCampaignURL(_ normalizedURL: String) -> Bool {
        let trimmed = normalizedURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let comps = URLComponents(string: trimmed), let host = comps.host?.lowercased() else {
            return false
        }
        if host == "mp.weixin.qq.com" || host.hasSuffix(".mp.weixin.qq.com") {
            return false
        }
        let path = comps.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let hasQuery = !(comps.query?.isEmpty ?? true)
        let hasFragment = !(comps.fragment?.isEmpty ?? true)
        return !path.isEmpty || hasQuery || hasFragment
    }

    public static func sharesSpecificCampaignURL(urls: [String], with offer: OfferRecord) -> Bool {
        let targetURLs = Set(urls.map { EntryNormalizer.normalizeURL($0) }.filter(isSpecificCampaignURL))
        guard !targetURLs.isEmpty else { return false }
        for entry in offer.entries where entry.kind == .url {
            let norm = EntryNormalizer.normalizeURL(entry.value)
            if targetURLs.contains(norm) { return true }
        }
        return false
    }

    /// Deterministic pre-Match fast path for offer deduplication.
    /// Matches Stage-1 vetted candidates that share the same canonical issuer and compatible deadline when:
    /// 1. Normalized titles match (stripping invitation annotations, issuer prefix, generic suffixes, and Chinese numerals), or
    /// 2. Both share an exact specific campaign URL with compatible numeric terms and non-trivial text overlap, or
    /// 3. High-confidence fuzzy overlap (`title+benefit` 2-gram Jaccard >= 0.72 with title Jaccard >= 0.55, or >= 0.80 overall)
    ///    with identical numeric fingerprints and no conflicting specific card product names.
    public static func deterministicOfferMatch(
        for target: CandidateTarget,
        benefit: String,
        from candidates: [OfferRecord]
    ) -> OfferRecord? {
        guard !candidates.isEmpty else { return nil }
        let targetIssuerKey = IssuerRegistry.canonicalKey(for: target.issuer)
        let normTargetTitle = normalizeTitleForComparison(target.title, issuer: target.issuer)
        guard !targetIssuerKey.isEmpty, normTargetTitle.count >= 4 else { return nil }

        let targetCanonicalText = normalizeChineseNumerals("\(target.title) \(String(benefit.prefix(80)))")
        let targetBenefitCanonical = normalizeChineseNumerals(String(benefit.prefix(80)))
        let targetNums = extractNumericFingerprints("\(target.title) \(benefit)")
        let targetBenefitNums = extractNumericFingerprints(benefit)
        let targetGrams = extractCJK2GramsAndTokens(targetCanonicalText)
        let targetBenefitGrams = extractCJK2GramsAndTokens(targetBenefitCanonical)
        let targetTitleGrams = extractCJK2GramsAndTokens(normTargetTitle)
        let targetProducts = extractDistinctCardProductTokens("\(target.title) \(benefit)")
        let targetTitleMerchants = extractDistinctMerchantKeys(title: target.title, benefit: "")
        let targetMerchants = extractDistinctMerchantKeys(title: target.title, benefit: benefit)
        let targetTitleScenes = extractDistinctSceneTokens(target.title)
        let targetScenes = extractDistinctSceneTokens("\(target.title) \(benefit)")
        let targetSpecificURLs = Set(target.urls.map { EntryNormalizer.normalizeURL($0) }.filter(isSpecificCampaignURL))
        let targetRegion = target.region ?? inferExplicitRegion(from: "\(target.title) \(benefit)")

        let matching = candidates.filter { cand in
            guard IssuerRegistry.canonicalKey(for: cand.issuer) == targetIssuerKey else { return false }
            let isSameSourceRevision = target.sourceId.map { cand.sourceIds.contains($0) } ?? false
            guard isSameSourceRevision || deadlinesCompatibleForDedup(target.deadline, cand.deadline) else { return false }

            let candRegion = inferExplicitRegion(from: "\(cand.title) \(cand.benefit) \(cand.path ?? "")")
            if let tReg = targetRegion, let cReg = candRegion, tReg != cReg {
                return false
            }

            let candProducts = extractDistinctCardProductTokens("\(cand.title) \(cand.benefit)")
            let productsConflict = (!targetProducts.isEmpty || !candProducts.isEmpty) && targetProducts != candProducts
            guard !productsConflict else { return false }

            let candTitleMerchants = extractDistinctMerchantKeys(title: cand.title, benefit: "")
            if !targetTitleMerchants.isEmpty && !candTitleMerchants.isEmpty && targetTitleMerchants.isDisjoint(with: candTitleMerchants) {
                return false
            }
            let candMerchants = extractDistinctMerchantKeys(title: cand.title, benefit: cand.benefit)
            let merchantsConflict = (!targetMerchants.isEmpty || !candMerchants.isEmpty) && targetMerchants != candMerchants
            guard !merchantsConflict else { return false }

            // Check title-scoped scenes first so sibling hub tasks whose benefits mention each other in a shared-cap note
            // (e.g. "12月加油消费返现" with "与外卖共享60元上限" vs "12月外卖消费返现" with "与加油共享60元上限") stay separate.
            let candTitleScenes = extractDistinctSceneTokens(cand.title)
            if !targetTitleScenes.isEmpty && !candTitleScenes.isEmpty && targetTitleScenes.isDisjoint(with: candTitleScenes) {
                return false
            }
            let candScenes = extractDistinctSceneTokens("\(cand.title) \(cand.benefit)")
            let scenesConflict = !targetScenes.isEmpty && !candScenes.isEmpty && targetScenes.isDisjoint(with: candScenes)
            guard !scenesConflict else { return false }

            let normCandTitle = normalizeTitleForComparison(cand.title, issuer: cand.issuer)
            let candNums = extractNumericFingerprints("\(cand.title) \(cand.benefit)")
            let candBenefitNums = extractNumericFingerprints(cand.benefit)

            // Path 1: Exact normalized title match — requires compatible numeric tiers AND meaningful benefit similarity.
            if normCandTitle == normTargetTitle {
                if !targetBenefitNums.isEmpty && !candBenefitNums.isEmpty,
                   !targetBenefitNums.isSubset(of: candBenefitNums) && !candBenefitNums.isSubset(of: targetBenefitNums) {
                    return false
                }
                if !targetNums.isEmpty && !candNums.isEmpty,
                   !targetNums.isSubset(of: candNums) && !candNums.isSubset(of: targetNums) {
                    return false
                }
                if benefit.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return true
                }
                let candBenefitGrams = extractCJK2GramsAndTokens(normalizeChineseNumerals(String(cand.benefit.prefix(80))))
                if jaccardSimilarity(targetBenefitGrams, candBenefitGrams) >= 0.35
                    || containmentSimilarity(targetBenefitGrams, candBenefitGrams) >= 0.45 {
                    return true
                }
                return false
            }

            // Path 2: Exact specific campaign landing URL match — strictly rejects distinct sibling tasks sharing a hub URL.
            if !targetSpecificURLs.isEmpty {
                let candSpecificURLs = Set(
                    cand.entries
                        .filter { $0.kind == .url }
                        .map { EntryNormalizer.normalizeURL($0.value) }
                        .filter(isSpecificCampaignURL)
                )
                if !targetSpecificURLs.isDisjoint(with: candSpecificURLs) {
                    let benefitNumbersCompatible = targetBenefitNums.isEmpty || candBenefitNums.isEmpty
                        || targetBenefitNums.isSubset(of: candBenefitNums)
                        || candBenefitNums.isSubset(of: targetBenefitNums)
                    let overallNumbersCompatible = targetNums.isEmpty || candNums.isEmpty
                        || targetNums.isSubset(of: candNums)
                        || candNums.isSubset(of: targetNums)
                    if benefitNumbersCompatible && overallNumbersCompatible {
                        let candCanonicalText = normalizeChineseNumerals("\(cand.title) \(String(cand.benefit.prefix(80)))")
                        let candGrams = extractCJK2GramsAndTokens(candCanonicalText)
                        let candBenefitGrams = extractCJK2GramsAndTokens(normalizeChineseNumerals(String(cand.benefit.prefix(80))))
                        let candTitleGrams = extractCJK2GramsAndTokens(normCandTitle)
                        if jaccardSimilarity(targetGrams, candGrams) >= 0.55
                            || (jaccardSimilarity(targetBenefitGrams, candBenefitGrams) >= 0.55
                                && blendedSimilarity(targetTitleGrams, candTitleGrams) >= 0.40) {
                            return true
                        }
                    }
                }
            }

            // Path 3: High-confidence fuzzy match (requires identical numeric fingerprints)
            if !targetNums.isEmpty || !candNums.isEmpty {
                guard targetNums == candNums else { return false }
            }

            let candCanonicalText = normalizeChineseNumerals("\(cand.title) \(String(cand.benefit.prefix(80)))")
            let candGrams = extractCJK2GramsAndTokens(candCanonicalText)
            let overallJacc = jaccardSimilarity(targetGrams, candGrams)
            if overallJacc >= 0.80 { return true }
            guard overallJacc >= 0.72 else { return false }

            let candTitleGrams = extractCJK2GramsAndTokens(normCandTitle)
            let titleJacc = jaccardSimilarity(targetTitleGrams, candTitleGrams)
            return titleJacc >= 0.55
        }

        guard !matching.isEmpty else { return nil }
        return matching.max { lhs, rhs in
            if lhs.publishedAt != rhs.publishedAt { return lhs.publishedAt < rhs.publishedAt }
            return lhs.benefit.count < rhs.benefit.count
        }
    }

    /// Lightweight pre-filter for offline AI library deduplication: returns `true` only when a candidate
    /// has enough lexical, URL, or title overlap with the target to merit calling `d3-flash-oQ4e`.
    public static func isPlausibleAIDedupCandidate(
        target: CandidateTarget,
        benefit: String,
        candidate: OfferRecord
    ) -> Bool {
        isPlausibleAIDedupCandidate(target: target, benefit: benefit, prepared: PreparedCandidate(candidate))
    }

    public static func isPlausibleAIDedupCandidate(
        target: CandidateTarget,
        benefit: String,
        prepared: PreparedCandidate,
        targetPrepared: PreparedCandidate? = nil
    ) -> Bool {
        let targetNormTitle = targetPrepared?.normTitle() ?? normalizeTitleForComparison(target.title, issuer: target.issuer)
        let candNormTitle = prepared.normTitle()
        if !deadlinesCompatibleForDedup(target.deadline, prepared.offer.deadline) {
            let sameIssuer = !prepared.canonicalIssuerKey.isEmpty
                && IssuerRegistry.canonicalKey(for: target.issuer) == prepared.canonicalIssuerKey
            let allowClaimGracePass = sameIssuer
                && !targetNormTitle.isEmpty
                && targetNormTitle == candNormTitle
                && deadlinesWithinClaimGraceGap(target.deadline, prepared.offer.deadline)
            guard allowClaimGracePass else { return false }
        }
        if !prepared.specificCampaignURLs.isEmpty {
            let targetURLs: Set<String>
            if let tp = targetPrepared {
                targetURLs = tp.specificCampaignURLs
            } else {
                targetURLs = Set(target.urls.map { EntryNormalizer.normalizeURL($0) }.filter(isSpecificCampaignURL))
            }
            if !targetURLs.isEmpty && !targetURLs.isDisjoint(with: prepared.specificCampaignURLs) {
                return true
            }
        }

        if !targetNormTitle.isEmpty && targetNormTitle == candNormTitle { return true }

        let targetNums = targetPrepared?.titleBenefitNums()
            ?? extractNumericFingerprintsNormalized(normalizeChineseNumerals("\(target.title) \(benefit)"))
        let candNums = prepared.titleBenefitNums()
        let disjointNumbers = !targetNums.isEmpty && !candNums.isEmpty && targetNums.isDisjoint(with: candNums)

        let targetTitleGrams = targetPrepared?.titleGrams() ?? extractCJK2GramsAndTokens(targetNormTitle)
        let candTitleGrams = prepared.titleGrams()
        let titleSim = blendedSimilarity(targetTitleGrams, candTitleGrams)
        if titleSim >= (disjointNumbers ? 0.55 : 0.38) { return true }

        guard !disjointNumbers else { return false }

        let targetGrams = targetPrepared?.prefix100Grams()
            ?? extractCJK2GramsAndTokens(normalizeChineseNumerals("\(target.title) \(String(benefit.prefix(100)))"))
        let candGrams = prepared.prefix100Grams()
        return jaccardSimilarity(targetGrams, candGrams) >= 0.28 || containmentSimilarity(targetGrams, candGrams) >= 0.48
    }

    private static let dedupAnnotationRegex = try! NSRegularExpression(
        pattern: #"[（(]\s*(?:受邀|特邀|限时|邀约|专享)\s*[）)]"#
    )
    private static let commaInNumberRegex = try! NSRegularExpression(
        pattern: #"(?<=\d),(?=(?:\d{3})+(?!\d))"#
    )
    private static let arabicMagnitudeUnitRegex = try! NSRegularExpression(
        pattern: #"(\d+(?:\.\d+)?)(千万|百万|十万|万(?!事达|豪|象|达|里|宁|科|能)|千|百(?!货|夫|度|姓|分))"#
    )
    private static let chineseSub10kPattern = #"(?:[一二两三四五六七八九]千(?:(?:零?[一二两三四五六七八九]百)?(?:零?(?:[一二两三四五六七八九]?十[一二三四五六七八九]?)|零[一二三四五六七八九])?)?|[一二两三四五六七八九]百(?:零?(?:[一二两三四五六七八九]?十[一二三四五六七八九]?)|零[一二三四五六七八九])?|[二三四五六七八九]十[一二三四五六七八九]?|十[一二三四五六七八九])"#
    private static let chineseWanPrefixPattern = #"(?:[一二两三四五六七八九]千|[一二两三四五六七八九]百(?:[一二两三四五六七八九]?十[一二三四五六七八九]?)?|[二三四五六七八九]十[一二三四五六七八九]?|十[一二三四五六七八九]?|[一二两三四五六七八九])"#
    private static let chineseCompoundNumeralRegex = try! NSRegularExpression(
        pattern: #"(?:"# + chineseWanPrefixPattern + #"万(?!事达|豪|象|达|里|宁|科|能)(?:零?"# + chineseSub10kPattern + #"|零[一二三四五六七八九])?|"# + chineseSub10kPattern + #")"#
    )
    private static let chineseUnitDigitRegex = try! NSRegularExpression(
        pattern: #"([一二两三四五六七八九十])([倍折])"#
    )
    private static let genericTitleSuffixes: [String] = [
        "优惠活动", "专项活动", "活动", "优惠",
    ]
    private static let distinctCardProductMarkers: [String] = [
        "兴青年", "车主", "商旅", "健康", "尊然", "鼎致", "经典白", "百夫长", "safari",
        "运通", "visa", "万事达", "jcb", "南航", "东航", "海航", "国航", "厦航", "川航",
        "希尔顿", "万豪", "洲际", "华住", "星青年", "沃德", "优享白", "臻萃", "悦卡", "超然",
        "全球支付", "黑金", "大山白", "正青春", "星座", "航司白",
    ]
    private static let merchantIssuerKeys: Set<String> = Set(
        IssuerRegistry.allIssuers.filter { $0.domain == .merchant }.map(\.key)
    )
    private static let distinctSceneMarkers: [String] = [
        "加油", "外卖", "餐饮", "商超", "超市", "百货", "出行", "打车", "网约车",
        "充电", "电影", "影音", "酒店", "机票", "航空", "话费", "水电", "缴费",
        "境外", "海淘", "旅游", "景区", "门票", "咖啡", "茶饮", "快递", "医保", "还款",
    ]

    private static func parseChineseSub10k(_ s: String) -> Int? {
        let digits: [Character: Int] = [
            "零": 0, "一": 1, "二": 2, "两": 2, "三": 3, "四": 4,
            "五": 5, "六": 6, "七": 7, "八": 8, "九": 9,
        ]
        let units: [Character: Int] = ["十": 10, "百": 100, "千": 1000]
        var total = 0
        var current: Int?
        for ch in s {
            if let d = digits[ch] {
                current = (d == 0) ? nil : d
            } else if let u = units[ch] {
                let factor = current ?? (u == 10 ? 1 : 0)
                guard factor > 0 else { return nil }
                total += factor * u
                current = nil
            } else {
                return nil
            }
        }
        if let c = current {
            total += c
        }
        return total > 0 ? total : nil
    }

    private static func parseChineseCompoundInteger(_ s: String) -> Int? {
        if let wanIdx = s.firstIndex(of: "万") {
            let left = String(s[..<wanIdx])
            let right = String(s[s.index(after: wanIdx)...])
            guard let leftVal = parseChineseSub10k(left) else { return nil }
            if right.isEmpty {
                return leftVal * 10_000
            }
            guard let rightVal = parseChineseSub10k(right) else { return nil }
            return leftVal * 10_000 + rightVal
        }
        return parseChineseSub10k(s)
    }

    private static func formatScaledNumber(_ value: Double) -> String {
        let rounded = value.rounded()
        if abs(value - rounded) < 1e-9, rounded >= 0, rounded < Double(Int.max) {
            return String(Int(rounded))
        }
        var formatted = String(format: "%.4f", value)
        while formatted.contains(".") && (formatted.hasSuffix("0") || formatted.hasSuffix(".")) {
            formatted.removeLast()
        }
        return formatted
    }

    private static func replaceRegexMatches(
        in text: String,
        regex: NSRegularExpression,
        transform: (NSTextCheckingResult, String) -> String?
    ) -> String {
        let matches = regex.matches(in: text, range: NSRange(text.startIndex..<text.endIndex, in: text))
        guard !matches.isEmpty else { return text }
        var out = ""
        out.reserveCapacity(text.count)
        var cursor = text.startIndex
        for match in matches {
            guard let r = Range(match.range, in: text) else { continue }
            out += text[cursor..<r.lowerBound]
            if let replacement = transform(match, text) {
                out += replacement
            } else {
                out += text[r]
            }
            cursor = r.upperBound
        }
        out += text[cursor..<text.endIndex]
        return out
    }

    public static func normalizeChineseNumerals(_ text: String) -> String {
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        var result = commaInNumberRegex.stringByReplacingMatches(in: text, range: range, withTemplate: "")
        if result.contains("半价") { result = result.replacingOccurrences(of: "半价", with: "5折") }
        if result.contains("双倍") { result = result.replacingOccurrences(of: "双倍", with: "2倍") }
        if result.contains("满万") { result = result.replacingOccurrences(of: "满万", with: "满10000") }
        if result.contains("满千") { result = result.replacingOccurrences(of: "满千", with: "满1000") }

        result = replaceRegexMatches(in: result, regex: arabicMagnitudeUnitRegex) { match, source in
            guard let rNum = Range(match.range(at: 1), in: source),
                  let rUnit = Range(match.range(at: 2), in: source),
                  let base = Double(source[rNum]) else {
                return nil
            }
            let multiplier: Double
            switch source[rUnit] {
            case "千万": multiplier = 10_000_000
            case "百万": multiplier = 1_000_000
            case "十万": multiplier = 100_000
            case "万": multiplier = 10_000
            case "千": multiplier = 1_000
            case "百": multiplier = 100
            default: return nil
            }
            return formatScaledNumber(base * multiplier)
        }

        result = replaceRegexMatches(in: result, regex: chineseCompoundNumeralRegex) { match, source in
            guard let r = Range(match.range, in: source),
                  let parsed = parseChineseCompoundInteger(String(source[r])) else {
                return nil
            }
            return String(parsed)
        }

        let singleMap: [Substring: String] = [
            "一": "1", "二": "2", "两": "2", "三": "3", "四": "4",
            "五": "5", "六": "6", "七": "7", "八": "8", "九": "9", "十": "10",
        ]
        result = replaceRegexMatches(in: result, regex: chineseUnitDigitRegex) { match, source in
            guard let rDig = Range(match.range(at: 1), in: source),
                  let rUnit = Range(match.range(at: 2), in: source),
                  let d = singleMap[source[rDig]] else {
                return nil
            }
            return d + source[rUnit]
        }
        return result
    }

    public static func normalizeTitleForDedup(_ title: String) -> String {
        let range = NSRange(title.startIndex..<title.endIndex, in: title)
        let noNote = dedupAnnotationRegex.stringByReplacingMatches(in: title, range: range, withTemplate: "")
        let numNorm = normalizeChineseNumerals(noNote)
        let stripped = numNorm.lowercased().unicodeScalars.filter { scalar in
            !CharacterSet.whitespacesAndNewlines.contains(scalar)
                && !CharacterSet.punctuationCharacters.contains(scalar)
                && !CharacterSet.symbols.contains(scalar)
        }
        return String(String.UnicodeScalarView(stripped))
    }

    private static let normalizedPrefixesByIssuerKey: [String: [String]] = {
        var map: [String: [String]] = [:]
        map.reserveCapacity(IssuerRegistry.allIssuers.count)
        for issuer in IssuerRegistry.allIssuers {
            let prefixes = ([issuer.canonicalName] + issuer.aliases)
                .map { normalizeTitleForDedup($0) }
                .filter { $0.count >= 2 }
                .sorted { $0.count > $1.count }
            map[issuer.key] = prefixes
        }
        return map
    }()

    /// Strips redundant leading bank name/alias prefixes (e.g. "农行云闪付满2000减50" -> "云闪付满2000减50")
    /// and generic trailing nouns ("活动", "优惠") when comparing two titles from the same issuer.
    static func normalizeTitleForComparison(_ title: String, issuer: String) -> String {
        var norm = normalizeTitleForDedup(title)
        guard norm.count >= 6 else { return norm }

        if let known = IssuerRegistry.matchKnownIssuer(rawIssuer: issuer),
           let prefixes = normalizedPrefixesByIssuerKey[known.key] {
            for prefix in prefixes where norm.hasPrefix(prefix) && norm.count - prefix.count >= 4 {
                norm = String(norm.dropFirst(prefix.count))
                break
            }
        }

        for suffix in genericTitleSuffixes where norm.hasSuffix(suffix) && norm.count - suffix.count >= 4 {
            norm = String(norm.dropLast(suffix.count))
            break
        }
        return norm
    }

    private static func extractDistinctCardProductTokens(_ text: String) -> Set<String> {
        let lowered = text.lowercased()
        return Set(distinctCardProductMarkers.filter { lowered.contains($0) })
    }

    private static func extractDistinctMerchantKeys(title: String, benefit: String) -> Set<String> {
        Set(
            IssuerRegistry.extractEntityKeys(issuer: "", title: title, text: benefit)
                .filter { merchantIssuerKeys.contains($0) }
        )
    }

    private static func extractDistinctSceneTokens(_ text: String) -> Set<String> {
        Set(distinctSceneMarkers.filter { text.contains($0) })
    }

    private static func jaccardSimilarity(_ lhs: Set<String>, _ rhs: Set<String>) -> Double {
        guard !lhs.isEmpty, !rhs.isEmpty else { return 0.0 }
        let (smaller, larger) = lhs.count <= rhs.count ? (lhs, rhs) : (rhs, lhs)
        var overlap = 0
        for item in smaller where larger.contains(item) {
            overlap += 1
        }
        let unionCount = lhs.count + rhs.count - overlap
        guard unionCount > 0 else { return 0.0 }
        return Double(overlap) / Double(unionCount)
    }

    private static func containmentSimilarity(_ lhs: Set<String>, _ rhs: Set<String>) -> Double {
        guard !lhs.isEmpty, !rhs.isEmpty else { return 0.0 }
        let (smaller, larger) = lhs.count <= rhs.count ? (lhs, rhs) : (rhs, lhs)
        var overlap = 0
        for item in smaller where larger.contains(item) {
            overlap += 1
        }
        return Double(overlap) / Double(smaller.count)
    }

    private static func blendedSimilarity(_ lhs: Set<String>, _ rhs: Set<String>) -> Double {
        guard !lhs.isEmpty, !rhs.isEmpty else { return 0.0 }
        let (smaller, larger) = lhs.count <= rhs.count ? (lhs, rhs) : (rhs, lhs)
        var overlap = 0
        for item in smaller where larger.contains(item) {
            overlap += 1
        }
        let unionCount = lhs.count + rhs.count - overlap
        guard unionCount > 0 else { return 0.0 }
        let jacc = Double(overlap) / Double(unionCount)
        let contain = Double(overlap) / Double(smaller.count)
        return 0.5 * jacc + 0.5 * contain
    }

    private static func deadlinesCompatibleForDedup(_ lhs: String?, _ rhs: String?) -> Bool {
        let a = lhs?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let b = rhs?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if a.isEmpty || b.isEmpty || a == b { return true }
        if CalendarPlanner.isLongTermDeadline(a) && CalendarPlanner.isLongTermDeadline(b) { return true }
        // Distinct explicit calendar dates (e.g. 2026-10-25 vs 2026-11-01) indicate separate campaign periods.
        return false
    }

    /// Returns true when two explicit ISO dates differ by 1...6 calendar days (strictly under a 7-day
    /// weekly cycle) so a spend cutoff (e.g. `2026-12-31`) and a delayed claim cutoff (`2027-01-05`)
    /// on the exact same bank + title can pass through to `MatchCodec` for dedup verification.
    private static func deadlinesWithinClaimGraceGap(_ lhs: String?, _ rhs: String?) -> Bool {
        guard let aRaw = lhs?.trimmingCharacters(in: .whitespacesAndNewlines),
              let bRaw = rhs?.trimmingCharacters(in: .whitespacesAndNewlines),
              let a = CivilDate(isoString: aRaw),
              let b = CivilDate(isoString: bRaw) else {
            return false
        }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        guard let da = cal.date(from: DateComponents(year: a.year, month: a.month, day: a.day)),
              let db = cal.date(from: DateComponents(year: b.year, month: b.month, day: b.day)),
              let days = cal.dateComponents([.day], from: da, to: db).day else {
            return false
        }
        let gap = abs(days)
        return gap >= 1 && gap <= 6
    }

    // MARK: - Signal & Hard-Exclusion Helpers

    private static let numberRegex = try! NSRegularExpression(pattern: #"\d+(?:\.\d+)?%?"#)
    private static let singleDigitRewardUnits: Set<Character> = ["元", "块", "折", "倍", "次", "张", "笔", "点"]
    private static let singleDigitRewardLeadChars: Set<Character> = ["减", "返", "送", "得", "领", "满"]

    public static func extractNumericFingerprints(_ text: String) -> Set<String> {
        extractNumericFingerprintsNormalized(normalizeChineseNumerals(text))
    }

    static func extractNumericFingerprintsNormalized(_ normalized: String) -> Set<String> {
        let range = NSRange(normalized.startIndex..<normalized.endIndex, in: normalized)
        var out = Set<String>()
        for match in numberRegex.matches(in: normalized, range: range) {
            if let r = Range(match.range, in: normalized) {
                let val = String(normalized[r])
                guard val != "2024" && val != "2025" && val != "2026" && val != "2027" && val != "2028" else {
                    continue
                }
                let nextChar: Character? = r.upperBound < normalized.endIndex ? normalized[r.upperBound] : nil
                // Ignore bare calendar month/day/year tokens (e.g. "12月", "31日", "10号") so unrelated promos don't collide.
                if let nextChar,
                   (nextChar == "月" || nextChar == "日" || nextChar == "号" || nextChar == "年"),
                   !val.contains("%") && !val.contains(".") {
                    continue
                }
                if val.count == 1 {
                    // Retain single-digit reward/quota numbers tied to explicit units (`5元`, `8元`, `3倍`, `1次`, `5折`)
                    // or directly preceded by reward verbs (`减5`, `返8`) so distinct single-digit tiers stay distinct.
                    if let nextChar, singleDigitRewardUnits.contains(nextChar) {
                        let unit = (nextChar == "块") ? "元" : String(nextChar)
                        out.insert("\(val)\(unit)")
                    } else if r.lowerBound > normalized.startIndex {
                        let prevChar = normalized[normalized.index(before: r.lowerBound)]
                        if singleDigitRewardLeadChars.contains(prevChar) {
                            out.insert("\(val)元")
                        }
                    }
                    continue
                }
                out.insert(val)
            }
        }
        return out
    }

    private static let threadTokenizerKey = "DealRadar.HardCandidateFilter.wordTokenizer"

    private static func threadLocalWordTokenizer() -> NLTokenizer {
        let dict = Thread.current.threadDictionary
        if let existing = dict[threadTokenizerKey] as? NLTokenizer {
            return existing
        }
        let created = NLTokenizer(unit: .word)
        dict[threadTokenizerKey] = created
        return created
    }

    public static func extractCJK2GramsAndTokens(_ text: String) -> Set<String> {
        var set = Set<String>()
        let lower = text.lowercased()
        let tokenizer = threadLocalWordTokenizer()
        tokenizer.string = lower
        tokenizer.enumerateTokens(in: lower.startIndex..<lower.endIndex) { r, _ in
            let w = String(lower[r]).trimmingCharacters(in: .whitespacesAndNewlines)
            if w.count >= 2 { set.insert(w) }
            return true
        }
        let cjkChars = lower.filter { ch in
            ch.unicodeScalars.allSatisfy { (0x4E00...0x9FFF).contains($0.value) }
        }
        let arr = Array(cjkChars)
        if arr.count >= 2 {
            for i in 0..<(arr.count - 1) {
                set.insert(String([arr[i], arr[i + 1]]))
            }
        }
        return set
    }

    private static func inferCardType(from text: String) -> CardType? {
        let hasDebit = text.contains("借记卡") || text.contains("储蓄卡")
        let hasCredit = text.contains("信用卡") || text.contains("贷记卡")
        if hasDebit && !hasCredit { return .debit }
        if hasCredit && !hasDebit { return .credit }
        return nil
    }

    private static func inferOfferCardType(_ offer: OfferRecord) -> CardType? {
        if let fit = offer.fitPredicate, !fit.clauses.isEmpty {
            let types = Set(fit.clauses.compactMap(\.cardType))
            if types.count == 1 { return types.first }
        }
        return inferCardType(from: "\(offer.title) \(offer.benefit) \(offer.path ?? "")")
    }

    private static let standingOfferMarkers = [
        "每周", "每月", "每日", "每天", "每年", "每逢", "逢周", "生日", "全年", "常驻",
    ]
    private static let monthPeriodTitleRegex = try! NSRegularExpression(pattern: #"(?:1[0-2]|[1-9])月"#)

    private static func isStandingUndatedOffer(_ offer: OfferRecord) -> Bool {
        let titleRange = NSRange(offer.title.startIndex..<offer.title.endIndex, in: offer.title)
        if monthPeriodTitleRegex.firstMatch(in: offer.title, range: titleRange) != nil {
            return false
        }
        let combined = "\(offer.cadence ?? "") \(offer.title) \(offer.benefit)"
        return standingOfferMarkers.contains { combined.contains($0) }
    }

    private static let cityNamedInstitutionRegex = try! NSRegularExpression(
        pattern: "(?:\(IssuerRegistry.chineseMainlandRegions.joined(separator: "|")))[省市]?(?:浦东发展银行|农村商业银行|农商联合银行|农商银行|农商行|农信社|农信银行|农信|华兴银行|发展银行|商业银行|银行|航空|航司)"
    )

    static func inferExplicitRegion(from text: String) -> String? {
        let stripped = cityNamedInstitutionRegex.stringByReplacingMatches(
            in: text,
            range: NSRange(text.startIndex..<text.endIndex, in: text),
            withTemplate: ""
        )
        let found = IssuerRegistry.chineseExplicitRegions.filter { stripped.contains($0) }
        return found.count == 1 ? found[0] : nil
    }
}
