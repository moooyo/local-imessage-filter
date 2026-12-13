import CoreGraphics
import Darwin
import Foundation
import WebKit

public struct FetchedURLMetadata: Sendable, Equatable {
    public var originalURL: String
    public var finalURL: String
    public var title: String
    public var description: String
    public var bodySnippet: String
    public var isOpaqueAppRedirect: Bool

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

public enum URLMetadataService {
    /// Extracts the first HTTP(S) URL from pasted text, if any.
    public static func extractFirstURL(from text: String) -> URL? {
        let pattern = #"https?://[^\s<>\"'）】》\]]+"#
        guard let range = text.range(of: pattern, options: .regularExpression) else { return nil }
        let raw = String(text[range]).trimmingCharacters(in: CharacterSet(charactersIn: ".,;:!?，。；：！？"))
        return URL(string: raw)
    }

    /// Returns true when the pasted text is mostly just a bare URL without descriptive offer copy.
    public static func isMostlyBareURL(_ text: String) -> Bool {
        guard let url = extractFirstURL(from: text) else { return false }
        let remainder = text
            .replacingOccurrences(of: url.absoluteString, with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return remainder.count < 16
    }

    /// Validates that a URL is a safe public HTTP(S) destination, blocking SSRF targets
    /// Validates that a URL is a safe public HTTP(S) destination, blocking SSRF targets
    /// (loopback, RFC 1918 private LANs, CGNAT, link-local / cloud metadata IPs, IPv6 ULA/link-local,
    /// IPv4-mapped IPv6, octal/hex/decimal/shorthand IPv4 literals, trailing-dot `.local`/`.localhost`, and non-HTTP schemes)
    /// without falsely blocking legitimate public domains starting with `fc` or `fd` (e.g. `fcm.googleapis.com`, `fdic.gov`).
    public static func isSafeExternalURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            return false
        }
        guard let rawHost = url.host?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !rawHost.isEmpty else {
            return false
        }
        // Strip IPv6 brackets and trailing DNS root dot(s) (`localhost.`, `router.local.`).
        let host = rawHost
            .trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
            .trimmingCharacters(in: CharacterSet(charactersIn: "."))
        guard !host.isEmpty else { return false }

        if host == "localhost"
            || host == "home.arpa"
            || host.hasSuffix(".localhost")
            || host.hasSuffix(".local")
            || host.hasSuffix(".internal")
            || host.hasSuffix(".localdomain")
            || host.hasSuffix(".home.arpa") {
            return false
        }

        // Check IPv4 / IPv6 literal addresses via POSIX parsers (catches canonical IPv4, IPv6,
        // IPv4-mapped IPv6 `::ffff:127.0.0.1`, shorthand `127.1`, hex `0x7f000001`, decimal `2130706433`, octal `0177.0.0.1`).
        if let ipSafe = evaluateIPHostLiteral(host) {
            return ipSafe
        }

        return true
    }

