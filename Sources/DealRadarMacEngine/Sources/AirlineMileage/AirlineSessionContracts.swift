import DealRadarCore
import Foundation
import Security

// MARK: - Device-Local Airline Direct-API Session Credential Models (Mac Keychain Only)

public struct StoredHTTPCookie: Codable, Hashable, Sendable {
    public var name: String
    public var value: String
    public var domain: String
    public var path: String
    public var expiresDate: Date?
    public var isSecure: Bool
    public var isHTTPOnly: Bool

    public init(
        name: String,
        value: String,
        domain: String,
        path: String = "/",
        expiresDate: Date? = nil,
        isSecure: Bool = true,
        isHTTPOnly: Bool = false
    ) {
        self.name = name
        self.value = value
        self.domain = domain.lowercased()
        self.path = path.isEmpty ? "/" : path
        self.expiresDate = expiresDate
        self.isSecure = isSecure
        self.isHTTPOnly = isHTTPOnly
    }

    public init(from cookie: HTTPCookie) {
        self.name = cookie.name
        self.value = cookie.value
        self.domain = cookie.domain.lowercased()
        self.path = cookie.path
        self.expiresDate = cookie.expiresDate
        self.isSecure = cookie.isSecure
        self.isHTTPOnly = cookie.isHTTPOnly
    }

    public func matches(url: URL, now: Date = Date()) -> Bool {
        if let expiresDate, expiresDate <= now { return false }
        if isSecure, url.scheme?.lowercased() != "https" { return false }
        guard let host = url.host?.lowercased(), !host.isEmpty else { return false }
        let normalizedDomain = domain.hasPrefix(".") ? String(domain.dropFirst()) : domain
        let domainMatches = (host == normalizedDomain) || host.hasSuffix(".\(normalizedDomain)")
        guard domainMatches else { return false }
        let reqPath = url.path.isEmpty ? "/" : url.path
        return reqPath == path || reqPath.hasPrefix(path.hasSuffix("/") ? path : path + "/") || path == "/"
    }
}

public struct AirlineCapturedEndpoint: Codable, Hashable, Sendable {
    public var urlString: String
    public var method: String
    public var requestBody: String?
    public var contentType: String?
    public var extraHeaders: [String: String]
    public var capturedAt: Date
    public var responseSchemaSummary: String
    public var parsedBalancePreview: Double?
    public var parsedBatchCount: Int

    public init(
        urlString: String,
        method: String = "GET",
        requestBody: String? = nil,
        contentType: String? = nil,
        extraHeaders: [String: String] = [:],
        capturedAt: Date = Date(),
        responseSchemaSummary: String = "",
        parsedBalancePreview: Double? = nil,
        parsedBatchCount: Int = 0
    ) {
        self.urlString = urlString
        self.method = method.uppercased()
        self.requestBody = requestBody
        self.contentType = contentType
        self.extraHeaders = extraHeaders
        self.capturedAt = capturedAt
        self.responseSchemaSummary = responseSchemaSummary
        self.parsedBalancePreview = parsedBalancePreview
        self.parsedBatchCount = parsedBatchCount
    }
}

public struct AirlineAuthSessionCredential: Codable, Hashable, Sendable {
    public static let defaultDesktopSafariUserAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"

    public var issuerName: String
    public var cookies: [StoredHTTPCookie]
    public var authHeaders: [String: String]
    public var userAgent: String
    public var endpoints: [AirlineCapturedEndpoint]
    public var lastPageURLString: String?
    public var capturedAt: Date
    public var lastDirectRefreshAt: Date?

    public init(
        issuerName: String,
        cookies: [StoredHTTPCookie] = [],
        authHeaders: [String: String] = [:],
        userAgent: String = AirlineAuthSessionCredential.defaultDesktopSafariUserAgent,
        endpoints: [AirlineCapturedEndpoint] = [],
        lastPageURLString: String? = nil,
        capturedAt: Date = Date(),
        lastDirectRefreshAt: Date? = nil
    ) {
        self.issuerName = issuerName
        self.cookies = cookies
        self.authHeaders = authHeaders
        self.userAgent = userAgent
        self.endpoints = endpoints
        self.lastPageURLString = lastPageURLString
        self.capturedAt = capturedAt
        self.lastDirectRefreshAt = lastDirectRefreshAt
    }

    private static func cookieSpecificityKey(_ cookie: StoredHTTPCookie) -> (Int, Int, Int) {
        let normalizedDomain = cookie.domain.hasPrefix(".") ? String(cookie.domain.dropFirst()) : cookie.domain
        let isHostOnly = cookie.domain.hasPrefix(".") ? 0 : 1
        return (cookie.path.count, normalizedDomain.count, isHostOnly)
    }

