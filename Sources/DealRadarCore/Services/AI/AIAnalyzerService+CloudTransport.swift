import Foundation
import ImageIO
import UniformTypeIdentifiers

extension AIAnalyzerService {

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

    /// Optional thinking/effort configuration for OpenAI-compatible local/LAN servers (e.g. oMLX).
    /// Defaults to thinking disabled (`enable_thinking: false` + strict `json_schema`).
    struct OpenAIThinkingOptions: Sendable, Equatable {
        let reasoningEffort: String?
        let thinkingBudget: Int?

        var isThinkingEnabled: Bool {
            if let effort = reasoningEffort?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
               !effort.isEmpty, effort != "off", effort != "none" {
                return true
            }
            if let budget = thinkingBudget, budget > 0 {
                return true
            }
            return false
        }

        static func fromEnvironment() -> OpenAIThinkingOptions {
            let env = ProcessInfo.processInfo.environment
            let effort = env["DEALRADAR_OPENAI_REASONING_EFFORT"]?
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            let budget = env["DEALRADAR_OPENAI_THINKING_BUDGET"]
                .flatMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
            return OpenAIThinkingOptions(
                reasoningEffort: (effort?.isEmpty == false) ? effort : nil,
                thinkingBudget: budget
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
        includeQwenNoThinking: Bool,
        thinkingOptions: OpenAIThinkingOptions = OpenAIThinkingOptions(reasoningEffort: nil, thinkingBudget: nil)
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
            "temperature": (responseFormatMode == .plain && !thinkingActive) ? 0.1 : 0,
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
            // Only send Qwen-specific `chat_template_kwargs` on local/LAN endpoints running a Qwen model,
            // avoiding HTTP 400 rejections on strict OpenAI-compatible proxies (LiteLLM, LM Studio, Ollama, etc.).
            body["chat_template_kwargs"] = ["enable_thinking": false]
        }
        return body
    }

    enum OpenAIResponseFormatMode {
        case strictSchema
        case jsonObject
        case plain
    }

    func callOpenAICompatible(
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

        let thinkingOptions = Self.OpenAIThinkingOptions.fromEnvironment()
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
            return try await cloudURLSession.data(for: request)
        }

        var includeImages = !normalizedImages.isEmpty
        // When thinking is enabled on local/LAN oMLX, omit `response_format` because oMLX's xgrammar
        // otherwise suppresses `<think>` tokens unless a model-specific reasoning_parser is configured.
        var formatMode: OpenAIResponseFormatMode = thinkingActive
            ? .plain
            : ((schemaName != nil && jsonSchema != nil) ? .strictSchema : .jsonObject)
        var includeQwen = !thinkingActive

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

    func callAnthropic(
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

    func callGemini(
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
    /// downscaling the longest edge to `maxPixelDimension` (default 1024px — ~57% fewer VLM image tokens while
    /// preserving crisp poster legibility; local Vision OCR runs independently at 1600px), and encoding as compact JPEG.
    static func encodeImageForCloudVision(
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
