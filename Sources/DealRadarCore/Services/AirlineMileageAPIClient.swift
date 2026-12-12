import Foundation

/// Serializable HTTP cookie snapshot captured from an authenticated local `WKHTTPCookieStore`
/// and persisted strictly inside the device-local Keychain (`ThisDeviceOnly`).
public struct StoredHTTPCookie: Codable, Hashable, Sendable {
    public var name: String
    public var value: String
    public var domain: String
    public var path: String
    public var expiresDate: Date?
    public var isSecure: Bool
    public var isHTTPOnly: Bool

    public init(
        name: String,
        value: String,
        domain: String,
        path: String = "/",
        expiresDate: Date? = nil,
        isSecure: Bool = true,
        isHTTPOnly: Bool = false
    ) {
        self.name = name
        self.value = value
        self.domain = domain.lowercased()
        self.path = path.isEmpty ? "/" : path
        self.expiresDate = expiresDate
        self.isSecure = isSecure
        self.isHTTPOnly = isHTTPOnly
    }

    public init(from cookie: HTTPCookie) {
        self.name = cookie.name
        self.value = cookie.value
        self.domain = cookie.domain.lowercased()
        self.path = cookie.path
        self.expiresDate = cookie.expiresDate
        self.isSecure = cookie.isSecure
        self.isHTTPOnly = cookie.isHTTPOnly
    }

    public func matches(url: URL, now: Date = Date()) -> Bool {
        if let expiresDate, expiresDate <= now { return false }
        if isSecure, url.scheme?.lowercased() != "https" { return false }
        guard let host = url.host?.lowercased(), !host.isEmpty else { return false }
        let normalizedDomain = domain.hasPrefix(".") ? String(domain.dropFirst()) : domain
        let domainMatches = (host == normalizedDomain) || host.hasSuffix(".\(normalizedDomain)")
        guard domainMatches else { return false }
        let reqPath = url.path.isEmpty ? "/" : url.path
        return reqPath == path || reqPath.hasPrefix(path.hasSuffix("/") ? path : path + "/") || path == "/"
    }
}

/// Official airline JSON API endpoint observed passively during an authenticated WebView session
/// so subsequent refreshes can query the API directly over `URLSession` without rendering HTML/JS.
public struct AirlineCapturedEndpoint: Codable, Hashable, Sendable {
    public var urlString: String
    public var method: String
    public var requestBody: String?
    public var contentType: String?
    public var extraHeaders: [String: String]
    public var capturedAt: Date
    public var responseSchemaSummary: String
    public var parsedBalancePreview: Double?
    public var parsedBatchCount: Int

    public init(
        urlString: String,
        method: String = "GET",
        requestBody: String? = nil,
        contentType: String? = nil,
        extraHeaders: [String: String] = [:],
        capturedAt: Date = Date(),
        responseSchemaSummary: String = "",
        parsedBalancePreview: Double? = nil,
        parsedBatchCount: Int = 0
    ) {
        self.urlString = urlString
        self.method = method.uppercased()
        self.requestBody = requestBody
        self.contentType = contentType
        self.extraHeaders = extraHeaders
        self.capturedAt = capturedAt
        self.responseSchemaSummary = responseSchemaSummary
        self.parsedBalancePreview = parsedBalancePreview
        self.parsedBatchCount = parsedBatchCount
    }
}

/// Device-local authenticated API session (cookies + bearer/auth tokens + discovered official JSON endpoints)
/// stored exclusively in Keychain (`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`, never synced to CloudKit).
public struct AirlineAuthSessionCredential: Codable, Hashable, Sendable {
    public var issuerName: String
    public var cookies: [StoredHTTPCookie]
    public var authHeaders: [String: String]
    public var userAgent: String
    public var endpoints: [AirlineCapturedEndpoint]
    public var lastPageURLString: String?
    public var capturedAt: Date
    public var lastDirectRefreshAt: Date?

    public init(
        issuerName: String,
        cookies: [StoredHTTPCookie] = [],
        authHeaders: [String: String] = [:],
        userAgent: String = AirlineMileageAPIClient.defaultDesktopSafariUserAgent,
        endpoints: [AirlineCapturedEndpoint] = [],
        lastPageURLString: String? = nil,
        capturedAt: Date = Date(),
        lastDirectRefreshAt: Date? = nil
    ) {
        self.issuerName = issuerName
        self.cookies = cookies
        self.authHeaders = authHeaders
        self.userAgent = userAgent
        self.endpoints = endpoints
        self.lastPageURLString = lastPageURLString
        self.capturedAt = capturedAt
        self.lastDirectRefreshAt = lastDirectRefreshAt
    }

