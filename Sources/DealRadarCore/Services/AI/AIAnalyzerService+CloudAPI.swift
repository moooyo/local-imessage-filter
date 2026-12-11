import Foundation

extension AIAnalyzerService {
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
        let instructions = buildInstructions(settings: settings, anchorDate: Date(), userHint: nil)
        let result = try await analyzeWithCloudAPI(
            input: sample,
            ocrText: "",
            detectedQRCodes: [],
            instructions: instructions,
            settings: settings,
            overrideKey: trimmedKey
        )
        return "连接成功（\(result.providerName)）"
    }

    /// Compact batch Stage-1 triage for Cloud / LAN AI APIs (`{"hits":[2,5]}`).
    /// Returns only hit indices (~1.5 output tokens/msg instead of ~10) for 2-3x faster throughput,
    /// while falling back per item if the batch call fails or returns malformed JSON.
    public func triageChunkWithCloudAPI(
        texts: [String],
        settings: AppSettings
    ) async -> [Result<Bool, Error>] {
        guard !texts.isEmpty else { return [] }
        let apiKey = KeychainService.loadAPIKey(for: settings.cloudProvider)
        if apiKey.isEmpty && !(settings.cloudProvider == .openAICompatible && settings.isLocalOrLANEndpoint) {
            let err = NSError(domain: "DealRadar.AI", code: 401, userInfo: [
                NSLocalizedDescriptionKey: "尚未配置 \(settings.cloudProvider.displayName) 的 API Key，请前往「设置 → AI 引擎」填写"
            ])
            return Array(repeating: .failure(err), count: texts.count)
        }

        if texts.count == 1 {
            return [await singleTriageWithCloudAPI(text: texts[0], apiKey: apiKey, settings: settings)]
        }

        let systemPrompt = """
        \(buildTriageInstructions(settings: settings))
        下面共有 \(texts.count) 条带局部编号（1 到 \(texts.count)）的短信，请逐条独立判断。
        只返回命中目标优惠的编号数组（全部非目标优惠时返回空数组 []）。严格只输出合法 JSON 对象，不要包含 Markdown 代码块或任何多余文字：
        {"hits": [2, 5]}
        """
        let userText = texts.enumerated()
            .map { "\($0.offset + 1). \($0.element)" }
            .joined(separator: "\n")

        do {
            let raw = try await invokeCloudProvider(
                settings: settings,
                apiKey: apiKey,
                systemPrompt: systemPrompt,
                userText: userText,
                imageURLs: [],
                maxTokens: max(80, texts.count * 8)
            )
            let payload = try decodeJSONWithQuoteRepair(CloudBatchTriagePayload.self, from: raw)
            if let hits = payload.hits {
                let hitSet = Set(hits.filter { $0 >= 1 && $0 <= texts.count })
                return (1...texts.count).map { .success(hitSet.contains($0)) }
            }
            if let items = payload.items {
                var mapped: [Int: Bool] = [:]
                for item in items where item.id >= 1 && item.id <= texts.count {
                    mapped[item.id] = item.isDeal
                }
                var results: [Result<Bool, Error>] = []
                results.reserveCapacity(texts.count)
                for idx in 0..<texts.count {
                    if let verdict = mapped[idx + 1] {
                        results.append(.success(verdict))
                    } else {
                        results.append(await singleTriageWithCloudAPI(text: texts[idx], apiKey: apiKey, settings: settings))
                    }
                }
                return results
            }
            throw NSError(domain: "DealRadar.AI", code: 422, userInfo: [NSLocalizedDescriptionKey: "批量快筛缺少 hits 字段"])
        } catch {
            var results: [Result<Bool, Error>] = []
            results.reserveCapacity(texts.count)
            for text in texts {
                results.append(await singleTriageWithCloudAPI(text: text, apiKey: apiKey, settings: settings))
            }
            return results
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
                    maxTokens: 32
                )
                return try self.decodeJSONWithQuoteRepair(CloudSingleTriagePayload.self, from: raw)
            }
            return .success(payload.isDeal)
        } catch {
            return .failure(error)
        }
    }

    // MARK: - User-Configured Cloud AI APIs

    func analyzeWithCloudAPI(
        input: DealAnalysisInput,
        ocrText: String,
        detectedQRCodes: [DetectedQRCode],
        instructions: String,
        settings: AppSettings,
        overrideKey: String? = nil
    ) async throws -> DealAnalysisResult {
        let apiKey = overrideKey ?? KeychainService.loadAPIKey(for: settings.cloudProvider)
        if apiKey.isEmpty && !(settings.cloudProvider == .openAICompatible && settings.isLocalOrLANEndpoint) {
            throw NSError(domain: "DealRadar.AI", code: 401, userInfo: [
                NSLocalizedDescriptionKey: "尚未配置 \(settings.cloudProvider.displayName) 的 API Key，请前往「设置 → AI 引擎」填写"
            ])
        }

        let promptBody = buildPromptBody(input: input, ocrText: ocrText)
        let jsonInstruction = """
        \(instructions)

        严格只返回合法 JSON 对象，不要包含 Markdown 代码块或任何多余说明；所有 JSON 字符串值内部严禁出现英文双引号 "（如需引号请改用「」），字段结构如下：
        {
          "messageType": "actionable_deal|card_or_limit_ad|enrollment_receipt|auto_credited_notice|insurance_or_wealth|other_noise",
          "isDeal": true/false,
          "offerKind": "campaign|reward",
          "recurrence": "one_time|daily|weekly|monthly",
          "recurrenceNote": "周期补充说明或空字符串",
          "progressUnit": "cny|usd|count|points|checklist",
          "targetValue": 0,
          "tiersSummary": ["5000:奖励说明"],
          "rewardDescription": "达标奖励说明",
          "payoutTiming": "奖励发放时间或规则",
          "isCompletionNotice": false,
          "completedCampaignHint": "已达成的原活动名或空字符串",
          "confidence": 0.0-1.0,
          "reason": "一句话理由",
          "domain": "银行|卡组织|支付平台|航司",
          "issuerName": "规范机构名（如招商银行、中国农业银行、美国运通、Visa、万事达、微信支付、支付宝、抖音支付、云闪付、京东支付、美团支付、中国国航）",
          "title": "精炼标题",
          "benefitSummary": "核心优惠力度",
          "conditions": ["条件1"],
          "startTime": "YYYY-MM-DD HH:mm 或空字符串",
          "expireTime": "YYYY-MM-DD HH:mm 或空字符串",
          "rawTimeText": "原文时间描述",
          "codesAndPassphrases": ["优惠码或口令"],
          "links": ["完整URL"],
          "participationGuide": "一句简明参与方式，不要分步编号，无则空字符串"
        }
        """

        let payload: CloudExtractionPayload = try await withRetry(maxAttempts: 3) {
            let rawJSONString = try await self.invokeCloudProvider(
                settings: settings,
                apiKey: apiKey,
                systemPrompt: jsonInstruction,
                userText: promptBody,
                imageURLs: input.imageURLs,
                maxTokens: 1024
            )
            return try self.decodeJSONWithQuoteRepair(CloudExtractionPayload.self, from: rawJSONString)
        }
        let nonActionableTypes: Set<String> = [
            "card_or_limit_ad", "card_apply_ad", "enrollment_receipt",
            "auto_credited_notice", "insurance_or_wealth", "other_noise"
        ]
        let payloadType = payload.messageType?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        let effectiveIsDeal = payload.isDeal && !nonActionableTypes.contains(payloadType)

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
            reason: payload.reason ?? "",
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
        let apiKey = KeychainService.loadAPIKey(for: settings.cloudProvider)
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
            maxTokens: 768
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
        let apiKey = KeychainService.loadAPIKey(for: settings.cloudProvider)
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
            maxTokens: 32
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
        let apiKey = KeychainService.loadAPIKey(for: settings.cloudProvider)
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
            maxTokens: 256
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
        maxTokens: Int
    ) async throws -> String {
        switch settings.cloudProvider {
        case .openAICompatible:
            return try await callOpenAICompatible(
                baseURL: settings.cloudBaseURL,
                model: settings.cloudModel,
                apiKey: apiKey,
                systemPrompt: systemPrompt,
                userText: userText,
                imageURLs: imageURLs,
                isLocalOrLAN: settings.isLocalOrLANEndpoint,
                maxTokens: maxTokens
            )
        case .anthropic:
            return try await callAnthropic(
                baseURL: settings.cloudBaseURL,
                model: settings.cloudModel,
                apiKey: apiKey,
                systemPrompt: systemPrompt,
                userText: userText,
                imageURLs: imageURLs,
                maxTokens: maxTokens
            )
        case .gemini:
            return try await callGemini(
                baseURL: settings.cloudBaseURL,
                model: settings.cloudModel,
                apiKey: apiKey,
                systemPrompt: systemPrompt,
                userText: userText,
                imageURLs: imageURLs
            )
        }
    }

    private func callOpenAICompatible(
        baseURL: String,
        model: String,
        apiKey: String,
        systemPrompt: String,
        userText: String,
        imageURLs: [URL],
        isLocalOrLAN: Bool,
        maxTokens: Int = 1024
    ) async throws -> String {
        let base = baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let url = URL(string: "\(base)/chat/completions") else {
            throw NSError(domain: "DealRadar.AI", code: 400, userInfo: [NSLocalizedDescriptionKey: "无效的 Base URL"])
        }

        func sendRequest(includeImages: Bool, useJSONResponseFormat: Bool) async throws -> (Data, URLResponse) {
            let userPayload: Any
            if includeImages && !imageURLs.isEmpty {
                var blocks: [[String: Any]] = [["type": "text", "text": userText]]
                for imageURL in imageURLs.prefix(3) {
                    if let data = try? Data(contentsOf: imageURL) {
                        let mime = mimeType(for: imageURL)
                        blocks.append([
                            "type": "image_url",
                            "image_url": ["url": "data:\(mime);base64,\(data.base64EncodedString())"]
                        ])
                    }
                }
                userPayload = blocks
            } else {
                userPayload = userText
            }

            var body: [String: Any] = [
                "model": model,
                "max_tokens": maxTokens,
                "temperature": useJSONResponseFormat ? 0 : 0.1,
                "messages": [
                    ["role": "system", "content": systemPrompt],
                    ["role": "user", "content": userPayload]
                ]
            ]
            if useJSONResponseFormat {
                body["response_format"] = ["type": "json_object"]
            }
            if isLocalOrLAN {
                // Disable thinking tokens on local llama.cpp/vLLM Qwen models for deterministic low-latency JSON.
                body["chat_template_kwargs"] = ["enable_thinking": false]
            }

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

        var includeImages = !imageURLs.isEmpty
        var (data, response) = try await sendRequest(includeImages: includeImages, useJSONResponseFormat: true)
        // If a text-only LAN server rejects image_url with HTTP 400/422, seamlessly retry with local OCR text only.
        if includeImages, let http = response as? HTTPURLResponse, http.statusCode == 400 || http.statusCode == 422 {
            includeImages = false
            (data, response) = try await sendRequest(includeImages: false, useJSONResponseFormat: true)
        }
        // If a proxy/server fails strict server-side JSON validation (e.g. HTTP 502 structured_output_failed),
        // retry once without `response_format` and let client-side `extractJSONObject` parse it.
        if let http = response as? HTTPURLResponse, (http.statusCode == 502 || http.statusCode == 400 || http.statusCode == 422) {
            (data, response) = try await sendRequest(includeImages: includeImages, useJSONResponseFormat: false)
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

    private func callAnthropic(
        baseURL: String,
        model: String,
        apiKey: String,
        systemPrompt: String,
        userText: String,
        imageURLs: [URL],
        maxTokens: Int = 1024
    ) async throws -> String {
        let base = baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let url = URL(string: "\(base)/v1/messages") else {
            throw NSError(domain: "DealRadar.AI", code: 400, userInfo: [NSLocalizedDescriptionKey: "无效的 Anthropic Base URL"])
        }

        var contentBlocks: [[String: Any]] = []
        for imageURL in imageURLs.prefix(3) {
            if let data = try? Data(contentsOf: imageURL) {
                contentBlocks.append([
                    "type": "image",
                    "source": [
                        "type": "base64",
                        "media_type": mimeType(for: imageURL),
                        "data": data.base64EncodedString()
                    ]
                ])
            }
        }
        contentBlocks.append(["type": "text", "text": userText])

        let body: [String: Any] = [
            "model": model,
            "max_tokens": maxTokens,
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

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 45
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await cloudURLSession.data(for: request)
        try validateHTTP(response: response, data: data)

        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let blocks = root["content"] as? [[String: Any]],
              let text = blocks.first(where: { ($0["type"] as? String) == "text" })?["text"] as? String else {
            throw NSError(domain: "DealRadar.AI", code: 500, userInfo: [NSLocalizedDescriptionKey: "无法解析 Anthropic API 响应"])
        }
        return text
    }

    private func callGemini(
        baseURL: String,
        model: String,
        apiKey: String,
        systemPrompt: String,
        userText: String,
        imageURLs: [URL]
    ) async throws -> String {
        guard let url = Self.buildGeminiEndpointURL(baseURL: baseURL, model: model) else {
            throw NSError(domain: "DealRadar.AI", code: 400, userInfo: [NSLocalizedDescriptionKey: "无效的 Gemini URL"])
        }

        var parts: [[String: Any]] = [["text": userText]]
        for imageURL in imageURLs.prefix(3) {
            if let data = try? Data(contentsOf: imageURL) {
                parts.append([
                    "inline_data": [
                        "mime_type": mimeType(for: imageURL),
                        "data": data.base64EncodedString()
                    ]
                ])
            }
        }

        let body: [String: Any] = [
            "system_instruction": ["parts": [["text": systemPrompt]]],
            "contents": [["role": "user", "parts": parts]],
            "generationConfig": ["responseMimeType": "application/json"]
        ]

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 45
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

    /// Retries transient API timeouts, 429/5xx HTTP failures, and malformed JSON responses with exponential backoff.
    private func withRetry<T>(
        maxAttempts: Int = 3,
        baseDelayNanoseconds: UInt64 = 800_000_000,
        operation: () async throws -> T
    ) async throws -> T {
        var lastError: Error?
        let attempts = max(1, maxAttempts)
        for attempt in 1...attempts {
            if Task.isCancelled { throw CancellationError() }
            do {
                return try await operation()
            } catch {
                lastError = error
                if attempt == attempts || !shouldRetry(error) {
                    throw error
                }
                let delay = baseDelayNanoseconds * UInt64(1 << (attempt - 1))
                try? await Task.sleep(nanoseconds: delay)
            }
        }
        throw lastError ?? NSError(domain: "DealRadar.AI", code: 500, userInfo: [NSLocalizedDescriptionKey: "未知重试错误"])
    }

    private func shouldRetry(_ error: Error) -> Bool {
        if error is CancellationError { return false }
        let nsError = error as NSError
        // Do not retry auth/config errors (400/401/403/404).
        if nsError.domain == "DealRadar.AI", [400, 401, 403, 404, 501, 503].contains(nsError.code) {
            return nsError.code == 503
        }
        return true
    }

    private func validateHTTP(response: URLResponse, data: Data) throws {
        guard let http = response as? HTTPURLResponse else { return }
        guard (200..<300).contains(http.statusCode) else {
            let bodySnippet = String(data: data, encoding: .utf8)?.prefix(240) ?? ""
            let hint: String
            switch http.statusCode {
            case 401, 403: hint = "API Key 无效或无权限（HTTP \(http.statusCode)）"
            case 429: hint = "API 请求频率或额度超限（HTTP 429）"
            default: hint = "API 请求失败（HTTP \(http.statusCode)）：\(bodySnippet)"
            }
            throw NSError(domain: "DealRadar.AI", code: http.statusCode, userInfo: [NSLocalizedDescriptionKey: hint])
        }
    }

    private func mimeType(for url: URL) -> String {
        switch url.pathExtension.lowercased() {
        case "jpg", "jpeg": "image/jpeg"
        case "webp": "image/webp"
        case "gif": "image/gif"
        default: "image/png"
        }
    }
}
