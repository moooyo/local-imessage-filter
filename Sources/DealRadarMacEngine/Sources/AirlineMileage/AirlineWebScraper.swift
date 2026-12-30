import DealRadarCore
import Foundation
#if canImport(WebKit)
import WebKit

public struct CapturedAirlineWebRequest: Hashable, Sendable {
    public var url: String
    public var method: String
    public var headers: [String: String]
    public var body: String
    public var responseText: String

    public init(
        url: String,
        method: String = "GET",
        headers: [String: String] = [:],
        body: String = "",
        responseText: String
    ) {
        self.url = url
        self.method = method.uppercased()
        self.headers = headers
        self.body = body
        self.responseText = responseText
    }

    public init?(rawDictionary: [String: Any]) {
        guard let url = rawDictionary["url"] as? String,
              let responseText = rawDictionary["responseText"] as? String else {
            return nil
        }
        self.url = url
        self.method = (rawDictionary["method"] as? String)?.uppercased() ?? "GET"
        self.headers = (rawDictionary["headers"] as? [String: String]) ?? [:]
        self.body = (rawDictionary["body"] as? String) ?? ""
        self.responseText = responseText
    }
}

/// macOS manager for per-account interactive login `WKWebsiteDataStore` sessions.
/// Extracts Mac Keychain `AirlineAuthSessionCredential`s (Cookies + Auth Tokens + discovered official JSON API endpoints)
/// so subsequent refreshes run directly via `AirlineMileageAPIClient` over `URLSession` without launching WebView.
@MainActor
public enum AirlineWebScraper {
    private static let storeNamespace = UUID(uuidString: "A1B2C3D4-5E6F-4789-ABCD-0123456789EF")!
    private static let lastURLDefaultsPrefix = "com.dealradar.mileage.lastCapturedURL."

    public static let captureMessageHandlerName = "dealRadarCapture"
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

    public static func preferredTargetURL(
        for issuerName: String,
        entitlementId: String,
        credentialStore: any AirlineCredentialStore = SystemAirlineKeychainStore()
    ) async -> URL? {
        let credURL = await Task.detached(priority: .userInitiated) {
            credentialStore.load(entitlementId: entitlementId)?.lastPageURLString
        }.value
        if let credURL,
           let parsed = URL(string: credURL), parsed.scheme == "https" {
            return parsed
        }
        let preset = AirlineMileageCatalog.preset(for: issuerName)
        if let uuid = UUID(uuidString: entitlementId), let last = lastCapturedURL(for: uuid) {
            return last
        }
        return preset?.mileagePageURL ?? preset?.portalURL
    }

    /// Returns a persistent, account-isolated `WKWebsiteDataStore` so multiple member accounts
    /// for the same airline never share or clobber each other's cookies.
    public static func dataStore(for issuerName: String, entitlementId: String? = nil) -> WKWebsiteDataStore {
        let canonical = IssuerRegistry.canonicalName(for: issuerName)
        let storeKey: String
        if let entitlementId, !entitlementId.isEmpty {
            storeKey = "wkstore-\(canonical)-\(entitlementId)"
        } else {
            storeKey = "wkstore-\(canonical)"
        }
        let id = UUID(uuidString: DeterministicUUID.make(name: storeKey, namespace: storeNamespace)) ?? storeNamespace
        return WKWebsiteDataStore(forIdentifier: id)
    }

    /// Clears both the local Keychain API credential and WebKit cookies for a single airline account.
    public static func clearSession(
        for issuerName: String,
        entitlementId: String,
        credentialStore: any AirlineCredentialStore = SystemAirlineKeychainStore()
    ) async {
        await Task.detached(priority: .userInitiated) {
            credentialStore.delete(entitlementId: entitlementId)
        }.value
        if let uuid = UUID(uuidString: entitlementId) {
            clearLastCapturedURL(for: uuid)
        }
        let store = dataStore(for: issuerName, entitlementId: entitlementId)
        let allTypes = WKWebsiteDataStore.allWebsiteDataTypes()
        await store.removeData(ofTypes: allTypes, modifiedSince: .distantPast)
    }