    /// Returns the deduplicated list of endpoints ready for direct replay: captured endpoints first
    /// (preserving live request bodies / headers such as `BlackBox`), followed by any missing official
    /// default endpoints supplied by the airline's adapter.
    public var effectiveDirectAPIEndpoints: [AirlineCapturedEndpoint] {
        guard !cookies.isEmpty || !authHeaders.isEmpty else { return [] }
        var seen = Set<String>()
        var combined: [AirlineCapturedEndpoint] = []
        for ep in endpoints {
            let key = "\(ep.method.uppercased()) \(ep.urlString)"
            if seen.insert(key).inserted {
                combined.append(ep)
            }
        }
        let adapter = AirlineMileageAdapterRegistry.adapter(for: issuerName)
        for defEP in adapter.defaultEndpoints(for: self) {
            let key = "\(defEP.method.uppercased()) \(defEP.urlString)"
            if seen.insert(key).inserted {
                combined.append(defEP)
            }
        }
        return combined
    }

    public var hasDirectAPIEndpoints: Bool {
        !effectiveDirectAPIEndpoints.isEmpty
    }

    /// Formats a standard `Cookie:` header matching the target URL's host, path, and expiry.
    public func cookieHeader(for url: URL, now: Date = Date()) -> String {
        var deduped: [String: String] = [:]
        var orderedNames: [String] = []
        for cookie in cookies where cookie.matches(url: url, now: now) {
            if deduped[cookie.name] == nil {
                orderedNames.append(cookie.name)
            }
            deduped[cookie.name] = cookie.value
        }
        return orderedNames.compactMap { name in
            guard let value = deduped[name] else { return nil }
            return "\(name)=\(value)"
        }.joined(separator: "; ")
    }

    /// Merges fresh `Set-Cookie` response cookies into the stored credential so rolling sessions stay alive.
    public mutating func mergeResponseCookies(_ incoming: [HTTPCookie]) {
        guard !incoming.isEmpty else { return }
        for cookie in incoming {
            let stored = StoredHTTPCookie(from: cookie)
            if let idx = cookies.firstIndex(where: { $0.name == stored.name && $0.domain == stored.domain && $0.path == stored.path }) {
                cookies[idx] = stored
            } else {
                cookies.append(stored)
            }
        }
    }
}

public enum AirlineDirectAPIRefreshOutcome: Sendable {
    case success(snapshot: ParsedMileageSnapshot, endpointCount: Int, elapsedMs: Int)
    case tokenExpired(reason: String)
    case needsWebLogin(reason: String)
    case failed(String)
}

public struct MileageBatchRefreshSummary: Equatable, Sendable {
    public let attemptedCount: Int
    public let succeededCount: Int
    public let expiredCount: Int
    public let failedCount: Int
    public let skippedCount: Int

    public init(
        attemptedCount: Int = 0,
        succeededCount: Int = 0,
        expiredCount: Int = 0,
        failedCount: Int = 0,
        skippedCount: Int = 0
    ) {
        self.attemptedCount = attemptedCount
        self.succeededCount = succeededCount
        self.expiredCount = expiredCount
        self.failedCount = failedCount
        self.skippedCount = skippedCount
    }

    public var toastSummary: String {
        if attemptedCount == 0 {
            return "暂无已保存登录 Token 的航司可刷新"
        }
        var parts: [String] = []
        if succeededCount > 0 {
            parts.append("成功刷新 \(succeededCount) 家")
        }
        if expiredCount > 0 {
            parts.append("\(expiredCount) 家需重新登录")
        }
        if failedCount > 0 {
            parts.append("\(failedCount) 家请求失败")
        }
        return "批量直连 API：\(parts.joined(separator: "，"))"
    }
}

/// Direct, zero-WebView `URLSession` client that replays captured official airline mileage/expiry APIs
/// using device-local Keychain tokens & cookies. Falls back to prompting WebView login only when
/// no API credential exists yet or the airline returns 401/403/session-expired.
public enum AirlineMileageAPIClient {
    public static let defaultDesktopSafariUserAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"

