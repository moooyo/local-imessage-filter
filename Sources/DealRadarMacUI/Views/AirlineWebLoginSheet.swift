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
    public let initialNotice: String?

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

    public init(entitlementId: String, issuerName: String, accountTitle: String, initialNotice: String? = nil) {
        self.issuerName = issuerName
        self.mode = .existing(entitlementId: entitlementId, accountTitle: accountTitle)
        self.initialNotice = initialNotice
    }

    public static func existing(
        entitlementId: String,
        issuerName: String,
        accountTitle: String,
        initialNotice: String? = nil
    ) -> AirlineLoginTarget {
        AirlineLoginTarget(
            entitlementId: entitlementId,
            issuerName: issuerName,
            accountTitle: accountTitle,
            initialNotice: initialNotice
        )
    }

    public static func onboarding(
        issuerName: String,
        existingHoldingId: String? = nil,
        draftEntitlementId: String = UUID().uuidString,
        initialNotice: String? = nil
    ) -> AirlineLoginTarget {
        AirlineLoginTarget(
            issuerName: issuerName,
            mode: .onboarding(draftEntitlementId: draftEntitlementId, existingHoldingId: existingHoldingId),
            initialNotice: initialNotice
        )
    }

    private init(issuerName: String, mode: Mode, initialNotice: String?) {
        self.issuerName = issuerName
        self.mode = mode
        self.initialNotice = initialNotice
    }
}

#if canImport(WebKit) && canImport(AppKit)

/// Native-first hybrid macOS login sheet for airline accounts.
/// Presents a native macOS account/password form backed by a pre-warmed official `WKWebView`
/// so password encryption, WAF/device fingerprints, and cookies stay 100% official.
/// Automatically expands to the interactive WebView only when a portal prompts for a slider CAPTCHA
/// or SMS 2FA (with 1-click SMS OTP detection from local Mac Messages), or when the user chooses
/// web/QR login directly.
public struct AirlineWebLoginSheet: View {
    private enum PresentationMode {
        case nativeForm
        case interactiveWeb
    }

    let store: WorkspaceStore
    let target: AirlineLoginTarget

    @Environment(\.dismiss) private var dismiss