    public func cookieHeader(for url: URL, now: Date = Date()) -> String {
        let matching = cookies
            .filter { $0.matches(url: url, now: now) }
            .sorted { Self.cookieSpecificityKey($0) < Self.cookieSpecificityKey($1) }
        var deduped: [String: String] = [:]
        var orderedNames: [String] = []
        for cookie in matching {
            if deduped[cookie.name] == nil { orderedNames.append(cookie.name) }
            deduped[cookie.name] = cookie.value
        }
        return orderedNames.compactMap { name in
            guard let value = deduped[name] else { return nil }
            return "\(name)=\(value)"
        }.joined(separator: "; ")
    }

    /// Returns the most specific matching cookie value for `name` (case-insensitive) at `url`,
    /// matching the exact domain/path specificity order used by `cookieHeader(for:now:)`.
    public func cookieValue(named name: String, for url: URL, now: Date = Date()) -> String? {
        let matching = cookies
            .filter { $0.name.caseInsensitiveCompare(name) == .orderedSame && $0.matches(url: url, now: now) }
            .sorted { Self.cookieSpecificityKey($0) < Self.cookieSpecificityKey($1) }
        return matching.last?.value
    }

    public mutating func mergeResponseCookies(_ incoming: [HTTPCookie], now: Date = Date()) {
        guard !incoming.isEmpty else { return }
        for cookie in incoming {
            let stored = StoredHTTPCookie(from: cookie)
            let isExpiredOrDeleted = stored.value.isEmpty
                || (stored.expiresDate.map { $0 <= now } ?? false)
            if let idx = cookies.firstIndex(where: { $0.name == stored.name && $0.domain == stored.domain && $0.path == stored.path }) {
                if isExpiredOrDeleted {
                    cookies.remove(at: idx)
                } else {
                    cookies[idx] = stored
                }
            } else if !isExpiredOrDeleted {
                cookies.append(stored)
            }
        }
    }
}

public struct ParsedMileageExpiryBatch: Codable, Hashable, Sendable {
    public var expireDate: Date
    public var milesAmount: Double
    public var note: String

    public init(expireDate: Date, milesAmount: Double, note: String = "") {
        self.expireDate = expireDate
        self.milesAmount = max(0, milesAmount)
        self.note = note
    }
}

public struct ParsedMileageSnapshot: Codable, Hashable, Sendable {
    public var issuerName: String?
    public var programName: String?
    public var tierName: String?
    public var memberNumber: String?
    public var availableBalance: Double?
    public var qualifyingSegments: Double?
    public var qualifyingSegmentsTarget: Double?
    public var qualifyingMiles: Double?
    public var qualifyingMilesTarget: Double?
    public var lifetimeQualifyingMiles: Double?
    public var expiringBatches: [ParsedMileageExpiryBatch]
    /// `true` when an official expiry endpoint returned an authoritative batch structure (including an empty list).
    public var expiryBatchesVerified: Bool
    /// Activity-based rolling expiry date captured independently from balance (e.g. Cathay `activityBucketInfo`).
    public var rollingExpiryDate: Date?
    public var rollingExpiryNote: String?
    public var summaryNote: String

    public init(
        issuerName: String? = nil,
        programName: String? = nil,
        tierName: String? = nil,
        memberNumber: String? = nil,
        availableBalance: Double? = nil,
        qualifyingSegments: Double? = nil,
        qualifyingSegmentsTarget: Double? = nil,
        qualifyingMiles: Double? = nil,
        qualifyingMilesTarget: Double? = nil,
        lifetimeQualifyingMiles: Double? = nil,
        expiringBatches: [ParsedMileageExpiryBatch] = [],
        expiryBatchesVerified: Bool = false,
        rollingExpiryDate: Date? = nil,
        rollingExpiryNote: String? = nil,
        summaryNote: String = ""
    ) {
        self.issuerName = issuerName
        self.programName = programName
        self.tierName = tierName
        self.memberNumber = memberNumber
        self.availableBalance = availableBalance
        self.qualifyingSegments = qualifyingSegments.map { max(0, $0) }
        self.qualifyingSegmentsTarget = qualifyingSegmentsTarget.flatMap { $0 > 0 ? $0 : nil }
        self.qualifyingMiles = qualifyingMiles.map { max(0, $0) }
        self.qualifyingMilesTarget = qualifyingMilesTarget.flatMap { $0 > 0 ? $0 : nil }
        self.lifetimeQualifyingMiles = lifetimeQualifyingMiles.map { max(0, $0) }
        self.expiringBatches = expiringBatches
        self.expiryBatchesVerified = expiryBatchesVerified || !expiringBatches.isEmpty
        self.rollingExpiryDate = rollingExpiryDate
        self.rollingExpiryNote = rollingExpiryNote
        self.summaryNote = summaryNote
    }