    /// Allowed safe request header names captured from authenticated WebView XHR/Fetch calls.
    private static let allowedCapturedHeaderNames: Set<String> = [
        "authorization", "token", "x-token", "x-auth-token", "access-token", "accesstoken",
        "x-access-token", "x-csrf-token", "x-xsrf-token", "csrf-token", "skypearl-csrf",
        "x-requested-with", "accept", "accept-language", "origin", "referer", "content-type",
        "channel", "channelno", "client-type", "clientversion", "versioncode", "blackbox",
        "client_id", "client_secret", "x-api-key",
        "app-id", "appid", "x-channel", "x-client"
    ]

    /// Returns `true` when an authenticated credential is eligible for a scheduled background direct API refresh
    /// (i.e. has runnable endpoints and either has never refreshed directly or has exceeded `intervalHours`).
    public static func isDueForScheduledRefresh(
        credential: AirlineAuthSessionCredential,
        intervalHours: Int,
        now: Date = Date()
    ) -> Bool {
        guard credential.hasDirectAPIEndpoints else { return false }
        let clampedHours = max(1, min(48, intervalHours))
        guard let last = credential.lastDirectRefreshAt else { return true }
        return now.timeIntervalSince(last) >= Double(clampedHours) * 3600.0
    }

    public static func sanitizeCapturedHeaders(_ rawHeaders: [String: String]) -> [String: String] {
        var out: [String: String] = [:]
        for (k, v) in rawHeaders {
            let lk = k.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let trimmedVal = v.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedVal.isEmpty, trimmedVal.count <= 4096 else { continue }
            if allowedCapturedHeaderNames.contains(lk)
                || lk.hasPrefix("x-")
                || lk.contains("token")
                || lk.contains("auth")
                || lk.contains("csrf") {
                // Never duplicate `Cookie` inside extraHeaders; cookies are managed cleanly via `StoredHTTPCookie`.
                if lk == "cookie" || lk == "user-agent" || lk == "host" || lk == "content-length" { continue }
                out[k] = trimmedVal
            }
        }
        return out
    }

    /// Root domains permitted for cookie collection and direct API replay per known airline.
    public static func allowedRootDomains(for issuerName: String) -> [String] {
        AirlineMileageAdapterRegistry.adapter(for: issuerName).allowedRootDomains
    }

    public static func isAllowedAirlineURL(_ url: URL, for issuerName: String) -> Bool {
        guard url.scheme?.lowercased() == "https", let host = url.host?.lowercased() else { return false }
        let roots = allowedRootDomains(for: issuerName)
        guard !roots.isEmpty else { return true }
        return roots.contains { root in
            host == root || host.hasSuffix(".\(root)")
        }
    }

