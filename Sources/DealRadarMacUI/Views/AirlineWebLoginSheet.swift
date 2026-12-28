import DealRadarCore
import DealRadarMacEngine
import SwiftUI
#if canImport(AppKit)
import AppKit
#endif
#if canImport(WebKit)
import WebKit
#endif

/// Route payload identifying an airline `.pointsMilesAccount` entitlement to sign in or re-authenticate.
public struct AirlineLoginTarget: Identifiable, Hashable, Sendable {
    public let entitlementId: String
    public let issuerName: String
    public let accountTitle: String

    public var id: String { entitlementId }

    public init(entitlementId: String, issuerName: String, accountTitle: String) {
        self.entitlementId = entitlementId
        self.issuerName = issuerName
        self.accountTitle = accountTitle
    }
}

#if canImport(WebKit) && canImport(AppKit)

/// Native macOS interactive WebView sheet for signing into an airline portal, passively capturing
/// authenticated cookies/tokens/official JSON endpoints (across main frame and sub-iframes),
/// storing them in the Mac Keychain, and immediately verifying a direct API sync.
public struct AirlineWebLoginSheet: View {
    let store: WorkspaceStore
    let target: AirlineLoginTarget

    @Environment(\.dismiss) private var dismiss

    @State private var holder = AirlineWebViewHolder()
    @State private var addressText: String = ""
    @State private var isLoadingPage: Bool = false
    @State private var estimatedProgress: Double = 0
    @State private var canGoBack: Bool = false
    @State private var canGoForward: Bool = false
    @State private var capturedRequests: [CapturedAirlineWebRequest] = []
    @State private var livePreview: ParsedMileageSnapshot?
    @State private var isExtracting: Bool = false
    @State private var statusMessage: String?
    @State private var isErrorStatus: Bool = false
    @State private var initialURL: URL?
    @State private var hasLoadedInitialURL: Bool = false

    public init(store: WorkspaceStore, target: AirlineLoginTarget) {
        self.store = store
        self.target = target
    }

    private var canonicalIssuer: String {
        IssuerRegistry.canonicalName(for: target.issuerName)
    }

    private var preset: AirlineMileageProgramPreset? {
        AirlineMileageCatalog.preset(for: canonicalIssuer)
    }

    public var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider().overlay(DRColor.line)
            browserToolbar
            if isLoadingPage {
                ProgressView(value: min(max(estimatedProgress, 0.08), 1.0))
                    .progressViewStyle(.linear)
                    .tint(DRColor.accent)
                    .frame(height: 2)
            } else {
                Rectangle().fill(DRColor.line).frame(height: 1)
            }

