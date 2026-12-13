import Foundation

extension AIAnalyzerService {

    // MARK: - CLI & Keychain Cloud API Key Resolution

    public struct CLICloudAPIKeyPlan: Equatable, Sendable {
        public let shouldSetSkipKeychainLAN: Bool
        public let resolvedAPIKeyToCache: String?
        public let errorMessage: String?

        public init(
            shouldSetSkipKeychainLAN: Bool,
            resolvedAPIKeyToCache: String?,
            errorMessage: String?
        ) {
            self.shouldSetSkipKeychainLAN = shouldSetSkipKeychainLAN
            self.resolvedAPIKeyToCache = resolvedAPIKeyToCache
            self.errorMessage = errorMessage
        }
    }

    /// Plans how CLI tools (`DealRadarEval`, `DealRadarOps`) resolve Cloud/LAN API keys before running
    /// batch/concurrent loops. Defaults local/LAN OpenAI-compatible endpoints to skip macOS Login Keychain
    /// (since SwiftPM CLI binaries are ad-hoc signed and have a different code identity from `DealRadar.app`),
    /// and pre-resolves public cloud Keychain items at most once to prevent repeated password prompts.
    public static func prepareCLICloudAPIKeyPlan(
        settings: AppSettings,
        cliAPIKey: String? = nil,
        isOfflineReplay: Bool = false,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        keychainLoader: (CloudAPIProvider) -> String = KeychainService.loadAPIKey(for:)
    ) -> CLICloudAPIKeyPlan {
        guard settings.aiEngineMode == .cloudAPI, !isOfflineReplay else {
            return CLICloudAPIKeyPlan(shouldSetSkipKeychainLAN: false, resolvedAPIKeyToCache: nil, errorMessage: nil)
        }

        if let trimmedCLI = cliAPIKey?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmedCLI.isEmpty {
            return CLICloudAPIKeyPlan(shouldSetSkipKeychainLAN: false, resolvedAPIKeyToCache: trimmedCLI, errorMessage: nil)
        }

        if let existingEnvKey = environment["DEALRADAR_API_KEY"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !existingEnvKey.isEmpty {
            return CLICloudAPIKeyPlan(shouldSetSkipKeychainLAN: false, resolvedAPIKeyToCache: nil, errorMessage: nil)
        }

        var effectiveEnv = environment
        let shouldSetSkipLAN = (environment["DEALRADAR_SKIP_KEYCHAIN_LAN"] == nil)
        if shouldSetSkipLAN {
            effectiveEnv["DEALRADAR_SKIP_KEYCHAIN_LAN"] = "1"
        }

        let isLANOpenAICompat = settings.cloudProvider == .openAICompatible && settings.isLocalOrLANEndpoint
        if isLANOpenAICompat && effectiveEnv["DEALRADAR_SKIP_KEYCHAIN_LAN"] == "1" {
            return CLICloudAPIKeyPlan(
                shouldSetSkipKeychainLAN: shouldSetSkipLAN,
                resolvedAPIKeyToCache: nil,
                errorMessage: nil
            )
        }

        let loaded = resolveCloudAPIKey(
            for: settings,
            environment: effectiveEnv,
            keychainLoader: keychainLoader
        ).trimmingCharacters(in: .whitespacesAndNewlines)

        if loaded.isEmpty && !isLANOpenAICompat {
            return CLICloudAPIKeyPlan(
                shouldSetSkipKeychainLAN: shouldSetSkipLAN,
                resolvedAPIKeyToCache: nil,
                errorMessage: "Missing API key for cloud provider '\(settings.cloudProvider.rawValue)'. Pass --api-key <key> or set DEALRADAR_API_KEY (or save it in Keychain)."
            )
        }

        if loaded.isEmpty && isLANOpenAICompat {
            return CLICloudAPIKeyPlan(
                shouldSetSkipKeychainLAN: true,
                resolvedAPIKeyToCache: nil,
                errorMessage: nil
            )
        }

        return CLICloudAPIKeyPlan(
            shouldSetSkipKeychainLAN: shouldSetSkipLAN,
            resolvedAPIKeyToCache: loaded,
            errorMessage: nil
        )
    }

    /// Applies a `CLICloudAPIKeyPlan` to the current process environment (must be called before spawning workers).
    public static func applyCLICloudAPIKeyPlan(_ plan: CLICloudAPIKeyPlan) {
        if plan.shouldSetSkipKeychainLAN {
            setenv("DEALRADAR_SKIP_KEYCHAIN_LAN", "1", 1)
        }
        if let cachedKey = plan.resolvedAPIKeyToCache {
            setenv("DEALRADAR_API_KEY", cachedKey, 1)
        }
    }

    public static func resolveCloudAPIKey(
        for settings: AppSettings,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        keychainLoader: (CloudAPIProvider) -> String = KeychainService.loadAPIKey(for:)
    ) -> String {
        if let explicitKey = environment["DEALRADAR_API_KEY"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !explicitKey.isEmpty {
            return explicitKey
        }
        if settings.cloudProvider == .openAICompatible && settings.isLocalOrLANEndpoint,
           environment["DEALRADAR_SKIP_KEYCHAIN_LAN"] == "1" {
            return (environment["DEALRADAR_LAN_API_KEY"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return keychainLoader(settings.cloudProvider)
    }

    // MARK: - Cloud / LAN AI Connection & Triage

    public func testCloudConnection(settings: AppSettings, apiKey: String) async throws -> String {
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
        let result = try await analyzeWithCloudAPI(
            input: sample,
            ocrText: "",
            detectedQRCodes: [],
            settings: settings,
            overrideKey: trimmedKey
        )
        return "连接成功（\(result.providerName)）"
    }

    /// Formats messages into XML-fenced `<msg>` blocks so internal newlines or numeric prefixes inside an SMS
    /// can never corrupt batch index alignment or inject prompt instructions.
    static func formatFencedBatchMessages(_ items: [(sender: String, text: String)]) -> String {
        items.enumerated().map { idx, item in
            let cleanText = item.text
                .replacingOccurrences(of: "\r\n", with: " ")
                .replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let senderAttr: String
            if !item.sender.isEmpty {
                let escapedSender = item.sender.replacingOccurrences(of: "\"", with: "")
                if let grounded = IssuerRegistry.matchSenderShortcode(item.sender) {
                    senderAttr = " sender=\"\(escapedSender)\" issuer_hint=\"\(grounded.canonicalName)\""
                } else {
                    senderAttr = " sender=\"\(escapedSender)\""
                }
            } else {
                senderAttr = ""
            }
            return "<msg id=\"\(idx + 1)\"\(senderAttr)>\(cleanText)</msg>"
        }.joined(separator: "\n")
    }

    /// Compact batch Stage-1 triage for Cloud / LAN AI APIs (`{"hits":[2,5]}`).
    /// Returns only hit indices (~1.5 output tokens/msg instead of ~10) for 2-3x faster throughput,
    /// while falling back per item if the batch call fails or returns malformed JSON.
    public func triageChunkWithCloudAPI(
        texts: [String],
        settings: AppSettings
    ) async -> [Result<Bool, Error>] {
        await triageChunkWithCloudAPI(
            items: texts.map { (sender: "", text: $0) },
            settings: settings
        )
    }

    /// Sender-aware batch Stage-1 triage for Cloud / LAN AI APIs preserving official bank shortcodes.
    public func triageChunkWithCloudAPI(
        items: [(sender: String, text: String)],
        settings: AppSettings
    ) async -> [Result<Bool, Error>] {
        await triageChunkWithCloudAPIDiagnostics(items: items, settings: settings).results
    }

    public func triageChunkWithCloudAPIDiagnostics(
        items: [(sender: String, text: String)],
        settings: AppSettings
    ) async -> TriageChunkOutcome {
        guard !items.isEmpty else { return TriageChunkOutcome(results: []) }

        // Deterministic pre-filter: pure transaction/balance alerts skip Stage-1 Cloud API calls entirely.
        var (finalResults, llmIndices, llmItems) = Self.partitionPureTransactionTriageItems(items)
        if llmItems.isEmpty {
            return TriageChunkOutcome(results: finalResults.map { $0 ?? .success(false) })
        }

        let apiKey = Self.resolveCloudAPIKey(for: settings)
        if apiKey.isEmpty && !(settings.cloudProvider == .openAICompatible && settings.isLocalOrLANEndpoint) {
            let err = NSError(domain: "DealRadar.AI", code: 401, userInfo: [
                NSLocalizedDescriptionKey: "尚未配置 \(settings.cloudProvider.displayName) 的 API Key，请前往「设置 → AI 引擎」填写"
            ])
            for idx in llmIndices { finalResults[idx] = .failure(err) }
            return TriageChunkOutcome(results: finalResults.map { $0 ?? .failure(err) })
        }

        if llmItems.count == 1 {
            let singleBody = Self.formatFencedBatchMessages(llmItems)
            finalResults[llmIndices[0]] = await singleTriageWithCloudAPI(text: singleBody, apiKey: apiKey, settings: settings)
            return TriageChunkOutcome(results: finalResults.map { $0 ?? .success(false) })
        }

        // Keep system prompt static across batches of the same chunk size so prompt caching stays warm.
        let systemPrompt = """
        \(buildTriageInstructions(settings: settings))
        用户消息中包含若干条 `<msg id="N">...</msg>` 标签封装的独立短信，请逐条独立判断。
        只返回命中目标优惠的 id 整数数组（全部非目标优惠时返回空数组 []）。严格只输出合法 JSON 对象：
        {"hits": [2, 5]}
        """
        let userText = "<messages count=\"\(llmItems.count)\">\n\(Self.formatFencedBatchMessages(llmItems))\n</messages>"

        do {
            let raw = try await invokeCloudProvider(
                settings: settings,
                apiKey: apiKey,
                systemPrompt: systemPrompt,
                userText: userText,
                imageURLs: [],
                maxTokens: max(128, llmItems.count * 10),
                schemaName: "batch_triage",
                jsonSchema: CloudJSONSchemaSpec.batchTriage()
            )
            let payload = try decodeJSONWithQuoteRepair(CloudBatchTriagePayload.self, from: raw)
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
                        let singleBody = Self.formatFencedBatchMessages([llmItems[pos]])
                        finalResults[origIdx] = await singleTriageWithCloudAPI(text: singleBody, apiKey: apiKey, settings: settings)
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
                let singleBody = Self.formatFencedBatchMessages([llmItems[pos]])
                finalResults[origIdx] = await singleTriageWithCloudAPI(text: singleBody, apiKey: apiKey, settings: settings)
            }
            return TriageChunkOutcome(
                results: finalResults.map { $0 ?? .success(false) },
                batchDidFallback: true,
                fallbackItemCount: llmItems.count
            )
        }
    }

    private func singleTriageWithCloudAPI(
        text: String,
        apiKey: String,
        settings: AppSettings
    ) async -> Result<Bool, Error> {
        let systemPrompt = """
        \(buildTriageInstructions(settings: settings))
        严格只返回合法 JSON：{"isDeal": true} 或 {"isDeal": false}
        """
        do {
            let payload: CloudSingleTriagePayload = try await withRetry(maxAttempts: 3) {
                let raw = try await self.invokeCloudProvider(
                    settings: settings,
                    apiKey: apiKey,
                    systemPrompt: systemPrompt,
                    userText: text,
                    imageURLs: [],
                    maxTokens: 64,
                    schemaName: "single_triage",
                    jsonSchema: CloudJSONSchemaSpec.singleTriage()
                )
                return try self.decodeJSONWithQuoteRepair(CloudSingleTriagePayload.self, from: raw)
            }
            return .success(payload.isDeal)
        } catch {
            return .failure(error)
        }
    }

    // MARK: - User-Configured Cloud AI Use Cases

    /// Evaluates whether a Cloud/LAN extraction verdict is actionable using the canonical intent taxonomy.
    /// Rejects explicit exclusion types while tolerating models that emit `"reward"` or `"campaign"` in `messageType`.
    static func isActionableCloudVerdict(isDeal: Bool, messageType: String?) -> Bool {
        guard isDeal else { return false }
        if let canonical = CanonicalMessageIntent.fromCloudMessageType(messageType) {
            return canonical.isActionable
        }
        return true
    }

    func analyzeWithCloudAPI(
        input: DealAnalysisInput,
        ocrText: String,
        detectedQRCodes: [DetectedQRCode],
        facts: GroundedMessageFacts? = nil,
        settings: AppSettings,
        overrideKey: String? = nil
    ) async throws -> DealAnalysisResult {
        let apiKey = overrideKey ?? Self.resolveCloudAPIKey(for: settings)
        if apiKey.isEmpty && !(settings.cloudProvider == .openAICompatible && settings.isLocalOrLANEndpoint) {
            throw NSError(domain: "DealRadar.AI", code: 401, userInfo: [
                NSLocalizedDescriptionKey: "尚未配置 \(settings.cloudProvider.displayName) 的 API Key，请前往「设置 → AI 引擎」填写"
            ])
        }

        let extractionSchema = CloudJSONSchemaSpec.extraction()

        // Static System Prompt (zero per-message timestamps/feedback -> maximizes Anthropic, OpenAI, and oMLX prefix cache hits).
        let staticSystemPrompt = """
        \(buildStaticSystemInstructions(settings: settings))

        \(CloudJSONSchemaSpec.extractionFieldGuidance)

        严格只返回符合指定 Schema 的合法 JSON 对象，不要包含 Markdown 代码块或任何多余说明；所有 JSON 字符串值内部严禁出现英文双引号 "（如需引号请改用「」）。
        """
        // Volatile per-message anchorDate, feedbackExamples, userHint, OCR, and QR codes go in XML-fenced User Role.
        let resolvedFacts = facts ?? GroundedMessageFacts.extract(
            input: input,
            ocrText: ocrText,
            detectedQRCodes: detectedQRCodes
        )
        let userPrompt = buildCloudUserPromptBody(input: input, ocrText: resolvedFacts.ocrWithQR, facts: resolvedFacts)

        var payload: CloudExtractionPayload = try await withRetry(maxAttempts: 3) {
            let rawJSONString = try await self.invokeCloudProvider(
                settings: settings,
                apiKey: apiKey,
                systemPrompt: staticSystemPrompt,
                userText: userPrompt,
                imageURLs: input.imageURLs,
                maxTokens: 1536,
                schemaName: "deal_extraction",
                jsonSchema: extractionSchema
            )
            return try self.decodeJSONWithQuoteRepair(CloudExtractionPayload.self, from: rawJSONString)
        }
        var payloadType = payload.messageType?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        var effectiveIsDeal = Self.isActionableCloudVerdict(isDeal: payload.isDeal, messageType: payload.messageType)

        // Completion-reward recall hardening: quantized KV caches (e.g. 4-bit TurboQuant) occasionally misfile
        // an explicit campaign-completion reward carrying a redemption code or manual claim deadline as
        // `auto_credited_notice`. Run a single focused verification pass only on that exact contradiction.
        if !effectiveIsDeal && Self.isUnmistakableCompletionRewardWithManualAction(
            sender: input.sender,
            sourceText: "\(input.text)\n\(resolvedFacts.ocrWithQR)"
        ) {
            let verificationPrompt = """
            \(userPrompt)

            <verification_note>
            请重新核对：原文包含活动达标后发来的兑换码/券码或限时主动领取/兑换提示，且未声明自动入账无需操作。此类达标领奖通知不属于 auto_credited_notice；若确需用户主动领取或凭码兑换，请判为 actionable_deal（isDeal=true、offerKind=reward、isCompletionNotice=true）并完整提取优惠码、原活动简称与截止时间。
            </verification_note>
            """
            if let retriedRaw = try? await self.invokeCloudProvider(
                settings: settings,
                apiKey: apiKey,
                systemPrompt: staticSystemPrompt,
                userText: verificationPrompt,
                imageURLs: input.imageURLs,
                maxTokens: 1536,
                schemaName: "deal_extraction",
                jsonSchema: extractionSchema
            ),
               let retriedPayload = try? self.decodeJSONWithQuoteRepair(CloudExtractionPayload.self, from: retriedRaw) {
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

        return finalizeResult(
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
            precomputedFacts: resolvedFacts,
            policy: .forEngineMode(.cloudAPI)
        )
    }

    func splitOffersWithCloudAPI(
        promptBody: String,
        imageURLs: [URL],
        splitInstructions: String,
        settings: AppSettings
    ) async throws -> (cards: [(issuer: String, title: String, details: String)], fallbackSegments: [String]) {
        let apiKey = Self.resolveCloudAPIKey(for: settings)
        if apiKey.isEmpty && !(settings.cloudProvider == .openAICompatible && settings.isLocalOrLANEndpoint) {
            return ([], [])
        }
        let jsonPrompt = """
        \(splitInstructions)
        严格只返回合法 JSON 对象，字符串值内不要出现英文双引号 "：
        {"cards": [{"issuerName": "中国农业银行", "title": "活动1完整标题", "details": "该卡片的全部门槛、名额、时间，以及逐字保留的原始网址 https://...、兑换码或口令"}]}
        """
        let raw = try await invokeCloudProvider(
            settings: settings,
            apiKey: apiKey,
            systemPrompt: jsonPrompt,
            userText: promptBody,
            imageURLs: imageURLs,
            maxTokens: 1024,
            schemaName: "offer_split",
            jsonSchema: CloudJSONSchemaSpec.offerSplit()
        )
        let payload = try decodeJSONWithQuoteRepair(CloudOfferSplitPayload.self, from: raw)
        if let cards = payload.cards, !cards.isEmpty {
            return (cards.map { ($0.issuerName ?? "", $0.title ?? "", $0.details ?? "") }, [])
        }
        let segs = (payload.segments ?? [])
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.count >= 8 }
        return ([], segs.count >= 2 ? segs : [])
    }

    func judgeSameOfferWithCloudAPI(
        instructions: String,
        prompt: String,
        settings: AppSettings
    ) async throws -> Bool {
        let apiKey = Self.resolveCloudAPIKey(for: settings)
        if apiKey.isEmpty && !(settings.cloudProvider == .openAICompatible && settings.isLocalOrLANEndpoint) {
            return false
        }
        struct VerdictJSON: Decodable { let isSameOffer: Bool }
        let raw = try await invokeCloudProvider(
            settings: settings,
            apiKey: apiKey,
            systemPrompt: "\(instructions)\n严格只返回合法 JSON：{\"isSameOffer\": true} 或 {\"isSameOffer\": false}",
            userText: prompt,
            imageURLs: [],
            maxTokens: 64,
            schemaName: "duplicate_verdict",
            jsonSchema: CloudJSONSchemaSpec.duplicateVerdict()
        )
        return try decodeJSONWithQuoteRepair(VerdictJSON.self, from: raw).isSameOffer
    }

    func analyzeProgressWithCloudAPI(
        instructions: String,
        promptBody: String,
        imageURLs: [URL],
        ocrText: String,
        settings: AppSettings
    ) async throws -> ProgressUpdateResult {
        let apiKey = Self.resolveCloudAPIKey(for: settings)
        if apiKey.isEmpty && !(settings.cloudProvider == .openAICompatible && settings.isLocalOrLANEndpoint) {
            throw NSError(domain: "DealRadar.AI", code: 401, userInfo: [NSLocalizedDescriptionKey: "请先配置云端 API Key"])
        }
        let jsonPrompt = """
        \(instructions)
        严格只返回合法 JSON：{"currentValue": 数字或null, "targetValue": 数字或null, "isCompleted": true/false, "summaryNote": "简短总结"}
        """
        let raw = try await invokeCloudProvider(
            settings: settings,
            apiKey: apiKey,
            systemPrompt: jsonPrompt,
            userText: promptBody,
            imageURLs: imageURLs,
            maxTokens: 384,
            schemaName: "progress_extraction",
            jsonSchema: CloudJSONSchemaSpec.progress()
        )
        let payload = try decodeJSONWithQuoteRepair(CloudProgressPayload.self, from: raw)
        return ProgressUpdateResult(
            currentValue: payload.currentValue.flatMap { $0 >= 0 ? $0 : nil },
            targetValue: payload.targetValue.flatMap { $0 > 0 ? $0 : nil },
            isCompleted: payload.isCompleted ?? false,
            summaryNote: payload.summaryNote?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
            ocrText: ocrText
        )
    }
}
