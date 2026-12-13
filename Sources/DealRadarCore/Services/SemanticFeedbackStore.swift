import Foundation
import NaturalLanguage

/// On-device semantic feedback retriever (`<1ms` pure-local, zero network) combining Apple
/// `NaturalLanguage` `NLEmbedding` sentence cosine similarity with character bigram Jaccard
/// and canonical issuer matching to power the M4 Fast Feedback-to-Recall Loop.
public final class SemanticFeedbackStore: Sendable {
    public let repository: DealRepository

    public init(repository: DealRepository) {
        self.repository = repository
    }

    /// Retrieves top calibration examples for Stage-2 / `StateRouter`, boosting `.rescuedFalseNegative`
    /// records so user rescues immediately prevent repeat misses.
    public func retrieveExamples(
        for probeText: String,
        limit: Int = 2,
        falseNegativeRescuesOnly: Bool = false
    ) async throws -> [UserFeedbackExample] {
        guard limit > 0 else { return [] }
        let records = try await repository.loadAIFeedbackRecords(limit: 200)
        return Self.rankExamples(
            for: probeText,
            records: records,
            limit: limit,
            falseNegativeRescuesOnly: falseNegativeRescuesOnly
        )
    }

    /// Retrieves rescued False-Negative examples specifically for **Stage-1 Triage** User Prompt tail injection
    /// (preserves static System Prompt KV prefix caches).
    public func retrieveTriageRecallExamples(
        for batchTexts: [String],
        limit: Int = 2
    ) async throws -> [UserFeedbackExample] {
        guard !batchTexts.isEmpty, limit > 0 else { return [] }
        let combined = batchTexts.prefix(8).joined(separator: "\n")
        return try await retrieveExamples(
            for: combined,
            limit: limit,
            falseNegativeRescuesOnly: true
        )
    }

    /// Medium-loop diagnostic: returns `offending_rule_id` rescue counts sorted descending so rules
    /// repeatedly overridden by the user can be targeted with `DealRadarEval ablate`.
    public func loadOffendingRuleHotspots(minCount: Int = 1) async throws -> [(ruleID: String, count: Int)] {
        try await repository.loadOffendingRuleRescueCounts(minCount: minCount)
    }

    /// Pure deterministic hybrid scorer (`NLEmbedding` cosine similarity + character bigram Jaccard +
    /// canonical issuer boost + False-Negative rescue priority), directly unit-testable without SQLite.
    public static func rankExamples(
        for probeText: String,
        records: [AIFeedbackRecord],
        limit: Int = 2,
        falseNegativeRescuesOnly: Bool = false
    ) -> [UserFeedbackExample] {
        let probeNorm = AIFeedbackRecord.normalize(probeText)
        guard probeNorm.count >= 2, limit > 0 else { return [] }

        let candidates = falseNegativeRescuesOnly
            ? records.filter { $0.correctionKind.isFalseNegativeRescue && $0.isDeal }
            : records
        guard !candidates.isEmpty else { return [] }

        let probeBigrams = charBigrams(of: probeNorm)
        let probeIssuer = IssuerRegistry.findFirstKnownIssuer(in: probeText)?.canonicalName

        // Try Apple on-device NLEmbedding sentence vector (macOS/iOS built-in); degrade seamlessly to bigram-only if unavailable.
        let embedding = NLEmbedding.sentenceEmbedding(for: .simplifiedChinese)
        let probeVector = embedding?.vector(for: String(probeText.prefix(256)))

        var scored: [(record: AIFeedbackRecord, score: Double)] = []
        for record in candidates {
            let candBigrams = charBigrams(of: record.normalizedText)
            let inter = Double(probeBigrams.intersection(candBigrams).count)
            let union = Double(probeBigrams.union(candBigrams).count)
            let bigramJaccard = union > 0 ? inter / union : 0

            var semanticSim: Double = 0
            if let probeVector,
               let candVector = embedding?.vector(for: record.snippet) {
                semanticSim = max(0, cosineSimilarity(probeVector, candVector))
            }

            // Hybrid similarity: prefer NLEmbedding when available while keeping exact lexical overlap strong.
            let baseSim = probeVector != nil
                ? max(bigramJaccard, 0.55 * semanticSim + 0.45 * bigramJaccard)
                : bigramJaccard

            let issuerMatchBoost: Double = {
                guard let probeIssuer, !record.issuerName.isEmpty else { return 0 }
                let recCanonical = IssuerRegistry.matchKnownIssuer(rawIssuer: record.issuerName)?.canonicalName ?? record.issuerName
                return (recCanonical == probeIssuer) ? 0.14 : 0
            }()

            let fnPriorityBoost: Double = record.correctionKind.isFalseNegativeRescue ? 0.08 : 0
            let totalScore = baseSim + issuerMatchBoost + fnPriorityBoost

            let threshold = falseNegativeRescuesOnly ? 0.10 : 0.08
            if baseSim >= threshold || (issuerMatchBoost > 0 && baseSim >= 0.04) {
                scored.append((record, totalScore))
            }
        }

        scored.sort { lhs, rhs in
            if abs(lhs.score - rhs.score) > 1e-6 { return lhs.score > rhs.score }
            return lhs.record.updatedAt > rhs.record.updatedAt
        }

        var seenSnippets = Set<String>()
        var output: [UserFeedbackExample] = []
        for item in scored {
            guard seenSnippets.insert(item.record.snippet).inserted else { continue }
            output.append(UserFeedbackExample(
                snippet: item.record.snippet,
                isDeal: item.record.isDeal,
                issuerName: item.record.issuerName,
                domain: item.record.domain,
                offerKind: item.record.offerKind,
                isFalseNegativeRescue: item.record.correctionKind.isFalseNegativeRescue,
                failedStage: item.record.failedStage
            ))
            if output.count >= limit { break }
        }
        return output
    }

    private static func charBigrams(of text: String) -> Set<String> {
        let chars = Array(text)
        guard chars.count >= 2 else { return text.isEmpty ? [] : [text] }
        var set = Set<String>()
        set.reserveCapacity(chars.count)
        for i in 0..<(chars.count - 1) {
            set.insert(String([chars[i], chars[i + 1]]))
        }
        return set
    }

    private static func cosineSimilarity(_ a: [Double], _ b: [Double]) -> Double {
        guard a.count == b.count, !a.isEmpty else { return 0 }
        var dot = 0.0
        var normA = 0.0
        var normB = 0.0
        for i in 0..<a.count {
            dot += a[i] * b[i]
            normA += a[i] * a[i]
            normB += b[i] * b[i]
        }
        let denom = (normA * normB).squareRoot()
        return denom > 0 ? dot / denom : 0
    }
}
