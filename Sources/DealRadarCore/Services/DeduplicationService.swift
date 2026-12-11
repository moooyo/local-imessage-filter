import CryptoKit
import Foundation

public enum DuplicateMatch: Sendable {
    case unique
    case exactMessage(DealItem)
    case similarDeal(DealItem)
}

public struct GrayZoneCandidate: Sendable {
    public let existing: DealItem
    public let titleSimilarity: Double
    public let benefitSimilarity: Double

    public init(existing: DealItem, titleSimilarity: Double, benefitSimilarity: Double) {
        self.existing = existing
        self.titleSimilarity = titleSimilarity
        self.benefitSimilarity = benefitSimilarity
    }
}

public enum DeduplicationService {
    private static let shortURLHosts: Set<String> = [
        "t.cn", "t.invalid", "dpurl.cn", "u.jd.com", "3.cn", "m.tb.cn", "e.tb.cn",
        "bit.ly", "tinyurl.com", "dwz.cn", "suo.im", "url.cn", "c.tb.cn", "s.click.taobao.com"
    ]

    public static func contentHash(text: String, imagePaths: [String] = []) -> String {
        let normalized = text
            .lowercased()
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        let imageSignature = imagePaths.map { URL(fileURLWithPath: $0).lastPathComponent }.sorted().joined(separator: "|")
        let combined = "\(normalized)#\(imageSignature)"
        let digest = SHA256.hash(data: Data(combined.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    public static func isShortURL(_ raw: String) -> Bool {
        let candidate = raw.contains("://") ? raw : "https://\(raw)"
        guard let host = URL(string: candidate)?.host?.lowercased() else { return false }
        return shortURLHosts.contains(host)
    }

    /// Validates extracted links, coupon codes, and passphrases against source text + OCR transcript.
    /// Pure-ASCII coupon codes require ASCII token-boundary isolation so short substrings (e.g., "10" inside "1000")
    /// are never falsely marked verified.
    public static func verifyActionEntries(
        _ entries: [ActionEntry],
        sourceText: String,
        ocrText: String
    ) -> (entries: [ActionEntry], hasUnverifiedCodeOrLink: Bool) {
        let rawHaystack = "\(sourceText)\n\(ocrText)"
        let haystack = rawHaystack.lowercased()
        let compactHaystack = haystack.replacingOccurrences(of: " ", with: "")
        var hasUnverified = false

        let verified = entries.map { entry -> ActionEntry in
            var copy = entry
            if entry.kind == .link {
                copy.isShortURL = isShortURL(entry.value)
            }
            if entry.kind == .steps || entry.kind == .qrCode {
                copy.verifiedInSource = true
                return copy
            }
            let trimmed = entry.value.trimmingCharacters(in: .whitespacesAndNewlines)
            let needle = trimmed.lowercased()
            let matched: Bool
            if needle.isEmpty {
                matched = false
            } else if entry.kind == .link {
                let strippedScheme = needle
                    .replacingOccurrences(of: "https://", with: "")
                    .replacingOccurrences(of: "http://", with: "")
                matched = haystack.contains(needle)
                    || compactHaystack.contains(needle.replacingOccurrences(of: " ", with: ""))
                    || haystack.contains(strippedScheme)
            } else if trimmed.unicodeScalars.allSatisfy({ $0.isASCII }) {
                let escaped = NSRegularExpression.escapedPattern(for: trimmed)
                let pattern = "(?<![A-Za-z0-9])\(escaped)(?![A-Za-z0-9])"
                if let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) {
                    let range = NSRange(rawHaystack.startIndex..<rawHaystack.endIndex, in: rawHaystack)
                    matched = regex.firstMatch(in: rawHaystack, range: range) != nil
                } else {
                    matched = false
                }
            } else {
                matched = haystack.contains(needle)
                    || compactHaystack.contains(needle.replacingOccurrences(of: " ", with: ""))
            }
            copy.verifiedInSource = matched
            if !matched {
                hasUnverified = true
            }
            return copy
        }
        return (verified, hasUnverified)
    }

    public static func findDuplicate(
        for candidate: DealItem,
        in existingDeals: [DealItem],
        now: Date = Date()
    ) -> DuplicateMatch {
        // Level 1: exact message ID (including merged `associatedSources`) or content hash match.
        if let msgID = candidate.sourceMessageID,
           let match = existingDeals.first(where: {
               $0.sourceMessageID == msgID
                   || $0.associatedSources.contains(where: { $0.sourceMessageID == msgID })
           }) {
            return .exactMessage(match)
        }
        if !candidate.contentHash.isEmpty,
           let match = existingDeals.first(where: { $0.contentHash == candidate.contentHash }) {
            return .exactMessage(match)
        }

        // Level 2: cross-source semantic deal match.
        // Never merge an already-expired historical offer into an active offer.
        guard !candidate.isEffectivelyExpired(now: now) else {
            return .unique
        }

        let candidateIssuer = normalize(IssuerRegistry.canonicalName(for: candidate.issuerName))
        let candidateCodes = codeTokens(of: candidate)
        let candidateLinks = linkTokens(of: candidate)

        for existing in existingDeals where !existing.isEffectivelyExpired(now: now) {
            let existingCodes = codeTokens(of: existing)

            // Distinct coupon/voucher codes represent separate redeemable vouchers and must NEVER be merged.
            if !candidateCodes.isEmpty && !existingCodes.isEmpty {
                if candidateCodes.isDisjoint(with: existingCodes) {
                    continue
                } else {
                    return .similarDeal(existing)
                }
            }

            // Never merge a prior-period deal whose explicit expiry predates the other deal's discovery date.
            if let candExp = candidate.expireTime, candExp < existing.discoveredAt {
                continue
            }
            if let existExp = existing.expireTime, existExp < candidate.discoveredAt {
                continue
            }

            let existingIssuer = normalize(IssuerRegistry.canonicalName(for: existing.issuerName))
            let sameIssuer = !candidateIssuer.isEmpty && (
                candidateIssuer == existingIssuer
                || candidateIssuer.contains(existingIssuer)
                || existingIssuer.contains(candidateIssuer)
            )

            let titleSimilarity = jaccardBigrams(normalize(candidate.title), normalize(existing.title))
            let bothExplicitCloseExpiry: Bool = {
                guard let a = candidate.expireTime, let b = existing.expireTime else { return false }
                return abs(a.timeIntervalSince(b)) <= 3 * 24 * 3600
            }()
            let closeExpiry = areExpiryWindowsClose(candidate.expireTime, existing.expireTime)
            // When both deals share the same explicit expiry date (e.g., Dec 31), reminders sent months apart still merge.
            let withinTimeWindow = bothExplicitCloseExpiry
                || abs(candidate.discoveredAt.timeIntervalSince(existing.discoveredAt)) <= 14 * 24 * 3600

            // Shared canonical link check (including canonicalized WeChat `mp.weixin.qq.com` article URLs!).
            // Require issuer agreement AND meaningful title/benefit overlap so multi-offer roundup articles
            // from the same bank never falsely merge unrelated offers.
            let existingLinks = linkTokens(of: existing)
            let sharedLinks = candidateLinks.intersection(existingLinks)
            let sharedWeChatArticle = sharedLinks.contains { $0.hasPrefix("mp.weixin.qq.com/s") }
            let benefitSimilarity = jaccardBigrams(normalize(candidate.benefitSummary), normalize(existing.benefitSummary))
            if sharedWeChatArticle
                && (sameIssuer || candidateIssuer.isEmpty || existingIssuer.isEmpty)
                && (titleSimilarity >= 0.25 || benefitSimilarity >= 0.35)
                && closeExpiry && withinTimeWindow {
                return .similarDeal(existing)
            }
            if !sharedLinks.isEmpty && (sameIssuer || candidateIssuer.isEmpty) && titleSimilarity >= 0.45 && closeExpiry && withinTimeWindow {
                return .similarDeal(existing)
            }

            // Cross-source campaign structural equivalence (e.g., WeChat group poster/card vs Bank SMS vs Manual paste):
            // same canonical issuer + both campaigns + same numeric progress unit & target within 1% + overlapping benefit/title.
            if sameIssuer && closeExpiry && withinTimeWindow,
               candidate.offerKind == .campaign, existing.offerKind == .campaign,
               let candCamp = candidate.campaign, let existCamp = existing.campaign,
               candCamp.progressUnit != .checklist,
               candCamp.progressUnit == existCamp.progressUnit {
                let candTarget = candCamp.effectiveTarget
                let existTarget = existCamp.effectiveTarget
                if candTarget > 0 && existTarget > 0
                    && abs(candTarget - existTarget) / max(candTarget, existTarget) <= 0.01 {
                    let benefitSimilarity = jaccardBigrams(normalize(candidate.benefitSummary), normalize(existing.benefitSummary))
                    if titleSimilarity >= 0.25 || benefitSimilarity >= 0.35 {
                        return .similarDeal(existing)
                    }
                }
            }

            if sameIssuer && titleSimilarity >= 0.55 && closeExpiry && withinTimeWindow {
                return .similarDeal(existing)
            }
        }

        return .unique
    }

    /// Finds active same-issuer deals that fall into the semantic gray zone (too dissimilar for automatic
    /// Jaccard merge, yet plausibly the same offer described differently across SMS vs. WeChat poster).
    /// Distinct coupon codes and non-overlapping expiry periods are strictly excluded.
    public static func findGrayZoneCandidates(
        for candidate: DealItem,
        in existingDeals: [DealItem],
        limit: Int = 2,
        now: Date = Date()
    ) -> [GrayZoneCandidate] {
        guard !candidate.isEffectivelyExpired(now: now), limit > 0 else { return [] }
        let candidateIssuer = normalize(IssuerRegistry.canonicalName(for: candidate.issuerName))
        guard !candidateIssuer.isEmpty else { return [] }

        let candidateCodes = codeTokens(of: candidate)
        let candidateTitle = normalize(candidate.title)
        let candidateBenefit = normalize(candidate.benefitSummary)

        var matches: [GrayZoneCandidate] = []
        for existing in existingDeals where !existing.isEffectivelyExpired(now: now) && existing.id != candidate.id {
            let existingCodes = codeTokens(of: existing)
            if !candidateCodes.isEmpty && !existingCodes.isEmpty && candidateCodes.isDisjoint(with: existingCodes) {
                continue
            }
            if let candExp = candidate.expireTime, candExp < existing.discoveredAt {
                continue
            }
            if let existExp = existing.expireTime, existExp < candidate.discoveredAt {
                continue
            }

            let existingIssuer = normalize(IssuerRegistry.canonicalName(for: existing.issuerName))
            let sameIssuer = candidateIssuer == existingIssuer
                || candidateIssuer.contains(existingIssuer)
                || existingIssuer.contains(candidateIssuer)
            guard sameIssuer else { continue }

            let closeExpiry = areExpiryWindowsClose(candidate.expireTime, existing.expireTime)
            guard closeExpiry else { continue }

            let bothExplicitCloseExpiry: Bool = {
                guard let a = candidate.expireTime, let b = existing.expireTime else { return false }
                return abs(a.timeIntervalSince(b)) <= 3 * 24 * 3600
            }()
            let withinWindow = bothExplicitCloseExpiry
                || abs(candidate.discoveredAt.timeIntervalSince(existing.discoveredAt)) <= 21 * 24 * 3600
            guard withinWindow else { continue }

            let titleSim = jaccardBigrams(candidateTitle, normalize(existing.title))
            let benefitSim = jaccardBigrams(candidateBenefit, normalize(existing.benefitSummary))

            let sameCampaignTarget: Bool = {
                guard candidate.offerKind == .campaign, existing.offerKind == .campaign,
                      let c1 = candidate.campaign, let c2 = existing.campaign,
                      c1.progressUnit != .checklist, c1.progressUnit == c2.progressUnit else { return false }
                let t1 = c1.effectiveTarget, t2 = c2.effectiveTarget
                return t1 > 0 && t2 > 0 && abs(t1 - t2) / max(t1, t2) <= 0.01
            }()

            // Gray zone: below deterministic auto-merge yet sharing title/benefit overlap OR identical campaign target across sources.
            if (titleSim >= 0.18 && titleSim < 0.55)
                || (benefitSim >= 0.30 && titleSim < 0.55)
                || sameCampaignTarget {
                matches.append(GrayZoneCandidate(existing: existing, titleSimilarity: max(titleSim, sameCampaignTarget ? 0.35 : 0), benefitSimilarity: benefitSim))
            }
        }

        matches.sort { max($0.titleSimilarity, $0.benefitSimilarity) > max($1.titleSimilarity, $1.benefitSimilarity) }
        return Array(matches.prefix(limit))
    }

    /// Merges a newly detected duplicate into an existing deal without overwriting user edits.
    public static func merge(incoming: DealItem, into existing: DealItem) -> DealItem {
        var merged = existing
        let alreadyLinked = merged.associatedSources.contains {
            ($0.sourceMessageID != nil && $0.sourceMessageID == incoming.sourceMessageID)
            || ($0.rawText == incoming.rawText && !incoming.rawText.isEmpty)
        }
        if !alreadyLinked {
            merged.associatedSources.append(AssociatedSource(
                sourceKind: incoming.sourceKind,
                sender: incoming.sender,
                sourceMessageID: incoming.sourceMessageID,
                rawText: incoming.rawText,
                receivedAt: incoming.discoveredAt
            ))
        }

        if incoming.discoveredAt > merged.discoveredAt {
            merged.discoveredAt = incoming.discoveredAt
        }

        if !merged.userEdited {
            if merged.expireTime == nil,
               let incomingExpire = incoming.expireTime,
               incomingExpire >= merged.discoveredAt {
                merged.expireTime = incomingExpire
            }
            if merged.startTime == nil, let incomingStart = incoming.startTime {
                merged.startTime = incomingStart
            }
            if merged.benefitSummary.isEmpty && !incoming.benefitSummary.isEmpty {
                merged.benefitSummary = incoming.benefitSummary
            }
            let existingValues = Set(merged.actionEntries.map { normalize($0.value) })
            for entry in incoming.actionEntries where !existingValues.contains(normalize(entry.value)) {
                merged.actionEntries.append(entry)
            }
            var existingImages = Set(merged.imageFilePaths)
            for img in incoming.imageFilePaths where existingImages.insert(img).inserted {
                merged.imageFilePaths.append(img)
            }
        }
        return merged
    }

    /// Finds an active campaign from the same issuer that matches an incoming completion/reward message.
    public static func findMatchingActiveCampaign(
        issuerName: String,
        completionHint: String,
        incomingTitle: String,
        incomingRawText: String,
        in deals: [DealItem],
        now: Date = Date()
    ) -> DealItem? {
        let targetIssuer = normalize(IssuerRegistry.canonicalName(for: issuerName))
        guard !targetIssuer.isEmpty else { return nil }

        let probeText = normalize("\(completionHint) \(incomingTitle) \(incomingRawText)")
        guard !probeText.isEmpty else { return nil }

        var bestMatch: (deal: DealItem, score: Double)?
        for deal in deals where deal.isActiveCampaign(now: now) {
            let dealIssuer = normalize(IssuerRegistry.canonicalName(for: deal.issuerName))
            let issuerMatches = dealIssuer == targetIssuer
                || dealIssuer.contains(targetIssuer)
                || targetIssuer.contains(dealIssuer)
            guard issuerMatches else { continue }

            let campaignTitle = normalize(deal.title)
            let campaignReward = normalize(deal.campaign?.rewardDescription ?? deal.benefitSummary)

            // Direct substring match on campaign title or hint scores highest.
            var score = jaccardBigrams(normalize(completionHint), campaignTitle)
            score = max(score, jaccardBigrams(normalize(incomingTitle), campaignTitle))
            if !campaignTitle.isEmpty && campaignTitle.count >= 4 && probeText.contains(campaignTitle) {
                score = max(score, 0.85)
            }
            if !completionHint.isEmpty {
                let normHint = normalize(completionHint)
                if normHint.count >= 4 && (campaignTitle.contains(normHint) || normalize(deal.rawText).contains(normHint)) {
                    score = max(score, 0.85)
                }
            }
            if !campaignReward.isEmpty && campaignReward.count >= 4 && probeText.contains(campaignReward) {
                score = max(score, 0.55)
            }

            if score >= 0.35 {
                if bestMatch == nil || score > bestMatch!.score {
                    bestMatch = (deal, score)
                }
            }
        }
        return bestMatch?.deal
    }

    private static func codeTokens(of deal: DealItem) -> Set<String> {
        var tokens = Set<String>()
        for entry in deal.actionEntries where entry.kind == .couponCode || entry.kind == .passphrase {
            let cleaned = entry.value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if cleaned.count >= 3 {
                tokens.insert(cleaned)
            }
        }
        return tokens
    }

    /// Canonicalizes URLs for cross-source deduplication: strips per-forward WeChat tracking parameters
    /// (`chksm`, `scene`, `mpshare`, `srcid`, `from`, `poc_token`, etc.) from `mp.weixin.qq.com` links
    /// and standard UTM/share query params from promo URLs.
    public static func canonicalLinkToken(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let withScheme = trimmed.contains("://") ? trimmed : "https://\(trimmed)"
        if let comps = URLComponents(string: withScheme), let host = comps.host?.lowercased() {
            let path = comps.path.hasSuffix("/") && comps.path.count > 1 ? String(comps.path.dropLast()) : comps.path
            if host == "mp.weixin.qq.com" {
                let items = comps.queryItems ?? []
                let biz = items.first(where: { $0.name == "__biz" })?.value
                let mid = items.first(where: { $0.name == "mid" })?.value
                let idx = items.first(where: { $0.name == "idx" })?.value ?? "1"
                if let biz, let mid, !biz.isEmpty, !mid.isEmpty {
                    return "mp.weixin.qq.com/s?__biz=\(biz)&mid=\(mid)&idx=\(idx)".lowercased()
                }
                if path.lowercased().hasPrefix("/s/") && path.count > 4 {
                    return "mp.weixin.qq.com\(path)".lowercased()
                }
            }
            let ignoredParams: Set<String> = [
                "utm_source", "utm_medium", "utm_campaign", "utm_content", "utm_term",
                "from", "scene", "chksm", "mpshare", "srcid", "isappinstalled",
                "sharer_shareinfo", "sharer_shareinfo_first", "poc_token", "spm", "share_id"
            ]
            let kept = (comps.queryItems ?? [])
                .filter { !ignoredParams.contains($0.name.lowercased()) }
                .sorted { $0.name < $1.name }
                .map { "\($0.name)=\($0.value ?? "")" }
                .joined(separator: "&")
            let base = "\(host)\(path)".lowercased()
            return kept.isEmpty ? base : "\(base)?\(kept.lowercased())"
        }
        return trimmed
            .lowercased()
            .replacingOccurrences(of: "https://", with: "")
            .replacingOccurrences(of: "http://", with: "")
    }

    private static func linkTokens(of deal: DealItem) -> Set<String> {
        var tokens = Set<String>()
        for entry in deal.actionEntries where entry.kind == .link {
            let cleaned = canonicalLinkToken(entry.value)
            if cleaned.count >= 6 {
                tokens.insert(cleaned)
            }
        }
        return tokens
    }

    private static func normalize(_ s: String) -> String {
        s.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .joined()
    }

    private static func jaccardBigrams(_ a: String, _ b: String) -> Double {
        let setA = bigrams(a)
        let setB = bigrams(b)
        guard !setA.isEmpty, !setB.isEmpty else { return 0 }
        let intersection = setA.intersection(setB).count
        let union = setA.union(setB).count
        return union > 0 ? Double(intersection) / Double(union) : 0
    }

    private static func bigrams(_ s: String) -> Set<String> {
        let chars = Array(s)
        guard chars.count >= 2 else { return s.isEmpty ? [] : [s] }
        var result = Set<String>()
        for i in 0..<(chars.count - 1) {
            result.insert(String([chars[i], chars[i + 1]]))
        }
        return result
    }

    private static func areExpiryWindowsClose(_ a: Date?, _ b: Date?) -> Bool {
        switch (a, b) {
        case (nil, nil):
            return true
        case let (d1?, d2?):
            return abs(d1.timeIntervalSince(d2)) <= 3 * 24 * 3600
        default:
            return true
        }
    }
}
