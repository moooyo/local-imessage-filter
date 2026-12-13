import Foundation
import FoundationModels

extension AIAnalyzerService {
    // MARK: - On-Device Apple AI Triage

    /// Dense batch Stage-1 triage for on-device Apple AI historical backfills.
    /// Automatically falls back to single-item triage if a batch triggers safety guardrails or omits any index.
    public func triageChunkWithAppleOnDevice(
        texts: [String],
        settings: AppSettings
    ) async -> [Result<Bool, Error>] {
        await triageChunkWithAppleOnDevice(
            items: texts.map { (sender: "", text: $0) },
            settings: settings
        )
    }

    /// Sender-aware dense batch Stage-1 triage for on-device Apple AI preserving official bank shortcodes
    /// and fencing each message in `<msg id="N">...</msg>` tags so internal newlines cannot corrupt indexing.
    public func triageChunkWithAppleOnDevice(
        items: [(sender: String, text: String)],
        settings: AppSettings
    ) async -> [Result<Bool, Error>] {
        await triageChunkWithAppleOnDeviceDiagnostics(items: items, settings: settings).results
    }

    /// Sender-aware dense batch Stage-1 triage returning per-chunk fallback diagnostics for evaluation telemetry.
    public func triageChunkWithAppleOnDeviceDiagnostics(
        items: [(sender: String, text: String)],
        settings: AppSettings
    ) async -> TriageChunkOutcome {
        guard !items.isEmpty else { return TriageChunkOutcome(results: []) }

        // Deterministic pre-filter: pure transaction/balance alerts skip Stage-1 LLM calls entirely.
        var finalResults: [Result<Bool, Error>?] = Array(repeating: nil, count: items.count)
        var llmIndices: [Int] = []
        var llmItems: [(sender: String, text: String)] = []
        for (idx, item) in items.enumerated() {
            if Self.isPureTransactionNotification(sender: item.sender, text: item.text) {
                finalResults[idx] = .success(false)
            } else {
                llmIndices.append(idx)
                llmItems.append(item)
            }
        }
        if llmItems.isEmpty {
            return TriageChunkOutcome(results: finalResults.map { $0 ?? .success(false) })
        }

        let model = SystemLanguageModel(useCase: .general, guardrails: .permissiveContentTransformations)
        guard model.isAvailable else {
            let err = NSError(domain: "DealRadar.AI", code: 503, userInfo: [
                NSLocalizedDescriptionKey: "本机 Apple AI 当前不可用，请在系统设置中开启或切换至云端 AI API"
            ])
            for idx in llmIndices { finalResults[idx] = .failure(err) }
            return TriageChunkOutcome(results: finalResults.map { $0 ?? .failure(err) })
        }

        if llmItems.count == 1 {
            let singleBody = Self.formatFencedBatchMessages(llmItems)
            finalResults[llmIndices[0]] = await singleTriageWithAppleOnDevice(text: singleBody, model: model, settings: settings)
            return TriageChunkOutcome(results: finalResults.map { $0 ?? .success(false) })
        }

        let triageInstructions = buildTriageInstructions(settings: settings)
            + "\n逐条输出 `<msg id=\"1\">` 到 `<msg id=\"\(llmItems.count)\">` 每条短信的判定结果，不得遗漏任何编号。"
        let prompt = Self.formatFencedBatchMessages(llmItems)

        do {
            let session = LanguageModelSession(model: model, instructions: triageInstructions)
            let options = GenerationOptions(samplingMode: .greedy, maximumResponseTokens: max(96, llmItems.count * 32))
            let response = try await session.respond(to: prompt, generating: AFMDenseBatchTriage.self, options: options)

            var mapped: [Int: Bool] = [:]
            for item in response.content.items where item.id >= 1 && item.id <= llmItems.count {
                mapped[item.id] = item.isDeal
            }

            var fallbackItems = 0
            for (pos, origIdx) in llmIndices.enumerated() {
                if let verdict = mapped[pos + 1] {
                    finalResults[origIdx] = .success(verdict)
                } else {
                    fallbackItems += 1
                    let singleBody = Self.formatFencedBatchMessages([llmItems[pos]])
                    finalResults[origIdx] = await singleTriageWithAppleOnDevice(text: singleBody, model: model, settings: settings)
                }
            }
            return TriageChunkOutcome(
                results: finalResults.map { $0 ?? .success(false) },
                batchDidFallback: fallbackItems > 0,
                fallbackItemCount: fallbackItems
            )
        } catch {
            // Safety guardrail or transient error on one message in the batch: isolate by falling back per item.
            for (pos, origIdx) in llmIndices.enumerated() {
                let singleBody = Self.formatFencedBatchMessages([llmItems[pos]])
                finalResults[origIdx] = await singleTriageWithAppleOnDevice(text: singleBody, model: model, settings: settings)
            }
            return TriageChunkOutcome(
                results: finalResults.map { $0 ?? .success(false) },
                batchDidFallback: true,
                fallbackItemCount: llmItems.count
            )
        }
    }

