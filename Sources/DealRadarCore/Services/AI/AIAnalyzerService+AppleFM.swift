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
        guard !texts.isEmpty else { return [] }
        let model = SystemLanguageModel(useCase: .general, guardrails: .permissiveContentTransformations)
        guard model.isAvailable else {
            let err = NSError(domain: "DealRadar.AI", code: 503, userInfo: [
                NSLocalizedDescriptionKey: "本机 Apple AI 当前不可用，请在系统设置中开启或切换至云端 AI API"
            ])
            return Array(repeating: .failure(err), count: texts.count)
        }

        if texts.count == 1 {
            return [await singleTriageWithAppleOnDevice(text: texts[0], model: model, settings: settings)]
        }

        let triageInstructions = buildTriageInstructions(settings: settings)
            + "\n逐条输出 1 到 \(texts.count) 每条短信的判定结果，不得遗漏任何编号。"
        let prompt = texts.enumerated()
            .map { "\($0.offset + 1). \($0.element)" }
            .joined(separator: "\n")

        do {
            let session = LanguageModelSession(model: model, instructions: triageInstructions)
            let options = GenerationOptions(samplingMode: .greedy, maximumResponseTokens: max(96, texts.count * 32))
            let response = try await session.respond(to: prompt, generating: AFMDenseBatchTriage.self, options: options)

            var mapped: [Int: Bool] = [:]
            for item in response.content.items where item.id >= 1 && item.id <= texts.count {
                mapped[item.id] = item.isDeal
            }

            var results: [Result<Bool, Error>] = []
            results.reserveCapacity(texts.count)
            for idx in 0..<texts.count {
                if let verdict = mapped[idx + 1] {
                    results.append(.success(verdict))
                } else {
                    // Fallback for any omitted index so no message is ever silently skipped.
                    results.append(await singleTriageWithAppleOnDevice(text: texts[idx], model: model, settings: settings))
                }
            }
            return results
        } catch {
            // Safety guardrail or transient error on one message in the batch: isolate by falling back per item.
            var results: [Result<Bool, Error>] = []
            results.reserveCapacity(texts.count)
            for text in texts {
                results.append(await singleTriageWithAppleOnDevice(text: text, model: model, settings: settings))
            }
            return results
        }
    }

    private func singleTriageWithAppleOnDevice(
        text: String,
        model: SystemLanguageModel,
        settings: AppSettings
    ) async -> Result<Bool, Error> {
        let triageInstructions = buildTriageInstructions(settings: settings)
        let session = LanguageModelSession(model: model, instructions: triageInstructions)
        let options = GenerationOptions(samplingMode: .greedy, maximumResponseTokens: 16)
        do {
            let res = try await session.respond(to: text, generating: AFMTriageResult.self, options: options)
            return .success(res.content.isDeal)
        } catch {
            return .failure(error)
        }
    }

    // MARK: - On-Device Apple AI (Two-Stage Fast Triage -> Full Extraction)

    func analyzeWithAppleOnDevice(
        input: DealAnalysisInput,
        ocrText: String,
        detectedQRCodes: [DetectedQRCode],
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

        let promptBody = buildPromptBody(input: input, ocrText: ocrText, maxOCRChars: 2400)

        // Stage 1: Ultra-fast Bool-only AI triage for single real-time text messages (~250ms).
        if !skipStage1Triage && input.imageURLs.isEmpty && (input.userHint?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true) {
            let triageInstructions = buildTriageInstructions(settings: settings)
            let triageSession = LanguageModelSession(model: model, instructions: triageInstructions)
            let fastOptions = GenerationOptions(samplingMode: .greedy, maximumResponseTokens: 16)
            let triage = try await triageSession.respond(to: promptBody, generating: AFMTriageResult.self, options: fastOptions).content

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

        // Stage 2A: Lightweight intent, issuer & offerKind routing pass.
        // Short-circuits immediately on non-actionable noise (~75% fewer output tokens on rejected ads)
        // and routes real deals to a dedicated Reward or Campaign schema to eliminate cross-field bleed.
        let session = LanguageModelSession(model: model, instructions: instructions)
        let routeOptions = GenerationOptions(samplingMode: .greedy, maximumResponseTokens: 160)

        let routed: AFMIntentAndKind
        if #available(macOS 27.0, iOS 27.0, *), model.capabilities.contains(.vision), !input.imageURLs.isEmpty {
            let images = Array(input.imageURLs.prefix(3))
            let response = try await session.respond(generating: AFMIntentAndKind.self, options: routeOptions) {
                promptBody
                for imageURL in images {
                    Attachment(imageURL: imageURL)
                }
            }
            routed = response.content
        } else {
            let response = try await session.respond(to: promptBody, generating: AFMIntentAndKind.self, options: routeOptions)
            routed = response.content
        }

        let nonActionableTypes: Set<String> = [
            "card_or_limit_ad", "card_apply_ad", "enrollment_receipt",
            "auto_credited_notice", "insurance_or_wealth", "other_noise"
        ]
        let routedIsDeal = routed.isDeal && !nonActionableTypes.contains(routed.messageType.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())

        if !routedIsDeal {
            return finalizeResult(
                isDeal: false,
                offerKindRaw: routed.offerKind,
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
                domainRaw: routed.domain,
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
                providerName: providerLabel
            )
        }

        // Stage 2B: Reuse the prefilled KV-cached session to extract only the fields belonging to the routed kind.
        let resolvedKind = OfferKind.fromModelOutput(routed.offerKind)
        if resolvedKind == .campaign {
            let campaignOptions = GenerationOptions(samplingMode: .greedy, maximumResponseTokens: 420)
            let details = try await session.respond(
                to: "请基于上述原文与图片，提取该【消费/任务达标活动（campaign）】的完整结构化字段。严禁将奖励金额填入 targetValue。",
                generating: AFMCampaignExtraction.self,
                options: campaignOptions
            ).content

            return finalizeResult(
                isDeal: true,
                offerKindRaw: "campaign",
                recurrenceRaw: details.recurrence,
                recurrenceNote: details.recurrenceNote,
                progressUnitRaw: details.progressUnit,
                targetValue: details.targetValue,
                tiersSummary: details.tiersSummary,
                rewardDescription: details.rewardDescription,
                payoutTiming: details.payoutTiming,
                isCompletionNotice: false,
                completedCampaignHint: "",
                confidence: routed.confidence,
                reason: routed.reason,
                domainRaw: routed.domain,
                issuerRaw: routed.issuerName,
                title: details.title,
                benefitSummary: details.benefitSummary,
                conditions: details.conditions,
                startTimeRaw: details.startTime,
                expireTimeRaw: details.expireTime,
                rawTimeText: details.rawTimeText,
                codes: details.codesAndPassphrases,
                links: details.links,
                participationGuide: details.participationGuide,
                detectedQRCodes: detectedQRCodes,
                input: input,
                ocrText: ocrText,
                settings: settings,
                providerName: providerLabel
            )
        } else {
            let rewardOptions = GenerationOptions(samplingMode: .greedy, maximumResponseTokens: 320)
            let details = try await session.respond(
                to: "请基于上述原文与图片，提取该【即时奖励/券码/礼遇（reward）】的结构化字段。",
                generating: AFMRewardExtraction.self,
                options: rewardOptions
            ).content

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
                domainRaw: routed.domain,
                issuerRaw: routed.issuerName,
                title: details.title,
                benefitSummary: details.benefitSummary,
                conditions: details.conditions,
                startTimeRaw: details.startTime,
                expireTimeRaw: details.expireTime,
                rawTimeText: details.rawTimeText,
                codes: details.codesAndPassphrases,
                links: details.links,
                participationGuide: details.participationGuide,
                detectedQRCodes: detectedQRCodes,
                input: input,
                ocrText: ocrText,
                settings: settings,
                providerName: providerLabel
            )
        }
    }

    // MARK: - Multi-Offer Splitting, Duplicate Judge & Progress Extraction (Apple AI)

    func splitOffersWithAppleOnDevice(
        promptBody: String,
        imageURLs: [URL],
        splitInstructions: String
    ) async throws -> [(issuer: String, title: String, details: String)] {
        let model = SystemLanguageModel(useCase: .general, guardrails: .permissiveContentTransformations)
        guard model.isAvailable else { return [] }
        let session = LanguageModelSession(model: model, instructions: splitInstructions)
        let options = GenerationOptions(samplingMode: .greedy, maximumResponseTokens: 420)
        let cards: [AFMOfferCard]
        if #available(macOS 27.0, iOS 27.0, *), model.capabilities.contains(.vision), let firstImage = imageURLs.first {
            let resp = try await session.respond(generating: AFMOfferSplit.self, options: options) {
                promptBody
                Attachment(imageURL: firstImage)
            }
            cards = resp.content.cards
        } else {
            let resp = try await session.respond(to: promptBody, generating: AFMOfferSplit.self, options: options)
            cards = resp.content.cards
        }
        return cards.map { ($0.issuerName, $0.title, $0.details) }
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
        let session = LanguageModelSession(model: model, instructions: instructions)
        let options = GenerationOptions(samplingMode: .greedy, maximumResponseTokens: 24)
        let verdict = try await session.respond(to: prompt, generating: AFMDuplicateVerdict.self, options: options).content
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
        let session = LanguageModelSession(model: model, instructions: instructions)
        let options = GenerationOptions(samplingMode: .greedy, maximumResponseTokens: 160)
        let extracted: AFMProgressExtraction
        if #available(macOS 27.0, iOS 27.0, *), model.capabilities.contains(.vision), let firstImage = imageURLs.first {
            extracted = try await session.respond(generating: AFMProgressExtraction.self, options: options) {
                promptBody
                Attachment(imageURL: firstImage)
            }.content
        } else {
            extracted = try await session.respond(to: promptBody, generating: AFMProgressExtraction.self, options: options).content
        }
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

        let promptBody = buildPromptBody(input: input, ocrText: ocrText)
        let session = LanguageModelSession(model: pcc, instructions: instructions)
        let extracted: AFMDealExtraction
        if !input.imageURLs.isEmpty {
            let images = Array(input.imageURLs.prefix(3))
            let response = try await session.respond(generating: AFMDealExtraction.self) {
                promptBody
                for imageURL in images {
                    Attachment(imageURL: imageURL)
                }
            }
            extracted = response.content
        } else {
            let response = try await session.respond(to: promptBody, generating: AFMDealExtraction.self)
            extracted = response.content
        }

        let nonActionableTypes: Set<String> = [
            "card_or_limit_ad", "card_apply_ad", "enrollment_receipt",
            "auto_credited_notice", "insurance_or_wealth", "other_noise"
        ]
        let extractedIsDeal = extracted.isDeal && !nonActionableTypes.contains(extracted.messageType.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())

        return finalizeResult(
            isDeal: extractedIsDeal,
            offerKindRaw: extracted.offerKind,
            recurrenceRaw: extracted.recurrence,
            recurrenceNote: extracted.recurrenceNote,
            progressUnitRaw: extracted.progressUnit,
            targetValue: extracted.targetValue,
            tiersSummary: extracted.tiersSummary,
            rewardDescription: extracted.rewardDescription,
            payoutTiming: extracted.payoutTiming,
            isCompletionNotice: extracted.isCompletionNotice,
            completedCampaignHint: extracted.completedCampaignHint,
            confidence: extracted.confidence,
            reason: extracted.reason,
            domainRaw: extracted.domain,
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
            providerName: "Apple 私有云计算"
        )
    }
}
