import DealRadarCore
import DealRadarMacEngine
import Foundation
#if canImport(WebKit)
import WebKit
#endif

public enum AirlineSilentReauthOutcome: Sendable {
    case succeeded(credential: AirlineAuthSessionCredential, liveSnapshot: ParsedMileageSnapshot?)
    case needsInteractiveVerification(reason: String)
    case invalidCredentials(message: String)
    case timedOut
}

/// Runs an offscreen, non-activating `WKWebView` using the account's isolated `WKWebsiteDataStore`
/// to renew an expired airline web session automatically when saved Keychain login credentials exist.
/// Stops immediately on CAPTCHA, SMS 2FA, or invalid-password errors (never retrying wrong passwords).
@MainActor
public enum AirlineSilentReauthRunner {
    public static func attemptSilentLogin(
        issuerName: String,
        entitlementId: String,
        accountCredential: AirlineLoginAccountCredential,
        credentialStore: any AirlineCredentialStore,
        timeoutSeconds: TimeInterval = 18
    ) async -> AirlineSilentReauthOutcome {
        #if canImport(WebKit)
        let canonical = IssuerRegistry.canonicalName(for: issuerName)
        guard let preset = AirlineMileageCatalog.preset(for: canonical),
              let startURL = preset.mileagePageURL ?? preset.portalURL else {
            return .needsInteractiveVerification(reason: "\(canonical)暂无预设登录网址，请手动登录")
        }

        let handler = SilentDelegate(issuerName: canonical)
        let config = AirlineWebScraper.makeConfiguration(
            for: canonical,
            entitlementId: entitlementId,
            messageHandler: handler
        )
        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 1024, height: 700), configuration: config)
        webView.customUserAgent = AirlineWebScraper.desktopSafariUserAgent
        webView.navigationDelegate = handler

        defer {
            webView.stopLoading()
            webView.navigationDelegate = nil
            webView.configuration.userContentController.removeScriptMessageHandler(
                forName: AirlineWebScraper.captureMessageHandlerName
            )
        }

        webView.load(URLRequest(url: startURL))

        let deadline = Date().addingTimeInterval(max(6, timeoutSeconds))
        var state = AirlineSilentReauthState()

        while Date() < deadline {
            try? await Task.sleep(for: .milliseconds(450))
            if Task.isCancelled { return .timedOut }

            let currentURLString = webView.url?.absoluteString ?? ""
            let onLoginURL = isLoginOrAuthURL(currentURLString, canonicalIssuer: canonical)
            state.observeNavigation(currentURLString: currentURLString, onLoginURL: onLoginURL)

            // Check if authenticated data was captured or we transitioned off a login page back onto the portal.
            let preview = AirlineWebScraper.previewSnapshot(from: handler.capturedRequests, issuerName: canonical)
            let hasLiveData = AirlineSilentReauthState.hasAuthenticatedSnapshot(preview)

            if state.shouldExtractCandidate(
                currentURLString: currentURLString,
                onLoginURL: onLoginURL,
                isLoading: webView.isLoading,
                hasLivePreviewData: hasLiveData
            ) {
                // Allow sibling XHRs and DOM circles to finish rendering before snapshotting.
                try? await Task.sleep(for: .milliseconds(1100))
                if Task.isCancelled { return .timedOut }
                let (cred, _, liveSnapshot) = await AirlineWebScraper.extractCredential(
                    from: webView,
                    issuerName: canonical,
                    entitlementId: entitlementId,
                    additionalCapturedRequests: handler.capturedRequests,
                    credentialStore: credentialStore
                )
                switch state.evaluateExtracted(credential: cred, liveSnapshot: liveSnapshot) {
                case .acceptImmediately:
                    if let cred {
                        return .succeeded(credential: cred, liveSnapshot: liveSnapshot)
                    }
                case .verifyViaDirectAPI:
                    if let cred {
                        let remaining = deadline.timeIntervalSinceNow
                        guard remaining > 0 else { return .timedOut }
                        let (verifyOutcome, verifiedCred) = await AirlineMileageAPIClient.refreshDirectly(
                            credential: cred,
                            timeoutSeconds: max(3, min(8, remaining))
                        )
                        if case .success(let verifiedSnapshot, _, _) = verifyOutcome {
                            return .succeeded(credential: verifiedCred, liveSnapshot: verifiedSnapshot)
                        }
                        state.notePortalVerificationFailed()
                    }
                case .continuePolling:
                    break
                }
            }

            // Only inspect / autofill when the page has settled.
            guard !webView.isLoading else { continue }

            // Run `inspectPageStateScript` even before `hasSubmittedForm` so CAPTCHA overlays
            // and SMS-only prompts surface immediately; pre-submit `.error` states are deferred
            // inside `AirlineSilentReauthState` until autofill checks agreements and submits.
            let rawState = try? await webView.evaluateJavaScript(AirlineWebLoginAutomator.inspectPageStateScript) as? String
            switch state.evaluatePageState(
                AirlineWebLoginAutomator.parsePageState(rawState),
                canonicalIssuer: canonical
            ) {
            case .needsInteractiveVerification(let reason):
                return .needsInteractiveVerification(reason: reason)
            case .invalidCredentials(let msg):
                return .invalidCredentials(message: msg)
            case .continuePolling:
                break
            }

            if !state.hasSubmittedForm {
                let fillScript = AirlineWebLoginAutomator.makeAutoFillScript(
                    issuerName: canonical,
                    username: accountCredential.username,
                    password: accountCredential.password
                )
                let rawStep = try? await webView.evaluateJavaScript(fillScript) as? String
                switch state.evaluateAutoFillStep(
                    AirlineWebLoginAutomator.parseAutoFillStepResult(rawStep),
                    canonicalIssuer: canonical
                ) {
                case .needsInteractiveVerification(let reason):
                    return .needsInteractiveVerification(reason: reason)
                case .invalidCredentials(let msg):
                    return .invalidCredentials(message: msg)
                case .continuePolling:
                    break
                }
            }
        }

        return .timedOut
        #else
        return .needsInteractiveVerification(reason: "当前平台不支持后台 WebView 自动登录")
        #endif
    }

    private static func isLoginOrAuthURL(_ raw: String, canonicalIssuer: String) -> Bool {
        let lower = raw.lowercased()
        if lower.isEmpty
            || lower.contains("login")
            || lower.contains("signin")
            || lower.contains("sign-in")
            || lower.contains("passport")
            || lower.contains("oauth")
            || lower.contains("/sso")
            || lower.contains("sso.") {
            return true
        }
        if let url = URL(string: raw),
           AirlineMileageAdapterRegistry.adapter(for: canonicalIssuer).isAuthExpiredResponse(
               statusCode: 200,
               finalURL: url,
               bodyText: ""
           ) {
            return true
        }
        return false
    }

    #if canImport(WebKit)
    @MainActor
    private final class SilentDelegate: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        let issuerName: String
        var capturedRequests: [CapturedAirlineWebRequest] = []

        init(issuerName: String) {
            self.issuerName = issuerName
        }

        func userContentController(
            _ userContentController: WKUserContentController,
            didReceive message: WKScriptMessage
        ) {
            guard message.name == AirlineWebScraper.captureMessageHandlerName,
                  let dict = message.body as? [String: Any],
                  let req = CapturedAirlineWebRequest(rawDictionary: dict) else {
                return
            }
            capturedRequests.append(req)
            if capturedRequests.count > 80 {
                capturedRequests.removeFirst(capturedRequests.count - 80)
            }
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction
        ) async -> WKNavigationActionPolicy {
            let method = (navigationAction.request.httpMethod ?? "GET").uppercased()
            let isMainFrame = navigationAction.targetFrame?.isMainFrame ?? true
            if isMainFrame,
               method == "GET",
               let url = navigationAction.request.url,
               let upgradedURL = AirlineMileageAPIClient.upgradingHTTPToHTTPSIfAllowed(url, for: issuerName) {
                var upgradedRequest = navigationAction.request
                upgradedRequest.url = upgradedURL
                Task { @MainActor in
                    webView.load(upgradedRequest)
                }
                return .cancel
            }
            return .allow
        }
    }
    #endif
}