    public var hasUsefulData: Bool {
        availableBalance != nil
            || qualifyingSegments != nil
            || qualifyingMiles != nil
            || lifetimeQualifyingMiles != nil
            || !expiringBatches.isEmpty
            || rollingExpiryDate != nil
    }
}

public enum AirlineDirectAPIRefreshOutcome: Sendable {
    case success(snapshot: ParsedMileageSnapshot, endpointCount: Int, elapsedMs: Int)
    case tokenExpired(reason: String)
    case needsWebLogin(reason: String)
    case failed(String)
}

public enum AirlineSessionKeepAliveOutcome: Equatable, Sendable {
    case alive
    case expired
    case skipped
    case failed
}

public protocol AirlineMileageDirectClient: Sendable {
    func refresh(
        credential: AirlineAuthSessionCredential,
        timeoutSeconds: TimeInterval
    ) async -> (outcome: AirlineDirectAPIRefreshOutcome, updatedCredential: AirlineAuthSessionCredential)

    func keepAlive(
        credential: AirlineAuthSessionCredential,
        timeoutSeconds: TimeInterval
    ) async -> (outcome: AirlineSessionKeepAliveOutcome, updatedCredential: AirlineAuthSessionCredential)
}

public extension AirlineMileageDirectClient {
    func keepAlive(
        credential: AirlineAuthSessionCredential,
        timeoutSeconds: TimeInterval
    ) async -> (outcome: AirlineSessionKeepAliveOutcome, updatedCredential: AirlineAuthSessionCredential) {
        (.skipped, credential)
    }
}

// MARK: - Mac Keychain Store & WalletRepository Bridge

public protocol AirlineCredentialStore: Sendable {
    func save(_ credential: AirlineAuthSessionCredential, entitlementId: String) throws
    func load(entitlementId: String) -> AirlineAuthSessionCredential?
    func delete(entitlementId: String)
}

public struct SystemAirlineKeychainStore: AirlineCredentialStore {
    public init() {}

    public func save(_ credential: AirlineAuthSessionCredential, entitlementId: String) throws {
        try AirlineKeychainStore.save(credential, entitlementId: entitlementId)
    }

    public func load(entitlementId: String) -> AirlineAuthSessionCredential? {
        AirlineKeychainStore.load(entitlementId: entitlementId)
    }

    public func delete(entitlementId: String) {
        AirlineKeychainStore.delete(entitlementId: entitlementId)
    }
}

public enum AirlineKeychainStore {
    private static let service = "dev.moooyo.rewardsfilter.airline-session"

    public static func save(_ credential: AirlineAuthSessionCredential, entitlementId: String) throws {
        let data = try JSONEncoder().encode(credential)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: entitlementId,
        ]
        SecItemDelete(query as CFDictionary)
        var add = query
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(add as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw NSError(domain: "DealRadar.Keychain", code: Int(status))
        }
    }

    public static func load(entitlementId: String) -> AirlineAuthSessionCredential? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: entitlementId,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else {
            return nil
        }
        return try? JSONDecoder().decode(AirlineAuthSessionCredential.self, from: data)
    }

    public static func delete(entitlementId: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: entitlementId,
        ]
        SecItemDelete(query as CFDictionary)
    }
}

/// Optional device-local airline website login credentials stored strictly in the Mac Keychain
/// (`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`) to support native login autofill and
/// silent background session renewal when an airline's short web session expires.
public struct AirlineLoginAccountCredential: Codable, Hashable, Sendable {
    public var issuerName: String
    public var username: String
    public var password: String
    public var updatedAt: Date

    public init(
        issuerName: String,
        username: String,
        password: String,
        updatedAt: Date = Date()
    ) {
        self.issuerName = issuerName
        self.username = username
        self.password = password
        self.updatedAt = updatedAt
    }
}

public protocol AirlineLoginAccountStore: Sendable {
    func save(_ credential: AirlineLoginAccountCredential, entitlementId: String) throws
    func load(entitlementId: String) -> AirlineLoginAccountCredential?
    func delete(entitlementId: String)
}

public struct SystemAirlineLoginAccountKeychainStore: AirlineLoginAccountStore {
    public init() {}

    public func save(_ credential: AirlineLoginAccountCredential, entitlementId: String) throws {
        try AirlineLoginKeychainStore.save(credential, entitlementId: entitlementId)
    }

    public func load(entitlementId: String) -> AirlineLoginAccountCredential? {
        AirlineLoginKeychainStore.load(entitlementId: entitlementId)
    }

    public func delete(entitlementId: String) {
        AirlineLoginKeychainStore.delete(entitlementId: entitlementId)
    }
}

