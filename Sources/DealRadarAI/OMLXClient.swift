import DealRadarCore
import Foundation

// MARK: - Endpoint Configuration & Health Status

public struct AIEndpointConfig: Equatable, Hashable, Sendable {
    public let baseURL: URL
    public let model: String
    /// Optional dedicated local oMLX decision model (`POST /v1/decisions`, e.g. `d3-flash-oQ4e`).
    /// Set to `nil` for remote OpenAI-compatible backfill endpoints that do not expose `/v1/decisions`.
    public let decisionModel: String?
    public let apiKey: String?
    public let concurrency: Int
    public let timeoutSeconds: TimeInterval

    public init(
        baseURL: URL = URL(string: "http://127.0.0.1:8000/v1")!,
        model: String = "Qwen3.5-4B-8bit",
        decisionModel: String? = "d3-flash-oQ4e",
        apiKey: String? = nil,
        concurrency: Int = 2,
        timeoutSeconds: TimeInterval = 120
    ) {
        self.baseURL = baseURL
        self.model = model
        let trimmedDecision = decisionModel?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.decisionModel = (trimmedDecision?.isEmpty == false) ? trimmedDecision : nil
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
    case multimodalImageAndText(imageBase64: String, text: String, mimeType: String = "image/jpeg")

    func jsonObject() -> Any {
        switch self {
        case .text(let s):
            return s
        case .multimodalImageAndText(let b64, let text, let mimeType):
            return [
                ["type": "image_url", "image_url": ["url": "data:\(mimeType);base64,\(b64)"]],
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
    case decisionModelUnconfigured
}

public protocol AIInferenceTransport: Sendable {
    func probeHealth() async -> OMLXHealthStatus
    func send(_ request: AIChatRequest) async throws -> AIChatResponse
}

// MARK: - Decision API Request / Response & Transport Protocol (`POST /v1/decisions`)

public struct AIDecisionChoiceOption: Equatable, Hashable, Sendable {
    public let value: String
    public let description: String?

    public init(value: String, description: String? = nil) {
        self.value = value
        self.description = description
    }

    func jsonObject() -> [String: Any] {
        var obj: [String: Any] = ["value": value]
        if let description, !description.isEmpty {
            obj["description"] = description
        }
        return obj
    }
}

public enum AIDecisionQuestion: Equatable, Sendable {
    case predicate(name: String, instructions: String)
    case choice(name: String, instructions: String, choices: [AIDecisionChoiceOption])

    public var name: String {
        switch self {
        case .predicate(let name, _), .choice(let name, _, _):
            return name
        }
    }

    func jsonObject() -> [String: Any] {
        switch self {
        case .predicate(let name, let instructions):
            return [
                "name": name,
                "type": "predicate",
                "instructions": instructions,
            ]
        case .choice(let name, let instructions, let choices):
            return [
                "name": name,
                "type": "choice",
                "instructions": instructions,
                "choices": choices.map { $0.jsonObject() },
            ]
        }
    }
}

public struct AIDecisionRequest: Equatable, Sendable {
    public let input: String
    public let questions: [AIDecisionQuestion]

    public init(input: String, questions: [AIDecisionQuestion]) {
        self.input = input
        self.questions = questions
    }
}

public enum AIDecisionAnswer: Equatable, Sendable {
    case predicate(name: String, probability: Double)
    case choice(name: String, choice: String, confidence: Double, probabilities: [String: Double])
    case refusal(name: String)

    public var name: String {
        switch self {
        case .predicate(let name, _),
             .choice(let name, _, _, _),
             .refusal(let name):
            return name
        }
    }
}

public struct AIDecisionResponse: Equatable, Sendable {
    public let answers: [String: AIDecisionAnswer]
    public let inputTokens: Int

    public init(answers: [String: AIDecisionAnswer], inputTokens: Int = 0) {
        self.answers = answers
        self.inputTokens = inputTokens
    }
}

public protocol AIDecisionTransport: Sendable {
    func decide(_ request: AIDecisionRequest) async throws -> AIDecisionResponse
}

// MARK: - OMLXClient (Local oMLX Hybrid LLM + Decision + Optional One-Time Backfill Remote Override)

public final class OMLXClient: AIInferenceTransport, AIDecisionTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var _config: AIEndpointConfig
    private let session: URLSession
    private let maxRetries: Int

    public var config: AIEndpointConfig {
        get { lock.withLock { _config } }
        set { lock.withLock { _config = newValue } }
    }

    private static func makeDedicatedSession() -> URLSession {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.httpMaximumConnectionsPerHost = 12
        cfg.urlCache = nil
        cfg.httpCookieStorage = nil
        cfg.waitsForConnectivity = false
        return URLSession(configuration: cfg)
    }

    public init(
        config: AIEndpointConfig = .defaultLocalOMLX,
        session: URLSession? = nil,
        maxRetries: Int = 2
    ) {
        self._config = config
        self.session = session ?? Self.makeDedicatedSession()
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
            guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let list = obj["data"] as? [[String: Any]] else {
                return .offline(reason: "invalid_models_response")
            }
            let ids = list.compactMap {
                ($0["id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            }.filter { !$0.isEmpty }
            guard !ids.isEmpty else {
                return .offline(reason: "empty_models_list")
            }
            if !ids.contains(cfg.model) {
                return .modelMissing(expected: cfg.model, loadedModels: ids)
            }
            if let decModel = cfg.decisionModel, !ids.contains(decModel) {
                return .modelMissing(expected: decModel, loadedModels: ids)
            }
            return .ready(loadedModels: ids)
        } catch {
            return .offline(reason: error.localizedDescription)
        }
    }

    /// Checks HTTP reachability AND verifies only the configured `decisionModel` is listed in `/v1/models`.
    /// Used during hybrid remote backfill so local `d3-flash-oQ4e` can gate out noise even if local chat model is unloaded.
    public func probeDecisionHealth() async -> OMLXHealthStatus {
        let cfg = config
        guard let decModel = cfg.decisionModel, !decModel.isEmpty else {
            return .offline(reason: "decision_model_unconfigured")
        }
        let modelsURL = cfg.baseURL.appendingPathComponent("models")
        var req = URLRequest(url: modelsURL)
        req.httpMethod = "GET"
        req.timeoutInterval = 4
        if let key = cfg.apiKey, !key.isEmpty {
            req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }

        do {
            let (data, resp) = try await session.data(for: req)
            guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                let code = (resp as? HTTPURLResponse)?.statusCode ?? -1
                return .offline(reason: "HTTP \(code)")
            }
            guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let list = obj["data"] as? [[String: Any]] else {
                return .offline(reason: "invalid_models_response")
            }
            let ids = list.compactMap {
                ($0["id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            }.filter { !$0.isEmpty }
            guard !ids.isEmpty else {
                return .offline(reason: "empty_models_list")
            }
            if !ids.contains(decModel) {
                return .modelMissing(expected: decModel, loadedModels: ids)
            }
            return .ready(loadedModels: ids)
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

        do {
            let data = try await postJSON(to: endpoint, body: body, config: cfg)
            return try parseChatCompletion(data)
        } catch OMLXClientError.httpError(let code, let snippet)
            where code == 502 && snippet.contains("structured_output_failed") && body["response_format"] != nil {
            // Some OpenAI-compatible servers (e.g. strata) reject valid CJK responses in server-side
            // guided JSON modes (both json_schema and json_object). Retry once without response_format
            // while keeping strict Swift Decodable validation downstream.
            var retryBody = body
            retryBody.removeValue(forKey: "response_format")
            let data = try await postJSON(to: endpoint, body: retryBody, config: cfg)
            return try parseChatCompletion(data)
        }
    }

    public func decide(_ request: AIDecisionRequest) async throws -> AIDecisionResponse {
        let cfg = config
        guard let decisionModel = cfg.decisionModel, !decisionModel.isEmpty else {
            throw OMLXClientError.decisionModelUnconfigured
        }
        let endpoint = cfg.baseURL.appendingPathComponent("decisions")
        let body: [String: Any] = [
            "model": decisionModel,
            "input": request.input,
            "questions": request.questions.map { $0.jsonObject() },
        ]
        let data = try await postJSON(to: endpoint, body: body, config: cfg)
        return try parseDecisionResponse(data)
    }

    private func postJSON(to endpoint: URL, body: [String: Any], config cfg: AIEndpointConfig) async throws -> Data {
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
            try Task.checkCancellation()
            do {
                let (data, resp) = try await session.data(for: urlReq)
                guard let http = resp as? HTTPURLResponse else {
                    throw OMLXClientError.networkError("non_http_response")
                }
                if !(200..<300).contains(http.statusCode) {
                    let snippet = String(decoding: data.prefix(512), as: UTF8.self)
                    let err = OMLXClientError.httpError(statusCode: http.statusCode, body: snippet)
                    // Never retry deterministic structured_output_failed (handled once by caller without response_format).
                    let isDeterministicSchemaRejection = (http.statusCode == 502 && snippet.contains("structured_output_failed"))
                    if !isDeterministicSchemaRejection,
                       (http.statusCode == 429 || http.statusCode >= 500),
                       attempt < maxRetries {
                        lastError = err
                        let delayMs = retryDelayMilliseconds(attempt: attempt, response: http)
                        try await Task.sleep(for: .milliseconds(delayMs))
                        continue
                    }
                    throw err
                }
                return data
            } catch is CancellationError {
                throw CancellationError()
            } catch let urlErr as URLError where urlErr.code == .cancelled {
                throw CancellationError()
            } catch let urlErr as URLError where urlErr.code == .timedOut
                || urlErr.code == .cannotConnectToHost
                || urlErr.code == .cannotFindHost
                || urlErr.code == .notConnectedToInternet {
                // Never retry slow inference timeouts or offline local endpoints: repeating a 120s VLM/LLM
                // request stacks duplicate work in local Metal VRAM and stalls InferenceQueue for up to 6 minutes.
                throw OMLXClientError.networkError(urlErr.localizedDescription)
            } catch let err as OMLXClientError {
                throw err
            } catch {
                lastError = OMLXClientError.networkError(error.localizedDescription)
                if attempt < maxRetries {
                    let delayMs = retryDelayMilliseconds(attempt: attempt, response: nil)
                    try await Task.sleep(for: .milliseconds(delayMs))
                    continue
                }
                throw lastError!
            }
        }
        throw lastError ?? OMLXClientError.networkError("unknown_failure")
    }

    private func retryDelayMilliseconds(attempt: Int, response: HTTPURLResponse?) -> Int {
        if let retryAfterHeader = response?.value(forHTTPHeaderField: "Retry-After"),
           let seconds = Double(retryAfterHeader.trimmingCharacters(in: .whitespacesAndNewlines)),
           seconds > 0 {
            return min(10_000, Int((seconds * 1000).rounded()))
        }
        let base = 350 * (1 << min(attempt, 4))
        let jitter = Int.random(in: 0...(base / 3))
        return min(5_000, base + jitter)
    }

    // MARK: - Response Parsing & <think> / Code-Fence Stripping

    private func parseDecisionResponse(_ data: Data) throws -> AIDecisionResponse {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rawAnswers = root["answers"] as? [[String: Any]] else {
            throw OMLXClientError.decodeFailed("missing_decision_answers")
        }
        var mapped: [String: AIDecisionAnswer] = [:]
        for item in rawAnswers {
            guard let name = item["name"] as? String,
                  let type = item["type"] as? String else {
                throw OMLXClientError.decodeFailed("invalid_decision_answer_entry")
            }
            switch type {
            case "predicate":
                guard let prob = (item["probability"] as? NSNumber)?.doubleValue else {
                    throw OMLXClientError.decodeFailed("missing_predicate_probability:\(name)")
                }
                mapped[name] = .predicate(name: name, probability: prob)
            case "choice":
                guard let rawChoice = item["choice"] else {
                    throw OMLXClientError.decodeFailed("missing_choice_value:\(name)")
                }
                let choiceValue: String
                if let s = rawChoice as? String {
                    choiceValue = s
                } else if let b = rawChoice as? Bool {
                    choiceValue = b ? "true" : "false"
                } else {
                    choiceValue = String(describing: rawChoice)
                }
                let confidence = (item["confidence"] as? NSNumber)?.doubleValue ?? 0.0
                var probs: [String: Double] = [:]
                if let rawProbs = item["probabilities"] as? [[String: Any]] {
                    for p in rawProbs {
                        if let prob = (p["probability"] as? NSNumber)?.doubleValue,
                           let val = p["value"] {
                            let key = (val as? String) ?? ((val as? Bool).map { $0 ? "true" : "false" } ?? String(describing: val))
                            probs[key] = prob
                        }
                    }
                }
                mapped[name] = .choice(name: name, choice: choiceValue, confidence: confidence, probabilities: probs)
            case "refusal":
                mapped[name] = .refusal(name: name)
            default:
                throw OMLXClientError.decodeFailed("unsupported_decision_answer_type:\(type)")
            }
        }
        let usage = root["usage"] as? [String: Any]
        let inputTokens = usage?["input_tokens"] as? Int ?? 0
        return AIDecisionResponse(answers: mapped, inputTokens: inputTokens)
    }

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

    private static let thinkBlockRegex = try! NSRegularExpression(
        pattern: #"<think>.*?</think>"#,
        options: [.dotMatchesLineSeparators, .caseInsensitive]
    )
    private static let unclosedThinkRegex = try! NSRegularExpression(
        pattern: #"<think>.*$"#,
        options: [.dotMatchesLineSeparators, .caseInsensitive]
    )
    private static let codeFenceRegex = try! NSRegularExpression(
        pattern: #"```(?:json)?\s*(.*?)```"#,
        options: [.dotMatchesLineSeparators]
    )

    /// Removes `<think>...</think>` reasoning blocks, prefix-injected `...</think>` headers
    /// (when the server chat template injected `<think>` in the prompt), and trailing unclosed `<think>...`.
    public static func stripThinkingBlocks(_ raw: String) -> String {
        guard raw.range(of: "<think>", options: .caseInsensitive) != nil
                || raw.range(of: "</think>", options: .caseInsensitive) != nil else {
            return raw
        }
        var s = raw
        if let closeRange = s.range(of: "</think>", options: .caseInsensitive) {
            let openRange = s.range(of: "<think>", options: .caseInsensitive)
            if openRange == nil || closeRange.lowerBound < openRange!.lowerBound {
                s = String(s[closeRange.upperBound...])
            }
        }
        s = thinkBlockRegex.stringByReplacingMatches(
            in: s,
            range: NSRange(s.startIndex..<s.endIndex, in: s),
            withTemplate: ""
        )
        s = unclosedThinkRegex.stringByReplacingMatches(
            in: s,
            range: NSRange(s.startIndex..<s.endIndex, in: s),
            withTemplate: ""
        )
        return s
    }

    /// Strips `<think>...</think>` blocks and markdown code fences before decoding JSON payloads.
    public static func extractJSONData(from rawContent: String) throws -> Data {
        var s = stripThinkingBlocks(rawContent.trimmingCharacters(in: .whitespacesAndNewlines))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let match = codeFenceRegex.firstMatch(in: s, range: NSRange(s.startIndex..<s.endIndex, in: s)),
           match.numberOfRanges >= 2,
           let r = Range(match.range(at: 1), in: s) {
            s = String(s[r]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let direct = s.data(using: .utf8),
           (try? JSONSerialization.jsonObject(with: direct)) != nil {
            return direct
        }
        let pairs: [(Character, Character)]
        switch (s.firstIndex(of: "["), s.firstIndex(of: "{")) {
        case let (arrIdx?, objIdx?) where objIdx < arrIdx:
            pairs = [("{", "}"), ("[", "]")]
        case (nil, _?):
            pairs = [("{", "}")]
        case (_?, nil):
            pairs = [("[", "]")]
        default:
            pairs = [("[", "]"), ("{", "}")]
        }
        for (openCh, closeCh) in pairs {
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

    /// Validates `finishReason == "stop"`, extracts JSON payload, and decodes `T` with normalized `OMLXClientError`.
    public static func decodeJSONResponse<T: Decodable>(_ type: T.Type, from resp: AIChatResponse) throws -> T {
        guard resp.finishReason == "stop" else {
            throw OMLXClientError.truncatedResponse(finishReason: resp.finishReason)
        }
        let data = try extractJSONData(from: resp.content)
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw OMLXClientError.decodeFailed(error.localizedDescription)
        }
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
        do {
            let resp = try await transport.send(thinkingReq)
            return try decodeJSONResponse(T.self, from: resp)
        } catch OMLXClientError.truncatedResponse, OMLXClientError.decodeFailed {
            // Automatic fallback to `thinking: off` + `strict json_schema` only on truncation/decode failure.
        }

        let fallbackReq = AIChatRequest(
            systemPrompt: systemPrompt,
            userContent: userContent,
            jsonSchema: schema,
            schemaName: schemaName,
            thinkingBudget: nil,
            maxTokens: maxThinkingOutputTokens
        )
        let fbResp = try await transport.send(fallbackReq)
        return try decodeJSONResponse(T.self, from: fbResp)
    }

    private static let maxSourceInputBlockChars = 8_000
    private static let maxSourceInputTotalChars = 16_000

    /// Formats a `SourceRecord` into the canonical host-anchored prompt representation (`[B1]`, `[QUOTED]`)
    /// with a bounded character budget so multi-article pushes never overflow local 4B context windows.
    public static func formatSourceInput(_ source: SourceRecord) -> String {
        let kindStr = source.kind == .wxGroup ? "wechat_group" : source.kind.rawValue
        var lines = [
            "sourceKind: \(kindStr)",
            "receivedAt: \(source.receivedAt)",
            "sender: \(source.senderId ?? source.streamKey)",
        ]
        let urlIssuers = IssuerRegistry.extractOfficialURLIssuers(from: source.rawText)
        if !urlIssuers.isEmpty {
            lines.append("urlDomainIssuers: \(urlIssuers.map(\.canonicalName).joined(separator: ", "))")
        }
        lines.append("parts:")
        var remaining = maxSourceInputTotalChars
        for b in source.evidenceBlocks {
            guard remaining > 0 else { break }
            let q = b.quoted ? " [QUOTED]" : ""
            let cap = min(maxSourceInputBlockChars, remaining)
            let text: String
            if b.text.count > cap {
                text = String(b.text.prefix(cap)) + "…"
            } else {
                text = b.text
            }
            lines.append("[\(b.id)] (author=\(b.author)\(q)): \(text)")
            remaining -= text.count
        }
        return lines.joined(separator: "\n")
    }
}
