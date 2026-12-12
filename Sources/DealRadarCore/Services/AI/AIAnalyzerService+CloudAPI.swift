import Foundation
import ImageIO
import UniformTypeIdentifiers

/// JSON Schema factories compatible with Anthropic `output_config.format`, OpenAI `json_schema` (`strict: true`),
/// and (via `toGeminiSchema`) Gemini `responseSchema`.
enum CloudJSONSchemaSpec {
    static func extraction() -> [String: Any] {
        [
            "type": "object",
            "additionalProperties": false,
            "properties": [
                "messageType": [
                    "type": "string",
                    "enum": [
                        "actionable_deal",
                        "card_or_limit_ad",
                        "enrollment_receipt",
                        "auto_credited_notice",
                        "insurance_or_wealth",
                        "other_noise"
                    ]
                ],
                "isDeal": ["type": "boolean"],
                "offerKind": ["type": "string", "enum": ["campaign", "reward", ""]],
                "recurrence": ["type": "string", "enum": ["one_time", "daily", "weekly", "monthly", ""]],
                "recurrenceNote": ["type": "string"],
                "progressUnit": ["type": "string", "enum": ["cny", "usd", "count", "points", "checklist", ""]],
                "targetValue": ["type": "number"],
                "tiersSummary": ["type": "array", "items": ["type": "string"]],
                "rewardDescription": ["type": "string"],
                "payoutTiming": ["type": "string"],
                "isCompletionNotice": ["type": "boolean"],
                "completedCampaignHint": ["type": "string"],
                "confidence": ["type": "number"],
                "reason": ["type": "string"],
                "domain": ["type": "string", "enum": ["银行", "卡组织", "支付平台", "航司", ""]],
                "issuerName": ["type": "string"],
                "title": ["type": "string"],
                "benefitSummary": ["type": "string"],
                "conditions": ["type": "array", "items": ["type": "string"]],
                "startTime": ["type": "string"],
                "expireTime": ["type": "string"],
                "rawTimeText": ["type": "string"],
                "codesAndPassphrases": ["type": "array", "items": ["type": "string"]],
                "links": ["type": "array", "items": ["type": "string"]],
                "participationGuide": ["type": "string"]
            ],
            "required": [
                "messageType", "isDeal", "offerKind", "recurrence", "recurrenceNote",
                "progressUnit", "targetValue", "tiersSummary", "rewardDescription", "payoutTiming",
                "isCompletionNotice", "completedCampaignHint", "confidence", "reason",
                "domain", "issuerName", "title", "benefitSummary", "conditions",
                "startTime", "expireTime", "rawTimeText", "codesAndPassphrases", "links",
                "participationGuide"
            ]
        ]
    }

    static func batchTriage() -> [String: Any] {
        [
            "type": "object",
            "additionalProperties": false,
            "properties": [
                "hits": ["type": "array", "items": ["type": "integer"]]
            ],
            "required": ["hits"]
        ]
    }

    static func singleTriage() -> [String: Any] {
        [
            "type": "object",
            "additionalProperties": false,
            "properties": [
                "isDeal": ["type": "boolean"]
            ],
            "required": ["isDeal"]
        ]
    }

    static func offerSplit() -> [String: Any] {
        [
            "type": "object",
            "additionalProperties": false,
            "properties": [
                "cards": [
                    "type": "array",
                    "items": [
                        "type": "object",
                        "additionalProperties": false,
                        "properties": [
                            "issuerName": ["type": "string"],
                            "title": ["type": "string"],
                            "details": ["type": "string"]
                        ],
                        "required": ["issuerName", "title", "details"]
                    ]
                ]
            ],
            "required": ["cards"]
        ]
    }

    static func duplicateVerdict() -> [String: Any] {
        [
            "type": "object",
            "additionalProperties": false,
            "properties": [
                "isSameOffer": ["type": "boolean"]
            ],
            "required": ["isSameOffer"]
        ]
    }

