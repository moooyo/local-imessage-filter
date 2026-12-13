import Foundation

/// A source-grounded URL, coupon code, or passphrase anchored to its local line/clause context
/// so multi-offer splitting and post-validation can preserve and verify verbatim action entries without cross-offer bleed.
public struct GroundedActionAnchor: Equatable, Sendable {
    public enum Kind: String, Sendable {
        case url
        case couponCode
        case passphrase
    }

    public let kind: Kind
    public let value: String
    public let lineContext: String
    public let lineIssuer: CanonicalIssuer?
    public let numericTokens: Set<String>

    public init(
        kind: Kind,
        value: String,
        lineContext: String,
        lineIssuer: CanonicalIssuer?,
        numericTokens: Set<String>
    ) {
        self.kind = kind
        self.value = value
        self.lineContext = lineContext
        self.lineIssuer = lineIssuer
        self.numericTokens = numericTokens
    }
}

/// Deterministic, pure-Swift pre-extraction layer computed ONCE per incoming message before any LLM inference.
///
/// Consolidates institution grounding, verbatim URL/code/passphrase anchoring, pure-transaction short-circuiting,
/// deadline/time cues, deterministic multi-tier/target extraction, and completion-notice cues into a single typed
/// snapshot shared across prompt construction, multi-offer splitting, and post-LLM invariant verification.
public struct GroundedMessageFacts: Sendable {
    public let sender: String
    public let rawText: String
    public let ocrText: String
    public let ocrWithQR: String
    public let combinedSource: String
    public let sourceWithSender: String
    public let sourceWithoutPublishTimestamps: String

    public let issuerHints: MessageGroundingHints
    public let isPureTransaction: Bool
    public let distinctPrimaryIssuerCount: Int

    public let hasExplicitTimeExpression: Bool
    public let hasExplicitDeadlineOrMonthCue: Bool
    public let explicitDeadlineDate: Date?
    public let hasExplicitCompletionNoticeCue: Bool

    public let deterministicTiers: [CampaignTier]
    public let deterministicTarget: (unit: ProgressUnit, targetValue: Double, isMultiTierMax: Bool)?

    public let urlAnchors: [GroundedActionAnchor]
    public let codeAnchors: [GroundedActionAnchor]

    public var extractedURLs: [String] {
        issuerHints.extractedURLs
    }

    public var explicitPassphrases: [String] {
        codeAnchors.filter { $0.kind == .passphrase }.map(\.value)
    }

    public var hasPromptHints: Bool {
        !issuerHints.isEmpty || !codeAnchors.isEmpty
    }

    private static let explicitPassphraseRegex = try! NSRegularExpression(
        pattern: #"(?:搜索|搜|复制|输入)?(?:口令|暗号)[：:\s]+([^\s，,。；;！!（）()》】「」""'']{3,36})"#
    )
    private static let explicitCouponCodeRegex = try! NSRegularExpression(
        pattern: #"(?:兑换码|券码|激活码|卡密|优惠码|promo\s+code|voucher\s+code|coupon\s+code)[：:\s为是]{1,4}([A-Za-z0-9][A-Za-z0-9\-]{3,28})"#,
        options: [.caseInsensitive]
    )
    private static let symbolPassphraseRegex = try! NSRegularExpression(
        pattern: #"([#￥¥][A-Za-z0-9\p{Han}\-_]{4,28}[#￥¥])"#
    )
    private static let numericTokenRegex = try! NSRegularExpression(
        pattern: #"\d+(?:\.\d+)?"#
    )

