import Foundation

/// Cloud & local/LAN OpenAI-compatible (oMLX/vLLM/Ollama), Anthropic, and Gemini inference backend.
public struct CloudAPIBackend: AIInferenceBackend {
    public let engineMode: AIEngineMode = .cloudAPI
    public let transport: CloudHTTPTransport

    public init(transport: CloudHTTPTransport) {
        self.transport = transport
    }

    public static func isActionableCloudVerdict(isDeal: Bool, messageType: String?) -> Bool {
        guard isDeal else { return false }
        if let canonical = CanonicalMessageIntent.fromCloudMessageType(messageType) {
            return canonical.isActionable
        }
        return true
    }

    public func testConnection(settings: AppSettings, apiKey: String) async throws -> String {
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedKey.isEmpty && !(settings.cloudProvider == .openAICompatible && settings.isLocalOrLANEndpoint) {
            throw NSError(domain: "DealRadar.AI", code: 401, userInfo: [NSLocalizedDescriptionKey: "请先填写 API Key"])
        }
        let sample = DealAnalysisInput(
            sender: "95555",
            text: "【招商银行】满100减30信用卡立减活动，今晚23:59截止，优惠码 CMB30",
            receivedAt: Date(),
            sourceKind: .manualPaste
        )
        let facts = GroundedMessageFacts.extract(input: sample, ocrText: "")
        let result = try await analyzeSingle(
            input: sample,
            ocrText: "",
            detectedQRCodes: [],
            facts: facts,
            settings: settings,
            skipStage1Triage: true,
            overrideKey: trimmedKey
        )
        return "连接成功（\(result.providerName)）"
    }

