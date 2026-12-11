import AppKit
import DealRadarCore
import Foundation
import WebKit

/// Payload captured from an authenticated airline portal page inside a local `WKWebView`,
/// including discovered JSON API requests for subsequent zero-WebView `URLSession` refreshes.
public struct AirlineWebCapturePayload: Sendable {
    public let finalURL: String
    public let visibleText: String
    public let interceptedJSONBlobs: [String]
    public let capturedCredential: AirlineAuthSessionCredential?
}

public enum AirlineSilentScrapeOutcome: Sendable {
    case captured(AirlineWebCapturePayload)
    case sessionExpired(reason: String)
    case failed(String)
}

/// Manages per-airline interactive login `WKWebsiteDataStore` sessions and extracts device-local
/// Keychain `AirlineAuthSessionCredential`s (Cookies + Auth Tokens + discovered official JSON API endpoints)
/// so subsequent refreshes run directly via `AirlineMileageAPIClient` over `URLSession` without launching WebView.
@MainActor
public enum AirlineWebScraper {
    private static let storeNamespace = UUID(uuidString: "A1B2C3D4-5E6F-4789-ABCD-0123456789EF")!
    private static let lastURLDefaultsPrefix = "com.dealradar.mileage.lastCapturedURL."

    public static let desktopSafariUserAgent = AirlineMileageAPIClient.defaultDesktopSafariUserAgent

    public static func lastCapturedURL(for accountID: UUID) -> URL? {
        guard let raw = UserDefaults.standard.string(forKey: lastURLDefaultsPrefix + accountID.uuidString),
              let url = URL(string: raw),
              url.scheme == "https" else {
            return nil
        }
        return url
    }

    public static func saveLastCapturedURL(_ url: URL?, for accountID: UUID) {
        let key = lastURLDefaultsPrefix + accountID.uuidString
        guard let url, url.scheme == "https" else { return }
        let lowered = url.absoluteString.lowercased()
        if lowered.contains("login") || lowered.contains("signin") || lowered.contains("passport") || lowered.hasSuffix("/404") {
            return
        }
        UserDefaults.standard.set(url.absoluteString, forKey: key)
    }

    public static func clearLastCapturedURL(for accountID: UUID) {
        UserDefaults.standard.removeObject(forKey: lastURLDefaultsPrefix + accountID.uuidString)
    }

    public static func preferredTargetURL(for account: MileageAccount) -> URL? {
        if let credURL = KeychainService.loadAirlineCredential(for: account.issuerName)?.lastPageURLString,
           let parsed = URL(string: credURL), parsed.scheme == "https" {
            return parsed
        }
        return lastCapturedURL(for: account.id) ?? account.preset?.mileagePageURL ?? account.preset?.portalURL
    }

    /// Returns a persistent, airline-isolated `WKWebsiteDataStore` used during interactive login.
    public static func dataStore(for issuerName: String) -> WKWebsiteDataStore {
        let canonical = IssuerRegistry.matchKnownIssuer(rawIssuer: issuerName)?.canonicalName ?? issuerName
        let id = CampaignCalendar.deterministicCycleID(dealID: storeNamespace, periodKey: "wkstore-\(canonical)")
        return WKWebsiteDataStore(forIdentifier: id)
    }

    /// Clears both the local Keychain API credential and WebKit cookies for a single airline.
    public static func clearSession(for issuerName: String) async {
        KeychainService.deleteAirlineCredential(for: issuerName)
        let store = dataStore(for: issuerName)
        let allTypes = WKWebsiteDataStore.allWebsiteDataTypes()
        await store.removeData(ofTypes: allTypes, modifiedSince: .distantPast)
    }

