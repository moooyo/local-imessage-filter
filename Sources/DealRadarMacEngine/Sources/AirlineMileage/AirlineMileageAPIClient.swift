import DealRadarCore
import Foundation
import os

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

    public func keepAlive(
        credential: AirlineAuthSessionCredential,
        timeoutSeconds: TimeInterval = 12
    ) async -> (outcome: AirlineSessionKeepAliveOutcome, updatedCredential: AirlineAuthSessionCredential) {
        await AirlineMileageAPIClient.pingKeepAlive(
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
    private static let logger = Logger(subsystem: "dev.moooyo.rewardsfilter", category: "AirlineDirectAPI")

    /// Allowed safe request header names captured from authenticated WebView XHR/Fetch calls.
    private static let allowedCapturedHeaderNames: Set<String> = [
        "authorization", "token", "x-token", "x-auth-token", "access-token", "accesstoken",
        "x-access-token", "x-csrf-token", "x-xsrf-token", "csrf-token", "skypearl-csrf",
        "x-requested-with", "accept", "accept-language", "origin", "referer", "content-type",
        "channel", "channelno", "client-type", "clientversion", "versioncode", "blackbox",
        "site", "language", "languagecode", "currencycode",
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

    /// Upgrades an insecure `http://` airline redirect (common on reverse-proxied airline OAuth callbacks such as
    /// Air China `302 Location: http://ffp.airchina.com.cn/`) back to `https://` when the host is allowed.
    public static func upgradingHTTPToHTTPSIfAllowed(_ url: URL, for issuerName: String) -> URL? {
        guard url.scheme?.lowercased() == "http" else { return nil }
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: true) else { return nil }
        components.scheme = "https"
        if components.port == 80 {
            components.port = nil
        }
        guard let upgraded = components.url,
              isAllowedAirlineURL(upgraded, for: issuerName) else {
            return nil
        }
        return upgraded
    }

    /// Parses a single airline JSON (or JSONP) payload using the airline's dedicated adapter first.
    /// Falls back to the generic deterministic JSON parser ONLY when the adapter returns `.unrecognized`
    /// (never when the adapter explicitly rejected a business-error payload with `.ignored` or `.transientError`).
    public static func parseResponsePayload(
        _ rawText: String,
        for issuerName: String,
        endpointURL: URL? = nil,
        referenceDate: Date = Date()
    ) -> ParsedMileageSnapshot {
        parseResponsePayloadDetailed(
            rawText,
            for: issuerName,
            endpointURL: endpointURL,
            referenceDate: referenceDate
        ).snapshot
    }

    internal static func parseResponsePayloadDetailed(
        _ rawText: String,
        for issuerName: String,
        endpointURL: URL? = nil,
        referenceDate: Date = Date()
    ) -> (snapshot: ParsedMileageSnapshot, transientError: String?) {
        let canonical = IssuerRegistry.matchKnownIssuer(rawIssuer: issuerName)?.canonicalName ?? issuerName
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        let adapter = AirlineMileageAdapterRegistry.adapter(for: canonical)
        let emptySnapshot = ParsedMileageSnapshot(
            issuerName: canonical,
            programName: AirlineMileageCatalog.preset(for: canonical)?.programName
        )
        if trimmed.hasPrefix("<!") || trimmed.lowercased().hasPrefix("<html") {
            switch adapter.parseHTMLResponse(trimmed, from: endpointURL, referenceDate: referenceDate) {
            case .parsed(let htmlParsed):
                return (htmlParsed, nil)
            case .transientError(let detail):
                return (emptySnapshot, detail)
            case .ignored, .unrecognized:
                return (emptySnapshot, nil)
            }
        }
        let unwrapped = AirlineJSONParser.unwrapJSONP(rawText)
        if let jsonData = unwrapped.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: jsonData) {
            switch adapter.parseJSONResponse(obj, from: endpointURL, referenceDate: referenceDate) {
            case .parsed(let adapted):
                return (adapted, nil)
            case .transientError(let detail):
                return (emptySnapshot, detail)
            case .ignored:
                return (emptySnapshot, nil)
            case .unrecognized:
                break
            }
        }
        let generic = AirlineJSONParser.parseJSONBlobs(
            [unwrapped],
            defaultIssuer: canonical,
            referenceDate: referenceDate
        )
        return (generic, nil)
    }

    /// Dedicated cacheless ephemeral session so airline direct API calls don't pollute `URLSession.shared` disk cache.
    public static let defaultSession: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.urlCache = nil
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        cfg.httpMaximumConnectionsPerHost = 6
        return URLSession(configuration: cfg)
    }()

    private static func isLoginRedirectURL(_ url: URL, adapter: any AirlineMileageAdapter) -> Bool {
        if adapter.matchesKnownEndpoint(url.absoluteString) {
            return false
        }
        let lower = url.absoluteString.lowercased()
        if lower.contains("login") || lower.contains("signin") || lower.contains("sign-in")
            || lower.contains("passport") || lower.contains("oauth") || lower.contains("sso.") {
            return true
        }
        return adapter.isAuthExpiredResponse(statusCode: 302, finalURL: url, bodyText: "")
    }

    /// Per-request redirect handler that preserves rolling `Set-Cookie` headers across hops,
    /// follows adapter-approved silent OAuth2 SSO renewals, blocks cross-domain redirects outside
    /// the airline's allowlist, and halts interactive login-page redirects early.
    private final class AirlineRedirectDelegate: NSObject, URLSessionTaskDelegate, Sendable {
        private struct RedirectState: Sendable {
            var credential: AirlineAuthSessionCredential
            var cookies: [HTTPCookie] = []
            var redirectedToLogin: Bool = false
            var sawSilentSSOHop: Bool = false
            var completedSilentSSORenewal: Bool = false
            var redirectCount: Int = 0
        }

        private let issuerName: String
        private let state: OSAllocatedUnfairLock<RedirectState>

        init(issuerName: String, credential: AirlineAuthSessionCredential) {
            self.issuerName = issuerName
            self.state = OSAllocatedUnfairLock(initialState: RedirectState(credential: credential))
        }

        var collectedCookies: [HTTPCookie] {
            state.withLock { $0.cookies }
        }

        var redirectedToLogin: Bool {
            state.withLock { $0.redirectedToLogin }
        }

        var completedSilentSSORenewal: Bool {
            state.withLock { $0.completedSilentSSORenewal }
        }

        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest,
            completionHandler: @escaping (URLRequest?) -> Void
        ) {
            if let headers = response.allHeaderFields as? [String: String],
               let respURL = response.url {
                let incoming = HTTPCookie.cookies(withResponseHeaderFields: headers, for: respURL)
                if !incoming.isEmpty {
                    state.withLock { st in
                        st.cookies.append(contentsOf: incoming)
                        st.credential.mergeResponseCookies(incoming)
                    }
                }
            }

            let exceededHopLimit = state.withLock { st -> Bool in
                st.redirectCount += 1
                return st.redirectCount > 8
            }
            guard !exceededHopLimit, let rawTargetURL = request.url else {
                completionHandler(nil)
                return
            }
            let targetURL = AirlineMileageAPIClient.upgradingHTTPToHTTPSIfAllowed(rawTargetURL, for: issuerName) ?? rawTargetURL
            let adapter = AirlineMileageAdapterRegistry.adapter(for: issuerName)
            let isSilentSSOHop = adapter.allowsSilentSSORedirect(to: targetURL)
            if isSilentSSOHop {
                state.withLock { $0.sawSilentSSOHop = true }
            } else if AirlineMileageAPIClient.isLoginRedirectURL(targetURL, adapter: adapter) {
                state.withLock { $0.redirectedToLogin = true }
                completionHandler(nil)
                return
            }
            guard AirlineMileageAPIClient.isAllowedAirlineURL(targetURL, for: issuerName) else {
                completionHandler(nil)
                return
            }
            if !isSilentSSOHop {
                state.withLock { st in
                    if st.sawSilentSSOHop {
                        st.completedSilentSSORenewal = true
                    }
                }
            }

            var updated = request
            updated.url = targetURL
            updated.httpShouldHandleCookies = false
            let cookieHeader = state.withLock { $0.credential.cookieHeader(for: targetURL) }
            // Explicitly clear any inherited `Cookie` header when redirecting to a host/path with no matching cookies.
            updated.setValue(cookieHeader.isEmpty ? nil : cookieHeader, forHTTPHeaderField: "Cookie")
            completionHandler(updated)
        }
    }

    /// Refreshes mileage balance and expiry batches directly via `URLSession` using the Keychain credential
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
            return (.needsWebLogin(reason: "尚未保存该航司的登录 Token 与接口，请先登录提取 Token"), initialCredential)
        }

        let adapter = AirlineMileageAdapterRegistry.adapter(for: issuerName)
        let referenceDate = Date()

        struct EndpointFetchResult: Sendable {
            let index: Int
            let url: URL
            let data: Data?
            let response: HTTPURLResponse?
            let redirectedToLogin: Bool
            let completedSilentSSORenewal: Bool
            let intermediateCookies: [HTTPCookie]
            let errorMessage: String?
        }

        for attempt in 0..<2 {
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

            let baseCredential = credential
            let fetched: [EndpointFetchResult] = await withTaskGroup(of: EndpointFetchResult.self) { group in
                for item in preparedRequests {
                    group.addTask {
                        let redirectDelegate = AirlineRedirectDelegate(
                            issuerName: issuerName,
                            credential: baseCredential
                        )
                        do {
                            let (data, response) = try await session.data(for: item.request, delegate: redirectDelegate)
                            return EndpointFetchResult(
                                index: item.index,
                                url: item.url,
                                data: data,
                                response: response as? HTTPURLResponse,
                                redirectedToLogin: redirectDelegate.redirectedToLogin,
                                completedSilentSSORenewal: redirectDelegate.completedSilentSSORenewal,
                                intermediateCookies: redirectDelegate.collectedCookies,
                                errorMessage: nil
                            )
                        } catch {
                            return EndpointFetchResult(
                                index: item.index,
                                url: item.url,
                                data: nil,
                                response: nil,
                                redirectedToLogin: redirectDelegate.redirectedToLogin,
                                completedSilentSSORenewal: redirectDelegate.completedSilentSSORenewal,
                                intermediateCookies: redirectDelegate.collectedCookies,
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

            // If an endpoint silently completed OAuth2 SSO renewal on attempt 0 (minting fresh session cookies),
            // replay once with those freshly minted cookies so all endpoints succeed cleanly.
            if attempt == 0 {
                let ssoRenewedResults = fetched.filter { $0.completedSilentSSORenewal && !$0.redirectedToLogin }
                if !ssoRenewedResults.isEmpty {
                    var renewedCredential = baseCredential
                    for res in ssoRenewedResults {
                        renewedCredential.mergeResponseCookies(res.intermediateCookies)
                        if let http = res.response,
                           let headerFields = http.allHeaderFields as? [String: String],
                           let respURL = http.url {
                            let finalCookies = HTTPCookie.cookies(withResponseHeaderFields: headerFields, for: respURL)
                            renewedCredential.mergeResponseCookies(finalCookies)
                        }
                    }
                    if renewedCredential.cookies != baseCredential.cookies {
                        credential = renewedCredential
                        continue
                    }
                }
            }

            var parsedSnapshots: [ParsedMileageSnapshot] = []
            var authFailureDetected = false
            var dedicatedExpiryAuthFailed = false
            var dedicatedExpiryTransientFailed = false
            var dedicatedExpirySucceeded = false
            var lastErrorMessage: String?
            var succeededCount = 0

            for res in fetched {
                let url = res.url
                let isDedicatedExpiry = adapter.isDedicatedExpiryEndpoint(url)
                if !res.intermediateCookies.isEmpty {
                    credential.mergeResponseCookies(res.intermediateCookies)
                }
                if res.redirectedToLogin {
                    logger.error("Direct API redirected to login: issuer=\(issuerName, privacy: .public) path=\(url.path, privacy: .public)")
                    authFailureDetected = true
                    if isDedicatedExpiry { dedicatedExpiryAuthFailed = true }
                    continue
                }
                if let errMsg = res.errorMessage {
                    lastErrorMessage = errMsg
                    if isDedicatedExpiry { dedicatedExpiryTransientFailed = true }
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
                    logger.error("Direct API HTTP auth failure: issuer=\(issuerName, privacy: .public) path=\(url.path, privacy: .public) status=\(http.statusCode)")
                    authFailureDetected = true
                    if isDedicatedExpiry { dedicatedExpiryAuthFailed = true }
                    continue
                }
                if (300...399).contains(http.statusCode),
                   let location = http.value(forHTTPHeaderField: "Location"),
                   let locationURL = URL(string: location, relativeTo: http.url ?? url)?.absoluteURL,
                   isLoginRedirectURL(locationURL, adapter: adapter) {
                    authFailureDetected = true
                    if isDedicatedExpiry { dedicatedExpiryAuthFailed = true }
                    continue
                }
                if let respURL = http.url {
                    let wasRedirected = respURL.host?.lowercased() != url.host?.lowercased()
                        || respURL.path.lowercased() != url.path.lowercased()
                    if wasRedirected && isLoginRedirectURL(respURL, adapter: adapter) {
                        authFailureDetected = true
                        if isDedicatedExpiry { dedicatedExpiryAuthFailed = true }
                        continue
                    }
                }
                guard (200...299).contains(http.statusCode),
                      let text = String(data: data, encoding: .utf8) else {
                    lastErrorMessage = "接口返回 HTTP \(http.statusCode)"
                    if isDedicatedExpiry { dedicatedExpiryTransientFailed = true }
                    continue
                }
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.hasPrefix("<!") || trimmed.lowercased().hasPrefix("<html") {
                    switch adapter.parseHTMLResponse(trimmed, from: http.url ?? url, referenceDate: referenceDate) {
                    case .parsed(let parsed):
                        if parsed.hasUsefulData || parsed.expiryBatchesVerified || parsed.tierName != nil || parsed.memberNumber != nil {
                            parsedSnapshots.append(parsed)
                            succeededCount += 1
                            if isDedicatedExpiry && (parsed.expiryBatchesVerified || !parsed.expiringBatches.isEmpty) {
                                dedicatedExpirySucceeded = true
                            }
                        }
                    case .transientError(let detail):
                        lastErrorMessage = "接口返回业务异常（\(detail)）"
                        if isDedicatedExpiry { dedicatedExpiryTransientFailed = true }
                    case .ignored:
                        break
                    case .unrecognized:
                        authFailureDetected = true
                        if isDedicatedExpiry { dedicatedExpiryAuthFailed = true }
                    }
                    continue
                }
                if adapter.isAuthExpiredResponse(statusCode: http.statusCode, finalURL: http.url, bodyText: trimmed)
                    || isAuthExpiredJSONResponse(trimmed) {
                    let diagCode = redactedJSONStatusCode(from: trimmed)
                    logger.error("Direct API auth expired: issuer=\(issuerName, privacy: .public) path=\(url.path, privacy: .public) status=\(http.statusCode) code=\(diagCode, privacy: .public)")
                    authFailureDetected = true
                    if isDedicatedExpiry { dedicatedExpiryAuthFailed = true }
                    continue
                }
                let unwrapped = AirlineJSONParser.unwrapJSONP(trimmed)
                if unwrapped.hasPrefix("{") || unwrapped.hasPrefix("[") {
                    let (parsed, transientError) = parseResponsePayloadDetailed(
                        unwrapped,
                        for: issuerName,
                        endpointURL: url,
                        referenceDate: referenceDate
                    )
                    if let transientError {
                        let diagCode = redactedJSONStatusCode(from: unwrapped)
                        logger.error("Direct API transient business error: issuer=\(issuerName, privacy: .public) path=\(url.path, privacy: .public) status=\(http.statusCode) code=\(diagCode, privacy: .public)")
                        lastErrorMessage = "接口返回业务异常（\(transientError)）"
                        if isDedicatedExpiry { dedicatedExpiryTransientFailed = true }
                    } else if parsed.hasUsefulData || parsed.expiryBatchesVerified || parsed.tierName != nil || parsed.memberNumber != nil {
                        parsedSnapshots.append(parsed)
                        succeededCount += 1
                        if isDedicatedExpiry && (parsed.expiryBatchesVerified || !parsed.expiringBatches.isEmpty) {
                            dedicatedExpirySucceeded = true
                        }
                    } else {
                        let diagCode = redactedJSONStatusCode(from: unwrapped)
                        logger.error("Direct API yielded no usable data: issuer=\(issuerName, privacy: .public) path=\(url.path, privacy: .public) status=\(http.statusCode) code=\(diagCode, privacy: .public)")
                    }
                }
            }

            let elapsedMs = max(1, Int(Date().timeIntervalSince(startedAt) * 1000))

            if !parsedSnapshots.isEmpty {
                var snapshot = AirlineAdapterParsingHelpers.mergeSnapshots(parsedSnapshots, issuerName: issuerName)
                // If a dedicated expiry endpoint failed with auth failure, never swallow it even if a homepage/summary
                // endpoint reported a partial or zero-expiry figure.
                if dedicatedExpiryAuthFailed && !dedicatedExpirySucceeded {
                    return (.tokenExpired(reason: "\(issuerName) 到期明细接口鉴权已失效，请重新登录续签"), initialCredential)
                }
                // If a dedicated expiry endpoint failed with a transient/HTTP error and no dedicated expiry
                // endpoint succeeded, do not treat homepage/summary zero-expiry or partial current-month batches
                // as authoritative (which would overwrite/wipe existing future batches).
                if dedicatedExpiryTransientFailed && !dedicatedExpirySucceeded {
                    snapshot.expiringBatches = []
                    snapshot.expiryBatchesVerified = false
                }
                // Do not silently swallow an auth failure if either spendable balance or verified expiry details are missing.
                if authFailureDetected && (snapshot.availableBalance == nil || !snapshot.expiryBatchesVerified) {
                    return (.tokenExpired(reason: "\(issuerName) 部分接口鉴权已失效，请重新登录续签"), initialCredential)
                }
                if snapshot.hasUsefulData || snapshot.expiryBatchesVerified {
                    credential.lastDirectRefreshAt = Date()
                    return (.success(snapshot: snapshot, endpointCount: succeededCount, elapsedMs: elapsedMs), credential)
                }
            }

            if authFailureDetected {
                return (.tokenExpired(reason: "\(issuerName) 登录 Token/Cookie 已过期，请重新登录续签"), initialCredential)
            }
            if let lastErrorMessage {
                return (.failed("直连 \(issuerName) 接口失败：\(lastErrorMessage)"), initialCredential)
            }
            return (.tokenExpired(reason: "\(issuerName) 接口未返回有效里程数据，请重新登录更新接口"), initialCredential)
        }

        return (.tokenExpired(reason: "\(issuerName) 登录 Token/Cookie 已过期，请重新登录续签"), initialCredential)
    }

    /// Sends a lightweight keep-alive request for airlines whose server-side web sessions time out quickly
    /// while idle (e.g. Air China ~15–20 min idle timeout), with optional silent OAuth2 SSO renewal fallback.
    public static func pingKeepAlive(
        credential initialCredential: AirlineAuthSessionCredential,
        session: URLSession = defaultSession,
        timeoutSeconds: TimeInterval = 12
    ) async -> (outcome: AirlineSessionKeepAliveOutcome, updatedCredential: AirlineAuthSessionCredential) {
        let issuerName = initialCredential.issuerName
        let adapter = AirlineMileageAdapterRegistry.adapter(for: issuerName)
        guard let keepAlive = adapter.sessionKeepAlive,
              !initialCredential.cookies.isEmpty || !initialCredential.authHeaders.isEmpty,
              let pingURL = URL(string: keepAlive.urlString),
              isAllowedAirlineURL(pingURL, for: issuerName) else {
            return (.skipped, initialCredential)
        }

        var request = URLRequest(url: pingURL)
        request.httpMethod = "GET"
        request.timeoutInterval = timeoutSeconds
        request.httpShouldHandleCookies = false
        request.setValue(initialCredential.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")
        let cookieHeader = initialCredential.cookieHeader(for: pingURL)
        if !cookieHeader.isEmpty {
            request.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
        }

        let delegate = AirlineRedirectDelegate(issuerName: issuerName, credential: initialCredential)
        do {
            let (data, response) = try await session.data(for: request, delegate: delegate)
            guard let http = response as? HTTPURLResponse else {
                return (.failed, initialCredential)
            }
            if !delegate.redirectedToLogin && (500...599).contains(http.statusCode) {
                return (.failed, initialCredential)
            }
            let bodyText = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let isAlive = !delegate.redirectedToLogin
                && (200...299).contains(http.statusCode)
                && !adapter.isAuthExpiredResponse(statusCode: http.statusCode, finalURL: http.url, bodyText: bodyText)
                && !isAuthExpiredJSONResponse(bodyText)

            if isAlive {
                var updated = initialCredential
                updated.mergeResponseCookies(delegate.collectedCookies)
                if let headerFields = http.allHeaderFields as? [String: String],
                   let respURL = http.url {
                    updated.mergeResponseCookies(HTTPCookie.cookies(withResponseHeaderFields: headerFields, for: respURL))
                }
                return (.alive, updated)
            }
        } catch {
            // Transient offline / wake-from-sleep error: leave session untouched and retry next cycle.
            return (.failed, initialCredential)
        }

        // Primary lightweight probe reported session expired; try silent OAuth2 SSO renewal once if configured.
        if let renewStr = keepAlive.ssoRenewURLString,
           let renewURL = URL(string: renewStr),
           isAllowedAirlineURL(renewURL, for: issuerName) {
            var renewReq = URLRequest(url: renewURL)
            renewReq.httpMethod = "GET"
            renewReq.timeoutInterval = timeoutSeconds
            renewReq.httpShouldHandleCookies = false
            renewReq.setValue(initialCredential.userAgent, forHTTPHeaderField: "User-Agent")
            renewReq.setValue("text/html,application/xhtml+xml,*/*;q=0.8", forHTTPHeaderField: "Accept")
            let renewCookies = initialCredential.cookieHeader(for: renewURL)
            if !renewCookies.isEmpty {
                renewReq.setValue(renewCookies, forHTTPHeaderField: "Cookie")
            }
            let renewDelegate = AirlineRedirectDelegate(issuerName: issuerName, credential: initialCredential)
            do {
                let (_, renewResp) = try await session.data(for: renewReq, delegate: renewDelegate)
                if renewDelegate.completedSilentSSORenewal,
                   !renewDelegate.redirectedToLogin,
                   let http = renewResp as? HTTPURLResponse,
                   (200...299).contains(http.statusCode) {
                    var renewed = initialCredential
                    renewed.mergeResponseCookies(renewDelegate.collectedCookies)
                    if let headerFields = http.allHeaderFields as? [String: String],
                       let respURL = http.url {
                        renewed.mergeResponseCookies(HTTPCookie.cookies(withResponseHeaderFields: headerFields, for: respURL))
                    }
                    return (.alive, renewed)
                }
            } catch {
                return (.failed, initialCredential)
            }
        }

        return (.expired, initialCredential)
    }

    /// Extracts only non-sensitive status/result code fields for redacted diagnostic logging.
    private static func redactedJSONStatusCode(from jsonText: String) -> String {
        let unwrapped = AirlineJSONParser.unwrapJSONP(jsonText)
        guard let data = unwrapped.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return "non-json"
        }
        var parts: [String] = []
        for key in ["resultCode", "bizCode", "code", "state", "loginStatus"] {
            if let val = AirlineAdapterParsingHelpers.string(from: dict[key]) {
                parts.append("\(key)=\(val)")
            }
        }
        return parts.isEmpty ? "ok-shape" : parts.joined(separator: ",")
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
