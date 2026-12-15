import DealRadarCore
import Foundation

// MARK: - Endpoint Configuration & Health Status

public struct AIEndpointConfig: Equatable, Hashable, Sendable {
    public let baseURL: URL
    public let model: String
    public let apiKey: String?
    public let concurrency: Int
    public let timeoutSeconds: TimeInterval

    public init(
        baseURL: URL = URL(string: "http://127.0.0.1:8000/v1")!,
        model: String = "Qwen3.5-4B-8bit",
        apiKey: String? = nil,
        concurrency: Int = 2,
        timeoutSeconds: TimeInterval = 120
    ) {
        self.baseURL = baseURL
        self.model = model
        self.apiKey = apiKey
        self.concurrency = max(1, concurrency)
        self.timeoutSeconds = timeoutSeconds
    }

    public static let defaultLocalOMLX = AIEndpointConfig()
}

public enum OMLXHealthStatus: Equatable, Sendable {
    case ready(loadedModels: [String])
    case modelMissing(expected: String, loadedModels: [String])
    case offline(reason: String)

    public var isReady: Bool {
        if case .ready = self { return true }
        return false
    }
}

// MARK: - Chat Request / Response & Transport Protocol

public enum ChatMessageContent: Sendable {
    case text(String)
    case multimodalImageAndText(imageBase64PNG: String, text: String)

    func jsonObject() -> Any {
        switch self {
        case .text(let s):
            return s
        case .multimodalImageAndText(let b64, let text):
            return [
                ["type": "image_url", "image_url": ["url": "data:image/png;base64,\(b64)"]],
                ["type": "text", "text": text],
            ]
        }
    }
}

public struct AIChatRequest: Sendable {
    public let systemPrompt: String
    public let userContent: ChatMessageContent
    public let jsonSchema: Data?          // Encoded JSON Schema object (used when thinkingBudget == nil)
    public let schemaName: String
    public let thinkingBudget: Int?       // nil => fast lane (thinking off + strict json_schema); >0 => thinking lane
    public let maxTokens: Int
    public let temperature: Double

    public init(
        systemPrompt: String,
        userContent: ChatMessageContent,
        jsonSchema: Data? = nil,
        schemaName: String = "response",
        thinkingBudget: Int? = nil,
        maxTokens: Int = 512,
        temperature: Double = 0.0
    ) {
        self.systemPrompt = systemPrompt
        self.userContent = userContent
        self.jsonSchema = jsonSchema
        self.schemaName = schemaName
        self.thinkingBudget = thinkingBudget
        self.maxTokens = maxTokens
        self.temperature = temperature
    }
}

public struct AIChatResponse: Equatable, Sendable {
    public let content: String
    public let finishReason: String?
    public let promptTokens: Int
    public let completionTokens: Int

    public init(content: String, finishReason: String? = "stop", promptTokens: Int = 0, completionTokens: Int = 0) {
        self.content = content
        self.finishReason = finishReason
        self.promptTokens = promptTokens
        self.completionTokens = completionTokens
    }
}

public enum OMLXClientError: Error, Equatable, Sendable {
    case httpError(statusCode: Int, body: String)
    case networkError(String)
    case truncatedResponse(finishReason: String?)
    case decodeFailed(String)
}

public protocol AIInferenceTransport: Sendable {
    func probeHealth() async -> OMLXHealthStatus
    func send(_ request: AIChatRequest) async throws -> AIChatResponse
}

// MARK: - OMLXClient (Local oMLX + Optional One-Time Backfill Remote OpenAI-Compatible Override)

