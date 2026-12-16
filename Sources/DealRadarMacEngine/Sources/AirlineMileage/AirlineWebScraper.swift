import DealRadarCore
import Foundation
#if canImport(WebKit)
import WebKit

/// macOS manager for per-airline interactive login `WKWebsiteDataStore` sessions.
/// Extracts Mac Keychain `AirlineAuthSessionCredential`s (Cookies + Auth Tokens + discovered official JSON API endpoints)
/// so subsequent refreshes run directly via `AirlineMileageAPIClient` over `URLSession` without launching WebView.
@MainActor
public enum AirlineWebScraper {
    private static let storeNamespace = UUID(uuidString: "A1B2C3D4-5E6F-4789-ABCD-0123456789EF")!
    private static let lastURLDefaultsPrefix = "com.dealradar.mileage.lastCapturedURL."

    public static let desktopSafariUserAgent = AirlineMileageAPIClient.defaultDesktopSafariUserAgent
    public static let mobileSafariUserAgent =
        "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"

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

    public static func preferredTargetURL(for issuerName: String, entitlementId: String) -> URL? {
        if let credURL = AirlineKeychainStore.load(entitlementId: entitlementId)?.lastPageURLString,
           let parsed = URL(string: credURL), parsed.scheme == "https" {
            return parsed
        }
        let preset = AirlineMileageCatalog.preset(for: issuerName)
        if let uuid = UUID(uuidString: entitlementId), let last = lastCapturedURL(for: uuid) {
            return last
        }
        return preset?.mileagePageURL ?? preset?.portalURL
    }

    /// Returns a persistent, airline-isolated `WKWebsiteDataStore` used during interactive login.
    public static func dataStore(for issuerName: String) -> WKWebsiteDataStore {
        let canonical = IssuerRegistry.canonicalName(for: issuerName)
        let id = UUID(uuidString: DeterministicUUID.make(name: "wkstore-\(canonical)", namespace: storeNamespace)) ?? storeNamespace
        return WKWebsiteDataStore(forIdentifier: id)
    }

    /// Clears both the local Keychain API credential and WebKit cookies for a single airline.
    public static func clearSession(for issuerName: String, entitlementId: String) async {
        AirlineKeychainStore.delete(entitlementId: entitlementId)
        let store = dataStore(for: issuerName)
        let allTypes = WKWebsiteDataStore.allWebsiteDataTypes()
        await store.removeData(ofTypes: allTypes, modifiedSince: .distantPast)
    }

    /// Builds the passive XHR/Fetch observer script injected at document start, dynamically incorporating
    /// the target airline's preset `apiMatchHints` and adapter `endpointMatchPatterns`.
    /// Serializes string, `URLSearchParams`, and text `FormData` request bodies and unwraps JSONP responses
    /// so DealRadar can replay captured official endpoints directly via `URLSession` after login.
    public static func passiveCaptureUserScriptSource(for issuerName: String) -> String {
        let hints = AirlineMileageAdapterRegistry.captureMatchHints(for: issuerName)
        let hintsJSON: String = {
            if let data = try? JSONSerialization.data(withJSONObject: hints),
               let str = String(data: data, encoding: .utf8) {
                return str
            }
            return "[]"
        }()

        return """
        (function() {
          if (window.__dealRadarHooked) return;
          window.__dealRadarHooked = true;
          window.__dealRadarCapturedRequests = [];
          const MAX_ITEMS = 40;
          const MAX_CHARS = 120000;
          const BASE_HINT_RE = /(mile|point|score|balance|blance|expire|expiry|overdue|invalid|failure|member|ffp|integral|phoenix|eastern|skypearl|juneyao|asiamiles|account|user|profile|card|level|grade|info|query|bonus|segment|flight|mumember|accountbff|logininfo|common\\/top|loaduserlogin|amcmember)/i;
          const AIRLINE_HINTS = \(hintsJSON);

          function matchesHint(absURL, preview) {
            if (BASE_HINT_RE.test(absURL) || BASE_HINT_RE.test(preview)) return true;
            const lowerURL = absURL.toLowerCase();
            const lowerPreview = preview.toLowerCase();
            for (let i = 0; i < AIRLINE_HINTS.length; i++) {
              const h = AIRLINE_HINTS[i];
              if (h && (lowerURL.indexOf(h) !== -1 || lowerPreview.indexOf(h) !== -1)) return true;
            }
            return false;
          }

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

          function serializeBody(body, headers) {
            try {
              if (!body) return '';
              if (typeof body === 'string') return body.slice(0, 8192);
              if (typeof URLSearchParams !== 'undefined' && body instanceof URLSearchParams) {
                if (!headers['Content-Type'] && !headers['content-type']) {
                  headers['Content-Type'] = 'application/x-www-form-urlencoded; charset=UTF-8';
                }
                return body.toString().slice(0, 8192);
              }
              if (typeof FormData !== 'undefined' && body instanceof FormData) {
                const params = new URLSearchParams();
                body.forEach(function(val, key) {
                  if (typeof val === 'string') params.append(key, val);
                });
                if (!headers['Content-Type'] && !headers['content-type']) {
                  headers['Content-Type'] = 'application/x-www-form-urlencoded; charset=UTF-8';
                }
                return params.toString().slice(0, 8192);
              }
            } catch (e) {}
            return '';
          }

          function unwrapJSONP(trimmed) {
            if (trimmed.startsWith('{') || trimmed.startsWith('[')) return trimmed;
            const openIdx = trimmed.indexOf('(');
            const closeIdx = trimmed.lastIndexOf(')');
            if (openIdx > 0 && closeIdx > openIdx) {
              const prefix = trimmed.slice(0, openIdx).trim();
              if (/^[A-Za-z_$][A-Za-z0-9_$.]*$/.test(prefix)) {
                const inner = trimmed.slice(openIdx + 1, closeIdx).trim();
                if (inner.startsWith('{') || inner.startsWith('[')) return inner;
              }
            }
            return '';
          }

          function recordCandidate(meta, text) {
            try {
              if (!text || text.length > MAX_CHARS) return;
              const trimmed = text.trim();
              const jsonBody = unwrapJSONP(trimmed);
              if (!jsonBody) return;
              const absURL = resolveAbsURL(meta.url);
              if (!matchesHint(absURL, jsonBody.slice(0, 2500))) return;
              window.__dealRadarCapturedRequests.push({
                url: absURL,
                method: (meta.method || 'GET').toUpperCase(),
                headers: meta.headers || {},
                body: typeof meta.body === 'string' ? meta.body.slice(0, 8192) : '',
                responseText: jsonBody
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
              const body = serializeBody(init.body, headers);
              return origFetch.apply(this, arguments).then(function(resp) {
                try {
                  const ct = (resp.headers && resp.headers.get('content-type')) || '';
                  if (ct.includes('json') || ct.includes('javascript') || matchesHint(resolveAbsURL(url), '')) {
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
            const headers = this.__dealRadarHeaders || {};
            this.__dealRadarBody = serializeBody(body, headers);
            this.addEventListener('load', function() {
              try {
                if (this.responseType === '' || this.responseType === 'text') {
                  recordCandidate({
                    url: this.__dealRadarURL || this.responseURL || '',
                    method: this.__dealRadarMethod || 'GET',
                    headers: headers,
                    body: this.__dealRadarBody || ''
                  }, this.responseText);
                }
              } catch (e) {}
            });
            return origSend.apply(this, arguments);
          };
        })();
        """
    }