    @State private var presentationMode: PresentationMode = .nativeForm
    @State private var username: String = ""
    @State private var password: String = ""
    @State private var rememberCredentials: Bool = true
    @State private var hasExistingSavedLogin: Bool = false
    @State private var isSubmittingNativeLogin: Bool = false
    @State private var userInitiatedSubmission: Bool = false
    @State private var nativeStatusText: String?
    @State private var verificationHint: String?
    @State private var detectedSMSCode: AirlineSMSVerificationCodeMatch?
    @State private var otpChallengeStartedAt: Date = Date()
    @State private var nativeLoginTask: Task<Void, Never>?
    @State private var smsPollTask: Task<Void, Never>?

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
        ZStack {
            // Keep the official WebView alive with stable view identity at a full 900x600 desktop viewport
            // even while the compact 460x404 native card is shown, so expanding for a slider CAPTCHA or SMS 2FA
            // preserves the already-submitted form state with zero reload.
            interactiveWebContainer
                .frame(
                    minWidth: presentationMode == .nativeForm ? 900 : 760,
                    idealWidth: 900,
                    maxWidth: presentationMode == .nativeForm ? 900 : 940,
                    minHeight: presentationMode == .nativeForm ? 600 : 500,
                    idealHeight: 600,
                    maxHeight: presentationMode == .nativeForm ? 600 : 640
                )
                .opacity(presentationMode == .interactiveWeb ? 1 : 0.001)
                .allowsHitTesting(presentationMode == .interactiveWeb)
                .accessibilityHidden(presentationMode != .interactiveWeb)

            if presentationMode == .nativeForm {
                nativeFormContainer
                    .frame(width: 460, height: 404)
                    .transition(.opacity)
            }
        }
        .frame(
            minWidth: presentationMode == .nativeForm ? 460 : 760,
            idealWidth: presentationMode == .nativeForm ? 460 : 900,
            maxWidth: presentationMode == .nativeForm ? 460 : 940,
            minHeight: presentationMode == .nativeForm ? 404 : 500,
            idealHeight: presentationMode == .nativeForm ? 404 : 600,
            maxHeight: presentationMode == .nativeForm ? 404 : 640
        )
        .clipped()
        .drOpaqueSheetSurface()
        .task {
            guard !hasLoadedInitialURL else { return }
            hasLoadedInitialURL = true
            otpChallengeStartedAt = Date()
            detectedSMSCode = nil

            if let notice = target.initialNotice, !notice.isEmpty {
                statusMessage = notice
                isErrorStatus = notice.contains("失败") || notice.contains("错误") || notice.contains("冻结")
            }

            if let saved = await store.loadSavedAirlineLoginAccount(entitlementId: target.entitlementId) {
                username = saved.username
                password = saved.password
                rememberCredentials = true
                hasExistingSavedLogin = true
            }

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
                presentationMode = .interactiveWeb
                statusMessage = "该航司暂无预设网址，请在上方地址栏输入官网 https:// 地址并回车打开。"
                isErrorStatus = false
            }
        }
        .onChange(of: presentationMode) { _, mode in
            if mode == .interactiveWeb {
                startSMSCodePolling()
            } else {
                stopSMSCodePolling()
            }
        }
        .onDisappear {
            nativeLoginTask?.cancel()
            nativeLoginTask = nil
            autoSaveTask?.cancel()
            autoSaveTask = nil
            stopSMSCodePolling()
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

    // MARK: - Native Login Card (Default)

    private var displayTitle: String {
        preset?.displayName ?? canonicalIssuer
    }

    private var nativeFormContainer: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                IssuerMarkView(issuer: canonicalIssuer, size: 40, cornerRadius: 10)
                VStack(alignment: .leading, spacing: 2) {
                    Text(target.isOnboarding ? "登录\(displayTitle)" : "重新登录\(displayTitle)")
                        .font(DRFont.toolbarTitle)
                        .foregroundStyle(DRColor.ink)
                    HStack(spacing: 6) {
                        if let sub = preset?.displaySubtitle, !sub.isEmpty, sub != displayTitle {
                            Text(sub)
                                .font(DRFont.footnote)
                                .foregroundStyle(DRColor.dim)
                            Text("·")
                                .font(DRFont.footnote)
                                .foregroundStyle(DRColor.dim)
                        }
                        Text("官方安全通道 · 仅存本机钥匙串")
                            .font(DRFont.footnote)
                            .foregroundStyle(DRColor.dim)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 22)
            .padding(.top, 20)
            .padding(.bottom, 16)

            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    Text("账号")
                        .font(DRFont.callout)
                        .foregroundStyle(DRColor.dim)
                        .frame(width: 44, alignment: .leading)
                    TextField("手机号 / 会员号 / 邮箱", text: $username)
                        .textFieldStyle(.plain)
                        .font(DRFont.callout)
                        .foregroundStyle(DRColor.ink)
                        .disabled(isSubmittingNativeLogin || isExtracting)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 11)

                Rectangle().fill(DRColor.line).frame(height: 1)

                HStack(spacing: 12) {
                    Text("密码")
                        .font(DRFont.callout)
                        .foregroundStyle(DRColor.dim)
                        .frame(width: 44, alignment: .leading)
                    SecureField("官网登录密码", text: $password)
                        .textFieldStyle(.plain)
                        .font(DRFont.callout)
                        .foregroundStyle(DRColor.ink)
                        .disabled(isSubmittingNativeLogin || isExtracting)
                        .onSubmit {
                            startNativeLogin()
                        }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 11)
            }
            .drElevatedCard(cornerRadius: 12)
            .padding(.horizontal, 22)

            HStack(spacing: 8) {
                Toggle("记住账号密码（会话过期时后台自动重登）", isOn: $rememberCredentials)
                    .toggleStyle(.checkbox)
                    .font(DRFont.footnote)
                    .foregroundStyle(DRColor.ink)
                    .disabled(isSubmittingNativeLogin || isExtracting)
                Spacer(minLength: 4)
                if hasExistingSavedLogin {
                    Button("清除已存密码") {
                        Task { await clearSavedLoginAccount() }
                    }
                    .buttonStyle(.plain)
                    .font(DRFont.captionStrong)
                    .foregroundStyle(DRColor.danger)
                    .disabled(isSubmittingNativeLogin || isExtracting)
                }
            }
            .padding(.horizontal, 22)
            .padding(.top, 14)

            Text("使用官方网页前端完成加密登录；若航司触发滑块或短信验证，将自动展开验证画面，通过后立刻保存并关闭。")
                .font(DRFont.caption)
                .foregroundStyle(DRColor.dim)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 22)
                .padding(.top, 8)

            if isSubmittingNativeLogin || isExtracting {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text(nativeStatusText ?? statusMessage ?? "正在连接\(canonicalIssuer)官网登录…")
                        .font(DRFont.footnote)
                        .foregroundStyle(DRColor.accent)
                        .lineLimit(2)
                }
                .padding(.horizontal, 22)
                .padding(.top, 14)
            } else if let statusMessage {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: isErrorStatus ? "exclamationmark.triangle.fill" : "info.circle")
                        .font(DRFont.footnote)
                        .foregroundStyle(isErrorStatus ? DRColor.danger : DRColor.dim)
                    Text(statusMessage)
                        .font(DRFont.footnote)
                        .foregroundStyle(isErrorStatus ? DRColor.danger : DRColor.dim)
                        .lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 22)
                .padding(.top, 14)
            }

            Spacer(minLength: 14)

            Divider().overlay(DRColor.line)

            HStack(spacing: 10) {
                Button("改用官网网页 / 扫码登录…") {
                    switchToInteractiveWeb(hint: nil)
                }
                .buttonStyle(.plain)
                .font(DRFont.footnote)
                .foregroundStyle(DRColor.accent)
                .disabled(isExtracting)

                Spacer(minLength: 8)

                Button("取消") {
                    dismiss()
                }
                .buttonStyle(.drNeutral)
                .keyboardShortcut(.cancelAction)
                .disabled(isExtracting)

                Button {
                    startNativeLogin()
                } label: {
                    Text(isSubmittingNativeLogin || isExtracting ? "登录中…" : "登录并同步")
                }
                .buttonStyle(.drPrimary)
                .keyboardShortcut(.defaultAction)
                .disabled(
                    username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        || password.isEmpty
                        || isSubmittingNativeLogin
                        || isExtracting
                )
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
        }
        .background(DRColor.page)
    }

    // MARK: - Interactive WebView Mode (Verification / QR / Fallback)

    private var interactiveWebContainer: some View {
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

            if let verificationHint {
                HStack(spacing: 8) {
                    Image(systemName: "hand.point.up.left.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(DRColor.accent)
                    Text(verificationHint)
                        .font(DRFont.footnoteStrong)
                        .foregroundStyle(DRColor.ink)
                        .lineLimit(2)
                    Spacer(minLength: 6)
                    if let sms = detectedSMSCode {
                        Button("填入验证码 \(sms.code)") {
                            Task { await injectDetectedSMSCode(sms.code) }
                        }
                        .buttonStyle(.drCompactPrimary)
                    }
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 9)
                .background(DRColor.accent.opacity(0.09))
                .fixedSize(horizontal: false, vertical: true)
                .layoutPriority(1)
                Divider().overlay(DRColor.accent.opacity(0.22))
            } else if let sms = detectedSMSCode {
                HStack(spacing: 8) {
                    Image(systemName: "message.badge.filled.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(DRColor.good)
                    Text("已从本机短信检测到\(canonicalIssuer)验证码 \(sms.code)")
                        .font(DRFont.footnoteStrong)
                        .foregroundStyle(DRColor.ink)
                        .monospacedDigit()
                    Spacer(minLength: 6)
                    Button("一键填入") {
                        Task { await injectDetectedSMSCode(sms.code) }
                    }
                    .buttonStyle(.drCompactPrimary)
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 8)
                .background(DRColor.good.opacity(0.10))
                .fixedSize(horizontal: false, vertical: true)
                .layoutPriority(1)
                Divider().overlay(DRColor.good.opacity(0.25))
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
    }

    // MARK: - Header, Stepper & Browser Controls

    private var headerBar: some View {
        HStack(spacing: 12) {
            IssuerMarkView(issuer: canonicalIssuer, size: 34, cornerRadius: 9)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(target.isOnboarding ? "连接\(displayTitle) · 官网登录" : "\(displayTitle) · 重新登录")
                        .font(DRFont.toolbarTitle)
                        .foregroundStyle(DRColor.ink)
                        .lineLimit(1)
                    if let sub = preset?.displaySubtitle, !sub.isEmpty, sub != displayTitle {
                        Text(sub)
                            .font(DRFont.captionStrong)
                            .foregroundStyle(DRColor.dim)
                    }
                }
                Text("完成官网登录后自动保存本机登录态并关闭，后续在后台直连同步余额、定级里程、航段与到期明细。")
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

            TextField("https://...", text: $addressText)
                .textFieldStyle(.plain)
                .font(DRFont.footnote)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(DRColor.paper, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(DRColor.line, lineWidth: 1)
                }
                .onSubmit {
                    navigateToAddressBar()
                }

            if preset != nil {
                Button("原生登录") {
                    nativeLoginTask?.cancel()
                    isSubmittingNativeLogin = false
                    verificationHint = nil
                    presentationMode = .nativeForm
                }
                .buttonStyle(.drCompactNeutral)
                .help("返回原生账号密码登录卡片")
            }

            if let mileageURL = preset?.mileagePageURL {
                Button("里程页") {
                    loadURL(mileageURL)
                }
                .buttonStyle(.drCompactNeutral)
                .help("跳转到预设里程/积分明细页")
            }

            Menu {
                if let portalURL = preset?.portalURL {
                    Button("打开航司首页") {
                        loadURL(portalURL)
                    }
                }
                if let url = holder.webView?.url ?? preset?.portalURL {
                    Button("在默认浏览器打开") {
                        NSWorkspace.shared.open(url)
                    }
                }
                Divider()
                Button("复制脱敏接口诊断") {
                    Task { await copyRedactedDiagnostic() }
                }
                Button("清除本账户登录态并重载", role: .destructive) {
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

    // MARK: - Native Login Automation Actions

    private func startNativeLogin() {
        let trimmedUser = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedUser.isEmpty, !password.isEmpty, !isSubmittingNativeLogin, !isExtracting else { return }

        nativeLoginTask?.cancel()
        statusMessage = nil
        isErrorStatus = false
        verificationHint = nil
        otpChallengeStartedAt = Date()
        detectedSMSCode = nil
        userInitiatedSubmission = true
        isSubmittingNativeLogin = true
        nativeStatusText = "正在连接\(canonicalIssuer)官方登录页…"

        let passCopy = password
        nativeLoginTask = Task { @MainActor in
            await runNativeLoginFlow(username: trimmedUser, password: passCopy)
        }
    }

    private func runNativeLoginFlow(username: String, password: String) async {
        defer {
            isSubmittingNativeLogin = false
            nativeStatusText = nil
        }

        let waitDeadline = Date().addingTimeInterval(6)
        while holder.webView == nil && Date() < waitDeadline {
            try? await Task.sleep(for: .milliseconds(100))
            if Task.isCancelled { return }
        }
        guard let webView = holder.webView else {
            statusMessage = "官网通道初始化失败，请改用官网网页登录。"
            isErrorStatus = true
            return
        }

        if webView.url == nil, let start = initialURL ?? preset?.mileagePageURL ?? preset?.portalURL {
            webView.load(URLRequest(url: start))
        }

        let deadline = Date().addingTimeInterval(20)
        var hasSubmitted = false
        var submittedAt: Date?
        var sawLoginURL = false
        var fillAttempts = 0

        while Date() < deadline && !Task.isCancelled && !didDismissAfterSuccess {
            try? await Task.sleep(for: .milliseconds(420))
            if Task.isCancelled || didDismissAfterSuccess { return }

            let currentRaw = webView.url?.absoluteString ?? addressText
            let onLogin = isLoginOrAuthURL(currentRaw)
            if !currentRaw.isEmpty && onLogin {
                sawLoginURL = true
            }

            let hasLiveData = hasSubmitted
                ? (hasCapturedMileage || livePreview?.memberNumber != nil)
                : (livePreview?.memberNumber != nil)
            let returnedToPortal = sawLoginURL && hasSubmitted && !onLogin && !webView.isLoading
            if !onLogin && !currentRaw.isEmpty && (hasLiveData || returnedToPortal) {
                autoSaveTask?.cancel()
                autoSaveTask = nil
                nativeStatusText = "登录成功，正在保存本机登录态…"
                try? await Task.sleep(for: .milliseconds(1100))
                if Task.isCancelled || didDismissAfterSuccess { return }
                while isExtracting && !Task.isCancelled && !didDismissAfterSuccess {
                    try? await Task.sleep(for: .milliseconds(120))
                }
                if Task.isCancelled || didDismissAfterSuccess { return }
                let extractionOutcome = await extractAndSync(automatic: true)
                if didDismissAfterSuccess || Task.isCancelled { return }
                if let plan = AirlineWebLoginSheetPolicy.interactiveFallbackAfterNativeExtractionFailure(
                    outcome: extractionOutcome,
                    canonicalIssuer: canonicalIssuer
                ) {
                    if let message = plan.statusMessage {
                        statusMessage = message
                        isErrorStatus = plan.isErrorStatus
                    }
                    switchToInteractiveWeb(hint: plan.hint)
                }
                return
            }

            guard !webView.isLoading else {
                nativeStatusText = hasSubmitted ? "官网正在校验登录…" : "正在加载\(canonicalIssuer)官网登录页…"
                continue
            }

            if hasSubmitted {
                let rawState = try? await webView.evaluateJavaScript(AirlineWebLoginAutomator.inspectPageStateScript) as? String
                switch AirlineWebLoginAutomator.parsePageState(rawState) {
                case .captcha:
                    switchToInteractiveWeb(hint: "官网需要完成人机验证或进一步确认，请在下方完成后自动保存登录态并关闭。")
                    return
                case .smsCode:
                    switchToInteractiveWeb(hint: "官网需要短信验证码校验，输入验证码（或点右侧一键填入）后将自动保存并关闭。")
                    return
                case .error(let msg):
                    statusMessage = msg
                    isErrorStatus = true
                    return
                case .pending:
                    if let submittedAt, Date().timeIntervalSince(submittedAt) >= 7.0 {
                        switchToInteractiveWeb(hint: "\(canonicalIssuer)官网需要进一步操作，请在下方页面查看提示或完成验证。")
                        return
                    }
                    nativeStatusText = "官网正在校验登录…"
                }
            } else {
                fillAttempts += 1
                nativeStatusText = "正在填入凭据并提交…"
                let script = AirlineWebLoginAutomator.makeAutoFillScript(
                    issuerName: canonicalIssuer,
                    username: username,
                    password: password
                )
                let rawStep = try? await webView.evaluateJavaScript(script) as? String
                switch AirlineWebLoginAutomator.parseAutoFillStepResult(rawStep) {
                case .submitted:
                    hasSubmitted = true
                    submittedAt = Date()
                    nativeStatusText = "已提交登录，正在校验…"
                case .switchedToPasswordTab:
                    nativeStatusText = "正在切换至账号密码登录…"
                case .openedLoginEntry:
                    nativeStatusText = "正在进入官网登录页…"
                case .captchaRequired:
                    switchToInteractiveWeb(hint: "已自动填好账号密码，请在下方输入图形验证码或完成人机验证后点击登录。")
                    return
                case .waitingForForm:
                    nativeStatusText = "等待登录表单就绪…"
                case .manualRequired:
                    if fillAttempts >= 4 {
                        switchToInteractiveWeb(hint: "\(canonicalIssuer)当前页面需手动操作，请在下方完成登录。")
                        return
                    }
                }
            }
        }

        if !didDismissAfterSuccess && !Task.isCancelled {
            switchToInteractiveWeb(hint: "自动登录等待超时，请在下方官网页面继续完成验证或登录。")
        }
    }

    private func switchToInteractiveWeb(hint: String?) {
        nativeLoginTask?.cancel()
        isSubmittingNativeLogin = false
        nativeStatusText = nil
        verificationHint = hint
        presentationMode = .interactiveWeb
    }

    private func clearSavedLoginAccount() async {
        await store.deleteSavedAirlineLoginAccount(entitlementId: target.entitlementId, issuerName: canonicalIssuer)
        hasExistingSavedLogin = false
        password = ""
        rememberCredentials = false
    }

    private func startSMSCodePolling() {
        stopSMSCodePolling()
        smsPollTask = Task { @MainActor in
            while !Task.isCancelled && !didDismissAfterSuccess {
                let challengeStart = otpChallengeStartedAt
                let polled = await store.latestAirlineSMSVerificationCode(
                    forIssuer: canonicalIssuer,
                    since: challengeStart
                )
                let resolved = AirlineWebLoginSheetPolicy.resolveDetectedSMSCode(
                    polledMatch: polled,
                    challengeStartedAt: challengeStart
                )
                if detectedSMSCode != resolved {
                    detectedSMSCode = resolved
                }
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    private func stopSMSCodePolling() {
        smsPollTask?.cancel()
        smsPollTask = nil
    }

    private func injectDetectedSMSCode(_ code: String) async {
        guard let webView = holder.webView else { return }
        let script = AirlineWebLoginAutomator.makeFillSMSCodeScript(code: code)
        let ok = (try? await webView.evaluateJavaScript(script) as? Bool) ?? false
        if ok {
            statusMessage = "已填入短信验证码 \(code)，请点击页面登录按钮完成验证。"
            isErrorStatus = false
        } else {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(code, forType: .string)
            statusMessage = "未定位到验证码输入框，已将 \(code) 复制到剪贴板，请直接粘贴。"
            isErrorStatus = false
        }
    }

    // MARK: - Browser & Session Extraction Actions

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
        let shouldSchedule = AirlineWebLoginSheetPolicy.shouldScheduleAutoSave(
            isNativeFormMode: presentationMode == .nativeForm,
            userInitiatedSubmission: userInitiatedSubmission,
            sawLoginPage: sawLoginPage,
            isOnLoginOrAuthURL: isLoginOrAuthURL(raw),
            urlString: raw,
            lastAutoSaveAttemptURL: lastAutoSaveAttemptURL,
            fromCapturedData: fromCapturedData
        )
        guard shouldSchedule else { return }
        if !fromCapturedData {
            lastAutoSaveAttemptURL = raw
        }

        autoSaveTask?.cancel()
        autoSaveTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(1200))
            guard !Task.isCancelled, !didDismissAfterSuccess, !isExtracting else { return }
            _ = await extractAndSync(automatic: true)
        }
    }

    private func persistOrClearLoginAccountCredential(entitlementId: String) async {
        let trimmedUser = username.trimmingCharacters(in: .whitespacesAndNewlines)
        if rememberCredentials, !trimmedUser.isEmpty, !password.isEmpty {
            let loginCred = AirlineLoginAccountCredential(
                issuerName: canonicalIssuer,
                username: trimmedUser,
                password: password
            )
            await store.saveAirlineLoginAccount(loginCred, entitlementId: entitlementId)
        } else if !rememberCredentials && hasExistingSavedLogin {
            await store.deleteSavedAirlineLoginAccount(entitlementId: entitlementId)
        }
    }

    @discardableResult
    private func extractAndSync(automatic: Bool) async -> AirlineWebLoginSheetPolicy.NativeExtractionOutcome {
        guard !isExtracting, !didDismissAfterSuccess else { return .skipped }
        guard let webView = holder.webView else {
            if !automatic {
                statusMessage = "登录视图尚未就绪，请稍后重试。"
                isErrorStatus = true
            }
            return .failed("登录视图尚未就绪")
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
            return .missingCredential
        }

        guard cred.hasDirectAPIEndpoints else {
            if automatic {
                statusMessage = "已检测到登录态，请点上方「里程页」打开积分/里程页面完成接口学习。"
                isErrorStatus = false
            } else {
                statusMessage = "已读取到 Cookie，但尚未捕获里程接口（共截获 \(rawCount) 条请求）；请点上方「里程页」打开积分/里程详情后再试。"
                isErrorStatus = true
            }
            return .missingEndpoints
        }

        let outcome: AirlineDirectAPIRefreshOutcome
        var finalEntitlementId = target.entitlementId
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
            if let createdId = result.entitlementId {
                didCompleteOnboarding = true
                finalEntitlementId = createdId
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
            nativeLoginTask?.cancel()
            await persistOrClearLoginAccountCredential(entitlementId: finalEntitlementId)
            if let url = webView.url, let uuid = UUID(uuidString: finalEntitlementId) {
                AirlineWebScraper.saveLastCapturedURL(url, for: uuid)
            }
            dismiss()
            return .succeeded
        case .tokenExpired(let reason), .needsWebLogin(let reason):
            if automatic {
                statusMessage = nil
            } else {
                statusMessage = "\(reason)。请确认已完成登录或在页面进入个人里程页后再试。"
                isErrorStatus = true
            }
            return .authRequired(reason)
        case .failed(let message):
            if automatic {
                statusMessage = nil
            } else {
                statusMessage = message
                isErrorStatus = true
            }
            return .failed(message)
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
        nativeLoginTask?.cancel()
        autoSaveTask?.cancel()
        autoSaveTask = nil
        lastAutoSaveAttemptURL = nil
        otpChallengeStartedAt = Date()
        detectedSMSCode = nil
        capturedRequests.removeAll()
        livePreview = nil
        sawLoginPage = false
        userInitiatedSubmission = false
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
