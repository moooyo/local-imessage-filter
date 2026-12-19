import DealRadarAI
import DealRadarCore
import Foundation
import NaturalLanguage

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
    public struct PreparedCandidate: Sendable {
        public let offer: OfferRecord
        let canonicalIssuerKey: String
        let splitFromSourceIds: Set<String>
        let splitFromIds: Set<String>
        let providers: Set<String>
        let allEntityKeys: Set<String>
        let issuerProtected: Bool
        let cardType: CardType?
        let explicitRegion: String?
        let publishedDate: Date?
        let isLongTerm: Bool
        let deadlineEndDate: Date?

        public init(_ offer: OfferRecord) {
            self.offer = offer
            self.canonicalIssuerKey = IssuerRegistry.canonicalKey(for: offer.issuer)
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
            self.explicitRegion = HardCandidateFilter.inferExplicitRegion(from: "\(offer.title) \(offer.path ?? "")")
            self.publishedDate = ISO8601Timestamp.date(from: offer.publishedAt)
            self.isLongTerm = CalendarPlanner.isLongTermDeadline(offer.deadline)
            self.deadlineEndDate = offer.deadline.flatMap { CivilDate(isoString: $0)?.date(hour: 23, minute: 59) }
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
        let targetKeys = Set(
            IssuerRegistry.extractEntityKeys(issuer: target.issuer, title: target.title, text: target.text)
        )
        guard !targetKeys.isEmpty else { return [] }
        let targetPrimaryKey = IssuerRegistry.canonicalKey(for: target.issuer)

        let targetDate = ISO8601Timestamp.date(from: target.receivedAt) ?? Date()
        let windowDays: Double = (mode == .offerDedup) ? 60.0 : 120.0
        let targetCardType = target.cardType ?? inferCardType(from: "\(target.title) \(target.text)")
        let targetRegion = target.region ?? inferExplicitRegion(from: "\(target.title) \(target.text)")
        let factTargetBankKey: String? = (mode == .factAttribution)
            ? IssuerRegistry.matchKnownIssuer(rawIssuer: target.issuer).flatMap { $0.domain == .bank ? $0.key : nil }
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

            // Historical aliases may recall reposts, but cannot alone authorize a receipt
            // from a bank that the user explicitly corrected away.
            if let bankKey = factTargetBankKey, entry.issuerProtected, !entry.providers.contains(bankKey) {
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

            // Time window check (known long-term validity, overlapping deadline, or recent 60d / 120d)
            if entry.isLongTerm { return true }
            if let candPub = entry.publishedDate {
                let deltaDays = abs(targetDate.timeIntervalSince(candPub)) / 86_400.0
                if deltaDays <= windowDays { return true }
            }
            if let dlDate = entry.deadlineEndDate, targetDate <= dlDate.addingTimeInterval(35 * 86_400) {
                return true
            }
            return false
        }

        // Stage 2: Small-pool full pass-through (<= 8 => 100% recall)
        if stage1.count <= maxMatchCandidates {
            return stage1.map(\.offer).sorted { $0.publishedAt > $1.publishedAt }
        }

        // Large-pool 5-signal ranking -> Top 8
        let targetNormURLs = Set(target.urls.map { EntryNormalizer.normalizeURL($0) })
        let targetNums = extractNumericFingerprints("\(target.title) \(target.text)")
        let targetGrams = extractCJK2GramsAndTokens("\(target.title) \(target.text)")

        let scored: [(offer: OfferRecord, score: Double)] = stage1.map { entry in
            let cand = entry.offer
            var score = 0.0

            // Signal 1: Exact normalized URL / passphrase match (+100)
            if !targetNormURLs.isEmpty {
                let candURLs = Set(cand.entries.map {
                    $0.kind == .url ? EntryNormalizer.normalizeURL($0.value) : $0.value
                })
                if !targetNormURLs.isDisjoint(with: candURLs) {
                    score += 100.0
                }
            }

            // Signal 2: Shared numeric fingerprints (+25)
            if !targetNums.isEmpty {
                let candNums = extractNumericFingerprints("\(cand.title) \(cand.benefit) \(cand.cadence ?? "")")
                if !targetNums.isDisjoint(with: candNums) {
                    score += 25.0
                }
            }

            // Signal 3: Same category (+15)
            if let tCat = target.category, cand.category == tCat {
                score += 15.0
            }

            // Signal 4: NLTokenizer + CJK 2-gram overlap (+0...30) via zero-allocation jaccardSimilarity
            if !targetGrams.isEmpty {
                let candGrams = extractCJK2GramsAndTokens("\(cand.title) \(cand.benefit)")
                if !candGrams.isEmpty {
                    score += 30.0 * jaccardSimilarity(targetGrams, candGrams)
                }
            }

            // Signal 5: Time / deadline proximity (+0...10)
            if let cPub = entry.publishedDate {
                let days = abs(targetDate.timeIntervalSince(cPub)) / 86_400.0
                score += max(0.0, 10.0 * (1.0 - min(days, windowDays) / windowDays))
            }

            // Prefer offers whose current canonical issuer matches the target's primary issuer
            // over historical-only alias matches.
            if !targetPrimaryKey.isEmpty, entry.canonicalIssuerKey == targetPrimaryKey {
                score += 5.0
            }

            return (cand, score)
        }

        return scored
            .sorted { lhs, rhs in
                if lhs.score != rhs.score { return lhs.score > rhs.score }
                return lhs.offer.publishedAt > rhs.offer.publishedAt
            }
            .prefix(maxMatchCandidates)
            .map(\.offer)
    }

    public static func formatMatchSummary(for offer: OfferRecord) -> String {
        var parts = ["[\(offer.canonicalIssuer)] \(offer.title) | \(offer.benefit)"]
        if let cad = offer.cadence, !cad.isEmpty { parts.append("周期:\(cad)") }
        if let dl = offer.deadline, !dl.isEmpty { parts.append("截止:\(dl)") }
        parts.append("发布:\(offer.publishedAt.prefix(10))")
        return parts.joined(separator: " · ")
    }

    /// Deterministic pre-Match fast path for offer deduplication.
    /// Matches Stage-1 vetted candidates that share the same canonical issuer and compatible deadline when either:
    /// 1. Normalized titles match (stripping invitation annotations & normalizing Chinese numerals like 满万 -> 满10000), or
    /// 2. High-confidence fuzzy overlap (`title+benefit` 2-gram Jaccard >= 0.72 with title Jaccard >= 0.55, or >= 0.80 overall)
    ///    with identical numeric fingerprints and no conflicting specific card product names.
    public static func deterministicOfferMatch(
        for target: CandidateTarget,
        benefit: String,
        from candidates: [OfferRecord]
    ) -> OfferRecord? {
        guard !candidates.isEmpty else { return nil }
        let targetIssuerKey = IssuerRegistry.canonicalKey(for: target.issuer)
        let normTargetTitle = normalizeTitleForDedup(target.title)
        guard !targetIssuerKey.isEmpty, normTargetTitle.count >= 4 else { return nil }

        let targetCanonicalText = normalizeChineseNumerals("\(target.title) \(String(benefit.prefix(60)))")
        let targetNums = extractNumericFingerprints(normalizeChineseNumerals("\(target.title) \(benefit)"))
        let targetGrams = extractCJK2GramsAndTokens(targetCanonicalText)
        let targetTitleGrams = extractCJK2GramsAndTokens(normTargetTitle)
        let targetProducts = extractDistinctCardProductTokens(target.title)

        let matching = candidates.filter { cand in
            guard IssuerRegistry.canonicalKey(for: cand.issuer) == targetIssuerKey else { return false }
            guard deadlinesCompatibleForDedup(target.deadline, cand.deadline) else { return false }

            let normCandTitle = normalizeTitleForDedup(cand.title)
            let candNums = extractNumericFingerprints(normalizeChineseNumerals("\(cand.title) \(cand.benefit)"))

            // Exact normalized title match path
            if normCandTitle == normTargetTitle {
                if !targetNums.isEmpty && !candNums.isEmpty {
                    if targetNums == candNums { return true }
                    if targetNums.isDisjoint(with: candNums) { return false }
                }
                if benefit.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return true
                }
                let candCanonicalText = normalizeChineseNumerals("\(cand.title) \(String(cand.benefit.prefix(60)))")
                let candGrams = extractCJK2GramsAndTokens(candCanonicalText)
                return jaccardSimilarity(targetGrams, candGrams) >= 0.45
            }

            // High-confidence fuzzy match path: short-circuit on distinct card products and numeric fingerprints
            // BEFORE allocating n-grams / running NLTokenizer.
            let candProducts = extractDistinctCardProductTokens(cand.title)
            if (!targetProducts.isEmpty || !candProducts.isEmpty) && targetProducts != candProducts {
                return false
            }
            if !targetNums.isEmpty || !candNums.isEmpty {
                guard targetNums == candNums else { return false }
            }

            let candCanonicalText = normalizeChineseNumerals("\(cand.title) \(String(cand.benefit.prefix(60)))")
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

    private static let dedupAnnotationRegex = try! NSRegularExpression(
        pattern: #"[（(]\s*(?:受邀|特邀|限时|邀约|专享)\s*[）)]"#
    )
    private static let chineseNumeralSubstitutions: [(String, String)] = [
        ("满万", "满10000"), ("一万", "10000"), ("1万", "10000"),
        ("五千", "5000"), ("三千", "3000"), ("两千", "2000"), ("二千", "2000"), ("一千", "1000"), ("满千", "满1000"),
        ("五十", "50"), ("三十", "30"), ("二十", "20"),
        ("十倍", "10倍"), ("六倍", "6倍"), ("五倍", "5倍"), ("三倍", "3倍"), ("双倍", "2倍"),
        ("五折", "5折"), ("半价", "5折"),
    ]
    private static let distinctCardProductMarkers: [String] = [
        "兴青年", "车主", "商旅", "健康", "尊然", "鼎致", "经典白", "百夫长", "safari",
        "运通", "visa", "万事达", "jcb", "南航", "东航", "海航", "国航", "厦航", "川航",
        "希尔顿", "万豪", "洲际", "华住", "星青年", "沃德", "优享白", "臻萃", "悦卡", "超然",
        "全球支付", "黑金", "大山白", "正青春", "星座", "航司白",
    ]

    public static func normalizeChineseNumerals(_ text: String) -> String {
        var result = text
        for (src, dst) in chineseNumeralSubstitutions {
            if result.contains(src) {
                result = result.replacingOccurrences(of: src, with: dst)
            }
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

    private static func extractDistinctCardProductTokens(_ title: String) -> Set<String> {
        let lowered = title.lowercased()
        return Set(distinctCardProductMarkers.filter { lowered.contains($0) })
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

    private static func deadlinesCompatibleForDedup(_ lhs: String?, _ rhs: String?) -> Bool {
        let a = lhs?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let b = rhs?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if a.isEmpty || b.isEmpty || a == b { return true }
        if CalendarPlanner.isLongTermDeadline(a) && CalendarPlanner.isLongTermDeadline(b) { return true }
        // Distinct explicit calendar dates (e.g. 2026-10-25 vs 2026-11-01) indicate separate campaign periods.
        return false
    }

    // MARK: - Signal & Hard-Exclusion Helpers

    private static let numberRegex = try! NSRegularExpression(pattern: #"\d+(?:\.\d+)?%?"#)

    public static func extractNumericFingerprints(_ text: String) -> Set<String> {
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        var out = Set<String>()
        for match in numberRegex.matches(in: text, range: range) {
            if let r = Range(match.range, in: text) {
                let val = String(text[r])
                // Ignore trivial single digits like "1" or calendar years "2026"
                if val.count >= 2 && val != "2025" && val != "2026" && val != "2027" {
                    out.insert(val)
                }
            }
        }
        return out
    }

    private static let tokenizerLock = NSLock()
    private nonisolated(unsafe) static let sharedWordTokenizer = NLTokenizer(unit: .word)

    public static func extractCJK2GramsAndTokens(_ text: String) -> Set<String> {
        var set = Set<String>()
        let lower = text.lowercased()
        tokenizerLock.withLock {
            sharedWordTokenizer.string = lower
            sharedWordTokenizer.enumerateTokens(in: lower.startIndex..<lower.endIndex) { r, _ in
                let w = String(lower[r]).trimmingCharacters(in: .whitespacesAndNewlines)
                if w.count >= 2 { set.insert(w) }
                return true
            }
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

    private static func inferExplicitRegion(from text: String) -> String? {
        let found = IssuerRegistry.chineseExplicitRegions.filter { text.contains($0) }
        return found.count == 1 ? found[0] : nil
    }
}
