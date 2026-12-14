import Foundation

// MARK: - Airline Direct-API Session Credential Models (Device-Local Only)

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
    public static let defaultDesktopSafariUserAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"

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
        userAgent: String = AirlineAuthSessionCredential.defaultDesktopSafariUserAgent,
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

// MARK: - Bare-URL Metadata Value Type & Decoupled Web-Ingestion Protocols

public struct FetchedURLMetadata: Sendable, Equatable {
    public var originalURL: String
    public var finalURL: String
    public var title: String
    public var description: String
    public var bodySnippet: String
    public var isOpaqueAppRedirect: Bool

    public init(
        originalURL: String,
        finalURL: String,
        title: String,
        description: String,
        bodySnippet: String,
        isOpaqueAppRedirect: Bool
    ) {
        self.originalURL = originalURL
        self.finalURL = finalURL
        self.title = title
        self.description = description
        self.bodySnippet = bodySnippet
        self.isOpaqueAppRedirect = isOpaqueAppRedirect
    }

    public var combinedSummary: String {
        var parts: [String] = []
        if !title.isEmpty { parts.append("网页标题：\(title)") }
        if !description.isEmpty && description != title { parts.append("网页摘要：\(description)") }
        if !bodySnippet.isEmpty { parts.append("网页正文：\(bodySnippet)") }
        return parts.joined(separator: "\n")
    }

    public var hasUsefulContent: Bool {
        !isOpaqueAppRedirect && (!title.isEmpty || !description.isEmpty || bodySnippet.count >= 24)
    }
}

/// Decoupled contract allowing `DealRadarCore.IngestionEngine` to enrich bare-URL shares
/// without importing `WebKit` or linking `DealRadarWebIngestion`.
public protocol URLMetadataFetcher: Sendable {
    func isMostlyBareURL(_ text: String) -> Bool
    func extractFirstURL(from text: String) -> URL?
    func fetchMetadata(for url: URL) async -> FetchedURLMetadata
}

/// Decoupled contract allowing `DealRadarCore.MileageOperationsService` to orchestrate
/// direct airline portal refreshes without linking airline scrapers or portal adapters.
public protocol AirlineMileageDirectClient: Sendable {
    func directAPIEndpointCount(for credential: AirlineAuthSessionCredential) -> Int

    func isDueForScheduledRefresh(
        credential: AirlineAuthSessionCredential,
        intervalHours: Int,
        now: Date
    ) -> Bool

    func refreshDirectly(
        for account: MileageAccount,
        credentialOverride: AirlineAuthSessionCredential?
    ) async -> AirlineDirectAPIRefreshOutcome
}