public final class OMLXClient: AIInferenceTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var _config: AIEndpointConfig
    private let session: URLSession
    private let maxRetries: Int

    public var config: AIEndpointConfig {
        get { lock.withLock { _config } }
        set { lock.withLock { _config = newValue } }
    }

    public init(
        config: AIEndpointConfig = .defaultLocalOMLX,
        session: URLSession = .shared,
        maxRetries: Int = 2
    ) {
        self._config = config
        self.session = session
        self.maxRetries = max(0, maxRetries)
    }

    /// Checks HTTP reachability AND verifies the configured model ID is listed in `/v1/models`.
    public func probeHealth() async -> OMLXHealthStatus {
        let cfg = config
        let modelsURL = cfg.baseURL.appendingPathComponent("models")
        var req = URLRequest(url: modelsURL)
        req.httpMethod = "GET"
        req.timeoutInterval = 5
        if let key = cfg.apiKey, !key.isEmpty {
            req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }

        do {
            let (data, resp) = try await session.data(for: req)
            guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                let code = (resp as? HTTPURLResponse)?.statusCode ?? -1
                return .offline(reason: "HTTP \(code)")
            }
            if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let list = obj["data"] as? [[String: Any]] {
                let ids = list.compactMap { $0["id"] as? String }
                if ids.isEmpty || ids.contains(cfg.model) {
                    return .ready(loadedModels: ids)
                }
                return .modelMissing(expected: cfg.model, loadedModels: ids)
            }
            return .ready(loadedModels: [])
        } catch {
            return .offline(reason: error.localizedDescription)
        }
    }

    public func send(_ request: AIChatRequest) async throws -> AIChatResponse {
        let cfg = config
        let endpoint = cfg.baseURL.appendingPathComponent("chat/completions")
        var body: [String: Any] = [
            "model": cfg.model,
            "temperature": request.temperature,
            "max_tokens": request.maxTokens,
            "messages": [
                ["role": "system", "content": request.systemPrompt],
                ["role": "user", "content": request.userContent.jsonObject()],
            ],
        ]

        if let budget = request.thinkingBudget, budget > 0 {
            body["chat_template_kwargs"] = ["enable_thinking": true]
            body["thinking_budget"] = budget
        } else {
            body["chat_template_kwargs"] = ["enable_thinking": false]
            if let schemaData = request.jsonSchema,
               let schemaObj = try? JSONSerialization.jsonObject(with: schemaData) {
                body["response_format"] = [
                    "type": "json_schema",
                    "json_schema": [
                        "name": request.schemaName,
                        "strict": true,
                        "schema": schemaObj,
                    ],
                ]
            }
        }

        let payload = try JSONSerialization.data(withJSONObject: body)
        var urlReq = URLRequest(url: endpoint)
        urlReq.httpMethod = "POST"
        urlReq.timeoutInterval = cfg.timeoutSeconds
        urlReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let key = cfg.apiKey, !key.isEmpty {
            urlReq.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }
        urlReq.httpBody = payload

        var lastError: Error?
        for attempt in 0...maxRetries {
            do {
                let (data, resp) = try await session.data(for: urlReq)
                guard let http = resp as? HTTPURLResponse else {
                    throw OMLXClientError.networkError("non_http_response")
                }
                if !(200..<300).contains(http.statusCode) {
                    let snippet = String(data: data.prefix(512), encoding: .utf8) ?? ""
                    let err = OMLXClientError.httpError(statusCode: http.statusCode, body: snippet)
                    if (http.statusCode == 429 || http.statusCode >= 500), attempt < maxRetries {
                        lastError = err
                        try await Task.sleep(for: .milliseconds(350 * (attempt + 1)))
                        continue
                    }
                    throw err
                }
                return try parseChatCompletion(data)
            } catch let err as OMLXClientError {
                throw err
            } catch {
                lastError = OMLXClientError.networkError(error.localizedDescription)
                if attempt < maxRetries {
                    try? await Task.sleep(for: .milliseconds(350 * (attempt + 1)))
                    continue
                }
                throw lastError!
            }
        }
        throw lastError ?? OMLXClientError.networkError("unknown_failure")
    }

    // MARK: - Response Parsing & <think> / Code-Fence Stripping

    private func parseChatCompletion(_ data: Data) throws -> AIChatResponse {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = root["choices"] as? [[String: Any]],
              let first = choices.first,
              let message = first["message"] as? [String: Any] else {
            throw OMLXClientError.decodeFailed("missing_choices_message")
        }
        let content = (message["content"] as? String) ?? ""
        let finishReason = first["finish_reason"] as? String
        let usage = root["usage"] as? [String: Any]
        let ptok = usage?["prompt_tokens"] as? Int ?? 0
        let ctok = usage?["completion_tokens"] as? Int ?? 0
        return AIChatResponse(content: content, finishReason: finishReason, promptTokens: ptok, completionTokens: ctok)
    }

    /// Strips `<think>...</think>` blocks and markdown code fences before decoding JSON payloads.
    public static func extractJSONData(from rawContent: String) throws -> Data {
        var s = rawContent.trimmingCharacters(in: .whitespacesAndNewlines)
        if let thinkRegex = try? NSRegularExpression(pattern: #"<think>.*?</think>"#, options: [.dotMatchesLineSeparators]) {
            let range = NSRange(s.startIndex..<s.endIndex, in: s)
            s = thinkRegex.stringByReplacingMatches(in: s, range: range, withTemplate: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let fenceRegex = try? NSRegularExpression(pattern: #"```(?:json)?\s*(.*?)```"#, options: [.dotMatchesLineSeparators]),
           let match = fenceRegex.firstMatch(in: s, range: NSRange(s.startIndex..<s.endIndex, in: s)),
           match.numberOfRanges >= 2,
           let r = Range(match.range(at: 1), in: s) {
            s = String(s[r]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let direct = s.data(using: .utf8),
           (try? JSONSerialization.jsonObject(with: direct)) != nil {
            return direct
        }
        for (openCh, closeCh): (Character, Character) in [("[", "]"), ("{", "}")] {
            if let i = s.firstIndex(of: openCh), let j = s.lastIndex(of: closeCh), j > i {
                let slice = String(s[i...j])
                if let candidate = slice.data(using: .utf8),
                   (try? JSONSerialization.jsonObject(with: candidate)) != nil {
                    return candidate
                }
            }
        }
        throw OMLXClientError.decodeFailed("no_valid_json_payload")
    }

    /// Executes a high-stakes thinking-budget call (`b512`) and automatically retries via
    /// `off + strict json_schema` if transport truncates or JSON decoding fails.
    public static func decodeWithThinkingFallback<T: Decodable>(
        transport: any AIInferenceTransport,
        systemPrompt: String,
        userContent: ChatMessageContent,
        schema: Data,
        schemaName: String,
        thinkingBudget: Int = 512,
        maxThinkingOutputTokens: Int = 768
    ) async throws -> T {
        let thinkingReq = AIChatRequest(
            systemPrompt: systemPrompt,
            userContent: userContent,
            jsonSchema: nil,
            schemaName: schemaName,
            thinkingBudget: thinkingBudget,
            maxTokens: thinkingBudget + maxThinkingOutputTokens
        )
        if let resp = try? await transport.send(thinkingReq),
           resp.finishReason == "stop",
           let jsonData = try? extractJSONData(from: resp.content),
           let decoded = try? JSONDecoder().decode(T.self, from: jsonData) {
            return decoded
        }

        // Automatic fallback to `thinking: off` + `strict json_schema`
        let fallbackReq = AIChatRequest(
            systemPrompt: systemPrompt,
            userContent: userContent,
            jsonSchema: schema,
            schemaName: schemaName,
            thinkingBudget: nil,
            maxTokens: maxThinkingOutputTokens
        )
        let fbResp = try await transport.send(fallbackReq)
        guard fbResp.finishReason == "stop" else {
            throw OMLXClientError.truncatedResponse(finishReason: fbResp.finishReason)
        }
        let data = try extractJSONData(from: fbResp.content)
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw OMLXClientError.decodeFailed(error.localizedDescription)
        }
    }

    /// Formats a `SourceRecord` into the canonical host-anchored prompt representation (`[B1]`, `[QUOTED]`).
    public static func formatSourceInput(_ source: SourceRecord) -> String {
        let kindStr = source.kind == .wxGroup ? "wechat_group" : source.kind.rawValue
        var lines = [
            "sourceKind: \(kindStr)",
            "receivedAt: \(source.receivedAt)",
            "sender: \(source.senderId ?? source.streamKey)",
            "parts:",
        ]
        if source.blocks.isEmpty {
            lines.append("[B1] (author=\(source.senderId ?? "issuer")): \(source.rawText)")
        } else {
            for b in source.blocks {
                let q = b.quoted ? " [QUOTED]" : ""
                lines.append("[\(b.id)] (author=\(b.author)\(q)): \(b.text)")
            }
        }
        return lines.joined(separator: "\n")
    }
}
