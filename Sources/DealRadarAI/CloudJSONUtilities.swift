import Foundation

/// Pure JSON extraction/repair, jittered exponential retry, and HTTP response validation helpers.
public enum CloudJSONUtilities {

    // MARK: - JSON Quote Repair, Retry & HTTP Utilities

    public static func extractJSONObject(from raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let start = trimmed.firstIndex(of: "{"), let end = trimmed.lastIndex(of: "}") {
            return String(trimmed[start...end])
        }
        return trimmed
    }

    public static func decodeJSONWithQuoteRepair<T: Decodable>(_ type: T.Type, from raw: String) throws -> T {
        let cleaned = extractJSONObject(from: raw)
        guard let data = cleaned.data(using: .utf8) else {
            throw NSError(domain: "DealRadar.AI", code: 422, userInfo: [NSLocalizedDescriptionKey: "API 返回了无效的 UTF-8 内容"])
        }
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            let repaired = repairUnescapedQuotesInJSON(cleaned)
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
    public static func withRetry<T>(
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

    private static func shouldRetry(_ error: Error) -> Bool {
        if error is CancellationError { return false }
        let nsError = error as NSError
        // Do not retry auth/config/refusal errors (400/401/403/404/422/501).
        if nsError.domain == "DealRadar.AI", [400, 401, 403, 404, 422, 501, 503].contains(nsError.code) {
            return nsError.code == 503
        }
        return true
    }

    public static func validateHTTP(response: URLResponse, data: Data) throws {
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
