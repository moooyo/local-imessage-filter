import Foundation
import FoundationModels

/// On-device Apple FoundationModels inference backend (macOS 26+ / iOS 26+).
public struct AppleOnDeviceBackend: AIInferenceBackend {
    public let engineMode: AIEngineMode = .appleOnDevice

    public init() {}

    public func checkAvailability() -> AppleAIAvailabilityStatus {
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

    public func triageChunkDiagnostics(
        items: [(sender: String, text: String)],
        settings: AppSettings,
        recallExamples: [UserFeedbackExample] = [],
        channelProfile: ChannelProfile = .sms
    ) async -> TriageChunkOutcome {
        guard !items.isEmpty else { return TriageChunkOutcome(results: []) }

        var (finalResults, llmIndices, llmItems) = OfferGuardPredicates.partitionPureTransactionTriageItems(items)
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

        let recallTail = OfferPromptBuilder.formatTriageRecallCorrectionsBlock(recallExamples)
        if llmItems.count == 1 {
            let baseSingle = OfferPromptBuilder.formatFencedBatchMessages(llmItems)
            let singleBody = recallTail.isEmpty ? baseSingle : "\(baseSingle)\n\n\(recallTail)"
            finalResults[llmIndices[0]] = await singleTriage(text: singleBody, model: model, settings: settings, channelProfile: channelProfile)
            return TriageChunkOutcome(results: finalResults.map { $0 ?? .success(false) })
        }

        let triageInstructions = OfferPromptBuilder.buildTriageInstructions(settings: settings, channelProfile: channelProfile)
            + "\n逐条输出 `<msg id=\"1\">` 到 `<msg id=\"\(llmItems.count)\">` 每条消息的判定结果，不得遗漏任何编号。"
        let baseBatch = OfferPromptBuilder.formatFencedBatchMessages(llmItems)
        let prompt = recallTail.isEmpty ? baseBatch : "\(baseBatch)\n\n\(recallTail)"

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
                    let singleBody = OfferPromptBuilder.formatFencedBatchMessages([llmItems[pos]])
                    finalResults[origIdx] = await singleTriage(text: singleBody, model: model, settings: settings, channelProfile: channelProfile)
                }
            }
            return TriageChunkOutcome(
                results: finalResults.map { $0 ?? .success(false) },
                batchDidFallback: fallbackItems > 0,
                fallbackItemCount: fallbackItems
            )
        } catch {
            for (pos, origIdx) in llmIndices.enumerated() {
                let singleBody = OfferPromptBuilder.formatFencedBatchMessages([llmItems[pos]])
                finalResults[origIdx] = await singleTriage(text: singleBody, model: model, settings: settings, channelProfile: channelProfile)
            }
            return TriageChunkOutcome(
                results: finalResults.map { $0 ?? .success(false) },
                batchDidFallback: true,
                fallbackItemCount: llmItems.count
            )
        }
    }

    private func singleTriage(
        text: String,
        model: SystemLanguageModel,
        settings: AppSettings,
        channelProfile: ChannelProfile = .sms
    ) async -> Result<Bool, Error> {
        let triageInstructions = OfferPromptBuilder.buildTriageInstructions(settings: settings, channelProfile: channelProfile)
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

    public func analyzeSingle(
        input: DealAnalysisInput,
        ocrText: String,
        detectedQRCodes: [DetectedQRCode],
        facts: GroundedMessageFacts,
        settings: AppSettings,
        skipStage1Triage: Bool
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

        let promptBody = OfferPromptBuilder.buildPromptBody(
            input: input,
            ocrText: facts.ocrWithQR,
            maxOCRChars: 2400,
            facts: facts
        )

        // Stage 1: Ultra-fast Bool-only AI triage for single real-time text messages (~250ms).
        if !skipStage1Triage && input.imageURLs.isEmpty && (input.userHint?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true) {
            let triageInstructions = OfferPromptBuilder.buildTriageInstructions(settings: settings, channelProfile: input.channelProfile)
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

        // Stage 2A: Strongly-typed `@Generable enum` intent, issuer, domain, & offerKind classification.
        let intentInstructions = OfferPromptBuilder.buildIntentClassificationInstructions(
            settings: settings,
            userHint: input.userHint,
            feedbackExamples: input.feedbackExamples,
            channelProfile: input.channelProfile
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
            return OfferValidationPipeline.finalizeResult(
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
                precomputedFacts: facts,
                policy: .forEngineMode(.appleOnDevice)
            )
        }

        // Stage 2B: Focused schema-specific extraction carrying Stage-2A's locked issuer/domain/offerKind.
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

            return OfferValidationPipeline.finalizeResult(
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
                precomputedFacts: facts,
                policy: .forEngineMode(.appleOnDevice)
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

            return OfferValidationPipeline.finalizeResult(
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
                precomputedFacts: facts,
                policy: .forEngineMode(.appleOnDevice)
            )
        }
    }

    public func splitOffers(
        promptBody: String,
        imageURLs: [URL],
        splitInstructions: String,
        settings: AppSettings
    ) async throws -> (cards: [(issuer: String, title: String, details: String)], fallbackSegments: [String]) {
        let model = SystemLanguageModel(useCase: .general, guardrails: .permissiveContentTransformations)
        guard model.isAvailable else { return ([], []) }
        let options = GenerationOptions(samplingMode: .greedy, maximumResponseTokens: 640)
        let split: AFMOfferSplit = try await respondWithGuardrailFallback(
            model: model,
            instructions: splitInstructions,
            promptBody: promptBody,
            imageURLs: Array(imageURLs.prefix(1)),
            generating: AFMOfferSplit.self,
            options: options
        )
        let cards = split.cards.map {
            (
                $0.issuerName,
                Self.restoreMaskedURLsInText($0.title, from: promptBody),
                Self.restoreMaskedURLsInText($0.details, from: promptBody)
            )
        }
        return (cards, [])
    }

    public func judgeSameOffer(
        instructions: String,
        prompt: String,
        settings: AppSettings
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

    public func analyzeProgress(
        instructions: String,
        promptBody: String,
        imageURLs: [URL],
        ocrText: String,
        settings: AppSettings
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

    public func analyzeMileageSnapshot(
        account: MileageAccount,
        combinedText: String,
        imageURLs: [URL],
        deterministic: ParsedMileageSnapshot,
        settings: AppSettings
    ) async -> ParsedMileageSnapshot {
        guard !combinedText.isEmpty || !imageURLs.isEmpty else { return deterministic }
        let model = SystemLanguageModel(useCase: .general, guardrails: .permissiveContentTransformations)
        guard model.isAvailable else { return deterministic }

        let truncated = OfferPromptBuilder.truncateOCRText(combinedText, maxChars: 2400)
        let instructions = """
        你是航司里程账单解析器。只从用户提供的原文或截图中提取 \(account.issuerName)（\(account.programName)）的可用里程余额、当前已累计定级航段、定级里程、会员等级和即将到期里程批次。
        严禁编造数字；若某项未明确出现，数字填 -1、字符串填空、数组为空。
        """
        let prompt = truncated.isEmpty ? "请读取截图中的可用里程余额、定级航段、等级和到期里程。" : truncated
        let options = GenerationOptions(samplingMode: .greedy, maximumResponseTokens: 256)
        do {
            let parsed: GenerableMileageSnapshot = try await respondWithGuardrailFallback(
                model: model,
                instructions: instructions,
                promptBody: prompt,
                imageURLs: Array(imageURLs.prefix(1)),
                generating: GenerableMileageSnapshot.self,
                options: options
            )
            return MileageSnapshotAI.mergeMileageSnapshot(
                deterministic: deterministic,
                availableBalance: parsed.availableBalance >= 0 ? parsed.availableBalance : nil,
                qualifyingSegments: parsed.qualifyingSegments >= 0 ? parsed.qualifyingSegments : nil,
                qualifyingMiles: parsed.qualifyingMiles >= 0 ? parsed.qualifyingMiles : nil,
                tierName: parsed.tierName,
                expiringBatches: parsed.expiringBatches,
                summaryNote: parsed.summaryNote
            )
        } catch {
            return deterministic
        }
    }

    // MARK: - Guardrail & Transient Decoding Recovery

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

    public static func executeWithGuardrailFallback<T>(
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

    public static func maskSensitiveTokensForGuardrailRetry(_ text: String) -> String {
        var result = text
        let urls = IssuerRegistry.extractOrderedURLs(from: text)
        for (idx, url) in urls.enumerated() {
            result = result.replacingOccurrences(of: url, with: "[URL_\(idx + 1)]")
        }
        if let regex = try? NSRegularExpression(pattern: #"尾号\s*\d{4}"#) {
            let range = NSRange(result.startIndex..<result.endIndex, in: result)
            result = regex.stringByReplacingMatches(in: result, range: range, withTemplate: "信用卡")
        }
        return result
    }

    public static func restoreMaskedURLs(_ extractedLinks: [String], from originalPromptBody: String) -> [String] {
        let originals = IssuerRegistry.extractOrderedURLs(from: originalPromptBody)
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

    public static func restoreMaskedURLsInText(_ text: String, from originalPromptBody: String) -> String {
        let originals = IssuerRegistry.extractOrderedURLs(from: originalPromptBody)
        guard !originals.isEmpty, text.contains("[URL_") else { return text }
        var restored = text
        for (idx, url) in originals.enumerated() {
            restored = restored.replacingOccurrences(of: "[URL_\(idx + 1)]", with: url)
        }
        return restored
    }
}

/// Apple Private Cloud Compute inference backend (macOS 27+ / iOS 27+).
/// Delegates lightweight local helpers (triage, duplicate judge, progress, mileage) to `AppleOnDeviceBackend`.
public struct ApplePCCBackend: AIInferenceBackend {
    public let engineMode: AIEngineMode = .applePCC
    private let onDeviceFallback: AppleOnDeviceBackend

    public init(onDeviceFallback: AppleOnDeviceBackend = AppleOnDeviceBackend()) {
        self.onDeviceFallback = onDeviceFallback
    }

    public func isAvailable() -> Bool {
        if #available(macOS 27.0, iOS 27.0, *) {
            return PrivateCloudComputeLanguageModel().isAvailable
        }
        return false
    }

    public func triageChunkDiagnostics(
        items: [(sender: String, text: String)],
        settings: AppSettings,
        recallExamples: [UserFeedbackExample] = [],
        channelProfile: ChannelProfile = .sms
    ) async -> TriageChunkOutcome {
        await onDeviceFallback.triageChunkDiagnostics(
            items: items,
            settings: settings,
            recallExamples: recallExamples,
            channelProfile: channelProfile
        )
    }

    public func analyzeSingle(
        input: DealAnalysisInput,
        ocrText: String,
        detectedQRCodes: [DetectedQRCode],
        facts: GroundedMessageFacts,
        settings: AppSettings,
        skipStage1Triage: Bool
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

        let instructions = OfferPromptBuilder.buildInstructions(
            settings: settings,
            anchorDate: input.receivedAt,
            userHint: input.userHint,
            feedbackExamples: input.feedbackExamples
        )
        let promptBody = OfferPromptBuilder.buildPromptBody(input: input, ocrText: facts.ocrWithQR, facts: facts)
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

        return OfferValidationPipeline.finalizeResult(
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
            precomputedFacts: facts,
            policy: .forEngineMode(.applePCC)
        )
    }

    public func splitOffers(
        promptBody: String,
        imageURLs: [URL],
        splitInstructions: String,
        settings: AppSettings
    ) async throws -> (cards: [(issuer: String, title: String, details: String)], fallbackSegments: [String]) {
        guard #available(macOS 27.0, iOS 27.0, *) else { return ([], []) }
        let pcc = PrivateCloudComputeLanguageModel()
        guard pcc.isAvailable else { return ([], []) }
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
        return (cards.map { ($0.issuerName, $0.title, $0.details) }, [])
    }

    public func judgeSameOffer(
        instructions: String,
        prompt: String,
        settings: AppSettings
    ) async throws -> Bool {
        try await onDeviceFallback.judgeSameOffer(instructions: instructions, prompt: prompt, settings: settings)
    }

    public func analyzeProgress(
        instructions: String,
        promptBody: String,
        imageURLs: [URL],
        ocrText: String,
        settings: AppSettings
    ) async throws -> ProgressUpdateResult {
        try await onDeviceFallback.analyzeProgress(
            instructions: instructions,
            promptBody: promptBody,
            imageURLs: imageURLs,
            ocrText: ocrText,
            settings: settings
        )
    }

    public func analyzeMileageSnapshot(
        account: MileageAccount,
        combinedText: String,
        imageURLs: [URL],
        deterministic: ParsedMileageSnapshot,
        settings: AppSettings
    ) async -> ParsedMileageSnapshot {
        await onDeviceFallback.analyzeMileageSnapshot(
            account: account,
            combinedText: combinedText,
            imageURLs: imageURLs,
            deterministic: deterministic,
            settings: settings
        )
    }
}