    private func singleTriageWithAppleOnDevice(
        text: String,
        model: SystemLanguageModel,
        settings: AppSettings
    ) async -> Result<Bool, Error> {
        let triageInstructions = buildTriageInstructions(settings: settings)
        let options = GenerationOptions(samplingMode: .greedy, maximumResponseTokens: 16)
        do {
            let res: AFMTriageResult = try await respondWithGuardrailFallback(
                model: model,
                instructions: triageInstructions,
                promptBody: text,
                imageURLs: [],
                generating: AFMTriageResult.self,
                options: options
            )
            return .success(res.isDeal)
        } catch {
            return .failure(error)
        }
    }

    // MARK: - On-Device Apple AI (Two-Stage Fast Triage -> Full Extraction)

    func analyzeWithAppleOnDevice(
        input: DealAnalysisInput,
        ocrText: String,
        detectedQRCodes: [DetectedQRCode],
        facts: GroundedMessageFacts? = nil,
        instructions: String,
        settings: AppSettings,
        skipStage1Triage: Bool = false
    ) async throws -> DealAnalysisResult {
        let model = SystemLanguageModel(useCase: .general, guardrails: .permissiveContentTransformations)
        guard model.isAvailable else {
            throw NSError(domain: "DealRadar.AI", code: 503, userInfo: [
                NSLocalizedDescriptionKey: "本机 Apple AI 当前不可用，请在系统设置中开启或切换至云端 AI API"
            ])
        }

        let providerLabel: String
        if #available(macOS 27.0, iOS 27.0, *) {
            providerLabel = "本机 Apple AI (\(model.variant.displayName))"
        } else {
            providerLabel = "本机 Apple AI"
        }

        let resolvedFacts = facts ?? GroundedMessageFacts.extract(
            input: input,
            ocrText: ocrText,
            detectedQRCodes: detectedQRCodes
        )
        let promptBody = buildPromptBody(input: input, ocrText: resolvedFacts.ocrWithQR, maxOCRChars: 2400, facts: resolvedFacts)

        // Stage 1: Ultra-fast Bool-only AI triage for single real-time text messages (~250ms).
        if !skipStage1Triage && input.imageURLs.isEmpty && (input.userHint?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true) {
            let triageInstructions = buildTriageInstructions(settings: settings)
            let fastOptions = GenerationOptions(samplingMode: .greedy, maximumResponseTokens: 16)
            let triage: AFMTriageResult = try await respondWithGuardrailFallback(
                model: model,
                instructions: triageInstructions,
                promptBody: promptBody,
                imageURLs: [],
                generating: AFMTriageResult.self,
                options: fastOptions
            )

            if !triage.isDeal {
                return DealAnalysisResult(
                    isDeal: false,
                    offerKind: .reward,
                    campaignDetails: nil,
                    isCompletionNotice: false,
                    completedCampaignHint: "",
                    confidence: 0.0,
                    reason: "快筛判定为非目标优惠",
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
                    ocrText: ocrText,
                    providerName: providerLabel
                )
            }
        }

