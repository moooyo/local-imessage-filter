import Foundation

/// Clean, decoupled coordinator implementing `OfferAIPipeline`.
/// Orchestrates Vision OCR/QR extraction, deterministic transaction short-circuiting,
/// multi-offer splitting, and single-dispatch backend routing across Apple On-Device,
/// Apple PCC, and Cloud/Local OpenAI-compatible APIs — with zero GRDB, Keychain, or UI coupling.
public final class OfferIntelligenceEngine: OfferAIPipeline {
    /// Optional task-local recorder used by `DealRadarEval` to capture pre-validation raw LLM outputs
    /// without altering production method signatures or adding overhead when `nil`.
    @TaskLocal public static var currentRecorder: RawExtractionRecorder?

    public let executionConfig: AIExecutionConfig
    public let appleOnDeviceBackend: AppleOnDeviceBackend
    public let applePCCBackend: ApplePCCBackend
    public let cloudBackend: CloudAPIBackend

    public init(
        executionConfig: AIExecutionConfig = AIExecutionConfig(),
        urlSession: URLSession? = nil
    ) {
        self.executionConfig = executionConfig
        let onDevice = AppleOnDeviceBackend()
        self.appleOnDeviceBackend = onDevice
        self.applePCCBackend = ApplePCCBackend(onDeviceFallback: onDevice)
        let transportSession: URLSession
        if let urlSession {
            transportSession = urlSession
        } else {
            let config = URLSessionConfiguration.default
            config.httpMaximumConnectionsPerHost = 32
            config.timeoutIntervalForRequest = 180
            config.timeoutIntervalForResource = 300
            transportSession = URLSession(configuration: config)
        }
        let transport = CloudHTTPTransport(executionConfig: executionConfig, urlSession: transportSession)
        self.cloudBackend = CloudAPIBackend(transport: transport)
    }

    // MARK: - Single Backend Dispatch

    private func resolveActiveMode(
        settings: AppSettings,
        overrideMode: AIEngineMode?,
        hasImages: Bool
    ) -> AIEngineMode {
        var activeMode = overrideMode ?? settings.aiEngineMode
        if overrideMode == nil && activeMode == .cloudAPI && hasImages && settings.cloudVisionStrategy == .routeImagesToLocalAI {
            if case .available = checkAppleAIAvailability() {
                activeMode = .appleOnDevice
            }
        }
        return activeMode
    }

    private func backend(for mode: AIEngineMode) -> any AIInferenceBackend {
        switch mode {
        case .appleOnDevice: return appleOnDeviceBackend
        case .applePCC: return applePCCBackend
        case .cloudAPI: return cloudBackend
        }
    }

    // MARK: - Availability & Connection Testing

    public func checkAppleAIAvailability() -> AppleAIAvailabilityStatus {
        appleOnDeviceBackend.checkAvailability()
    }

    public func isApplePCCAvailable() -> Bool {
        applePCCBackend.isAvailable()
    }

    public func testCloudConnection(settings: AppSettings, apiKey: String) async throws -> String {
        try await cloudBackend.testConnection(settings: settings, apiKey: apiKey)
    }

    public func fetchAvailableCloudModels(baseURL: String, apiKey: String) async throws -> [String] {
        try await cloudBackend.fetchAvailableModels(baseURL: baseURL, apiKey: apiKey)
    }

    // MARK: - Single-Pass Vision Perception (OCR + QR + Spatial Layout Clustering)

    public func analyzePosterImages(from imageURLs: [URL]) async -> [AnalyzedPosterImage] {
        await PosterVisionAnalyzer.analyze(imageURLs: imageURLs)
    }