    /// Evaluates whether `host` is an IP literal (IPv4, IPv6, IPv4-mapped IPv6, or legacy numeric IPv4)
    /// and returns `true` if public/routable, `false` if private/reserved, or `nil` if `host` is a domain name.
    private static func evaluateIPHostLiteral(_ host: String) -> Bool? {
        // 1. Legacy / alternative IPv4 forms FIRST (`inet_aton` parses octal `0177.0.0.1` -> 127.0.0.1,
        // hex `0x7f000001`, decimal `2130706433`, and shorthand `127.1`).
        // Checking `inet_aton` before `inet_pton` closes the Darwin parser differential where `inet_pton`
        // treats `0177` as decimal 177 while `URLSession` / `getaddrinfo` resolves `0177` as octal 127.
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        let allNumericLabels = !labels.isEmpty && labels.allSatisfy { label in
            guard !label.isEmpty else { return false }
            if label.hasPrefix("0x") {
                let hexDigits = label.dropFirst(2)
                return !hexDigits.isEmpty && hexDigits.allSatisfy { $0.isHexDigit }
            }
            return label.allSatisfy { $0.isNumber }
        }
        if allNumericLabels {
            var legacyAddr = in_addr()
            if inet_aton(host, &legacyAddr) != 0 {
                if !isPublicIPv4(UInt32(bigEndian: legacyAddr.s_addr)) {
                    return false
                }
            } else {
                // Any malformed all-numeric host is rejected conservatively.
                return false
            }
            // Also verify `inet_pton` when canonical 4-octet decimal, requiring BOTH parsers to agree it is public.
            var addr4 = in_addr()
            if inet_pton(AF_INET, host, &addr4) == 1 {
                return isPublicIPv4(UInt32(bigEndian: addr4.s_addr))
            }
            return true
        }

        // 2. Canonical IPv4 (`inet_pton`)
        var addr4 = in_addr()
        if inet_pton(AF_INET, host, &addr4) == 1 {
            return isPublicIPv4(UInt32(bigEndian: addr4.s_addr))
        }

        // 3. IPv6 (`inet_pton`, including IPv4-mapped `::ffff:a.b.c.d` and expanded `0:0:0:0:0:0:0:1`)
        // Strip optional zone ID (e.g. `fe80::1%en0`) before parsing.
        let hostWithoutZone = host.split(separator: "%", maxSplits: 1).first.map(String.init) ?? host
        var addr6 = in6_addr()
        if inet_pton(AF_INET6, hostWithoutZone, &addr6) == 1 {
            return isPublicIPv6(addr6)
        }

        return nil
    }

    private static func isPublicIPv4(_ ip: UInt32) -> Bool {
        let a = (ip >> 24) & 0xFF
        let b = (ip >> 16) & 0xFF
        let c = (ip >> 8) & 0xFF
        if a == 0 || a == 10 || a == 127 { return false }                     // Unspecified, RFC 1918, Loopback
        if a == 100 && (64...127).contains(b) { return false }                // CGNAT (RFC 6598)
        if a == 169 && b == 254 { return false }                              // Link-local / Cloud metadata
        if a == 172 && (16...31).contains(b) { return false }                 // RFC 1918
        if a == 192 && b == 168 { return false }                              // RFC 1918
        if a == 192 && b == 0 && (c == 0 || c == 2) { return false }          // IETF / TEST-NET-1
        if a == 198 && (b == 18 || b == 19) { return false }                  // Benchmarking
        if a == 198 && b == 51 && c == 100 { return false }                   // TEST-NET-2 (RFC 5737)
        if a == 203 && b == 0 && c == 113 { return false }                    // TEST-NET-3 (RFC 5737)
        if a >= 224 { return false }                                          // Multicast & Reserved
        return true
    }

