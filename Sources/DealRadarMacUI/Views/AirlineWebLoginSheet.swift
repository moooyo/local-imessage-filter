import DealRadarCore
import DealRadarMacEngine
import SwiftUI
#if canImport(AppKit)
import AppKit
#endif
#if canImport(WebKit)
import WebKit
#endif

/// Route payload identifying an airline login flow — either re-authenticating an existing
/// `.pointsMilesAccount` or onboarding a brand-new airline membership via official website login (Decision D3).
public struct AirlineLoginTarget: Identifiable, Hashable, Sendable {
    public enum Mode: Hashable, Sendable {
        case existing(entitlementId: String, accountTitle: String)
        case onboarding(draftEntitlementId: String, existingHoldingId: String?)
    }

    public let issuerName: String
    public let mode: Mode

    public var entitlementId: String {
        switch mode {
        case .existing(let entitlementId, _): return entitlementId
        case .onboarding(let draftEntitlementId, _): return draftEntitlementId
        }
    }

    public var isOnboarding: Bool {
        if case .onboarding = mode { return true }
        return false
    }

    public var existingHoldingId: String? {
        if case .onboarding(_, let holdingId) = mode { return holdingId }
        return nil
    }

    public var accountTitle: String {
        switch mode {
        case .existing(_, let title): return title
        case .onboarding:
            return AirlineMileageCatalog.preset(for: issuerName)?.programName ?? issuerName
        }
    }

    public var id: String { entitlementId }

    public init(entitlementId: String, issuerName: String, accountTitle: String) {
        self.issuerName = issuerName
        self.mode = .existing(entitlementId: entitlementId, accountTitle: accountTitle)
    }

    public static func existing(
        entitlementId: String,
        issuerName: String,
        accountTitle: String
    ) -> AirlineLoginTarget {
        AirlineLoginTarget(entitlementId: entitlementId, issuerName: issuerName, accountTitle: accountTitle)
    }

    public static func onboarding(
        issuerName: String,
        existingHoldingId: String? = nil,
        draftEntitlementId: String = UUID().uuidString
    ) -> AirlineLoginTarget {
        AirlineLoginTarget(
            issuerName: issuerName,
            mode: .onboarding(draftEntitlementId: draftEntitlementId, existingHoldingId: existingHoldingId)
        )
    }

    private init(issuerName: String, mode: Mode) {
        self.issuerName = issuerName
        self.mode = mode
    }
}

#if canImport(WebKit) && canImport(AppKit)