    public func extractOCRAndQRCodes(from imageURLs: [URL]) async -> (ocrText: String, qrCodes: [DetectedQRCode]) {
        guard !imageURLs.isEmpty else { return ("", []) }
        let analyzed = await PosterVisionAnalyzer.analyze(imageURLs: imageURLs)
        let ocrText = analyzed
            .map { $0.renderedText.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n---\n")
        var seen = Set<String>()
        var qrCodes: [DetectedQRCode] = []
        for img in analyzed {
            for qr in img.qrCodes where !qr.payload.isEmpty && seen.insert(qr.payload).inserted {
                qrCodes.append(qr.asDetectedQRCode)
            }
        }
        return (ocrText, qrCodes)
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

    // MARK: - Offline Replay

    public func replayFinalize(
        snapshot: RawExtractionSnapshot,
        settings: AppSettings = AppSettings(),
        policy: PostValidationPolicy = .allEnabled
    ) -> DealAnalysisResult {
        OfferValidationPipeline.replayFinalize(snapshot: snapshot, settings: settings, policy: policy)
    }

    // MARK: - Stage-1 Triage

    public func triageChunk(
        items: [(sender: String, text: String)],
        settings: AppSettings,
        overrideMode: AIEngineMode? = nil,
        recallExamples: [UserFeedbackExample] = []
    ) async -> TriageChunkOutcome {
        await triageChunk(
            items: items,
            settings: settings,
            overrideMode: overrideMode,
            recallExamples: recallExamples,
            channelProfile: .manual
        )
    }

    public func triageChunk(
        items: [(sender: String, text: String)],
        settings: AppSettings,
        overrideMode: AIEngineMode? = nil,
        recallExamples: [UserFeedbackExample] = [],
        channelProfile: ChannelProfile = .sms
    ) async -> TriageChunkOutcome {
        let mode = resolveActiveMode(settings: settings, overrideMode: overrideMode, hasImages: false)
        return await backend(for: mode).triageChunkDiagnostics(
            items: items,
            settings: settings,
            recallExamples: recallExamples,
            channelProfile: channelProfile
        )
    }

    // MARK: - Unified Active-Deal RAG State Machine (Single-Card & Multi-Card)

    public func decide(
        input: DealAnalysisInput,
        activeDeals: [ActiveDealContextCard] = [],
        scope: OfferDecisionScope = .automatic,
        settings: AppSettings,
        overrideMode: AIEngineMode? = nil,
        precomputedOCR: (ocrText: String, qrCodes: [DetectedQRCode])? = nil
    ) async throws -> OfferDecisionEnvelope {
        if overrideMode == nil
            && settings.enableCascadeRouting
            && settings.aiEngineMode == .cloudAPI
            && checkAppleAIAvailability().isAvailable {
            let cascade = CascadeRoutingBackend(
                tier1Pipeline: self,
                tier2Pipeline: self,
                onDisagreement: executionConfig.onCascadeDisagreement
            )
            return try await cascade.decide(
                input: input,
                activeDeals: activeDeals,
                scope: scope,
                settings: settings,
                overrideMode: nil,
                precomputedOCR: precomputedOCR
            )
        }
        let activeMode = resolveActiveMode(settings: settings, overrideMode: overrideMode, hasImages: !input.imageURLs.isEmpty)
        let (ocrText, detectedQRCodes): (String, [DetectedQRCode])
        if let precomputedOCR {
            (ocrText, detectedQRCodes) = precomputedOCR
        } else if let docImages = input.document?.analyzedImages, !docImages.isEmpty {
            ocrText = input.document?.combinedOCRText ?? ""
            detectedQRCodes = input.document?.allDetectedQRCodes ?? []
        } else {
            (ocrText, detectedQRCodes) = await extractOCRAndQRCodes(from: input.imageURLs)
        }
        let effectiveActiveDeals = activeDeals.isEmpty ? input.activeDealContexts : activeDeals
        let facts = GroundedMessageFacts.extract(
            input: input,
            ocrText: ocrText,
            detectedQRCodes: detectedQRCodes
        )
        return try await OfferStateMachine.decide(
            input: input,
            activeDeals: effectiveActiveDeals,
            scope: scope,
            ocrText: ocrText,
            detectedQRCodes: detectedQRCodes,
            facts: facts,
            settings: settings,
            activeMode: activeMode,
            appleOnDeviceBackend: appleOnDeviceBackend,
            applePCCBackend: applePCCBackend,
            cloudBackend: cloudBackend
        )
    }

    public func decideMultiple(
        input: DealAnalysisInput,
        activeDealsProvider: @escaping @Sendable (DealAnalysisInput, String) async -> [ActiveDealContextCard],
        settings: AppSettings,
        overrideMode: AIEngineMode? = nil,
        precomputedOCR: (ocrText: String, qrCodes: [DetectedQRCode])? = nil
    ) async throws -> [OfferDecisionEnvelope] {
        if overrideMode == nil
            && settings.enableCascadeRouting
            && settings.aiEngineMode == .cloudAPI
            && checkAppleAIAvailability().isAvailable {
            let cascade = CascadeRoutingBackend(
                tier1Pipeline: self,
                tier2Pipeline: self,
                onDisagreement: executionConfig.onCascadeDisagreement
            )
            return try await cascade.decideMultiple(
                input: input,
                activeDealsProvider: activeDealsProvider,
                settings: settings,
                overrideMode: nil,
                precomputedOCR: precomputedOCR
            )
        }

        let activeMode = resolveActiveMode(settings: settings, overrideMode: overrideMode, hasImages: !input.imageURLs.isEmpty)
        let analyzedImages: [AnalyzedPosterImage]
        let ocrText: String
        let detectedQRCodes: [DetectedQRCode]
        if let existingImages = input.document?.analyzedImages, !existingImages.isEmpty {
            analyzedImages = existingImages
            ocrText = input.document?.combinedOCRText ?? ""
            detectedQRCodes = input.document?.allDetectedQRCodes ?? []
        } else if let precomputedOCR {
            analyzedImages = []
            ocrText = precomputedOCR.ocrText
            detectedQRCodes = precomputedOCR.qrCodes
        } else if !input.imageURLs.isEmpty {
            analyzedImages = await PosterVisionAnalyzer.analyze(imageURLs: input.imageURLs)
            ocrText = analyzedImages
                .map { $0.renderedText.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .joined(separator: "\n---\n")
            var seenQRs = Set<String>()
            var collectedQRs: [DetectedQRCode] = []
            for img in analyzedImages {
                for qr in img.qrCodes where !qr.payload.isEmpty && seenQRs.insert(qr.payload).inserted {
                    collectedQRs.append(qr.asDetectedQRCode)
                }
            }
            detectedQRCodes = collectedQRs
        } else {
            analyzedImages = []
            ocrText = ""
            detectedQRCodes = []
        }

        let document = DocumentPreprocessor.buildDocument(from: input, analyzedImages: analyzedImages)
        let deterministicSegments = DocumentPreprocessor.deterministicSplitSegments(for: document)
        let parentFacts = GroundedMessageFacts.extract(
            input: input,
            ocrText: ocrText,
            detectedQRCodes: detectedQRCodes
        )

        // Zero-LLM deterministic split path: structured WeChat cards (>=2) or geometrically independent
        // spatial poster regions with 1-to-1 QR binding skip the 5-6s LLM `offer_split` round-trip entirely.
        if deterministicSegments.count >= 2 {
            let deterministicDecisions = await decideDeterministicSegments(
                deterministicSegments,
                parentInput: input,
                parentOCRText: ocrText,
                activeDealsProvider: activeDealsProvider,
                settings: settings,
                activeMode: activeMode
            )
            if !deterministicDecisions.isEmpty {
                return deterministicDecisions
            }
        }

        let rawSegments = await splitIntoOfferSegments(
            input: input,
            ocrText: ocrText,
            facts: parentFacts,
            settings: settings,
            activeMode: activeMode
        )

        // Single offer (or split not needed): run the full multimodal state machine directly.
        if rawSegments.count <= 1 {
            let activeDeals = await activeDealsProvider(input, ocrText)
            let single = try await decide(
                input: input,
                activeDeals: activeDeals,
                scope: .automatic,
                settings: settings,
                overrideMode: activeMode,
                precomputedOCR: (ocrText: ocrText, qrCodes: detectedQRCodes)
            )
            return [single]
        }

        // Re-attach any verbatim parent URLs, coupon codes, or passphrases dropped during split paraphrasing.
        let segments = parentFacts.reattachDroppedActions(to: Array(rawSegments.prefix(8)))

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
            let normalizedParent = GroundedMessageFacts.normalizeURL(parentURL)
            return segments.contains { seg in
                IssuerRegistry.extractOrderedURLs(from: seg)
                    .contains { GroundedMessageFacts.normalizeURL($0) == normalizedParent }
            }
        }()

        func enrichDecision(
            _ envelope: OfferDecisionEnvelope
        ) -> OfferDecisionEnvelope {
            Self.mutatingOfferPayload(in: envelope) { offer in
                Self.backfillSingleParentURLIfNeeded(
                    into: &offer.actionEntries,
                    parentURLs: parentURLs,
                    parentDistinctPrimaryIssuerCount: parentDistinctPrimaryIssuerCount,
                    anySegmentContainedParentURL: anySegmentContainedParentURL
                )
                if offer.ocrText.isEmpty && !ocrText.isEmpty {
                    offer.ocrText = ocrText
                }
            }
        }

        func decideSegment(_ segment: String) async -> OfferDecisionEnvelope? {
            let segInput = DealAnalysisInput(
                sender: input.sender,
                text: segment,
                imageURLs: [],
                receivedAt: input.receivedAt,
                sourceKind: input.sourceKind,
                channelProfile: input.channelProfile,
                sourceMessageID: input.sourceMessageID,
                userHint: input.userHint,
                feedbackExamples: input.feedbackExamples
            )
            do {
                let activeDeals = await activeDealsProvider(segInput, "")
                let env = try await self.decide(
                    input: segInput,
                    activeDeals: activeDeals,
                    scope: .automatic,
                    settings: settings,
                    overrideMode: activeMode,
                    precomputedOCR: (ocrText: "", qrCodes: [])
                )
                if case .reject = env.decision { return nil }
                return enrichDecision(env)
            } catch {
                return nil
            }
        }

        var orderedDecisions = Array<OfferDecisionEnvelope?>(repeating: nil, count: segments.count)
        let segmentConcurrency = (activeMode == .cloudAPI)
            ? max(1, min(segments.count, settings.clampedCloudConcurrency))
            : 1

        if segmentConcurrency > 1 {
            await withTaskGroup(of: (Int, OfferDecisionEnvelope?).self) { group in
                var nextIdx = 0
                func enqueue() {
                    guard nextIdx < segments.count else { return }
                    let idx = nextIdx
                    let segment = segments[idx]
                    nextIdx += 1
                    group.addTask { (idx, await decideSegment(segment)) }
                }
                for _ in 0..<segmentConcurrency { enqueue() }
                for await (idx, env) in group {
                    orderedDecisions[idx] = env
                    enqueue()
                }
            }
        } else {
            for (idx, segment) in segments.enumerated() {
                orderedDecisions[idx] = await decideSegment(segment)
            }
        }
        var decisions = orderedDecisions.compactMap { $0 }

        // Attach poster/QR entries selectively so a QR URL belonging exclusively to offer A never leaks onto offer B.
        if !qrAndPosterEntries.isEmpty && !decisions.isEmpty {
            let allClaimedNormalizedLinks: [Set<String>] = decisions.map { env in
                Set(Self.offerActionEntries(in: env)
                    .filter { $0.kind == .link && !$0.value.isEmpty }
                    .map { GroundedMessageFacts.normalizeURL($0.value) })
            }
            let unionClaimedLinks = allClaimedNormalizedLinks.reduce(into: Set<String>()) { $0.formUnion($1) }

            for idx in decisions.indices {
                let myLinks = allClaimedNormalizedLinks[idx]
                decisions[idx] = Self.mutatingOfferPayload(in: decisions[idx]) { offer in
                    for entry in qrAndPosterEntries {
                        if !entry.value.isEmpty {
                            let normQR = GroundedMessageFacts.normalizeURL(entry.value)
                            if unionClaimedLinks.contains(normQR) && !myLinks.contains(normQR) {
                                continue
                            }
                        }
                        offer.actionEntries.append(entry)
                    }
                }
            }
        }

        if decisions.isEmpty {
            let activeDeals = await activeDealsProvider(input, ocrText)
            let fallback = try await decide(
                input: input,
                activeDeals: activeDeals,
                scope: .automatic,
                settings: settings,
                overrideMode: activeMode,
                precomputedOCR: (ocrText: ocrText, qrCodes: detectedQRCodes)
            )
            return [fallback]
        }
        return decisions
    }

    private static func offerActionEntries(in envelope: OfferDecisionEnvelope) -> [ActionEntry] {
        switch envelope.decision {
        case .createNew(let offer): return offer.actionEntries
        case .mergeInto(_, _, let delta, let fallback): return delta.newActionEntries + fallback.actionEntries
        case .completeAndReward(_, _, _, let reward): return reward?.actionEntries ?? []
        case .progressUpdate, .reject: return []
        }
    }

    private static func mutatingOfferPayload(
        in envelope: OfferDecisionEnvelope,
        _ transform: (inout DealAnalysisResult) -> Void
    ) -> OfferDecisionEnvelope {
        var out = envelope
        switch out.decision {
        case .createNew(var offer):
            transform(&offer)
            out.decision = .createNew(offer: offer)
        case .mergeInto(let id, let alias, var delta, var fallback):
            transform(&fallback)
            delta.newActionEntries = fallback.actionEntries
            out.decision = .mergeInto(targetDealID: id, targetAlias: alias, delta: delta, fallbackOffer: fallback)
        case .completeAndReward(let id, let alias, let note, var reward):
            if var r = reward {
                transform(&r)
                reward = r
            }
            out.decision = .completeAndReward(targetDealID: id, targetAlias: alias, completionNote: note, newReward: reward)
        case .progressUpdate, .reject:
            break
        }
        return out
    }

    /// Runs unified state-machine decisions concurrently across zero-LLM deterministic segments while
    /// preserving exact 1-to-1 geometric QR/poster bindings (zero cross-offer QR bleed).
    private func decideDeterministicSegments(
        _ segments: [DeterministicOfferSegment],
        parentInput: DealAnalysisInput,
        parentOCRText: String,
        activeDealsProvider: @escaping @Sendable (DealAnalysisInput, String) async -> [ActiveDealContextCard],
        settings: AppSettings,
        activeMode: AIEngineMode
    ) async -> [OfferDecisionEnvelope] {
        var ordered = Array<OfferDecisionEnvelope?>(repeating: nil, count: segments.count)
        let concurrency = (activeMode == .cloudAPI)
            ? max(1, min(segments.count, settings.clampedCloudConcurrency))
            : 1

        func processSegment(_ seg: DeterministicOfferSegment) async -> OfferDecisionEnvelope? {
            let segInput = DealAnalysisInput(
                sender: parentInput.sender,
                text: seg.text,
                imageURLs: [],
                receivedAt: parentInput.receivedAt,
                sourceKind: parentInput.sourceKind,
                channelProfile: parentInput.channelProfile,
                sourceMessageID: parentInput.sourceMessageID,
                userHint: parentInput.userHint,
                feedbackExamples: parentInput.feedbackExamples
            )
            do {
                let activeDeals = await activeDealsProvider(segInput, "")
                let env = try await self.decide(
                    input: segInput,
                    activeDeals: activeDeals,
                    scope: .automatic,
                    settings: settings,
                    overrideMode: activeMode,
                    precomputedOCR: (ocrText: "", qrCodes: seg.boundQRCodes)
                )
                if case .reject = env.decision { return nil }
                return Self.mutatingOfferPayload(in: env) { res in
                    if res.ocrText.isEmpty && !parentOCRText.isEmpty {
                        res.ocrText = parentOCRText
                    }
                    var coveredPaths = Set(res.actionEntries.compactMap(\.imagePath))
                    for qr in seg.boundQRCodes {
                        let normQR = GroundedMessageFacts.normalizeURL(qr.payload)
                        let alreadyPresent = res.actionEntries.contains {
                            $0.kind == .qrCode && GroundedMessageFacts.normalizeURL($0.value) == normQR
                        }
                        if !alreadyPresent {
                            res.actionEntries.append(ActionEntry(
                                kind: .qrCode,
                                label: "海报二维码",
                                value: qr.payload,
                                isShortURL: DeduplicationService.isShortURL(qr.payload),
                                verifiedInSource: true,
                                imagePath: qr.imagePath
                            ))
                        }
                        coveredPaths.insert(qr.imagePath)
                    }
                    for path in seg.sourceImagePaths where !coveredPaths.contains(path) {
                        res.actionEntries.append(ActionEntry(
                            kind: .qrCode,
                            label: "活动海报 / 扫码图",
                            value: "",
                            isShortURL: false,
                            verifiedInSource: true,
                            imagePath: path
                        ))
                        coveredPaths.insert(path)
                    }
                }
            } catch {
                return nil
            }
        }

        if concurrency > 1 {
            await withTaskGroup(of: (Int, OfferDecisionEnvelope?).self) { group in
                var nextIdx = 0
                func enqueue() {
                    guard nextIdx < segments.count else { return }
                    let idx = nextIdx
                    let seg = segments[idx]
                    nextIdx += 1
                    group.addTask {
                        (idx, await processSegment(seg))
                    }
                }
                for _ in 0..<concurrency { enqueue() }
                for await (idx, env) in group {
                    ordered[idx] = env
                    enqueue()
                }
            }
        } else {
            for (idx, seg) in segments.enumerated() {
                ordered[idx] = await processSegment(seg)
            }
        }
        return ordered.compactMap { $0 }
    }

    // MARK: - Multi-Offer Split Gate & Helpers

    public static func shouldAttemptOfferSplit(input: DealAnalysisInput, ocrText: String) -> Bool {
        let trimmedText = input.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedOCR = ocrText.trimmingCharacters(in: .whitespacesAndNewlines)
        let combined = [trimmedText, trimmedOCR].filter { !$0.isEmpty }.joined(separator: "\n")
        guard combined.count >= 24 else { return false }

        if input.imageURLs.count >= 2 || (!input.imageURLs.isEmpty && trimmedOCR.count >= 80) {
            return true
        }

        let grounding = IssuerRegistry.extractGroundingHints(sender: input.sender, text: trimmedText, ocrText: trimmedOCR)
        if grounding.extractedURLs.count >= 2 {
            return true
        }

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

        if combined.count >= 90 {
            let offerBodyBeforeRules = Self.stripTrailingFinePrintRulesSection(from: combined)
            let listCuePattern = #"(?:^|\n)\s*(?:[1-9][\.、\)）]|[①②③④⑤]|✅|🔥|🎁)"#
            if offerBodyBeforeRules.count >= 60,
               let regex = try? NSRegularExpression(pattern: listCuePattern),
               regex.numberOfMatches(in: offerBodyBeforeRules, range: NSRange(offerBodyBeforeRules.startIndex..<offerBodyBeforeRules.endIndex, in: offerBodyBeforeRules)) >= 2 {
                return true
            }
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

    public static func stripTrailingFinePrintRulesSection(from text: String) -> String {
        let pattern = #"(?:^|\n)\s*[♦◆•·\*📌💡⚠️📝\-]*\s*(?:(?:温馨|重要|特别|活动)?提示|注意事项|注意|(?:活动|使用|参与)?规则|(?:活动|使用)?说明|活动细则|(?:参与|领取|操作)步骤)\s*[:：]"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..<text.endIndex, in: text)),
              let range = Range(match.range, in: text) else {
            return text
        }
        return String(text[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func backfillSingleParentURLIfNeeded(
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
        let promptBody = OfferPromptBuilder.buildPromptBody(
            input: input,
            ocrText: ocrText,
            maxOCRChars: activeMode == .appleOnDevice ? 2400 : 6000,
            facts: facts
        )

        func formatUniqueCards(_ cards: [(issuer: String, title: String, details: String)]) -> [String] {
            var keptNormTitles: [String] = []
            var formatted: [String] = []
            let sortedCards = cards.sorted { $0.title.count > $1.title.count }
            for card in sortedCards {
                let title = card.title.trimmingCharacters(in: .whitespacesAndNewlines)
                let issuer = card.issuer.trimmingCharacters(in: .whitespacesAndNewlines)
                let details = card.details.trimmingCharacters(in: .whitespacesAndNewlines)
                guard title.count >= 4 else { continue }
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
            let result = try await backend(for: activeMode).splitOffers(
                promptBody: promptBody,
                imageURLs: input.imageURLs,
                splitInstructions: splitInstructions,
                settings: settings
            )
            if !result.cards.isEmpty {
                return formatUniqueCards(result.cards)
            }
            return result.fallbackSegments
        } catch {
            return []
        }
    }

    // MARK: - Progress Arithmetic & Mileage Snapshot

    /// Deterministic post-processor resolving percentage-only progress (e.g. `已完成 65%` against target `10000` -> `6500`)
    /// and remaining-only gap progress (e.g. `还差 2400 元` against target `8000` -> `5600`) when small models
    /// omit or copy raw percentage integers instead of performing arithmetic.
    public static func reconcileProgressArithmetic(
        parsed: ProgressUpdateResult,
        sourceText: String,
        effectiveTarget: Double?
    ) -> ProgressUpdateResult {
        guard let target = effectiveTarget, target > 0 else { return parsed }
        var out = parsed
        let nsRange = NSRange(sourceText.startIndex..<sourceText.endIndex, in: sourceText)

        // 1. Explicit percentage completion (e.g. "已完成 65%", "进度 65%", "达成率 80%").
        if let pctRegex = try? NSRegularExpression(pattern: #"(?:已完成|当前进度|进度|达成率|达标率)[^\d%\n]{0,8}(\d+(?:\.\d+)?)\s*%"#),
           let match = pctRegex.firstMatch(in: sourceText, range: nsRange),
           let pctRange = Range(match.range(at: 1), in: sourceText),
           let pct = Double(sourceText[pctRange]),
           pct > 0, pct <= 100 {
            let looksLikeRawPercentCopied = out.currentValue.map { cur in
                target >= 200 && abs(cur - pct) < 0.01
            } ?? false
            if out.currentValue == nil || looksLikeRawPercentCopied {
                let computed = (target * pct / 100.0)
                out.currentValue = abs(computed - computed.rounded()) < 0.01 ? computed.rounded() : computed
                if pct >= 100 { out.isCompleted = true }
                return out
            }
        }

        // 2. Explicit completed figure fallback when LLM omitted currentValue despite explicit phrasing
        //    (e.g. "本月已累计消费12500元", "当前已完成4笔").
        if out.currentValue == nil,
           let completedRegex = try? NSRegularExpression(
               pattern: #"(?:已累计(?:合格)?(?:消费|刷卡|乘机|里程)?|当前累计(?:消费)?|已消费|已完成|已刷|已飞|实飞(?:有效航段)?|已累积(?:合格里程)?)\s*(?:¥|￥|人民币|\$)?\s*(\d[\d,]*(?:\.\d+)?)\s*(万|千)?"#
           ),
           let match = completedRegex.firstMatch(in: sourceText, range: nsRange),
           let numRange = Range(match.range(at: 1), in: sourceText),
           var completedVal = Double(sourceText[numRange].replacingOccurrences(of: ",", with: "")) {
            if let mulRange = Range(match.range(at: 2), in: sourceText) {
                switch sourceText[mulRange] {
                case "万": completedVal *= 10_000
                case "千": completedVal *= 1_000
                default: break
                }
            }
            out.currentValue = completedVal
            if completedVal >= target { out.isCompleted = true }
            return out
        }

        // 3. Remaining-gap-only phrasing (e.g. "距离达标还差 2400 元", "再消费 2 笔即可达标") when no completed figure was extracted.
        let explicitCompletedPattern = #"(?:已累计|当前累计|已消费|已完成|已刷|已飞|实飞|已累积)[^\d\n]{0,12}\d"#
        let hasExplicitCompletedFigure = sourceText.range(of: explicitCompletedPattern, options: .regularExpression) != nil
        if out.currentValue == nil && !hasExplicitCompletedFigure {
            if let gapRegex = try? NSRegularExpression(
                pattern: #"(?:还差|仅差|尚差|距离[^\n]{0,14}(?:还|仅|尚)?差|再(?:消费|刷|飞|乘机|完成)[^\d\n]{0,6})\s*(?:¥|￥|人民币|\$)?\s*(\d[\d,]*(?:\.\d+)?)\s*(万|千)?"#
            ),
               let match = gapRegex.firstMatch(in: sourceText, range: nsRange),
               let numRange = Range(match.range(at: 1), in: sourceText),
               var gap = Double(sourceText[numRange].replacingOccurrences(of: ",", with: "")) {
                if let mulRange = Range(match.range(at: 2), in: sourceText) {
                    switch sourceText[mulRange] {
                    case "万": gap *= 10_000
                    case "千": gap *= 1_000
                    default: break
                    }
                }
                if gap > 0 && gap <= target {
                    let computed = target - gap
                    out.currentValue = abs(computed - computed.rounded()) < 0.01 ? computed.rounded() : computed
                }
            }
        }
        return out
    }

    public func analyzeMileageSnapshot(
        account: MileageAccount,
        text: String,
        interceptedJSONBlobs: [String] = [],
        imageURLs: [URL] = [],
        settings: AppSettings
    ) async -> ParsedMileageSnapshot {
        let ocrText = await VisionOCRService.recognizeText(from: imageURLs)
        let combinedParts = [text, ocrText] + interceptedJSONBlobs
        let combinedText = combinedParts
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n\n")

        let deterministic = AirlineMileageSMSExtractor.parseTextSnapshot(
            combinedText,
            interceptedJSONBlobs: interceptedJSONBlobs,
            defaultIssuer: account.issuerName
        )

        if deterministic.availableBalance != nil &&
            deterministic.qualifyingSegments != nil &&
            !deterministic.expiringBatches.isEmpty {
            return deterministic
        }

        guard !combinedText.isEmpty || !imageURLs.isEmpty else {
            return deterministic
        }

        let activeMode = resolveActiveMode(settings: settings, overrideMode: nil, hasImages: !imageURLs.isEmpty)
        return await backend(for: activeMode).analyzeMileageSnapshot(
            account: account,
            combinedText: combinedText,
            imageURLs: imageURLs,
            deterministic: deterministic,
            settings: settings
        )
    }
}
