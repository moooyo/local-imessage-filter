import Darwin
import DealRadarAI
import DealRadarCore
import Foundation
import os

public struct OpenGraphPreview: Equatable, Hashable, Sendable {
    public let title: String?
    public let description: String?
    public let imageURL: String?

    public init(title: String? = nil, description: String? = nil, imageURL: String? = nil) {
        self.title = title
        self.description = description
        self.imageURL = imageURL
    }
}

public enum LinkGuardResult: Equatable, Sendable {
    case allowed
    case blocked(reason: String)
}

/// Guarded OpenGraph link-card preview adapter (A9.2):
/// 1. Stage-1 deterministic Swift guard: rejects non-HTTPS/HTTP, loopback/private IPs, embedded `@` userinfo,
///    `mp.weixin.qq.com` (`wx-db` boundary), and URLs carrying personal/session/tracking tokens or high-entropy/JWT tokens.
/// 2. Stage-2 local AI `LinkSafetyCodec`: rejects one-time, personalized, unsubscribe, and action-triggering links (fail-closed).
/// 3. Minimal read-only HTTPS GET capped at 64 KB parsing `og:title`, `og:description`, `og:image`, `<title>`.
public final class LinkMetadataAdapter: Sendable {
    public static let maxHTMLBytes = 64 * 1024

    private static let sensitiveParamKeys: Set<String> = [
        "token", "access_token", "id_token", "refresh_token", "auth", "authorization",
        "ticket", "st", "code", "authcode", "openid", "unionid", "uid", "userid", "user_id",
        "memberid", "member_id", "custid", "cust_id", "phone", "mobile", "tel", "email",
        "card", "cardno", "sig", "sign", "signature", "hmac", "session", "sessionid", "sid",
        "jsessionid", "key", "apikey", "api_key", "secret", "nonce", "invite", "inviter",
        "invite_code", "referrer", "ref_uid", "share_id", "shareid", "share_uid", "utm_user",
        "coupon_code", "voucher_code", "redeem_code", "claim_id", "grant_id", "order_id",
        "trace_user",
    ]

    private static let sensitiveKeySubstrings: [String] = [
        "token", "openid", "unionid", "secret", "signature", "session", "auth", "invite", "share_u",
    ]

    private struct PreviewCacheState {
        var entries: [String: OpenGraphPreview?] = [:]
        var order: [String] = []
    }
    private let session: URLSession
    private let previewCache = OSAllocatedUnfairLock(initialState: PreviewCacheState())

