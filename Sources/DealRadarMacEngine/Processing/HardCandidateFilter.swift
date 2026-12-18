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

    public static func selectCandidates(
        for target: CandidateTarget,
        from allOffers: [OfferRecord],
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

        // Stage 1: Deterministic entity-set pool + hard exclusions
        let stage1: [(offer: OfferRecord, publishedDate: Date?)] = allOffers.compactMap { cand in
            guard cand.deletedAt == nil else { return nil }
            guard !target.excludeOfferIds.contains(cand.id) else { return nil }

            // Explicit user split exclusions
            if let sid = target.sourceId, cand.splitFromSourceIds.contains(sid) {
                return nil
            }
            if !target.excludeOfferIds.isDisjoint(with: Set(cand.splitFromIds)) {
                return nil
            }

            // Entity-keys intersection: always recall current issuer/visible fields and provider keys,
            // retaining historical entity_keys as auxiliary aliases (never replacing the current issuer).
            let currentKeys = IssuerRegistry.extractEntityKeys(
                issuer: cand.issuer,
                title: cand.title,
                text: "\(cand.benefit) \(cand.path ?? "")"
            )
            let providers = Set(currentKeys).union(cand.providerKeys)
            // Historical aliases may recall reposts, but cannot alone authorize a receipt
            // from a bank that the user explicitly corrected away.
            if mode == .factAttribution, cand.isFieldProtected("issuer"),
               let bank = IssuerRegistry.matchKnownIssuer(rawIssuer: target.issuer), bank.domain == .bank,
               !providers.contains(bank.key) { return nil }
            guard !targetKeys.isDisjoint(with: providers.union(cand.entityKeys)) else { return nil }

            // Debit vs. credit conflict when both sides explicitly specify card type
            if let tType = targetCardType,
               let cType = inferOfferCardType(cand),
               tType != cType {
                return nil
            }

            // Incompatible regional branches when both sides explicitly name a city/province
            if let tReg = targetRegion,
               let cReg = inferExplicitRegion(from: "\(cand.title) \(cand.path ?? "")"),
               tReg != cReg {
                return nil
            }

            // Time window check (known long-term validity, overlapping deadline, or recent 60d / 120d)
            let candPub = ISO8601Timestamp.date(from: cand.publishedAt)
            if CalendarPlanner.isLongTermDeadline(cand.deadline) {
                return (cand, candPub)
            }
            if let candPub {
                let deltaDays = abs(targetDate.timeIntervalSince(candPub)) / 86_400.0
                if deltaDays <= windowDays { return (cand, candPub) }
            }
            if let dl = cand.deadline,
               let dlDate = CivilDate(isoString: dl)?.date(hour: 23, minute: 59),
               targetDate <= dlDate.addingTimeInterval(35 * 86_400) {
                return (cand, candPub)
            }
            return nil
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
            let candURLs = Set(cand.entries.map {
                $0.kind == .url ? EntryNormalizer.normalizeURL($0.value) : $0.value
            })
            if !targetNormURLs.isEmpty && !targetNormURLs.isDisjoint(with: candURLs) {
                score += 100.0
            }

            // Signal 2: Shared numeric fingerprints (+25)
            let candNums = extractNumericFingerprints("\(cand.title) \(cand.benefit) \(cand.cadence ?? "")")
            if !targetNums.isEmpty && !targetNums.isDisjoint(with: candNums) {
                score += 25.0
            }

            // Signal 3: Same category (+15)
            if let tCat = target.category, cand.category == tCat {
                score += 15.0
            }

            // Signal 4: NLTokenizer + CJK 2-gram overlap (+0...30)
            let candGrams = extractCJK2GramsAndTokens("\(cand.title) \(cand.benefit)")
            if !targetGrams.isEmpty && !candGrams.isEmpty {
                let inter = targetGrams.intersection(candGrams).count
                let union = targetGrams.union(candGrams).count
                if union > 0 {
                    score += 30.0 * (Double(inter) / Double(union))
                }
            }

            // Signal 5: Time / deadline proximity (+0...10)
            if let cPub = entry.publishedDate {
                let days = abs(targetDate.timeIntervalSince(cPub)) / 86_400.0
                score += max(0.0, 10.0 * (1.0 - min(days, windowDays) / windowDays))
            }

            // Prefer offers whose current canonical issuer matches the target's primary issuer
            // over historical-only alias matches.
            if !targetPrimaryKey.isEmpty, IssuerRegistry.canonicalKey(for: cand.issuer) == targetPrimaryKey {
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
    /// When `candidates` (already vetted by Stage-1 issuer/card-type/region/split/window guards) contains an offer
    /// with the exact same canonical issuer and normalized title, compatible deadline, and aligned numeric/benefit
    /// fingerprint, return the newest matching record directly so duplicate snowballs never require AI disambiguation.
    public static func deterministicOfferMatch(
        for target: CandidateTarget,
        benefit: String,
        from candidates: [OfferRecord]
    ) -> OfferRecord? {
        guard !candidates.isEmpty else { return nil }
        let targetIssuerKey = IssuerRegistry.canonicalKey(for: target.issuer)
        let normTargetTitle = normalizeTitleForDedup(target.title)
        guard !targetIssuerKey.isEmpty, normTargetTitle.count >= 4 else { return nil }

        let targetNums = extractNumericFingerprints("\(target.title) \(benefit)")
        let targetGrams = extractCJK2GramsAndTokens("\(target.title) \(benefit)")

        let matching = candidates.filter { cand in
            guard IssuerRegistry.canonicalKey(for: cand.issuer) == targetIssuerKey else { return false }
            guard normalizeTitleForDedup(cand.title) == normTargetTitle else { return false }
            guard deadlinesCompatibleForDedup(target.deadline, cand.deadline) else { return false }

            let candNums = extractNumericFingerprints("\(cand.title) \(cand.benefit)")
            if !targetNums.isEmpty && !candNums.isEmpty {
                if targetNums == candNums { return true }
                // Distinct numeric thresholds on the exact same title (e.g. 满3000减9 vs 满1000减2) stay separate.
                if targetNums.isDisjoint(with: candNums) { return false }
            }
            let candGrams = extractCJK2GramsAndTokens("\(cand.title) \(cand.benefit)")
            guard !targetGrams.isEmpty, !candGrams.isEmpty else { return true }
            let union = targetGrams.union(candGrams).count
            guard union > 0 else { return true }
            let jaccard = Double(targetGrams.intersection(candGrams).count) / Double(union)
            return jaccard >= 0.45
        }

        guard !matching.isEmpty else { return nil }
        // Prefer the offer with the richest benefit description, breaking ties by newest publishedAt.
        return matching.max { lhs, rhs in
            if lhs.publishedAt != rhs.publishedAt { return lhs.publishedAt < rhs.publishedAt }
            return lhs.benefit.count < rhs.benefit.count
        }
    }

    public static func normalizeTitleForDedup(_ title: String) -> String {
        let stripped = title.lowercased().unicodeScalars.filter { scalar in
            !CharacterSet.whitespacesAndNewlines.contains(scalar)
                && !CharacterSet.punctuationCharacters.contains(scalar)
                && !CharacterSet.symbols.contains(scalar)
        }
        return String(String.UnicodeScalarView(stripped))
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

    public static func extractCJK2GramsAndTokens(_ text: String) -> Set<String> {
        var set = Set<String>()
        let lower = text.lowercased()
        let tokenizer = NLTokenizer(unit: .word)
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

    private static func inferExplicitRegion(from text: String) -> String? {
        let found = IssuerRegistry.chineseExplicitRegions.filter { text.contains($0) }
        return found.count == 1 ? found[0] : nil
    }
}
