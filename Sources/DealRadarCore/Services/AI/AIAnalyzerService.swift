import Foundation
import FoundationModels

public final class AIAnalyzerService: Sendable {
    /// Dedicated high-concurrency session (macOS `URLSession.shared` caps `httpMaximumConnectionsPerHost` at 6).
    let cloudURLSession: URLSession

    public init() {
        let config = URLSessionConfiguration.default
        config.httpMaximumConnectionsPerHost = 32
        config.timeoutIntervalForRequest = 90
        config.timeoutIntervalForResource = 180
        self.cloudURLSession = URLSession(configuration: config)
    }

    public func checkAppleAIAvailability() -> AppleAIAvailabilityStatus {
        let model = SystemLanguageModel.default
        switch model.availability {
        case .available:
            if #available(macOS 27.0, iOS 27.0, *) {
                return .available(
                    modelName: model.variant.displayName,
                    supportsVision: model.capabilities.contains(.vision),
                    contextSize: model.contextSize
                )
            }
            return .available(modelName: "Apple Intelligence", supportsVision: false, contextSize: model.contextSize)
        case .unavailable(let reason):
            switch reason {
            case .deviceNotEligible:
                return .unavailable(reason: "当前 Mac 硬件不支持 Apple Intelligence")
            case .appleIntelligenceNotEnabled:
                return .unavailable(reason: "尚未在「系统设置 → Apple 智能与 Siri」中开启 Apple Intelligence")
            case .modelNotReady:
                return .unavailable(reason: "本机 Apple AI 模型正在下载或准备中，请稍后再试")
            @unknown default:
                return .unavailable(reason: "本机 Apple AI 暂不可用")
            }
        }
    }

    public func isApplePCCAvailable() -> Bool {
        if #available(macOS 27.0, iOS 27.0, *) {
            return PrivateCloudComputeLanguageModel().isAvailable
        }
        return false
    }

    public static func combineOCRWithQRPayloads(ocrText: String, detectedQRCodes: [DetectedQRCode]) -> String {
        guard !detectedQRCodes.isEmpty else { return ocrText }
        let payloads = detectedQRCodes
            .map { $0.payload.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !payloads.isEmpty else { return ocrText }
        let block = "【海报二维码识别结果】\n" + payloads.joined(separator: "\n")
        return ocrText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? block
            : "\(ocrText)\n\n\(block)"
    }

    /// Optional task-local recorder used by `DealRadarEval` to capture pre-validation raw LLM outputs
    /// without altering production method signatures or adding overhead when `nil`.
    @TaskLocal public static var currentRecorder: RawExtractionRecorder?

    /// Replays `finalizeResult` offline on a recorded `RawExtractionSnapshot` under a custom `PostValidationPolicy`.
    public func replayFinalize(
        snapshot: RawExtractionSnapshot,
        settings: AppSettings = AppSettings(),
        policy: PostValidationPolicy = .allEnabled
    ) -> DealAnalysisResult {
        if snapshot.wasShortCircuitedAsPureTransaction {
            return DealAnalysisResult(
                isDeal: false,
                offerKind: .reward,
                confidence: snapshot.confidence,
                reason: snapshot.reason,
                issuerName: "",
                domain: .bank,
                title: "",
                benefitSummary: "",
                conditions: [],
                startTime: nil,
                expireTime: nil,
                rawTimeText: "",
                actionEntries: [],
                needsReview: false,
                ocrText: "",
                providerName: snapshot.providerName
            )
        }
        return finalizeResult(
            isDeal: snapshot.isDeal,
            offerKindRaw: snapshot.offerKindRaw,
            recurrenceRaw: snapshot.recurrenceRaw,
            recurrenceNote: snapshot.recurrenceNote,
            progressUnitRaw: snapshot.progressUnitRaw,
            targetValue: snapshot.targetValue,
            tiersSummary: snapshot.tiersSummary,
            rewardDescription: snapshot.rewardDescription,
            payoutTiming: snapshot.payoutTiming,
            isCompletionNotice: snapshot.isCompletionNotice,
            completedCampaignHint: snapshot.completedCampaignHint,
            confidence: snapshot.confidence,
            reason: snapshot.reason,
            domainRaw: snapshot.domainRaw,
            issuerRaw: snapshot.issuerRaw,
            title: snapshot.title,
            benefitSummary: snapshot.benefitSummary,
            conditions: snapshot.conditions,
            startTimeRaw: snapshot.startTimeRaw,
            expireTimeRaw: snapshot.expireTimeRaw,
            rawTimeText: snapshot.rawTimeText,
            codes: snapshot.codes,
            links: snapshot.links,
            participationGuide: snapshot.participationGuide,
            detectedQRCodes: snapshot.detectedQRCodes,
            input: snapshot.makeAnalysisInput(),
            ocrText: snapshot.ocrText,
            settings: settings,
            providerName: snapshot.providerName,
            policy: policy
        )
    }

    public func analyze(
        input: DealAnalysisInput,
        settings: AppSettings,
        overrideMode: AIEngineMode? = nil,
        skipStage1Triage: Bool = true,
        precomputedOCR: (ocrText: String, qrCodes: [DetectedQRCode])? = nil
    ) async throws -> DealAnalysisResult {
        // Zero-cost deterministic short-circuit for pure transaction/balance/credit-limit SMS (zero AI tokens, zero false positives).
        if input.imageURLs.isEmpty && Self.isPureTransactionNotification(sender: input.sender, text: input.text) {
            Self.currentRecorder?.record(.pureTransactionShortCircuit(input: input))
            return DealAnalysisResult(
                isDeal: false,
                offerKind: .reward,
                confidence: 0.99,
                reason: "普通消费/交易变动提醒，无优惠或活动信息",
                issuerName: "",
                domain: .bank,
                title: "",
                benefitSummary: "",
                conditions: [],
                startTime: nil,
                expireTime: nil,
                rawTimeText: "",
                actionEntries: [],
                needsReview: false,
                ocrText: "",
                providerName: "Deterministic Transaction Guard"
            )
        }
        var activeMode = overrideMode ?? settings.aiEngineMode
        if overrideMode == nil && activeMode == .cloudAPI && !input.imageURLs.isEmpty && settings.cloudVisionStrategy == .routeImagesToLocalAI {
            if case .available = checkAppleAIAvailability() {
                activeMode = .appleOnDevice
            }
        }
        let ocrText: String
        let detectedQRCodes: [DetectedQRCode]
        if let precomputedOCR {
            ocrText = precomputedOCR.ocrText
            detectedQRCodes = precomputedOCR.qrCodes
        } else {
            async let ocrTask = VisionOCRService.recognizeText(from: input.imageURLs)
            async let qrTask = VisionOCRService.detectQRCodes(from: input.imageURLs)
            ocrText = await ocrTask
            detectedQRCodes = await qrTask
        }
        let facts = GroundedMessageFacts.extract(
            input: input,
            ocrText: ocrText,
            detectedQRCodes: detectedQRCodes,
            precomputedIsPureTransaction: false
        )
        let instructions = buildInstructions(
            settings: settings,
            anchorDate: input.receivedAt,
            userHint: input.userHint,
            feedbackExamples: input.feedbackExamples
        )

        switch activeMode {
        case .appleOnDevice:
            return try await analyzeWithAppleOnDevice(
                input: input,
                ocrText: ocrText,
                detectedQRCodes: detectedQRCodes,
                facts: facts,
                instructions: instructions,
                settings: settings,
                skipStage1Triage: skipStage1Triage
            )
        case .applePCC:
            return try await analyzeWithApplePCC(
                input: input,
                ocrText: ocrText,
                detectedQRCodes: detectedQRCodes,
                facts: facts,
                instructions: instructions,
                settings: settings
            )
        case .cloudAPI:
            return try await analyzeWithCloudAPI(
                input: input,
                ocrText: ocrText,
                detectedQRCodes: detectedQRCodes,
                facts: facts,
                settings: settings
            )
        }
    }

    /// Manual import entry point supporting multi-card screenshots (e.g., WeChat chat screenshots containing 2-4
    /// forwarded bank cards) and multi-offer pasted lists. Splits distinct offers first, then extracts each independently.
    public func analyzeMultiple(
        input: DealAnalysisInput,
        settings: AppSettings,
        overrideMode: AIEngineMode? = nil,
        precomputedOCR: (ocrText: String, qrCodes: [DetectedQRCode])? = nil
    ) async throws -> [DealAnalysisResult] {
        var activeMode = overrideMode ?? settings.aiEngineMode
        if overrideMode == nil && activeMode == .cloudAPI && !input.imageURLs.isEmpty && settings.cloudVisionStrategy == .routeImagesToLocalAI {
            if case .available = checkAppleAIAvailability() {
                activeMode = .appleOnDevice
            }
        }
        let ocrText: String
        let detectedQRCodes: [DetectedQRCode]
        if let precomputedOCR {
            ocrText = precomputedOCR.ocrText
            detectedQRCodes = precomputedOCR.qrCodes
        } else {
            async let ocrTask = VisionOCRService.recognizeText(from: input.imageURLs)
            async let qrTask = VisionOCRService.detectQRCodes(from: input.imageURLs)
            ocrText = await ocrTask
            detectedQRCodes = await qrTask
        }

        let parentFacts = GroundedMessageFacts.extract(
            input: input,
            ocrText: ocrText,
            detectedQRCodes: detectedQRCodes
        )
        let rawSegments = await splitIntoOfferSegments(
            input: input,
            ocrText: ocrText,
            facts: parentFacts,
            settings: settings,
            activeMode: activeMode
        )

        // Single offer (or split not needed): run the full multimodal single-item pipeline directly.
        if rawSegments.count <= 1 {
            let instructions = buildInstructions(
                settings: settings,
                anchorDate: input.receivedAt,
                userHint: input.userHint,
                feedbackExamples: input.feedbackExamples
            )
            let single: DealAnalysisResult
            switch activeMode {
            case .appleOnDevice:
                single = try await analyzeWithAppleOnDevice(
                    input: input,
                    ocrText: ocrText,
                    detectedQRCodes: detectedQRCodes,
                    facts: parentFacts,
                    instructions: instructions,
                    settings: settings,
                    skipStage1Triage: true
                )
            case .applePCC:
                single = try await analyzeWithApplePCC(
                    input: input,
                    ocrText: ocrText,
                    detectedQRCodes: detectedQRCodes,
                    facts: parentFacts,
                    instructions: instructions,
                    settings: settings
                )
            case .cloudAPI:
                single = try await analyzeWithCloudAPI(
                    input: input,
                    ocrText: ocrText,
                    detectedQRCodes: detectedQRCodes,
                    facts: parentFacts,
                    settings: settings
                )
            }
            return [single]
        }

        // Deterministically re-attach any verbatim parent URLs, coupon codes, or passphrases that `offer_split`
        // paraphrased away onto their exact 1-to-1 matched segments before Stage-2 per-segment extraction.
        let segments = parentFacts.reattachDroppedActions(to: Array(rawSegments.prefix(8)))

        // Multiple distinct offers detected: extract each segment independently (text-isolated so cards never bleed
        // into each other), then attach only relevant poster/QR entries (preventing cross-offer QR URL pollution).
        let qrAndPosterEntries: [ActionEntry] = {
            var list: [ActionEntry] = []
            var covered = Set<String>()
            for qr in detectedQRCodes {
                covered.insert(qr.imagePath)
                list.append(ActionEntry(
                    kind: .qrCode,
                    label: "海报二维码",
                    value: qr.payload,
                    isShortURL: DeduplicationService.isShortURL(qr.payload),
                    verifiedInSource: true,
                    imagePath: qr.imagePath
                ))
            }
            for url in input.imageURLs where !covered.contains(url.path) {
                list.append(ActionEntry(
                    kind: .qrCode,
                    label: "活动海报 / 扫码图",
                    value: "",
                    isShortURL: false,
                    verifiedInSource: true,
                    imagePath: url.path
                ))
            }
            return list
        }()

        let parentURLs = parentFacts.extractedURLs
        let parentDistinctPrimaryIssuerCount = parentFacts.distinctPrimaryIssuerCount
        let anySegmentContainedParentURL: Bool = {
            guard parentURLs.count == 1, let parentURL = parentURLs.first else { return false }
            let normalizedParent = Self.normalizeURLForComparison(parentURL)
            return segments.contains { seg in
                let segURLs = IssuerRegistry.extractOrderedURLs(from: seg)
                return segURLs.contains { Self.normalizeURLForComparison($0) == normalizedParent }
            }
        }()

        // Extract each split segment independently. In `.cloudAPI` mode (including local oMLX), run segments
        // concurrently via a bounded TaskGroup so all workers share the warm static System Prompt KV cache,
        // cutting multi-offer latency 2-3x while preserving original segment order.
        var orderedResults = Array<DealAnalysisResult?>(repeating: nil, count: segments.count)
        let segmentConcurrency = (activeMode == .cloudAPI)
            ? max(1, min(segments.count, settings.clampedCloudConcurrency))
            : 1

        if segmentConcurrency > 1 {
            let settingsSnapshot = settings
            let modeSnapshot = activeMode
            await withTaskGroup(of: (Int, DealAnalysisResult?).self) { group in
                var nextIdx = 0
                func enqueue() {
                    guard nextIdx < segments.count else { return }
                    let idx = nextIdx
                    let segment = segments[idx]
                    nextIdx += 1
                    group.addTask {
                        let segInput = DealAnalysisInput(
                            sender: input.sender,
                            text: segment,
                            imageURLs: [],
                            receivedAt: input.receivedAt,
                            sourceKind: input.sourceKind,
                            sourceMessageID: input.sourceMessageID,
                            userHint: input.userHint,
                            feedbackExamples: input.feedbackExamples
                        )
                        do {
                            var res = try await self.analyze(
                                input: segInput,
                                settings: settingsSnapshot,
                                overrideMode: modeSnapshot,
                                skipStage1Triage: true
                            )
                            guard res.isDeal else { return (idx, nil) }
                            Self.backfillSingleParentURLIfNeeded(
                                into: &res.actionEntries,
                                parentURLs: parentURLs,
                                parentDistinctPrimaryIssuerCount: parentDistinctPrimaryIssuerCount,
                                anySegmentContainedParentURL: anySegmentContainedParentURL
                            )
                            if res.ocrText.isEmpty && !ocrText.isEmpty {
                                res.ocrText = ocrText
                            }
                            return (idx, res)
                        } catch {
                            return (idx, nil)
                        }
                    }
                }
                for _ in 0..<segmentConcurrency { enqueue() }
                for await (idx, res) in group {
                    orderedResults[idx] = res
                    enqueue()
                }
            }
        } else {
            for (idx, segment) in segments.enumerated() {
                let segInput = DealAnalysisInput(
                    sender: input.sender,
                    text: segment,
                    imageURLs: [],
                    receivedAt: input.receivedAt,
                    sourceKind: input.sourceKind,
                    sourceMessageID: input.sourceMessageID,
                    userHint: input.userHint,
                    feedbackExamples: input.feedbackExamples
                )
                do {
                    var res = try await analyze(
                        input: segInput,
                        settings: settings,
                        overrideMode: activeMode,
                        skipStage1Triage: true
                    )
                    if res.isDeal {
                        Self.backfillSingleParentURLIfNeeded(
                            into: &res.actionEntries,
                            parentURLs: parentURLs,
                            parentDistinctPrimaryIssuerCount: parentDistinctPrimaryIssuerCount,
                            anySegmentContainedParentURL: anySegmentContainedParentURL
                        )
                        if res.ocrText.isEmpty && !ocrText.isEmpty {
                            res.ocrText = ocrText
                        }
                        orderedResults[idx] = res
                    }
                } catch {
                    continue
                }
            }
        }
        var results = orderedResults.compactMap { $0 }

        // Attach poster/QR entries selectively so a QR URL belonging exclusively to offer A never leaks onto offer B.
        if !qrAndPosterEntries.isEmpty && !results.isEmpty {
            let allClaimedNormalizedLinks: [Set<String>] = results.map { res in
                Set(res.actionEntries
                    .filter { $0.kind == .link && !$0.value.isEmpty }
                    .map { GroundedMessageFacts.normalizeURL($0.value) })
            }
            let unionClaimedLinks = allClaimedNormalizedLinks.reduce(into: Set<String>()) { $0.formUnion($1) }

            for idx in results.indices {
                let myLinks = allClaimedNormalizedLinks[idx]
                for entry in qrAndPosterEntries {
                    if !entry.value.isEmpty {
                        let normQR = GroundedMessageFacts.normalizeURL(entry.value)
                        // If another split offer explicitly owns this URL and this offer does not, skip to prevent pollution.
                        if unionClaimedLinks.contains(normQR) && !myLinks.contains(normQR) {
                            continue
                        }
                    }
                    results[idx].actionEntries.append(entry)
                }
            }
        }

        if results.isEmpty {
            let fallback = try await analyze(
                input: input,
                settings: settings,
                overrideMode: activeMode,
                skipStage1Triage: true,
                precomputedOCR: (ocrText: ocrText, qrCodes: detectedQRCodes)
            )
            return [fallback]
        }
        return results
    }

    /// Deterministically decides whether an input plausibly contains 2+ distinct offers worth paying
    /// an extra LLM `offer_split` round-trip. Single SMS, single WeChat card, and single short group
    /// messages skip the split call entirely (~2x faster Stage-2 with zero recall loss).
    public static func shouldAttemptOfferSplit(input: DealAnalysisInput, ocrText: String) -> Bool {
        let trimmedText = input.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedOCR = ocrText.trimmingCharacters(in: .whitespacesAndNewlines)
        let combined = [trimmedText, trimmedOCR].filter { !$0.isEmpty }.joined(separator: "\n")
        guard combined.count >= 24 else { return false }

        // 1. Multiple images or an image with substantial OCR (e.g. screenshot containing 2-4 forwarded cards).
        if input.imageURLs.count >= 2 || (!input.imageURLs.isEmpty && trimmedOCR.count >= 80) {
            return true
        }

        // 2. Multiple distinct URLs in the same message (typical roundup / multi-card paste).
        let grounding = IssuerRegistry.extractGroundingHints(sender: input.sender, text: trimmedText, ocrText: trimmedOCR)
        if grounding.extractedURLs.count >= 2 {
            return true
        }

        // 3. Multi-message WeChat group bundle (`[1] ... [2] ...`).
        // Preserve single-offer pairings (1-2 description texts + 1 QR/poster image or 1 structured card/path note
        // sharing at most one primary issuer and <= 1 URL) so on-device 3B does not split an offer away from its entry.
        if trimmedText.contains("（同发送者连续消息：") || trimmedText.contains("（连续消息共 ") || trimmedText.contains("\n[2] ") {
            let segmentBodies: [String] = trimmedText
                .components(separatedBy: .newlines)
                .compactMap { line in
                    guard line.hasPrefix("["),
                          let closeIdx = line.firstIndex(of: "]"),
                          let num = Int(line[line.index(after: line.startIndex)..<closeIdx]),
                          num >= 1 else {
                        return nil
                    }
                    return line[line.index(after: closeIdx)...].trimmingCharacters(in: .whitespacesAndNewlines)
                }
            let nonImageSegments = segmentBodies.filter { $0 != "[附图片]" && !$0.isEmpty }
            var distinctPrimaryIssuers = Set<String>()
            for body in nonImageSegments {
                if let issuer = IssuerRegistry.findFirstKnownIssuer(in: body),
                   issuer.domain == .bank || issuer.domain == .airline || issuer.domain == .cardNetwork {
                    distinctPrimaryIssuers.insert(issuer.canonicalName)
                }
            }
            if distinctPrimaryIssuers.count >= 2 || nonImageSegments.count >= 3 {
                return true
            }
        }

        // 4. Numbered or multi-bullet roundup text (only when long enough to hold 2+ offers).
        // Strip trailing fine-print tips/rules/steps sections (`♦提示：`, `温馨提示：`, `活动规则：`, etc.)
        // before counting numbered list items so a single structured card whose only `1. / 2. / 3.` bullets
        // are terms & conditions does not falsely trigger `offer_split`.
        if combined.count >= 90 {
            let offerBodyBeforeRules = Self.stripTrailingFinePrintRulesSection(from: combined)
            let listCuePattern = #"(?:^|\n)\s*(?:[1-9][\.、\)）]|[①②③④⑤]|✅|🔥|🎁)"#
            if offerBodyBeforeRules.count >= 60,
               let regex = try? NSRegularExpression(pattern: listCuePattern),
               regex.numberOfMatches(in: offerBodyBeforeRules, range: NSRange(offerBodyBeforeRules.startIndex..<offerBodyBeforeRules.endIndex, in: offerBodyBeforeRules)) >= 2 {
                return true
            }
            // Two or more distinct `【...】` headers (excluding the `【微信群/订阅号：...】` wrapper).
            let strippedHeader = trimmedText
                .components(separatedBy: .newlines)
                .filter { !$0.hasPrefix("【微信群：") && !$0.hasPrefix("【微信订阅号：") }
                .joined(separator: "\n")
            if let regex = try? NSRegularExpression(pattern: #"【[^】]{2,20}】"#),
               regex.numberOfMatches(in: strippedHeader, range: NSRange(strippedHeader.startIndex..<strippedHeader.endIndex, in: strippedHeader)) >= 2 {
                return true
            }
        }

        return false
    }

    /// Strips a trailing fine-print / tips / rules / steps section so numbered T&C bullets
    /// (`1. ... 2. ... 3. ...`) inside a single offer card are not misread as a multi-offer roundup.
    static func stripTrailingFinePrintRulesSection(from text: String) -> String {
        let pattern = #"(?:^|\n)\s*[♦◆•·\*📌💡⚠️📝\-]*\s*(?:(?:温馨|重要|特别|活动)?提示|注意事项|注意|(?:活动|使用|参与)?规则|(?:活动|使用)?说明|活动细则|(?:参与|领取|操作)步骤)\s*[:：]"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..<text.endIndex, in: text)),
              let range = Range(match.range, in: text) else {
            return text
        }
        return String(text[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Counts distinct primary issuers (bank / airline / cardNetwork) mentioned across text blocks.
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

    private static func normalizeURLForComparison(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            .lowercased()
    }

    /// Backfills an unambiguous single parent URL onto a split offer result when the LLM split paraphrased
    /// the card details and dropped the parent's URL (which otherwise removes both the link and generated QR code).
    static func backfillSingleParentURLIfNeeded(
        into actionEntries: inout [ActionEntry],
        parentURLs: [String],
        parentDistinctPrimaryIssuerCount: Int,
        anySegmentContainedParentURL: Bool
    ) {
        guard parentURLs.count == 1,
              let singleParentURL = parentURLs.first,
              !singleParentURL.isEmpty else {
            return
        }
        guard parentDistinctPrimaryIssuerCount <= 1 || !anySegmentContainedParentURL else {
            return
        }
        let hasLinkAlready = actionEntries.contains { $0.kind == .link && !$0.value.isEmpty }
        guard !hasLinkAlready else { return }
        actionEntries.insert(
            ActionEntry(
                kind: .link,
                label: "活动链接",
                value: singleParentURL
            ),
            at: 0
        )
    }

    private func splitIntoOfferSegments(
        input: DealAnalysisInput,
        ocrText: String,
        facts: GroundedMessageFacts? = nil,
        settings: AppSettings,
        activeMode: AIEngineMode
    ) async -> [String] {
        guard Self.shouldAttemptOfferSplit(input: input, ocrText: ocrText) else {
            return []
        }

        let splitInstructions = OfferPolicySpec.offerSplitInstructions
        let promptBody = buildPromptBody(
            input: input,
            ocrText: ocrText,
            maxOCRChars: activeMode == .appleOnDevice ? 2400 : 6000,
            facts: facts
        )

        func formatUniqueCards(_ cards: [(issuer: String, title: String, details: String)]) -> [String] {
            var keptNormTitles: [String] = []
            var formatted: [String] = []
            // Prefer longer, cleaner titles first so garbled banner OCR echoes (e.g. "消进价享多倍" vs "消费进阶享多倍福气值") drop cleanly.
            let sortedCards = cards.sorted { $0.title.count > $1.title.count }
            for card in sortedCards {
                let title = card.title.trimmingCharacters(in: .whitespacesAndNewlines)
                let issuer = card.issuer.trimmingCharacters(in: .whitespacesAndNewlines)
                let details = card.details.trimmingCharacters(in: .whitespacesAndNewlines)
                guard title.count >= 4 else { continue }
                // Skip fragment bullet lines that somehow slipped through as standalone titles.
                if title.hasPrefix("名额限") || title.hasPrefix("领取后限") || title.hasPrefix("先领先得") || title.hasPrefix("当日领") {
                    continue
                }
                let normTitle = title.lowercased().replacingOccurrences(of: " ", with: "")
                let charSet = Set(normTitle)
                let isNearDuplicate = keptNormTitles.contains { existing in
                    if existing == normTitle || existing.contains(normTitle) || normTitle.contains(existing) {
                        return true
                    }
                    let existingSet = Set(existing)
                    let minCount = min(charSet.count, existingSet.count)
                    guard minCount > 0 else { return false }
                    let overlap = Double(charSet.intersection(existingSet).count) / Double(minCount)
                    return overlap >= 0.72
                }
                if isNearDuplicate { continue }
                keptNormTitles.append(normTitle)
                let prefix = issuer.isEmpty ? "" : "【\(issuer)】"
                let body = details.isEmpty ? "\(prefix)\(title)" : "\(prefix)\(title)。\(details)"
                formatted.append(body)
            }
            return formatted.count >= 2 ? formatted : []
        }

        do {
            switch activeMode {
            case .appleOnDevice:
                let cards = try await splitOffersWithAppleOnDevice(
                    promptBody: promptBody,
                    imageURLs: input.imageURLs,
                    splitInstructions: splitInstructions
                )
                return formatUniqueCards(cards)

            case .applePCC:
                let cards = try await splitOffersWithApplePCC(
                    promptBody: promptBody,
                    imageURLs: input.imageURLs,
                    splitInstructions: splitInstructions
                )
                return formatUniqueCards(cards)

            case .cloudAPI:
                let result = try await splitOffersWithCloudAPI(
                    promptBody: promptBody,
                    imageURLs: input.imageURLs,
                    splitInstructions: splitInstructions,
                    settings: settings
                )
                if !result.cards.isEmpty {
                    return formatUniqueCards(result.cards)
                }
                return result.fallbackSegments
            }
        } catch {
            return []
        }
    }

    /// Partitions text messages into dense triage batches capped by both item count and total characters
    /// to preserve 100% recall while accelerating historical backfills by ~2.2x.
    public static func makeDenseTriageChunks<T>(
        items: [T],
        maxCount: Int = 6,
        maxChars: Int = 1200,
        textLength: (T) -> Int
    ) -> [[T]] {
        guard !items.isEmpty else { return [] }
        var chunks: [[T]] = []
        var current: [T] = []
        var currentChars = 0

        for item in items {
            let len = textLength(item)
            if !current.isEmpty && (current.count >= maxCount || currentChars + len > maxChars) {
                chunks.append(current)
                current = []
                currentChars = 0
            }
            current.append(item)
            currentChars += len
        }
        if !current.isEmpty {
            chunks.append(current)
        }
        return chunks
    }

    /// Lightweight gray-zone LLM deduplication judge for same-issuer offers whose wording differs
    /// across channels (e.g., bank SMS vs. WeChat forwarded poster). Safely defaults to `false` on errors.
    public func judgeSameOffer(
        candidate: DealItem,
        existing: DealItem,
        settings: AppSettings
    ) async -> Bool {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        let expA = existing.expireTime.map { formatter.string(from: $0) } ?? "未注明"
        let expB = candidate.expireTime.map { formatter.string(from: $0) } ?? "未注明"

        let instructions = OfferPolicySpec.duplicateJudgeInstructions
        let prompt = """
        记录 A（已有）：
        - 机构：\(existing.issuerName)
        - 标题：\(existing.title)
        - 力度：\(existing.benefitSummary)
        - 截止：\(expA)
        - 摘要：\(String(existing.rawText.prefix(160)))

        记录 B（新发现）：
        - 机构：\(candidate.issuerName)
        - 标题：\(candidate.title)
        - 力度：\(candidate.benefitSummary)
        - 截止：\(expB)
        - 摘要：\(String(candidate.rawText.prefix(160)))
        """

        do {
            switch settings.aiEngineMode {
            case .appleOnDevice, .applePCC:
                return try await judgeSameOfferWithAppleOnDevice(instructions: instructions, prompt: prompt)
            case .cloudAPI:
                return try await judgeSameOfferWithCloudAPI(instructions: instructions, prompt: prompt, settings: settings)
            }
        } catch {
            return false
        }
    }

    /// Parses screenshot(s) or pasted text from a Bank/Payment/Airline App to extract current campaign progress.
    public func analyzeProgressUpdate(
        campaign: DealItem,
        text: String,
        imageURLs: [URL],
        settings: AppSettings
    ) async throws -> ProgressUpdateResult {
        let ocrText = await VisionOCRService.recognizeText(from: imageURLs)
        let unit = campaign.campaign?.progressUnit ?? .cny
        let targetHint = campaign.campaign?.effectiveTarget ?? 0

        let instructions = """
        你是一个信用卡/银行/航司活动进度解析助手。
        当前正在追踪的活动：\(campaign.issuerName) · \(campaign.title)
        活动单位：\(unit.displayName)，已知目标值：\(targetHint > 0 ? unit.format(targetHint) : "未注明")。
        请根据用户粘贴的文本或银行 App 进度页面截图（及 OCR 文字），准确提取：
        1. currentValue：当前已经累计完成的金额或笔数（纯数字，如 12450 或 2；未明确出现填 -1）。
        2. targetValue：页面上显示的达标目标数值（纯数字；未出现填 -1）。
        3. isCompleted：页面是否已明确显示“已达标”“已完成”“可领奖”或当前值 >= 目标值。
        4. summaryNote：一句简洁中文总结。
        """

        var promptParts: [String] = []
        if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            promptParts.append("粘贴文本：\n\(text)")
        }
        if !ocrText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            promptParts.append("截图 OCR 识别文字：\n\(ocrText)")
        }
        let promptBody = promptParts.isEmpty ? "请直接读取截图中的活动进度数值与达标状态。" : promptParts.joined(separator: "\n\n")

        switch settings.aiEngineMode {
        case .appleOnDevice, .applePCC:
            return try await analyzeProgressWithAppleOnDevice(
                instructions: instructions,
                promptBody: promptBody,
                imageURLs: imageURLs,
                ocrText: ocrText
            )
        case .cloudAPI:
            return try await analyzeProgressWithCloudAPI(
                instructions: instructions,
                promptBody: promptBody,
                imageURLs: imageURLs,
                ocrText: ocrText,
                settings: settings
            )
        }
    }
}
