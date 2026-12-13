import Foundation
import GRDB

/// Sub-millisecond (`<1ms`) deterministic SQLite retriever supplying Top-4 short-alias (`D1`..`D4`)
/// `ActiveDealContextCard`s to the Active-Deal RAG State Machine without spending any LLM tokens.
public final class ActiveDealContextRetriever: Sendable {
    public let repository: DealRepository

    public init(repository: DealRepository) {
        self.repository = repository
    }

    /// Retrieves up to `limit` (default 4) active deals most relevant to an incoming message,
    /// ranked deterministically by canonical issuer match, verified URL/code overlap, active campaign
    /// status, and title/keyword bigram overlap, assigned short aliases `D1`..`D4`.
    public func retrieveTopCandidates(
        sender: String,
        text: String,
        ocrText: String = "",
        receivedAt: Date = Date(),
        limit: Int = 4
    ) async -> [ActiveDealContextCard] {
        guard limit > 0 else { return [] }
        let hints = IssuerRegistry.extractGroundingHints(sender: sender, text: text, ocrText: ocrText)
        let candidateIssuers = Self.extractCandidateIssuers(hints: hints, text: "\(text)\n\(ocrText)")
        let combined = "\(text)\n\(ocrText)"

        let deals: [DealItem]
        do {
            deals = try await repository.loadAllDeals()
        } catch {
            return []
        }
        return Self.rankAndFormat(
            deals: deals,
            candidateIssuers: candidateIssuers,
            extractedURLs: hints.extractedURLs,
            combinedText: combined,
            referenceDate: receivedAt,
            limit: limit
        )
    }

