import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Provider-agnostic HTTP transport & VLM image encoder for OpenAI-compatible, Anthropic, and Gemini APIs.
/// Zero Keychain calls and zero `ProcessInfo.environment` reads: all credentials and thinking options
/// are supplied explicitly via `AIExecutionConfig`.
public final class CloudHTTPTransport: Sendable {
    public enum OpenAIResponseFormatMode: Sendable {
        case strictSchema
        case jsonObject
        case plain
    }

    private let urlSession: URLSession
    public let executionConfig: AIExecutionConfig

    public init(
        executionConfig: AIExecutionConfig = AIExecutionConfig(),
        urlSession: URLSession? = nil
    ) {
        self.executionConfig = executionConfig
        if let urlSession {
            self.urlSession = urlSession
        } else {
            let cfg = URLSessionConfiguration.default
            cfg.httpMaximumConnectionsPerHost = 12
            cfg.timeoutIntervalForRequest = 180
            cfg.timeoutIntervalForResource = 300
            self.urlSession = URLSession(configuration: cfg)
        }
    }

    public func resolveAPIKey(for settings: AppSettings, overrideKey: String? = nil) -> String {
        if let overrideKey {
            return overrideKey
        }
        return executionConfig.apiKeyResolver(settings)
    }

    public func invoke(
        settings: AppSettings,
        apiKey: String,
        systemPrompt: String,
        userText: String,
        imageURLs: [URL],
        maxTokens: Int,
        schemaName: String? = nil,
        jsonSchema: [String: Any]? = nil,
        allowThinking: Bool = true
    ) async throws -> String {
        let effectiveImageURLs: [URL] = (settings.cloudVisionStrategy == .ocrTextOnlyToCloud) ? [] : imageURLs
        switch settings.cloudProvider {
        case .openAICompatible:
            let effectiveThinking: AIThinkingConfig = allowThinking
                ? settings.resolvedStage2ThinkingConfig(override: executionConfig.thinkingConfigProvider())
                : .disabled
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
                jsonSchema: jsonSchema,
                thinkingOptions: effectiveThinking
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

    /// Invokes a Stage-2 extraction request with optional local thinking enabled, automatically falling back
    /// to `allowThinking: false` (`off + strict json_schema`) if thinking-mode plain JSON decoding fails.
    public func invokeAndDecodeWithThinkingFallback<T: Decodable>(
        _ type: T.Type,
        settings: AppSettings,
        apiKey: String,
        systemPrompt: String,
        userText: String,
        imageURLs: [URL],
        maxTokens: Int,
        schemaName: String? = nil,
        jsonSchema: [String: Any]? = nil,
        maxAttempts: Int = 3
    ) async throws -> T {
        let stage2Thinking = settings.resolvedStage2ThinkingConfig(override: executionConfig.thinkingConfigProvider())
        let thinkingActive = settings.cloudProvider == .openAICompatible
            && settings.isLocalOrLANEndpoint
            && stage2Thinking.isThinkingEnabled

        guard thinkingActive else {
            return try await CloudJSONUtilities.withRetry(maxAttempts: maxAttempts) {
                let raw = try await invoke(
                    settings: settings,
                    apiKey: apiKey,
                    systemPrompt: systemPrompt,
                    userText: userText,
                    imageURLs: imageURLs,
                    maxTokens: maxTokens,
                    schemaName: schemaName,
                    jsonSchema: jsonSchema,
                    allowThinking: false
                )
                return try CloudJSONUtilities.decodeJSONWithQuoteRepair(type, from: raw)
            }
        }

        do {
            let raw = try await invoke(
                settings: settings,
                apiKey: apiKey,
                systemPrompt: systemPrompt,
                userText: userText,
                imageURLs: imageURLs,
                maxTokens: maxTokens,
                schemaName: schemaName,
                jsonSchema: jsonSchema,
                allowThinking: true
            )
            return try CloudJSONUtilities.decodeJSONWithQuoteRepair(type, from: raw)
        } catch {
            // If thinking mode hit token truncation or emitted malformed plain JSON, fall back immediately
            // to `off + strict json_schema` so extraction succeeds with zero parse failures.
            return try await CloudJSONUtilities.withRetry(maxAttempts: max(1, maxAttempts - 1)) {
                let fallbackRaw = try await invoke(
                    settings: settings,
                    apiKey: apiKey,
                    systemPrompt: systemPrompt,
                    userText: userText,
                    imageURLs: imageURLs,
                    maxTokens: maxTokens,
                    schemaName: schemaName,
                    jsonSchema: jsonSchema,
                    allowThinking: false
                )
                return try CloudJSONUtilities.decodeJSONWithQuoteRepair(type, from: fallbackRaw)
            }
        }
    }

    /// Builds the OpenAI-compatible request body (pure static function for unit testing).
    public static func buildOpenAICompatibleBody(
        model: String,
        systemPrompt: String,
        userPayload: Any,
        maxTokens: Int,
        isLocalOrLAN: Bool,
        responseFormatMode: OpenAIResponseFormatMode,
        schemaName: String?,
        jsonSchema: [String: Any]?,
        includeQwenNoThinking: Bool,
        thinkingOptions: AIThinkingConfig = .disabled
    ) -> [String: Any] {
        let thinkingActive = isLocalOrLAN && thinkingOptions.isThinkingEnabled
        let effectiveSystemPrompt: String = {
            guard responseFormatMode == .plain,
                  let required = jsonSchema?["required"] as? [String],
                  !required.isEmpty else {
                return systemPrompt
            }
            return "\(systemPrompt)\nJSON 顶层必须严格包含以下精确英文键名：\(required.joined(separator: ", "))"
        }()

        let effectiveMaxTokens: Int = {
            guard thinkingActive else { return maxTokens }
            let effort = thinkingOptions.reasoningEffort ?? ""
            if effort == "xhigh" {
                return max(maxTokens, 6144)
            }
            if let budget = thinkingOptions.thinkingBudget, budget > 0 {
                return max(maxTokens, budget + max(maxTokens, 1536) + 512)
            }
            return max(maxTokens, 4096)
        }()

        var body: [String: Any] = [
            "model": model,
            "max_tokens": effectiveMaxTokens,
            "temperature": 0,
            "messages": [
                ["role": "system", "content": effectiveSystemPrompt],
                ["role": "user", "content": userPayload]
            ]
        ]
        switch responseFormatMode {
        case .strictSchema:
            if let schemaName, let jsonSchema {
                let propCount = (jsonSchema["properties"] as? [String: Any])?.count ?? 0
                let reqCount = (jsonSchema["required"] as? [String])?.count ?? 0
                let isStrict = (propCount == 0 || reqCount >= propCount)
                body["response_format"] = [
                    "type": "json_schema",
                    "json_schema": [
                        "name": schemaName,
                        "strict": isStrict,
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
        if thinkingActive {
            body["chat_template_kwargs"] = ["enable_thinking": true]
            if let effort = thinkingOptions.reasoningEffort,
               effort != "on", effort != "off", effort != "none" {
                body["reasoning_effort"] = effort
            }
            if let budget = thinkingOptions.thinkingBudget, budget > 0 {
                body["thinking_budget"] = budget
            }
        } else if includeQwenNoThinking && isLocalOrLAN && model.lowercased().contains("qwen") {
            body["chat_template_kwargs"] = ["enable_thinking": false]
        }
        return body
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
        jsonSchema: [String: Any]? = nil,
        thinkingOptions: AIThinkingConfig = .disabled
    ) async throws -> String {
        let base = baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let url = URL(string: "\(base)/chat/completions") else {
            throw NSError(domain: "DealRadar.AI", code: 400, userInfo: [NSLocalizedDescriptionKey: "无效的 Base URL"])
        }

        let normalizedImages: [(mimeType: String, base64: String)] = imageURLs.prefix(3).compactMap {
            Self.encodeImageForCloudVision(at: $0)
        }

        let thinkingActive = isLocalOrLAN && thinkingOptions.isThinkingEnabled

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
                includeQwenNoThinking: includeQwenNoThinking,
                thinkingOptions: thinkingOptions
            )

            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.timeoutInterval = thinkingActive ? 240 : 90
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            if !apiKey.isEmpty {
                request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
            }
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            return try await urlSession.data(for: request)
        }

        var includeImages = !normalizedImages.isEmpty
        var formatMode: OpenAIResponseFormatMode = thinkingActive
            ? .plain
            : ((schemaName != nil && jsonSchema != nil) ? .strictSchema : .jsonObject)
        var includeQwen = !thinkingActive

        var (data, response) = try await sendRequest(
            includeImages: includeImages,
            formatMode: formatMode,
            includeQwenNoThinking: includeQwen
        )
        if includeImages, let http = response as? HTTPURLResponse, http.statusCode == 400 || http.statusCode == 422 {
            includeImages = false
            (data, response) = try await sendRequest(
                includeImages: false,
                formatMode: formatMode,
                includeQwenNoThinking: includeQwen
            )
        }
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
        if let http = response as? HTTPURLResponse, (http.statusCode == 400 || http.statusCode == 422 || http.statusCode == 502) {
            (data, response) = try await sendRequest(
                includeImages: includeImages,
                formatMode: .plain,
                includeQwenNoThinking: false
            )
        }
        try CloudJSONUtilities.validateHTTP(response: response, data: data)

        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = root["choices"] as? [[String: Any]],
              let message = choices.first?["message"] as? [String: Any],
              let content = message["content"] as? String else {
            throw NSError(domain: "DealRadar.AI", code: 500, userInfo: [NSLocalizedDescriptionKey: "无法解析 OpenAI 兼容接口响应"])
        }
        return content
    }

    /// Parses model IDs from an OpenAI-compatible `GET /v1/models` response payload (`{"data": [{"id": "..."}]}`).
    public static func parseOpenAIModelIDs(from data: Data) throws -> [String] {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = root["data"] as? [[String: Any]] else {
            throw NSError(domain: "DealRadar.AI", code: 500, userInfo: [NSLocalizedDescriptionKey: "无法解析 /v1/models 响应格式"])
        }
        var seen = Set<String>()
        var ids: [String] = []
        for item in list {
            if let raw = item["id"] as? String {
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty && seen.insert(trimmed).inserted {
                    ids.append(trimmed)
                }
            }
        }
        return ids
    }

    /// Resolves the OpenAI-compatible `/models` endpoint URL while preserving non-`/v1` version prefixes
    /// (e.g. `/api/v3`, `/api/paas/v4`, `/v1beta/openai`) and adding `/v1/models` for bare host URLs.
    public static func openAICompatibleModelsURL(from rawBaseURL: String) throws -> URL {
        let trimmedBase = rawBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !trimmedBase.isEmpty else {
            throw NSError(domain: "DealRadar.AI", code: 400, userInfo: [NSLocalizedDescriptionKey: "请先填写 Base URL"])
        }
        guard let parsedBase = URL(string: trimmedBase), parsedBase.scheme != nil, parsedBase.host != nil else {
            throw NSError(domain: "DealRadar.AI", code: 400, userInfo: [NSLocalizedDescriptionKey: "Base URL 格式无效"])
        }
        let endpointString: String
        if trimmedBase.hasSuffix("/models") {
            endpointString = trimmedBase
        } else if parsedBase.path.isEmpty || parsedBase.path == "/" {
            endpointString = "\(trimmedBase)/v1/models"
        } else {
            endpointString = "\(trimmedBase)/models"
        }
        guard let url = URL(string: endpointString) else {
            throw NSError(domain: "DealRadar.AI", code: 400, userInfo: [NSLocalizedDescriptionKey: "Base URL 格式无效"])
        }
        return url
    }

    /// Queries an OpenAI-compatible endpoint (such as local oMLX at `http://127.0.0.1:8000/v1`) for loaded models.
    public func fetchOpenAICompatibleModels(baseURL rawBaseURL: String, apiKey: String) async throws -> [String] {
        let url = try Self.openAICompatibleModelsURL(from: rawBaseURL)

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 5
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedKey.isEmpty {
            request.setValue("Bearer \(trimmedKey)", forHTTPHeaderField: "Authorization")
        }
        let (data, response) = try await urlSession.data(for: request)
        try CloudJSONUtilities.validateHTTP(response: response, data: data)
        return try Self.parseOpenAIModelIDs(from: data)
    }

    public static func buildAnthropicRequestBody(
        model: String,
        systemPrompt: String,
        contentBlocks: [[String: Any]],
        maxTokens: Int,
        jsonSchema: [String: Any]?
    ) -> [String: Any] {
        var outputConfig: [String: Any] = ["effort": "low"]
        if let jsonSchema {
            outputConfig["format"] = [
                "type": "json_schema",
                "schema": jsonSchema
            ]
        }
        return [
            "model": model,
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

        let (data, response) = try await urlSession.data(for: request)
        try CloudJSONUtilities.validateHTTP(response: response, data: data)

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

    public static func buildGeminiRequestBody(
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

        let (data, response) = try await urlSession.data(for: request)
        try CloudJSONUtilities.validateHTTP(response: response, data: data)

        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let candidates = root["candidates"] as? [[String: Any]],
              let content = candidates.first?["content"] as? [String: Any],
              let responseParts = content["parts"] as? [[String: Any]],
              let text = responseParts.first?["text"] as? String else {
            throw NSError(domain: "DealRadar.AI", code: 500, userInfo: [NSLocalizedDescriptionKey: "无法解析 Gemini API 响应"])
        }
        return text
    }

    public static func buildGeminiEndpointURL(baseURL: String, model: String) -> URL? {
        let base = baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return URL(string: "\(base)/v1beta/models/\(model):generateContent")
    }

    /// Normalizes any local image (HEIC/TIFF/PNG/WebP/JPEG), applies EXIF orientation, downscales longest edge
    /// to `maxPixelDimension` (default 1024px — ~57% fewer VLM image tokens while Vision OCR stays at 1600px),
    /// and encodes as compact JPEG.
    public static func encodeImageForCloudVision(
        at url: URL,
        maxPixelDimension: Int = 1024,
        jpegQuality: Double = 0.78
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
}
