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

    public func cookieHeader(for url: URL, now: Date = Date()) -> String {
        let matching = cookies
            .filter { $0.matches(url: url, now: now) }
            .sorted { lhs, rhs in
                if lhs.path.count != rhs.path.count { return lhs.path.count < rhs.path.count }
                return lhs.domain.count < rhs.domain.count
            }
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
        now: Date = Date()
    ) async throws -> (outcome: AirlineDirectAPIRefreshOutcome, updatedCredential: AirlineAuthSessionCredential?) {
        let loadedCred = explicitCredential ?? credentialStore.load(entitlementId: entitlementId)
        guard let credential = loadedCred else {
            return (
                .needsWebLogin(reason: "尚未登录该航司官网，请先登录提取凭证"),
                nil
            )
        }

        let (outcome, updatedCred) = await client.refresh(credential: credential, timeoutSeconds: 20)

        // Only persist rolling Set-Cookie updates on a verified `.success` so logout/expired
        // responses (e.g. `Max-Age=0` cookie-clearing headers) never corrupt the saved Keychain session.
        if persistCredential, case .success = outcome {
            try? credentialStore.save(updatedCred, entitlementId: entitlementId)
        }

        let nowISO = ISO8601Timestamp.string(from: now)
        switch outcome {
        case .success(let snapshot, _, _):
            try applySnapshot(snapshot, entitlementId: entitlementId, nowISO: nowISO)

        case .tokenExpired:
            try markSessionNeedsReauth(entitlementId: entitlementId, nowISO: nowISO)

        case .needsWebLogin:
            // Only flip `sessionNeedsReauth` when an account previously had an established session or refresh.
            if let existing = try walletRepo.fetchEntitlement(id: entitlementId),
               existing.airlineMetadata.lastRefreshedAt != nil || !credential.cookies.isEmpty || !credential.authHeaders.isEmpty {
                try markSessionNeedsReauth(entitlementId: entitlementId, nowISO: nowISO)
            }

        case .failed:
            break
        }

        return (outcome, updatedCred)
    }

    /// Sends a lightweight keep-alive probe for short-idle airline sessions (e.g. Air China),
    /// persisting refreshed rolling cookies on `.alive` and marking `sessionNeedsReauth` on `.expired`.
    @discardableResult
    public func keepAliveAccount(
        entitlementId: String,
        credential explicitCredential: AirlineAuthSessionCredential? = nil,
        persistCredential: Bool = true,
        now: Date = Date()
    ) async throws -> AirlineSessionKeepAliveOutcome {
        guard let existing = try walletRepo.fetchEntitlement(id: entitlementId),
              existing.deletedAt == nil,
              !existing.airlineMetadata.sessionNeedsReauth else {
            return .skipped
        }
        guard let credential = explicitCredential ?? credentialStore.load(entitlementId: entitlementId) else {
            return .skipped
        }
        let (outcome, updatedCred) = await client.keepAlive(credential: credential, timeoutSeconds: 12)
        switch outcome {
        case .alive:
            if persistCredential, updatedCred.cookies != credential.cookies {
                try? credentialStore.save(updatedCred, entitlementId: entitlementId)
            }
        case .expired:
            try markSessionNeedsReauth(entitlementId: entitlementId, nowISO: ISO8601Timestamp.string(from: now))
        case .skipped, .failed:
            break
        }
        return outcome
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
            if meta.accountTimeZone == nil {
                let issuer = snapshot.issuerName ?? existing.issuer
                meta.accountTimeZone = AirlineMileageCatalog.preset(for: issuer)?.timeZoneIdentifier ?? "Asia/Shanghai"
            }

            let tz = meta.accountTimeZone.flatMap(TimeZone.init(identifier:)) ?? AirlineJSONParser.isoCalendar().timeZone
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

    private func markSessionNeedsReauth(entitlementId: String, nowISO: String) throws {
        for attempt in 0..<2 {
            guard let existing = try walletRepo.fetchEntitlement(id: entitlementId) else { return }
            do {
                _ = try walletRepo.recordAirlineRefresh(basedOn: existing, verifiedMetadata: nil, now: nowISO)
                return
            } catch WriteConflict.stale where attempt == 0 {
                continue
            }
        }
    }
}