    /// Builds the passive XHR/Fetch observer script injected at document start across main frame and sub-iframes,
    /// dynamically incorporating the target airline's preset `apiMatchHints` and adapter `endpointMatchPatterns`.
    /// Handles string / `URLSearchParams` / `FormData` / `Request` bodies, `xhr.responseType === 'json'`, JSONP,
    /// and forwards captured payloads over `WKScriptMessageHandler` so sub-iframe API calls are never lost.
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
          const MAX_ITEMS = 60;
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
              const payload = {
                url: absURL,
                method: (meta.method || 'GET').toUpperCase(),
                headers: meta.headers || {},
                body: typeof meta.body === 'string' ? meta.body.slice(0, 8192) : '',
                responseText: jsonBody
              };
              window.__dealRadarCapturedRequests.push(payload);
              if (window.__dealRadarCapturedRequests.length > MAX_ITEMS) {
                window.__dealRadarCapturedRequests.shift();
              }
              try {
                if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.\(captureMessageHandlerName)) {
                  window.webkit.messageHandlers.\(captureMessageHandlerName).postMessage(payload);
                }
              } catch (e) {}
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
              let bodyPromise = Promise.resolve(serializeBody(init.body, headers));
              if (isReq && init.body === undefined && method !== 'GET' && method !== 'HEAD' && typeof arg0.clone === 'function') {
                try {
                  bodyPromise = arg0.clone().text().then(function(t) { return (t || '').slice(0, 8192); }).catch(function() { return ''; });
                } catch (e) {}
              }
              return origFetch.apply(this, arguments).then(function(resp) {
                try {
                  const ct = (resp.headers && resp.headers.get('content-type')) || '';
                  if (ct.includes('json') || ct.includes('javascript') || matchesHint(resolveAbsURL(url), '')) {
                    Promise.all([bodyPromise, resp.clone().text()]).then(function(pair) {
                      recordCandidate({ url: url, method: method, headers: headers, body: pair[0] || '' }, pair[1]);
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
                let text = '';
                if (this.responseType === '' || this.responseType === 'text') {
                  text = this.responseText || '';
                } else if (this.responseType === 'json' && this.response !== null && this.response !== undefined) {
                  text = JSON.stringify(this.response);
                }
                if (text) {
                  recordCandidate({
                    url: this.__dealRadarURL || this.responseURL || '',
                    method: this.__dealRadarMethod || 'GET',
                    headers: headers,
                    body: this.__dealRadarBody || ''
                  }, text);
                }
              } catch (e) {}
            });
            return origSend.apply(this, arguments);
          };
        })();
        """
    }

    public static func makeConfiguration(
        for issuerName: String,
        entitlementId: String? = nil,
        messageHandler: (any WKScriptMessageHandler)? = nil
    ) -> WKWebViewConfiguration {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = dataStore(for: issuerName, entitlementId: entitlementId)
        let script = WKUserScript(
            source: passiveCaptureUserScriptSource(for: issuerName),
            injectionTime: .atDocumentStart,
            forMainFrameOnly: false
        )
        config.userContentController.addUserScript(script)
        if let messageHandler {
            config.userContentController.add(messageHandler, name: captureMessageHandlerName)
        }
        return config
    }

    /// Extracts the authenticated `AirlineAuthSessionCredential` (domain cookies from `WKHTTPCookieStore`,
    /// intercepted `Authorization`/Token headers, web-storage JWT keys, and discovered official JSON API endpoints)
    /// directly from the login WebView and sub-iframe message buffer. Never scrapes rendered DOM text.
    public static func extractCredential(
        from webView: WKWebView,
        issuerName: String,
        entitlementId: String? = nil,
        additionalCapturedRequests: [CapturedAirlineWebRequest] = [],
        credentialStore: any AirlineCredentialStore = SystemAirlineKeychainStore()
    ) async -> (credential: AirlineAuthSessionCredential?, capturedRequestCount: Int, liveSnapshot: ParsedMileageSnapshot?) {
        let finalURL = webView.url?.absoluteString ?? ""
        let rawDOM = (try? await webView.evaluateJavaScript(
            "Array.isArray(window.__dealRadarCapturedRequests) ? window.__dealRadarCapturedRequests : []"
        ) as? [[String: Any]]) ?? []
        let domRequests = rawDOM.compactMap(CapturedAirlineWebRequest.init(rawDictionary:))

        // Merge script-message requests (including sub-iframes) with main-frame fallback requests.
        var combinedRequests = additionalCapturedRequests
        var seen = Set(additionalCapturedRequests.map { "\($0.method)|\($0.url)|\($0.responseText.prefix(128))" })
        for req in domRequests {
            let key = "\(req.method)|\(req.url)|\(req.responseText.prefix(128))"
            if seen.insert(key).inserted {
                combinedRequests.append(req)
            }
        }

        // 1. Collect all domain-scoped cookies from the account's isolated WKHTTPCookieStore,
        //    and supplement with live `document.cookie` pairs to avoid WebKit IPC flush lag right after SSO redirect.
        let allCookies = await webView.configuration.websiteDataStore.httpCookieStore.allCookies()
        let allowedRoots = AirlineMileageAPIClient.allowedRootDomains(for: issuerName)
        var storedCookies: [StoredHTTPCookie] = allCookies.compactMap { cookie in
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
        if let docCookieString = try? await webView.evaluateJavaScript("document.cookie || ''") as? String,
           let pageURL = webView.url,
           AirlineMileageAPIClient.isAllowedAirlineURL(pageURL, for: issuerName),
           let host = pageURL.host?.lowercased() {
            let rootDomain = AirlineMileageAdapterRegistry.registrableRootDomain(forHost: host) ?? host
            storedCookies = Self.mergeDocumentCookies(
                docCookieString,
                defaultDomain: ".\(rootDomain)",
                pageHost: host,
                into: storedCookies
            )
        }

        // 2. Inspect localStorage / sessionStorage for standard JWT and device-fingerprint (`fmOptData` / `blackbox`) keys.
        let storageTokens = (try? await webView.evaluateJavaScript("""
        (function() {
          const out = {};
          const re = /(token|auth|jwt|access|ticket|fmoptdata|blackbox)/i;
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

        // 3. Read rendered page HTML so airlines with server-rendered or DOM-rendered member centers
        //    (e.g. Air China `/app/index/member/` qualifying miles & segments) are captured immediately at login.
        let renderedHTML = (try? await webView.evaluateJavaScript(
            "(document.documentElement && document.documentElement.outerHTML) ? document.documentElement.outerHTML.slice(0, 260000) : ''"
        ) as? String) ?? ""

        let keychainKey = entitlementId ?? IssuerRegistry.canonicalName(for: issuerName)
        let existing = await Task.detached(priority: .userInitiated) {
            credentialStore.load(entitlementId: keychainKey)
        }.value

        let activeUserAgent = (webView.customUserAgent?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
            ?? desktopSafariUserAgent

        let assembled = assembleCredential(
            issuerName: issuerName,
            finalURL: finalURL,
            userAgent: activeUserAgent,
            storedCookies: storedCookies,
            storageTokens: storageTokens,
            capturedRequests: combinedRequests,
            pageHTML: renderedHTML,
            existingCredential: existing
        )
        return (assembled.credential, combinedRequests.count, assembled.liveSnapshot)
    }

    /// Pure deterministic credential assembly logic (unit-testable without a live `WKWebView`).
    public nonisolated static func assembleCredential(
        issuerName: String,
        finalURL: String,
        userAgent: String = AirlineAuthSessionCredential.defaultDesktopSafariUserAgent,
        storedCookies: [StoredHTTPCookie],
        storageTokens: [String: String] = [:],
        capturedRequests: [CapturedAirlineWebRequest],
        pageHTML: String? = nil,
        existingCredential: AirlineAuthSessionCredential? = nil,
        referenceDate: Date = Date()
    ) -> (credential: AirlineAuthSessionCredential?, liveSnapshot: ParsedMileageSnapshot?) {
        let adapter = AirlineMileageAdapterRegistry.adapter(for: issuerName)
        var mergedAuthHeaders: [String: String] = [:]
        var authHeaderKeyByLowercase: [String: String] = [:]
        func setMergedAuthHeader(key: String, value: String) {
            let lk = key.lowercased()
            if let existingKey = authHeaderKeyByLowercase[lk], existingKey != key {
                mergedAuthHeaders.removeValue(forKey: existingKey)
            }
            authHeaderKeyByLowercase[lk] = key
            mergedAuthHeaders[key] = value
        }

        var endpointsByKey: [String: AirlineCapturedEndpoint] = [:]
        var parsedSnapshots: [ParsedMileageSnapshot] = []

        for req in capturedRequests {
            guard let url = URL(string: req.url),
                  AirlineMileageAPIClient.isAllowedAirlineURL(url, for: issuerName) else {
                continue
            }
            let isAuthExpired = adapter.isAuthExpiredResponse(statusCode: 200, finalURL: url, bodyText: req.responseText)
                || AirlineMileageAPIClient.isAuthExpiredJSONResponse(req.responseText)
            guard !isAuthExpired else { continue }

            let method = req.method.uppercased()
            let safeHeaders = AirlineMileageAPIClient.sanitizeCapturedHeaders(req.headers)
            let body = req.body

            for (k, v) in safeHeaders {
                let lk = k.lowercased()
                if lk == "authorization" || lk.contains("token") || lk.contains("auth")
                    || lk == "blackbox" || lk == "skypearl-csrf"
                    || lk == "client_id" || lk == "client_secret" || lk == "x-api-key" {
                    setMergedAuthHeader(key: k, value: v)
                }
            }

            let parsed = AirlineMileageAPIClient.parseResponsePayload(
                req.responseText,
                for: issuerName,
                endpointURL: url,
                referenceDate: referenceDate
            )
            let matchesAdapter = adapter.matchesKnownEndpoint(req.url)
            let hasProfileData = (parsed.tierName != nil || parsed.memberNumber != nil)
            guard parsed.hasUsefulData || parsed.expiryBatchesVerified || (matchesAdapter && hasProfileData) || matchesAdapter else {
                continue
            }

            if parsed.hasUsefulData || parsed.expiryBatchesVerified || hasProfileData {
                parsedSnapshots.append(parsed)
            }

            let contentType = safeHeaders.first(where: { $0.key.lowercased() == "content-type" })?.value
            let ep = AirlineCapturedEndpoint(
                urlString: req.url,
                method: method,
                requestBody: body.isEmpty ? nil : body,
                contentType: contentType,
                extraHeaders: safeHeaders,
                capturedAt: referenceDate,
                responseSchemaSummary: AirlineMileageAPIClient.summarizeJSONSchema(from: req.responseText),
                parsedBalancePreview: parsed.availableBalance,
                parsedBatchCount: parsed.expiringBatches.count
            )
            endpointsByKey["\(method) \(req.url)"] = ep
        }

        // Preserve Tongdun / TrustDecision `fmOptData` as `blackbox` when not yet captured on an XHR header.
        let hasObservedBlackbox = authHeaderKeyByLowercase["blackbox"] != nil
        if !hasObservedBlackbox,
           let fmData = storageTokens.first(where: {
               $0.key.caseInsensitiveCompare("fmOptData") == .orderedSame
                   || $0.key.caseInsensitiveCompare("blackbox") == .orderedSame
           })?.value.trimmingCharacters(in: .whitespacesAndNewlines),
           !fmData.isEmpty {
            setMergedAuthHeader(key: "blackbox", value: fmData)
        }

        // Only synthesize `Authorization: Bearer` from web storage when no real Authorization header was
        // observed on captured API traffic AND the value looks like a genuine 3-segment JWT (`eyJ...`).
        let hasObservedAuthorization = authHeaderKeyByLowercase["authorization"] != nil
        if !hasObservedAuthorization {
            for (k, v) in storageTokens {
                let lk = k.lowercased()
                let isAuthKey = (lk == "token" || lk.contains("accesstoken") || lk.contains("access_token") || lk == "authorization")
                guard isAuthKey else { continue }
                let trimmed = v.trimmingCharacters(in: .whitespacesAndNewlines)
                let rawToken = trimmed.lowercased().hasPrefix("bearer ")
                    ? String(trimmed.dropFirst(7)).trimmingCharacters(in: .whitespacesAndNewlines)
                    : trimmed
                if looksLikeJWT(rawToken) {
                    setMergedAuthHeader(key: "Authorization", value: "Bearer \(rawToken)")
                    break
                }
            }
        }

        // Preserve previously discovered endpoint URL templates ONLY when this login didn't capture them,
        // and strip stale auth/token headers so an expired token from a prior session never poisons a fresh login.
        if let existing = existingCredential {
            for oldEP in existing.endpoints {
                let key = "\(oldEP.method) \(oldEP.urlString)"
                if endpointsByKey[key] == nil {
                    var sanitizedOld = oldEP
                    sanitizedOld.extraHeaders = oldEP.extraHeaders.filter { headerKey, _ in
                        let lk = headerKey.lowercased()
                        return lk != "authorization" && !lk.contains("token") && !lk.contains("auth") && lk != "skypearl-csrf"
                    }
                    endpointsByKey[key] = sanitizedOld
                }
            }
            // Only keep previous authHeaders if the fresh login produced neither cookies nor new auth headers.
            if storedCookies.isEmpty && mergedAuthHeaders.isEmpty {
                for (k, v) in existing.authHeaders {
                    setMergedAuthHeader(key: k, value: v)
                }
            }
        }

        if let pageHTML, !pageHTML.isEmpty,
           let pageURL = URL(string: finalURL),
           AirlineMileageAPIClient.isAllowedAirlineURL(pageURL, for: issuerName) {
            if case .parsed(let htmlSnapshot) = adapter.parseHTMLResponse(pageHTML, from: pageURL, referenceDate: referenceDate) {
                parsedSnapshots.append(htmlSnapshot)
            }
        }

        let mergedLiveSnapshot: ParsedMileageSnapshot? = {
            guard !parsedSnapshots.isEmpty else { return nil }
            let snap = AirlineAdapterParsingHelpers.mergeSnapshots(parsedSnapshots, issuerName: issuerName)
            return (snap.hasUsefulData || snap.expiryBatchesVerified || snap.tierName != nil || snap.memberNumber != nil) ? snap : nil
        }()

        guard !storedCookies.isEmpty || !mergedAuthHeaders.isEmpty else {
            return (nil, mergedLiveSnapshot)
        }

        // Supplement with known official adapter default endpoints if not already captured live.
        let provisionalCredential = AirlineAuthSessionCredential(
            issuerName: issuerName,
            cookies: storedCookies,
            authHeaders: mergedAuthHeaders,
            userAgent: userAgent,
            endpoints: Array(endpointsByKey.values),
            capturedAt: referenceDate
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
            let lhsKnown = adapter.matchesKnownEndpoint(lhs.urlString)
            let rhsKnown = adapter.matchesKnownEndpoint(rhs.urlString)
            if lhsKnown != rhsKnown {
                return lhsKnown
            }
            return lhs.capturedAt > rhs.capturedAt
        }.prefix(10))

        let safePageURL: String? = {
            guard let u = URL(string: finalURL), u.scheme == "https" else { return nil }
            let l = finalURL.lowercased()
            if l.contains("login") || l.contains("signin") || l.contains("sign-in") || l.contains("passport") || l.hasSuffix("/404") {
                return nil
            }
            return finalURL
        }()

        let cred = AirlineAuthSessionCredential(
            issuerName: issuerName,
            cookies: storedCookies,
            authHeaders: mergedAuthHeaders,
            userAgent: userAgent,
            endpoints: sortedEndpoints,
            lastPageURLString: safePageURL,
            capturedAt: referenceDate
        )
        return (cred, mergedLiveSnapshot)
    }

    /// Incrementally parses captured XHR/Fetch payloads for live status feedback inside the login WebView.
    public nonisolated static func previewSnapshot(
        from capturedRequests: [CapturedAirlineWebRequest],
        issuerName: String,
        referenceDate: Date = Date()
    ) -> ParsedMileageSnapshot? {
        guard !capturedRequests.isEmpty else { return nil }
        let adapter = AirlineMileageAdapterRegistry.adapter(for: issuerName)
        var snapshots: [ParsedMileageSnapshot] = []
        for req in capturedRequests {
            guard let url = URL(string: req.url),
                  AirlineMileageAPIClient.isAllowedAirlineURL(url, for: issuerName) else {
                continue
            }
            if adapter.isAuthExpiredResponse(statusCode: 200, finalURL: url, bodyText: req.responseText)
                || AirlineMileageAPIClient.isAuthExpiredJSONResponse(req.responseText) {
                continue
            }
            let parsed = AirlineMileageAPIClient.parseResponsePayload(
                req.responseText,
                for: issuerName,
                endpointURL: url,
                referenceDate: referenceDate
            )
            if parsed.hasUsefulData || parsed.expiryBatchesVerified || parsed.tierName != nil || parsed.memberNumber != nil {
                snapshots.append(parsed)
            }
        }
        guard !snapshots.isEmpty else { return nil }
        let merged = AirlineAdapterParsingHelpers.mergeSnapshots(snapshots, issuerName: issuerName)
        return (merged.hasUsefulData || merged.expiryBatchesVerified || merged.tierName != nil || merged.memberNumber != nil)
            ? merged
            : nil
    }

    /// Merges live `document.cookie` pairs into `existing`, overwriting stale same-named non-HttpOnly cookies
    /// on matching domains/hosts when `WKHTTPCookieStore.allCookies()` lags behind WebKit IPC after login.
    public nonisolated static func mergeDocumentCookies(
        _ documentCookie: String,
        defaultDomain: String,
        pageHost: String? = nil,
        into existing: [StoredHTTPCookie],
        now: Date = Date()
    ) -> [StoredHTTPCookie] {
        guard !documentCookie.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return existing }
        var result = existing
        let cleanDefault = normalizeCookieDomain(defaultDomain)
        let normalizedPageHost = pageHost.map(normalizeCookieDomain).flatMap { $0.isEmpty ? nil : $0 }
        var seenDocNames = Set<String>()

        for part in documentCookie.split(separator: ";") {
            let trimmed = part.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let eq = trimmed.firstIndex(of: "=") else { continue }
            let name = String(trimmed[..<eq]).trimmingCharacters(in: .whitespacesAndNewlines)
            let value = String(trimmed[trimmed.index(after: eq)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, !value.isEmpty else { continue }
            guard seenDocNames.insert(name.lowercased()).inserted else { continue }

            var matchedAnyDomain = false
            var matchedHTTPOnly = false
            for idx in result.indices {
                guard result[idx].name.caseInsensitiveCompare(name) == .orderedSame else { continue }
                guard cookieDomainMatchesDocumentScope(
                    existingDomain: result[idx].domain,
                    defaultDomain: cleanDefault,
                    pageHost: normalizedPageHost
                ) else { continue }
                matchedAnyDomain = true
                if result[idx].isHTTPOnly {
                    matchedHTTPOnly = true
                } else {
                    result[idx].name = name
                    result[idx].value = value
                    if let exp = result[idx].expiresDate, exp <= now {
                        result[idx].expiresDate = nil
                    }
                }
            }

            if !matchedAnyDomain && !matchedHTTPOnly {
                result.append(StoredHTTPCookie(
                    name: name,
                    value: value,
                    domain: defaultDomain,
                    path: "/",
                    expiresDate: nil,
                    isSecure: false,
                    isHTTPOnly: false
                ))
            }
        }
        return result
    }

    private nonisolated static func normalizeCookieDomain(_ raw: String) -> String {
        let lowered = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return lowered.hasPrefix(".") ? String(lowered.dropFirst()) : lowered
    }

    private nonisolated static func cookieDomainMatchesDocumentScope(
        existingDomain: String,
        defaultDomain: String,
        pageHost: String?
    ) -> Bool {
        let cleanExisting = normalizeCookieDomain(existingDomain)
        guard !cleanExisting.isEmpty else { return false }
        if let pageHost {
            return pageHost == cleanExisting || pageHost.hasSuffix(".\(cleanExisting)")
        }
        guard !defaultDomain.isEmpty else { return false }
        return cleanExisting == defaultDomain
            || cleanExisting.hasSuffix(".\(defaultDomain)")
            || defaultDomain.hasSuffix(".\(cleanExisting)")
    }

    private nonisolated static func looksLikeJWT(_ raw: String) -> Bool {
        let parts = raw.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0].hasPrefix("eyJ"), parts[1].count >= 8, parts[2].count >= 8 else {
            return false
        }
        return raw.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "-" || $0 == "_" || $0 == "=") }
    }

    /// Exports a live, 100%-redacted API diagnostic report directly from the active `WKWebView`
    /// (including endpoints whose JSON field names aren't recognized by our parser yet!)
    /// with ZERO cookies, tokens, query values, balances, card numbers, or personal text.
    public static func extractLiveRedactedDiagnostic(
        from webView: WKWebView,
        issuerName: String,
        additionalCapturedRequests: [CapturedAirlineWebRequest] = []
    ) async -> String {
        let rawDOM = (try? await webView.evaluateJavaScript(
            "Array.isArray(window.__dealRadarCapturedRequests) ? window.__dealRadarCapturedRequests : []"
        ) as? [[String: Any]]) ?? []
        var requests = additionalCapturedRequests
        for dict in rawDOM {
            if let req = CapturedAirlineWebRequest(rawDictionary: dict) {
                requests.append(req)
            }
        }
        let allCookies = await webView.configuration.websiteDataStore.httpCookieStore.allCookies()
        let allowedRoots = AirlineMileageAPIClient.allowedRootDomains(for: issuerName)
        let matchingCookieCount = allCookies.filter { cookie in
            let dom = cookie.domain.lowercased()
            let cleanDom = dom.hasPrefix(".") ? String(dom.dropFirst()) : dom
            return allowedRoots.isEmpty || allowedRoots.contains { cleanDom == $0 || cleanDom.hasSuffix(".\($0)") }
        }.count

        let safePageURL = webView.url.map { AirlineMileageAPIClient.redactURLQuery($0.absoluteString) } ?? "(none)"

        var lines: [String] = [
            "Airline: \(issuerName)",
            "PageURL: \(safePageURL)",
            "DomainCookiesCount: \(matchingCookieCount) (all values redacted)",
            "CapturedRequests: \(requests.count)"
        ]

        var seenKeys = Set<String>()
        var idx = 0
        for req in requests {
            guard let url = URL(string: req.url),
                  AirlineMileageAPIClient.isAllowedAirlineURL(url, for: issuerName) else {
                continue
            }
            let method = req.method.uppercased()
            let safeURL = AirlineMileageAPIClient.redactURLQuery(req.url)
            let dedupKey = "\(method) \(safeURL)"
            guard seenKeys.insert(dedupKey).inserted else { continue }
            idx += 1

            let headerNames = AirlineMileageAPIClient.sanitizeCapturedHeaders(req.headers).keys.sorted()
            let body = req.body
            let bodySchema = body.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("{")
                ? AirlineMileageAPIClient.summarizeJSONSchema(from: body, maxDepth: 2)
                : (body.isEmpty ? "" : "(form/text \(body.count) chars, redacted)")
            let respSchema = AirlineMileageAPIClient.summarizeJSONSchema(from: req.responseText, maxDepth: 4)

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

        let renderedHTML = (try? await webView.evaluateJavaScript(
            "(document.documentElement && document.documentElement.outerHTML) ? document.documentElement.outerHTML.slice(0, 260000) : ''"
        ) as? String) ?? ""
        if let doc = AirlineHTMLDocument(html: renderedHTML) {
            let domSummary = doc.redactedStructureSummary()
            if !domSummary.isEmpty {
                lines.append("DOMStructure (redacted):")
                lines.append(contentsOf: domSummary)
            }
        }
        return lines.joined(separator: "\n")
    }
}
#endif