        // Stage 2A: Focused, strongly-typed `@Generable enum` intent, issuer, domain, & offerKind classification.
        // Uses a concise classification-only instruction set so the 3B on-device model accurately rejects hard negatives
        // without drowning in extraction rules, and short-circuits immediately on non-actionable messages.
        let intentInstructions = buildIntentClassificationInstructions(
            settings: settings,
            userHint: input.userHint,
            feedbackExamples: input.feedbackExamples
        )
        let routeOptions = GenerationOptions(samplingMode: .greedy, maximumResponseTokens: 180)
        let routed: AFMIntentAndKind = try await respondWithGuardrailFallback(
            model: model,
            instructions: intentInstructions,
            promptBody: promptBody,
            imageURLs: input.imageURLs,
            generating: AFMIntentAndKind.self,
            options: routeOptions
        )

        let routedIsDeal = routed.intent.isActionable && routed.domain != .none
        if !routedIsDeal {
            return finalizeResult(
                isDeal: false,
                offerKindRaw: routed.offerKind.offerKindRaw,
                recurrenceRaw: "",
                recurrenceNote: "",
                progressUnitRaw: "",
                targetValue: 0,
                tiersSummary: [],
                rewardDescription: "",
                payoutTiming: "",
                isCompletionNotice: false,
                completedCampaignHint: "",
                confidence: routed.confidence,
                reason: routed.reason,
                domainRaw: routed.domain.domainRaw,
                issuerRaw: routed.issuerName,
                title: "",
                benefitSummary: "",
                conditions: [],
                startTimeRaw: "",
                expireTimeRaw: "",
                rawTimeText: "",
                codes: [],
                links: [],
                participationGuide: "",
                detectedQRCodes: detectedQRCodes,
                input: input,
                ocrText: ocrText,
                settings: settings,
                providerName: providerLabel,
                precomputedFacts: resolvedFacts
            )
        }