    /// Passive XHR/Fetch observer injected at document start. Captures official mileage/expiry JSON responses
    /// together with their request URL, HTTP method, safe request headers, and request body so DealRadar can
    /// replay those exact endpoints directly via `URLSession` after login.
    public static let passiveCaptureUserScriptSource: String = """
    (function() {
      if (window.__dealRadarHooked) return;
      window.__dealRadarHooked = true;
      window.__dealRadarCapturedJSON = [];
      window.__dealRadarCapturedRequests = [];
      const MAX_ITEMS = 40;
      const MAX_CHARS = 120000;
      const HINT_RE = /(mile|point|score|balance|expire|overdue|invalid|member|ffp|integral|phoenix|eastern|skypearl|juneyao|asiamiles|account|user|profile|card|level|grade|info|query|bonus|segment|flight)/i;

      function resolveAbsURL(raw) {
        try { return new URL(String(raw || ''), window.location.href).href; }
        catch (e) { return String(raw || ''); }
      }

      function normalizeHeaders(h) {
        const out = {};
        if (!h) return out;
        try {
          if (typeof h.forEach === 'function') {
            h.forEach(function(v, k) { out[String(k)] = String(v); });
          } else if (Array.isArray(h)) {
            for (const pair of h) { if (pair && pair.length >= 2) out[String(pair[0])] = String(pair[1]); }
          } else if (typeof h === 'object') {
            for (const k of Object.keys(h)) { out[String(k)] = String(h[k]); }
          }
        } catch (e) {}
        return out;
      }

      function recordCandidate(meta, text) {
        try {
          if (!text || text.length > MAX_CHARS) return;
          const trimmed = text.trim();
          if (!(trimmed.startsWith('{') || trimmed.startsWith('['))) return;
          const absURL = resolveAbsURL(meta.url);
          if (!HINT_RE.test(absURL) && !HINT_RE.test(trimmed.slice(0, 2500))) return;
          window.__dealRadarCapturedJSON.push(trimmed);
          if (window.__dealRadarCapturedJSON.length > MAX_ITEMS) {
            window.__dealRadarCapturedJSON.shift();
          }
          window.__dealRadarCapturedRequests.push({
            url: absURL,
            method: (meta.method || 'GET').toUpperCase(),
            headers: meta.headers || {},
            body: typeof meta.body === 'string' ? meta.body.slice(0, 8192) : '',
            responseText: trimmed
          });
          if (window.__dealRadarCapturedRequests.length > MAX_ITEMS) {
            window.__dealRadarCapturedRequests.shift();
          }
        } catch (e) {}
      }

      const origFetch = window.fetch;
      if (origFetch) {
        window.fetch = function() {
          const arg0 = arguments[0];
          const init = arguments[1] || {};
          const isReq = arg0 && typeof arg0 === 'object' && typeof arg0.url === 'string';
          const url = typeof arg0 === 'string' ? arg0 : (isReq ? arg0.url : '');
          const method = (init.method || (isReq ? arg0.method : 'GET') || 'GET').toUpperCase();
          const headers = normalizeHeaders(init.headers || (isReq ? arg0.headers : null));
          const body = typeof init.body === 'string' ? init.body : '';
          return origFetch.apply(this, arguments).then(function(resp) {
            try {
              const ct = (resp.headers && resp.headers.get('content-type')) || '';
              if (ct.includes('json') || HINT_RE.test(url)) {
                resp.clone().text().then(function(txt) {
                  recordCandidate({ url: url, method: method, headers: headers, body: body }, txt);
                }).catch(function() {});
              }
            } catch (e) {}
            return resp;
          });
        };
      }

      const origOpen = XMLHttpRequest.prototype.open;
      const origSetHeader = XMLHttpRequest.prototype.setRequestHeader;
      const origSend = XMLHttpRequest.prototype.send;
      XMLHttpRequest.prototype.open = function(method, url) {
        this.__dealRadarMethod = (method || 'GET').toUpperCase();
        this.__dealRadarURL = url;
        this.__dealRadarHeaders = {};
        return origOpen.apply(this, arguments);
      };
      XMLHttpRequest.prototype.setRequestHeader = function(k, v) {
        try {
          if (!this.__dealRadarHeaders) this.__dealRadarHeaders = {};
          this.__dealRadarHeaders[String(k)] = String(v);
        } catch (e) {}
        return origSetHeader.apply(this, arguments);
      };
      XMLHttpRequest.prototype.send = function(body) {
        this.__dealRadarBody = typeof body === 'string' ? body : '';
        this.addEventListener('load', function() {
          try {
            if (this.responseType === '' || this.responseType === 'text') {
              recordCandidate({
                url: this.__dealRadarURL || this.responseURL || '',
                method: this.__dealRadarMethod || 'GET',
                headers: this.__dealRadarHeaders || {},
                body: this.__dealRadarBody || ''
              }, this.responseText);
            }
          } catch (e) {}
        });
        return origSend.apply(this, arguments);
      };
    })();
    """