    static func progress() -> [String: Any] {
        [
            "type": "object",
            "additionalProperties": false,
            "properties": [
                "currentValue": ["type": ["number", "null"]],
                "targetValue": ["type": ["number", "null"]],
                "isCompleted": ["type": "boolean"],
                "summaryNote": ["type": "string"]
            ],
            "required": ["currentValue", "targetValue", "isCompleted", "summaryNote"]
        ]
    }

    /// Converts a standard JSON Schema into Gemini's OpenAPI 3.0 `responseSchema` subset
    /// (removes `additionalProperties` and converts `["number", "null"]` unions to `type: "number", nullable: true`).
    static func toGeminiSchema(_ node: [String: Any]) -> [String: Any] {
        var out: [String: Any] = [:]
        for (key, value) in node {
            if key == "additionalProperties" { continue }
            if key == "type", let arr = value as? [String] {
                let nonNull = arr.filter { $0 != "null" }
                out["type"] = nonNull.first ?? "string"
                if arr.contains("null") {
                    out["nullable"] = true
                }
            } else if let dict = value as? [String: Any] {
                out[key] = toGeminiSchema(dict)
            } else {
                out[key] = value
            }
        }
        return out
    }
}

extension AIAnalyzerService {
    static func resolveCloudAPIKey(for settings: AppSettings) -> String {
        if settings.cloudProvider == .openAICompatible && settings.isLocalOrLANEndpoint,
           ProcessInfo.processInfo.environment["DEALRADAR_SKIP_KEYCHAIN_LAN"] == "1" {
            return ProcessInfo.processInfo.environment["DEALRADAR_LAN_API_KEY"] ?? ""
        }
        return KeychainService.loadAPIKey(for: settings.cloudProvider)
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
        guard !items.isEmpty else { return [] }

        // Deterministic pre-filter: pure transaction/balance alerts skip Stage-1 Cloud API calls entirely.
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
            return finalResults.map { $0 ?? .success(false) }
        }

        let apiKey = Self.resolveCloudAPIKey(for: settings)
        if apiKey.isEmpty && !(settings.cloudProvider == .openAICompatible && settings.isLocalOrLANEndpoint) {
            let err = NSError(domain: "DealRadar.AI", code: 401, userInfo: [
                NSLocalizedDescriptionKey: "尚未配置 \(settings.cloudProvider.displayName) 的 API Key，请前往「设置 → AI 引擎」填写"
            ])
            for idx in llmIndices { finalResults[idx] = .failure(err) }
            return finalResults.map { $0 ?? .failure(err) }
        }

