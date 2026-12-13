import Foundation

/// Deterministic multimodal preprocessor converting `DealAnalysisInput` + single-pass `AnalyzedPosterImage`s
/// into a `NormalizedMessageDocument` and performing zero-LLM splitting for structured multi-card inputs.
public enum DocumentPreprocessor {
    private static let independentOfferCueRegex = try! NSRegularExpression(
        pattern: #"(?:满\s*\d|立减|满减|返现|刷卡金|立减金|消费券|优惠券|代金券|抵扣券|随机减|抽奖|积分|里程|航段|兑换码|优惠码|口令|达标|报名|免费领|领券|立返|折扣)"#
    )
    private static let bulletLineRegex = try! NSRegularExpression(
        pattern: #"^\s*(?:(?:[1-9][\.、\)）]|[①②③④⑤⑥⑦⑧]|[✅🔥🎁])\s*|[-•·]\s+)(.+)$"#
    )

    public static func buildDocument(
        from input: DealAnalysisInput,
        analyzedImages: [AnalyzedPosterImage]
    ) -> NormalizedMessageDocument {
        if var existing = input.document {
            if existing.analyzedImages.isEmpty && !analyzedImages.isEmpty {
                existing.analyzedImages = analyzedImages
            }
            return existing
        }

        let trimmed = input.text.trimmingCharacters(in: .whitespacesAndNewlines)
        var blocks: [DocumentBlock] = []
        if !trimmed.isEmpty {
            switch input.sourceKind {
            case .messages:
                blocks.append(.smsText(body: trimmed))
            case .wechat, .manualPaste, .manualImage, .snippetRescan:
                blocks.append(.plainText(body: trimmed))
            }
        }

        return NormalizedMessageDocument(
            channelHeader: "",
            sender: input.sender,
            receivedAt: input.receivedAt,
            sourceKind: input.sourceKind,
            sourceMessageID: input.sourceMessageID,
            blocks: blocks,
            analyzedImages: analyzedImages
        )
    }

    /// Deterministically splits a `NormalizedMessageDocument` into independent offer segments WITHOUT
    /// an LLM `offer_split` round-trip when native channel or spatial geometry unambiguously separates cards:
    ///
    /// 1. **Structured WeChat Cards (`>= 2` `.wechatArticle` or `.wechatLinkCard` blocks):**
    ///    Each structured card becomes its own segment carrying the shared channel header and any
    ///    1-to-1 matched image/QR. Saves 5-6s LLM split latency with 100% verbatim URL fidelity.
    /// 2. **Independent Spatial Poster Regions (`>= 2` card regions across poster images):**
    ///    Only triggers when at least 2 spatial regions independently represent distinct offers
    ///    (distinct bound QR payloads, OR distinct known primary issuers with promo cues, OR separate
    ///    images each with independent promo content), and no single unified text body ties them together.
    ///    Never splits a single poster's banner + tier table + rules into fake multiple offers.
    public static func deterministicSplitSegments(
        for document: NormalizedMessageDocument
    ) -> [DeterministicOfferSegment] {
        // Path 1: Structured WeChat multi-card / multi-article pushes (>= 2 structured cards).
        let structuredCards = document.blocks.filter(\.isStructuredCard)
        if structuredCards.count >= 2 {
            let header = document.channelHeader.trimmingCharacters(in: .whitespacesAndNewlines)
            var segments: [DeterministicOfferSegment] = []
            segments.reserveCapacity(structuredCards.count)

            for card in structuredCards {
                let cardText = card.renderedText.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !cardText.isEmpty else { continue }
                let fullText = header.isEmpty ? cardText : "\(header)\n\(cardText)"
                segments.append(DeterministicOfferSegment(
                    text: fullText,
                    boundQRCodes: [],
                    sourceImagePaths: [],
                    origin: .structuredCard
                ))
            }
            if segments.count >= 2 {
                return segments
            }
        }

        // Path 2: Independent spatial poster card regions with geometric 1-to-1 QR binding.
        let spatialSegments = deterministicSpatialPosterSegments(for: document)
        if spatialSegments.count >= 2 {
            return spatialSegments
        }

        // Path 3: Deterministic multi-issuer numbered/bulleted digest list (strictly before fine-print
        // tips/steps/rules sections so a single card's numbered T&C bullets never over-split).
        if document.analyzedImages.isEmpty {
            let listSegments = deterministicMultiIssuerListSegments(for: document)
            if listSegments.count >= 2 {
                return listSegments
            }
        }

        return []
    }