    private static func isPublicIPv6(_ addr: in6_addr) -> Bool {
        let bytes: [UInt8] = withUnsafeBytes(of: addr) { Array($0) }
        guard bytes.count == 16 else { return false }
        // Unspecified `::` or Loopback `::1`
        let prefixZero = bytes[0..<15].allSatisfy { $0 == 0 }
        if prefixZero && (bytes[15] == 0 || bytes[15] == 1) { return false }
        // IPv4-mapped IPv6 `::ffff:0:0/96` -> validate embedded IPv4 address!
        if bytes[0..<10].allSatisfy({ $0 == 0 }) && bytes[10] == 0xFF && bytes[11] == 0xFF {
            let v4 = (UInt32(bytes[12]) << 24)
                | (UInt32(bytes[13]) << 16)
                | (UInt32(bytes[14]) << 8)
                | UInt32(bytes[15])
            return isPublicIPv4(v4)
        }
        // NAT64 well-known prefix `64:ff9b::/96` (RFC 6052)
        if bytes[0] == 0x00 && bytes[1] == 0x64 && bytes[2] == 0xFF && bytes[3] == 0x9B
            && bytes[4..<12].allSatisfy({ $0 == 0 }) {
            return false
        }
        // NAT64 local-use prefix `64:ff9b:1::/48` (RFC 8215)
        if bytes[0] == 0x00 && bytes[1] == 0x64 && bytes[2] == 0xFF && bytes[3] == 0x9B
            && bytes[4] == 0x00 && bytes[5] == 0x01 {
            return false
        }
        // Documentation `2001:db8::/32` (RFC 3849)
        if bytes[0] == 0x20 && bytes[1] == 0x01 && bytes[2] == 0x0D && bytes[3] == 0xB8 {
            return false
        }
        // Unique Local Address `fc00::/7` (0xFC or 0xFD)
        if (bytes[0] & 0xFE) == 0xFC { return false }
        // Link-Local `fe80::/10` (`fe80:` through `febf:`)
        if bytes[0] == 0xFE && (bytes[1] & 0xC0) == 0x80 { return false }
        // Deprecated Site-Local `fec0::/10` (`fec0:` through `feff:`, RFC 3879)
        if bytes[0] == 0xFE && (bytes[1] & 0xC0) == 0xC0 { return false }
        // Multicast `ff00::/8`
        if bytes[0] == 0xFF { return false }
        return true
    }