public enum AirlineLoginKeychainStore {
    private static let service = "dev.moooyo.rewardsfilter.airline-login"

    public static func save(_ credential: AirlineLoginAccountCredential, entitlementId: String) throws {
        let data = try JSONEncoder().encode(credential)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: entitlementId,
        ]
        SecItemDelete(query as CFDictionary)
        var add = query
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(add as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw NSError(domain: "DealRadar.Keychain", code: Int(status))
        }
    }

    public static func load(entitlementId: String) -> AirlineLoginAccountCredential? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: entitlementId,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else {
            return nil
        }
        return try? JSONDecoder().decode(AirlineLoginAccountCredential.self, from: data)
    }

    public static func delete(entitlementId: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: entitlementId,
        ]
        SecItemDelete(query as CFDictionary)
    }
}

/// Deterministic state machine governing `AirlineSilentReauthRunner` polling, SPA render waiting,
/// pre-submit error/CAPTCHA detection, and authenticated-evidence verification before returning `.succeeded`.
public struct AirlineSilentReauthState: Sendable {
    public enum ExtractionDecision: Equatable, Sendable {
        case acceptImmediately
        case verifyViaDirectAPI
        case continuePolling
    }

    public enum StepAction: Equatable, Sendable {
        case continuePolling
        case needsInteractiveVerification(reason: String)
        case invalidCredentials(message: String)
    }

    public var hasSubmittedForm: Bool = false
    public var sawLoginURL: Bool = false
    public var sawSMSPromptBeforeSubmit: Bool = false
    public var manualRequiredStreak: Int = 0
    public var spaWaitingTicks: Int = 0
    public var portalVerifyAttempts: Int = 0

    public init() {}

    /// Returns `true` when `snapshot` carries concrete authenticated account evidence.
    public static func hasAuthenticatedSnapshot(_ snapshot: ParsedMileageSnapshot?) -> Bool {
        guard let snapshot else { return false }
        return snapshot.hasUsefulData
            || snapshot.expiryBatchesVerified
            || snapshot.memberNumber != nil
            || snapshot.tierName != nil
    }

    public mutating func observeNavigation(currentURLString: String, onLoginURL: Bool) {
        if !currentURLString.isEmpty && onLoginURL {
            sawLoginURL = true
            portalVerifyAttempts = 0
        }
    }

    /// Returns `true` when the runner should extract cookies & snapshot on the current tick.
    public func shouldExtractCandidate(
        currentURLString: String,
        onLoginURL: Bool,
        isLoading: Bool,
        hasLivePreviewData: Bool
    ) -> Bool {
        if hasLivePreviewData && !onLoginURL {
            return true
        }
        let returnedToPortal = sawLoginURL && !currentURLString.isEmpty && !onLoginURL && !isLoading
        return returnedToPortal && portalVerifyAttempts < 2
    }

    /// Requires concrete authenticated snapshot evidence before accepting immediately;
    /// otherwise demands a direct-API verification probe so anonymous portal redirects never return `.succeeded`.
    public mutating func evaluateExtracted(
        credential: AirlineAuthSessionCredential?,
        liveSnapshot: ParsedMileageSnapshot?
    ) -> ExtractionDecision {
        guard let credential, credential.hasDirectAPIEndpoints else {
            return .continuePolling
        }
        if Self.hasAuthenticatedSnapshot(liveSnapshot) {
            return .acceptImmediately
        }
        portalVerifyAttempts += 1
        return .verifyViaDirectAPI
    }

    public mutating func notePortalVerificationFailed() {
        if !hasSubmittedForm {
            sawLoginURL = false
        }
    }

    /// Evaluates `inspectPageStateScript` both before and after `hasSubmittedForm`.
    /// Pre-submit `.error` states are ignored until autofill has filled credentials, ticked agreement
    /// checkboxes, and submitted the form, while `.captcha` and `.smsCode` are handled immediately.
    public mutating func evaluatePageState(
        _ state: AirlineLoginPageState,
        canonicalIssuer: String
    ) -> StepAction {
        switch state {
        case .captcha:
            return .needsInteractiveVerification(reason: "\(canonicalIssuer)需要完成滑块人机验证，请手动验证一次")
        case .error(let msg):
            guard hasSubmittedForm else {
                return .continuePolling
            }
            return .invalidCredentials(message: msg)
        case .smsCode:
            if hasSubmittedForm {
                return .needsInteractiveVerification(reason: "\(canonicalIssuer)需要短信验证码校验，请完成验证")
            }
            // Allow `makeAutoFillScript` to switch from a default SMS tab to a password tab first;
            // if no password tab exists, `.manualRequired` immediately hands off to interactive verification.
            sawSMSPromptBeforeSubmit = true
            return .continuePolling
        case .pending:
            sawSMSPromptBeforeSubmit = false
            return .continuePolling
        }
    }