    private static let defaultSession: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.urlCache = nil
        cfg.httpCookieStorage = nil
        cfg.httpMaximumConnectionsPerHost = 4
        return URLSession(configuration: cfg)
    }()

    public init(session: URLSession? = nil) {
        self.session = session ?? Self.defaultSession
    }

    // MARK: - Stage 1: Deterministic Personal-Token, SSRF & wx-db Guard

    public static func evaluateDeterministicURLGuard(_ rawURL: String) -> LinkGuardResult {
        let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let comps = URLComponents(string: trimmed),
              let scheme = comps.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            return .blocked(reason: "disallowed_scheme")
        }
        if comps.user != nil || comps.password != nil {
            return .blocked(reason: "embedded_userinfo")
        }
        guard let host = comps.host?.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".")),
              !host.isEmpty else {
            return .blocked(reason: "missing_host")
        }
        if host == "localhost" || host == "localhost.localdomain" || host.hasSuffix(".local") {
            return .blocked(reason: "loopback_or_local_host")
        }
        if isNonPublicIPAddress(host) {
            return .blocked(reason: "non_public_ip:\(host)")
        }
        if host == "mp.weixin.qq.com" || host.hasSuffix(".mp.weixin.qq.com") {
            return .blocked(reason: "wx_db_official_boundary")
        }

        // Inspect query items for personal token keys or high-entropy opaque token values
        for item in comps.queryItems ?? [] {
            let keyLower = item.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if sensitiveParamKeys.contains(keyLower) || sensitiveKeySubstrings.contains(where: { keyLower.contains($0) }) {
                return .blocked(reason: "personal_param:\(keyLower)")
            }
            let val = (item.value ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if isHighEntropyOpaqueToken(val) {
                return .blocked(reason: "high_entropy_param:\(keyLower)")
            }
        }

        // Inspect path segments for matrix session params (`;jsessionid=...`), embedded JWTs,
        // or high-entropy personal tokens.
        for segment in comps.path.split(separator: "/") {
            let segStr = String(segment)
            if segStr.contains(";") {
                let matrixParts = segStr.split(separator: ";", omittingEmptySubsequences: false)
                if let baseSeg = matrixParts.first, !baseSeg.isEmpty, isHighEntropyOpaqueToken(String(baseSeg)) {
                    return .blocked(reason: "high_entropy_path_token")
                }
                for param in matrixParts.dropFirst() where !param.isEmpty {
                    let kv = param.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                    let keyLower = String(kv[0]).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    if sensitiveParamKeys.contains(keyLower) || sensitiveKeySubstrings.contains(where: { keyLower.contains($0) }) {
                        return .blocked(reason: "personal_matrix_param:\(keyLower)")
                    }
                    if kv.count == 2 {
                        let val = String(kv[1]).trimmingCharacters(in: .whitespacesAndNewlines)
                        if isHighEntropyOpaqueToken(val) {
                            return .blocked(reason: "high_entropy_matrix_param:\(keyLower)")
                        }
                    }
                }
                continue
            }
            if isHighEntropyOpaqueToken(segStr) {
                return .blocked(reason: "high_entropy_path_token")
            }
        }

        return .allowed
    }

    private enum FetchError: Error {
        case blockedRedirect(String)
    }

    // MARK: - Guarded OpenGraph Fetch (Stage 1 -> Stage 2 -> 64 KB Read-Only GET)

    public func fetchPreviewIfSafe(
        url rawURL: String,
        surroundingText: String,
        sourceKind: SourceKind,
        sender: String,
        transport: any AIInferenceTransport,
        decisionTransport: (any AIDecisionTransport)? = nil,
        inferenceQueue: InferenceQueue? = nil,
        decisionQueue: InferenceQueue? = nil,
        priority: InferencePriority = .live
    ) async -> OpenGraphPreview? {
        let normalizedKey = EntryNormalizer.normalizeURL(rawURL.trimmingCharacters(in: .whitespacesAndNewlines))
        let cacheKey = normalizedKey.isEmpty ? rawURL.trimmingCharacters(in: .whitespacesAndNewlines) : normalizedKey
        if let cached = previewCache.withLock({ $0.entries[cacheKey] }) {
            return cached
        }

        // Stage 1: zero-network deterministic check (permanent guard block is cached)
        guard Self.evaluateDeterministicURLGuard(rawURL) == .allowed else {
            storePreviewCache(key: cacheKey, value: nil)
            return nil
        }

        guard !Task.isCancelled else { return nil }

        // Stage 2: local AI one-time / personal-link gate (fail-closed), routed through InferenceQueue when provided.
        // Never poison the negative cache on AI rejection / offline AI / cancellation.
        let targetQueue = (decisionTransport != nil) ? (decisionQueue ?? inferenceQueue) : inferenceQueue
        let aiSafe: Bool
        if let targetQueue {
            aiSafe = (try? await targetQueue.enqueue(priority: priority) {
                await LinkSafetyCodec.isSafeForOpenGraphPreview(
                    url: rawURL,
                    surroundingText: surroundingText,
                    sourceKind: sourceKind,
                    sender: sender,
                    transport: transport,
                    decisionTransport: decisionTransport
                )
            }) ?? false
        } else {
            aiSafe = await LinkSafetyCodec.isSafeForOpenGraphPreview(
                url: rawURL,
                surroundingText: surroundingText,
                sourceKind: sourceKind,
                sender: sender,
                transport: transport,
                decisionTransport: decisionTransport
            )
        }
        guard aiSafe, !Task.isCancelled, let url = URL(string: rawURL) else {
            return nil
        }

        // Stage 3: minimal read-only HTTPS GET capped strictly at 64 KB using chunked delegate reads
        // (validates every redirect target before following and cancels oversized responses at 64 KB).
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.timeoutInterval = 8
        req.setValue("bytes=0-\(Self.maxHTMLBytes - 1)", forHTTPHeaderField: "Range")
        req.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X) RewardsFilter/1.0", forHTTPHeaderField: "User-Agent")

        do {
            let (bounded, resp) = try await fetchBoundedChunkedData(for: req, maxBytes: Self.maxHTMLBytes)
            if let finalURL = resp.url?.absoluteString,
               Self.evaluateDeterministicURLGuard(finalURL) != .allowed {
                storePreviewCache(key: cacheKey, value: nil)
                return nil
            }
            guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                return nil
            }
            let safeUTF8Data = Self.trimmingIncompleteTrailingUTF8(bounded)
            let html = String(data: safeUTF8Data, encoding: .utf8)
                ?? String(data: bounded, encoding: .isoLatin1)
                ?? ""
            let preview = Self.parseOpenGraph(fromHTML: html)
            let resolved: OpenGraphPreview? = (preview.title == nil && preview.description == nil && preview.imageURL == nil) ? nil : preview
            if let resolved {
                storePreviewCache(key: cacheKey, value: resolved)
            }
            return resolved
        } catch FetchError.blockedRedirect {
            storePreviewCache(key: cacheKey, value: nil)
            return nil
        } catch {
            // Do not poison the negative cache on transient network errors or cancellation.
            return nil
        }
    }

    private func fetchBoundedChunkedData(for request: URLRequest, maxBytes: Int) async throws -> (Data, URLResponse) {
        final class BoundedDataDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
            private let maxBytes: Int
            private let lock = NSLock()
            private var buffer = Data()
            private var response: URLResponse?
            private var hitLimit = false
            private var blockedRedirectReason: String?
            private var continuation: CheckedContinuation<(Data, URLResponse), Error>?

            init(maxBytes: Int, continuation: CheckedContinuation<(Data, URLResponse), Error>) {
                self.maxBytes = maxBytes
                self.continuation = continuation
                self.buffer.reserveCapacity(min(maxBytes, 16_384))
            }

            private func finish(_ result: Result<(Data, URLResponse), Error>) {
                let cont = lock.withLock { () -> CheckedContinuation<(Data, URLResponse), Error>? in
                    let c = continuation
                    continuation = nil
                    return c
                }
                cont?.resume(with: result)
            }

            func urlSession(
                _ session: URLSession,
                task: URLSessionTask,
                willPerformHTTPRedirection response: HTTPURLResponse,
                newRequest request: URLRequest,
                completionHandler: @escaping (URLRequest?) -> Void
            ) {
                guard let targetURL = request.url?.absoluteString else {
                    lock.withLock { blockedRedirectReason = "missing_redirect_url" }
                    completionHandler(nil)
                    task.cancel()
                    return
                }
                switch LinkMetadataAdapter.evaluateDeterministicURLGuard(targetURL) {
                case .allowed:
                    completionHandler(request)
                case .blocked(let reason):
                    lock.withLock { blockedRedirectReason = reason }
                    completionHandler(nil)
                    task.cancel()
                }
            }

            func urlSession(
                _ session: URLSession,
                dataTask: URLSessionDataTask,
                didReceive response: URLResponse,
                completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
            ) {
                lock.withLock { self.response = response }
                completionHandler(.allow)
            }

            func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
                let shouldCancel = lock.withLock { () -> Bool in
                    let remaining = maxBytes - buffer.count
                    if remaining > 0 {
                        buffer.append(data.prefix(remaining))
                    }
                    if buffer.count >= maxBytes {
                        hitLimit = true
                        return true
                    }
                    return false
                }
                if shouldCancel {
                    dataTask.cancel()
                }
            }

            func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
                let (buf, resp, reachedLimit, redirectBlock) = lock.withLock {
                    (buffer, response, hitLimit, blockedRedirectReason)
                }
                if let redirectBlock {
                    finish(.failure(FetchError.blockedRedirect(redirectBlock)))
                    return
                }
                if let resp, reachedLimit || error == nil {
                    finish(.success((buf, resp)))
                } else {
                    finish(.failure(error ?? URLError(.badServerResponse)))
                }
            }
        }

        let taskHolder = OSAllocatedUnfairLock<URLSessionDataTask?>(initialState: nil)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let delegate = BoundedDataDelegate(maxBytes: maxBytes, continuation: continuation)
                let task = session.dataTask(with: request)
                task.delegate = delegate
                taskHolder.withLock { $0 = task }
                if Task.isCancelled {
                    task.cancel()
                    return
                }
                task.resume()
            }
        } onCancel: {
            taskHolder.withLock { $0 }?.cancel()
        }
    }

    private func storePreviewCache(key: String, value: OpenGraphPreview?) {
        previewCache.withLock { state in
            if state.entries[key] == nil {
                state.order.append(key)
                if state.entries.count >= 256 {
                    let evictCount = 128
                    for oldKey in state.order.prefix(evictCount) {
                        state.entries.removeValue(forKey: oldKey)
                    }
                    state.order.removeFirst(min(evictCount, state.order.count))
                }
            }
            state.entries[key] = value
        }
    }

    public static func parseOpenGraph(fromHTML html: String) -> OpenGraphPreview {
        let ogTitle = extractMetaContent(html: html, property: "og:title") ?? extractTitleTag(html: html)
        let ogDesc = extractMetaContent(html: html, property: "og:description")
            ?? extractMetaContent(html: html, property: "description", attrName: "name")
        let ogImage = extractMetaContent(html: html, property: "og:image")
        return OpenGraphPreview(title: ogTitle, description: ogDesc, imageURL: ogImage)
    }

    // MARK: - Private Token / IP / UTF-8 / HTML Helpers

    /// Trims a trailing incomplete UTF-8 multi-byte sequence caused by truncating a byte stream at `maxHTMLBytes`
    /// so UTF-8 decoding succeeds instead of falling back to ISO-Latin-1 mojibake.
    static func trimmingIncompleteTrailingUTF8(_ data: Data) -> Data {
        guard !data.isEmpty else { return data }
        let tail = Array(data.suffix(4))
        let n = tail.count
        var leadPos = n - 1
        var contCount = 0
        while leadPos > 0 && (tail[leadPos] & 0xC0) == 0x80 && contCount < 3 {
            leadPos -= 1
            contCount += 1
        }
        let lead = tail[leadPos]
        let actualLen = n - leadPos
        let expectedLen: Int
        if (lead & 0x80) == 0 {
            expectedLen = 1
        } else if (lead & 0xE0) == 0xC0 {
            expectedLen = 2
        } else if (lead & 0xF0) == 0xE0 {
            expectedLen = 3
        } else if (lead & 0xF8) == 0xF0 {
            expectedLen = 4
        } else {
            return data
        }
        return actualLen < expectedLen ? data.dropLast(actualLen) : data
    }

    private static let webPageExtensions: [String] = [
        ".shtml", ".html", ".aspx", ".htm", ".php", ".jsp",
    ]

    private static func isHighEntropyOpaqueToken(_ val: String) -> Bool {
        if val.hasPrefix("eyJ") && val.contains(".") && val.count >= 20 { return true }
        var candidate = val
        let lowered = candidate.lowercased()
        for ext in webPageExtensions where lowered.hasSuffix(ext) {
            candidate = String(candidate.dropLast(ext.count))
            break
        }
        guard candidate.count >= 24 else { return false }
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._~+/=-")
        guard candidate.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return false }
        let hexChars = CharacterSet(charactersIn: "0123456789abcdefABCDEF")
        if candidate.unicodeScalars.allSatisfy({ hexChars.contains($0) }) { return true }

        let hasAlpha = candidate.contains(where: \.isLetter)
        let hasDigit = candidate.contains(where: \.isNumber)
        let hasUpper = candidate.contains(where: \.isUppercase)
        let hasLower = candidate.contains(where: \.isLowercase)
        if hasAlpha && hasDigit && ((hasUpper && hasLower) || shannonEntropy(candidate) >= 3.8) {
            return true
        }
        return false
    }

    private static func shannonEntropy(_ s: String) -> Double {
        guard !s.isEmpty else { return 0 }
        var counts: [Character: Int] = [:]
        for ch in s { counts[ch, default: 0] += 1 }
        let n = Double(s.count)
        return counts.values.reduce(0.0) { acc, c in
            let p = Double(c) / n
            return acc - p * log2(p)
        }
    }

    private static func isNonPublicIPv4(_ addr: UInt32) -> Bool {
        let b0 = (addr >> 24) & 0xFF
        let b1 = (addr >> 16) & 0xFF
        if b0 == 127 || b0 == 10 || b0 == 0 { return true }
        if b0 == 100 && (64...127).contains(b1) { return true } // RFC 6598 CGNAT
        if b0 == 172 && (16...31).contains(b1) { return true }
        if b0 == 192 && b1 == 168 { return true }
        if b0 == 169 && b1 == 254 { return true }
        if b0 >= 224 { return true }
        return false
    }

    private static func parseNumericIPv4(_ host: String) -> UInt32? {
        var ipv4 = in_addr()
        if inet_pton(AF_INET, host, &ipv4) == 1 {
            return UInt32(bigEndian: ipv4.s_addr)
        }
        // POSIX inet_aton handles shorthand ("127.1"), decimal ("2130706433"),
        // hexadecimal ("0x7f000001"), and octal ("0177.0.0.1") IPv4 literals.
        if inet_aton(host, &ipv4) == 1 {
            return UInt32(bigEndian: ipv4.s_addr)
        }
        return nil
    }

    private static func isNonPublicIPAddress(_ host: String) -> Bool {
        var cleaned = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if let pct = cleaned.firstIndex(of: "%") {
            cleaned = String(cleaned[..<pct])
        }
        if let v4 = parseNumericIPv4(cleaned) {
            return isNonPublicIPv4(v4)
        }
        var ipv6 = in6_addr()
        if inet_pton(AF_INET6, cleaned, &ipv6) == 1 {
            let bytes = withUnsafeBytes(of: ipv6) { Array($0) }
            // Unspecified (::) and loopback (::1) in any compressed/expanded form (e.g. 0:0:0:0:0:0:0:1)
            if bytes[0..<15].allSatisfy({ $0 == 0 }) && (bytes[15] == 0 || bytes[15] == 1) {
                return true
            }
            // IPv4-mapped (::ffff:0:0/96), IPv4-compatible (::/96), and NAT64 well-known (64:ff9b::/96)
            let isIPv4Mapped = bytes[0..<10].allSatisfy({ $0 == 0 }) && bytes[10] == 0xFF && bytes[11] == 0xFF
            let isIPv4Compat = bytes[0..<12].allSatisfy({ $0 == 0 })
            let isNAT64 = bytes[0] == 0x00 && bytes[1] == 0x64 && bytes[2] == 0xFF && bytes[3] == 0x9B
                && bytes[4..<12].allSatisfy({ $0 == 0 })
            if isIPv4Mapped || isIPv4Compat || isNAT64 {
                let embeddedV4 = (UInt32(bytes[12]) << 24)
                    | (UInt32(bytes[13]) << 16)
                    | (UInt32(bytes[14]) << 8)
                    | UInt32(bytes[15])
                return isNonPublicIPv4(embeddedV4)
            }
            // fc00::/7 unique local, fe80::/10 link-local, fec0::/10 site-local, ff00::/8 multicast
            if (bytes[0] & 0xFE) == 0xFC { return true }
            if bytes[0] == 0xFE && ((bytes[1] & 0xC0) == 0x80 || (bytes[1] & 0xC0) == 0xC0) { return true }
            if bytes[0] == 0xFF { return true }
        }
        return false
    }

    private static let titleTagRegex = try! NSRegularExpression(pattern: #"(?is)<title[^>]*>(.*?)</title>"#)

    private static let metaTagRegexes: [String: [NSRegularExpression]] = {
        func makePair(property: String, attrName: String) -> [NSRegularExpression] {
            let escaped = NSRegularExpression.escapedPattern(for: property)
            return [
                try! NSRegularExpression(pattern: #"(?is)<meta[^>]*\#(attrName)\s*=\s*(?:"\#(escaped)"|'\#(escaped)')[^>]*content\s*=\s*(?:"([^"]+)"|'([^']+)')"#),
                try! NSRegularExpression(pattern: #"(?is)<meta[^>]*content\s*=\s*(?:"([^"]+)"|'([^']+)')[^>]*\#(attrName)\s*=\s*(?:"\#(escaped)"|'\#(escaped)')"#),
            ]
        }
        return [
            "property:og:title": makePair(property: "og:title", attrName: "property"),
            "property:og:description": makePair(property: "og:description", attrName: "property"),
            "property:og:image": makePair(property: "og:image", attrName: "property"),
            "name:description": makePair(property: "description", attrName: "name"),
        ]
    }()

    private static func extractMetaContent(html: String, property: String, attrName: String = "property") -> String? {
        let regexes: [NSRegularExpression]
        if let cached = metaTagRegexes["\(attrName):\(property)"] {
            regexes = cached
        } else {
            let escaped = NSRegularExpression.escapedPattern(for: property)
            regexes = [
                #"(?is)<meta[^>]*\#(attrName)\s*=\s*(?:"\#(escaped)"|'\#(escaped)')[^>]*content\s*=\s*(?:"([^"]+)"|'([^']+)')"#,
                #"(?is)<meta[^>]*content\s*=\s*(?:"([^"]+)"|'([^']+)')[^>]*\#(attrName)\s*=\s*(?:"\#(escaped)"|'\#(escaped)')"#,
            ].compactMap { try? NSRegularExpression(pattern: $0) }
        }
        let nsRange = NSRange(html.startIndex..<html.endIndex, in: html)
        for regex in regexes {
            if let m = regex.firstMatch(in: html, range: nsRange) {
                for groupIdx in 1..<m.numberOfRanges {
                    let gr = m.range(at: groupIdx)
                    if gr.location != NSNotFound, let r = Range(gr, in: html) {
                        let val = String(html[r]).trimmingCharacters(in: .whitespacesAndNewlines)
                        if !val.isEmpty { return val }
                    }
                }
            }
        }
        return nil
    }

    private static func extractTitleTag(html: String) -> String? {
        guard let m = titleTagRegex.firstMatch(in: html, range: NSRange(html.startIndex..<html.endIndex, in: html)),
              m.numberOfRanges >= 2,
              let r = Range(m.range(at: 1), in: html) else {
            return nil
        }
        let val = String(html[r]).trimmingCharacters(in: .whitespacesAndNewlines)
        return val.isEmpty ? nil : val
    }
}