    /// Resolves DNS off the main thread and verifies that EVERY returned IPv4/IPv6 record is publicly routable,
    /// closing DNS-rebinding and private-DNS SSRF bypasses.
    public static func isSafeExternalURLResolvingDNS(_ url: URL) async -> Bool {
        guard isSafeExternalURL(url), let host = url.host else {
            return false
        }
        let cleanedHost = host
            .trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
            .trimmingCharacters(in: CharacterSet(charactersIn: "."))
        if let literalResult = evaluateIPHostLiteral(cleanedHost) {
            return literalResult
        }
        return await Task.detached(priority: .utility) {
            var hints = addrinfo()
            hints.ai_family = AF_UNSPEC
            hints.ai_socktype = SOCK_STREAM
            var result: UnsafeMutablePointer<addrinfo>?
            let rc = getaddrinfo(cleanedHost, nil, &hints, &result)
            guard rc == 0, let first = result else {
                return false
            }
            defer { freeaddrinfo(first) }

            var resolvedAny = false
            var ptr: UnsafeMutablePointer<addrinfo>? = first
            while let current = ptr {
                let info = current.pointee
                if info.ai_family == AF_INET, let sa = info.ai_addr {
                    resolvedAny = true
                    let sin = sa.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee }
                    if !isPublicIPv4(UInt32(bigEndian: sin.sin_addr.s_addr)) {
                        return false
                    }
                } else if info.ai_family == AF_INET6, let sa = info.ai_addr {
                    resolvedAny = true
                    let sin6 = sa.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { $0.pointee }
                    if !isPublicIPv6(sin6.sin6_addr) {
                        return false
                    }
                }
                ptr = info.ai_next
            }
            return resolvedAny
        }.value
    }

    /// Two-tier URL metadata extraction:
    /// 1) Fast ephemeral HTTP fetch with per-hop SSRF redirect validation.
    /// 2) Native headless `WKWebView` JS render fallback when Tier 1 returns an empty SPA shell.
    public static func fetchMetadata(for url: URL) async -> FetchedURLMetadata {
        guard await isSafeExternalURLResolvingDNS(url) else {
            return FetchedURLMetadata(
                originalURL: url.absoluteString,
                finalURL: url.absoluteString,
                title: "",
                description: "",
                bodySnippet: "",
                isOpaqueAppRedirect: true
            )
        }
        let httpResult = await fetchViaHTTP(url: url)
        if httpResult.hasUsefulContent {
            return httpResult
        }

        // SPA / JS-rendered page fallback via offscreen WKWebView on MainActor.
        let webResult = await fetchViaHeadlessWebView(url: url)
        if webResult.hasUsefulContent {
            return webResult
        }
        return webResult.bodySnippet.count >= httpResult.bodySnippet.count ? webResult : httpResult
    }

    /// Pure HTML metadata parser (unit-testable without network).
    public static func parseHTMLMetadata(_ html: String, originalURL: String, finalURL: String) -> FetchedURLMetadata {
        let title = firstRegexGroup(in: html, pattern: #"<title[^>]*>([\s\S]*?)</title>"#)
            .map(decodeHTMLEntities)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""

        let ogTitle = extractMetaContent(in: html, attrName: "property", attrValue: "og:title")
            ?? extractMetaContent(in: html, attrName: "name", attrValue: "twitter:title")
            ?? ""
        let ogDesc = extractMetaContent(in: html, attrName: "property", attrValue: "og:description")
            ?? extractMetaContent(in: html, attrName: "name", attrValue: "description")
            ?? ""

        let resolvedTitle = !ogTitle.isEmpty ? ogTitle : title
        let bodySnippet = extractVisibleText(from: html, maxLength: 1000)

        let opaque = isLikelyOpaqueAppLanding(title: resolvedTitle, description: ogDesc, body: bodySnippet, url: finalURL)
        return FetchedURLMetadata(
            originalURL: originalURL,
            finalURL: finalURL,
            title: resolvedTitle,
            description: ogDesc,
            bodySnippet: bodySnippet,
            isOpaqueAppRedirect: opaque
        )
    }

    public static func isLikelyOpaqueAppLanding(title: String, description: String, body: String, url: String) -> Bool {
        if !title.isEmpty && title.count >= 4 { return false }
        if !description.isEmpty && description.count >= 12 { return false }
        let compact = body
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: " ", with: "")
        if compact.isEmpty { return true }
        // Typical encrypted bank deep-link wrapper pages (e.g., openTagForZHSes) only render hotline + copyright.
        let lowURL = url.lowercased()
        let boilerplateOnly = compact.count < 80 && (
            compact.contains("版权所有")
            || compact.contains("服务热线")
            || compact.contains("请使用")
            || compact.contains("打开App")
            || lowURL.contains("opentagfor")
        )
        return boilerplateOnly || compact.count < 20
    }

    // MARK: - Tier 1: Fast Ephemeral HTTP with Per-Hop SSRF Redirect Guard

    private final class SSRFRedirectBlockingDelegate: NSObject, URLSessionTaskDelegate, Sendable {
        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest
        ) async -> URLRequest? {
            guard let targetURL = request.url,
                  await URLMetadataService.isSafeExternalURLResolvingDNS(targetURL) else {
                return nil
            }
            return request
        }
    }

    private static let ephemeralSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.urlCache = nil
        config.timeoutIntervalForRequest = 8
        config.timeoutIntervalForResource = 12
        return URLSession(configuration: config, delegate: SSRFRedirectBlockingDelegate(), delegateQueue: nil)
    }()

    /// Truncates `data` to at most `maxBytes` without splitting a multi-byte UTF-8 CJK code point at the cut boundary.
    static func safeUTF8Prefix(_ data: Data, maxBytes: Int = 256_000) -> Data {
        guard data.count > maxBytes else { return data }
        var end = maxBytes
        // Back up past any UTF-8 continuation bytes (`10xxxxxx`) and their incomplete leading byte.
        var steps = 0
        while end > 0 && steps < 4 && (data[end] & 0xC0) == 0x80 {
            end -= 1
            steps += 1
        }
        if end > 0 && (data[end - 1] & 0x80) != 0 {
            // Check whether the leading byte at `end - 1` needs more bytes than available.
            let lead = data[end - 1]
            let expectedLen: Int
            if (lead & 0xE0) == 0xC0 { expectedLen = 2 }
            else if (lead & 0xF0) == 0xE0 { expectedLen = 3 }
            else if (lead & 0xF8) == 0xF0 { expectedLen = 4 }
            else { expectedLen = 1 }
            if expectedLen > 1 {
                end -= 1
            }
        }
        return data.prefix(end)
    }

    private static func fetchViaHTTP(url: URL) async -> FetchedURLMetadata {
        var request = URLRequest(url: url)
        request.timeoutInterval = 8
        request.setValue(
            "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148 MicroMessenger/8.0.50",
            forHTTPHeaderField: "User-Agent"
        )
        request.setValue("zh-CN,zh;q=0.9,en;q=0.8", forHTTPHeaderField: "Accept-Language")

        let maxBytes = 256_000
        do {
            let (asyncBytes, response) = try await ephemeralSession.bytes(for: request)
            if let finalURL = response.url, !isSafeExternalURL(finalURL) {
                asyncBytes.task.cancel()
                return FetchedURLMetadata(
                    originalURL: url.absoluteString,
                    finalURL: url.absoluteString,
                    title: "",
                    description: "",
                    bodySnippet: "",
                    isOpaqueAppRedirect: true
                )
            }
            // Stream at most 256 KB (+1 sentinel byte so `safeUTF8Prefix` trims any split trailing UTF-8 code point)
            // instead of buffering unbounded multi-GB responses in memory.
            let readLimit = maxBytes + 1
            var data = Data()
            let expected = response.expectedContentLength > 0 ? Int(clamping: response.expectedContentLength) : 0
            data.reserveCapacity(min(readLimit, max(4096, expected)))
            for try await byte in asyncBytes {
                data.append(byte)
                if data.count >= readLimit {
                    asyncBytes.task.cancel()
                    break
                }
            }
            let finalURL = response.url?.absoluteString ?? url.absoluteString
            let capped = safeUTF8Prefix(data, maxBytes: maxBytes)
            let html = String(data: capped, encoding: .utf8)
                ?? String(data: capped, encoding: .init(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue))))
                ?? ""
            return parseHTMLMetadata(html, originalURL: url.absoluteString, finalURL: finalURL)
        } catch {
            return FetchedURLMetadata(
                originalURL: url.absoluteString,
                finalURL: url.absoluteString,
                title: "",
                description: "",
                bodySnippet: "",
                isOpaqueAppRedirect: true
            )
        }
    }

    // MARK: - Tier 2: Offscreen WKWebView (With Subresource SSRF Content Rule List)

    /// Safari `WKContentRuleList` JSON blocking ALL subresource loads (fetch/XHR/raw, image, script,
    /// style-sheet, media, document, popup, etc.) targeting non-HTTP(S) schemes, local/internal hostnames,
    /// private/reserved IPv4 literals, or IPv6 literal hosts.
    public static let ssrfContentRuleListJSON: String = {
        let blockRules: [String] = [
            #"^https?://([^/@]+@)?localhost\.?([:/?#].*)?$"#,
            #"^https?://([^/@]+@)?[^/?#]*\.localhost\.?([:/?#].*)?$"#,
            #"^https?://([^/@]+@)?[^/?#]*\.local\.?([:/?#].*)?$"#,
            #"^https?://([^/@]+@)?[^/?#]*\.internal\.?([:/?#].*)?$"#,
            #"^https?://([^/@]+@)?[^/?#]*\.localdomain\.?([:/?#].*)?$"#,
            #"^https?://([^/@]+@)?[^/?#]*\.home\.arpa\.?([:/?#].*)?$"#,
            #"^https?://([^/@]+@)?home\.arpa\.?([:/?#].*)?$"#,
            #"^https?://([^/@]+@)?0\.[0-9.]+([:/?#].*)?$"#,
            #"^https?://([^/@]+@)?0[0-9]+\.[0-9.]+([:/?#].*)?$"#,
            #"^https?://([^/@]+@)?127\.[0-9.]+([:/?#].*)?$"#,
            #"^https?://([^/@]+@)?10\.[0-9.]+([:/?#].*)?$"#,
            #"^https?://([^/@]+@)?192\.168\.[0-9.]+([:/?#].*)?$"#,
            #"^https?://([^/@]+@)?169\.254\.[0-9.]+([:/?#].*)?$"#,
            #"^https?://([^/@]+@)?172\.1[6-9]\.[0-9.]+([:/?#].*)?$"#,
            #"^https?://([^/@]+@)?172\.2[0-9]\.[0-9.]+([:/?#].*)?$"#,
            #"^https?://([^/@]+@)?172\.3[0-1]\.[0-9.]+([:/?#].*)?$"#,
            #"^https?://([^/@]+@)?100\.6[4-9]\.[0-9.]+([:/?#].*)?$"#,
            #"^https?://([^/@]+@)?100\.[7-9][0-9]\.[0-9.]+([:/?#].*)?$"#,
            #"^https?://([^/@]+@)?100\.1[0-1][0-9]\.[0-9.]+([:/?#].*)?$"#,
            #"^https?://([^/@]+@)?100\.12[0-7]\.[0-9.]+([:/?#].*)?$"#,
            #"^https?://([^/@]+@)?192\.0\.[02]\.[0-9.]+([:/?#].*)?$"#,
            #"^https?://([^/@]+@)?198\.1[89]\.[0-9.]+([:/?#].*)?$"#,
            #"^https?://([^/@]+@)?198\.51\.100\.[0-9.]+([:/?#].*)?$"#,
            #"^https?://([^/@]+@)?203\.0\.113\.[0-9.]+([:/?#].*)?$"#,
            #"^https?://([^/@]+@)?0x[0-9a-f]+([:/?#].*)?$"#,
            #"^https?://([^/@]+@)?[0-9]+([:/?#].*)?$"#,
            #"^https?://([^/@]+@)?\[[^/?#]*\]"#
        ]
        var entries: [[String: Any]] = [
            // Block all non-HTTP(S) network/file schemes (`file://`, `ftp://`, `gopher://`, `ws://`, etc.),
            // then allow `http://` / `https://` before applying private-host/IP block rules below.
            ["trigger": ["url-filter": #"^[a-z][a-z0-9+.-]*://"#], "action": ["type": "block"]],
            ["trigger": ["url-filter": #"^https?://"#], "action": ["type": "ignore-previous-rules"]]
        ]
        for pattern in blockRules {
            entries.append([
                "trigger": ["url-filter": pattern],
                "action": ["type": "block"]
            ])
        }
        guard let data = try? JSONSerialization.data(withJSONObject: entries, options: []),
              let json = String(data: data, encoding: .utf8) else {
            return "[]"
        }
        return json
    }()

    @MainActor
    private static var cachedSSRFContentRuleList: WKContentRuleList?

    /// Compiles and caches the `WKContentRuleList` guarding `HeadlessWebLoader` against subresource SSRF.
    @MainActor
    public static func compileSSRFContentRuleList() async throws -> WKContentRuleList {
        if let cached = cachedSSRFContentRuleList {
            return cached
        }
        guard let store = WKContentRuleListStore.default(),
              let compiled = try await store.compileContentRuleList(
                forIdentifier: "com.dealradar.urlmetadata.ssrf-guard.v1",
                encodedContentRuleList: ssrfContentRuleListJSON
              ) else {
            throw NSError(
                domain: "DealRadar.URLMetadataService",
                code: 500,
                userInfo: [NSLocalizedDescriptionKey: "Failed to compile WKContentRuleList for SSRF protection"]
            )
        }
        cachedSSRFContentRuleList = compiled
        return compiled
    }

    @MainActor
    private static func fetchViaHeadlessWebView(url: URL) async -> FetchedURLMetadata {
        // Fail closed if the SSRF subresource rule list cannot be compiled so untrusted pages
        // never execute in WKWebView without subresource SSRF blocking.
        guard let ssrfRuleList = try? await compileSSRFContentRuleList() else {
            return FetchedURLMetadata(
                originalURL: url.absoluteString,
                finalURL: url.absoluteString,
                title: "",
                description: "",
                bodySnippet: "",
                isOpaqueAppRedirect: true
            )
        }
        let holder = LoaderBox()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let loader = HeadlessWebLoader(url: url, ssrfRuleList: ssrfRuleList) { result in
                    continuation.resume(returning: result)
                }
                holder.loader = loader
                loader.start()
            }
        } onCancel: {
            Task { @MainActor in
                holder.loader?.cancel()
            }
        }
    }

    @MainActor
    private final class LoaderBox {
        var loader: HeadlessWebLoader?
    }

    @MainActor
    private final class HeadlessWebLoader: NSObject, WKNavigationDelegate {
        private let targetURL: URL
        private let webView: WKWebView
        private var completion: ((FetchedURLMetadata) -> Void)?
        private var retainedSelf: HeadlessWebLoader?
        private var finished = false

        init(url: URL, ssrfRuleList: WKContentRuleList, completion: @escaping (FetchedURLMetadata) -> Void) {
            self.targetURL = url
            self.completion = completion
            let config = WKWebViewConfiguration()
            config.websiteDataStore = .nonPersistent()
            config.userContentController.add(ssrfRuleList)
            let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 414, height: 896), configuration: config)
            view.customUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148 MicroMessenger/8.0.50"
            self.webView = view
            super.init()
            self.webView.navigationDelegate = self
        }

        func start() {
            retainedSelf = self
            webView.load(URLRequest(url: targetURL))
            DispatchQueue.main.asyncAfter(deadline: .now() + 6.5) { [weak self] in
                self?.extractAndFinish()
            }
        }

        func cancel() {
            finish(with: FetchedURLMetadata(
                originalURL: targetURL.absoluteString,
                finalURL: targetURL.absoluteString,
                title: "",
                description: "",
                bodySnippet: "",
                isOpaqueAppRedirect: true
            ))
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction
        ) async -> WKNavigationActionPolicy {
            if let navURL = navigationAction.request.url,
               navURL.absoluteString != "about:blank",
               !(await URLMetadataService.isSafeExternalURLResolvingDNS(navURL)) {
                return .cancel
            }
            return .allow
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.2) { [weak self] in
                self?.extractAndFinish()
            }
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            let nsErr = error as NSError
            if nsErr.domain == NSURLErrorDomain && nsErr.code == NSURLErrorCancelled {
                return
            }
            finish(with: FetchedURLMetadata(
                originalURL: targetURL.absoluteString,
                finalURL: targetURL.absoluteString,
                title: "",
                description: "",
                bodySnippet: "",
                isOpaqueAppRedirect: true
            ))
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            // Ignore NSURLErrorCancelled (-999), which fires when `decidePolicyFor` blocks a bank app-scheme
            // deep link (`cmbmobilebank://`, `weixin://`) while the H5 landing page is already loading.
            let nsErr = error as NSError
            if nsErr.domain == NSURLErrorDomain && nsErr.code == NSURLErrorCancelled {
                return
            }
            finish(with: FetchedURLMetadata(
                originalURL: targetURL.absoluteString,
                finalURL: targetURL.absoluteString,
                title: "",
                description: "",
                bodySnippet: "",
                isOpaqueAppRedirect: true
            ))
        }

        private func extractAndFinish() {
            guard !finished else { return }
            let js = """
            JSON.stringify({
                finalURL: location.href || '',
                title: document.title || '',
                ogTitle: document.querySelector('meta[property="og:title"]')?.content || '',
                ogDesc: document.querySelector('meta[property="og:description"]')?.content || document.querySelector('meta[name="description"]')?.content || '',
                text: (document.body?.innerText || '').trim().slice(0, 1200)
            })
            """
            webView.evaluateJavaScript(js) { [weak self] value, _ in
                guard let self else { return }
                if let jsonStr = value as? String,
                   let data = jsonStr.data(using: .utf8),
                   let dict = try? JSONSerialization.jsonObject(with: data) as? [String: String] {
                    let finalURL = (dict["finalURL"]?.isEmpty == false ? dict["finalURL"] : nil) ?? self.targetURL.absoluteString
                    let ogTitle = (dict["ogTitle"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    let docTitle = (dict["title"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    let title = !ogTitle.isEmpty ? ogTitle : docTitle
                    let desc = (dict["ogDesc"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    let text = (dict["text"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    let opaque = URLMetadataService.isLikelyOpaqueAppLanding(title: title, description: desc, body: text, url: finalURL)
                    self.finish(with: FetchedURLMetadata(
                        originalURL: self.targetURL.absoluteString,
                        finalURL: finalURL,
                        title: title,
                        description: desc,
                        bodySnippet: text,
                        isOpaqueAppRedirect: opaque
                    ))
                } else {
                    self.finish(with: FetchedURLMetadata(
                        originalURL: self.targetURL.absoluteString,
                        finalURL: self.targetURL.absoluteString,
                        title: "",
                        description: "",
                        bodySnippet: "",
                        isOpaqueAppRedirect: true
                    ))
                }
            }
        }

        private func finish(with metadata: FetchedURLMetadata) {
            guard !finished else { return }
            finished = true
            webView.stopLoading()
            webView.navigationDelegate = nil
            let cb = completion
            completion = nil
            retainedSelf = nil
            cb?(metadata)
        }
    }

    // MARK: - HTML Helpers

    private static func extractMetaContent(in html: String, attrName: String, attrValue: String) -> String? {
        let p1 = "<meta[^>]*\(attrName)=[\"']\(attrValue)[\"'][^>]*content=[\"']([^\"']*)[\"'][^>]*>"
        if let m = firstRegexGroup(in: html, pattern: p1), !m.isEmpty {
            return decodeHTMLEntities(m).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let p2 = "<meta[^>]*content=[\"']([^\"']*)[\"'][^>]*\(attrName)=[\"']\(attrValue)[\"'][^>]*>"
        if let m = firstRegexGroup(in: html, pattern: p2), !m.isEmpty {
            return decodeHTMLEntities(m).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return nil
    }

    private static func firstRegexGroup(in text: String, pattern: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
        let nsRange = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, options: [], range: nsRange),
              match.numberOfRanges >= 2,
              let range = Range(match.range(at: 1), in: text) else {
            return nil
        }
        return String(text[range])
    }

    private static func extractVisibleText(from html: String, maxLength: Int) -> String {
        var cleaned = html
        for tag in ["script", "style", "noscript", "svg"] {
            if let regex = try? NSRegularExpression(pattern: "<\(tag)[^>]*>[\\s\\S]*?</\(tag)>", options: [.caseInsensitive]) {
                let range = NSRange(cleaned.startIndex..<cleaned.endIndex, in: cleaned)
                cleaned = regex.stringByReplacingMatches(in: cleaned, options: [], range: range, withTemplate: " ")
            }
        }
        if let tagRegex = try? NSRegularExpression(pattern: "<[^>]+>", options: []) {
            let range = NSRange(cleaned.startIndex..<cleaned.endIndex, in: cleaned)
            cleaned = tagRegex.stringByReplacingMatches(in: cleaned, options: [], range: range, withTemplate: " ")
        }
        let decoded = decodeHTMLEntities(cleaned)
        let compact = decoded
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        return String(compact.prefix(maxLength))
    }

    private static func decodeHTMLEntities(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&nbsp;", with: " ")
    }
}