    /// Evaluates `makeAutoFillScript` when `!hasSubmittedForm`, keeping SPA render waits separate from fill failures.
    public mutating func evaluateAutoFillStep(
        _ step: AirlineAutoFillStepStatus,
        canonicalIssuer: String
    ) -> StepAction {
        switch step {
        case .submitted:
            hasSubmittedForm = true
            manualRequiredStreak = 0
            sawSMSPromptBeforeSubmit = false
            return .continuePolling
        case .switchedToPasswordTab, .openedLoginEntry:
            manualRequiredStreak = 0
            sawSMSPromptBeforeSubmit = false
            return .continuePolling
        case .waitingForForm:
            spaWaitingTicks += 1
            return .continuePolling
        case .captchaRequired:
            return .needsInteractiveVerification(reason: "\(canonicalIssuer)需要完成图形或人机验证码，请手动验证一次")
        case .manualRequired:
            if sawSMSPromptBeforeSubmit {
                return .needsInteractiveVerification(reason: "\(canonicalIssuer)需要短信验证码校验，请完成验证")
            }
            manualRequiredStreak += 1
            if manualRequiredStreak >= 4 {
                return .needsInteractiveVerification(reason: "\(canonicalIssuer)登录页需要手动操作，请完成登录")
            }
            return .continuePolling
        }
    }
}

/// Pure decision helpers shared by `AirlineWebLoginSheet` so auto-save, SMS OTP freshness,
/// and post-redirect extraction fallbacks are deterministically unit-testable.
public enum AirlineWebLoginSheetPolicy {
    public enum NativeExtractionOutcome: Equatable, Sendable {
        case succeeded
        case skipped
        case missingCredential
        case missingEndpoints
        case authRequired(String)
        case failed(String)
    }

    public struct InteractiveFallbackPlan: Equatable, Sendable {
        public let hint: String
        public let statusMessage: String?
        public let isErrorStatus: Bool

        public init(hint: String, statusMessage: String?, isErrorStatus: Bool) {
            self.hint = hint
            self.statusMessage = statusMessage
            self.isErrorStatus = isErrorStatus
        }
    }

    /// Determines whether `AirlineWebLoginSheet` should schedule an automatic credential extraction.
    /// Live captured API payloads (`fromCapturedData == true`) are allowed even during modal/QR re-logins
    /// on non-login portal URLs where `sawLoginPage` and `userInitiatedSubmission` are both `false`.
    public static func shouldScheduleAutoSave(
        isNativeFormMode: Bool,
        userInitiatedSubmission: Bool,
        sawLoginPage: Bool,
        isOnLoginOrAuthURL: Bool,
        urlString: String,
        lastAutoSaveAttemptURL: String?,
        fromCapturedData: Bool
    ) -> Bool {
        if isNativeFormMode && !userInitiatedSubmission {
            return false
        }
        guard !urlString.isEmpty, !isOnLoginOrAuthURL else {
            return false
        }
        if !fromCapturedData {
            guard sawLoginPage || userInitiatedSubmission else { return false }
            guard lastAutoSaveAttemptURL != urlString else { return false }
        }
        return true
    }

    /// Accepts an inbound SMS OTP match only when received at or after `challengeStartedAt`;
    /// returns `nil` when stale or expired so stale OTP banners clear automatically.
    public static func resolveDetectedSMSCode(
        polledMatch: AirlineSMSVerificationCodeMatch?,
        challengeStartedAt: Date
    ) -> AirlineSMSVerificationCodeMatch? {
        guard let polledMatch, polledMatch.receivedAt >= challengeStartedAt else {
            return nil
        }
        return polledMatch
    }