    /// Single canonical deterministic extractor for explicit passphrases (`口令：...`, `暗号：...`, `#CODE#`, `￥CODE￥`).
    public static func extractExplicitPassphrases(from text: String) -> [String] {
        guard !text.isEmpty else { return [] }
        var found: [String] = []
        var seen = Set<String>()
        let nsRange = NSRange(text.startIndex..<text.endIndex, in: text)

        for match in symbolPassphraseRegex.matches(in: text, range: nsRange) {
            if match.numberOfRanges > 1, let r = Range(match.range(at: 1), in: text) {
                let val = String(text[r]).trimmingCharacters(in: .whitespacesAndNewlines)
                if val.first == val.last, seen.insert(val.lowercased()).inserted {
                    found.append(val)
                }
            }
        }

        for match in explicitPassphraseRegex.matches(in: text, range: nsRange) {
            if match.numberOfRanges > 1, let r = Range(match.range(at: 1), in: text) {
                let val = String(text[r]).trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "。.,，；;！!）)")))
                if !val.isEmpty && !val.lowercased().hasPrefix("http") && seen.insert(val.lowercased()).inserted {
                    found.append(val)
                }
            }
        }

        return found
    }

    /// Extracts all deterministic facts from an incoming message once before LLM inference.
    public static func extract(
        input: DealAnalysisInput,
        ocrText: String,
        detectedQRCodes: [DetectedQRCode] = [],
        precomputedIsPureTransaction: Bool? = nil
    ) -> GroundedMessageFacts {
        let ocrWithQR = OfferIntelligenceEngine.combineOCRWithQRPayloads(
            ocrText: ocrText,
            detectedQRCodes: detectedQRCodes
        )
        let combinedSource = "\(input.text)\n\(ocrText)"
        let sourceWithSender = "\(input.sender)\n\(input.text)\n\(ocrWithQR)"
        let issuerHints = IssuerRegistry.extractGroundingHints(
            sender: input.sender,
            text: input.text,
            ocrText: ocrWithQR,
            trustSenderAsOfficialAccount: input.channelProfile.senderTrust == .officialAccountName
        )
        let isPureTx = precomputedIsPureTransaction ?? (
            input.channelProfile.enablesPureTransactionShortCircuit
                && input.imageURLs.isEmpty
                && OfferGuardPredicates.isPureTransactionNotification(sender: input.sender, text: input.text)
        )

        let sourceWithoutPublish = OfferTemporalParser.strippingPublishTimestamps(from: combinedSource)
        let hasExplicitTime = OfferTemporalParser.containsExplicitTimeExpression(in: sourceWithoutPublish)
        let hasDeadlineCue = OfferTemporalParser.containsExplicitDeadlineOrMonthCue(in: sourceWithoutPublish)
        let explicitDeadline = OfferTemporalParser.extractExplicitDeadlineDate(
            from: sourceWithoutPublish,
            anchorDate: input.receivedAt
        )
        let hasCompletionCue = OfferGuardPredicates.hasExplicitCompletionNoticeCue(in: combinedSource)
        let deterministicTiers = OfferCampaignParser.extractDeterministicCampaignTiers(from: combinedSource)
        let deterministicTarget = OfferCampaignParser.extractDeterministicCampaignTarget(from: combinedSource)

        let combinedWithQR = "\(input.text)\n\(ocrWithQR)"
        let urlAnchors = extractURLAnchors(urls: issuerHints.extractedURLs, from: combinedWithQR)
        let codeAnchors = extractCodeAnchors(from: combinedWithQR)
        let primaryIssuerCount = countDistinctPrimaryIssuers(in: [input.text, ocrText])

        return GroundedMessageFacts(
            sender: input.sender,
            rawText: input.text,
            ocrText: ocrText,
            ocrWithQR: ocrWithQR,
            combinedSource: combinedSource,
            sourceWithSender: sourceWithSender,
            sourceWithoutPublishTimestamps: sourceWithoutPublish,
            issuerHints: issuerHints,
            isPureTransaction: isPureTx,
            distinctPrimaryIssuerCount: primaryIssuerCount,
            hasExplicitTimeExpression: hasExplicitTime,
            hasExplicitDeadlineOrMonthCue: hasDeadlineCue,
            explicitDeadlineDate: explicitDeadline,
            hasExplicitCompletionNoticeCue: hasCompletionCue,
            deterministicTiers: deterministicTiers,
            deterministicTarget: deterministicTarget,
            urlAnchors: urlAnchors,
            codeAnchors: codeAnchors
        )
    }

    /// Formats concise deterministic grounding hints for injection into the LLM prompt body.
    public func formattedForPrompt() -> String {
        var lines: [String] = []
        let issuerBlock = issuerHints.formattedForPrompt()
        if !issuerBlock.isEmpty {
            lines.append(issuerBlock)
        }
        if !codeAnchors.isEmpty {
            let preview = codeAnchors.prefix(4).map(\.value).joined(separator: " | ")
            lines.append("- 原文显式券码/口令（如属该优惠请逐字保留）：\(preview)")
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - Deterministic Multi-Offer Action Preservation

    /// Re-attaches verbatim parent URLs and coupon codes/passphrases dropped by `offer_split`
    /// onto their best-matching split segments using 1-to-1 issuer + numeric + bigram clause affinity.
    ///
    /// Guarantees:
    /// - Never duplicates an action already present verbatim in a segment.
    /// - Never attaches an action from Primary Issuer A onto a segment belonging to Primary Issuer B.
    /// - Preserves every distinct URL / code / passphrase in multi-offer digests and WeChat card roundups.
    public func reattachDroppedActions(to segments: [String]) -> [String] {
        guard !segments.isEmpty else { return segments }
        var updated = segments

        // 1. Re-attach dropped URLs
        let validParentURLSet = Set(urlAnchors.map { Self.normalizeURL($0.value) })
        func segmentHasValidParentURL(_ seg: String) -> Bool {
            let segURLs = IssuerRegistry.extractOrderedURLs(from: seg)
            return segURLs.contains { validParentURLSet.contains(Self.normalizeURL($0)) }
        }
        let droppedURLAnchors = urlAnchors.filter { anchor in
            let norm = Self.normalizeURL(anchor.value)
            return !updated.contains { seg in
                let segURLs = IssuerRegistry.extractOrderedURLs(from: seg)
                return segURLs.contains { Self.normalizeURL($0) == norm }
            }
        }
        if !droppedURLAnchors.isEmpty {
            if urlAnchors.count == 1, distinctPrimaryIssuerCount <= 1, let single = droppedURLAnchors.first {
                for idx in updated.indices {
                    if !segmentHasValidParentURL(updated[idx]) {
                        updated[idx] += "\n活动链接：\(single.value)"
                    }
                }
            } else {
                let candidateSegmentIndices = updated.indices.filter { idx in
                    !segmentHasValidParentURL(updated[idx])
                }
                let matches = assignAnchorsToSegments(
                    anchors: droppedURLAnchors,
                    segments: updated,
                    candidateSegmentIndices: candidateSegmentIndices,
                    totalOriginalAnchors: urlAnchors.count
                )
                for (anchorIdx, segIdx) in matches {
                    updated[segIdx] += "\n活动链接：\(droppedURLAnchors[anchorIdx].value)"
                }
            }
        }

        // 2. Re-attach dropped explicit coupon codes / passphrases
        let droppedCodeAnchors = codeAnchors.filter { anchor in
            let needle = anchor.value.lowercased().replacingOccurrences(of: " ", with: "")
            return !updated.contains { seg in
                seg.lowercased().replacingOccurrences(of: " ", with: "").contains(needle)
            }
        }
        if !droppedCodeAnchors.isEmpty {
            let matches = assignAnchorsToSegments(
                anchors: droppedCodeAnchors,
                segments: updated,
                candidateSegmentIndices: Array(updated.indices),
                totalOriginalAnchors: codeAnchors.count
            )
            for (anchorIdx, segIdx) in matches {
                let anchor = droppedCodeAnchors[anchorIdx]
                let label = anchor.kind == .passphrase ? "口令" : "兑换码"
                updated[segIdx] += "\n\(label)：\(anchor.value)"
            }
        }

        return updated
    }

    // MARK: - Private Anchor Extraction & Bipartite Matching Helpers

    private static func extractURLAnchors(urls: [String], from text: String) -> [GroundedActionAnchor] {
        guard !urls.isEmpty else { return [] }
        let lines = text
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        var anchors: [GroundedActionAnchor] = []
        var seenNorm = Set<String>()

        for url in urls {
            let norm = normalizeURL(url)
            guard !norm.isEmpty, seenNorm.insert(norm).inserted else { continue }

            // Find the line containing this URL; if the line is URL-only ("链接：https://..."), include its preceding line too.
            let lineContext: String
            if let lineIdx = lines.firstIndex(where: { $0.localizedCaseInsensitiveContains(url) }) {
                let current = lines[lineIdx]
                let withoutURL = current.replacingOccurrences(of: url, with: "", options: .caseInsensitive)
                    .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "：:链接入口网址")))
                if withoutURL.count < 8 && lineIdx > 0 {
                    lineContext = "\(lines[lineIdx - 1]) \(current)"
                } else {
                    lineContext = current
                }
            } else {
                lineContext = url
            }

            let issuer = IssuerRegistry.findFirstKnownIssuer(in: lineContext)
                ?? IssuerRegistry.matchOfficialURLHost(in: url)
            anchors.append(GroundedActionAnchor(
                kind: .url,
                value: url,
                lineContext: lineContext,
                lineIssuer: issuer,
                numericTokens: extractNumericTokens(from: lineContext.replacingOccurrences(of: url, with: ""))
            ))
        }
        return anchors
    }

    private static func extractCodeAnchors(from text: String) -> [GroundedActionAnchor] {
        let lines = text
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        var anchors: [GroundedActionAnchor] = []
        var seenValues = Set<String>()

        func addAnchor(kind: GroundedActionAnchor.Kind, rawValue: String, line: String) {
            let value = rawValue.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "。.,，；;！!）)")))
            let minLen = kind == .passphrase ? 3 : 4
            guard value.count >= minLen,
                  !value.lowercased().hasPrefix("http"),
                  seenValues.insert(value.lowercased()).inserted else {
                return
            }
            let issuer = IssuerRegistry.findFirstKnownIssuer(in: line)
            anchors.append(GroundedActionAnchor(
                kind: kind,
                value: value,
                lineContext: line,
                lineIssuer: issuer,
                numericTokens: extractNumericTokens(from: line)
            ))
        }

        for line in lines {
            let fullRange = NSRange(line.startIndex..<line.endIndex, in: line)
            for match in explicitCouponCodeRegex.matches(in: line, range: fullRange) {
                if match.numberOfRanges > 1, let r = Range(match.range(at: 1), in: line) {
                    addAnchor(kind: .couponCode, rawValue: String(line[r]), line: line)
                }
            }
            for passphrase in extractExplicitPassphrases(from: line) {
                addAnchor(kind: .passphrase, rawValue: passphrase, line: line)
            }
        }
        return anchors
    }

    private func assignAnchorsToSegments(
        anchors: [GroundedActionAnchor],
        segments: [String],
        candidateSegmentIndices: [Int],
        totalOriginalAnchors: Int
    ) -> [(Int, Int)] {
        guard !anchors.isEmpty, !candidateSegmentIndices.isEmpty else { return [] }

        let segIssuers: [Int: CanonicalIssuer?] = Dictionary(
            uniqueKeysWithValues: candidateSegmentIndices.map { idx in
                (idx, IssuerRegistry.findFirstKnownIssuer(in: segments[idx]))
            }
        )
        let segNums: [Int: Set<String>] = Dictionary(
            uniqueKeysWithValues: candidateSegmentIndices.map { idx in
                (idx, Self.extractNumericTokens(from: segments[idx]))
            }
        )
        let segBigrams: [Int: Set<String>] = Dictionary(
            uniqueKeysWithValues: candidateSegmentIndices.map { idx in
                (idx, Self.charBigrams(of: segments[idx]))
            }
        )

        var weights = Array(repeating: Array(repeating: -100.0, count: candidateSegmentIndices.count), count: anchors.count)
        for (aIdx, anchor) in anchors.enumerated() {
            let anchorBigrams = Self.charBigrams(of: anchor.lineContext)
            for (cPos, segIdx) in candidateSegmentIndices.enumerated() {
                let segIssuer = segIssuers[segIdx] ?? nil
                var score = 0.0

                if let aIssuer = anchor.lineIssuer, let sIssuer = segIssuer {
                    if aIssuer.canonicalName == sIssuer.canonicalName {
                        score += 6.0
                    } else {
                        // Hard anti-pollution guard: never assign Issuer A's URL/code to Issuer B's segment.
                        score -= 12.0
                    }
                }

                let sharedNums = anchor.numericTokens.intersection(segNums[segIdx] ?? [])
                score += min(6.0, Double(sharedNums.count) * 2.0)

                let sBigrams = segBigrams[segIdx] ?? []
                let denom = max(1, min(anchorBigrams.count, sBigrams.count))
                let overlap = Double(anchorBigrams.intersection(sBigrams).count) / Double(denom)
                score += overlap * 5.0

                if totalOriginalAnchors == segments.count && aIdx == segIdx {
                    score += 0.5
                }

                weights[aIdx][cPos] = score
            }
        }

        let minThreshold = 2.0
        let n = anchors.count
        let m = candidateSegmentIndices.count

        if n <= 8 && m <= 8 {
            var bestScore = 0.0
            var bestPairs: [(Int, Int)] = []
            var current: [(Int, Int)] = []
            var used = 0

            func dfs(_ aIdx: Int, _ total: Double) {
                if aIdx == n {
                    if total > bestScore {
                        bestScore = total
                        bestPairs = current
                    }
                    return
                }
                dfs(aIdx + 1, total)
                for cPos in 0..<m where (used & (1 << cPos)) == 0 && weights[aIdx][cPos] >= minThreshold {
                    used |= (1 << cPos)
                    current.append((aIdx, candidateSegmentIndices[cPos]))
                    dfs(aIdx + 1, total + weights[aIdx][cPos])
                    current.removeLast()
                    used &= ~(1 << cPos)
                }
            }
            dfs(0, 0.0)
            return bestPairs
        }

        var edges: [(Int, Int, Double)] = []
        for aIdx in 0..<n {
            for cPos in 0..<m where weights[aIdx][cPos] >= minThreshold {
                edges.append((aIdx, candidateSegmentIndices[cPos], weights[aIdx][cPos]))
            }
        }
        edges.sort { $0.2 > $1.2 }
        var usedA = Set<Int>()
        var usedS = Set<Int>()
        var result: [(Int, Int)] = []
        for (aIdx, segIdx, _) in edges where !usedA.contains(aIdx) && !usedS.contains(segIdx) {
            usedA.insert(aIdx)
            usedS.insert(segIdx)
            result.append((aIdx, segIdx))
        }
        return result
    }

    private static func countDistinctPrimaryIssuers(in blocks: [String]) -> Int {
        var names = Set<String>()
        for block in blocks {
            for line in block.components(separatedBy: .newlines) {
                let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty,
                      !trimmed.hasPrefix("【微信群："),
                      !trimmed.hasPrefix("【微信订阅号：") else {
                    continue
                }
                if let issuer = IssuerRegistry.findFirstKnownIssuer(in: trimmed),
                   issuer.domain == .bank || issuer.domain == .airline || issuer.domain == .cardNetwork {
                    names.insert(issuer.canonicalName)
                }
            }
        }
        return names.count
    }

    private static func extractNumericTokens(from text: String) -> Set<String> {
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        var tokens = Set<String>()
        for match in numericTokenRegex.matches(in: text, range: range) {
            guard let r = Range(match.range, in: text) else { continue }
            let token = String(text[r])
            // Skip trivial list bullets ("1", "2", "3") and years ("2026")
            if token.count == 1 && ["1", "2", "3", "4", "5"].contains(token) { continue }
            if token == "2025" || token == "2026" || token == "2027" { continue }
            tokens.insert(token)
        }
        return tokens
    }

    private static func charBigrams(of text: String) -> Set<String> {
        let cleaned = Array(text.lowercased().filter { $0.isLetter || $0.isNumber })
        guard cleaned.count >= 2 else { return [] }
        var out = Set<String>()
        for i in 0..<(cleaned.count - 1) {
            out.insert(String([cleaned[i], cleaned[i + 1]]))
        }
        return out
    }

    static func normalizeURL(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: ".,;:!?，。；：！？"))
            .lowercased()
        if s.hasPrefix("https://") { s = String(s.dropFirst("https://".count)) }
        else if s.hasPrefix("http://") { s = String(s.dropFirst("http://".count)) }
        while s.hasSuffix("/") { s.removeLast() }
        return s
    }
}