    /// Parses a single airline JSON (or JSONP) payload using the airline's dedicated adapter first,
    /// falling back to the generic deterministic JSON parser when the adapter does not recognize the payload.
    public static func parseResponsePayload(
        _ rawText: String,
        for issuerName: String,
        endpointURL: URL? = nil,
        referenceDate: Date = Date()
    ) -> ParsedMileageSnapshot {
        let canonical = IssuerRegistry.matchKnownIssuer(rawIssuer: issuerName)?.canonicalName ?? issuerName
        let unwrapped = AirlineMileageSMSExtractor.unwrapJSONP(rawText)
        let adapter = AirlineMileageAdapterRegistry.adapter(for: canonical)
        if let jsonData = unwrapped.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: jsonData),
           let adapted = adapter.parseJSONResponse(obj, from: endpointURL, referenceDate: referenceDate) {
            return adapted
        }
        return AirlineMileageSMSExtractor.parseTextSnapshot(
            "",
            interceptedJSONBlobs: [unwrapped],
            defaultIssuer: canonical,
            referenceDate: referenceDate
        )
    }

    /// Refreshes mileage balance and expiry batches directly via `URLSession` using the Keychain credential
    /// and the airline's registered `AirlineMileageAdapter`.
    public static func refreshDirectly(
        for account: MileageAccount,
        credentialOverride: AirlineAuthSessionCredential? = nil,
        session: URLSession = .shared,
        persistUpdatedCookies: Bool = true
    ) async -> AirlineDirectAPIRefreshOutcome {
        let startedAt = Date()
        guard var credential = credentialOverride ?? KeychainService.loadAirlineCredential(for: account.issuerName) else {
            return .needsWebLogin(reason: "尚未保存该航司的登录 Token 与接口，请先点击「登录提取 Token」登录一次")
        }
        let targetEndpoints = credential.effectiveDirectAPIEndpoints
        guard !targetEndpoints.isEmpty else {
            return .needsWebLogin(reason: "尚未保存该航司的登录 Token 与接口，请先点击「登录提取 Token」登录一次")
        }

        let adapter = AirlineMileageAdapterRegistry.adapter(for: account.issuerName)
        let referenceDate = Date()
        var parsedSnapshots: [ParsedMileageSnapshot] = []
        var authFailureDetected = false
        var lastErrorMessage: String?
        var succeededCount = 0

        for endpoint in targetEndpoints {
            guard let url = URL(string: endpoint.urlString),
                  isAllowedAirlineURL(url, for: account.issuerName) else {
                continue
            }

            var request = URLRequest(url: url)
            request.httpMethod = endpoint.method
            request.timeoutInterval = 12
            request.httpShouldHandleCookies = false
            request.setValue(credential.userAgent, forHTTPHeaderField: "User-Agent")
            request.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")

            // Apply credential-level auth headers first, then endpoint-specific headers.
            for (k, v) in credential.authHeaders {
                request.setValue(v, forHTTPHeaderField: k)
            }
            for (k, v) in endpoint.extraHeaders {
                request.setValue(v, forHTTPHeaderField: k)
            }
            if let ct = endpoint.contentType, !ct.isEmpty {
                request.setValue(ct, forHTTPHeaderField: "Content-Type")
            }
            let cookieHeader = credential.cookieHeader(for: url)
            if !cookieHeader.isEmpty {
                request.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
            }
            if let body = endpoint.requestBody, !body.isEmpty, endpoint.method != "GET" && endpoint.method != "HEAD" {
                request.httpBody = body.data(using: .utf8)
            }
            adapter.decorateRequest(&request, endpoint: endpoint, credential: credential)

            do {
                let (data, response) = try await session.data(for: request)
                guard let http = response as? HTTPURLResponse else { continue }

                // Capture any rolling Set-Cookie headers to keep the Keychain session fresh.
                if let headerFields = http.allHeaderFields as? [String: String],
                   let respURL = http.url {
                    let responseCookies = HTTPCookie.cookies(withResponseHeaderFields: headerFields, for: respURL)
                    credential.mergeResponseCookies(responseCookies)
                }

                if http.statusCode == 401 || http.statusCode == 403 {
                    authFailureDetected = true
                    continue
                }
                if let respURL = http.url {
                    let wasRedirected = respURL.host?.lowercased() != url.host?.lowercased()
                        || respURL.path.lowercased() != url.path.lowercased()
                    let finalURL = respURL.absoluteString.lowercased()
                    if wasRedirected && (finalURL.contains("login") || finalURL.contains("signin") || finalURL.contains("passport") || finalURL.contains("oauth")) {
                        authFailureDetected = true
                        continue
                    }
                }
                guard (200...299).contains(http.statusCode),
                      let text = String(data: data, encoding: .utf8) else {
                    lastErrorMessage = "接口返回 HTTP \(http.statusCode)"
                    continue
                }
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.hasPrefix("<!") || trimmed.lowercased().hasPrefix("<html") {
                    // HTML response on a JSON API endpoint almost always indicates an SSO login redirect or WAF challenge.
                    authFailureDetected = true
                    continue
                }
                if adapter.isAuthExpiredResponse(statusCode: http.statusCode, finalURL: http.url, bodyText: trimmed)
                    || isAuthExpiredJSONResponse(trimmed) {
                    authFailureDetected = true
                    continue
                }
                let unwrapped = AirlineMileageSMSExtractor.unwrapJSONP(trimmed)
                if unwrapped.hasPrefix("{") || unwrapped.hasPrefix("[") {
                    let parsed = parseResponsePayload(
                        unwrapped,
                        for: account.issuerName,
                        endpointURL: url,
                        referenceDate: referenceDate
                    )
                    parsedSnapshots.append(parsed)
                    succeededCount += 1
                }
            } catch {
                lastErrorMessage = error.localizedDescription
            }
        }

        let elapsedMs = max(1, Int(Date().timeIntervalSince(startedAt) * 1000))

        if !parsedSnapshots.isEmpty {
            let snapshot = AirlineAdapterParsingHelpers.mergeSnapshots(parsedSnapshots, issuerName: account.issuerName)
            if snapshot.hasUsefulData {
                if persistUpdatedCookies {
                    credential.lastDirectRefreshAt = Date()
                    try? KeychainService.saveAirlineCredential(credential, for: account.issuerName)
                }
                return .success(snapshot: snapshot, endpointCount: succeededCount, elapsedMs: elapsedMs)
            }
        }

        if authFailureDetected {
            return .tokenExpired(reason: "\(account.issuerName) 登录 Token/Cookie 已过期，请点击「重新登录 / 续签 Token」重新登录")
        }
        if let lastErrorMessage {
            return .failed("直连 \(account.issuerName) 接口失败：\(lastErrorMessage)")
        }
        return .tokenExpired(reason: "\(account.issuerName) 接口未返回有效里程数据，请重新登录更新接口")
    }

    /// Detects common Chinese & English airline API auth-failure JSON payloads.
    public static func isAuthExpiredJSONResponse(_ jsonText: String) -> Bool {
        let sample = String(jsonText.prefix(1500)).lowercased()
        let markers = [
            "未登录", "请先登录", "请重新登录", "登录已过期", "登录失效", "会话已过期", "会话失效",
            "token expired", "token invalid", "invalid token", "unauthorized", "not logged in",
            "session expired", "need login", "notlogin", "unlogin"
        ]
        if markers.contains(where: { sample.contains($0) }) {
            return true
        }
        return false
    }

    /// Produces a privacy-safe schema skeleton of a JSON payload (field names + value types only, ZERO personal values)
    /// for diagnosing new airline endpoints without leaking card numbers, balances, names, or tokens.
    public static func summarizeJSONSchema(from jsonString: String, maxDepth: Int = 4) -> String {
        guard let data = jsonString.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) else {
            return "(non-JSON)"
        }
        let skeleton = buildSchemaNode(obj, depth: 0, maxDepth: maxDepth)
        guard JSONSerialization.isValidJSONObject(skeleton),
              let outData = try? JSONSerialization.data(withJSONObject: skeleton, options: [.sortedKeys]),
              let out = String(data: outData, encoding: .utf8) else {
            return "{}"
        }
        return String(out.prefix(1200))
    }

    private static func buildSchemaNode(_ value: Any, depth: Int, maxDepth: Int) -> Any {
        if depth >= maxDepth { return "..." }
        if let dict = value as? [String: Any] {
            var out: [String: Any] = [:]
            for (k, v) in dict.sorted(by: { $0.key < $1.key }).prefix(24) {
                out[k] = buildSchemaNode(v, depth: depth + 1, maxDepth: maxDepth)
            }
            return out
        }
        if let arr = value as? [Any] {
            if let first = arr.first {
                return [buildSchemaNode(first, depth: depth + 1, maxDepth: maxDepth)]
            }
            return []
        }
        if let n = value as? NSNumber {
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return "bool" }
            return "number"
        }
        if value is String { return "string" }
        if value is NSNull { return "null" }
        return "value"
    }

    /// Exports a redacted, privacy-safe summary of captured API endpoints (URLs, methods, header NAMES only, JSON key schemas)
    /// with ZERO cookies, tokens, member numbers, or personal info.
    public static func sanitizedAPIDiagnostic(for issuerName: String) -> String? {
        guard let cred = KeychainService.loadAirlineCredential(for: issuerName) else { return nil }
        var lines: [String] = [
            "Airline: \(cred.issuerName)",
            "CookiesCount: \(cred.cookies.count) (values redacted)",
            "AuthHeaderNames: \(cred.authHeaders.keys.sorted().joined(separator: ", "))",
            "Endpoints (\(cred.endpoints.count)):"
        ]
        for (idx, ep) in cred.endpoints.enumerated() {
            let safeURL: String = {
                guard var comps = URLComponents(string: ep.urlString) else { return ep.urlString }
                if let items = comps.queryItems, !items.isEmpty {
                    comps.queryItems = items.map { URLQueryItem(name: $0.name, value: "<redacted>") }
                }
                return comps.string ?? ep.urlString
            }()
            lines.append("[\(idx + 1)] \(ep.method) \(safeURL)")
            if !ep.extraHeaders.isEmpty {
                lines.append("    Headers: \(ep.extraHeaders.keys.sorted().joined(separator: ", "))")
            }
            if !ep.responseSchemaSummary.isEmpty {
                lines.append("    Schema: \(ep.responseSchemaSummary)")
            }
        }
        return lines.joined(separator: "\n")
    }
}