        if llmItems.count == 1 {
            let singleBody = Self.formatFencedBatchMessages(llmItems)
            finalResults[llmIndices[0]] = await singleTriageWithCloudAPI(text: singleBody, apiKey: apiKey, settings: settings)
            return finalResults.map { $0 ?? .success(false) }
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
                return finalResults.map { $0 ?? .success(false) }
            }
            if let mappedItems = payload.items {
                var mapped: [Int: Bool] = [:]
                for item in mappedItems where item.id >= 1 && item.id <= llmItems.count {
                    mapped[item.id] = item.isDeal
                }
                for (pos, origIdx) in llmIndices.enumerated() {
                    if let verdict = mapped[pos + 1] {
                        finalResults[origIdx] = .success(verdict)
                    } else {
                        let singleBody = Self.formatFencedBatchMessages([llmItems[pos]])
                        finalResults[origIdx] = await singleTriageWithCloudAPI(text: singleBody, apiKey: apiKey, settings: settings)
                    }
                }
                return finalResults.map { $0 ?? .success(false) }
            }
            throw NSError(domain: "DealRadar.AI", code: 422, userInfo: [NSLocalizedDescriptionKey: "批量快筛缺少 hits 字段"])
        } catch {
            for (pos, origIdx) in llmIndices.enumerated() {
                let singleBody = Self.formatFencedBatchMessages([llmItems[pos]])
                finalResults[origIdx] = await singleTriageWithCloudAPI(text: singleBody, apiKey: apiKey, settings: settings)
            }
            return finalResults.map { $0 ?? .success(false) }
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

    // MARK: - User-Configured Cloud AI APIs

    /// Evaluates whether a Cloud/LAN extraction verdict is actionable.
    /// Rejects explicit exclusion types while tolerating models that emit `"reward"` or `"campaign"` in `messageType`.
    static func isActionableCloudVerdict(isDeal: Bool, messageType: String?) -> Bool {
        let nonActionableTypes: Set<String> = [
            "card_or_limit_ad", "card_apply_ad", "enrollment_receipt",
            "auto_credited_notice", "insurance_or_wealth", "other_noise"
        ]
        let payloadType = messageType?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        return isDeal && !nonActionableTypes.contains(payloadType)
    }

    func analyzeWithCloudAPI(
        input: DealAnalysisInput,
        ocrText: String,
        detectedQRCodes: [DetectedQRCode],
        settings: AppSettings,
        overrideKey: String? = nil
    ) async throws -> DealAnalysisResult {
        let apiKey = overrideKey ?? Self.resolveCloudAPIKey(for: settings)
        if apiKey.isEmpty && !(settings.cloudProvider == .openAICompatible && settings.isLocalOrLANEndpoint) {
            throw NSError(domain: "DealRadar.AI", code: 401, userInfo: [
                NSLocalizedDescriptionKey: "尚未配置 \(settings.cloudProvider.displayName) 的 API Key，请前往「设置 → AI 引擎」填写"
            ])
        }

        // Static System Prompt (zero per-message timestamps/feedback -> maximizes Anthropic & OpenAI prompt cache hits).
        let staticSystemPrompt = """
        \(buildStaticSystemInstructions(settings: settings))

        严格只返回符合指定 Schema 的合法 JSON 对象，不要包含 Markdown 代码块或任何多余说明；所有 JSON 字符串值内部严禁出现英文双引号 "（如需引号请改用「」）。
        """
        // Volatile per-message anchorDate, feedbackExamples, userHint, OCR, and QR codes go in XML-fenced User Role.
        let qrAppendix = detectedQRCodes.isEmpty
            ? ""
            : "\n\n【海报二维码识别结果】\n" + detectedQRCodes.map(\.payload).joined(separator: "\n")
        let userPrompt = buildCloudUserPromptBody(input: input, ocrText: ocrText + qrAppendix)

        let payload: CloudExtractionPayload = try await withRetry(maxAttempts: 3) {
            let rawJSONString = try await self.invokeCloudProvider(
                settings: settings,
                apiKey: apiKey,
                systemPrompt: staticSystemPrompt,
                userText: userPrompt,
                imageURLs: input.imageURLs,
                maxTokens: 1536,
                schemaName: "deal_extraction",
                jsonSchema: CloudJSONSchemaSpec.extraction()
            )
            return try self.decodeJSONWithQuoteRepair(CloudExtractionPayload.self, from: rawJSONString)
        }
        let payloadType = payload.messageType?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        let effectiveIsDeal = Self.isActionableCloudVerdict(isDeal: payload.isDeal, messageType: payload.messageType)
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
            providerName: providerLabel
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
        {"cards": [{"issuerName": "中国农业银行", "title": "活动1完整标题", "details": "该卡片的全部门槛、名额与时间"}]}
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

    // MARK: - Provider Dispatch & HTTP Transports

    func invokeCloudProvider(
        settings: AppSettings,
        apiKey: String,
        systemPrompt: String,
        userText: String,
        imageURLs: [URL],
        maxTokens: Int,
        schemaName: String? = nil,
        jsonSchema: [String: Any]? = nil
    ) async throws -> String {
        // When configured for text-only upstream (`ocrTextOnlyToCloud`), skip sending raw images (OCR + QR text
        // is already embedded in `userText`) so LAN/text-only servers avoid wasted HTTP 400 vision roundtrips.
        let effectiveImageURLs: [URL] = (settings.cloudVisionStrategy == .ocrTextOnlyToCloud) ? [] : imageURLs
        switch settings.cloudProvider {
        case .openAICompatible:
            return try await callOpenAICompatible(
                baseURL: settings.cloudBaseURL,
                model: settings.cloudModel,
                apiKey: apiKey,
                systemPrompt: systemPrompt,
                userText: userText,
                imageURLs: effectiveImageURLs,
                isLocalOrLAN: settings.isLocalOrLANEndpoint,
                maxTokens: maxTokens,
                schemaName: schemaName,
                jsonSchema: jsonSchema
            )
        case .anthropic:
            return try await callAnthropic(
                baseURL: settings.cloudBaseURL,
                model: settings.cloudModel,
                apiKey: apiKey,
                systemPrompt: systemPrompt,
                userText: userText,
                imageURLs: effectiveImageURLs,
                maxTokens: maxTokens,
                jsonSchema: jsonSchema
            )
        case .gemini:
            return try await callGemini(
                baseURL: settings.cloudBaseURL,
                model: settings.cloudModel,
                apiKey: apiKey,
                systemPrompt: systemPrompt,
                userText: userText,
                imageURLs: effectiveImageURLs,
                maxTokens: maxTokens,
                jsonSchema: jsonSchema
            )
        }
    }

    /// Builds the OpenAI-compatible request body (exposed internally for unit testing).
    static func buildOpenAICompatibleBody(
        model: String,
        systemPrompt: String,
        userPayload: Any,
        maxTokens: Int,
        isLocalOrLAN: Bool,
        responseFormatMode: OpenAIResponseFormatMode,
        schemaName: String?,
        jsonSchema: [String: Any]?,
        includeQwenNoThinking: Bool
    ) -> [String: Any] {
        var body: [String: Any] = [
            "model": model,
            "max_tokens": maxTokens,
            "temperature": responseFormatMode == .plain ? 0.1 : 0,
            "messages": [
                ["role": "system", "content": systemPrompt],
                ["role": "user", "content": userPayload]
            ]
        ]
        switch responseFormatMode {
        case .strictSchema:
            if let schemaName, let jsonSchema {
                body["response_format"] = [
                    "type": "json_schema",
                    "json_schema": [
                        "name": schemaName,
                        "strict": true,
                        "schema": jsonSchema
                    ]
                ]
            } else {
                body["response_format"] = ["type": "json_object"]
            }
        case .jsonObject:
            body["response_format"] = ["type": "json_object"]
        case .plain:
            break
        }
        // Only send Qwen-specific `chat_template_kwargs` on local/LAN endpoints running a Qwen model,
        // avoiding HTTP 400 rejections on strict OpenAI-compatible proxies (LiteLLM, LM Studio, Ollama, etc.).
        if includeQwenNoThinking && isLocalOrLAN && model.lowercased().contains("qwen") {
            body["chat_template_kwargs"] = ["enable_thinking": false]
        }
        return body
    }

    enum OpenAIResponseFormatMode {
        case strictSchema
        case jsonObject
        case plain
    }

    private func callOpenAICompatible(
        baseURL: String,
        model: String,
        apiKey: String,
        systemPrompt: String,
        userText: String,
        imageURLs: [URL],
        isLocalOrLAN: Bool,
        maxTokens: Int = 1536,
        schemaName: String? = nil,
        jsonSchema: [String: Any]? = nil
    ) async throws -> String {
        let base = baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let url = URL(string: "\(base)/chat/completions") else {
            throw NSError(domain: "DealRadar.AI", code: 400, userInfo: [NSLocalizedDescriptionKey: "无效的 Base URL"])
        }

        let normalizedImages: [(mimeType: String, base64: String)] = imageURLs.prefix(3).compactMap {
            Self.encodeImageForCloudVision(at: $0)
        }

        func sendRequest(
            includeImages: Bool,
            formatMode: OpenAIResponseFormatMode,
            includeQwenNoThinking: Bool
        ) async throws -> (Data, URLResponse) {
            let userPayload: Any
            if includeImages && !normalizedImages.isEmpty {
                var blocks: [[String: Any]] = [["type": "text", "text": userText]]
                for img in normalizedImages {
                    blocks.append([
                        "type": "image_url",
                        "image_url": ["url": "data:\(img.mimeType);base64,\(img.base64)"]
                    ])
                }
                userPayload = blocks
            } else {
                userPayload = userText
            }

            let body = Self.buildOpenAICompatibleBody(
                model: model,
                systemPrompt: systemPrompt,
                userPayload: userPayload,
                maxTokens: maxTokens,
                isLocalOrLAN: isLocalOrLAN,
                responseFormatMode: formatMode,
                schemaName: schemaName,
                jsonSchema: jsonSchema,
                includeQwenNoThinking: includeQwenNoThinking
            )

            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.timeoutInterval = 90
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            if !apiKey.isEmpty {
                request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
            }
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            return try await cloudURLSession.data(for: request)
        }

        var includeImages = !normalizedImages.isEmpty
        var formatMode: OpenAIResponseFormatMode = (schemaName != nil && jsonSchema != nil) ? .strictSchema : .jsonObject
        var includeQwen = true

        var (data, response) = try await sendRequest(
            includeImages: includeImages,
            formatMode: formatMode,
            includeQwenNoThinking: includeQwen
        )
        // 1. If a text-only LAN server rejects `image_url`, seamlessly retry with local OCR text only.
        if includeImages, let http = response as? HTTPURLResponse, http.statusCode == 400 || http.statusCode == 422 {
            includeImages = false
            (data, response) = try await sendRequest(
                includeImages: false,
                formatMode: formatMode,
                includeQwenNoThinking: includeQwen
            )
        }
        // 2. If server rejects `json_schema` or `chat_template_kwargs`, downgrade to `json_object` without custom kwargs.
        if let http = response as? HTTPURLResponse, (http.statusCode == 400 || http.statusCode == 422 || http.statusCode == 502),
           formatMode == .strictSchema || includeQwen {
            formatMode = .jsonObject
            includeQwen = false
            (data, response) = try await sendRequest(
                includeImages: includeImages,
                formatMode: .jsonObject,
                includeQwenNoThinking: false
            )
        }
        // 3. Final fallback: plain text JSON without `response_format`.
        if let http = response as? HTTPURLResponse, (http.statusCode == 400 || http.statusCode == 422 || http.statusCode == 502) {
            (data, response) = try await sendRequest(
                includeImages: includeImages,
                formatMode: .plain,
                includeQwenNoThinking: false
            )
        }
        try validateHTTP(response: response, data: data)

        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = root["choices"] as? [[String: Any]],
              let message = choices.first?["message"] as? [String: Any],
              let content = message["content"] as? String else {
            throw NSError(domain: "DealRadar.AI", code: 500, userInfo: [NSLocalizedDescriptionKey: "无法解析 OpenAI 兼容接口响应"])
        }
        return content
    }

    /// Builds the Anthropic Messages API body using `output_config.format` (native structured outputs),
    /// `output_config.effort = "low"`, and ephemeral prompt caching on the static system prompt.
    /// Does NOT send `temperature`/`top_p` or forced `tool_choice` (rejected with 400 on Claude 5/5.5 models).
    static func buildAnthropicRequestBody(
        model: String,
        systemPrompt: String,
        contentBlocks: [[String: Any]],
        maxTokens: Int,
        jsonSchema: [String: Any]?
    ) -> [String: Any] {
        var outputConfig: [String: Any] = [
            "effort": "low"
        ]
        if let jsonSchema {
            outputConfig["format"] = [
                "type": "json_schema",
                "schema": jsonSchema
            ]
        }

        return [
            "model": model,
            // Provide sufficient headroom alongside adaptive thinking so structured JSON is never clipped.
            "max_tokens": max(maxTokens, 2048),
            "output_config": outputConfig,
            "system": [
                [
                    "type": "text",
                    "text": systemPrompt,
                    "cache_control": ["type": "ephemeral"]
                ]
            ],
            "messages": [
                ["role": "user", "content": contentBlocks]
            ]
        ]
    }

    private func callAnthropic(
        baseURL: String,
        model: String,
        apiKey: String,
        systemPrompt: String,
        userText: String,
        imageURLs: [URL],
        maxTokens: Int = 1536,
        jsonSchema: [String: Any]? = nil
    ) async throws -> String {
        let base = baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let url = URL(string: "\(base)/v1/messages") else {
            throw NSError(domain: "DealRadar.AI", code: 400, userInfo: [NSLocalizedDescriptionKey: "无效的 Anthropic Base URL"])
        }

        var contentBlocks: [[String: Any]] = []
        for imageURL in imageURLs.prefix(3) {
            if let img = Self.encodeImageForCloudVision(at: imageURL) {
                contentBlocks.append([
                    "type": "image",
                    "source": [
                        "type": "base64",
                        "media_type": img.mimeType,
                        "data": img.base64
                    ]
                ])
            }
        }
        contentBlocks.append(["type": "text", "text": userText])

        let body = Self.buildAnthropicRequestBody(
            model: model,
            systemPrompt: systemPrompt,
            contentBlocks: contentBlocks,
            maxTokens: maxTokens,
            jsonSchema: jsonSchema
        )

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 60
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        request.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await cloudURLSession.data(for: request)
        try validateHTTP(response: response, data: data)

        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw NSError(domain: "DealRadar.AI", code: 500, userInfo: [NSLocalizedDescriptionKey: "无法解析 Anthropic API 响应"])
        }
        if let stopReason = root["stop_reason"] as? String {
            if stopReason == "refusal" {
                throw NSError(domain: "DealRadar.AI", code: 422, userInfo: [NSLocalizedDescriptionKey: "Anthropic 模型拒绝处理该消息内容（stop_reason=refusal）"])
            }
            if stopReason == "max_tokens" {
                throw NSError(domain: "DealRadar.AI", code: 500, userInfo: [NSLocalizedDescriptionKey: "Anthropic 响应因 max_tokens 被截断"])
            }
        }
        guard let blocks = root["content"] as? [[String: Any]],
              let text = blocks.first(where: { ($0["type"] as? String) == "text" })?["text"] as? String else {
            throw NSError(domain: "DealRadar.AI", code: 500, userInfo: [NSLocalizedDescriptionKey: "无法解析 Anthropic API 文本内容"])
        }
        return text
    }

    /// Builds the Gemini `generateContent` request body with `maxOutputTokens`, deterministic `temperature: 0`,
    /// and OpenAPI-compatible `responseSchema` (exposed internally for unit testing).
    static func buildGeminiRequestBody(
        systemPrompt: String,
        parts: [[String: Any]],
        maxTokens: Int,
        jsonSchema: [String: Any]?
    ) -> [String: Any] {
        var generationConfig: [String: Any] = [
            "responseMimeType": "application/json",
            "maxOutputTokens": maxTokens,
            "temperature": 0
        ]
        if let jsonSchema {
            generationConfig["responseSchema"] = CloudJSONSchemaSpec.toGeminiSchema(jsonSchema)
        }
        return [
            "system_instruction": ["parts": [["text": systemPrompt]]],
            "contents": [["role": "user", "parts": parts]],
            "generationConfig": generationConfig
        ]
    }

    private func callGemini(
        baseURL: String,
        model: String,
        apiKey: String,
        systemPrompt: String,
        userText: String,
        imageURLs: [URL],
        maxTokens: Int = 1536,
        jsonSchema: [String: Any]? = nil
    ) async throws -> String {
        guard let url = Self.buildGeminiEndpointURL(baseURL: baseURL, model: model) else {
            throw NSError(domain: "DealRadar.AI", code: 400, userInfo: [NSLocalizedDescriptionKey: "无效的 Gemini URL"])
        }

        var parts: [[String: Any]] = [["text": userText]]
        for imageURL in imageURLs.prefix(3) {
            if let img = Self.encodeImageForCloudVision(at: imageURL) {
                parts.append([
                    "inline_data": [
                        "mime_type": img.mimeType,
                        "data": img.base64
                    ]
                ])
            }
        }

        let body = Self.buildGeminiRequestBody(
            systemPrompt: systemPrompt,
            parts: parts,
            maxTokens: maxTokens,
            jsonSchema: jsonSchema
        )

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 60
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await cloudURLSession.data(for: request)
        try validateHTTP(response: response, data: data)

        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let candidates = root["candidates"] as? [[String: Any]],
              let content = candidates.first?["content"] as? [String: Any],
              let responseParts = content["parts"] as? [[String: Any]],
              let text = responseParts.first?["text"] as? String else {
            throw NSError(domain: "DealRadar.AI", code: 500, userInfo: [NSLocalizedDescriptionKey: "无法解析 Gemini API 响应"])
        }
        return text
    }

    /// Builds the Gemini REST endpoint URL without embedding the API key in the query string.
    public static func buildGeminiEndpointURL(baseURL: String, model: String) -> URL? {
        let base = baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return URL(string: "\(base)/v1beta/models/\(model):generateContent")
    }

    // MARK: - Cloud Vision Image Normalization

    /// Normalizes any local image (including HEIC, HEIF, TIFF, PNG, WebP, JPEG) by applying EXIF orientation,
    /// downscaling the longest edge to `maxPixelDimension` (default 1568px), and encoding as compact JPEG
    /// so Cloud Vision APIs never reject HEIC/TIFF or exceed the 5 MB image ceiling.
    static func encodeImageForCloudVision(
        at url: URL,
        maxPixelDimension: Int = 1568,
        jpegQuality: Double = 0.82
    ) -> (mimeType: String, base64: String)? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            return nil
        }
        let thumbOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelDimension
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary) else {
            return nil
        }
        let mutableData = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            mutableData as CFMutableData,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else {
            return nil
        }
        let encodeOptions: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: jpegQuality
        ]
        CGImageDestinationAddImage(destination, cgImage, encodeOptions as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            return nil
        }
        return ("image/jpeg", (mutableData as Data).base64EncodedString())
    }

    // MARK: - JSON Quote Repair, Retry & HTTP Utilities

    private func extractJSONObject(from raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let start = trimmed.firstIndex(of: "{"), let end = trimmed.lastIndex(of: "}") {
            return String(trimmed[start...end])
        }
        return trimmed
    }

    func decodeJSONWithQuoteRepair<T: Decodable>(_ type: T.Type, from raw: String) throws -> T {
        let cleaned = extractJSONObject(from: raw)
        guard let data = cleaned.data(using: .utf8) else {
            throw NSError(domain: "DealRadar.AI", code: 422, userInfo: [NSLocalizedDescriptionKey: "API 返回了无效的 UTF-8 内容"])
        }
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            let repaired = Self.repairUnescapedQuotesInJSON(cleaned)
            guard repaired != cleaned, let repairedData = repaired.data(using: .utf8) else {
                throw error
            }
            return try JSONDecoder().decode(type, from: repairedData)
        }
    }

    /// Escapes unescaped ASCII double quotes that LLMs occasionally emit inside JSON string values
    /// (for example when rewriting Chinese quotes “我的” into `"我的"` inside `"participationGuide"`).
    public static func repairUnescapedQuotesInJSON(_ json: String) -> String {
        let chars = Array(json)
        let count = chars.count
        var output = String()
        output.reserveCapacity(count + 16)

        enum Container { case object, array }
        var stack: [Container] = []
        var expectingKey = false
        var inString = false
        var currentStringIsKey = false
        var escaped = false

        func nextNonWhitespaceIndex(after idx: Int) -> Int? {
            var j = idx + 1
            while j < count {
                let ch = chars[j]
                if ch != " " && ch != "\t" && ch != "\r" && ch != "\n" {
                    return j
                }
                j += 1
            }
            return nil
        }

        func isValidJSONValueStart(_ ch: Character) -> Bool {
            ch == "\"" || ch == "{" || ch == "[" || ch == "-" || ch == "t" || ch == "f" || ch == "n" || (ch >= "0" && ch <= "9")
        }

        for i in 0..<count {
            let ch = chars[i]
            if inString {
                if escaped {
                    output.append(ch)
                    escaped = false
                    continue
                }
                if ch == "\\" {
                    output.append(ch)
                    escaped = true
                    continue
                }
                if ch == "\n" {
                    output.append("\\n")
                    continue
                }
                if ch == "\r" {
                    continue
                }
                if ch == "\"" {
                    var isClosingQuote = false
                    if let nextIdx = nextNonWhitespaceIndex(after: i) {
                        let nextCh = chars[nextIdx]
                        if currentStringIsKey {
                            isClosingQuote = (nextCh == ":")
                        } else if nextCh == "}" || nextCh == "]" {
                            isClosingQuote = true
                        } else if nextCh == "," {
                            if let afterCommaIdx = nextNonWhitespaceIndex(after: nextIdx) {
                                let afterCommaCh = chars[afterCommaIdx]
                                if stack.last == .object {
                                    isClosingQuote = (afterCommaCh == "\"")
                                } else {
                                    isClosingQuote = isValidJSONValueStart(afterCommaCh)
                                }
                            }
                        }
                    } else {
                        isClosingQuote = true
                    }

                    if isClosingQuote {
                        output.append(ch)
                        inString = false
                        currentStringIsKey = false
                    } else {
                        output.append("\\\"")
                    }
                } else {
                    output.append(ch)
                }
            } else {
                output.append(ch)
                switch ch {
                case "{":
                    stack.append(.object)
                    expectingKey = true
                case "[":
                    stack.append(.array)
                    expectingKey = false
                case "}", "]":
                    _ = stack.popLast()
                    expectingKey = false
                case ":":
                    expectingKey = false
                case ",":
                    expectingKey = (stack.last == .object)
                case "\"":
                    inString = true
                    currentStringIsKey = expectingKey
                    expectingKey = false
                default:
                    break
                }
            }
        }
        return output
    }

    /// Retries transient API timeouts, 429/5xx HTTP failures, and malformed JSON responses with jittered
    /// exponential backoff while immediately honoring `Task` cancellation.
    private func withRetry<T>(
        maxAttempts: Int = 3,
        baseDelayNanoseconds: UInt64 = 800_000_000,
        operation: () async throws -> T
    ) async throws -> T {
        var lastError: Error?
        let attempts = max(1, maxAttempts)
        for attempt in 1...attempts {
            try Task.checkCancellation()
            do {
                return try await operation()
            } catch {
                lastError = error
                if attempt == attempts || !shouldRetry(error) {
                    throw error
                }
                let expDelay = baseDelayNanoseconds * UInt64(1 << (attempt - 1))
                // Apply ±25% jitter to prevent synchronized 429 thundering herds across concurrent workers.
                let jitterFactor = Double.random(in: 0.75...1.25)
                let jitteredDelay = UInt64(Double(expDelay) * jitterFactor)
                try await Task.sleep(nanoseconds: jitteredDelay)
            }
        }
        throw lastError ?? NSError(domain: "DealRadar.AI", code: 500, userInfo: [NSLocalizedDescriptionKey: "未知重试错误"])
    }

    private func shouldRetry(_ error: Error) -> Bool {
        if error is CancellationError { return false }
        let nsError = error as NSError
        // Do not retry auth/config/refusal errors (400/401/403/404/422/501).
        if nsError.domain == "DealRadar.AI", [400, 401, 403, 404, 422, 501, 503].contains(nsError.code) {
            return nsError.code == 503
        }
        return true
    }

    private func validateHTTP(response: URLResponse, data: Data) throws {
        guard let http = response as? HTTPURLResponse else { return }
        guard (200..<300).contains(http.statusCode) else {
            let rawSnippet = String(data: data, encoding: .utf8)?.prefix(200) ?? ""
            let safeSnippet = Self.scrubSecretsFromErrorSnippet(String(rawSnippet))
            let hint: String
            switch http.statusCode {
            case 401, 403: hint = "API Key 无效或无权限（HTTP \(http.statusCode)）"
            case 429: hint = "API 请求频率或额度超限（HTTP 429）"
            default: hint = "API 请求失败（HTTP \(http.statusCode)）：\(safeSnippet)"
            }
            throw NSError(domain: "DealRadar.AI", code: http.statusCode, userInfo: [NSLocalizedDescriptionKey: hint])
        }
    }

    private static func scrubSecretsFromErrorSnippet(_ text: String) -> String {
        guard let regex = try? NSRegularExpression(
            pattern: #"(?:sk-[A-Za-z0-9_\-]{12,}|Bearer\s+[A-Za-z0-9_\-\.]{12,}|AIza[0-9A-Za-z_\-]{20,})"#
        ) else {
            return text
        }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.stringByReplacingMatches(in: text, range: range, withTemplate: "[REDACTED_KEY]")
    }
}