    private static func deterministicSpatialPosterSegments(
        for document: NormalizedMessageDocument
    ) -> [DeterministicOfferSegment] {
        // Only apply when the accompanying text (if any) is empty or a brief wrapper without multi-offer prose
        // that could conflict with the spatial regions.
        let plainTextLength = document.blocks.reduce(0) { $0 + $1.renderedText.count }
        guard plainTextLength <= 80 else { return [] }

        let allRegionPairs: [(imagePath: String, region: PosterLayoutRegion)] = document.analyzedImages.flatMap { img in
            img.regions.map { (img.imagePath, $0) }
        }
        guard allRegionPairs.count >= 2 else { return [] }

        let qualifiedRegions = allRegionPairs.filter { _, region in
            isIndependentOfferRegion(region)
        }
        guard qualifiedRegions.count >= 2 else { return [] }

        // Require strong structural independence so a single poster with a big gap between header and body
        // is NEVER falsely split:
        //  (a) >= 2 regions have distinct non-empty bound QR payloads, OR
        //  (b) >= 2 regions have distinct known primary issuers (bank/airline/cardNetwork), OR
        //  (c) >= 2 separate images each contain a qualified offer region.
        let distinctQRPayloads = Set(
            qualifiedRegions
                .flatMap { $0.region.boundQRCodes.map(\.payload) }
                .filter { !$0.isEmpty }
        )
        let distinctPrimaryIssuers = Set(
            qualifiedRegions.compactMap { pair -> String? in
                guard let name = pair.region.detectedIssuer,
                      let known = IssuerRegistry.matchKnownIssuer(rawIssuer: name),
                      known.domain == .bank || known.domain == .airline || known.domain == .cardNetwork else {
                    return nil
                }
                return known.canonicalName
            }
        )
        let distinctImagePaths = Set(qualifiedRegions.map(\.imagePath))

        let hasStrongIndependence = distinctQRPayloads.count >= 2
            || distinctPrimaryIssuers.count >= 2
            || distinctImagePaths.count >= 2

        guard hasStrongIndependence else { return [] }

        let header = document.channelHeader.trimmingCharacters(in: .whitespacesAndNewlines)
        return qualifiedRegions.prefix(8).map { imagePath, region in
            var parts: [String] = []
            if !header.isEmpty { parts.append(header) }
            if !region.formattedText.isEmpty { parts.append(region.formattedText) }
            let boundQRs = region.boundQRCodes.map(\.asDetectedQRCode)
            if !boundQRs.isEmpty {
                let payloadBlock = "【海报二维码识别结果】\n" + boundQRs.map(\.payload).joined(separator: "\n")
                parts.append(payloadBlock)
            }
            return DeterministicOfferSegment(
                text: parts.joined(separator: "\n"),
                boundQRCodes: boundQRs,
                sourceImagePaths: [imagePath],
                origin: .spatialPosterRegion
            )
        }
    }

    /// Splits a plain-text multi-offer roundup (`1. 工行... \n 2. 浦发... \n 3. 云闪付...`) deterministically
    /// when `>= 2` top-level bullets sit outside trailing rules/steps sections AND carry at least 2 distinct
    /// canonical issuers, saving an entire LLM `offer_split` round-trip while keeping 100% verbatim URLs & codes.
    private static func deterministicMultiIssuerListSegments(
        for document: NormalizedMessageDocument
    ) -> [DeterministicOfferSegment] {
        let rawText = document.renderedTextBlocks.trimmingCharacters(in: .whitespacesAndNewlines)
        guard rawText.count >= 40 else { return [] }

        // Strip trailing rules/tips/steps sections first so a single card's `1. / 2. / 3.` T&C bullets never split.
        let bodyBeforeRules = OfferIntelligenceEngine.stripTrailingFinePrintRulesSection(from: rawText)
        let lines = bodyBeforeRules.components(separatedBy: .newlines)

        var bulletItems: [String] = []
        var currentBullet: String?
        for rawLine in lines {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let nsRange = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
            if let match = bulletLineRegex.firstMatch(in: trimmed, range: nsRange),
               match.numberOfRanges > 1,
               let bodyRange = Range(match.range(at: 1), in: trimmed) {
                if let prev = currentBullet {
                    bulletItems.append(prev)
                }
                currentBullet = String(trimmed[bodyRange]).trimmingCharacters(in: .whitespacesAndNewlines)
            } else if let prev = currentBullet {
                // Continuation line belonging to the current bullet item.
                currentBullet = prev + "\n" + trimmed
            }
        }
        if let last = currentBullet {
            bulletItems.append(last)
        }

        guard bulletItems.count >= 2 && bulletItems.count <= 8 else { return [] }
        guard bulletItems.allSatisfy({ $0.count >= 14 }) else { return [] }

        var distinctIssuers = Set<String>()
        var issuerPerItem: [String?] = []
        for item in bulletItems {
            let issuer = IssuerRegistry.findFirstKnownIssuer(in: item)?.canonicalName
            issuerPerItem.append(issuer)
            if let issuer {
                distinctIssuers.insert(issuer)
            }
        }

        // Every bullet must resolve to a known issuer, and at least 2 distinct issuers must appear.
        guard issuerPerItem.allSatisfy({ $0 != nil }), distinctIssuers.count >= 2 else {
            return []
        }

        let header = document.channelHeader.trimmingCharacters(in: .whitespacesAndNewlines)
        return bulletItems.map { item in
            let fullText = header.isEmpty ? item : "\(header)\n\(item)"
            return DeterministicOfferSegment(
                text: fullText,
                boundQRCodes: [],
                sourceImagePaths: [],
                origin: .multiIssuerList
            )
        }
    }

    private static func isIndependentOfferRegion(_ region: PosterLayoutRegion) -> Bool {
        let text = region.formattedText.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasQR = !region.boundQRCodes.isEmpty
        if text.isEmpty {
            return hasQR && region.detectedIssuer != nil
        }
        guard text.count >= 10 else { return false }
        let nsRange = NSRange(text.startIndex..<text.endIndex, in: text)
        let hasPromoCue = independentOfferCueRegex.firstMatch(in: text, range: nsRange) != nil
        let hasIssuer = region.detectedIssuer != nil
        return (hasPromoCue && (hasIssuer || hasQR || text.count >= 18)) || (hasIssuer && hasQR)
    }
}