    /// Produces a visible interactive-web fallback plan whenever a native login redirect
    /// attempts automatic extraction and does not succeed, preventing a silent reset to idle.
    public static func interactiveFallbackAfterNativeExtractionFailure(
        outcome: NativeExtractionOutcome,
        canonicalIssuer: String
    ) -> InteractiveFallbackPlan? {
        switch outcome {
        case .succeeded:
            return nil
        case .missingEndpoints:
            return InteractiveFallbackPlan(
                hint: "已返回\(canonicalIssuer)官网，但尚未捕获里程接口，请点上方「里程页」打开积分/里程详情后自动保存。",
                statusMessage: nil,
                isErrorStatus: false
            )
        case .missingCredential:
            return InteractiveFallbackPlan(
                hint: "页面已返回\(canonicalIssuer)官网，但尚未检测到有效登录态，请在下方确认登录状态或完成验证。",
                statusMessage: "未能从\(canonicalIssuer)官网读取到有效登录 Cookie 或 Token，请在下方确认已登录后点击保存。",
                isErrorStatus: true
            )
        case .authRequired(let reason):
            return InteractiveFallbackPlan(
                hint: "官网登录态校验未通过（\(reason)），请在下方完成登录或验证后自动保存。",
                statusMessage: "\(reason)。请在下方确认已完成登录或进入里程页后再保存。",
                isErrorStatus: true
            )
        case .failed(let message):
            return InteractiveFallbackPlan(
                hint: "登录态同步失败（\(message)），请在下方确认页面状态后点击保存重试。",
                statusMessage: "自动同步失败：\(message)",
                isErrorStatus: true
            )
        case .skipped:
            return InteractiveFallbackPlan(
                hint: "请确认下方\(canonicalIssuer)官网已完成登录，然后点击右下角保存会话。",
                statusMessage: "未能自动保存\(canonicalIssuer)登录态，请在下方官网页面确认后点击保存。",
                isErrorStatus: true
            )
        }
    }
}

/// Mac-only bridge applying official airline API replay snapshots directly into `WalletRepository`.
public final class AirlineMileageRefreshService: Sendable {
    private let walletRepo: WalletRepository
    private let client: any AirlineMileageDirectClient
    private let credentialStore: any AirlineCredentialStore

    public init(
        walletRepository: WalletRepository,
        client: any AirlineMileageDirectClient = LiveAirlineMileageDirectClient(),
        credentialStore: any AirlineCredentialStore = SystemAirlineKeychainStore()
    ) {
        self.walletRepo = walletRepository
        self.client = client
        self.credentialStore = credentialStore
    }

    public func refreshAccount(
        entitlementId: String,
        credential explicitCredential: AirlineAuthSessionCredential? = nil,
        persistCredential: Bool = true,
        markNeedsReauthOnAuthFailure: Bool = true,
        expectedCredentialCapturedAt: Date? = nil,
        now: Date = Date()
    ) async throws -> (outcome: AirlineDirectAPIRefreshOutcome, updatedCredential: AirlineAuthSessionCredential?) {
        let storedAtStart = credentialStore.load(entitlementId: entitlementId)
        let loadedCred = explicitCredential ?? storedAtStart
        guard let credential = loadedCred else {
            return (
                .needsWebLogin(reason: "尚未登录该航司官网，请先登录提取凭证"),
                nil
            )
        }

        let baselineCapturedAt = expectedCredentialCapturedAt ?? credential.capturedAt
        let baselineRefreshedAt = (try? walletRepo.fetchEntitlement(id: entitlementId))?.airlineMetadata.lastRefreshedAt
        let requireStorePresence = (explicitCredential == nil) || (storedAtStart != nil)

        let (outcome, updatedCred) = await client.refresh(credential: credential, timeoutSeconds: 20)

        let credentialSuperseded = isCredentialSuperseded(
            entitlementId: entitlementId,
            baselineCapturedAt: baselineCapturedAt,
            requireStorePresence: requireStorePresence
        )

        // Only persist rolling Set-Cookie updates on a verified `.success` when no newer login credential
        // replaced or cleared the session while the network request was in flight.
        if persistCredential, !credentialSuperseded, case .success = outcome {
            try? credentialStore.save(updatedCred, entitlementId: entitlementId)
        }

        let nowISO = ISO8601Timestamp.string(from: now)
        switch outcome {
        case .success(let snapshot, _, _):
            if !credentialSuperseded {
                try applySnapshot(snapshot, entitlementId: entitlementId, nowISO: nowISO)
            }

        case .tokenExpired:
            if markNeedsReauthOnAuthFailure, !credentialSuperseded {
                _ = try markSessionNeedsReauthIfCurrent(
                    entitlementId: entitlementId,
                    expectedCredentialCapturedAt: baselineCapturedAt,
                    requireStorePresence: requireStorePresence,
                    baselineRefreshedAt: baselineRefreshedAt,
                    checkBaselineRefreshedAt: true,
                    nowISO: nowISO
                )
            }

        case .needsWebLogin:
            // Only flip `sessionNeedsReauth` when an account previously had an established session or refresh.
            if markNeedsReauthOnAuthFailure,
               !credentialSuperseded,
               let existing = try walletRepo.fetchEntitlement(id: entitlementId),
               existing.airlineMetadata.lastRefreshedAt != nil || !credential.cookies.isEmpty || !credential.authHeaders.isEmpty {
                _ = try markSessionNeedsReauthIfCurrent(
                    entitlementId: entitlementId,
                    expectedCredentialCapturedAt: baselineCapturedAt,
                    requireStorePresence: requireStorePresence,
                    baselineRefreshedAt: baselineRefreshedAt,
                    checkBaselineRefreshedAt: true,
                    nowISO: nowISO
                )
            }

        case .failed:
            break
        }

        return (outcome, credentialSuperseded ? nil : updatedCred)
    }