    public static func makeConfiguration(for issuerName: String) -> WKWebViewConfiguration {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = dataStore(for: issuerName)
        let script = WKUserScript(
            source: passiveCaptureUserScriptSource(for: issuerName),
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
        issuerName: String,
        entitlementId: String? = nil
    ) async -> (credential: AirlineAuthSessionCredential?, capturedRequestCount: Int) {
        let finalURL = webView.url?.absoluteString ?? ""
        let rawRequests = (try? await webView.evaluateJavaScript(
            "Array.isArray(window.__dealRadarCapturedRequests) ? window.__dealRadarCapturedRequests : []"
        ) as? [[String: Any]]) ?? []
        let cred = await buildCredential(
            from: webView,
            issuerName: issuerName,
            entitlementId: entitlementId,
            finalURL: finalURL,
            rawRequests: rawRequests
        )
        return (cred, rawRequests.count)
    }

    private static func buildCredential(
        from webView: WKWebView,
        issuerName: String,
        entitlementId: String?,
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

        // 3. Filter captured XHR/Fetch requests down to official airline JSON endpoints recognized by
        //    the airline's adapter or generic parser (deduplicated by method + URL).
        let adapter = AirlineMileageAdapterRegistry.adapter(for: issuerName)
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
                if lk == "authorization" || lk.contains("token") || lk.contains("auth")
                    || lk == "blackbox" || lk == "skypearl-csrf"
                    || lk == "client_id" || lk == "client_secret" || lk == "x-api-key" {
                    mergedAuthHeaders[k] = v
                }
            }

            let parsed = AirlineMileageAPIClient.parseResponsePayload(
                responseText,
                for: issuerName,
                endpointURL: url
            )
            let matchesAdapter = adapter.matchesKnownEndpoint(urlStr)
            let hasProfileData = (parsed.tierName != nil || parsed.memberNumberMasked != nil)
            // Keep endpoints that returned concrete mileage/profile data OR match a known official adapter path
            // (so zero-expiry-batch responses like an empty `periodDataList` are still retained).
            guard parsed.hasUsefulData || (matchesAdapter && (hasProfileData || !adapter.isAuthExpiredResponse(statusCode: 200, finalURL: url, bodyText: responseText))) else {
                continue
            }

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

        // Preserve any previously verified endpoints for this airline account if this capture only visited one sub-page
        // (e.g., user visited "balance" on one click and "expiry list" on another).
        let keychainKey = entitlementId ?? IssuerRegistry.canonicalName(for: issuerName)
        if let existing = AirlineKeychainStore.load(entitlementId: keychainKey) {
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

        guard !storedCookies.isEmpty || !mergedAuthHeaders.isEmpty else {
            return nil
        }

        let activeUserAgent = (webView.customUserAgent?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
            ?? desktopSafariUserAgent

        // Supplement with known official adapter default endpoints if not already captured live.
        let provisionalCredential = AirlineAuthSessionCredential(
            issuerName: issuerName,
            cookies: storedCookies,
            authHeaders: mergedAuthHeaders,
            userAgent: activeUserAgent,
            endpoints: Array(endpointsByKey.values),
            capturedAt: Date()
        )
        for defEP in adapter.defaultEndpoints(for: provisionalCredential) {
            let key = "\(defEP.method) \(defEP.urlString)"
            if endpointsByKey[key] == nil {
                endpointsByKey[key] = defEP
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
        }.prefix(6))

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
            userAgent: activeUserAgent,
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
#endif