            AirlineLoginWebView(
                issuerName: canonicalIssuer,
                entitlementId: target.entitlementId,
                holder: holder,
                initialURL: initialURL,
                onURLChanged: { url in
                    addressText = url?.absoluteString ?? ""
                    if let url, let uuid = UUID(uuidString: target.entitlementId) {
                        AirlineWebScraper.saveLastCapturedURL(url, for: uuid)
                    }
                },
                onNavigationStateChanged: { loading, progress, back, forward in
                    isLoadingPage = loading
                    estimatedProgress = progress
                    canGoBack = back
                    canGoForward = forward
                },
                onCapturedRequest: { req in
                    appendCapturedRequest(req)
                },
                onNavigationError: { message in
                    statusMessage = "页面加载失败：\(message)"
                    isErrorStatus = true
                }
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider().overlay(DRColor.line)
            footerBar
        }
        .frame(width: 940, height: 680)
        .drOpaqueSheetSurface()
        .task {
            guard !hasLoadedInitialURL else { return }
            hasLoadedInitialURL = true
            let credStore = store.runtime?.airlineCredentialStore ?? SystemAirlineKeychainStore()
            let preferred = await AirlineWebScraper.preferredTargetURL(
                for: canonicalIssuer,
                entitlementId: target.entitlementId,
                credentialStore: credStore
            )
            initialURL = preferred
            if let preferred {
                addressText = preferred.absoluteString
                if let webView = holder.webView, webView.url == nil {
                    webView.load(URLRequest(url: preferred))
                }
            } else {
                statusMessage = "该航司暂无预设网址，请在上方地址栏输入官网 https:// 地址并回车打开。"
                isErrorStatus = false
            }
        }
    }

    // MARK: - Header & Browser Controls

    private var headerBar: some View {
        HStack(spacing: 12) {
            IssuerMarkView(issuer: canonicalIssuer, size: 34, cornerRadius: 9)

            VStack(alignment: .leading, spacing: 2) {
                Text("\(canonicalIssuer) · 官网登录")
                    .font(DRFont.toolbarTitle)
                    .foregroundStyle(DRColor.ink)
                    .lineLimit(1)
                Text("登录后打开里程 / 积分明细页，再点击右下角「提取并同步」；登录态仅保存在本机钥匙串。")
                    .font(DRFont.footnote)
                    .foregroundStyle(DRColor.dim)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            captureStatusPill
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
    }

    @ViewBuilder
    private var captureStatusPill: some View {
        if let preview = livePreview, preview.hasUsefulData {
            let label = preview.summaryNote.isEmpty ? "已检测到里程数据" : "已检测 · \(preview.summaryNote)"
            SemanticTag(label, tone: .positive)
        } else if !capturedRequests.isEmpty {
            SemanticTag("已捕获 \(capturedRequests.count) 个接口", tone: .neutral)
        } else {
            SemanticTag("等待登录", tone: .neutral)
        }
    }

    private var browserToolbar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 4) {
                Button {
                    holder.webView?.goBack()
                } label: {
                    Image(systemName: "chevron.left")
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.drCompactNeutral)
                .disabled(!canGoBack)
                .help("后退")

                Button {
                    holder.webView?.goForward()
                } label: {
                    Image(systemName: "chevron.right")
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.drCompactNeutral)
                .disabled(!canGoForward)
                .help("前进")

                Button {
                    if isLoadingPage {
                        holder.webView?.stopLoading()
                    } else {
                        holder.webView?.reload()
                    }
                } label: {
                    Image(systemName: isLoadingPage ? "xmark" : "arrow.clockwise")
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.drCompactNeutral)
                .help(isLoadingPage ? "停止加载" : "刷新页面")
            }

            TextField("https://", text: $addressText)
                .textFieldStyle(.roundedBorder)
                .font(DRFont.footnote.monospacedDigit())
                .onSubmit {
                    navigateToAddressBar()
                }

            if let mileageURL = preset?.mileagePageURL {
                Button("里程页") {
                    loadURL(mileageURL)
                }
                .buttonStyle(.drCompactNeutral)
                .help("跳转到\(canonicalIssuer)里程 / 积分页面")
            }

            Menu {
                if let portalURL = preset?.portalURL {
                    Button("打开官网首页") {
                        loadURL(portalURL)
                    }
                }
                Button("复制脱敏接口诊断") {
                    Task { await copyRedactedDiagnostic() }
                }
                Divider()
                Button("清除本地登录态并重登", role: .destructive) {
                    Task { await resetSessionAndReload() }
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 14, weight: .medium))
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("更多登录工具")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(DRColor.page.opacity(0.6))
    }

    private var footerBar: some View {
        HStack(spacing: 12) {
            if let statusMessage {
                HStack(spacing: 6) {
                    Image(systemName: isErrorStatus ? "exclamationmark.triangle.fill" : "info.circle")
                        .font(DRFont.footnote)
                        .foregroundStyle(isErrorStatus ? DRColor.danger : DRColor.dim)
                    Text(statusMessage)
                        .font(DRFont.footnote)
                        .foregroundStyle(isErrorStatus ? DRColor.danger : DRColor.dim)
                        .lineLimit(2)
                }
            } else if let tip = preset?.keepAliveTip {
                Text(tip)
                    .font(DRFont.caption)
                    .foregroundStyle(DRColor.dim)
                    .lineLimit(2)
            }

            Spacer(minLength: 8)

            Button("取消") {
                dismiss()
            }
            .buttonStyle(.drNeutral)
            .keyboardShortcut(.cancelAction)
            .disabled(isExtracting)

            Button {
                Task { await extractAndSync() }
            } label: {
                HStack(spacing: 6) {
                    if isExtracting {
                        ProgressView()
                            .controlSize(.small)
                    }
                    Text(isExtracting ? "同步中…" : "提取并同步")
                }
            }
            .buttonStyle(.drPrimary)
            .disabled(isExtracting)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
    }

    // MARK: - Actions

    private func navigateToAddressBar() {
        var raw = addressText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return }
        if !raw.lowercased().hasPrefix("https://") && !raw.lowercased().hasPrefix("http://") {
            raw = "https://" + raw
        }
        guard let url = URL(string: raw), url.scheme?.lowercased() == "https", url.host != nil else {
            statusMessage = "请输入有效的 https:// 航司官网地址。"
            isErrorStatus = true
            return
        }
        loadURL(url)
    }

    private func loadURL(_ url: URL) {
        statusMessage = nil
        isErrorStatus = false
        addressText = url.absoluteString
        holder.webView?.load(URLRequest(url: url))
    }

    private func appendCapturedRequest(_ req: CapturedAirlineWebRequest) {
        capturedRequests.append(req)
        if capturedRequests.count > 100 {
            capturedRequests.removeFirst(capturedRequests.count - 100)
        }
        if let updatedPreview = AirlineWebScraper.previewSnapshot(from: capturedRequests, issuerName: canonicalIssuer) {
            livePreview = updatedPreview
            if isErrorStatus {
                statusMessage = nil
                isErrorStatus = false
            }
        }
    }

    private func extractAndSync() async {
        guard let webView = holder.webView else {
            statusMessage = "登录视图尚未就绪，请稍后重试。"
            isErrorStatus = true
            return
        }
        isExtracting = true
        isErrorStatus = false
        statusMessage = "正在提取本机登录态并直连核验…"
        defer { isExtracting = false }

        let credStore = store.runtime?.airlineCredentialStore ?? SystemAirlineKeychainStore()
        let (cred, rawCount, liveSnapshot) = await AirlineWebScraper.extractCredential(
            from: webView,
            issuerName: canonicalIssuer,
            entitlementId: target.entitlementId,
            additionalCapturedRequests: capturedRequests,
            credentialStore: credStore
        )

        guard let cred else {
            statusMessage = "尚未检测到\(canonicalIssuer)的登录 Cookie 或 Token，请确认已完成登录后重试。"
            isErrorStatus = true
            return
        }

        guard cred.hasDirectAPIEndpoints else {
            statusMessage = "已读取到 Cookie，但尚未捕获里程接口（共截获 \(rawCount) 条请求）；请点上方「里程页」打开积分/里程详情后再点「提取并同步」。"
            isErrorStatus = true
            return
        }

        let outcome = await store.saveAirlineCredentialAndRefresh(
            cred,
            fallbackSnapshot: liveSnapshot,
            entitlementId: target.entitlementId
        )

        switch outcome {
        case .success:
            dismiss()
        case .tokenExpired(let reason), .needsWebLogin(let reason):
            statusMessage = "\(reason)。请确认已在页面进入个人里程页并看到余额后再试。"
            isErrorStatus = true
        case .failed(let message):
            statusMessage = message
            isErrorStatus = true
        }
    }

    private func copyRedactedDiagnostic() async {
        guard let webView = holder.webView else { return }
        let report = await AirlineWebScraper.extractLiveRedactedDiagnostic(
            from: webView,
            issuerName: canonicalIssuer,
            additionalCapturedRequests: capturedRequests
        )
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(report, forType: .string)
        statusMessage = "已复制脱敏接口诊断（不含任何 Cookie、Token 或个人信息）。"
        isErrorStatus = false
    }

    private func resetSessionAndReload() async {
        capturedRequests.removeAll()
        livePreview = nil
        await store.clearAirlineSession(entitlementId: target.entitlementId, issuerName: canonicalIssuer)
        statusMessage = "已清除该账户的本地 Cookie 与钥匙串凭证，请重新登录。"
        isErrorStatus = false
        if let targetURL = preset?.portalURL ?? preset?.mileagePageURL {
            loadURL(targetURL)
        }
    }
}

