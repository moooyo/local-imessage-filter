import DealRadarCore
import Foundation

public extension AirlineAuthSessionCredential {
    /// Returns the deduplicated list of endpoints ready for direct replay: captured endpoints first
    /// (preserving live request bodies / headers such as `BlackBox`), followed by any missing official
    /// default endpoints supplied by the airline's adapter.
    var effectiveDirectAPIEndpoints: [AirlineCapturedEndpoint] {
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

    var hasDirectAPIEndpoints: Bool {
        !effectiveDirectAPIEndpoints.isEmpty
    }
}

/// Live `AirlineMileageDirectClient` implementation backed by `AirlineMileageAPIClient` and
/// `AirlineMileageAdapterRegistry` for macOS airline session refreshes.
public struct LiveAirlineMileageDirectClient: AirlineMileageDirectClient {
    public init() {}

    public func refresh(
        credential: AirlineAuthSessionCredential,
        timeoutSeconds: TimeInterval = 20
    ) async -> (outcome: AirlineDirectAPIRefreshOutcome, updatedCredential: AirlineAuthSessionCredential) {
        await AirlineMileageAPIClient.refreshDirectly(
            credential: credential,
            timeoutSeconds: timeoutSeconds
        )
    }
}

/// Direct, zero-WebView `URLSession` client that replays captured official airline mileage/expiry APIs
/// using device-local Keychain tokens & cookies. Falls back to prompting WebView login only when
/// no API credential exists yet or the airline returns 401/403/session-expired.
public enum AirlineMileageAPIClient {
    public static let defaultDesktopSafariUserAgent = AirlineAuthSessionCredential.defaultDesktopSafariUserAgent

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
        let unwrapped = AirlineJSONParser.unwrapJSONP(rawText)
        let adapter = AirlineMileageAdapterRegistry.adapter(for: canonical)
        if let jsonData = unwrapped.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: jsonData),
           let adapted = adapter.parseJSONResponse(obj, from: endpointURL, referenceDate: referenceDate) {
            return adapted
        }
        return AirlineJSONParser.parseJSONBlobs(
            [unwrapped],
            defaultIssuer: canonical,
            referenceDate: referenceDate
        )
    }

    /// Refreshes mileage balance and expiry batches directly via `URLSession` using the Keychain credential
    /// Dedicated cacheless ephemeral session so airline direct API calls don't pollute `URLSession.shared` disk cache.
    public static let defaultSession: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.urlCache = nil
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        cfg.httpMaximumConnectionsPerHost = 6
        return URLSession(configuration: cfg)
    }()

    /// and the airline's registered `AirlineMileageAdapter`.
    public static func refreshDirectly(
        credential initialCredential: AirlineAuthSessionCredential,
        session: URLSession = defaultSession,
        timeoutSeconds: TimeInterval = 20
    ) async -> (outcome: AirlineDirectAPIRefreshOutcome, updatedCredential: AirlineAuthSessionCredential) {
        let startedAt = Date()
        var credential = initialCredential
        let issuerName = credential.issuerName
        let targetEndpoints = credential.effectiveDirectAPIEndpoints
        guard !targetEndpoints.isEmpty else {
            return (.needsWebLogin(reason: "尚未保存该航司的登录 Token 与接口，请先登录提取 Token"), credential)
        }

        let adapter = AirlineMileageAdapterRegistry.adapter(for: issuerName)
        let referenceDate = Date()

        var preparedRequests: [(index: Int, url: URL, request: URLRequest)] = []
        for (idx, endpoint) in targetEndpoints.enumerated() {
            guard let url = URL(string: endpoint.urlString),
                  isAllowedAirlineURL(url, for: issuerName) else {
                continue
            }
            var request = URLRequest(url: url)
            request.httpMethod = endpoint.method
            request.timeoutInterval = timeoutSeconds
            request.httpShouldHandleCookies = false
            request.setValue(credential.userAgent, forHTTPHeaderField: "User-Agent")
            request.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")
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
            preparedRequests.append((idx, url, request))
        }

        struct EndpointFetchResult: Sendable {
            let index: Int
            let url: URL
            let data: Data?
            let response: HTTPURLResponse?
            let errorMessage: String?
        }

        let fetched: [EndpointFetchResult] = await withTaskGroup(of: EndpointFetchResult.self) { group in
            for item in preparedRequests {
                group.addTask {
                    do {
                        let (data, response) = try await session.data(for: item.request)
                        return EndpointFetchResult(
                            index: item.index,
                            url: item.url,
                            data: data,
                            response: response as? HTTPURLResponse,
                            errorMessage: nil
                        )
                    } catch {
                        return EndpointFetchResult(
                            index: item.index,
                            url: item.url,
                            data: nil,
                            response: nil,
                            errorMessage: error.localizedDescription
                        )
                    }
                }
            }
            var results: [EndpointFetchResult] = []
            results.reserveCapacity(preparedRequests.count)
            for await r in group { results.append(r) }
            return results.sorted { $0.index < $1.index }
        }

        var parsedSnapshots: [ParsedMileageSnapshot] = []
        var authFailureDetected = false
        var lastErrorMessage: String?
        var succeededCount = 0

        for res in fetched {
            let url = res.url
            if let errMsg = res.errorMessage {
                lastErrorMessage = errMsg
                continue
            }
            guard let http = res.response, let data = res.data else { continue }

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
                authFailureDetected = true
                continue
            }
            if adapter.isAuthExpiredResponse(statusCode: http.statusCode, finalURL: http.url, bodyText: trimmed)
                || isAuthExpiredJSONResponse(trimmed) {
                authFailureDetected = true
                continue
            }
            let unwrapped = AirlineJSONParser.unwrapJSONP(trimmed)
            if unwrapped.hasPrefix("{") || unwrapped.hasPrefix("[") {
                let parsed = parseResponsePayload(
                    unwrapped,
                    for: issuerName,
                    endpointURL: url,
                    referenceDate: referenceDate
                )
                parsedSnapshots.append(parsed)
                succeededCount += 1
            }
        }

        let elapsedMs = max(1, Int(Date().timeIntervalSince(startedAt) * 1000))

        if !parsedSnapshots.isEmpty {
            let snapshot = AirlineAdapterParsingHelpers.mergeSnapshots(parsedSnapshots, issuerName: issuerName)
            if snapshot.hasUsefulData {
                credential.lastDirectRefreshAt = Date()
                return (.success(snapshot: snapshot, endpointCount: succeededCount, elapsedMs: elapsedMs), credential)
            }
        }

        if authFailureDetected {
            return (.tokenExpired(reason: "\(issuerName) 登录 Token/Cookie 已过期，请重新登录续签"), credential)
        }
        if let lastErrorMessage {
            return (.failed("直连 \(issuerName) 接口失败：\(lastErrorMessage)"), credential)
        }
        return (.tokenExpired(reason: "\(issuerName) 接口未返回有效里程数据，请重新登录更新接口"), credential)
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

    /// Redacts query parameter values from a URL while preserving parameter names for diagnostics.
    public static func redactURLQuery(_ urlString: String) -> String {
        guard var comps = URLComponents(string: urlString) else { return urlString }
        if let items = comps.queryItems, !items.isEmpty {
            comps.queryItems = items.map { URLQueryItem(name: $0.name, value: "<redacted>") }
        }
        return comps.string ?? urlString
    }

    /// Exports a redacted, privacy-safe summary of captured API endpoints (URLs, methods, header NAMES only, JSON key schemas)
    /// with ZERO cookies, tokens, member numbers, or personal info.
    public static func sanitizedAPIDiagnostic(for entitlementId: String) -> String? {
        guard let cred = AirlineKeychainStore.load(entitlementId: entitlementId) else { return nil }
        var lines: [String] = [
            "Airline: \(cred.issuerName)",
            "CookiesCount: \(cred.cookies.count) (values redacted)",
            "AuthHeaderNames: \(cred.authHeaders.keys.sorted().joined(separator: ", "))",
            "Endpoints (\(cred.endpoints.count)):"
        ]
        for (idx, ep) in cred.endpoints.enumerated() {
            let safeURL = redactURLQuery(ep.urlString)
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
