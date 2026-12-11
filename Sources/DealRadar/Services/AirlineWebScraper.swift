import AppKit
import DealRadarCore
import Foundation
import WebKit

/// Payload captured from an authenticated airline portal page inside a local `WKWebView`.
public struct AirlineWebCapturePayload: Sendable {
    public let finalURL: String
    public let visibleText: String
    public let interceptedJSONBlobs: [String]
}

public enum AirlineSilentScrapeOutcome: Sendable {
    case captured(AirlineWebCapturePayload)
    case sessionExpired(reason: String)
    case failed(String)
}

/// Manages per-airline persistent `WKWebsiteDataStore` instances (cookies stay strictly local in WebKit,
/// zero passwords ever stored) and lightweight passive XHR/Fetch + DOM text extraction.
@MainActor
public enum AirlineWebScraper {
    private static let storeNamespace = UUID(uuidString: "A1B2C3D4-5E6F-4789-ABCD-0123456789EF")!
    private static let lastURLDefaultsPrefix = "com.dealradar.mileage.lastCapturedURL."

    /// Standard macOS Safari desktop User-Agent so airline WAFs and SPA portals serve full desktop views.
    public static let desktopSafariUserAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"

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
        // Never overwrite with a login / 404 redirect URL.
        if lowered.contains("login") || lowered.contains("signin") || lowered.contains("passport") || lowered.hasSuffix("/404") {
            return
        }
        UserDefaults.standard.set(url.absoluteString, forKey: key)
    }

    public static func clearLastCapturedURL(for accountID: UUID) {
        UserDefaults.standard.removeObject(forKey: lastURLDefaultsPrefix + accountID.uuidString)
    }

    public static func preferredTargetURL(for account: MileageAccount) -> URL? {
        lastCapturedURL(for: account.id) ?? account.preset?.mileagePageURL ?? account.preset?.portalURL
    }

    /// Returns a persistent, airline-isolated `WKWebsiteDataStore` so login cookies survive app restarts.
    public static func dataStore(for issuerName: String) -> WKWebsiteDataStore {
        let canonical = IssuerRegistry.matchKnownIssuer(rawIssuer: issuerName)?.canonicalName ?? issuerName
        let id = CampaignCalendar.deterministicCycleID(dealID: storeNamespace, periodKey: "wkstore-\(canonical)")
        return WKWebsiteDataStore(forIdentifier: id)
    }

    /// Clears persisted cookies and local storage for a single airline (e.g., to switch accounts).
    public static func clearSession(for issuerName: String) async {
        let store = dataStore(for: issuerName)
        let allTypes = WKWebsiteDataStore.allWebsiteDataTypes()
        await store.removeData(ofTypes: allTypes, modifiedSince: .distantPast)
    }

    /// Passive XHR/Fetch observer injected at document start to capture official mileage JSON responses
    /// without altering page behavior or bypassing authentication.
    public static let passiveCaptureUserScriptSource: String = """
    (function() {
      if (window.__dealRadarHooked) return;
      window.__dealRadarHooked = true;
      window.__dealRadarCapturedJSON = [];
      const MAX_ITEMS = 25;
      const MAX_CHARS = 120000;
      const HINT_RE = /(mile|point|score|balance|expire|overdue|invalid|member|ffp|integral|phoenix|eastern|skypearl|juneyao|asiamiles|account)/i;

      function recordCandidate(url, text) {
        try {
          if (!text || text.length > MAX_CHARS) return;
          const trimmed = text.trim();
          if (!(trimmed.startsWith('{') || trimmed.startsWith('['))) return;
          if (!HINT_RE.test(String(url || '')) && !HINT_RE.test(trimmed.slice(0, 2000))) return;
          window.__dealRadarCapturedJSON.push(trimmed);
          if (window.__dealRadarCapturedJSON.length > MAX_ITEMS) {
            window.__dealRadarCapturedJSON.shift();
          }
        } catch (e) {}
      }

      const origFetch = window.fetch;
      if (origFetch) {
        window.fetch = function() {
          const urlArg = arguments[0];
          const url = typeof urlArg === 'string' ? urlArg : (urlArg && urlArg.url) || '';
          return origFetch.apply(this, arguments).then(function(resp) {
            try {
              const ct = (resp.headers && resp.headers.get('content-type')) || '';
              if (ct.includes('json') || HINT_RE.test(url)) {
                resp.clone().text().then(function(txt) { recordCandidate(url, txt); }).catch(function() {});
              }
            } catch (e) {}
            return resp;
          });
        };
      }

      const origOpen = XMLHttpRequest.prototype.open;
      const origSend = XMLHttpRequest.prototype.send;
      XMLHttpRequest.prototype.open = function(method, url) {
        this.__dealRadarURL = url;
        return origOpen.apply(this, arguments);
      };
      XMLHttpRequest.prototype.send = function() {
        this.addEventListener('load', function() {
          try {
            if (this.responseType === '' || this.responseType === 'text') {
              recordCandidate(this.__dealRadarURL || this.responseURL || '', this.responseText);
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

    /// Reads visible page text plus any passively captured JSON API responses from a live `WKWebView`.
    public static func extractPayload(from webView: WKWebView) async -> AirlineWebCapturePayload {
        let finalURL = webView.url?.absoluteString ?? ""
        let visibleText = (try? await webView.evaluateJavaScript("document.body ? document.body.innerText : ''") as? String) ?? ""
        let jsonBlobs = (try? await webView.evaluateJavaScript("Array.isArray(window.__dealRadarCapturedJSON) ? window.__dealRadarCapturedJSON : []") as? [String]) ?? []
        return AirlineWebCapturePayload(
            finalURL: finalURL,
            visibleText: visibleText,
            interceptedJSONBlobs: jsonBlobs
        )
    }

    /// Attempts a quiet off-screen refresh using persisted local cookies.
    /// If redirected to a login screen or balance cannot be found, returns `.sessionExpired` without retrying.
    public static func silentRefresh(for account: MileageAccount, timeoutSeconds: Double = 18) async -> AirlineSilentScrapeOutcome {
        guard let targetURL = preferredTargetURL(for: account) else {
            return .failed("该航司尚未配置官网地址，请使用截图或手动校准")
        }
        let config = makeConfiguration(for: account.issuerName)
        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 1280, height: 900), configuration: config)
        webView.customUserAgent = desktopSafariUserAgent
        let runner = SilentNavigationRunner()
        webView.navigationDelegate = runner

        let loadSucceeded = await runner.load(url: targetURL, in: webView, timeoutSeconds: timeoutSeconds)
        guard loadSucceeded else {
            return .failed("加载 \(account.issuerName) 官网超时，请检查网络或打开登录窗手动刷新")
        }

        // Wait briefly for SPA/XHR mileage APIs to finish settling.
        try? await Task.sleep(for: .seconds(3))
        let payload = await extractPayload(from: webView)

        let loweredURL = payload.finalURL.lowercased()
        let looksLikeLoginURL = loweredURL.contains("login")
            || loweredURL.contains("signin")
            || loweredURL.contains("passport")
            || loweredURL.contains("sso")
            || loweredURL.contains("oauth")

        let quickParse = AirlineMileageSMSExtractor.parseTextSnapshot(
            payload.visibleText,
            interceptedJSONBlobs: payload.interceptedJSONBlobs,
            defaultIssuer: account.issuerName
        )

        if quickParse.hasUsefulData {
            return .captured(payload)
        }

        if looksLikeLoginURL
            || payload.visibleText.contains("扫码登录")
            || payload.visibleText.contains("短信验证码登录")
            || payload.visibleText.contains("会员登录")
            || payload.visibleText.contains("请登录") {
            return .sessionExpired(reason: "官网登录会话已过期，请点击「登录并抓取」重新扫码登录")
        }

        // Return captured payload anyway so AI fallback can inspect unstructured DOM text if present.
        if !payload.visibleText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !payload.interceptedJSONBlobs.isEmpty {
            return .captured(payload)
        }
        return .sessionExpired(reason: "未能读取到里程数据，可能需要重新登录官网")
    }
}

@MainActor
private final class SilentNavigationRunner: NSObject, WKNavigationDelegate {
    private var continuation: CheckedContinuation<Bool, Never>?
    private var timeoutTask: Task<Void, Never>?

    func load(url: URL, in webView: WKWebView, timeoutSeconds: Double) async -> Bool {
        await withCheckedContinuation { cont in
            self.continuation = cont
            self.timeoutTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(timeoutSeconds))
                self?.finish(false)
            }
            webView.load(URLRequest(url: url))
        }
    }

    private func finish(_ result: Bool) {
        timeoutTask?.cancel()
        timeoutTask = nil
        if let cont = continuation {
            continuation = nil
            cont.resume(returning: result)
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        finish(true)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled {
            return
        }
        finish(false)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled {
            return
        }
        finish(false)
    }
}
