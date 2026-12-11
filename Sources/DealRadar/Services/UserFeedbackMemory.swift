import Foundation

/// Compact calibration example derived from a user's manual correction (edit, offerKind switch, or ignore).
public struct UserFeedbackExample: Sendable, Hashable {
    public let snippet: String
    public let isDeal: Bool
    public let issuerName: String
    public let domain: DealDomain
    public let offerKind: OfferKind

    public init(
        snippet: String,
        isDeal: Bool,
        issuerName: String,
        domain: DealDomain,
        offerKind: OfferKind
    ) {
        self.snippet = snippet
        self.isDeal = isDeal
        self.issuerName = issuerName
        self.domain = domain
        self.offerKind = offerKind
    }

    public func formattedLine() -> String {
        if !isDeal {
            return "- 原文「\(snippet)」→ 用户标记为非目标/忽略（isDeal=false）"
        }
        return "- 原文「\(snippet)」→ 机构：\(issuerName)（\(domain.displayName)），形态：\(offerKind.rawValue)"
    }
}

/// Retrieves the most relevant user-edited deals as lightweight few-shot calibration examples
/// so classification accuracy converges toward the user's preferences over time.
public enum UserFeedbackMemory {
    /// Finds up to `limit` user-edited deals most similar to `probeText` using character bigram overlap.
    public static func retrieveRelevantExamples(
        for probeText: String,
        from deals: [DealItem],
        limit: Int = 2,
        minSimilarity: Double = 0.14
    ) -> [UserFeedbackExample] {
        let probeNorm = normalize(probeText)
        let probeBigrams = bigrams(probeNorm)
        guard !probeBigrams.isEmpty, limit > 0 else { return [] }

        var scored: [(example: UserFeedbackExample, score: Double)] = []
        for deal in deals where deal.userEdited {
            let sourceSnippet = deal.rawText.isEmpty ? deal.title : deal.rawText
            let cleanSnippet = sourceSnippet
                .replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard cleanSnippet.count >= 6 else { continue }

            let candidateNorm = normalize("\(deal.issuerName) \(deal.title) \(cleanSnippet)")
            let score = jaccard(probeBigrams, bigrams(candidateNorm))
            guard score >= minSimilarity else { continue }

            let example = UserFeedbackExample(
                snippet: String(cleanSnippet.prefix(64)),
                isDeal: deal.status != .ignored,
                issuerName: deal.issuerName,
                domain: deal.domain,
                offerKind: deal.offerKind
            )
            scored.append((example, score))
        }

        scored.sort { $0.score > $1.score }
        var unique: [UserFeedbackExample] = []
        var seen = Set<String>()
        for item in scored {
            if seen.insert(item.example.snippet).inserted {
                unique.append(item.example)
                if unique.count >= limit { break }
            }
        }
        return unique
    }

    private static func normalize(_ s: String) -> String {
        s.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .joined()
    }

    private static func bigrams(_ s: String) -> Set<String> {
        let chars = Array(s)
        guard chars.count >= 2 else { return s.isEmpty ? [] : [s] }
        var set = Set<String>()
        set.reserveCapacity(chars.count - 1)
        for i in 0..<(chars.count - 1) {
            set.insert(String([chars[i], chars[i + 1]]))
        }
        return set
    }

    private static func jaccard(_ a: Set<String>, _ b: Set<String>) -> Double {
        guard !a.isEmpty, !b.isEmpty else { return 0 }
        let inter = a.intersection(b).count
        let union = a.union(b).count
        return union > 0 ? Double(inter) / Double(union) : 0
    }
}