        // Stage 2B: Extract structured fields for confirmed deals using a focused, schema-specific extraction prompt
        // derived from `OfferPolicySpec` (carrying Stage-2A's locked issuer/domain/offerKind instead of repeating
        // ~1,800 chars of negative-rejection rules, cutting prefill latency and saving 8K on-device context).
        let resolvedKind = OfferKind.fromModelOutput(routed.offerKind.offerKindRaw)
        let lockedDomain = DealDomain.fromModelOutput(routed.domain.domainRaw) ?? .bank
        let stage2BInstructions = OfferPolicySpec.buildOnDeviceStage2BInstructions(
            offerKind: resolvedKind,
            lockedIssuer: routed.issuerName.isEmpty ? "目标机构" : routed.issuerName,
            lockedDomain: lockedDomain,
            anchorDate: input.receivedAt,
            userHint: input.userHint
        )
        if resolvedKind == .campaign {
            let campaignOptions = GenerationOptions(samplingMode: .greedy, maximumResponseTokens: 768)
            let details: AFMCampaignExtraction = try await respondWithGuardrailFallback(
                model: model,
                instructions: stage2BInstructions,
                promptBody: promptBody,
                imageURLs: input.imageURLs,
                generating: AFMCampaignExtraction.self,
                options: campaignOptions
            )
            let restoredLinks = Self.restoreMaskedURLs(details.links, from: promptBody)

            return finalizeResult(
                isDeal: true,
                offerKindRaw: "campaign",
                recurrenceRaw: details.recurrence.recurrenceRaw,
                recurrenceNote: details.recurrenceNote,
                progressUnitRaw: details.progressUnit.progressUnitRaw,
                targetValue: details.targetValue,
                tiersSummary: details.tiersSummary,
                rewardDescription: details.rewardDescription,
                payoutTiming: details.payoutTiming,
                isCompletionNotice: false,
                completedCampaignHint: "",
                confidence: routed.confidence,
                reason: routed.reason,
                domainRaw: routed.domain.domainRaw,
                issuerRaw: routed.issuerName,
                title: details.title,
                benefitSummary: details.benefitSummary,
                conditions: details.conditions,
                startTimeRaw: details.startTime,
                expireTimeRaw: details.expireTime,
                rawTimeText: details.rawTimeText,
                codes: details.codesAndPassphrases,
                links: restoredLinks,
                participationGuide: details.participationGuide,
                detectedQRCodes: detectedQRCodes,
                input: input,
                ocrText: ocrText,
                settings: settings,
                providerName: providerLabel,
                precomputedFacts: resolvedFacts
            )
        } else {
            let rewardOptions = GenerationOptions(samplingMode: .greedy, maximumResponseTokens: 640)
            let details: AFMRewardExtraction = try await respondWithGuardrailFallback(
                model: model,
                instructions: stage2BInstructions,
                promptBody: promptBody,
                imageURLs: input.imageURLs,
                generating: AFMRewardExtraction.self,
                options: rewardOptions
            )
            let restoredLinks = Self.restoreMaskedURLs(details.links, from: promptBody)

            return finalizeResult(
                isDeal: true,
                offerKindRaw: "reward",
                recurrenceRaw: "",
                recurrenceNote: "",
                progressUnitRaw: "",
                targetValue: 0,
                tiersSummary: [],
                rewardDescription: "",
                payoutTiming: "",
                isCompletionNotice: details.isCompletionNotice,
                completedCampaignHint: details.completedCampaignHint,
                confidence: routed.confidence,
                reason: routed.reason,
                domainRaw: routed.domain.domainRaw,
                issuerRaw: routed.issuerName,
                title: details.title,
                benefitSummary: details.benefitSummary,
                conditions: details.conditions,
                startTimeRaw: details.startTime,
                expireTimeRaw: details.expireTime,
                rawTimeText: details.rawTimeText,
                codes: details.codesAndPassphrases,
                links: restoredLinks,
                participationGuide: details.participationGuide,
                detectedQRCodes: detectedQRCodes,
                input: input,
                ocrText: ocrText,
                settings: settings,
                providerName: providerLabel,
                precomputedFacts: resolvedFacts
            )
        }
    }

    /// Executes an Apple FoundationModels guided-generation call with deterministic guardrail & transient-decoding
    /// recovery:
    /// 1. Benign bank URLs / `尾号xxxx` that trigger a false-positive safety refusal are masked to `[URL_N]` / `信用卡`.
    /// 2. Multimodal image attachments that trigger Apple's vision guardrail automatically fall back to pure masked
    ///    text + local Vision OCR & decoded QR URLs (already embedded in `promptBody`).
    /// 3. Transient guided-decoding boundary errors retry once with extra response-token headroom.
    private func respondWithGuardrailFallback<T: Generable>(
        model: SystemLanguageModel,
        instructions: String,
        promptBody: String,
        imageURLs: [URL],
        generating type: T.Type,
        options: GenerationOptions
    ) async throws -> T {
        let visionCapableImages: Bool = {
            if #available(macOS 27.0, iOS 27.0, *), model.capabilities.contains(.vision), !imageURLs.isEmpty {
                return true
            }
            return false
        }()

        return try await Self.executeWithGuardrailFallback(
            promptBody: promptBody,
            hasVisionAttachments: visionCapableImages
        ) { body, includeImages, expandTokens in
            let effectiveOptions: GenerationOptions = expandTokens
                ? GenerationOptions(
                    samplingMode: .greedy,
                    maximumResponseTokens: (options.maximumResponseTokens ?? 256) + 128
                )
                : options
            let session = LanguageModelSession(model: model, instructions: instructions)
            if includeImages, #available(macOS 27.0, iOS 27.0, *), model.capabilities.contains(.vision), !imageURLs.isEmpty {
                let images = Array(imageURLs.prefix(3))
                return try await session.respond(generating: type, options: effectiveOptions) {
                    body
                    for imageURL in images {
                        Attachment(imageURL: imageURL)
                    }
                }.content
            } else {
                return try await session.respond(to: body, generating: type, options: effectiveOptions).content
            }
        }
    }

    static func executeWithGuardrailFallback<T>(
        promptBody: String,
        hasVisionAttachments: Bool,
        attempt: (_ body: String, _ includeImages: Bool, _ expandTokens: Bool) async throws -> T
    ) async throws -> T {
        do {
            return try await attempt(promptBody, hasVisionAttachments, false)
        } catch {
            if Self.isGuardrailError(error) {
                let sanitized = Self.maskSensitiveTokensForGuardrailRetry(promptBody)
                if hasVisionAttachments {
                    if sanitized != promptBody {
                        do {
                            return try await attempt(sanitized, true, false)
                        } catch let secondError where Self.isGuardrailError(secondError) {
                            return try await attempt(sanitized, false, false)
                        }
                    }
                    // No maskable text tokens changed; the image attachment itself tripped the vision guardrail.
                    // Fall back to pure text + local Vision OCR/QR payloads.
                    return try await attempt(sanitized, false, false)
                }
                return try await attempt(sanitized, false, false)
            }
            if Self.isTransientDecodingError(error) {
                return try await attempt(promptBody, hasVisionAttachments, true)
            }
            throw error
        }
    }

    private static func isGuardrailError(_ error: Error) -> Bool {
        if case LanguageModelSession.GenerationError.guardrailViolation = error {
            return true
        }
        let desc = error.localizedDescription.lowercased()
        return desc.contains("unsafe") || desc.contains("guardrail")
    }

    private static func isTransientDecodingError(_ error: Error) -> Bool {
        if case LanguageModelSession.GenerationError.decodingFailure = error {
            return true
        }
        return error.localizedDescription.lowercased().contains("failed to parse generated content")
    }

    /// Masks URLs (`[URL_1]`, `[URL_2]`, ...) and card last-4 patterns so benign bank SMS links do not trigger
    /// false-positive on-device safety refusals.
    static func maskSensitiveTokensForGuardrailRetry(_ text: String) -> String {
        var result = text
        let urls = extractOrderedURLs(from: text)
        for (idx, url) in urls.enumerated() {
            result = result.replacingOccurrences(of: url, with: "[URL_\(idx + 1)]")
        }
        if let regex = try? NSRegularExpression(pattern: #"尾号\s*\d{4}"#) {
            let range = NSRange(result.startIndex..<result.endIndex, in: result)
            result = regex.stringByReplacingMatches(in: result, range: range, withTemplate: "信用卡")
        }
        return result
    }

    private static func extractOrderedURLs(from text: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: #"https?://[A-Za-z0-9\-._~:/?#\[\]@!$&'*+,;=%]+"#) else {
            return []
        }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        var urls: [String] = []
        for match in regex.matches(in: text, range: range) {
            if let r = Range(match.range, in: text) {
                let cleaned = String(text[r]).trimmingCharacters(in: CharacterSet(charactersIn: ".,;:!?，。；：！？"))
                if !cleaned.isEmpty && !urls.contains(cleaned) {
                    urls.append(cleaned)
                }
            }
        }
        return urls
    }

    static func restoreMaskedURLs(_ extractedLinks: [String], from originalPromptBody: String) -> [String] {
        let originals = extractOrderedURLs(from: originalPromptBody)
        guard !originals.isEmpty else { return extractedLinks }
        return extractedLinks.map { link in
            let trimmed = link.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.hasPrefix("[URL_"), trimmed.hasSuffix("]") {
                let inner = trimmed.dropFirst(5).dropLast(1)
                if let idx = Int(inner), idx >= 1, idx <= originals.count {
                    return originals[idx - 1]
                }
            }
            return link
        }
    }

    /// Restores any inline `[URL_N]` placeholders inside free-text fields (e.g. split offer `details`)
    /// after a guardrail-masked retry so downstream single-offer extraction sees the original URLs.
    static func restoreMaskedURLsInText(_ text: String, from originalPromptBody: String) -> String {
        let originals = extractOrderedURLs(from: originalPromptBody)
        guard !originals.isEmpty, text.contains("[URL_") else { return text }
        var restored = text
        for (idx, url) in originals.enumerated() {
            restored = restored.replacingOccurrences(of: "[URL_\(idx + 1)]", with: url)
        }
        return restored
    }

    // MARK: - Multi-Offer Splitting, Duplicate Judge & Progress Extraction (Apple AI)

    func splitOffersWithAppleOnDevice(
        promptBody: String,
        imageURLs: [URL],
        splitInstructions: String
    ) async throws -> [(issuer: String, title: String, details: String)] {
        let model = SystemLanguageModel(useCase: .general, guardrails: .permissiveContentTransformations)
        guard model.isAvailable else { return [] }
        let options = GenerationOptions(samplingMode: .greedy, maximumResponseTokens: 640)
        let split: AFMOfferSplit = try await respondWithGuardrailFallback(
            model: model,
            instructions: splitInstructions,
            promptBody: promptBody,
            imageURLs: Array(imageURLs.prefix(1)),
            generating: AFMOfferSplit.self,
            options: options
        )
        return split.cards.map {
            (
                $0.issuerName,
                Self.restoreMaskedURLsInText($0.title, from: promptBody),
                Self.restoreMaskedURLsInText($0.details, from: promptBody)
            )
        }
    }

    func splitOffersWithApplePCC(
        promptBody: String,
        imageURLs: [URL],
        splitInstructions: String
    ) async throws -> [(issuer: String, title: String, details: String)] {
        guard #available(macOS 27.0, iOS 27.0, *) else { return [] }
        let pcc = PrivateCloudComputeLanguageModel()
        guard pcc.isAvailable else { return [] }
        let session = LanguageModelSession(model: pcc, instructions: splitInstructions)
        let cards: [AFMOfferCard]
        if let firstImage = imageURLs.first {
            let resp = try await session.respond(generating: AFMOfferSplit.self) {
                promptBody
                Attachment(imageURL: firstImage)
            }
            cards = resp.content.cards
        } else {
            let resp = try await session.respond(to: promptBody, generating: AFMOfferSplit.self)
            cards = resp.content.cards
        }
        return cards.map { ($0.issuerName, $0.title, $0.details) }
    }

    func judgeSameOfferWithAppleOnDevice(
        instructions: String,
        prompt: String
    ) async throws -> Bool {
        let model = SystemLanguageModel(useCase: .general, guardrails: .permissiveContentTransformations)
        guard model.isAvailable else { return false }
        let options = GenerationOptions(samplingMode: .greedy, maximumResponseTokens: 24)
        let verdict: AFMDuplicateVerdict = try await respondWithGuardrailFallback(
            model: model,
            instructions: instructions,
            promptBody: prompt,
            imageURLs: [],
            generating: AFMDuplicateVerdict.self,
            options: options
        )
        return verdict.isSameOffer
    }

    func analyzeProgressWithAppleOnDevice(
        instructions: String,
        promptBody: String,
        imageURLs: [URL],
        ocrText: String
    ) async throws -> ProgressUpdateResult {
        let model = SystemLanguageModel(useCase: .general, guardrails: .permissiveContentTransformations)
        guard model.isAvailable else {
            throw NSError(domain: "DealRadar.AI", code: 503, userInfo: [NSLocalizedDescriptionKey: "本机 Apple AI 当前不可用"])
        }
        let options = GenerationOptions(samplingMode: .greedy, maximumResponseTokens: 160)
        let extracted: AFMProgressExtraction = try await respondWithGuardrailFallback(
            model: model,
            instructions: instructions,
            promptBody: promptBody,
            imageURLs: Array(imageURLs.prefix(1)),
            generating: AFMProgressExtraction.self,
            options: options
        )
        return ProgressUpdateResult(
            currentValue: extracted.currentValue >= 0 ? extracted.currentValue : nil,
            targetValue: extracted.targetValue > 0 ? extracted.targetValue : nil,
            isCompleted: extracted.isCompleted,
            summaryNote: extracted.summaryNote.trimmingCharacters(in: .whitespacesAndNewlines),
            ocrText: ocrText
        )
    }

    // MARK: - Apple Private Cloud Compute (macOS 27+)

    func analyzeWithApplePCC(
        input: DealAnalysisInput,
        ocrText: String,
        detectedQRCodes: [DetectedQRCode],
        facts: GroundedMessageFacts? = nil,
        instructions: String,
        settings: AppSettings
    ) async throws -> DealAnalysisResult {
        guard #available(macOS 27.0, iOS 27.0, *) else {
            throw NSError(domain: "DealRadar.AI", code: 501, userInfo: [
                NSLocalizedDescriptionKey: "Apple 私有云计算需要 macOS 27 或更高版本"
            ])
        }
        let pcc = PrivateCloudComputeLanguageModel()
        guard pcc.isAvailable else {
            throw NSError(domain: "DealRadar.AI", code: 503, userInfo: [
                NSLocalizedDescriptionKey: "Apple 私有云计算当前不可用（请检查网络连接或系统状态）"
            ])
        }

        let resolvedFacts = facts ?? GroundedMessageFacts.extract(
            input: input,
            ocrText: ocrText,
            detectedQRCodes: detectedQRCodes
        )
        let promptBody = buildPromptBody(input: input, ocrText: resolvedFacts.ocrWithQR, facts: resolvedFacts)
        let session = LanguageModelSession(model: pcc, instructions: instructions)
        let pccOptions = GenerationOptions(samplingMode: .greedy)
        let extracted: AFMDealExtraction
        if !input.imageURLs.isEmpty {
            let images = Array(input.imageURLs.prefix(3))
            let response = try await session.respond(generating: AFMDealExtraction.self, options: pccOptions) {
                promptBody
                for imageURL in images {
                    Attachment(imageURL: imageURL)
                }
            }
            extracted = response.content
        } else {
            let response = try await session.respond(to: promptBody, generating: AFMDealExtraction.self, options: pccOptions)
            extracted = response.content
        }

        let extractedIsDeal = extracted.intent.isActionable && extracted.domain != .none

        return finalizeResult(
            isDeal: extractedIsDeal,
            offerKindRaw: extracted.offerKind.offerKindRaw,
            recurrenceRaw: extracted.recurrence.recurrenceRaw,
            recurrenceNote: extracted.recurrenceNote,
            progressUnitRaw: extracted.progressUnit.progressUnitRaw,
            targetValue: extracted.targetValue,
            tiersSummary: extracted.tiersSummary,
            rewardDescription: extracted.rewardDescription,
            payoutTiming: extracted.payoutTiming,
            isCompletionNotice: extracted.isCompletionNotice,
            completedCampaignHint: extracted.completedCampaignHint,
            confidence: extracted.confidence,
            reason: extracted.reason,
            domainRaw: extracted.domain.domainRaw,
            issuerRaw: extracted.issuerName,
            title: extracted.title,
            benefitSummary: extracted.benefitSummary,
            conditions: extracted.conditions,
            startTimeRaw: extracted.startTime,
            expireTimeRaw: extracted.expireTime,
            rawTimeText: extracted.rawTimeText,
            codes: extracted.codesAndPassphrases,
            links: extracted.links,
            participationGuide: extracted.participationGuide,
            detectedQRCodes: detectedQRCodes,
            input: input,
            ocrText: ocrText,
            settings: settings,
            providerName: "Apple 私有云计算",
            precomputedFacts: resolvedFacts
        )
    }
}
