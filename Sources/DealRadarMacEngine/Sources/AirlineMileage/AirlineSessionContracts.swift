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
        var deduped: [String: String] = [:]
        var orderedNames: [String] = []
        for cookie in cookies where cookie.matches(url: url, now: now) {
            if deduped[cookie.name] == nil { orderedNames.append(cookie.name) }
            deduped[cookie.name] = cookie.value
        }
        return orderedNames.compactMap { name in
            guard let value = deduped[name] else { return nil }
            return "\(name)=\(value)"
        }.joined(separator: "; ")
    }

    public mutating func mergeResponseCookies(_ incoming: [HTTPCookie]) {
        guard !incoming.isEmpty else { return }
        for cookie in incoming {
            let stored = StoredHTTPCookie(from: cookie)
            if let idx = cookies.firstIndex(where: { $0.name == stored.name && $0.domain == stored.domain && $0.path == stored.path }) {
                cookies[idx] = stored
            } else {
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
    public var memberNumberMasked: String?
    public var availableBalance: Double?
    public var signedDelta: Double?
    public var qualifyingSegments: Double?
    public var qualifyingMiles: Double?
    public var expiringBatches: [ParsedMileageExpiryBatch]
    public var summaryNote: String

    public init(
        issuerName: String? = nil,
        programName: String? = nil,
        tierName: String? = nil,
        memberNumberMasked: String? = nil,
        availableBalance: Double? = nil,
        signedDelta: Double? = nil,
        qualifyingSegments: Double? = nil,
        qualifyingMiles: Double? = nil,
        expiringBatches: [ParsedMileageExpiryBatch] = [],
        summaryNote: String = ""
    ) {
        self.issuerName = issuerName
        self.programName = programName
        self.tierName = tierName
        self.memberNumberMasked = memberNumberMasked
        self.availableBalance = availableBalance
        self.signedDelta = signedDelta
        self.qualifyingSegments = qualifyingSegments.map { max(0, $0) }
        self.qualifyingMiles = qualifyingMiles.map { max(0, $0) }
        self.expiringBatches = expiringBatches
        self.summaryNote = summaryNote
    }

    public var hasUsefulData: Bool {
        availableBalance != nil
            || signedDelta != nil
            || qualifyingSegments != nil
            || qualifyingMiles != nil
            || !expiringBatches.isEmpty
    }
}

public enum AirlineDirectAPIRefreshOutcome: Sendable {
    case success(snapshot: ParsedMileageSnapshot, endpointCount: Int, elapsedMs: Int)
    case tokenExpired(reason: String)
    case needsWebLogin(reason: String)
    case failed(String)
}

public protocol AirlineMileageDirectClient: Sendable {
    func refresh(
        credential: AirlineAuthSessionCredential,
        timeoutSeconds: TimeInterval
    ) async -> (outcome: AirlineDirectAPIRefreshOutcome, updatedCredential: AirlineAuthSessionCredential)
}

// MARK: - Mac Keychain Store & WalletRepository Bridge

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

/// Mac-only bridge applying official airline API replay snapshots directly into `WalletRepository`.
public final class AirlineMileageRefreshService: Sendable {
    private let walletRepo: WalletRepository
    private let client: any AirlineMileageDirectClient

    public init(
        walletRepository: WalletRepository,
        client: any AirlineMileageDirectClient = LiveAirlineMileageDirectClient()
    ) {
        self.walletRepo = walletRepository
        self.client = client
    }

    public func refreshAccount(
        entitlementId: String,
        credential: AirlineAuthSessionCredential,
        now: Date = Date()
    ) async throws -> (outcome: AirlineDirectAPIRefreshOutcome, updatedCredential: AirlineAuthSessionCredential) {
        let (outcome, updatedCred) = await client.refresh(credential: credential, timeoutSeconds: 20)
        let nowISO = ISO8601Timestamp.string(from: now)

        guard let existing = try walletRepo.fetchEntitlement(id: entitlementId) else {
            return (outcome, updatedCred)
        }
        var meta = existing.airlineMetadata

        switch outcome {
        case .success(let snapshot, _, _):
            if let prog = snapshot.programName, !prog.isEmpty { meta.programName = prog }
            if let num = snapshot.memberNumberMasked, !num.isEmpty { meta.memberNumber = num }
            if let tier = snapshot.tierName, !tier.isEmpty { meta.eliteTier = tier }
            if let qm = snapshot.qualifyingMiles {
                meta.qualifyingMiles = ScaledQuantity(double: qm, unit: .miles)
            }
            if let qs = snapshot.qualifyingSegments {
                meta.qualifyingSegments = ScaledQuantity(double: qs, unit: .count)
            }
            meta.lastRefreshedAt = nowISO
            meta.sessionNeedsReauth = false

            let buckets: [EntitlementBucket] = snapshot.expiringBatches.map { b in
                let expCivil = ISO8601Timestamp.civilDate(from: ISO8601Timestamp.string(from: b.expireDate))
                let label = b.note.isEmpty ? "\(expCivil?.isoString ?? "") 到期里程" : b.note
                return EntitlementBucket(
                    label: label,
                    quantity: ScaledQuantity(double: b.milesAmount, unit: .miles),
                    expiresAt: expCivil
                )
            }

            let checkpointMinor = snapshot.availableBalance.map {
                ScaledQuantity(double: $0, unit: .miles).minorUnits
            } ?? (BalanceCalculator.remainingBalance(from: existing.logs)?.minorUnits ?? 0)

            let ckpt = EntitlementLogEntry(
                kind: .balanceCheckpoint,
                deltaMinorUnits: checkpointMinor,
                unit: .miles,
                effectiveAt: nowISO,
                origin: .airlineAPI,
                createdAt: nowISO
            )
            _ = try walletRepo.recordBalanceCheckpoint(
                entitlementId: entitlementId,
                checkpoint: ckpt,
                buckets: buckets,
                airlineMetadata: meta,
                isUserCalibration: false,
                now: nowISO
            )

        case .tokenExpired, .needsWebLogin:
            meta.sessionNeedsReauth = true
            let currentMinor = BalanceCalculator.remainingBalance(from: existing.logs)?.minorUnits ?? 0
            let ckpt = EntitlementLogEntry(
                kind: .balanceCheckpoint,
                deltaMinorUnits: currentMinor,
                unit: .miles,
                effectiveAt: nowISO,
                origin: .airlineAPI,
                createdAt: nowISO
            )
            _ = try walletRepo.recordBalanceCheckpoint(
                entitlementId: entitlementId,
                checkpoint: ckpt,
                buckets: nil,
                airlineMetadata: meta,
                isUserCalibration: false,
                now: nowISO
            )

        case .failed:
            break
        }

        return (outcome, updatedCred)
    }
}