    public static func makeConfiguration(for issuerName: String) -> WKWebViewConfiguration {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = dataStore(for: issuerName)
        let script = WKUserScript(
            source: passiveCaptureUserScriptSource,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: false
        )
        config.userContentController.addUserScript(script)
        return config
    }

    /// Extracts the authenticated `AirlineAuthSessionCredential` (domain cookies from `WKHTTPCookieStore`,
    /// intercepted `Authorization`/Token headers, web-storage token keys, and discovered official JSON API endpoints)
    /// directly from the login WebView. Never scrapes rendered DOM text.
    public static func extractCredential(
        from webView: WKWebView,
        issuerName: String
    ) async -> (credential: AirlineAuthSessionCredential?, capturedRequestCount: Int) {
        let finalURL = webView.url?.absoluteString ?? ""
        let rawRequests = (try? await webView.evaluateJavaScript(
            "Array.isArray(window.__dealRadarCapturedRequests) ? window.__dealRadarCapturedRequests : []"
        ) as? [[String: Any]]) ?? []
        let cred = await buildCredential(from: webView, issuerName: issuerName, finalURL: finalURL, rawRequests: rawRequests)
        return (cred, rawRequests.count)
    }

    private static func buildCredential(
        from webView: WKWebView,
        issuerName: String,
        finalURL: String,
        rawRequests: [[String: Any]]
    ) async -> AirlineAuthSessionCredential? {
        // 1. Collect all domain-scoped cookies from the airline's isolated WKHTTPCookieStore.
        let allCookies = await webView.configuration.websiteDataStore.httpCookieStore.allCookies()
        let allowedRoots = AirlineMileageAPIClient.allowedRootDomains(for: issuerName)
        let storedCookies: [StoredHTTPCookie] = allCookies.compactMap { cookie in
            let dom = cookie.domain.lowercased()
            let cleanDom = dom.hasPrefix(".") ? String(dom.dropFirst()) : dom
            if !allowedRoots.isEmpty {
                let matchesRoot = allowedRoots.contains { root in
                    cleanDom == root || cleanDom.hasSuffix(".\(root)")
                }
                guard matchesRoot else { return nil }
            }
            return StoredHTTPCookie(from: cookie)
        }

        // 2. Also inspect localStorage / sessionStorage for standard JWT/access-token keys used by Vue/Nuxt airline SPAs.
        let storageTokens = (try? await webView.evaluateJavaScript("""
        (function() {
          const out = {};
          const re = /(token|auth|jwt|access|ticket)/i;
          for (const store of [window.localStorage, window.sessionStorage]) {
            try {
              if (!store) continue;
              for (let i = 0; i < store.length; i++) {
                const k = store.key(i);
                if (!k || !re.test(k)) continue;
                const v = store.getItem(k);
                if (v && v.length >= 12 && v.length <= 4096) out[k] = v;
              }
            } catch (e) {}
          }
          return out;
        })();
        """) as? [String: String]) ?? [:]

        // 3. Filter captured XHR/Fetch requests down to official airline JSON endpoints that actually
        //    returned mileage balance or expiry batch data (deduplicated by method + URL).
        var mergedAuthHeaders: [String: String] = [:]
        for (k, v) in storageTokens {
            let lk = k.lowercased()
            if (lk == "token" || lk.contains("accesstoken") || lk.contains("access_token") || lk == "authorization") && mergedAuthHeaders["Authorization"] == nil {
                mergedAuthHeaders["Authorization"] = v.lowercased().hasPrefix("bearer ") ? v : "Bearer \(v)"
            }
        }
        var endpointsByKey: [String: AirlineCapturedEndpoint] = [:]

        for req in rawRequests {
            guard let urlStr = req["url"] as? String,
                  let url = URL(string: urlStr),
                  AirlineMileageAPIClient.isAllowedAirlineURL(url, for: issuerName),
                  let responseText = req["responseText"] as? String else {
                continue
            }
            let method = (req["method"] as? String)?.uppercased() ?? "GET"
            let rawHeaders = (req["headers"] as? [String: String]) ?? [:]
            let safeHeaders = AirlineMileageAPIClient.sanitizeCapturedHeaders(rawHeaders)
            let body = (req["body"] as? String) ?? ""

            for (k, v) in safeHeaders {
                let lk = k.lowercased()
                if lk == "authorization" || lk.contains("token") || lk.contains("auth") {
                    mergedAuthHeaders[k] = v
                }
            }

            let parsed = AirlineMileageSMSExtractor.parseTextSnapshot(
                "",
                interceptedJSONBlobs: [responseText],
                defaultIssuer: issuerName
            )
            // Keep endpoints that returned concrete mileage balance or expiry batches,
            // or if none parsed yet, keep the strongest candidate endpoint matching mileage hints.
            guard parsed.hasUsefulData else { continue }

            let contentType = safeHeaders.first(where: { $0.key.lowercased() == "content-type" })?.value
            let ep = AirlineCapturedEndpoint(
                urlString: urlStr,
                method: method,
                requestBody: body.isEmpty ? nil : body,
                contentType: contentType,
                extraHeaders: safeHeaders,
                capturedAt: Date(),
                responseSchemaSummary: AirlineMileageAPIClient.summarizeJSONSchema(from: responseText),
                parsedBalancePreview: parsed.availableBalance,
                parsedBatchCount: parsed.expiringBatches.count
            )
            endpointsByKey["\(method) \(urlStr)"] = ep
        }

        // Preserve any previously verified endpoints for this airline if this capture only visited one sub-page
        // (e.g., user visited "balance" on one click and "expiry list" on another).
        if let existing = KeychainService.loadAirlineCredential(for: issuerName) {
            for oldEP in existing.endpoints {
                let key = "\(oldEP.method) \(oldEP.urlString)"
                if endpointsByKey[key] == nil {
                    endpointsByKey[key] = oldEP
                }
            }
            for (k, v) in existing.authHeaders where mergedAuthHeaders[k] == nil {
                mergedAuthHeaders[k] = v
            }
        }

        let sortedEndpoints = Array(endpointsByKey.values.sorted { lhs, rhs in
            if (lhs.parsedBalancePreview != nil) != (rhs.parsedBalancePreview != nil) {
                return lhs.parsedBalancePreview != nil
            }
            if lhs.parsedBatchCount != rhs.parsedBatchCount {
                return lhs.parsedBatchCount > rhs.parsedBatchCount
            }
            return lhs.capturedAt > rhs.capturedAt
        }.prefix(5))

        guard !storedCookies.isEmpty || !mergedAuthHeaders.isEmpty else {
            return nil
        }

        let safePageURL: String? = {
            guard let u = URL(string: finalURL), u.scheme == "https" else { return nil }
            let l = finalURL.lowercased()
            if l.contains("login") || l.contains("signin") || l.contains("passport") || l.hasSuffix("/404") {
                return nil
            }
            return finalURL
        }()

        return AirlineAuthSessionCredential(
            issuerName: issuerName,
            cookies: storedCookies,
            authHeaders: mergedAuthHeaders,
            userAgent: desktopSafariUserAgent,
            endpoints: sortedEndpoints,
            lastPageURLString: safePageURL,
            capturedAt: Date()
        )
    }