    /// Sends a lightweight keep-alive probe for short-idle airline sessions (e.g. Air China),
    /// persisting refreshed rolling cookies on `.alive` and marking `sessionNeedsReauth` on `.expired`
    /// only if no newer credential or verified snapshot superseded this probe while in flight.
    @discardableResult
    public func keepAliveAccount(
        entitlementId: String,
        credential explicitCredential: AirlineAuthSessionCredential? = nil,
        persistCredential: Bool = true,
        expectedCredentialCapturedAt: Date? = nil,
        now: Date = Date()
    ) async throws -> AirlineSessionKeepAliveOutcome {
        guard let existing = try walletRepo.fetchEntitlement(id: entitlementId),
              existing.deletedAt == nil,
              !existing.airlineMetadata.sessionNeedsReauth else {
            return .skipped
        }
        let storedAtStart = credentialStore.load(entitlementId: entitlementId)
        guard let credential = explicitCredential ?? storedAtStart else {
            return .skipped
        }
        let baselineCapturedAt = expectedCredentialCapturedAt ?? credential.capturedAt
        let baselineRefreshedAt = existing.airlineMetadata.lastRefreshedAt
        let requireStorePresence = (explicitCredential == nil) || (storedAtStart != nil)

        if expectedCredentialCapturedAt != nil,
           isCredentialSuperseded(
               entitlementId: entitlementId,
               baselineCapturedAt: baselineCapturedAt,
               requireStorePresence: requireStorePresence
           ) {
            return .skipped
        }

        let (outcome, updatedCred) = await client.keepAlive(credential: credential, timeoutSeconds: 12)

        if isCredentialSuperseded(
            entitlementId: entitlementId,
            baselineCapturedAt: baselineCapturedAt,
            requireStorePresence: requireStorePresence
        ) {
            return .skipped
        }

        switch outcome {
        case .alive:
            if persistCredential, updatedCred.cookies != credential.cookies {
                try? credentialStore.save(updatedCred, entitlementId: entitlementId)
            }
        case .expired:
            let marked = try markSessionNeedsReauthIfCurrent(
                entitlementId: entitlementId,
                expectedCredentialCapturedAt: baselineCapturedAt,
                requireStorePresence: requireStorePresence,
                baselineRefreshedAt: baselineRefreshedAt,
                checkBaselineRefreshedAt: true,
                nowISO: ISO8601Timestamp.string(from: now)
            )
            if !marked {
                return .skipped
            }
        case .skipped, .failed:
            break
        }
        return outcome
    }

    /// Marks `sessionNeedsReauth = true` unless a newer Keychain credential (`capturedAt > expectedCredentialCapturedAt`)
    /// or newer verified snapshot (`lastRefreshedAt > expectedLastRefreshedAt`) has already landed.
    /// Returns `true` if the entitlement was marked (or already needed reauth), or `false` if skipped as superseded.
    @discardableResult
    public func markSessionNeedsReauth(
        entitlementId: String,
        expectedCredentialCapturedAt: Date? = nil,
        expectedLastRefreshedAt: String? = nil,
        now: Date = Date()
    ) throws -> Bool {
        try markSessionNeedsReauthIfCurrent(
            entitlementId: entitlementId,
            expectedCredentialCapturedAt: expectedCredentialCapturedAt,
            requireStorePresence: false,
            baselineRefreshedAt: expectedLastRefreshedAt,
            checkBaselineRefreshedAt: expectedLastRefreshedAt != nil,
            nowISO: ISO8601Timestamp.string(from: now)
        )
    }

    /// Persists an already-parsed official airline snapshot (for example, captured directly during WebView login)
    /// into `WalletRepository`.
    public func applySnapshot(
        _ snapshot: ParsedMileageSnapshot,
        entitlementId: String,
        now: Date = Date()
    ) throws {
        try applySnapshot(snapshot, entitlementId: entitlementId, nowISO: ISO8601Timestamp.string(from: now))
    }

