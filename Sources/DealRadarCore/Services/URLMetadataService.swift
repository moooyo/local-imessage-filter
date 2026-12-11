import CoreGraphics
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
    /// (loopback, RFC 1918 private LANs, link-local / cloud metadata IPs, `.local`, and non-HTTP schemes).
    public static func isSafeExternalURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            return false
        }
        guard let rawHost = url.host?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !rawHost.isEmpty else {
            return false
        }
        let host = rawHost.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))

        if host == "localhost"
            || host.hasSuffix(".localhost")
            || host.hasSuffix(".local")
            || host.hasSuffix(".internal")
            || host == "::1"
            || host == "0:0:0:0:0:0:0:1"
            || host == "::"
            || host.hasPrefix("fe80:")
            || host.hasPrefix("fc")
            || host.hasPrefix("fd") {
            return false
        }

        // Check IPv4 private / loopback / link-local / unspecified ranges.
        let octets = host.split(separator: ".").compactMap { Int($0) }
        if octets.count == 4 && octets.allSatisfy({ (0...255).contains($0) }) {
            let (a, b) = (octets[0], octets[1])
            if a == 0 || a == 10 || a == 127 { return false }
            if a == 169 && b == 254 { return false }
            if a == 172 && (16...31).contains(b) { return false }
            if a == 192 && b == 168 { return false }
            if a == 100 && (64...127).contains(b) { return false }
        }
        return true
    }

    /// Two-tier URL metadata extraction:
    /// 1) Fast HTTP fetch parsing `<title>`, OpenGraph meta tags, and visible HTML text.
    /// 2) Native headless `WKWebView` JS render fallback when Tier 1 returns an empty SPA shell.
    public static func fetchMetadata(for url: URL) async -> FetchedURLMetadata {
        guard isSafeExternalURL(url) else {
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

    // MARK: - Tier 1: Fast HTTP

    private static func fetchViaHTTP(url: URL) async -> FetchedURLMetadata {
        var request = URLRequest(url: url)
        request.timeoutInterval = 8
        request.setValue(
            "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148 MicroMessenger/8.0.50",
            forHTTPHeaderField: "User-Agent"
        )
        request.setValue("zh-CN,zh;q=0.9,en;q=0.8", forHTTPHeaderField: "Accept-Language")

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            let finalURL = response.url?.absoluteString ?? url.absoluteString
            let capped = data.prefix(256_000)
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

    // MARK: - Tier 2: Offscreen WKWebView

    @MainActor
    private static func fetchViaHeadlessWebView(url: URL) async -> FetchedURLMetadata {
        await withCheckedContinuation { continuation in
            let loader = HeadlessWebLoader(url: url) { result in
                continuation.resume(returning: result)
            }
            loader.start()
        }
    }

    @MainActor
    private final class HeadlessWebLoader: NSObject, WKNavigationDelegate {
        private let targetURL: URL
        private let webView: WKWebView
        private var completion: ((FetchedURLMetadata) -> Void)?
        private var retainedSelf: HeadlessWebLoader?
        private var finished = false

        init(url: URL, completion: @escaping (FetchedURLMetadata) -> Void) {
            self.targetURL = url
            self.completion = completion
            let config = WKWebViewConfiguration()
            config.websiteDataStore = .nonPersistent()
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

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction
        ) async -> WKNavigationActionPolicy {
            if let navURL = navigationAction.request.url,
               navURL.absoluteString != "about:blank",
               !URLMetadataService.isSafeExternalURL(navURL) {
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