    public func fetchAvailableModels(baseURL: String, apiKey: String) async throws -> [String] {
        try await transport.fetchOpenAICompatibleModels(baseURL: baseURL, apiKey: apiKey)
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

        let apiKey = transport.resolveAPIKey(for: settings)
        if apiKey.isEmpty && !(settings.cloudProvider == .openAICompatible && settings.isLocalOrLANEndpoint) {
            let err = NSError(domain: "DealRadar.AI", code: 401, userInfo: [
                NSLocalizedDescriptionKey: "尚未配置 \(settings.cloudProvider.displayName) 的 API Key，请前往「设置 → AI 引擎」填写"
            ])
            for idx in llmIndices { finalResults[idx] = .failure(err) }
            return TriageChunkOutcome(results: finalResults.map { $0 ?? .failure(err) })
        }

        let recallTail = OfferPromptBuilder.formatTriageRecallCorrectionsBlock(recallExamples)
        if llmItems.count == 1 {
            let baseSingle = OfferPromptBuilder.formatFencedBatchMessages(llmItems)
            let singleBody = recallTail.isEmpty ? baseSingle : "\(baseSingle)\n\n\(recallTail)"
            finalResults[llmIndices[0]] = await singleTriage(text: singleBody, apiKey: apiKey, settings: settings, channelProfile: channelProfile)
            return TriageChunkOutcome(results: finalResults.map { $0 ?? .success(false) })
        }

        let systemPrompt = """
        \(OfferPromptBuilder.buildTriageInstructions(settings: settings, channelProfile: channelProfile))
        用户消息中包含若干条 `<msg id="N">...</msg>` 标签封装的独立消息，请逐条独立判断。
        只返回命中目标优惠的 id 整数数组（全部非目标优惠时返回空数组 []）。严格只输出合法 JSON 对象：
        {"hits": [2, 5]}
        """
        let baseUserText = "<messages count=\"\(llmItems.count)\">\n\(OfferPromptBuilder.formatFencedBatchMessages(llmItems))\n</messages>"
        let userText = recallTail.isEmpty ? baseUserText : "\(baseUserText)\n\n\(recallTail)"

        do {
            let raw = try await transport.invoke(
                settings: settings,
                apiKey: apiKey,
                systemPrompt: systemPrompt,
                userText: userText,
                imageURLs: [],
                maxTokens: max(128, llmItems.count * 10),
                schemaName: "batch_triage",
                jsonSchema: CloudJSONSchemaSpec.batchTriage()
            )
            let payload = try CloudJSONUtilities.decodeJSONWithQuoteRepair(CloudBatchTriagePayload.self, from: raw)
            if let hits = payload.hits {
                let hitSet = Set(hits.filter { $0 >= 1 && $0 <= llmItems.count })
                for (pos, origIdx) in llmIndices.enumerated() {
                    finalResults[origIdx] = .success(hitSet.contains(pos + 1))
                }
                return TriageChunkOutcome(results: finalResults.map { $0 ?? .success(false) })
            }
            if let mappedItems = payload.items {
                var mapped: [Int: Bool] = [:]
                for item in mappedItems where item.id >= 1 && item.id <= llmItems.count {
                    mapped[item.id] = item.isDeal
                }
                var fallbackItems = 0
                for (pos, origIdx) in llmIndices.enumerated() {
                    if let verdict = mapped[pos + 1] {
                        finalResults[origIdx] = .success(verdict)
                    } else {
                        fallbackItems += 1
                        let singleBody = OfferPromptBuilder.formatFencedBatchMessages([llmItems[pos]])
                        finalResults[origIdx] = await singleTriage(text: singleBody, apiKey: apiKey, settings: settings, channelProfile: channelProfile)
                    }
                }
                return TriageChunkOutcome(
                    results: finalResults.map { $0 ?? .success(false) },
                    batchDidFallback: fallbackItems > 0,
                    fallbackItemCount: fallbackItems
                )
            }
            throw NSError(domain: "DealRadar.AI", code: 422, userInfo: [NSLocalizedDescriptionKey: "批量快筛缺少 hits 字段"])
        } catch {
            for (pos, origIdx) in llmIndices.enumerated() {
                let singleBody = OfferPromptBuilder.formatFencedBatchMessages([llmItems[pos]])
                finalResults[origIdx] = await singleTriage(text: singleBody, apiKey: apiKey, settings: settings, channelProfile: channelProfile)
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
        apiKey: String,
        settings: AppSettings,
        channelProfile: ChannelProfile = .sms
    ) async -> Result<Bool, Error> {
        let systemPrompt = """
        \(OfferPromptBuilder.buildTriageInstructions(settings: settings, channelProfile: channelProfile))
        严格只返回合法 JSON：{"isDeal": true} 或 {"isDeal": false}
        """
        do {
            let payload: CloudSingleTriagePayload = try await CloudJSONUtilities.withRetry(maxAttempts: 3) {
                let raw = try await transport.invoke(
                    settings: settings,
                    apiKey: apiKey,
                    systemPrompt: systemPrompt,
                    userText: text,
                    imageURLs: [],
                    maxTokens: 64,
                    schemaName: "single_triage",
                    jsonSchema: CloudJSONSchemaSpec.singleTriage()
                )
                return try CloudJSONUtilities.decodeJSONWithQuoteRepair(CloudSingleTriagePayload.self, from: raw)
            }
            return .success(payload.isDeal)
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
        try await analyzeSingle(
            input: input,
            ocrText: ocrText,
            detectedQRCodes: detectedQRCodes,
            facts: facts,
            settings: settings,
            skipStage1Triage: skipStage1Triage,
            overrideKey: nil
        )
    }

    public func analyzeSingle(
        input: DealAnalysisInput,
        ocrText: String,
        detectedQRCodes: [DetectedQRCode],
        facts: GroundedMessageFacts,
        settings: AppSettings,
        skipStage1Triage: Bool,
        overrideKey: String?
    ) async throws -> DealAnalysisResult {
        let apiKey = transport.resolveAPIKey(for: settings, overrideKey: overrideKey)
        if apiKey.isEmpty && !(settings.cloudProvider == .openAICompatible && settings.isLocalOrLANEndpoint) {
            throw NSError(domain: "DealRadar.AI", code: 401, userInfo: [
                NSLocalizedDescriptionKey: "尚未配置 \(settings.cloudProvider.displayName) 的 API Key，请前往「设置 → AI 引擎」填写"
            ])
        }

        let extractionSchema = CloudJSONSchemaSpec.extraction()
        let staticSystemPrompt = """
        \(OfferPromptBuilder.buildStaticSystemInstructions(settings: settings, channelProfile: input.channelProfile))

        \(CloudJSONSchemaSpec.extractionFieldGuidance)

        严格只返回符合指定 Schema 的合法 JSON 对象，不要包含 Markdown 代码块或任何多余说明；所有 JSON 字符串值内部严禁出现英文双引号 "（如需引号请改用「」）。
        """
        let userPrompt = OfferPromptBuilder.buildCloudUserPromptBody(
            input: input,
            ocrText: facts.ocrWithQR,
            facts: facts
        )

        var payload: CloudExtractionPayload = try await CloudJSONUtilities.withRetry(maxAttempts: 3) {
            let rawJSONString = try await transport.invoke(
                settings: settings,
                apiKey: apiKey,
                systemPrompt: staticSystemPrompt,
                userText: userPrompt,
                imageURLs: input.imageURLs,
                maxTokens: 1536,
                schemaName: "deal_extraction",
                jsonSchema: extractionSchema
            )
            return try CloudJSONUtilities.decodeJSONWithQuoteRepair(CloudExtractionPayload.self, from: rawJSONString)
        }
        var payloadType = payload.messageType?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        var effectiveIsDeal = Self.isActionableCloudVerdict(isDeal: payload.isDeal, messageType: payload.messageType)

        if !effectiveIsDeal && OfferGuardPredicates.isUnmistakableCompletionRewardWithManualAction(
            sender: input.sender,
            sourceText: "\(input.text)\n\(facts.ocrWithQR)"
        ) {
            let verificationPrompt = """
            \(userPrompt)

            <verification_note>
            请重新核对：原文包含活动达标后发来的兑换码/券码或限时主动领取/兑换提示，且未声明自动入账无需操作。此类达标领奖通知不属于 auto_credited_notice；若确需用户主动领取或凭码兑换，请判为 actionable_deal（isDeal=true、offerKind=reward、isCompletionNotice=true）并完整提取优惠码、原活动简称与截止时间。
            </verification_note>
            """
            if let retriedRaw = try? await transport.invoke(
                settings: settings,
                apiKey: apiKey,
                systemPrompt: staticSystemPrompt,
                userText: verificationPrompt,
                imageURLs: input.imageURLs,
                maxTokens: 1536,
                schemaName: "deal_extraction",
                jsonSchema: extractionSchema
            ),
               let retriedPayload = try? CloudJSONUtilities.decodeJSONWithQuoteRepair(CloudExtractionPayload.self, from: retriedRaw) {
                payload = retriedPayload
                payloadType = payload.messageType?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
                effectiveIsDeal = Self.isActionableCloudVerdict(isDeal: payload.isDeal, messageType: payload.messageType)
            }
        }

        let rawReason = payload.reason?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let resolvedReason: String = {
            if !rawReason.isEmpty { return rawReason }
            if !effectiveIsDeal && !payloadType.isEmpty {
                return "AI 归类为非目标优惠类型（\(payloadType)）"
            }
            return rawReason
        }()

        let providerLabel = settings.isLocalOrLANEndpoint
            ? "局域网 AI · \(settings.cloudModel)"
            : "\(settings.cloudProvider.displayName) · \(settings.cloudModel)"

        return OfferValidationPipeline.finalizeResult(
            isDeal: effectiveIsDeal,
            offerKindRaw: payload.offerKind ?? "reward",
            recurrenceRaw: payload.recurrence ?? "one_time",
            recurrenceNote: payload.recurrenceNote ?? "",
            progressUnitRaw: payload.progressUnit ?? "checklist",
            targetValue: payload.targetValue ?? 0,
            tiersSummary: payload.tiersSummary ?? [],
            rewardDescription: payload.rewardDescription ?? "",
            payoutTiming: payload.payoutTiming ?? "",
            isCompletionNotice: payload.isCompletionNotice ?? false,
            completedCampaignHint: payload.completedCampaignHint ?? "",
            confidence: payload.confidence ?? 0.85,
            reason: resolvedReason,
            domainRaw: payload.domain ?? "",
            issuerRaw: payload.issuerName ?? "",
            title: payload.title ?? "",
            benefitSummary: payload.benefitSummary ?? "",
            conditions: payload.conditions ?? [],
            startTimeRaw: payload.startTime ?? "",
            expireTimeRaw: payload.expireTime ?? "",
            rawTimeText: payload.rawTimeText ?? "",
            codes: payload.codesAndPassphrases ?? [],
            links: payload.links ?? [],
            participationGuide: payload.participationGuide ?? "",
            detectedQRCodes: detectedQRCodes,
            input: input,
            ocrText: ocrText,
            settings: settings,
            providerName: providerLabel,
            precomputedFacts: facts,
            policy: .forEngineMode(.cloudAPI)
        )
    }

    public func splitOffers(
        promptBody: String,
        imageURLs: [URL],
        splitInstructions: String,
        settings: AppSettings
    ) async throws -> (cards: [(issuer: String, title: String, details: String)], fallbackSegments: [String]) {
        let apiKey = transport.resolveAPIKey(for: settings)
        if apiKey.isEmpty && !(settings.cloudProvider == .openAICompatible && settings.isLocalOrLANEndpoint) {
            return ([], [])
        }
        let jsonPrompt = """
        \(splitInstructions)
        严格只返回合法 JSON 对象，字符串值内不要出现英文双引号 "：
        {"cards": [{"issuerName": "中国农业银行", "title": "活动1完整标题", "details": "该卡片的全部门槛、名额、时间，以及逐字保留的原始网址 https://...、兑换码或口令"}]}
        """
        let raw = try await transport.invoke(
            settings: settings,
            apiKey: apiKey,
            systemPrompt: jsonPrompt,
            userText: promptBody,
            imageURLs: imageURLs,
            maxTokens: 1024,
            schemaName: "offer_split",
            jsonSchema: CloudJSONSchemaSpec.offerSplit()
        )
        let payload = try CloudJSONUtilities.decodeJSONWithQuoteRepair(CloudOfferSplitPayload.self, from: raw)
        if let cards = payload.cards, !cards.isEmpty {
            return (cards.map { ($0.issuerName ?? "", $0.title ?? "", $0.details ?? "") }, [])
        }
        let segs = (payload.segments ?? [])
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.count >= 8 }
        return ([], segs.count >= 2 ? segs : [])
    }

    public func judgeSameOffer(
        instructions: String,
        prompt: String,
        settings: AppSettings
    ) async throws -> Bool {
        let apiKey = transport.resolveAPIKey(for: settings)
        if apiKey.isEmpty && !(settings.cloudProvider == .openAICompatible && settings.isLocalOrLANEndpoint) {
            return false
        }
        struct VerdictJSON: Decodable { let isSameOffer: Bool }
        let raw = try await transport.invoke(
            settings: settings,
            apiKey: apiKey,
            systemPrompt: "\(instructions)\n严格只返回合法 JSON：{\"isSameOffer\": true} 或 {\"isSameOffer\": false}",
            userText: prompt,
            imageURLs: [],
            maxTokens: 64,
            schemaName: "duplicate_verdict",
            jsonSchema: CloudJSONSchemaSpec.duplicateVerdict()
        )
        return try CloudJSONUtilities.decodeJSONWithQuoteRepair(VerdictJSON.self, from: raw).isSameOffer
    }

    public func analyzeProgress(
        instructions: String,
        promptBody: String,
        imageURLs: [URL],
        ocrText: String,
        settings: AppSettings
    ) async throws -> ProgressUpdateResult {
        let apiKey = transport.resolveAPIKey(for: settings)
        if apiKey.isEmpty && !(settings.cloudProvider == .openAICompatible && settings.isLocalOrLANEndpoint) {
            throw NSError(domain: "DealRadar.AI", code: 401, userInfo: [NSLocalizedDescriptionKey: "请先配置云端 API Key"])
        }
        let jsonPrompt = """
        \(instructions)
        严格只返回合法 JSON：{"currentValue": 数字或null, "targetValue": 数字或null, "isCompleted": true/false, "summaryNote": "简短总结"}
        """
        let raw = try await transport.invoke(
            settings: settings,
            apiKey: apiKey,
            systemPrompt: jsonPrompt,
            userText: promptBody,
            imageURLs: imageURLs,
            maxTokens: 384,
            schemaName: "progress_extraction",
            jsonSchema: CloudJSONSchemaSpec.progress()
        )
        let payload = try CloudJSONUtilities.decodeJSONWithQuoteRepair(CloudProgressPayload.self, from: raw)
        return ProgressUpdateResult(
            currentValue: payload.currentValue.flatMap { $0 >= 0 ? $0 : nil },
            targetValue: payload.targetValue.flatMap { $0 > 0 ? $0 : nil },
            isCompleted: payload.isCompleted ?? false,
            summaryNote: payload.summaryNote?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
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
        let apiKey = transport.resolveAPIKey(for: settings)
        let canCallCloud = !apiKey.isEmpty || (settings.cloudProvider == .openAICompatible && settings.isLocalOrLANEndpoint)
        guard canCallCloud else { return deterministic }

        let truncated = OfferPromptBuilder.truncateOCRText(combinedText, maxChars: 6000)
        let systemPrompt = MileageSnapshotAI.cloudSystemPrompt
        let bodyText = truncated.isEmpty
            ? "请直接读取截图中的可用里程余额、定级航段、会员等级与即将到期里程批次。"
            : "原文 / OCR 识别文字：\n\(truncated)"
        let userPrompt = """
        目标航司：\(account.issuerName)（\(account.programName)，单位：\(account.unitLabel)）。
        \(bodyText)
        """
        do {
            let raw = try await transport.invoke(
                settings: settings,
                apiKey: apiKey,
                systemPrompt: systemPrompt,
                userText: userPrompt,
                imageURLs: imageURLs,
                maxTokens: 384,
                schemaName: "mileage_snapshot",
                jsonSchema: CloudJSONSchemaSpec.mileageSnapshot()
            )
            let payload = try CloudJSONUtilities.decodeJSONWithQuoteRepair(CloudMileageSnapshotPayload.self, from: raw)
            return MileageSnapshotAI.mergeMileageSnapshot(
                deterministic: deterministic,
                availableBalance: payload.availableBalance,
                qualifyingSegments: payload.qualifyingSegments,
                qualifyingMiles: payload.qualifyingMiles,
                tierName: payload.tierName,
                expiringBatches: payload.expiringBatches ?? [],
                summaryNote: payload.summaryNote
            )
        } catch {
            return deterministic
        }
    }
}