/// Native macOS interactive WebView sheet for signing into an airline portal, passively capturing
/// authenticated cookies/tokens/official JSON endpoints (across main frame and sub-iframes),
/// previewing recognized member data, storing credentials in the Mac Keychain, and verifying direct API sync.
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
    @State private var sawLoginPage: Bool = false
    @State private var isExtracting: Bool = false
    @State private var didCompleteOnboarding: Bool = false
    @State private var didDismissAfterSuccess: Bool = false
    @State private var autoSaveTask: Task<Void, Never>?
    @State private var lastAutoSaveAttemptURL: String?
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

    private var hasCapturedMileage: Bool {
        guard let preview = livePreview else { return false }
        return preview.hasUsefulData || preview.expiryBatchesVerified
    }

    private func isLoginOrAuthURL(_ raw: String) -> Bool {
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

    private var hasDetectedLogin: Bool {
        if hasCapturedMileage { return true }
        return sawLoginPage && !isLoginOrAuthURL(addressText)
    }

    private var isAlreadyOnMileagePage: Bool {
        guard let mileageURL = preset?.mileagePageURL,
              let current = URL(string: addressText) else { return false }
        let curPath = current.path.lowercased()
        let targetPath = mileageURL.path.lowercased()
        return !targetPath.isEmpty && targetPath != "/" && curPath.contains(targetPath)
    }

    public var body: some View {
        VStack(spacing: 0) {
            headerBar
                .fixedSize(horizontal: false, vertical: true)
                .layoutPriority(1)
            Divider().overlay(DRColor.line)
            browserToolbar
                .fixedSize(horizontal: false, vertical: true)
                .layoutPriority(1)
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
                    let raw = url?.absoluteString ?? ""
                    addressText = raw
                    if !raw.isEmpty, isLoginOrAuthURL(raw) {
                        sawLoginPage = true
                    }
                    if !target.isOnboarding, let url, let uuid = UUID(uuidString: target.entitlementId) {
                        AirlineWebScraper.saveLastCapturedURL(url, for: uuid)
                    }
                },
                onPageFinished: { url in
                    scheduleAutoSaveIfReady(triggerURL: url?.absoluteString, fromCapturedData: false)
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
            .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
            .layoutPriority(0)

            if let preview = livePreview,
               preview.hasUsefulData || preview.expiryBatchesVerified || preview.memberNumber != nil {
                Divider().overlay(DRColor.good.opacity(0.28))
                livePreviewBanner(preview)
                    .fixedSize(horizontal: false, vertical: true)
                    .layoutPriority(1)
            }

            Divider().overlay(DRColor.line)
            footerBar
                .fixedSize(horizontal: false, vertical: true)
                .layoutPriority(1)
        }
        .frame(minWidth: 760, idealWidth: 900, maxWidth: 940, minHeight: 500, idealHeight: 600, maxHeight: 640)
        .drOpaqueSheetSurface()
        .task {
            guard !hasLoadedInitialURL else { return }
            hasLoadedInitialURL = true
            let preferred: URL?
            if target.isOnboarding {
                preferred = preset?.mileagePageURL ?? preset?.portalURL
            } else {
                let credStore = store.runtime?.airlineCredentialStore ?? SystemAirlineKeychainStore()
                preferred = await AirlineWebScraper.preferredTargetURL(
                    for: canonicalIssuer,
                    entitlementId: target.entitlementId,
                    credentialStore: credStore
                )
            }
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
        .onDisappear {
            autoSaveTask?.cancel()
            autoSaveTask = nil
            guard target.isOnboarding && !didCompleteOnboarding else { return }
            let issuer = canonicalIssuer
            let draftId = target.entitlementId
            let credStore = store.runtime?.airlineCredentialStore ?? SystemAirlineKeychainStore()
            Task { @MainActor in
                await AirlineWebScraper.clearSession(
                    for: issuer,
                    entitlementId: draftId,
                    credentialStore: credStore
                )
            }
        }
    }

    // MARK: - Header, 2-Step Guide & Browser Controls

    private var headerBar: some View {
        HStack(spacing: 12) {
            IssuerMarkView(issuer: canonicalIssuer, size: 34, cornerRadius: 9)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(target.isOnboarding ? "连接\(canonicalIssuer) · 官网登录" : "\(canonicalIssuer) · 重新登录")
                        .font(DRFont.toolbarTitle)
                        .foregroundStyle(DRColor.ink)
                        .lineLimit(1)
                    if let prog = preset?.programName {
                        Text(prog)
                            .font(DRFont.captionStrong)
                            .foregroundStyle(DRColor.dim)
                    }
                }
                Text(target.isOnboarding
                     ? "完成官网登录后自动保存本机登录态并关闭，后续在后台直连同步余额、定级里程、航段与到期明细。"
                     : "重新登录后自动更新本机钥匙串登录态并在后台刷新；如需切换账号可点右侧菜单清除登录态。")
                    .font(DRFont.footnote)
                    .foregroundStyle(DRColor.dim)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            stepperBadges
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
    }

    private var stepperBadges: some View {
        HStack(spacing: 6) {
            stepChip(
                number: "1",
                title: "登录官网",
                isDone: hasDetectedLogin,
                isActive: !hasDetectedLogin
            )
            Image(systemName: "chevron.right")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(DRColor.dim.opacity(0.6))
            stepChip(
                number: "2",
                title: "捕获里程与到期",
                isDone: hasCapturedMileage,
                isActive: hasDetectedLogin && !hasCapturedMileage
            )
            if hasDetectedLogin && !hasCapturedMileage,
               let mileageURL = preset?.mileagePageURL,
               !isAlreadyOnMileagePage {
                Button("前往里程页") {
                    loadURL(mileageURL)
                }
                .buttonStyle(.drCompactPrimary)
                .padding(.leading, 4)
            }
        }
    }

    private func stepChip(number: String, title: String, isDone: Bool, isActive: Bool) -> some View {
        HStack(spacing: 4) {
            if isDone {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 11, weight: .semibold))
            } else {
                Text(number)
                    .font(.system(size: 10, weight: .bold))
                    .frame(width: 14, height: 14)
                    .background(
                        (isActive ? DRColor.accent : DRColor.dim).opacity(0.18),
                        in: Circle()
                    )
            }
            Text(title)
                .font(DRFont.captionStrong)
        }
        .foregroundStyle(isDone ? DRColor.good : (isActive ? DRColor.accent : DRColor.dim))
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(
            (isDone ? DRColor.good : (isActive ? DRColor.accent : DRColor.dim)).opacity(0.10),
            in: Capsule()
        )
    }

    private func livePreviewBanner(_ preview: ParsedMileageSnapshot) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(DRColor.good)

            VStack(alignment: .leading, spacing: 2) {
                Text("已识别官方账户数据")
                    .font(DRFont.footnoteStrong)
                    .foregroundStyle(DRColor.good)
                Text(formattedLivePreviewSummary(preview))
                    .font(DRFont.footnote)
                    .foregroundStyle(DRColor.ink)
                    .monospacedDigit()
                    .lineLimit(2)
            }

            Spacer(minLength: 8)

            if !preview.expiryBatchesVerified && preview.expiringBatches.isEmpty,
               let mileageURL = preset?.mileagePageURL,
               !isAlreadyOnMileagePage {
                Button("补抓到期明细") {
                    loadURL(mileageURL)
                }
                .buttonStyle(.drCompactNeutral)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .background(DRColor.good.opacity(0.08))
    }

    private func formattedLivePreviewSummary(_ preview: ParsedMileageSnapshot) -> String {
        var parts: [String] = []
        if let prog = preview.programName?.trimmingCharacters(in: .whitespacesAndNewlines), !prog.isEmpty {
            parts.append(prog)
        } else if let prog = preset?.programName {
            parts.append(prog)
        }
        if let tier = preview.tierName?.trimmingCharacters(in: .whitespacesAndNewlines), !tier.isEmpty {
            parts.append(tier)
        }
        if let num = preview.memberNumber?.trimmingCharacters(in: .whitespacesAndNewlines), !num.isEmpty {
            parts.append(num)
        }
        if let bal = preview.availableBalance {
            let unit = preset?.unitLabel ?? "里程"
            let formatted = Int(bal.rounded()).formatted(.number.grouping(.automatic))
            parts.append("可用 \(formatted) \(unit)")
        }
        if let qm = preview.qualifyingMiles {
            let formatted = Int(qm.rounded()).formatted(.number.grouping(.automatic))
            parts.append("定级 \(formatted) 公里")
        }
        if let qs = preview.qualifyingSegments {
            let segStr = abs(qs.rounded() - qs) < 0.05 ? "\(Int(qs.rounded()))" : String(format: "%.1f", qs)
            parts.append("\(segStr) 航段")
        }
        if !preview.expiringBatches.isEmpty {
            parts.append("含 \(preview.expiringBatches.count) 笔到期批次")
        } else if preview.expiryBatchesVerified {
            parts.append("官网已核验无近期到期")
        }
        return parts.isEmpty ? preview.summaryNote : parts.joined(separator: " · ")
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
                Task { await extractAndSync(automatic: false) }
            } label: {
                HStack(spacing: 6) {
                    if isExtracting {
                        ProgressView()
                            .controlSize(.small)
                    }
                    Text(primaryActionLabel)
                }
            }
            .buttonStyle(.drPrimary)
            .disabled(isExtracting)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
    }

    private var primaryActionLabel: String {
        if isExtracting { return "正在保存登录态…" }
        return target.isOnboarding ? "保存登录态并后台同步" : "保存会话并刷新"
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
            if updatedPreview.hasUsefulData || updatedPreview.memberNumber != nil {
                scheduleAutoSaveIfReady(triggerURL: holder.webView?.url?.absoluteString ?? addressText, fromCapturedData: true)
            }
        }
    }

    private func scheduleAutoSaveIfReady(triggerURL: String?, fromCapturedData: Bool) {
        guard !didDismissAfterSuccess, !isExtracting else { return }
        let raw = triggerURL ?? addressText
        guard !raw.isEmpty, !isLoginOrAuthURL(raw) else { return }

        // For existing-account re-login, only auto-complete after the user actually passed through a login page
        // so opening the sheet on a still-valid session lets them clear/switch accounts calmly.
        if !target.isOnboarding && !sawLoginPage {
            return
        }
        if !fromCapturedData {
            guard sawLoginPage else { return }
            guard lastAutoSaveAttemptURL != raw else { return }
            lastAutoSaveAttemptURL = raw
        }

        autoSaveTask?.cancel()
        autoSaveTask = Task { @MainActor in
            let settleMs: UInt64 = fromCapturedData ? 1200 : 1200
            try? await Task.sleep(for: .milliseconds(settleMs))
            guard !Task.isCancelled, !didDismissAfterSuccess, !isExtracting else { return }
            await extractAndSync(automatic: true)
        }
    }

    private func extractAndSync(automatic: Bool) async {
        guard !isExtracting, !didDismissAfterSuccess else { return }
        guard let webView = holder.webView else {
            if !automatic {
                statusMessage = "登录视图尚未就绪，请稍后重试。"
                isErrorStatus = true
            }
            return
        }
        autoSaveTask?.cancel()
        autoSaveTask = nil
        isExtracting = true
        isErrorStatus = false
        statusMessage = automatic
            ? "已检测到登录成功，正在保存本机登录态并启动后台同步…"
            : "正在保存本机登录态并直连同步…"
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
            if automatic {
                statusMessage = nil
            } else {
                statusMessage = "尚未检测到\(canonicalIssuer)的登录 Cookie 或 Token，请确认已完成登录后重试。"
                isErrorStatus = true
            }
            return
        }

        guard cred.hasDirectAPIEndpoints else {
            if automatic {
                statusMessage = "已检测到登录态，请点上方「里程页」打开积分/里程页面完成接口学习。"
                isErrorStatus = false
            } else {
                statusMessage = "已读取到 Cookie，但尚未捕获里程接口（共截获 \(rawCount) 条请求）；请点上方「里程页」打开积分/里程详情后再试。"
                isErrorStatus = true
            }
            return
        }

        let outcome: AirlineDirectAPIRefreshOutcome
        if target.isOnboarding {
            let result = await store.completeAirlineOnboardingLogin(
                cred,
                fallbackSnapshot: liveSnapshot,
                issuerName: canonicalIssuer,
                draftEntitlementId: target.entitlementId,
                existingHoldingId: target.existingHoldingId,
                deferBackgroundRefresh: true
            )
            outcome = result.outcome
            if result.entitlementId != nil {
                didCompleteOnboarding = true
            }
        } else {
            outcome = await store.saveAirlineCredentialAndRefresh(
                cred,
                fallbackSnapshot: liveSnapshot,
                entitlementId: target.entitlementId,
                deferBackgroundRefresh: true
            )
        }

        switch outcome {
        case .success:
            didDismissAfterSuccess = true
            if let url = webView.url, let uuid = UUID(uuidString: target.entitlementId) {
                AirlineWebScraper.saveLastCapturedURL(url, for: uuid)
            }
            dismiss()
        case .tokenExpired(let reason), .needsWebLogin(let reason):
            if automatic {
                statusMessage = nil
            } else {
                statusMessage = "\(reason)。请确认已完成登录或在页面进入个人里程页后再试。"
                isErrorStatus = true
            }
        case .failed(let message):
            if automatic {
                statusMessage = nil
            } else {
                statusMessage = message
                isErrorStatus = true
            }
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
        autoSaveTask?.cancel()
        autoSaveTask = nil
        lastAutoSaveAttemptURL = nil
        capturedRequests.removeAll()
        livePreview = nil
        sawLoginPage = false
        await store.clearAirlineSession(entitlementId: target.entitlementId, issuerName: canonicalIssuer)
        statusMessage = "已清除该账户的本地 Cookie 与钥匙串凭证，请重新登录。"
        isErrorStatus = false
        if let targetURL = preset?.mileagePageURL ?? preset?.portalURL {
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
    let onPageFinished: (URL?) -> Void
    let onNavigationStateChanged: (Bool, Double, Bool, Bool) -> Void
    let onCapturedRequest: (CapturedAirlineWebRequest) -> Void
    let onNavigationError: (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(
            issuerName: issuerName,
            onURLChanged: onURLChanged,
            onPageFinished: onPageFinished,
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
        webView.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        webView.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        webView.setContentHuggingPriority(.defaultLow, for: .vertical)
        webView.setContentHuggingPriority(.defaultLow, for: .horizontal)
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
        private let issuerName: String
        private let onURLChanged: (URL?) -> Void
        private let onPageFinished: (URL?) -> Void
        private let onNavigationStateChanged: (Bool, Double, Bool, Bool) -> Void
        private let onCapturedRequest: (CapturedAirlineWebRequest) -> Void
        private let onNavigationError: (String) -> Void
        private var observations: [NSKeyValueObservation] = []

        init(
            issuerName: String,
            onURLChanged: @escaping (URL?) -> Void,
            onPageFinished: @escaping (URL?) -> Void,
            onNavigationStateChanged: @escaping (Bool, Double, Bool, Bool) -> Void,
            onCapturedRequest: @escaping (CapturedAirlineWebRequest) -> Void,
            onNavigationError: @escaping (String) -> Void
        ) {
            self.issuerName = issuerName
            self.onURLChanged = onURLChanged
            self.onPageFinished = onPageFinished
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

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            onURLChanged(webView.url)
            onNavigationStateChanged(false, 1.0, webView.canGoBack, webView.canGoForward)
            onPageFinished(webView.url)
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
                var request = navigationAction.request
                if let url = request.url,
                   let upgradedURL = AirlineMileageAPIClient.upgradingHTTPToHTTPSIfAllowed(url, for: issuerName) {
                    request.url = upgradedURL
                }
                webView.load(request)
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