// MARK: - NSViewRepresentable WKWebView Wrapper

@MainActor
private final class AirlineWebViewHolder {
    weak var webView: WKWebView?
}

/// Breaks the strong reference cycle between `WKUserContentController` and `Coordinator`.
private final class WeakAirlineScriptMessageHandler: NSObject, WKScriptMessageHandler {
    private weak var target: (any WKScriptMessageHandler)?

    init(target: any WKScriptMessageHandler) {
        self.target = target
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(userContentController, didReceive: message)
    }
}

private struct AirlineLoginWebView: NSViewRepresentable {
    let issuerName: String
    let entitlementId: String
    let holder: AirlineWebViewHolder
    let initialURL: URL?
    let onURLChanged: (URL?) -> Void
    let onNavigationStateChanged: (Bool, Double, Bool, Bool) -> Void
    let onCapturedRequest: (CapturedAirlineWebRequest) -> Void
    let onNavigationError: (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(
            onURLChanged: onURLChanged,
            onNavigationStateChanged: onNavigationStateChanged,
            onCapturedRequest: onCapturedRequest,
            onNavigationError: onNavigationError
        )
    }

    func makeNSView(context: Context) -> WKWebView {
        let weakProxy = WeakAirlineScriptMessageHandler(target: context.coordinator)
        let config = AirlineWebScraper.makeConfiguration(
            for: issuerName,
            entitlementId: entitlementId,
            messageHandler: weakProxy
        )
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.customUserAgent = AirlineWebScraper.desktopSafariUserAgent
        webView.allowsBackForwardNavigationGestures = true
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        holder.webView = webView
        context.coordinator.observe(webView)
        if let initialURL {
            webView.load(URLRequest(url: initialURL))
        }
        return webView
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {
        if nsView.url == nil, !nsView.isLoading, let initialURL {
            nsView.load(URLRequest(url: initialURL))
        }
    }

    static func dismantleNSView(_ nsView: WKWebView, coordinator: Coordinator) {
        coordinator.stopObserving()
        nsView.configuration.userContentController.removeScriptMessageHandler(
            forName: AirlineWebScraper.captureMessageHandlerName
        )
        nsView.navigationDelegate = nil
        nsView.uiDelegate = nil
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
        private let onURLChanged: (URL?) -> Void
        private let onNavigationStateChanged: (Bool, Double, Bool, Bool) -> Void
        private let onCapturedRequest: (CapturedAirlineWebRequest) -> Void
        private let onNavigationError: (String) -> Void
        private var observations: [NSKeyValueObservation] = []

        init(
            onURLChanged: @escaping (URL?) -> Void,
            onNavigationStateChanged: @escaping (Bool, Double, Bool, Bool) -> Void,
            onCapturedRequest: @escaping (CapturedAirlineWebRequest) -> Void,
            onNavigationError: @escaping (String) -> Void
        ) {
            self.onURLChanged = onURLChanged
            self.onNavigationStateChanged = onNavigationStateChanged
            self.onCapturedRequest = onCapturedRequest
            self.onNavigationError = onNavigationError
        }

        private func syncNavigationState(from view: WKWebView) {
            onNavigationStateChanged(
                view.isLoading,
                view.estimatedProgress,
                view.canGoBack,
                view.canGoForward
            )
        }

        func observe(_ webView: WKWebView) {
            stopObserving()
            observations = [
                webView.observe(\.isLoading, options: [.new]) { [weak self] view, _ in
                    Task { @MainActor in self?.syncNavigationState(from: view) }
                },
                webView.observe(\.estimatedProgress, options: [.new]) { [weak self] view, _ in
                    Task { @MainActor in self?.syncNavigationState(from: view) }
                },
                webView.observe(\.canGoBack, options: [.new]) { [weak self] view, _ in
                    Task { @MainActor in self?.syncNavigationState(from: view) }
                },
                webView.observe(\.canGoForward, options: [.new]) { [weak self] view, _ in
                    Task { @MainActor in self?.syncNavigationState(from: view) }
                },
                webView.observe(\.url, options: [.new]) { [weak self] view, _ in
                    Task { @MainActor in self?.onURLChanged(view.url) }
                },
            ]
        }

        func stopObserving() {
            observations.forEach { $0.invalidate() }
            observations.removeAll()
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
            onCapturedRequest(req)
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            onURLChanged(webView.url)
            onNavigationStateChanged(false, 1.0, webView.canGoBack, webView.canGoForward)
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            let nsError = error as NSError
            if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled { return }
            onNavigationStateChanged(false, 0, webView.canGoBack, webView.canGoForward)
            onNavigationError(error.localizedDescription)
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            let nsError = error as NSError
            if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled { return }
            onNavigationStateChanged(false, 0, webView.canGoBack, webView.canGoForward)
            onNavigationError(error.localizedDescription)
        }

        func webView(
            _ webView: WKWebView,
            createWebViewWith configuration: WKWebViewConfiguration,
            for navigationAction: WKNavigationAction,
            windowFeatures: WKWindowFeatures
        ) -> WKWebView? {
            if navigationAction.targetFrame == nil {
                webView.load(navigationAction.request)
            }
            return nil
        }

        func webView(
            _ webView: WKWebView,
            runJavaScriptAlertPanelWithMessage message: String,
            initiatedByFrame frame: WKFrameInfo
        ) async {
            let alert = NSAlert()
            alert.messageText = message
            alert.addButton(withTitle: "确定")
            alert.runModal()
        }

        func webView(
            _ webView: WKWebView,
            runJavaScriptConfirmPanelWithMessage message: String,
            initiatedByFrame frame: WKFrameInfo
        ) async -> Bool {
            let alert = NSAlert()
            alert.messageText = message
            alert.addButton(withTitle: "确定")
            alert.addButton(withTitle: "取消")
            return alert.runModal() == .alertFirstButtonReturn
        }
    }
}

#else

public struct AirlineWebLoginSheet: View {
    let store: WorkspaceStore
    let target: AirlineLoginTarget
    @Environment(\.dismiss) private var dismiss

    public init(store: WorkspaceStore, target: AirlineLoginTarget) {
        self.store = store
        self.target = target
    }

    public var body: some View {
        VStack(spacing: 16) {
            Text("当前平台不支持内置 WebView 航司登录")
                .font(DRFont.bodyStrong)
            Button("关闭") { dismiss() }
                .buttonStyle(.drPrimary)
        }
        .padding(24)
        .frame(width: 420, height: 180)
    }
}

#endif