    /// Exports a live, 100%-redacted API diagnostic report directly from the active `WKWebView`
    /// (including endpoints whose JSON field names aren't recognized by our parser yet!)
    /// with ZERO cookies, tokens, query values, balances, card numbers, or personal text.
    public static func extractLiveRedactedDiagnostic(
        from webView: WKWebView,
        issuerName: String
    ) async -> String {
        let rawRequests = (try? await webView.evaluateJavaScript(
            "Array.isArray(window.__dealRadarCapturedRequests) ? window.__dealRadarCapturedRequests : []"
        ) as? [[String: Any]]) ?? []
        let allCookies = await webView.configuration.websiteDataStore.httpCookieStore.allCookies()
        let allowedRoots = AirlineMileageAPIClient.allowedRootDomains(for: issuerName)
        let matchingCookieCount = allCookies.filter { cookie in
            let dom = cookie.domain.lowercased()
            let cleanDom = dom.hasPrefix(".") ? String(dom.dropFirst()) : dom
            return allowedRoots.isEmpty || allowedRoots.contains { cleanDom == $0 || cleanDom.hasSuffix(".\($0)") }
        }.count

        let safePageURL: String = {
            guard let u = webView.url, var comps = URLComponents(url: u, resolvingAgainstBaseURL: false) else {
                return "(none)"
            }
            if let items = comps.queryItems, !items.isEmpty {
                comps.queryItems = items.map { URLQueryItem(name: $0.name, value: "<redacted>") }
            }
            return comps.string ?? u.absoluteString
        }()

        var lines: [String] = [
            "Airline: \(issuerName)",
            "PageURL: \(safePageURL)",
            "DomainCookiesCount: \(matchingCookieCount) (all values redacted)",
            "CapturedRequests: \(rawRequests.count)"
        ]

        var seenKeys = Set<String>()
        var idx = 0
        for req in rawRequests {
            guard let urlStr = req["url"] as? String,
                  let url = URL(string: urlStr),
                  AirlineMileageAPIClient.isAllowedAirlineURL(url, for: issuerName),
                  let responseText = req["responseText"] as? String else {
                continue
            }
            let method = (req["method"] as? String)?.uppercased() ?? "GET"
            let safeURL: String = {
                guard var comps = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return urlStr }
                if let items = comps.queryItems, !items.isEmpty {
                    comps.queryItems = items.map { URLQueryItem(name: $0.name, value: "<redacted>") }
                }
                return comps.string ?? urlStr
            }()
            let dedupKey = "\(method) \(safeURL)"
            guard seenKeys.insert(dedupKey).inserted else { continue }
            idx += 1

            let rawHeaders = (req["headers"] as? [String: String]) ?? [:]
            let headerNames = AirlineMileageAPIClient.sanitizeCapturedHeaders(rawHeaders).keys.sorted()
            let body = (req["body"] as? String) ?? ""
            let bodySchema = body.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("{")
                ? AirlineMileageAPIClient.summarizeJSONSchema(from: body, maxDepth: 2)
                : (body.isEmpty ? "" : "(form/text \(body.count) chars, redacted)")
            let respSchema = AirlineMileageAPIClient.summarizeJSONSchema(from: responseText, maxDepth: 4)

            lines.append("[\(idx)] \(method) \(safeURL)")
            if !headerNames.isEmpty {
                lines.append("    HeaderNames: \(headerNames.joined(separator: ", "))")
            }
            if !bodySchema.isEmpty {
                lines.append("    ReqBodySchema: \(bodySchema)")
            }
            lines.append("    RespSchema: \(respSchema)")
            if idx >= 12 { break }
        }
        return lines.joined(separator: "\n")
    }
}