    private func applySnapshot(
        _ snapshot: ParsedMileageSnapshot,
        entitlementId: String,
        nowISO: String
    ) throws {
        for attempt in 0..<2 {
            guard let existing = try walletRepo.fetchEntitlement(id: entitlementId) else { return }
            var meta = existing.airlineMetadata
            if let prog = snapshot.programName, !prog.isEmpty { meta.programName = prog }
            if let num = snapshot.memberNumber, !num.isEmpty {
                let existingUnmasked = meta.memberNumber.map { !$0.isEmpty && !$0.contains("*") } ?? false
                if !(existingUnmasked && num.contains("*")) {
                    meta.memberNumber = num
                }
            }
            if let tier = snapshot.tierName, !tier.isEmpty { meta.eliteTier = tier }
            if let qm = snapshot.qualifyingMiles {
                meta.qualifyingMiles = ScaledQuantity(double: qm, unit: .miles)
            }
            if let qmTarget = snapshot.qualifyingMilesTarget, qmTarget > 0 {
                meta.qualifyingMilesTarget = ScaledQuantity(double: qmTarget, unit: .miles)
            }
            if let qs = snapshot.qualifyingSegments {
                meta.qualifyingSegments = ScaledQuantity(double: qs, unit: .count)
            }
            if let qsTarget = snapshot.qualifyingSegmentsTarget, qsTarget > 0 {
                meta.qualifyingSegmentsTarget = ScaledQuantity(double: qsTarget, unit: .count)
            }
            if let lifetime = snapshot.lifetimeQualifyingMiles {
                meta.lifetimeQualifyingMiles = ScaledQuantity(double: lifetime, unit: .miles)
            }
            let issuer = snapshot.issuerName ?? existing.issuer
            if meta.accountTimeZone == nil {
                meta.accountTimeZone = AirlineMileageCatalog.preset(for: issuer)?.timeZoneIdentifier ?? "Asia/Shanghai"
            }

            let tz = meta.accountTimeZone.flatMap(TimeZone.init(identifier:))
                ?? AirlineMileageCatalog.timeZone(for: issuer)
            let buckets: [EntitlementBucket] = snapshot.expiringBatches.map { b in
                let expCivil = CalendarPlanner.civilDate(of: b.expireDate, in: tz)
                let label = b.note.isEmpty ? "\(expCivil.isoString) 到期里程" : b.note
                return EntitlementBucket(
                    label: label,
                    quantity: ScaledQuantity(double: b.milesAmount, unit: .miles),
                    expiresAt: expCivil
                )
            }
            // Pass an empty array when an official expiry endpoint authoritatively confirmed 0 expiring batches,
            // clearing stale buckets and lifting `redeemableBatchesPendingVerification`.
            let redeemableBatches: [EntitlementBucket]? = (snapshot.expiryBatchesVerified || !buckets.isEmpty) ? buckets : nil

            do {
                _ = try walletRepo.recordAirlineRefresh(
                    basedOn: existing,
                    verifiedMetadata: meta,
                    redeemableBatches: redeemableBatches,
                    availableMiles: snapshot.availableBalance.map { ScaledQuantity(double: $0, unit: .miles) },
                    now: nowISO
                )
                return
            } catch WriteConflict.stale where attempt == 0 {
                continue
            }
        }
    }

    private func isCredentialSuperseded(
        entitlementId: String,
        baselineCapturedAt: Date,
        requireStorePresence: Bool
    ) -> Bool {
        guard let latest = credentialStore.load(entitlementId: entitlementId) else {
            return requireStorePresence
        }
        return latest.capturedAt > baselineCapturedAt
    }

    private static func isTimestamp(_ current: String, newerThan baseline: String?) -> Bool {
        guard let baseline else { return true }
        if current == baseline { return false }
        if let curDate = ISO8601Timestamp.date(from: current),
           let baseDate = ISO8601Timestamp.date(from: baseline) {
            return curDate > baseDate
        }
        return current > baseline
    }

    private func markSessionNeedsReauthIfCurrent(
        entitlementId: String,
        expectedCredentialCapturedAt: Date?,
        requireStorePresence: Bool,
        baselineRefreshedAt: String?,
        checkBaselineRefreshedAt: Bool,
        nowISO: String
    ) throws -> Bool {
        if let expectedCredentialCapturedAt,
           isCredentialSuperseded(
               entitlementId: entitlementId,
               baselineCapturedAt: expectedCredentialCapturedAt,
               requireStorePresence: requireStorePresence
           ) {
            return false
        }
        for attempt in 0..<2 {
            guard let existing = try walletRepo.fetchEntitlement(id: entitlementId),
                  existing.deletedAt == nil else {
                return false
            }
            if checkBaselineRefreshedAt,
               let currentRefreshedAt = existing.airlineMetadata.lastRefreshedAt,
               Self.isTimestamp(currentRefreshedAt, newerThan: baselineRefreshedAt) {
                return false
            }
            do {
                _ = try walletRepo.recordAirlineRefresh(basedOn: existing, verifiedMetadata: nil, now: nowISO)
                return true
            } catch WriteConflict.stale where attempt == 0 {
                continue
            }
        }
        return false
    }
}
