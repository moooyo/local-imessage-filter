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

    private static let maxImageHashBytes: Int64 = 16 * 1024 * 1024

    public static func contentHash(
        text: String,
        imagePaths: [String] = [],
        attachmentSHAs: [String] = []
    ) -> String {
        let normalized = text
            .lowercased()
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")

        var tokens: [String] = []
        var seenSHAs = Set<String>()
        for rawSHA in attachmentSHAs {
            let clean = rawSHA.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !clean.isEmpty else { continue }
            if seenSHAs.insert(clean).inserted {
                tokens.append(clean)
            }
        }
        for path in imagePaths {
            let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let token = canonicalImageToken(for: trimmed)
            if isSHA256Hex(token) {
                if seenSHAs.insert(token).inserted {
                    tokens.append(token)
                }
            } else {
                tokens.append(token)
            }
        }
        let imageSignature = tokens.sorted().joined(separator: "|")
        let combined = "\(normalized)#\(imageSignature)"
        let digest = SHA256.hash(data: Data(combined.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private static func isSHA256Hex(_ s: String) -> Bool {
        s.count == 64 && s.unicodeScalars.allSatisfy {
            ($0 >= "0" && $0 <= "9") || ($0 >= "a" && $0 <= "f")
        }
    }

    /// Resolves a portable attachment digest for `contentHash`:
    /// 1) Reuses an existing 64-char hex SHA-256 stem (from `AttachmentStore`) with zero disk I/O.
    /// 2) Hashes raw file bytes on disk when the file exists and is <= 16 MB so identical posters from
    ///    iMessage, WeChat, and Share Extension produce the exact same `contentHash` regardless of filename.
    /// 3) Falls back to `lastPathComponent` for non-existent synthetic paths (e.g. unit tests).
    private static func canonicalImageToken(for path: String) -> String {
        let lower = path.lowercased()
        if isSHA256Hex(lower) {
            return lower
        }
        let url = URL(fileURLWithPath: path)
        let stem = url.deletingPathExtension().lastPathComponent.lowercased()
        if isSHA256Hex(stem) {
            return stem
        }
        let fm = FileManager.default
        if fm.fileExists(atPath: url.path),
           let attrs = try? fm.attributesOfItem(atPath: url.path),
           let fileSize = (attrs[.size] as? NSNumber)?.int64Value,
           fileSize >= 0,
           fileSize <= maxImageHashBytes,
           let data = try? Data(contentsOf: url, options: .mappedIfSafe) {
            let digest = SHA256.hash(data: data)
            return digest.map { String(format: "%02x", $0) }.joined()
        }
        return url.lastPathComponent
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
                func hasExactURLBoundary(_ candidate: String, in target: String) -> Bool {
                    guard !candidate.isEmpty else { return false }
                    let escaped = NSRegularExpression.escapedPattern(for: candidate)
                    // Reject truncated URL prefixes (e.g. `.../e/cc` matching inside `.../e/ccb_gjb/...` or
                    // query-stripped prefixes matching inside `...?inviteUserId=...`), while still allowing
                    // trailing sentence punctuation such as `https://ccb.com/promo.` followed by whitespace/EOF.
                    let pattern = "\(escaped)(?![A-Za-z0-9_\\-/%?&=#+~:@])(?!(?:\\.[A-Za-z0-9_\\-/]))"
                    guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
                        return target.contains(candidate)
                    }
                    let range = NSRange(target.startIndex..<target.endIndex, in: target)
                    return regex.firstMatch(in: target, range: range) != nil
                }
                matched = hasExactURLBoundary(needle, in: haystack)
                    || hasExactURLBoundary(needle.replacingOccurrences(of: " ", with: ""), in: compactHaystack)
                    || hasExactURLBoundary(strippedScheme, in: haystack)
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
            // Same-month reposts in WeChat groups are common across 2-4 weeks, so use a 30-day window.
            let withinTimeWindow = bothExplicitCloseExpiry
                || abs(candidate.discoveredAt.timeIntervalSince(existing.discoveredAt)) <= 30 * 24 * 3600

            // Shared canonical link check (including canonicalized WeChat `mp.weixin.qq.com` article URLs!).
            // Require issuer agreement AND meaningful title/benefit overlap so multi-offer roundup articles
            // from the same bank never falsely merge unrelated offers.
            let existingLinks = linkTokens(of: existing)
            let sharedLinks = candidateLinks.intersection(existingLinks)
            let sharedWeChatArticle = sharedLinks.contains { $0.hasPrefix("mp.weixin.qq.com/s") }
            let benefitSimilarity = jaccardBigrams(normalize(candidate.benefitSummary), normalize(existing.benefitSummary))
            let conflictingAmounts = hasConflictingKeyNumbers(candidate, existing)
            let conflictingMonth = hasConflictingPeriodMonth(candidate, existing)

            if sharedWeChatArticle
                && (sameIssuer || candidateIssuer.isEmpty || existingIssuer.isEmpty)
                && !conflictingAmounts && !conflictingMonth
                && (titleSimilarity >= 0.25 || benefitSimilarity >= 0.35)
                && closeExpiry && withinTimeWindow {
                return .similarDeal(existing)
            }
            let sharedSpecificActivityLink = sharedLinks.contains { !Self.isGenericPortalLink($0) }
            if sharedSpecificActivityLink
                && (sameIssuer || candidateIssuer.isEmpty)
                && !conflictingAmounts && !conflictingMonth
                && (titleSimilarity >= 0.25 || benefitSimilarity >= 0.30)
                && closeExpiry && withinTimeWindow {
                return .similarDeal(existing)
            }
            if !sharedLinks.isEmpty
                && (sameIssuer || candidateIssuer.isEmpty)
                && !conflictingAmounts && !conflictingMonth
                && titleSimilarity >= 0.45 && closeExpiry && withinTimeWindow {
                return .similarDeal(existing)
            }

            // Cross-source campaign structural equivalence (e.g., WeChat group poster/card vs Bank SMS vs Manual paste):
            // same canonical issuer + both campaigns + same numeric progress unit & target within 1% + overlapping benefit/title.
            if sameIssuer && closeExpiry && withinTimeWindow && !conflictingAmounts && !conflictingMonth,
               candidate.offerKind == .campaign, existing.offerKind == .campaign,
               let candCamp = candidate.campaign, let existCamp = existing.campaign,
               candCamp.progressUnit != .checklist,
               candCamp.progressUnit == existCamp.progressUnit {
                let candTarget = candCamp.effectiveTarget
                let existTarget = existCamp.effectiveTarget
                if candTarget > 0 && existTarget > 0
                    && abs(candTarget - existTarget) / max(candTarget, existTarget) <= 0.01 {
                    if titleSimilarity >= 0.25 || benefitSimilarity >= 0.35 {
                        return .similarDeal(existing)
                    }
                }
            }

            // Same-issuer semantic match via title OR title+high-benefit overlap, strictly guarded against merging
            // different spend/reward tiers (e.g. 满2万返30 vs 满5万返100) or different monthly periods (11月 vs 12月).
            if sameIssuer && closeExpiry && withinTimeWindow && !conflictingAmounts && !conflictingMonth {
                if titleSimilarity >= 0.55
                    || (titleSimilarity >= 0.28 && benefitSimilarity >= 0.62)
                    || (titleSimilarity >= 0.35 && benefitSimilarity >= 0.45) {
                    return .similarDeal(existing)
                }
            }

            // Near-identical same-issuer title tolerance for enrollment-deadline vs. coupon-validity gap
            // (e.g., 12/31 spend deadline vs. 01/31 voucher expiry on the exact same 12月满2万返30 campaign).
            if sameIssuer && withinTimeWindow && !conflictingAmounts && !conflictingMonth
                && titleSimilarity >= 0.85
                && areExpiryWindowsClose(candidate.expireTime, existing.expireTime, maxGapDays: 45) {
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

            // Apply the exact same hard exclusions used in Level-2 dedup so gray-zone LLM calls
            // are never wasted on distinct spend/reward tiers or different calendar months.
            if hasConflictingKeyNumbers(candidate, existing) || hasConflictingPeriodMonth(candidate, existing) {
                continue
            }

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
        for companion in incoming.associatedSources {
            let companionLinked = merged.associatedSources.contains {
                ($0.sourceMessageID != nil && $0.sourceMessageID == companion.sourceMessageID)
                || ($0.rawText == companion.rawText && !companion.rawText.isEmpty)
            }
            if !companionLinked {
                merged.associatedSources.append(companion)
            }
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
            let existingBenefitIsWeak = merged.benefitSummary.isEmpty
                || merged.benefitSummary.contains("需点击链接查看")
                || merged.benefitSummary.contains("未在消息中说明")
                || merged.benefitSummary.contains("未详细说明")
            if !incoming.benefitSummary.isEmpty
                && (existingBenefitIsWeak || incoming.benefitSummary.count > merged.benefitSummary.count + 16) {
                merged.benefitSummary = incoming.benefitSummary
            }
            if merged.regionScope == RegionExtractor.nationalScope && incoming.regionScope != RegionExtractor.nationalScope {
                merged.regionScope = incoming.regionScope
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

    private static func areExpiryWindowsClose(_ a: Date?, _ b: Date?, maxGapDays: Double = 3) -> Bool {
        switch (a, b) {
        case (nil, nil):
            return true
        case let (d1?, d2?):
            return abs(d1.timeIntervalSince(d2)) <= maxGapDays * 24 * 3600
        default:
            return true
        }
    }

    private static func isGenericPortalLink(_ token: String) -> Bool {
        let genericPrefixes = [
            "wx.abchina.com/webank/main-view",
            "content.cup.com.cn/uciweb/outputweb/coupon",
            "z.cib.com.cn/single-card/dhome",
            "wap.cgbchina.com.cn/mdpapi"
        ]
        return genericPrefixes.contains { token.hasPrefix($0) }
    }

    /// Detects conflicting explicit spend/reward numeric tiers (e.g. `满2万返30` vs `满5万返100`, `满20返10` vs `满5000返20`)
    /// so distinct offers from the same bank with similar wording never falsely collapse into one.
    private static func hasConflictingKeyNumbers(_ a: DealItem, _ b: DealItem) -> Bool {
        if a.offerKind == .campaign, b.offerKind == .campaign,
           let cA = a.campaign, let cB = b.campaign,
           cA.progressUnit != .checklist,
           cA.progressUnit == cB.progressUnit {
            let tA = cA.effectiveTarget
            let tB = cB.effectiveTarget
            if tA > 0 && tB > 0 && abs(tA - tB) / max(tA, tB) > 0.05 {
                return true
            }
        }
        let numsA = extractDealKeyAmounts(from: "\(a.title) \(a.benefitSummary)")
        let numsB = extractDealKeyAmounts(from: "\(b.title) \(b.benefitSummary)")
        guard !numsA.isEmpty, !numsB.isEmpty else { return false }
        // If both specify explicit monetary/reward amounts and share ZERO overlapping amounts, treat as distinct tiers!
        return numsA.isDisjoint(with: numsB)
    }

    private static func extractDealKeyAmounts(from text: String) -> Set<Int> {
        guard let regex = try? NSRegularExpression(
            pattern: #"(\d+(?:\.\d+)?)\s*(万)?\s*(?:元|块|港币|港元|hkd|美元|usd|积分|豆|里程|分钱|折)"#,
            options: [.caseInsensitive]
        ) else {
            return []
        }
        let nsRange = NSRange(text.startIndex..<text.endIndex, in: text)
        var out = Set<Int>()
        for match in regex.matches(in: text, range: nsRange) {
            guard let numR = Range(match.range(at: 1), in: text),
                  var val = Double(text[numR]), val > 0 else { continue }
            if match.range(at: 2).location != NSNotFound {
                val *= 10_000
            }
            // Scale by 100 so `8.8元` -> 880, `0.62元` -> 62, `2万` -> 2000000
            out.insert(Int((val * 100).rounded()))
        }
        return out
    }

    /// Prevents merging two explicitly distinct monthly periods (e.g. `11月活动` vs `12月活动`).
    private static func hasConflictingPeriodMonth(_ a: DealItem, _ b: DealItem) -> Bool {
        func extractMonths(_ title: String) -> Set<Int> {
            guard let regex = try? NSRegularExpression(pattern: #"(?<!\d)(1[0-2]|[1-9])月"#) else { return [] }
            let range = NSRange(title.startIndex..<title.endIndex, in: title)
            var out = Set<Int>()
            for m in regex.matches(in: title, range: range) {
                if let r = Range(m.range(at: 1), in: title), let v = Int(title[r]) {
                    out.insert(v)
                }
            }
            return out
        }
        let mA = extractMonths(a.title)
        let mB = extractMonths(b.title)
        guard mA.count == 1, mB.count == 1 else { return false }
        return mA != mB
    }
}