    /// Pure deterministic ranking & formatting helper (directly unit-testable without SQLite I/O).
    public static func rankAndFormat(
        deals: [DealItem],
        candidateIssuers: Set<String>,
        extractedURLs: [String],
        combinedText: String,
        referenceDate: Date = Date(),
        limit: Int = 4
    ) -> [ActiveDealContextCard] {
        let clampedLimit = max(1, min(limit, 8))
        let trimmedText = combinedText.trimmingCharacters(in: .whitespacesAndNewlines)
        let textBigrams = Self.charBigrams(trimmedText)
        let normalizedIncomingURLs = Set(extractedURLs.map(Self.normalizeURL))
        let hasProgressOrCompletionCue = trimmedText.range(
            of: #"(?:已累计|当前进度|已达标|已完成|已消费|还差|距离达标|恭喜|达标礼|可领奖|兑换码|券码|已解锁|奖励已)"#,
            options: .regularExpression
        ) != nil

        // Filter to relevant active/recent deals (exclude ignored, tombstoned, or expired > 45 days ago).
        let cutoffExpiry = referenceDate.addingTimeInterval(-45 * 86_400)
        var scored: [(deal: DealItem, score: Double)] = []

        for deal in deals {
            if deal.isIgnored { continue }
            if let exp = deal.expireTime, exp < cutoffExpiry { continue }

            let dealCanonical = IssuerRegistry.matchKnownIssuer(rawIssuer: deal.issuerName)?.canonicalName ?? deal.issuerName
            let issuerMatched = candidateIssuers.contains(dealCanonical)
            // When the incoming message explicitly grounds to known issuer(s), restrict strongly to matching issuers
            // (unless a verbatim URL overlaps directly).
            let dealLinks = deal.actionEntries.filter { $0.kind == .link || $0.kind == .qrCode }.map(\.value).filter { !$0.isEmpty }
            let dealCodes = deal.actionEntries.filter { $0.kind == .couponCode || $0.kind == .passphrase }.map(\.value).filter { !$0.isEmpty }
            let hasURLExactOverlap = dealLinks.contains { normalizedIncomingURLs.contains(Self.normalizeURL($0)) }
            let hasCodeExactOverlap = dealCodes.contains { code in
                code.count >= 4 && trimmedText.localizedCaseInsensitiveContains(code)
            }

            if !candidateIssuers.isEmpty && !issuerMatched && !hasURLExactOverlap && !hasCodeExactOverlap {
                continue
            }

            var score: Double = 0
            if issuerMatched { score += 40 }
            if hasURLExactOverlap { score += 55 }
            if hasCodeExactOverlap { score += 50 }

            // Active campaigns get a priority boost when incoming text carries progress or completion signals.
            if deal.offerKind == .campaign {
                if !deal.isDone {
                    score += hasProgressOrCompletionCue ? 26 : 12
                } else {
                    score += 4
                }
            } else if !deal.isDone {
                score += 6
            }

            // Title & benefit bigram overlap (0..30 points).
            let dealSurface = "\(deal.title) \(deal.benefitSummary) \(deal.campaign?.rewardDescription ?? "")"
            let dealBigrams = Self.charBigrams(dealSurface)
            if !textBigrams.isEmpty && !dealBigrams.isEmpty {
                let inter = textBigrams.intersection(dealBigrams).count
                let denom = max(1, min(textBigrams.count, dealBigrams.count))
                score += 30.0 * (Double(inter) / Double(denom))
            }

            // Recency tie-breaker (up to +5 points for deals discovered within 30 days).
            let ageDays = max(0, referenceDate.timeIntervalSince(deal.discoveredAt) / 86_400)
            score += max(0, 5.0 - ageDays / 6.0)

            if score >= 12 {
                scored.append((deal, score))
            }
        }

        scored.sort { lhs, rhs in
            if abs(lhs.score - rhs.score) > 0.01 { return lhs.score > rhs.score }
            return lhs.deal.discoveredAt > rhs.deal.discoveredAt
        }

        let dateFmt = DateFormatter()
        dateFmt.calendar = Calendar(identifier: .gregorian)
        dateFmt.locale = Locale(identifier: "en_US_POSIX")
        dateFmt.timeZone = TimeZone(identifier: "Asia/Shanghai") ?? .current
        dateFmt.dateFormat = "yyyy-MM-dd"

        return scored.prefix(clampedLimit).enumerated().map { idx, entry in
            let deal = entry.deal
            let verifiedCodes = deal.actionEntries
                .filter { ($0.kind == .couponCode || $0.kind == .passphrase) && $0.verifiedInSource && !$0.value.isEmpty }
                .map(\.value)
            let verifiedLinks = deal.actionEntries
                .filter { ($0.kind == .link || $0.kind == .qrCode) && $0.verifiedInSource && !$0.value.isEmpty }
                .map(\.value)
            let lifecycleLabel: String = switch deal.lifecycle {
            case .reward(let r): r.displayName
            case .campaign(let c): c.displayName
            }
            return ActiveDealContextCard(
                alias: "D\(idx + 1)",
                dealID: deal.id,
                issuerName: deal.issuerName,
                domain: deal.domain,
                offerKind: deal.offerKind,
                title: deal.title,
                benefitSummary: deal.benefitSummary,
                lifecycleSummary: lifecycleLabel,
                periodKey: deal.campaign?.periodKey,
                progressUnit: deal.campaign?.progressUnit,
                currentValue: deal.campaign?.currentValue,
                targetValue: deal.campaign?.effectiveTarget,
                expireDateISO: deal.expireTime.map { dateFmt.string(from: $0) },
                verifiedCodes: verifiedCodes,
                verifiedLinks: verifiedLinks
            )
        }
    }

    private static func extractCandidateIssuers(hints: MessageGroundingHints, text: String) -> Set<String> {
        var result = Set<String>()
        if let senderIssuer = hints.senderIssuer?.canonicalName {
            result.insert(senderIssuer)
        }
        if let urlIssuer = hints.urlHostIssuer?.canonicalName {
            result.insert(urlIssuer)
        }
        for sig in hints.bracketSignatures {
            if let matched = IssuerRegistry.matchKnownIssuer(rawIssuer: sig)?.canonicalName {
                result.insert(matched)
            }
        }
        if let first = IssuerRegistry.findFirstKnownIssuer(in: text)?.canonicalName {
            result.insert(first)
        }
        return result
    }

    private static func normalizeURL(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            .lowercased()
    }

    private static func charBigrams(_ text: String) -> Set<String> {
        let filtered = text.lowercased().filter { $0.isLetter || $0.isNumber }
        let chars = Array(filtered)
        guard chars.count >= 2 else { return [] }
        var set = Set<String>()
        set.reserveCapacity(chars.count)
        for i in 0..<(chars.count - 1) {
            set.insert(String([chars[i], chars[i + 1]]))
        }
        return set
    }
}
