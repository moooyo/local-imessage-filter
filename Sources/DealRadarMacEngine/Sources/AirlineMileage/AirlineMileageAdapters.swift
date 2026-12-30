import DealRadarCore
import Foundation

/// Structured result returned by an airline adapter when parsing an API JSON or HTML payload.
public enum AirlineAdapterParseResult: Sendable {
    /// The adapter recognized the payload and produced a normalized snapshot (including authoritative empty expiry lists).
    case parsed(ParsedMileageSnapshot)
    /// The adapter recognized a transient server/business error (e.g. `A500`, `code=99`, `5001`, `SYSTEM_ERROR`, non-auth `errors`).
    /// Callers must NOT fall back to generic parsing and must NOT misclassify this as `.tokenExpired`.
    case transientError(String)
    /// The adapter recognized a non-data/ignored payload (e.g. `checkLogin` or unauthenticated payload); do NOT fall back to generic parsing.
    case ignored
    /// The payload shape is unknown to this adapter; callers may fall back to the generic JSON parser.
    case unrecognized
}

/// Lightweight keep-alive settings for airline portals whose server-side web session expires quickly when idle.
public struct AirlineSessionKeepAlive: Hashable, Sendable {
    public let urlString: String
    public let ssoRenewURLString: String?
    public let intervalSeconds: TimeInterval

    public init(urlString: String, ssoRenewURLString: String? = nil, intervalSeconds: TimeInterval = 600) {
        self.urlString = urlString
        self.ssoRenewURLString = ssoRenewURLString
        self.intervalSeconds = intervalSeconds
    }
}

/// Per-airline direct API adapter defining domain allowlists, known official portal endpoints,
/// request decoration (e.g. CSRF/channel headers), session-expiry detection, and exact JSON field parsers.
public protocol AirlineMileageAdapter: Sendable {
    var issuerName: String { get }
    var allowedRootDomains: [String] { get }
    /// URL path / query substrings used by the WebView passive capture hook and credential builder
    /// to identify this airline's mileage, balance, profile, and expiry endpoints.
    var endpointMatchPatterns: [String] { get }

    /// Optional lightweight keep-alive probe for short-idle web sessions (e.g. Air China ~15–20 min idle timeout).
    var sessionKeepAlive: AirlineSessionKeepAlive? { get }

    /// Returns `true` for intermediate silent OAuth2 / SSO handshake URLs that `URLSession` may follow
    /// to renew a short-lived portal session cookie before declaring the session expired.
    func allowsSilentSSORedirect(to url: URL) -> Bool

    /// Returns known official zero-argument (or standard-body) endpoints that can be queried directly
    /// once the user has an authenticated cookie/token session, even if the user did not manually visit
    /// every sub-page inside the login WebView.
    func defaultEndpoints(for credential: AirlineAuthSessionCredential) -> [AirlineCapturedEndpoint]

    /// Applies airline-specific dynamic headers (such as reflecting a CSRF cookie into a request header)
    /// before issuing a direct `URLSession` replay request.
    func decorateRequest(
        _ request: inout URLRequest,
        endpoint: AirlineCapturedEndpoint,
        credential: AirlineAuthSessionCredential
    )

    /// Detects airline-specific unauthenticated / expired-session responses beyond generic HTTP 401/403 checks.
    func isAuthExpiredResponse(statusCode: Int, finalURL: URL?, bodyText: String) -> Bool

    /// Parses a JSON object returned by one of this airline's official endpoints into a normalized snapshot.
    func parseJSONResponse(
        _ jsonObject: Any,
        from endpointURL: URL?,
        referenceDate: Date
    ) -> AirlineAdapterParseResult

    /// Declarative exact-XPath HTML parsing spec executed against macOS native `XMLDocument` (libxml2).
    var htmlXPathSpec: AirlineHTMLXPathSpec? { get }

    /// Normalizes a raw tier string extracted via `htmlXPathSpec.tierNameXPaths`.
    func normalizeHTMLTier(_ rawTier: String) -> String?

    /// Parses an authenticated HTML document (server-rendered page or live rendered `WKWebView` DOM)
    /// using the adapter's exact `htmlXPathSpec` via `XMLDocument` + XPath.
    func parseHTMLResponse(
        _ html: String,
        from endpointURL: URL?,
        referenceDate: Date
    ) -> AirlineAdapterParseResult
}

public extension AirlineMileageAdapter {
    var sessionKeepAlive: AirlineSessionKeepAlive? { nil }

    var htmlXPathSpec: AirlineHTMLXPathSpec? { nil }

    func normalizeHTMLTier(_ rawTier: String) -> String? {
        let trimmed = rawTier.trimmingCharacters(in: .whitespacesAndNewlines)
        return (!trimmed.isEmpty && trimmed.count <= 16) ? trimmed : nil
    }

    func allowsSilentSSORedirect(to url: URL) -> Bool { false }

    func defaultEndpoints(for credential: AirlineAuthSessionCredential) -> [AirlineCapturedEndpoint] { [] }

    func decorateRequest(
        _ request: inout URLRequest,
        endpoint: AirlineCapturedEndpoint,
        credential: AirlineAuthSessionCredential
    ) {}

    func isAuthExpiredResponse(statusCode: Int, finalURL: URL?, bodyText: String) -> Bool {
        false
    }

    func parseJSONResponse(
        _ jsonObject: Any,
        from endpointURL: URL?,
        referenceDate: Date
    ) -> AirlineAdapterParseResult {
        .unrecognized
    }

    func parseHTMLResponse(
        _ html: String,
        from endpointURL: URL?,
        referenceDate: Date
    ) -> AirlineAdapterParseResult {
        guard let spec = htmlXPathSpec else { return .unrecognized }
        return AirlineHTMLXPathEvaluator.parse(
            html: html,
            from: endpointURL,
            spec: spec,
            issuerName: issuerName,
            normalizeTier: { normalizeHTMLTier($0) },
            referenceDate: referenceDate
        )
    }

    func matchesKnownEndpoint(_ urlString: String) -> Bool {
        let lowered = urlString.lowercased()
        return endpointMatchPatterns.contains { lowered.contains($0.lowercased()) }
    }

    var governingTimeZone: TimeZone {
        AirlineMileageCatalog.timeZone(for: issuerName)
    }

    /// Returns `true` when `url` is a dedicated multi-month/full expiry endpoint whose failure
    /// should prevent homepage/summary zero-expiry figures from wiping previously verified future batches.
    func isDedicatedExpiryEndpoint(_ url: URL) -> Bool {
        let lower = url.path.lowercased()
        return lower.contains("prefailure")
            || lower.contains("expiring")
            || lower.contains("expiry")
            || lower.contains("expire")
            || lower.contains("validdatelist")
            || lower.contains("milesdetails")
            || lower.contains("miles-details")
            || lower.contains("/mileage/manage/query")
    }
}

// MARK: - Adapter Registry & Safe Root Domain Extraction

public enum AirlineMileageAdapterRegistry {
    /// Common two-label public suffixes where the registrable root domain requires 3 labels (e.g. `ana.co.jp`, `airchina.com.cn`).
    private static let twoLabelPublicSuffixes: Set<String> = [
        "co.jp", "ne.jp", "or.jp", "ac.jp", "go.jp",
        "com.cn", "net.cn", "org.cn", "gov.cn", "edu.cn",
        "com.hk", "org.hk", "net.hk",
        "com.tw", "org.tw", "net.tw",
        "co.uk", "org.uk", "ac.uk",
        "com.au", "net.au", "org.au",
        "com.sg", "co.kr", "com.my", "co.nz", "com.br"
    ]

    private static let adaptersByCanonicalIssuer: [String: any AirlineMileageAdapter] = {
        let list: [any AirlineMileageAdapter] = [
            AirChinaMileageAdapter(),
            ChinaEasternMileageAdapter(),
            ChinaSouthernMileageAdapter(),
            JuneyaoAirMileageAdapter(),
            HainanAirMileageAdapter(),
            XiamenAirMileageAdapter(),
            ShenzhenAirMileageAdapter(),
            SichuanAirMileageAdapter(),
            SpringAirMileageAdapter(),
            CathayPacificMileageAdapter(),
            ANAMileageAdapter()
        ]
        return Dictionary(uniqueKeysWithValues: list.map { ($0.issuerName, $0) })
    }()

    public static func adapter(for issuerName: String) -> any AirlineMileageAdapter {
        let canonical = IssuerRegistry.matchKnownIssuer(rawIssuer: issuerName)?.canonicalName ?? issuerName
        if let known = adaptersByCanonicalIssuer[canonical] {
            return known
        }
        let preset = AirlineMileageCatalog.preset(for: canonical)
        let domains: [String]
        if let host = preset?.portalURL?.host?.lowercased(),
           let root = registrableRootDomain(forHost: host) {
            domains = [root]
        } else {
            domains = []
        }
        return GenericAirlineMileageAdapter(
            issuerName: canonical,
            allowedRootDomains: domains,
            endpointMatchPatterns: preset?.apiMatchHints ?? []
        )
    }

    /// Extracts the registrable root domain for a hostname while respecting two-label public suffixes
    /// (e.g. `www.ana.co.jp` -> `ana.co.jp`, `ffp.airchina.com.cn` -> `airchina.com.cn`, `www.ceair.com` -> `ceair.com`).
    public static func registrableRootDomain(forHost rawHost: String) -> String? {
        let host = rawHost.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "."))
            .lowercased()
        guard !host.isEmpty else { return nil }
        let labels = host.split(separator: ".").map(String.init)
        guard labels.count >= 2 else { return host }
        let lastTwo = labels.suffix(2).joined(separator: ".")
        if twoLabelPublicSuffixes.contains(lastTwo) {
            guard labels.count >= 3 else { return nil }
            return labels.suffix(3).joined(separator: ".")
        }
        return lastTwo
    }

    /// Combines an airline's preset `apiMatchHints` with its adapter's `endpointMatchPatterns` (deduplicated).
    public static func captureMatchHints(for issuerName: String) -> [String] {
        let canonical = IssuerRegistry.matchKnownIssuer(rawIssuer: issuerName)?.canonicalName ?? issuerName
        let adapter = adapter(for: canonical)
        let presetHints = AirlineMileageCatalog.preset(for: canonical)?.apiMatchHints ?? []
        var seen = Set<String>()
        var result: [String] = []
        for raw in adapter.endpointMatchPatterns + presetHints {
            let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !clean.isEmpty, seen.insert(clean).inserted else { continue }
            result.append(clean)
        }
        return result
    }
}

// MARK: - Shared Adapter Parsing Helpers

enum AirlineAdapterParsingHelpers {
    static func number(from value: Any?) -> Double? {
        guard let value else { return nil }
        if let n = value as? NSNumber {
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return nil }
            let d = n.doubleValue
            return d.isFinite ? d : nil
        }
        if let d = value as? Double { return d.isFinite ? d : nil }
        if let i = value as? Int { return Double(i) }
        if let s = value as? String {
            let cleaned = s.replacingOccurrences(of: ",", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleaned.isEmpty, let d = Double(cleaned), d.isFinite else { return nil }
            return d
        }
        return nil
    }

    static func firstNumber(in dict: [String: Any], keys: [String]) -> Double? {
        for key in keys {
            if let value = number(from: dict[key]) {
                return value
            }
        }
        return nil
    }

    static func string(from value: Any?) -> String? {
        if let s = value as? String {
            let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        if let n = value as? NSNumber {
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return nil }
            return n.stringValue
        }
        return nil
    }

    static func bool(from value: Any?) -> Bool? {
        if let b = value as? Bool { return b }
        if let n = value as? NSNumber {
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return n.boolValue }
            if n.intValue == 0 { return false }
            if n.intValue == 1 { return true }
        }
        if let s = value as? String {
            switch s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "true", "1", "yes": return true
            case "false", "0", "no": return false
            default: return nil
            }
        }
        return nil
    }

    static func normalizeMemberNumber(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let compact = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "-", with: "")
        guard !compact.isEmpty, compact.count <= 28 else { return nil }
        let digits = compact.filter(\.isNumber)
        guard digits.count >= 4 else { return nil }
        let allowed = compact.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "*") }
        return allowed ? compact.uppercased() : nil
    }

    static func dayKey(for date: Date, calendar cal: Calendar) -> String {
        let comps = cal.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", comps.year ?? 0, comps.month ?? 0, comps.day ?? 0)
    }

    static func endOfCurrentMonth(for date: Date, timeZone: TimeZone? = nil) -> Date? {
        let cal = timeZone.map { AirlineJSONParser.calendar(for: $0) } ?? AirlineJSONParser.isoCalendar()
        guard let interval = cal.dateInterval(of: .month, for: date) else { return nil }
        return interval.end.addingTimeInterval(-1)
    }

    /// Sums multiple expiry rows sharing the same local calendar day within a single endpoint response
    /// (e.g. XiamenAir returning separate rows expiring on `2027-12-31`).
    static func sumBatchesByDay(
        _ batches: [ParsedMileageExpiryBatch],
        timeZone: TimeZone? = nil
    ) -> [ParsedMileageExpiryBatch] {
        let cal = timeZone.map { AirlineJSONParser.calendar(for: $0) } ?? AirlineJSONParser.isoCalendar()
        var byDay: [String: ParsedMileageExpiryBatch] = [:]
        for batch in batches where batch.milesAmount > 0 {
            let key = dayKey(for: batch.expireDate, calendar: cal)
            if var existing = byDay[key] {
                existing.milesAmount += batch.milesAmount
                if existing.note.isEmpty && !batch.note.isEmpty {
                    existing.note = batch.note
                }
                byDay[key] = existing
            } else {
                byDay[key] = batch
            }
        }
        return byDay.values.sorted { $0.expireDate < $1.expireDate }
    }

    /// Deduplicates overlapping batches across multiple endpoints by taking the maximum amount per local calendar day.
    static func mergeBatches(
        _ batches: [ParsedMileageExpiryBatch],
        timeZone: TimeZone? = nil
    ) -> [ParsedMileageExpiryBatch] {
        let cal = timeZone.map { AirlineJSONParser.calendar(for: $0) } ?? AirlineJSONParser.isoCalendar()
        var byDay: [String: ParsedMileageExpiryBatch] = [:]
        for batch in batches where batch.milesAmount > 0 {
            let key = dayKey(for: batch.expireDate, calendar: cal)
            if let existing = byDay[key] {
                if batch.milesAmount > existing.milesAmount {
                    byDay[key] = batch
                }
            } else {
                byDay[key] = batch
            }
        }
        return byDay.values.sorted { $0.expireDate < $1.expireDate }
    }

    /// Merges multiple per-endpoint snapshots collected in a single refresh cycle.
    /// Preserves the first non-nil authoritative balance, qualifying segments/miles, tier, and masked card number,
    /// resolves cross-endpoint rolling expiry dates against `max(0, balance - sumOfFixedBatches)`, and deduplicates
    /// overlapping fixed expiry batches across endpoints by calendar day in the airline's governing timezone.
    static func mergeSnapshots(_ snapshots: [ParsedMileageSnapshot], issuerName: String) -> ParsedMileageSnapshot {
        let timeZone = AirlineMileageCatalog.timeZone(for: issuerName)
        let cal = AirlineJSONParser.calendar(for: timeZone)
        var balance: Double?
        var qualifyingSegments: Double?
        var qualifyingSegmentsTarget: Double?
        var qualifyingMiles: Double?
        var qualifyingMilesTarget: Double?
        var lifetimeQualifyingMiles: Double?
        var tierName: String?
        var memberNumber: String?
        var allBatches: [ParsedMileageExpiryBatch] = []
        var expiryBatchesVerified = false
        var rollingExpiryDate: Date?
        var rollingExpiryNote: String?

        for snap in snapshots {
            if balance == nil, let b = snap.availableBalance {
                balance = b
            }
            if qualifyingSegments == nil, let seg = snap.qualifyingSegments {
                qualifyingSegments = seg
            }
            if qualifyingSegmentsTarget == nil, let segTarget = snap.qualifyingSegmentsTarget {
                qualifyingSegmentsTarget = segTarget
            }
            if qualifyingMiles == nil, let qm = snap.qualifyingMiles {
                qualifyingMiles = qm
            }
            if qualifyingMilesTarget == nil, let qmTarget = snap.qualifyingMilesTarget {
                qualifyingMilesTarget = qmTarget
            }
            if lifetimeQualifyingMiles == nil, let lqm = snap.lifetimeQualifyingMiles {
                lifetimeQualifyingMiles = lqm
            }
            if (tierName ?? "").isEmpty, let t = snap.tierName, !t.isEmpty {
                tierName = t
            }
            if let m = snap.memberNumber, !m.isEmpty {
                let existingUnmasked = memberNumber.map { !$0.isEmpty && !$0.contains("*") } ?? false
                if (memberNumber ?? "").isEmpty || (!existingUnmasked && !m.contains("*")) {
                    memberNumber = m
                }
            }
            if snap.expiryBatchesVerified || !snap.expiringBatches.isEmpty {
                expiryBatchesVerified = true
            }
            if rollingExpiryDate == nil, let rd = snap.rollingExpiryDate {
                rollingExpiryDate = rd
                rollingExpiryNote = snap.rollingExpiryNote
            }
        }

        for snap in snapshots {
            if let snapRollingDate = snap.rollingExpiryDate,
               let snapBalance = snap.availableBalance, snapBalance > 0,
               balance != nil {
                let rollingDay = dayKey(for: snapRollingDate, calendar: cal)
                let expectedNote = snap.rollingExpiryNote ?? "滚动保活到期截止日"
                for batch in snap.expiringBatches {
                    let isInferredRolling = dayKey(for: batch.expireDate, calendar: cal) == rollingDay
                        && batch.note == expectedNote
                    if !isInferredRolling {
                        allBatches.append(batch)
                    }
                }
            } else {
                allBatches.append(contentsOf: snap.expiringBatches)
            }
        }

        var mergedBatches = mergeBatches(allBatches, timeZone: timeZone)

        if let rollingDate = rollingExpiryDate,
           let balance, balance > 0, balance <= 100_000_000 {
            let rollingDay = dayKey(for: rollingDate, calendar: cal)
            let alreadyCovered = mergedBatches.contains { dayKey(for: $0.expireDate, calendar: cal) == rollingDay }
            if !alreadyCovered {
                let fixedSum = mergedBatches.reduce(0.0) { $0 + $1.milesAmount }
                let remaining = max(0, balance - fixedSum)
                if remaining > 0 {
                    mergedBatches.append(ParsedMileageExpiryBatch(
                        expireDate: rollingDate,
                        milesAmount: remaining,
                        note: rollingExpiryNote ?? "滚动保活到期截止日"
                    ))
                    mergedBatches.sort { $0.expireDate < $1.expireDate }
                }
            }
            expiryBatchesVerified = true
        }
        var parts: [String] = []
        if let balance {
            parts.append("余额 \(Int(balance.rounded()))")
        }
        if let qualifyingMiles {
            parts.append("定级 \(Int(qualifyingMiles.rounded())) 公里")
        }
        if let qualifyingSegments {
            let segStr = abs(qualifyingSegments.rounded() - qualifyingSegments) < 0.05
                ? "\(Int(qualifyingSegments.rounded()))"
                : String(format: "%.1f", qualifyingSegments)
            parts.append("\(segStr) 航段")
        }
        if !mergedBatches.isEmpty {
            parts.append("\(mergedBatches.count) 批到期明细")
        }

        return ParsedMileageSnapshot(
            issuerName: issuerName,
            programName: AirlineMileageCatalog.preset(for: issuerName)?.programName,
            tierName: tierName,
            memberNumber: memberNumber,
            availableBalance: balance,
            qualifyingSegments: qualifyingSegments,
            qualifyingSegmentsTarget: qualifyingSegmentsTarget,
            qualifyingMiles: qualifyingMiles,
            qualifyingMilesTarget: qualifyingMilesTarget,
            lifetimeQualifyingMiles: lifetimeQualifyingMiles,
            expiringBatches: mergedBatches,
            expiryBatchesVerified: expiryBatchesVerified,
            rollingExpiryDate: rollingExpiryDate,
            rollingExpiryNote: rollingExpiryNote,
            summaryNote: parts.joined(separator: " · ")
        )
    }
}

// MARK: - 1. Air China (PhoenixMiles / ffp.airchina.com.cn)

/// Official PhoenixMiles portal adapter derived from `ffp.airchina.com.cn` production scripts:
/// - `POST /apigateway/user/jsonapi/LoginInfo` -> `body.mileageBlance` (note official spelling),
///   `body.mileageExpiring` (expiring this month), `body.memberNumber`, `body.memberGrade`, `body.yuanEMemberLabel`.
/// - `GET /app/memberInfo` (JSONP) -> `isLogin` / `login` session status.
/// - `/app/mileage/member/queryMileagePreFailure` -> pre-failure expiry breakdown when visited.
public struct AirChinaMileageAdapter: AirlineMileageAdapter {
    public let issuerName = "中国国航"
    public let allowedRootDomains = ["airchina.com.cn", "airchina.com"]
    public let endpointMatchPatterns = [
        "/jsonapi/logininfo",
        "/apigateway/user/",
        "/app/memberinfo",
        "querymileageprefailure",
        "billcyclelist",
        "mileage"
    ]

    public static let memberCenterURL = "https://ffp.airchina.com.cn/app/index/member/"
    public static let preFailureURL = "https://ffp.airchina.com.cn/app/mileage/member/queryMileagePreFailure"
    public static let loginInfoURL = "https://ffp.airchina.com.cn/apigateway/user/jsonapi/LoginInfo"
    public static let memberInfoURL = "https://ffp.airchina.com.cn/app/memberInfo"

    public init() {}

    public var sessionKeepAlive: AirlineSessionKeepAlive? {
        AirlineSessionKeepAlive(
            urlString: Self.memberInfoURL,
            ssoRenewURLString: Self.memberCenterURL,
            intervalSeconds: 600
        )
    }

    public func allowsSilentSSORedirect(to url: URL) -> Bool {
        let host = url.host?.lowercased() ?? ""
        let path = url.path.lowercased()
        if host == "ffp.airchina.com.cn" {
            return path == "/app/login/member"
                || path == "/app/login/member/"
                || path.hasPrefix("/app/login/member/callback")
        }
        if host == "login.airchina.com.cn" {
            return path.hasPrefix("/oauth2/authorize")
        }
        return false
    }

    public func defaultEndpoints(for credential: AirlineAuthSessionCredential) -> [AirlineCapturedEndpoint] {
        guard !credential.cookies.isEmpty || !credential.authHeaders.isEmpty else { return [] }
        let jsonHeaders = [
            "Accept": "application/json, text/plain, */*",
            "Referer": Self.memberCenterURL
        ]
        let htmlHeaders = [
            "Accept": "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8",
            "Referer": Self.memberCenterURL
        ]
        return [
            AirlineCapturedEndpoint(
                urlString: Self.memberCenterURL,
                method: "GET",
                extraHeaders: htmlHeaders
            ),
            AirlineCapturedEndpoint(
                urlString: Self.preFailureURL,
                method: "GET",
                extraHeaders: htmlHeaders
            ),
            AirlineCapturedEndpoint(
                urlString: Self.memberInfoURL,
                method: "GET",
                extraHeaders: jsonHeaders
            )
        ]
    }

    public func isAuthExpiredResponse(statusCode: Int, finalURL: URL?, bodyText: String) -> Bool {
        if let finalURL {
            let host = finalURL.host?.lowercased() ?? ""
            let path = finalURL.path.lowercased()
            if host.contains("login.airchina") || path.contains("/app/login") {
                return true
            }
        }
        let unwrapped = AirlineJSONParser.unwrapJSONP(bodyText)
        guard let data = unwrapped.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return false
        }
        if let isLogin = AirlineAdapterParsingHelpers.bool(from: dict["isLogin"]), !isLogin {
            return true
        }
        if let login = AirlineAdapterParsingHelpers.bool(from: dict["login"]), !login {
            return true
        }
        return false
    }

    public func parseJSONResponse(
        _ jsonObject: Any,
        from endpointURL: URL?,
        referenceDate: Date
    ) -> AirlineAdapterParseResult {
        guard let root = jsonObject as? [String: Any] else { return .unrecognized }
        if let isLogin = AirlineAdapterParsingHelpers.bool(from: root["isLogin"]), !isLogin {
            return .ignored
        }
        if let login = AirlineAdapterParsingHelpers.bool(from: root["login"]), !login {
            return .ignored
        }
        if let code = AirlineAdapterParsingHelpers.string(from: root["code"])?.uppercased(),
           code != "0" && code != "00" && code != "0000" && code != "200" && code != "SUCCESS" {
            return .transientError("code=\(code)")
        }

        let body = (root["body"] as? [String: Any])
            ?? (root["data"] as? [String: Any])
            ?? root

        let balance = AirlineAdapterParsingHelpers.number(from: body["mileageBlance"])
            ?? AirlineAdapterParsingHelpers.number(from: body["mileageBalance"])
            ?? AirlineAdapterParsingHelpers.number(from: body["availableMileage"])

        let candidateDicts: [[String: Any]] = {
            var dicts: [[String: Any]] = [body]
            for value in body.values {
                if let nested = value as? [String: Any] {
                    dicts.append(nested)
                } else if let arr = value as? [[String: Any]], let first = arr.first {
                    dicts.append(first)
                }
            }
            return dicts
        }()

        let segmentKeys = [
            "qualifyingSegments", "upgradeSegments", "upgradeSegment", "yearSegment",
            "segmentCount", "eliteSegments", "flightSegments", "flightSegment",
            "actualSegment", "curSegment", "levelSegment", "relegationSegment",
            "statusSegment", "gradeSegment", "baseSegment", "finishSegment",
            "completedSegment", "actualFlightCount", "segments"
        ]
        let qualifyingSegments: Double? = candidateDicts.lazy.compactMap {
            AirlineAdapterParsingHelpers.firstNumber(in: $0, keys: segmentKeys)
        }.first

        let mileKeys = [
            "qualifyingMileage", "qualifyingMiles", "upgradeMileage", "upgradeMile",
            "yearMileage", "eliteMileage", "actualMileage", "curMileage",
            "levelMileage", "flightMileage", "relegationMileage", "statusMileage",
            "gradeMileage", "baseMileage", "finishMileage", "completedMileage",
            "qualifyingKm", "flightKm", "curKm"
        ]
        let qualifyingMiles: Double? = candidateDicts.lazy.compactMap {
            AirlineAdapterParsingHelpers.firstNumber(in: $0, keys: mileKeys)
        }.first

        let lifetimeKeys = [
            "lifetimeMileage", "lifeTimeMileage", "lifetimeMiles", "lifeTimeMiles",
            "lifetimePlatinumMileage", "totalQualifyingMileage"
        ]
        let lifetimeQualifyingMiles: Double? = candidateDicts.lazy.compactMap {
            AirlineAdapterParsingHelpers.firstNumber(in: $0, keys: lifetimeKeys)
        }.first

        let memberNumber = AirlineAdapterParsingHelpers.normalizeMemberNumber(
            AirlineAdapterParsingHelpers.string(from: body["memberNumber"])
                ?? AirlineAdapterParsingHelpers.string(from: body["cardNo"])
                ?? AirlineAdapterParsingHelpers.string(from: body["ffpCardNo"])
        )

        var tierName: String?
        if AirlineAdapterParsingHelpers.number(from: body["yuanEMemberLabel"]) == 1 {
            tierName = "终身白金卡"
        } else if let rawGrade = AirlineAdapterParsingHelpers.string(from: body["memberGrade"])
            ?? AirlineAdapterParsingHelpers.string(from: body["gradeType"])
            ?? AirlineAdapterParsingHelpers.string(from: body["tierName"]) {
            tierName = mapGrade(rawGrade)
        }

        let tz = governingTimeZone
        var batches: [ParsedMileageExpiryBatch] = []
        var sawAuthoritativeExpiryArray = false
        // Pre-failure monthly breakdown arrays if captured from `queryMileagePreFailure`
        let authoritativeExpiryCandidates = [
            body["preFailureList"],
            body["expireList"]
        ]
        let listCandidates = authoritativeExpiryCandidates + [
            body["mileageList"],
            body["list"],
            root["rows"]
        ]
        for (idx, candidate) in listCandidates.enumerated() {
            if let rows = candidate as? [[String: Any]] {
                if idx < authoritativeExpiryCandidates.count {
                    sawAuthoritativeExpiryArray = true
                }
                for row in rows {
                    let date = AirlineJSONParser.parseExpiryDate(
                        fromValue: row["expireDate"] ?? row["failureDate"] ?? row["invalidDate"] ?? row["endDate"] ?? row["month"] ?? row["expireMonth"],
                        referenceDate: referenceDate,
                        timeZone: tz
                    )
                    let miles = AirlineAdapterParsingHelpers.number(
                        from: row["expireMileage"] ?? row["failureMileage"] ?? row["preFailureMileage"] ?? row["mileage"] ?? row["amount"]
                    )
                    if let date, let miles, miles > 0, miles <= 100_000_000 {
                        batches.append(ParsedMileageExpiryBatch(expireDate: date, milesAmount: miles, note: "国航预失效明细"))
                    }
                }
                if !batches.isEmpty {
                    break
                }
            }
        }

        // `LoginInfo` provides `body.mileageExpiring` for miles expiring at the end of the current month.
        // A `0` current-month figure alone does NOT prove future months have zero expiring miles.
        let expiringThisMonth = AirlineAdapterParsingHelpers.number(from: body["mileageExpiring"])
            ?? AirlineAdapterParsingHelpers.number(from: body["expiringMileage"])
        let threeMonthExpiring = AirlineAdapterParsingHelpers.number(from: body["threeMonthExpireMileage"])
            ?? AirlineAdapterParsingHelpers.number(from: body["futureThreeMonthExpireMileage"])
            ?? AirlineAdapterParsingHelpers.number(from: body["expireMileageThreeMonth"])
        if batches.isEmpty,
           let expiringThisMonth,
           expiringThisMonth > 0, expiringThisMonth <= 100_000_000,
           let endOfMonth = AirlineAdapterParsingHelpers.endOfCurrentMonth(for: referenceDate, timeZone: tz) {
            batches.append(ParsedMileageExpiryBatch(
                expireDate: endOfMonth,
                milesAmount: expiringThisMonth,
                note: "国航本月即将到期"
            ))
        }
        if threeMonthExpiring == 0 {
            sawAuthoritativeExpiryArray = true
        }

        let snap = ParsedMileageSnapshot(
            issuerName: issuerName,
            programName: "凤凰知音",
            tierName: tierName,
            memberNumber: memberNumber,
            availableBalance: balance,
            qualifyingSegments: qualifyingSegments,
            qualifyingMiles: qualifyingMiles,
            lifetimeQualifyingMiles: lifetimeQualifyingMiles,
            expiringBatches: AirlineAdapterParsingHelpers.sumBatchesByDay(batches, timeZone: tz),
            expiryBatchesVerified: sawAuthoritativeExpiryArray || !batches.isEmpty
        )
        return (snap.hasUsefulData || snap.expiryBatchesVerified || tierName != nil || memberNumber != nil)
            ? .parsed(snap)
            : .unrecognized
    }

    public var htmlXPathSpec: AirlineHTMLXPathSpec? {
        Self.sharedPhoenixXPathSpec(programName: "凤凰知音", defaultExpiryNote: "国航预失效明细", currentMonthNote: "国航本月即将到期")
    }

    public func normalizeHTMLTier(_ rawTier: String) -> String? {
        mapGrade(rawTier)
    }

    static func sharedPhoenixXPathSpec(
        programName: String,
        defaultExpiryNote: String,
        currentMonthNote: String,
        extraPageURLSubstrings: [String] = []
    ) -> AirlineHTMLXPathSpec {
        AirlineHTMLXPathSpec(
            programName: programName,
            pageURLPathSubstrings: ["/app/index/member", "querymileageprefailure"] + extraPageURLSubstrings,
            requiredPageXPaths: [
                "//div[contains(@class,'mileage')]//span[contains(@class,'balance')]",
                "//*[contains(normalize-space(.), '可用里程余额')]",
                "//*[self::h1 or self::h2 or self::h3 or self::h4 or self::title][contains(normalize-space(.), '预失效里程')]"
            ],
            loginPageXPaths: [
                "//form[contains(@action, '/app/login')]",
                "//input[@type='password']"
            ],
            balanceXPaths: [
                .init("//div[contains(@class,'mileage')]//span[contains(@class,'balance')]")
            ] + AirlineHTMLFieldXPath.labelValueGroup(forLabel: "可用里程余额")
              + AirlineHTMLFieldXPath.labelValueGroup(forLabel: "可用里程"),
            qualifyingMilesXPaths: [
                .init(
                    "//*[contains(normalize-space(.), '里程数') and not(.//*[contains(normalize-space(.), '里程数')])]/ancestor-or-self::*[not(contains(normalize-space(.), '航段数'))][position()<=3]/descendant-or-self::*[contains(normalize-space(.), '/') and not(.//*[contains(normalize-space(.), '/')])]",
                    ratioNumerator: true
                )
            ] + AirlineHTMLFieldXPath.labelValueGroup(forLabel: "定级里程") + [
                .init(
                    "//*[contains(normalize-space(.), '/') and not(.//*[contains(normalize-space(.), '/')]) and not(contains(substring-after(normalize-space(.), '/'), '/')) and number(translate(normalize-space(substring-after(normalize-space(.), '/')), ', ', '')) >= 1000 and number(translate(normalize-space(substring-before(normalize-space(.), '/')), ', ', '')) >= 0]",
                    ratioNumerator: true
                )
            ],
            qualifyingSegmentsXPaths: [
                .init(
                    "//*[contains(normalize-space(.), '航段数') and not(.//*[contains(normalize-space(.), '航段数')])]/ancestor-or-self::*[not(contains(normalize-space(.), '里程数'))][position()<=3]/descendant-or-self::*[contains(normalize-space(.), '/') and not(.//*[contains(normalize-space(.), '/')])]",
                    ratioNumerator: true
                )
            ] + AirlineHTMLFieldXPath.labelValueGroup(forLabel: "定级航段") + [
                .init(
                    "//*[contains(normalize-space(.), '/') and not(.//*[contains(normalize-space(.), '/')]) and not(contains(substring-after(normalize-space(.), '/'), '/')) and number(translate(normalize-space(substring-after(normalize-space(.), '/')), ', ', '')) >= 5 and number(translate(normalize-space(substring-after(normalize-space(.), '/')), ', ', '')) <= 300 and number(translate(normalize-space(substring-before(normalize-space(.), '/')), ', ', '')) >= 0 and number(translate(normalize-space(substring-before(normalize-space(.), '/')), ', ', '')) < 1900]",
                    ratioNumerator: true
                )
            ],
            lifetimeQualifyingMilesXPaths: AirlineHTMLFieldXPath.labelValueGroup(forLabel: "中国国航终身白金卡里程")
                + AirlineHTMLFieldXPath.labelValueGroup(forLabel: "终身白金卡里程"),
            tierNameXPaths: [
                .exactLeafBadges(
                    ["终身白金卡", "白金卡", "金卡", "银卡", "普通卡", "普卡"],
                    excludingAncestorTexts: ["升级为", "终身白金卡里程"]
                )
            ] + AirlineHTMLFieldXPath.labelValueGroup(forLabel: "会员等级")
              + AirlineHTMLFieldXPath.labelValueGroup(forLabel: "会员级别"),
            memberNumberXPaths: [
                .init("//*[contains(@class,'crmMemberId')]"),
                .init("//div[contains(@class,'zypcHomePage_rightNav_personalCenter')]/a[@href='/app/index/member']")
            ] + AirlineHTMLFieldXPath.labelValueGroup(forLabel: "会员卡号")
              + AirlineHTMLFieldXPath.labelValueGroup(forLabel: "知音卡号")
              + AirlineHTMLFieldXPath.labelValueGroup(forLabel: "会员号"),
            currentMonthExpiringXPaths: [
                .init("//div[contains(@class,'mileage')]//span[contains(@class,'expire')]")
            ],
            currentMonthExpiringNote: currentMonthNote,
            expiryTableRules: [
                .headerMatched(
                    headerKeywords: ["失效", "到期"],
                    defaultNote: defaultExpiryNote
                ),
                AirlineHTMLTableXPathRule(
                    rowXPath: "//table//tr[count(./td)>=2]",
                    defaultNote: defaultExpiryNote,
                    requiredURLPathSubstrings: ["querymileageprefailure"]
                )
            ],
            expiryPageURLPathSubstrings: ["querymileageprefailure"],
            zeroExpiryNumericXPaths: AirlineHTMLFieldXPath.labelValueGroup(forLabel: "未来三个月到期里程"),
            zeroExpiryIndicatorXPaths: [
                AirlineHTMLTableXPathRule.tableScopedEmptyXPath(headerKeywords: ["失效", "到期"]),
                "//*[contains(normalize-space(.), '无预失效') or contains(normalize-space(.), '没有预失效') or contains(normalize-space(.), '暂无预失效') or contains(normalize-space(.), '暂无到期') or contains(normalize-space(.), '暂无即将到期')]"
            ]
        )
    }

    private func mapGrade(_ raw: String) -> String? {
        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lower.contains("lifetime") || lower.contains("终身") { return "终身白金卡" }
        if lower.contains("platinum") || lower.contains("白金") || lower == "p" || lower == "pt" { return "白金卡" }
        if lower.contains("gold") || lower.contains("金") || lower == "g" { return "金卡" }
        if lower.contains("silver") || lower.contains("银") || lower == "s" { return "银卡" }
        if lower.contains("normal") || lower.contains("ordinary") || lower.contains("regular")
            || lower.contains("common") || lower.contains("basic") || lower.contains("member")
            || lower.contains("card") || lower.contains("普") || lower == "m" || lower == "n" {
            return "普通卡"
        }
        return raw.count <= 12 ? raw : nil
    }
}

// MARK: - 2. China Eastern (EasternMiles / www.ceair.com/easternmiles/)

/// Official EasternMiles adapter derived from `www.ceair.com/easternmiles/_nuxt/` production bundles:
/// - `POST /mumember/api/memberApi/member/retrieveCalcualteUpgradaPoint` (official path spelling) ->
///   `data.accountSummaryRes.remainConumsePoint` (official field spelling), `tierCode`, `pointDetails[]`, `pointSummaryDetails[]`.
/// - `POST /mumember/api/memberApi/authentication/searchUser` -> `data.ffpNo`, `data.tier`.
/// - Session cookies: `com.ceair.cesso` and `ceair.login.token`.
public struct ChinaEasternMileageAdapter: AirlineMileageAdapter {
    public let issuerName = "中国东方航空"
    public let allowedRootDomains = ["ceair.com"]
    public let endpointMatchPatterns = [
        "/mumember/api/memberapi/member/retrievecalcualteupgradapoint",
        "/mumember/api/memberapi/member/retrieveaccountsummary",
        "/mumember/api/memberapi/member/calculateretain",
        "/mumember/api/memberapi/member/calculateupgrade",
        "/mumember/api/memberapi/authentication/searchuser",
        "/mumember/api/memberapi/member/querypointactivitydetail",
        "/portal/v3/member/searchuser"
    ]

    public static let accountSummaryURL = "https://www.ceair.com/mumember/api/memberApi/member/retrieveCalcualteUpgradaPoint"
    public static let calculateRetainURL = "https://www.ceair.com/mumember/api/memberApi/member/calculateRetain"
    public static let searchUserURL = "https://www.ceair.com/mumember/api/memberApi/authentication/searchUser"

    public init() {}

    public func defaultEndpoints(for credential: AirlineAuthSessionCredential) -> [AirlineCapturedEndpoint] {
        let hasSessionCookie = credential.cookies.contains { cookie in
            let n = cookie.name.lowercased()
            return n == "ceair.login.token" || n == "com.ceair.cesso"
        }
        guard hasSessionCookie || !credential.authHeaders.isEmpty else { return [] }
        let baseHeaders = [
            "Origin": "https://www.ceair.com",
            "Site": "zh_MEMBER",
            "language": "zh",
            "languagecode": "zh"
        ]
        var integralHeaders = baseHeaders
        integralHeaders["Referer"] = "https://www.ceair.com/easternmiles/zh/integralDetails.html"
        var indexHeaders = baseHeaders
        indexHeaders["Referer"] = "https://www.ceair.com/easternmiles/zh/index.html"
        return [
            AirlineCapturedEndpoint(
                urlString: Self.accountSummaryURL,
                method: "POST",
                requestBody: "{}",
                contentType: "application/json;charset=utf-8;",
                extraHeaders: integralHeaders
            ),
            AirlineCapturedEndpoint(
                urlString: Self.calculateRetainURL,
                method: "POST",
                requestBody: "{}",
                contentType: "application/json;charset=utf-8;",
                extraHeaders: indexHeaders
            ),
            AirlineCapturedEndpoint(
                urlString: Self.searchUserURL,
                method: "POST",
                requestBody: "{}",
                contentType: "application/json;charset=utf-8;",
                extraHeaders: indexHeaders
            )
        ]
    }

    public func decorateRequest(
        _ request: inout URLRequest,
        endpoint: AirlineCapturedEndpoint,
        credential: AirlineAuthSessionCredential
    ) {
        let path = request.url?.path.lowercased() ?? ""
        if request.value(forHTTPHeaderField: "Origin") == nil {
            request.setValue("https://www.ceair.com", forHTTPHeaderField: "Origin")
        }
        if request.value(forHTTPHeaderField: "Referer") == nil {
            request.setValue("https://www.ceair.com/easternmiles/zh/integralDetails.html", forHTTPHeaderField: "Referer")
        }
        if path.contains("/portal/v3/") {
            if request.value(forHTTPHeaderField: "Content-Type") == nil {
                request.setValue("application/json;charset=UTF-8", forHTTPHeaderField: "Content-Type")
            }
            if request.value(forHTTPHeaderField: "languageCode") == nil {
                request.setValue("zh", forHTTPHeaderField: "languageCode")
            }
            if request.value(forHTTPHeaderField: "currencyCode") == nil {
                request.setValue("CNY", forHTTPHeaderField: "currencyCode")
            }
            if let url = request.url,
               let tokenValue = credential.cookieValue(named: "ceair.login.token", for: url) {
                request.setValue(tokenValue, forHTTPHeaderField: "token")
            }
        } else {
            if request.value(forHTTPHeaderField: "Content-Type") == nil {
                request.setValue("application/json;charset=utf-8;", forHTTPHeaderField: "Content-Type")
            }
            if request.value(forHTTPHeaderField: "Site") == nil {
                request.setValue("zh_MEMBER", forHTTPHeaderField: "Site")
            }
            if request.value(forHTTPHeaderField: "language") == nil {
                request.setValue("zh", forHTTPHeaderField: "language")
            }
            if request.value(forHTTPHeaderField: "languagecode") == nil {
                request.setValue("zh", forHTTPHeaderField: "languagecode")
            }
            if request.value(forHTTPHeaderField: "blackbox") == nil,
               let blackbox = credential.authHeaders.first(where: { $0.key.caseInsensitiveCompare("blackbox") == .orderedSame })?.value,
               !blackbox.isEmpty {
                request.setValue(blackbox, forHTTPHeaderField: "blackbox")
            }
            let endpointHadAuth = endpoint.extraHeaders.keys.contains { $0.caseInsensitiveCompare("Authorization") == .orderedSame }
            if !endpointHadAuth {
                request.setValue(nil, forHTTPHeaderField: "Authorization")
            }
        }
    }

    public func isAuthExpiredResponse(statusCode: Int, finalURL: URL?, bodyText: String) -> Bool {
        if let host = finalURL?.host?.lowercased(), host.contains("sso.ceair.com") {
            return true
        }
        guard let data = bodyText.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return false
        }
        if let rc = AirlineAdapterParsingHelpers.string(from: dict["resultCode"])?.uppercased() {
            if rc == "A401" || rc == "U401" || rc == "401" || rc == "A403" || rc == "U403" || rc == "UNLOGIN" || rc == "NOT_LOGIN" {
                return true
            }
            if rc == "A500" {
                let biz = AirlineAdapterParsingHelpers.string(from: dict["bizCode"])?.uppercased() ?? ""
                let msg = AirlineAdapterParsingHelpers.string(from: dict["resultMsg"]) ?? ""
                if biz == "A5001003" || msg.contains("认证失败") || msg.contains("请重新登录") {
                    return true
                }
            }
        }
        return false
    }

    public func parseJSONResponse(
        _ jsonObject: Any,
        from endpointURL: URL?,
        referenceDate: Date
    ) -> AirlineAdapterParseResult {
        guard let root = jsonObject as? [String: Any] else { return .unrecognized }
        if let rc = AirlineAdapterParsingHelpers.string(from: root["resultCode"]),
           rc != "A200" && rc != "U200" && rc != "200" && rc != "0" {
            let upperRC = rc.uppercased()
            let biz = AirlineAdapterParsingHelpers.string(from: root["bizCode"])?.uppercased() ?? ""
            let msg = AirlineAdapterParsingHelpers.string(from: root["resultMsg"]) ?? ""
            let isAuthCode = upperRC == "A401" || upperRC == "U401" || upperRC == "401"
                || upperRC == "A403" || upperRC == "U403" || upperRC == "UNLOGIN" || upperRC == "NOT_LOGIN"
                || (upperRC == "A500" && (biz == "A5001003" || msg.contains("认证失败") || msg.contains("请重新登录")))
            return isAuthCode ? .ignored : .transientError("resultCode=\(rc)")
        }
        let dataDict = (root["data"] as? [String: Any]) ?? root
        let summary = (dataDict["accountSummaryRes"] as? [String: Any]) ?? dataDict

        let balance = AirlineAdapterParsingHelpers.number(from: summary["remainConumsePoint"])
            ?? AirlineAdapterParsingHelpers.number(from: summary["remainConsumePoint"])
            ?? AirlineAdapterParsingHelpers.number(from: summary["availablePoint"])
            ?? AirlineAdapterParsingHelpers.number(from: summary["usablePoint"])

        // `calculateRetain` / `calculateUpgrade` returns EQS (`ucPoint`) and EQP (`upPoint`).
        let qualifyingSegments = AirlineAdapterParsingHelpers.number(from: dataDict["ucPoint"])
            ?? AirlineAdapterParsingHelpers.number(from: summary["ucPoint"])
        let qualifyingMiles = AirlineAdapterParsingHelpers.number(from: dataDict["upPoint"])
            ?? AirlineAdapterParsingHelpers.number(from: summary["upPoint"])

        let memberMasked = AirlineAdapterParsingHelpers.normalizeMemberNumber(
            AirlineAdapterParsingHelpers.string(from: dataDict["ffpNo"])
                ?? AirlineAdapterParsingHelpers.string(from: summary["ffpNo"])
                ?? AirlineAdapterParsingHelpers.string(from: (dataDict["user"] as? [String: Any])?["ffpNo"])
        )

        let rawTier = AirlineAdapterParsingHelpers.string(from: summary["tierCode"])
            ?? AirlineAdapterParsingHelpers.string(from: dataDict["tierType"])
            ?? AirlineAdapterParsingHelpers.string(from: dataDict["tier"])
            ?? AirlineAdapterParsingHelpers.string(from: (dataDict["user"] as? [String: Any])?["tierType"])
        let tierName = rawTier.flatMap(mapTierCode)

        // Parse expiring points from `pointDetails` (per-batch legacy points) and `pointSummaryDetails`
        // (rolling/new points + legacy summary), excluding perpetual purchased points (`BUYPNT`, `NMPBUYPNT`).
        let tz = governingTimeZone
        var rawBatches: [ParsedMileageExpiryBatch] = []

        var hadOldPointDetails = false
        var sawExpiryStructure = false
        if let details = summary["pointDetails"] as? [[String: Any]] {
            sawExpiryStructure = true
            for item in details {
                let flag = AirlineAdapterParsingHelpers.string(from: item["pointFlag"])?.uppercased() ?? ""
                let type = AirlineAdapterParsingHelpers.string(from: item["pointType"])?.uppercased() ?? ""
                if type == "BUYPNT" || type == "NMPBUYPNT" { continue }
                guard let expDate = AirlineJSONParser.parseExpiryDate(
                    fromValue: item["pointExpiryDate"] ?? item["expiryDate"] ?? item["expireDate"],
                    referenceDate: referenceDate,
                    timeZone: tz
                ),
                let pts = AirlineAdapterParsingHelpers.number(from: item["points"] ?? item["point"]),
                pts > 0, pts <= 100_000_000 else { continue }
                if flag == "OLD" { hadOldPointDetails = true }
                rawBatches.append(ParsedMileageExpiryBatch(
                    expireDate: expDate,
                    milesAmount: pts,
                    note: flag == "OLD" ? "东航老积分到期批次" : "东航积分到期批次"
                ))
            }
        }

        if let summaryDetails = summary["pointSummaryDetails"] as? [[String: Any]] {
            sawExpiryStructure = true
            for item in summaryDetails {
                let flag = AirlineAdapterParsingHelpers.string(from: item["pointFlag"])?.uppercased() ?? ""
                let type = AirlineAdapterParsingHelpers.string(from: item["pointType"])?.uppercased() ?? ""
                // Perpetual purchased points never expire.
                if type == "BUYPNT" || type == "NMPBUYPNT" { continue }
                // Avoid double-counting legacy points if granular `pointDetails` already covered them.
                if flag == "OLD" && hadOldPointDetails { continue }
                guard let expDate = AirlineJSONParser.parseExpiryDate(
                    fromValue: item["pointExpiryDate"] ?? item["expiryDate"] ?? item["expireDate"],
                    referenceDate: referenceDate,
                    timeZone: tz
                ),
                let pts = AirlineAdapterParsingHelpers.number(from: item["points"] ?? item["point"]),
                pts > 0, pts <= 100_000_000 else { continue }
                let note = flag == "NEW" ? "东航滚动积分到期（任意变动顺延 36 个月）" : "东航老积分到期批次"
                rawBatches.append(ParsedMileageExpiryBatch(expireDate: expDate, milesAmount: pts, note: note))
            }
        }

        let batches = AirlineAdapterParsingHelpers.sumBatchesByDay(rawBatches, timeZone: tz)

        let snap = ParsedMileageSnapshot(
            issuerName: issuerName,
            programName: "东方万里行",
            tierName: tierName,
            memberNumber: memberMasked,
            availableBalance: balance,
            qualifyingSegments: qualifyingSegments,
            qualifyingMiles: qualifyingMiles,
            expiringBatches: batches,
            expiryBatchesVerified: sawExpiryStructure
        )
        return (snap.hasUsefulData || snap.expiryBatchesVerified || tierName != nil || memberMasked != nil)
            ? .parsed(snap)
            : .unrecognized
    }

    public var htmlXPathSpec: AirlineHTMLXPathSpec? {
        AirlineHTMLXPathSpec(
            programName: "东方万里行",
            pageURLPathSubstrings: ["/easternmiles/"],
            requiredPageXPaths: [
                "//*[contains(normalize-space(.), '可用积分') or contains(normalize-space(.), '消费积分') or contains(normalize-space(.), '东方万里行')]"
            ],
            loginPageXPaths: [
                "//form[contains(@action, 'sso.ceair.com') or contains(@action, 'login')]",
                "//input[@type='password']"
            ],
            balanceXPaths: AirlineHTMLFieldXPath.labelValueGroup(forLabel: "可用积分")
                + AirlineHTMLFieldXPath.labelValueGroup(forLabel: "消费积分")
                + AirlineHTMLFieldXPath.labelValueGroup(forLabel: "剩余积分"),
            qualifyingMilesXPaths: AirlineHTMLFieldXPath.labelValueGroup(forLabel: "定级里程")
                + AirlineHTMLFieldXPath.labelValueGroup(forLabel: "EQP"),
            qualifyingSegmentsXPaths: AirlineHTMLFieldXPath.labelValueGroup(forLabel: "定级次数")
                + AirlineHTMLFieldXPath.labelValueGroup(forLabel: "定级航段")
                + AirlineHTMLFieldXPath.labelValueGroup(forLabel: "EQS"),
            tierNameXPaths: [
                .exactLeafBadges(["终身白金卡", "白金卡", "金卡", "银卡", "普卡", "小飞人卡"], excludingAncestorTexts: ["升级", "保级"])
            ] + AirlineHTMLFieldXPath.labelValueGroup(forLabel: "会员等级"),
            memberNumberXPaths: AirlineHTMLFieldXPath.labelValueGroup(forLabel: "会员卡号")
                + AirlineHTMLFieldXPath.labelValueGroup(forLabel: "东方万里行卡号")
                + AirlineHTMLFieldXPath.labelValueGroup(forLabel: "卡号"),
            expiryTableRules: [
                .headerMatched(headerKeywords: ["到期", "有效期", "失效"], defaultNote: "东航积分到期批次")
            ],
            zeroExpiryIndicatorXPaths: [
                AirlineHTMLTableXPathRule.tableScopedEmptyXPath(headerKeywords: ["到期", "有效期", "失效"]),
                "//*[contains(normalize-space(.), '无即将到期') or contains(normalize-space(.), '暂无即将到期') or contains(normalize-space(.), '暂无到期')]"
            ]
        )
    }

    public func normalizeHTMLTier(_ rawTier: String) -> String? {
        mapTierCode(rawTier)
    }

    private func mapTierCode(_ code: String) -> String? {
        switch code.uppercased() {
        case "LPPLT": return "终身白金卡"
        case "PLT": return "白金卡"
        case "GOL", "GOLD": return "金卡"
        case "SIL", "SILVER": return "银卡"
        case "STD": return "普卡"
        case "CHD": return "小飞人卡"
        default:
            return code.range(of: #"(卡|金|银|白金|普)"#, options: .regularExpression) != nil ? code : nil
        }
    }
}

// MARK: - 3. China Southern (Sky Pearl Club / skypearl.csair.com)

/// Official Sky Pearl Club adapter derived from `skypearl.csair.com/skypearl/bundle/{utils,component,mileage}.js`:
/// - `POST https://skypearl.csair.com/skypearl/common/top` ->
///   `code == "00"`, `data.memberAccrualInfo.usefulMileage`, `data.memberNo`, `data.tierType`, `data.loyaltyType`.
/// - `POST https://skypearl.csair.com/skypearl/mileage/manage/query` ->
///   `code == "00"`, `data.periodDataList[].{ periodEndDate, expiringAmount, reason }`.
/// - Required headers: `SKYPEARL-CSRF` (reflected dynamically from cookie `SKYPEARL-CSRF`), `accept-language: zh`, `Content-Type: application/json;charset=utf-8`.
/// - Unauthenticated error code: `code == "11"` (or `11`).
public struct ChinaSouthernMileageAdapter: AirlineMileageAdapter {
    public let issuerName = "中国南方航空"
    public let allowedRootDomains = ["csair.com", "csair.cn"]
    public let endpointMatchPatterns = [
        "/skypearl/common/top",
        "/skypearl/mileage/manage/query",
        "/skypearl/personal/basic"
    ]

    public static let topURL = "https://skypearl.csair.com/skypearl/common/top"
    public static let expiryQueryURL = "https://skypearl.csair.com/skypearl/mileage/manage/query"

    public init() {}

    public func defaultEndpoints(for credential: AirlineAuthSessionCredential) -> [AirlineCapturedEndpoint] {
        let hasSession = credential.cookies.contains { cookie in
            let n = cookie.name.lowercased()
            return n == "cs1246643sso" || n == "skypearl-csrf"
        }
        guard hasSession || !credential.authHeaders.isEmpty else { return [] }
        let baseHeaders = [
            "Accept": "application/json",
            "accept-language": "zh",
            "Referer": "https://skypearl.csair.com/skypearl/mileage.html?lang=zh"
        ]
        return [
            AirlineCapturedEndpoint(
                urlString: Self.topURL,
                method: "POST",
                requestBody: "{}",
                contentType: "application/json;charset=utf-8",
                extraHeaders: baseHeaders
            ),
            AirlineCapturedEndpoint(
                urlString: Self.expiryQueryURL,
                method: "POST",
                requestBody: "{}",
                contentType: "application/json;charset=utf-8",
                extraHeaders: baseHeaders
            )
        ]
    }

    public func decorateRequest(
        _ request: inout URLRequest,
        endpoint: AirlineCapturedEndpoint,
        credential: AirlineAuthSessionCredential
    ) {
        if request.value(forHTTPHeaderField: "Content-Type") == nil {
            request.setValue("application/json;charset=utf-8", forHTTPHeaderField: "Content-Type")
        }
        if request.value(forHTTPHeaderField: "accept-language") == nil {
            request.setValue("zh", forHTTPHeaderField: "accept-language")
        }
        // Always reflect the freshest, most specific matching `SKYPEARL-CSRF` cookie into the request header.
        if let url = request.url,
           let csrfValue = credential.cookieValue(named: "SKYPEARL-CSRF", for: url) {
            request.setValue(csrfValue, forHTTPHeaderField: "SKYPEARL-CSRF")
        }
    }

    public func isAuthExpiredResponse(statusCode: Int, finalURL: URL?, bodyText: String) -> Bool {
        guard let data = bodyText.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return false
        }
        if let code = AirlineAdapterParsingHelpers.string(from: dict["code"]) {
            return code == "11" || code == "12"
        }
        if AirlineAdapterParsingHelpers.bool(from: dict["success"]) == false {
            return true
        }
        return false
    }

    public func parseJSONResponse(
        _ jsonObject: Any,
        from endpointURL: URL?,
        referenceDate: Date
    ) -> AirlineAdapterParseResult {
        guard let root = jsonObject as? [String: Any] else { return .unrecognized }
        if let path = endpointURL?.path.lowercased(), path.contains("checklogin") {
            return .ignored
        }
        if let code = AirlineAdapterParsingHelpers.string(from: root["code"]), code != "00" && code != "0" {
            return (code == "11" || code == "12") ? .ignored : .transientError("code=\(code)")
        }
        if AirlineAdapterParsingHelpers.bool(from: root["success"]) == false {
            return .ignored
        }
        guard let data = root["data"] as? [String: Any] else { return .unrecognized }

        let accrual = data["memberAccrualInfo"] as? [String: Any]
        let balance = AirlineAdapterParsingHelpers.number(from: accrual?["usefulMileage"])
            ?? AirlineAdapterParsingHelpers.number(from: data["usefulMileage"])
            ?? AirlineAdapterParsingHelpers.number(from: data["availableMileage"])

        let qualifyingSegments = AirlineAdapterParsingHelpers.number(from: accrual?["currentUpgradeSegment"])
            ?? AirlineAdapterParsingHelpers.number(from: data["currentUpgradeSegment"])
        let qualifyingMiles = AirlineAdapterParsingHelpers.number(from: accrual?["currentUpgradeMileage"])
            ?? AirlineAdapterParsingHelpers.number(from: data["currentUpgradeMileage"])

        let memberMasked = AirlineAdapterParsingHelpers.normalizeMemberNumber(
            AirlineAdapterParsingHelpers.string(from: data["memberNo"])
        )

        let loyaltyType = AirlineAdapterParsingHelpers.string(from: data["loyaltyType"])?.uppercased()
        let tierType = (AirlineAdapterParsingHelpers.string(from: data["tierType"])
            ?? AirlineAdapterParsingHelpers.string(from: data["tierId"]))?.uppercased()
        let tierName = mapTier(loyaltyType: loyaltyType, tierType: tierType)

        let tz = governingTimeZone
        var batches: [ParsedMileageExpiryBatch] = []
        var sawExpiryStructure = false
        if let periodList = data["periodDataList"] as? [[String: Any]] {
            sawExpiryStructure = true
            for item in periodList {
                guard let expDate = AirlineJSONParser.parseExpiryDate(
                    fromValue: item["periodEndDate"] ?? item["expireDate"],
                    referenceDate: referenceDate,
                    timeZone: tz
                ),
                let expiring = AirlineAdapterParsingHelpers.number(from: item["expiringAmount"]),
                expiring > 0, expiring <= 100_000_000 else {
                    continue
                }
                let reason = AirlineAdapterParsingHelpers.string(from: item["reason"]) ?? ""
                let note = reason.isEmpty ? "南航明珠月度到期" : "南航明珠月度到期（\(reason)）"
                batches.append(ParsedMileageExpiryBatch(expireDate: expDate, milesAmount: expiring, note: note))
            }
        }

        let snap = ParsedMileageSnapshot(
            issuerName: issuerName,
            programName: "明珠俱乐部",
            tierName: tierName,
            memberNumber: memberMasked,
            availableBalance: balance,
            qualifyingSegments: qualifyingSegments,
            qualifyingMiles: qualifyingMiles,
            expiringBatches: AirlineAdapterParsingHelpers.sumBatchesByDay(batches, timeZone: tz),
            expiryBatchesVerified: sawExpiryStructure
        )
        return (snap.hasUsefulData || snap.expiryBatchesVerified || tierName != nil || memberMasked != nil)
            ? .parsed(snap)
            : .unrecognized
    }

    public var htmlXPathSpec: AirlineHTMLXPathSpec? {
        AirlineHTMLXPathSpec(
            programName: "明珠俱乐部",
            pageURLPathSubstrings: ["/skypearl/"],
            requiredPageXPaths: [
                "//div[contains(@class,'header-mileage-')]",
                "//table[.//th[contains(@class,'th-expiringAmount')]]"
            ],
            loginPageXPaths: [
                "//input[@type='password']"
            ],
            balanceXPaths: [
                .init("//div[contains(@class,'header-mileage-')][./span[@title='奖励里程' or @title='Bonus mileage' or normalize-space(.)='奖励里程' or normalize-space(.)='可消费里程']]/p")
            ] + AirlineHTMLFieldXPath.labelValueGroup(forLabel: "奖励里程")
              + AirlineHTMLFieldXPath.labelValueGroup(forLabel: "可消费里程"),
            qualifyingMilesXPaths: [
                .init("//div[contains(@class,'header-mileage-')][./span[@title='本年度定级里程' or @title='Current Year Qualifying mileage' or normalize-space(.)='本年度定级里程']]/p")
            ] + AirlineHTMLFieldXPath.labelValueGroup(forLabel: "本年度定级里程")
              + AirlineHTMLFieldXPath.labelValueGroup(forLabel: "定级里程"),
            qualifyingSegmentsXPaths: [
                .init("//div[contains(@class,'header-mileage-')][./span[@title='本年度定级航段' or @title='Current Year Qualifying segment' or normalize-space(.)='本年度定级航段']]/p")
            ] + AirlineHTMLFieldXPath.labelValueGroup(forLabel: "本年度定级航段")
              + AirlineHTMLFieldXPath.labelValueGroup(forLabel: "定级航段"),
            tierNameXPaths: [
                .init("//*[contains(@class,'label') and (normalize-space(.)='卡类型' or normalize-space(.)='Card Type')]/following-sibling::span[contains(@class,'value')][1]"),
                .exactLeafBadges(["终身铂金卡", "铂金卡", "荣耀金卡", "金卡", "银卡", "明珠卡", "小明珠卡"], excludingAncestorTexts: ["升级", "保级"])
            ],
            memberNumberXPaths: [
                .init("//*[normalize-space(.)='卡号' or normalize-space(.)='Card Number']/following-sibling::span[contains(@class,'value')][1]")
            ] + AirlineHTMLFieldXPath.labelValueGroup(forLabel: "明珠卡号")
              + AirlineHTMLFieldXPath.labelValueGroup(forLabel: "会员卡号"),
            expiryTableRules: [
                AirlineHTMLTableXPathRule(
                    rowXPath: "//table[.//th[contains(@class,'th-periodEndDate')] and .//th[contains(@class,'th-expiringAmount')]]//tr[count(./td)>=2]",
                    dateCellXPath: "./td[1]",
                    milesCellXPath: "./td[2]",
                    noteCellXPath: "./td[5]",
                    defaultNote: "南航明珠月度到期"
                ),
                .headerMatched(headerKeywords: ["到期日期", "本月到期里程", "到期"], defaultNote: "南航明珠月度到期")
            ],
            zeroExpiryNumericXPaths: [
                .init("//div[contains(@class,'header-mileage-')][./span[(contains(@title,'到期') or contains(normalize-space(.),'到期')) and not(contains(@title,'本月') or contains(normalize-space(.),'本月'))]]/p")
            ],
            zeroExpiryIndicatorXPaths: [
                AirlineHTMLTableXPathRule.tableScopedEmptyXPath(headerKeywords: ["到期日期", "本月到期里程", "到期"]),
                "//*[contains(normalize-space(.), '无即将到期') or contains(normalize-space(.), '暂无即将到期') or contains(normalize-space(.), '暂无到期')]"
            ]
        )
    }

    public func normalizeHTMLTier(_ rawTier: String) -> String? {
        let trimmed = rawTier.trimmingCharacters(in: .whitespacesAndNewlines)
        if let mapped = mapTier(loyaltyType: nil, tierType: trimmed.uppercased()) {
            return mapped
        }
        return (!trimmed.isEmpty && trimmed.count <= 12) ? trimmed : nil
    }

    private func mapTier(loyaltyType: String?, tierType: String?) -> String? {
        if loyaltyType == "RY" { return "终身铂金卡" }
        if loyaltyType == "YB" { return "小明珠卡" }
        if loyaltyType == "GH" { return "荣耀金卡" }
        switch tierType {
        case "BJK": return "铂金卡"
        case "JK": return "金卡"
        case "YK": return "银卡"
        case "PTK": return "明珠卡"
        default: return nil
        }
    }
}

// MARK: - 4. Juneyao Air (www.juneyaoair.com)

/// Official Juneyao Air adapter derived from `staticb2c.juneyaoair.com` production Vite chunks:
/// - `POST /api/accountbff/toQueryMemberRemainScore` -> `code == "SUCCESS"`, `data.usablePoint` (ignores `freezePoint`).
/// - `POST /api/accountbff/toCatchExpiringScore` -> `code == "SUCCESS"`, `data.expiringRecords[].{ miles, expireDate }`.
/// - `POST /api/user/accountBasicInfo` -> `code == "SUCCESS"`, `data.ffpCardNo`, `data.ffpLevelDesc`, `data.ffpStarLevel`.
/// - `POST /api/user/accountAsset` -> `code == "SUCCESS"`, `data.score` (fallback if `usablePoint` absent).
/// - Required headers: `ChannelNo: B2C`, `ClientVersion: 1.0.0`, `VersionCode: 10000`, optional captured `BlackBox`.
/// - Unauthenticated error code: `code == "INVALID_TOKEN"`.
public struct JuneyaoAirMileageAdapter: AirlineMileageAdapter {
    public let issuerName = "吉祥航空"
    public let allowedRootDomains = ["juneyaoair.com"]
    public let endpointMatchPatterns = [
        "/api/accountbff/toquerymemberremainscore",
        "/api/accountbff/tocatchexpiringscore",
        "/api/accountbff/toquerysegmentdetail",
        "/api/user/accountbasicinfo",
        "/api/user/accountasset",
        "/api/user/accountleveldetail"
    ]

    public static let remainScoreURL = "https://www.juneyaoair.com/api/accountbff/toQueryMemberRemainScore"
    public static let expiringScoreURL = "https://www.juneyaoair.com/api/accountbff/toCatchExpiringScore"
    public static let segmentDetailURL = "https://www.juneyaoair.com/api/accountbff/toQuerySegmentDetail"
    public static let levelDetailURL = "https://www.juneyaoair.com/api/user/accountLevelDetail"
    public static let basicInfoURL = "https://www.juneyaoair.com/api/user/accountBasicInfo"

    public init() {}

    public func defaultEndpoints(for credential: AirlineAuthSessionCredential) -> [AirlineCapturedEndpoint] {
        guard !credential.cookies.isEmpty || !credential.authHeaders.isEmpty else { return [] }
        let blackBox = credential.authHeaders.first(where: { $0.key.caseInsensitiveCompare("BlackBox") == .orderedSame })?.value ?? ""
        let escapedBlackBox = blackBox.replacingOccurrences(of: "\"", with: "\\\"")
        let emptyBody = #"{"channelNo":"B2C","data":{},"blackBox":"\#(escapedBlackBox)"}"#
        let expiryBody = #"{"channelNo":"B2C","data":{"endDate":"","pageNo":0,"pageSize":0},"blackBox":"\#(escapedBlackBox)"}"#
        let headers = [
            "ChannelNo": "B2C",
            "ClientVersion": "1.0.0",
            "VersionCode": "10000",
            "Referer": "https://www.juneyaoair.com/personalCenter/integral/integralDetail"
        ]
        return [
            AirlineCapturedEndpoint(
                urlString: Self.remainScoreURL,
                method: "POST",
                requestBody: emptyBody,
                contentType: "application/json",
                extraHeaders: headers
            ),
            AirlineCapturedEndpoint(
                urlString: Self.expiringScoreURL,
                method: "POST",
                requestBody: expiryBody,
                contentType: "application/json",
                extraHeaders: headers
            ),
            AirlineCapturedEndpoint(
                urlString: Self.segmentDetailURL,
                method: "POST",
                requestBody: emptyBody,
                contentType: "application/json",
                extraHeaders: headers
            ),
            AirlineCapturedEndpoint(
                urlString: Self.levelDetailURL,
                method: "POST",
                requestBody: emptyBody,
                contentType: "application/json",
                extraHeaders: headers
            ),
            AirlineCapturedEndpoint(
                urlString: Self.basicInfoURL,
                method: "POST",
                requestBody: emptyBody,
                contentType: "application/json",
                extraHeaders: headers
            )
        ]
    }

    public func decorateRequest(
        _ request: inout URLRequest,
        endpoint: AirlineCapturedEndpoint,
        credential: AirlineAuthSessionCredential
    ) {
        if request.value(forHTTPHeaderField: "ChannelNo") == nil {
            request.setValue("B2C", forHTTPHeaderField: "ChannelNo")
        }
        if request.value(forHTTPHeaderField: "ClientVersion") == nil {
            request.setValue("1.0.0", forHTTPHeaderField: "ClientVersion")
        }
        if request.value(forHTTPHeaderField: "VersionCode") == nil {
            request.setValue("10000", forHTTPHeaderField: "VersionCode")
        }
        if request.value(forHTTPHeaderField: "Content-Type") == nil {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
    }

    public func isAuthExpiredResponse(statusCode: Int, finalURL: URL?, bodyText: String) -> Bool {
        guard let data = bodyText.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return false
        }
        if let code = AirlineAdapterParsingHelpers.string(from: dict["code"])?.uppercased(),
           code == "INVALID_TOKEN" || code == "TOKEN_INVALID" || code == "UNLOGIN" {
            return true
        }
        return false
    }

    public func parseJSONResponse(
        _ jsonObject: Any,
        from endpointURL: URL?,
        referenceDate: Date
    ) -> AirlineAdapterParseResult {
        guard let root = jsonObject as? [String: Any] else { return .unrecognized }
        if let code = AirlineAdapterParsingHelpers.string(from: root["code"])?.uppercased(),
           code != "SUCCESS" && code != "0" && code != "200" {
            let isAuthCode = code == "INVALID_TOKEN" || code == "TOKEN_INVALID" || code == "UNLOGIN"
            return isAuthCode ? .ignored : .transientError("code=\(code)")
        }
        guard let data = root["data"] as? [String: Any] else { return .unrecognized }

        // Prefer `usablePoint` from `toQueryMemberRemainScore` over `score` from `accountAsset`, never `freezePoint`.
        let balance = AirlineAdapterParsingHelpers.number(from: data["usablePoint"])
            ?? AirlineAdapterParsingHelpers.number(from: data["score"])

        // `toQuerySegmentDetail` returns rolling 12-month `segment`; `accountLevelDetail` returns `proGradeInfo.gradingSegment`.
        let proGrade = data["proGradeInfo"] as? [String: Any]
        let qualifyingSegments = AirlineAdapterParsingHelpers.number(from: data["segment"])
            ?? AirlineAdapterParsingHelpers.number(from: proGrade?["gradingSegment"])
            ?? AirlineAdapterParsingHelpers.number(from: data["gradingSegment"])

        let memberMasked = AirlineAdapterParsingHelpers.normalizeMemberNumber(
            AirlineAdapterParsingHelpers.string(from: data["ffpCardNo"])
                ?? AirlineAdapterParsingHelpers.string(from: data["cardNo"])
        )

        var tierName = AirlineAdapterParsingHelpers.string(from: data["ffpLevelDesc"])
            ?? AirlineAdapterParsingHelpers.string(from: data["memberLevelName"])
        if let desc = tierName, !desc.hasSuffix("会员") && !desc.hasSuffix("卡") {
            tierName = "\(desc)卡"
        }

        let tz = governingTimeZone
        var batches: [ParsedMileageExpiryBatch] = []
        var sawExpiryStructure = false
        if let records = data["expiringRecords"] as? [[String: Any]] {
            sawExpiryStructure = true
            for row in records {
                guard let expDate = AirlineJSONParser.parseExpiryDate(
                    fromValue: row["expireDate"] ?? row["endDate"],
                    referenceDate: referenceDate,
                    timeZone: tz
                ),
                let miles = AirlineAdapterParsingHelpers.number(from: row["miles"] ?? row["score"] ?? row["point"]),
                miles > 0, miles <= 100_000_000 else {
                    continue
                }
                batches.append(ParsedMileageExpiryBatch(expireDate: expDate, milesAmount: miles, note: "吉祥积分到期批次"))
            }
        }

        let snap = ParsedMileageSnapshot(
            issuerName: issuerName,
            programName: "吉祥航空会员",
            tierName: tierName,
            memberNumber: memberMasked,
            availableBalance: balance,
            qualifyingSegments: qualifyingSegments,
            expiringBatches: AirlineAdapterParsingHelpers.sumBatchesByDay(batches, timeZone: tz),
            expiryBatchesVerified: sawExpiryStructure
        )
        return (snap.hasUsefulData || snap.expiryBatchesVerified || tierName != nil || memberMasked != nil)
            ? .parsed(snap)
            : .unrecognized
    }
    public var htmlXPathSpec: AirlineHTMLXPathSpec? {
        AirlineHTMLXPathSpec(
            programName: "吉祥航空会员",
            pageURLPathSubstrings: ["/personalcenter/"],
            requiredPageXPaths: [
                "//*[contains(normalize-space(.), '可用积分') or contains(normalize-space(.), '即将到期积分')]"
            ],
            loginPageXPaths: [
                "//input[@type='password']"
            ],
            balanceXPaths: AirlineHTMLFieldXPath.labelValueGroup(forLabel: "可用积分")
                + AirlineHTMLFieldXPath.labelValueGroup(forLabel: "剩余积分"),
            qualifyingSegmentsXPaths: AirlineHTMLFieldXPath.labelValueGroup(forLabel: "定级航段")
                + AirlineHTMLFieldXPath.labelValueGroup(forLabel: "有效航段"),
            tierNameXPaths: [
                .exactLeafBadges(["白金卡", "金卡", "银卡", "普通会员", "普卡"], excludingAncestorTexts: ["升级", "保级"])
            ] + AirlineHTMLFieldXPath.labelValueGroup(forLabel: "会员等级"),
            memberNumberXPaths: AirlineHTMLFieldXPath.labelValueGroup(forLabel: "吉祥卡号")
                + AirlineHTMLFieldXPath.labelValueGroup(forLabel: "会员卡号")
                + AirlineHTMLFieldXPath.labelValueGroup(forLabel: "会员号"),
            expiryTableRules: [
                .headerMatched(headerKeywords: ["到期", "失效", "有效期"], defaultNote: "吉祥积分到期批次")
            ],
            zeroExpiryIndicatorXPaths: [
                AirlineHTMLTableXPathRule.tableScopedEmptyXPath(headerKeywords: ["到期", "失效", "有效期"]),
                "//*[contains(normalize-space(.), '无即将到期') or contains(normalize-space(.), '暂无即将到期') or contains(normalize-space(.), '暂无到期')]"
            ]
        )
    }

    public func normalizeHTMLTier(_ rawTier: String) -> String? {
        let trimmed = rawTier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 12 else { return nil }
        return (trimmed.hasSuffix("会员") || trimmed.hasSuffix("卡")) ? trimmed : "\(trimmed)卡"
    }
}

// MARK: - 5. Hainan Airlines (Fortune Wings Club / ffp.hnair.com)

/// Official Fortune Wings Club adapter derived from `ffp.hnair.com/FFPClub/rsc/js/index.js`:
/// - `POST https://ffp.hnair.com/FFPClub/calculator/loadUserLogin` (body `{}`) ->
///   `state == 1`, `member` (JSON-encoded string OR object) containing:
///   `CID` (member number), `grade` (tier), `points` (available points), `expDate` (24-month rolling expiry date `YYYY-MM-DD`).
/// - Unauthenticated state: `state == 0` (or `state != 1`).
public struct HainanAirMileageAdapter: AirlineMileageAdapter {
    public let issuerName = "海南航空"
    public let allowedRootDomains = ["hnair.com"]
    public let endpointMatchPatterns = [
        "/ffpclub/calculator/loaduserlogin",
        "/calculator/loaduserlogin",
        "/ffpclub/member/",
        "bizpromptstate"
    ]

    public static let loadUserLoginURL = "https://ffp.hnair.com/FFPClub/calculator/loadUserLogin"

    public init() {}

    public func defaultEndpoints(for credential: AirlineAuthSessionCredential) -> [AirlineCapturedEndpoint] {
        guard !credential.cookies.isEmpty || !credential.authHeaders.isEmpty else { return [] }
        return [
            AirlineCapturedEndpoint(
                urlString: Self.loadUserLoginURL,
                method: "POST",
                requestBody: "",
                contentType: "application/x-www-form-urlencoded; charset=UTF-8",
                extraHeaders: [
                    "X-Requested-With": "XMLHttpRequest",
                    "Referer": "https://ffp.hnair.com/FFPClub/cn/home/index.html"
                ]
            )
        ]
    }

    public func isAuthExpiredResponse(statusCode: Int, finalURL: URL?, bodyText: String) -> Bool {
        guard let data = bodyText.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return false
        }
        if let state = AirlineAdapterParsingHelpers.number(from: dict["state"]), Int(state) == 0 {
            return true
        }
        return false
    }

    public func parseJSONResponse(
        _ jsonObject: Any,
        from endpointURL: URL?,
        referenceDate: Date
    ) -> AirlineAdapterParseResult {
        guard let root = jsonObject as? [String: Any] else { return .unrecognized }
        if let state = AirlineAdapterParsingHelpers.number(from: root["state"]), Int(state) != 1 {
            return Int(state) == 0 ? .ignored : .transientError("state=\(Int(state))")
        }

        // `loadUserLogin` embeds `member` as a JSON-encoded string (`jQuery.parseJSON(data.member)`).
        let memberDict: [String: Any]
        if let rawMemberStr = root["member"] as? String,
           let memberData = rawMemberStr.data(using: .utf8),
           let parsed = try? JSONSerialization.jsonObject(with: memberData) as? [String: Any] {
            memberDict = parsed
        } else if let obj = root["member"] as? [String: Any] {
            memberDict = obj
        } else if let dataObj = root["data"] as? [String: Any] {
            memberDict = dataObj
        } else {
            memberDict = root
        }

        let balance = AirlineAdapterParsingHelpers.number(from: memberDict["points"])
            ?? AirlineAdapterParsingHelpers.number(from: memberDict["availablePoints"])
            ?? AirlineAdapterParsingHelpers.number(from: memberDict["usablePoints"])

        let qualifyingSegments = AirlineAdapterParsingHelpers.number(from: memberDict["qualifyingSegments"])
            ?? AirlineAdapterParsingHelpers.number(from: memberDict["upgradeSegments"])
            ?? AirlineAdapterParsingHelpers.number(from: memberDict["flightSegment"])
            ?? AirlineAdapterParsingHelpers.number(from: memberDict["segment"])
            ?? AirlineAdapterParsingHelpers.number(from: memberDict["segments"])
        let qualifyingMiles = AirlineAdapterParsingHelpers.number(from: memberDict["qualifyingPoints"])
            ?? AirlineAdapterParsingHelpers.number(from: memberDict["upgradePoints"])
            ?? AirlineAdapterParsingHelpers.number(from: memberDict["qualifyingMileage"])

        let memberMasked = AirlineAdapterParsingHelpers.normalizeMemberNumber(
            AirlineAdapterParsingHelpers.string(from: memberDict["CID"])
                ?? AirlineAdapterParsingHelpers.string(from: memberDict["cid"])
                ?? AirlineAdapterParsingHelpers.string(from: memberDict["cardNo"])
        )

        let tierName = AirlineAdapterParsingHelpers.string(from: memberDict["grade"])
            ?? AirlineAdapterParsingHelpers.string(from: memberDict["tierName"])

        let tz = governingTimeZone
        var batches: [ParsedMileageExpiryBatch] = []
        var rollingExpiryDate: Date?
        var rollingExpiryNote: String?
        var expiryVerified = false
        let rollingNote = "金鹏积分滚动到期（任意变动顺延 24 个月）"
        if let expDate = AirlineJSONParser.parseExpiryDate(
            fromValue: memberDict["expDate"] ?? memberDict["expireDate"],
            referenceDate: referenceDate,
            timeZone: tz
        ) {
            expiryVerified = true
            rollingExpiryDate = expDate
            rollingExpiryNote = rollingNote
            if let balance, balance > 0, balance <= 100_000_000 {
                batches.append(ParsedMileageExpiryBatch(
                    expireDate: expDate,
                    milesAmount: balance,
                    note: rollingNote
                ))
            }
        } else if balance == 0 {
            expiryVerified = true
        }

        let snap = ParsedMileageSnapshot(
            issuerName: issuerName,
            programName: "金鹏俱乐部",
            tierName: tierName,
            memberNumber: memberMasked,
            availableBalance: balance,
            qualifyingSegments: qualifyingSegments,
            qualifyingMiles: qualifyingMiles,
            expiringBatches: batches,
            expiryBatchesVerified: expiryVerified,
            rollingExpiryDate: rollingExpiryDate,
            rollingExpiryNote: rollingExpiryNote
        )
        return (snap.hasUsefulData || snap.expiryBatchesVerified || tierName != nil || memberMasked != nil)
            ? .parsed(snap)
            : .unrecognized
    }
    public var htmlXPathSpec: AirlineHTMLXPathSpec? {
        AirlineHTMLXPathSpec(
            programName: "金鹏俱乐部",
            pageURLPathSubstrings: ["/ffpclub/"],
            requiredPageXPaths: [
                "//*[@id='m_kylc']",
                "//*[@id='m_card']",
                "//*[@id='jfyxq']"
            ],
            loginPageXPaths: [
                "//div[@id='login_div_st' and not(contains(@style,'display: none'))]//input[@type='password']",
                "//input[@id='login_pwd']"
            ],
            balanceXPaths: [
                .init("//*[@id='m_kylc']")
            ] + AirlineHTMLFieldXPath.labelValueGroup(forLabel: "可用积分")
              + AirlineHTMLFieldXPath.labelValueGroup(forLabel: "消费积分"),
            qualifyingMilesXPaths: AirlineHTMLFieldXPath.labelValueGroup(forLabel: "定级积分")
                + AirlineHTMLFieldXPath.labelValueGroup(forLabel: "升级积分"),
            qualifyingSegmentsXPaths: AirlineHTMLFieldXPath.labelValueGroup(forLabel: "定级航段")
                + AirlineHTMLFieldXPath.labelValueGroup(forLabel: "升级航段"),
            tierNameXPaths: [
                .init("//*[@id='m_grade']"),
                .exactLeafBadges(["白金卡", "金卡", "银卡", "金鹏卡", "普卡"], excludingAncestorTexts: ["升级", "保级"])
            ],
            memberNumberXPaths: [
                .init("//*[@id='m_card']")
            ] + AirlineHTMLFieldXPath.labelValueGroup(forLabel: "金鹏卡号")
              + AirlineHTMLFieldXPath.labelValueGroup(forLabel: "会员卡号"),
            rollingExpiryDateXPaths: [
                .init("//*[@id='jfyxq']")
            ] + AirlineHTMLFieldXPath.labelValueGroup(forLabel: "积分有效期"),
            rollingExpiryNote: "金鹏积分滚动到期（任意变动顺延 24 个月）"
        )
    }
}

// MARK: - 6. Xiamen Air (Egret Club / ffp.xiamenair.com)

/// Official Egret Club adapter derived from `ffp.xiamenair.com/assets/{accountApi,score,index-LrmYdM9K}.js`:
/// - `GET /user/points/queryAnnualCumulative` -> `code == 0`, `result.generalBalance` (spendable balance),
///   `result.expiringPoint`, `result.expiringDate`.
/// - `GET /user/points/queryPointValidDateList` -> `code == 0`, `result: [{ validDate, balance }]` (per-batch expiry table).
/// - `GET /user/mem/info?requireToken=true` & `POST /user/FfpClub/getOutline` -> member card number and tier.
public struct XiamenAirMileageAdapter: AirlineMileageAdapter {
    public let issuerName = "厦门航空"
    public let allowedRootDomains = ["xiamenair.com"]
    public let endpointMatchPatterns = [
        "/user/points/queryannualcumulative",
        "/user/points/querypointvaliddatelist",
        "/user/egretclub/my/egret/info",
        "/user/mem/info",
        "/user/ffpclub/getoutline"
    ]

    public static let annualCumulativeURL = "https://ffp.xiamenair.com/user/points/queryAnnualCumulative"
    public static let validDateListURL = "https://ffp.xiamenair.com/user/points/queryPointValidDateList"
    public static let egretInfoURL = "https://ffp.xiamenair.com/user/egretClub/my/egret/info"
    public static let memberInfoURL = "https://ffp.xiamenair.com/user/mem/info?requireToken=true"

    public init() {}

    public func defaultEndpoints(for credential: AirlineAuthSessionCredential) -> [AirlineCapturedEndpoint] {
        guard !credential.cookies.isEmpty || !credential.authHeaders.isEmpty else { return [] }
        let headers = [
            "Accept": "application/json",
            "Referer": "https://ffp.xiamenair.com/scoreDetail"
        ]
        return [
            AirlineCapturedEndpoint(
                urlString: Self.annualCumulativeURL,
                method: "GET",
                extraHeaders: headers
            ),
            AirlineCapturedEndpoint(
                urlString: Self.validDateListURL,
                method: "GET",
                extraHeaders: headers
            ),
            AirlineCapturedEndpoint(
                urlString: Self.egretInfoURL,
                method: "GET",
                extraHeaders: headers
            ),
            AirlineCapturedEndpoint(
                urlString: Self.memberInfoURL,
                method: "GET",
                extraHeaders: headers
            )
        ]
    }

    public func isAuthExpiredResponse(statusCode: Int, finalURL: URL?, bodyText: String) -> Bool {
        if let host = finalURL?.host?.lowercased(), host.contains("ecipuia.xiamenair.com") {
            return true
        }
        guard let data = bodyText.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return false
        }
        if let code = AirlineAdapterParsingHelpers.number(from: dict["code"]).map(Int.init),
           code == 401 || code == 403 || code == 10001 || code == 40100 || code == 40101 {
            return true
        }
        return false
    }

    public func parseJSONResponse(
        _ jsonObject: Any,
        from endpointURL: URL?,
        referenceDate: Date
    ) -> AirlineAdapterParseResult {
        guard let root = jsonObject as? [String: Any] else { return .unrecognized }
        if let code = AirlineAdapterParsingHelpers.number(from: root["code"]).map(Int.init),
           code != 0 && code != 200 {
            let isAuthCode = code == 401 || code == 403 || code == 10001 || code == 40100 || code == 40101
            return isAuthCode ? .ignored : .transientError("code=\(code)")
        }

        let tz = governingTimeZone
        // Case A: `queryPointValidDateList` returns `result: [{ validDate, balance }]` — do NOT confuse row `balance` with total balance!
        // Always return `.parsed(..., expiryBatchesVerified: true)` even when empty so we never fall back to generic parsing.
        if let validList = root["result"] as? [[String: Any]] {
            var batches: [ParsedMileageExpiryBatch] = []
            for row in validList {
                guard let date = AirlineJSONParser.parseExpiryDate(
                    fromValue: row["validDate"] ?? row["expireDate"] ?? row["expiringDate"],
                    referenceDate: referenceDate,
                    timeZone: tz
                ),
                let amt = AirlineAdapterParsingHelpers.number(from: row["balance"] ?? row["point"] ?? row["points"]),
                amt > 0, amt <= 100_000_000 else { continue }
                batches.append(ParsedMileageExpiryBatch(expireDate: date, milesAmount: amt, note: "厦航白鹭积分到期批次"))
            }
            return .parsed(ParsedMileageSnapshot(
                issuerName: issuerName,
                programName: "白鹭俱乐部",
                expiringBatches: AirlineAdapterParsingHelpers.sumBatchesByDay(batches, timeZone: tz),
                expiryBatchesVerified: true
            ))
        }

        // Case B: `queryAnnualCumulative`, `egretClub/my/egret/info`, `user/mem/info`, or `FfpClub/getOutline`.
        let payload = (root["result"] as? [String: Any])
            ?? (root["data"] as? [String: Any])
            ?? root
        let memberDetail = (payload["memberDetail"] as? [String: Any]) ?? payload

        let balance = AirlineAdapterParsingHelpers.number(from: payload["generalBalance"])
            ?? AirlineAdapterParsingHelpers.number(from: payload["availablePoint"])
            ?? AirlineAdapterParsingHelpers.number(from: payload["usablePoint"])
            ?? AirlineAdapterParsingHelpers.number(from: payload["pointBalance"])

        let qualifyingSegments = AirlineAdapterParsingHelpers.number(from: memberDetail["qualifyingSegments"])
            ?? AirlineAdapterParsingHelpers.number(from: memberDetail["upgradeSegment"])
            ?? AirlineAdapterParsingHelpers.number(from: memberDetail["flightSegment"])
            ?? AirlineAdapterParsingHelpers.number(from: memberDetail["segment"])
            ?? AirlineAdapterParsingHelpers.number(from: payload["segment"])

        let qualifyingMiles = AirlineAdapterParsingHelpers.number(from: memberDetail["thisYearRatingPoints"])
            ?? AirlineAdapterParsingHelpers.number(from: memberDetail["ratingPoints"])
            ?? AirlineAdapterParsingHelpers.number(from: payload["qualifyingPoints"])

        let memberMasked = AirlineAdapterParsingHelpers.normalizeMemberNumber(
            AirlineAdapterParsingHelpers.string(from: payload["cardNo"])
                ?? AirlineAdapterParsingHelpers.string(from: memberDetail["cardNo"])
                ?? AirlineAdapterParsingHelpers.string(from: payload["ffpNo"])
                ?? AirlineAdapterParsingHelpers.string(from: payload["cid"])
                ?? AirlineAdapterParsingHelpers.string(from: payload["memberNo"])
        )

        let rawTier = AirlineAdapterParsingHelpers.string(from: payload["cardLevelName"])
            ?? AirlineAdapterParsingHelpers.string(from: payload["levelName"])
            ?? AirlineAdapterParsingHelpers.string(from: payload["tierName"])
            ?? AirlineAdapterParsingHelpers.string(from: memberDetail["grdType"])
            ?? AirlineAdapterParsingHelpers.string(from: payload["cardLevel"])
        let tierName = rawTier.flatMap(mapTier)

        var batches: [ParsedMileageExpiryBatch] = []
        if let expDate = AirlineJSONParser.parseExpiryDate(
            fromValue: payload["expiringDate"],
            referenceDate: referenceDate,
            timeZone: tz
        ),
        let expPts = AirlineAdapterParsingHelpers.number(from: payload["expiringPoint"]),
        expPts > 0, expPts <= 100_000_000 {
            batches.append(ParsedMileageExpiryBatch(expireDate: expDate, milesAmount: expPts, note: "厦航白鹭近期到期积分"))
        }

        let snap = ParsedMileageSnapshot(
            issuerName: issuerName,
            programName: "白鹭俱乐部",
            tierName: tierName,
            memberNumber: memberMasked,
            availableBalance: balance,
            qualifyingSegments: qualifyingSegments,
            qualifyingMiles: qualifyingMiles,
            expiringBatches: AirlineAdapterParsingHelpers.sumBatchesByDay(batches, timeZone: tz),
            expiryBatchesVerified: !batches.isEmpty
        )
        return (snap.hasUsefulData || tierName != nil || memberMasked != nil)
            ? .parsed(snap)
            : .unrecognized
    }

    public var htmlXPathSpec: AirlineHTMLXPathSpec? {
        AirlineHTMLXPathSpec(
            programName: "白鹭俱乐部",
            pageURLPathSubstrings: ["/scoredetail", "/myaccount"],
            requiredPageXPaths: [
                "//*[contains(normalize-space(.), '白鹭积分') or contains(normalize-space(.), '可用积分')]"
            ],
            loginPageXPaths: [
                "//input[@type='password']"
            ],
            balanceXPaths: AirlineHTMLFieldXPath.labelValueGroup(forLabel: "可用积分")
                + AirlineHTMLFieldXPath.labelValueGroup(forLabel: "白鹭积分")
                + AirlineHTMLFieldXPath.labelValueGroup(forLabel: "通用积分"),
            qualifyingMilesXPaths: AirlineHTMLFieldXPath.labelValueGroup(forLabel: "本年定级积分")
                + AirlineHTMLFieldXPath.labelValueGroup(forLabel: "定级积分"),
            qualifyingSegmentsXPaths: AirlineHTMLFieldXPath.labelValueGroup(forLabel: "本年定级航段")
                + AirlineHTMLFieldXPath.labelValueGroup(forLabel: "定级航段"),
            tierNameXPaths: [
                .exactLeafBadges(["黑钻卡", "白金卡", "金卡", "银卡", "普卡"], excludingAncestorTexts: ["升级", "保级"])
            ] + AirlineHTMLFieldXPath.labelValueGroup(forLabel: "会员等级"),
            memberNumberXPaths: AirlineHTMLFieldXPath.labelValueGroup(forLabel: "白鹭卡号")
                + AirlineHTMLFieldXPath.labelValueGroup(forLabel: "会员卡号")
                + AirlineHTMLFieldXPath.labelValueGroup(forLabel: "卡号"),
            expiryTableRules: [
                .headerMatched(headerKeywords: ["有效期", "到期", "失效"], defaultNote: "厦航白鹭积分到期批次")
            ],
            zeroExpiryIndicatorXPaths: [
                AirlineHTMLTableXPathRule.tableScopedEmptyXPath(headerKeywords: ["有效期", "到期", "失效"]),
                "//*[contains(normalize-space(.), '无即将到期') or contains(normalize-space(.), '暂无即将到期') or contains(normalize-space(.), '暂无到期')]"
            ]
        )
    }

    public func normalizeHTMLTier(_ rawTier: String) -> String? {
        mapTier(rawTier)
    }

    private func mapTier(_ raw: String) -> String? {
        let upper = raw.uppercased()
        if upper.contains("黑钻") || upper.contains("BLACK") { return "黑钻卡" }
        if upper.contains("白金") || upper == "PLT" || upper == "PLATINUM" { return "白金卡" }
        if upper.contains("金") || upper == "GOLD" || upper == "G" { return "金卡" }
        if upper.contains("银") || upper == "SILVER" || upper == "S" { return "银卡" }
        if upper.contains("普") || upper == "NORMAL" || upper == "BLUE" || upper == "STANDARD" { return "普卡" }
        return raw.count <= 12 ? raw : nil
    }
}

// MARK: - 7. Cathay Pacific (Asia Miles / www.cathaypacific.com)

/// Official Cathay / Asia Miles adapter derived from `cathaypacific.com` `acclrp/clientlib-react.min.js`:
/// - Member profile payload: `asiaMiles` (spendable miles — strictly ignores `clubPoints`/`statusPoints`),
///   `membershipNumber`, `tierCode` (`DM`/`GO`/`SL`/`GR`).
/// - Miles details endpoint (`mpoMilesServicesMilesDetails`):
///   `awardMilesExpiryInfo` (legacy time-based batches as paired `*ExpiryDate`/`*ExpiryMiles` keys OR array of `{expiryDate, expiryMiles}`)
///   and `activityBucketInfo.{ expiryDate, expiryMiles }` (18-month rolling activity deadline).
public struct CathayPacificMileageAdapter: AirlineMileageAdapter {
    public let issuerName = "国泰航空"
    public let allowedRootDomains = ["cathaypacific.com", "asiamiles.com"]
    public let endpointMatchPatterns = [
        "milesdetails",
        "miles-details",
        "asiamiles",
        "memberprofile",
        "member-profile",
        "/mpo/",
        "/clp/",
        "loyalty",
        "account-overview"
    ]

    public init() {}

    public func isAuthExpiredResponse(statusCode: Int, finalURL: URL?, bodyText: String) -> Bool {
        if let urlStr = finalURL?.absoluteString.lowercased(),
           urlStr.contains("sign-in") || urlStr.contains("signin") || urlStr.contains("login") {
            return true
        }
        guard let data = bodyText.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return false
        }
        if let errors = dict["errors"] as? [[String: Any]] {
            for err in errors {
                let code = AirlineAdapterParsingHelpers.string(from: err["code"])?.lowercased() ?? ""
                let msg = AirlineAdapterParsingHelpers.string(from: err["message"])?.lowercased() ?? ""
                if code.contains("401") || code.contains("unauth") || code.contains("session")
                    || msg.contains("session") || msg.contains("expired") || msg.contains("sign in") {
                    return true
                }
            }
        }
        return false
    }

    public func parseJSONResponse(
        _ jsonObject: Any,
        from endpointURL: URL?,
        referenceDate: Date
    ) -> AirlineAdapterParseResult {
        guard let root = jsonObject as? [String: Any] else { return .unrecognized }
        if let errors = root["errors"] as? [[String: Any]], !errors.isEmpty, root["data"] == nil {
            let isAuth = errors.contains { err in
                let code = AirlineAdapterParsingHelpers.string(from: err["code"])?.lowercased() ?? ""
                let msg = AirlineAdapterParsingHelpers.string(from: err["message"])?.lowercased() ?? ""
                return code.contains("401") || code.contains("unauth") || code.contains("session")
                    || msg.contains("session") || msg.contains("expired") || msg.contains("sign in")
            }
            if isAuth { return .ignored }
            let detail = AirlineAdapterParsingHelpers.string(from: errors.first?["code"])
                ?? AirlineAdapterParsingHelpers.string(from: errors.first?["message"])
                ?? "errors"
            return .transientError(detail)
        }
        let data = (root["data"] as? [String: Any]) ?? root
        let profile = (data["profile"] as? [String: Any])
            ?? (data["memberProfile"] as? [String: Any])
            ?? data

        // Strictly use `asiaMiles` / `awardMiles` for spendable balance; capture `clubPoints`/`statusPoints` & sectors as qualification metrics.
        let balance = AirlineAdapterParsingHelpers.number(from: profile["asiaMiles"])
            ?? AirlineAdapterParsingHelpers.number(from: data["asiaMiles"])
            ?? AirlineAdapterParsingHelpers.number(from: profile["awardMiles"])
            ?? AirlineAdapterParsingHelpers.number(from: data["availableMiles"])

        let qualifyingSegments = AirlineAdapterParsingHelpers.number(from: profile["qualifyingSectors"])
            ?? AirlineAdapterParsingHelpers.number(from: data["qualifyingSectors"])
            ?? AirlineAdapterParsingHelpers.number(from: data["sectors"])
            ?? AirlineAdapterParsingHelpers.number(from: data["lifeStatusSectors"])
        let qualifyingMiles = AirlineAdapterParsingHelpers.number(from: profile["clubPoints"])
            ?? AirlineAdapterParsingHelpers.number(from: data["clubPoints"])
            ?? AirlineAdapterParsingHelpers.number(from: profile["statusPoints"])
            ?? AirlineAdapterParsingHelpers.number(from: data["statusPoints"])

        let memberMasked = AirlineAdapterParsingHelpers.normalizeMemberNumber(
            AirlineAdapterParsingHelpers.string(from: profile["membershipNumber"])
                ?? AirlineAdapterParsingHelpers.string(from: data["membershipNumber"])
                ?? AirlineAdapterParsingHelpers.string(from: profile["memberNumber"])
        )

        let rawTier = AirlineAdapterParsingHelpers.string(from: profile["tierCode"])
            ?? AirlineAdapterParsingHelpers.string(from: data["tierCode"])
            ?? AirlineAdapterParsingHelpers.string(from: profile["currentTier"])
            ?? AirlineAdapterParsingHelpers.string(from: profile["tier"])
        let tierName = rawTier.flatMap(mapTierCode)

        let tz = governingTimeZone
        var batches: [ParsedMileageExpiryBatch] = []
        var sawExpiryStructure = false
        var rollingExpiryDate: Date?
        var rollingExpiryNote: String?

        // 1. Parse `awardMilesExpiryInfo` (both paired-key dictionary and array-of-objects formats).
        if let expiryDict = data["awardMilesExpiryInfo"] as? [String: Any] {
            sawExpiryStructure = true
            var datesByPrefix: [String: Date] = [:]
            var milesByPrefix: [String: Double] = [:]
            for (k, v) in expiryDict {
                if let range = k.range(of: "ExpiryDate", options: .caseInsensitive) {
                    let prefix = String(k[..<range.lowerBound]).lowercased()
                    if let d = AirlineJSONParser.parseExpiryDate(fromValue: v, referenceDate: referenceDate, timeZone: tz) {
                        datesByPrefix[prefix] = d
                    }
                } else if let range = k.range(of: "ExpiryMiles", options: .caseInsensitive) {
                    let prefix = String(k[..<range.lowerBound]).lowercased()
                    if let m = AirlineAdapterParsingHelpers.number(from: v), m > 0, m <= 100_000_000 {
                        milesByPrefix[prefix] = m
                    }
                }
            }
            for (prefix, date) in datesByPrefix {
                if let miles = milesByPrefix[prefix], miles > 0 {
                    batches.append(ParsedMileageExpiryBatch(expireDate: date, milesAmount: miles, note: "亚洲万里通定期到期里数"))
                }
            }
        } else if let expiryArr = data["awardMilesExpiryInfo"] as? [[String: Any]] {
            sawExpiryStructure = true
            for row in expiryArr {
                guard let d = AirlineJSONParser.parseExpiryDate(
                    fromValue: row["expiryDate"] ?? row["expireDate"],
                    referenceDate: referenceDate,
                    timeZone: tz
                ),
                let m = AirlineAdapterParsingHelpers.number(from: row["expiryMiles"] ?? row["miles"]),
                m > 0, m <= 100_000_000 else { continue }
                batches.append(ParsedMileageExpiryBatch(expireDate: d, milesAmount: m, note: "亚洲万里通定期到期里数"))
            }
        }

        // 2. Parse 18-month activity-based rolling expiry bucket (`activityBucketInfo`).
        //    When `expiryMiles` is absent, allocate only `max(0, balance - sumOfFixedBatches)` so fixed + rolling
        //    never double-count against `availableBalance`; when `balance` is absent, preserve `rollingExpiryDate`
        //    so `mergeSnapshots` computes `max(0, balance - sumOfFixedBatches)` with `memberProfile.asiaMiles`.
        if let bucket = data["activityBucketInfo"] as? [String: Any] {
            sawExpiryStructure = true
            if let expDate = AirlineJSONParser.parseExpiryDate(
                fromValue: bucket["expiryDate"],
                referenceDate: referenceDate,
                timeZone: tz
            ) {
                let note = "亚洲万里通 18 个月滚动保活截止日"
                if let explicitMiles = AirlineAdapterParsingHelpers.number(from: bucket["expiryMiles"]) {
                    if explicitMiles > 0, explicitMiles <= 100_000_000 {
                        batches.append(ParsedMileageExpiryBatch(
                            expireDate: expDate,
                            milesAmount: explicitMiles,
                            note: note
                        ))
                    }
                } else {
                    rollingExpiryDate = expDate
                    rollingExpiryNote = note
                    if let balance, balance > 0, balance <= 100_000_000 {
                        let fixedSum = batches.reduce(0.0) { $0 + $1.milesAmount }
                        let remaining = max(0, balance - fixedSum)
                        if remaining > 0 {
                            batches.append(ParsedMileageExpiryBatch(
                                expireDate: expDate,
                                milesAmount: remaining,
                                note: note
                            ))
                        }
                    }
                }
            }
        }

        let snap = ParsedMileageSnapshot(
            issuerName: issuerName,
            programName: "亚洲万里通",
            tierName: tierName,
            memberNumber: memberMasked,
            availableBalance: balance,
            qualifyingSegments: qualifyingSegments,
            qualifyingMiles: qualifyingMiles,
            expiringBatches: AirlineAdapterParsingHelpers.sumBatchesByDay(batches, timeZone: tz),
            expiryBatchesVerified: sawExpiryStructure,
            rollingExpiryDate: rollingExpiryDate,
            rollingExpiryNote: rollingExpiryNote
        )
        return (snap.hasUsefulData || snap.expiryBatchesVerified || tierName != nil || memberMasked != nil)
            ? .parsed(snap)
            : .unrecognized
    }

    public var htmlXPathSpec: AirlineHTMLXPathSpec? {
        AirlineHTMLXPathSpec(
            programName: "亚洲万里通",
            pageURLPathSubstrings: ["/membership/my-account", "/account-overview"],
            requiredPageXPaths: [
                "//*[contains(normalize-space(.), '亚洲万里通') or contains(normalize-space(.), 'Asia Miles')]"
            ],
            loginPageXPaths: [
                "//input[@type='password']"
            ],
            balanceXPaths: AirlineHTMLFieldXPath.labelValueGroup(forLabel: "亚洲万里通里数")
                + AirlineHTMLFieldXPath.labelValueGroup(forLabel: "可用里数")
                + AirlineHTMLFieldXPath.labelValueGroup(forLabel: "Asia Miles"),
            qualifyingMilesXPaths: AirlineHTMLFieldXPath.labelValueGroup(forLabel: "会籍积分")
                + AirlineHTMLFieldXPath.labelValueGroup(forLabel: "Status Points"),
            qualifyingSegmentsXPaths: AirlineHTMLFieldXPath.labelValueGroup(forLabel: "会籍航段")
                + AirlineHTMLFieldXPath.labelValueGroup(forLabel: "Status Sectors"),
            tierNameXPaths: [
                .exactLeafBadges(["钻石卡", "金卡", "银卡", "绿卡", "Diamond", "Gold", "Silver", "Green"], excludingAncestorTexts: ["升级", "Upgrade"])
            ] + AirlineHTMLFieldXPath.labelValueGroup(forLabel: "会籍级别"),
            memberNumberXPaths: AirlineHTMLFieldXPath.labelValueGroup(forLabel: "会员号码")
                + AirlineHTMLFieldXPath.labelValueGroup(forLabel: "Membership number")
                + AirlineHTMLFieldXPath.labelValueGroup(forLabel: "Membership No"),
            rollingExpiryDateXPaths: AirlineHTMLFieldXPath.labelValueGroup(forLabel: "里数有效期")
                + AirlineHTMLFieldXPath.labelValueGroup(forLabel: "Expiry date"),
            rollingExpiryNote: "亚洲万里通 18 个月滚动保活截止日",
            expiryTableRules: [
                .headerMatched(headerKeywords: ["到期", "Expiry", "Expiration"], defaultNote: "亚洲万里通定期到期里数")
            ],
            zeroExpiryIndicatorXPaths: [
                AirlineHTMLTableXPathRule.tableScopedEmptyXPath(headerKeywords: ["到期", "Expiry", "Expiration"]),
                "//*[contains(normalize-space(.), 'No expiring') or contains(normalize-space(.), '无即将到期') or contains(normalize-space(.), '暂无即将到期') or contains(normalize-space(.), '暂无到期')]"
            ]
        )
    }

    public func normalizeHTMLTier(_ rawTier: String) -> String? {
        mapTierCode(rawTier)
    }

    private func mapTierCode(_ code: String) -> String? {
        switch code.uppercased() {
        case "DM", "DIA", "DIAMOND": return "钻石卡"
        case "GO", "GOL", "GOLD": return "金卡"
        case "SL", "SIL", "SILVER": return "银卡"
        case "GR", "GRN", "GREEN": return "绿卡"
        default:
            return code.range(of: #"(卡|钻|金|银|绿)"#, options: .regularExpression) != nil ? code : nil
        }
    }
}

// MARK: - 8. All Nippon Airways (ANA Mileage Club / www.ana.co.jp)

/// Official ANA Mileage Club adapter derived from `ana.co.jp/common-layout2/js/api/login-logout.bundle.js`:
/// - Endpoints: `amcmember/api/v1/member`, `amcmember-decrypt/api/v1/cookie`, and `amcprofile` balance/expiry endpoints.
/// - Strictly extracts spendable AMC miles while ignoring `premiumPoint`/`premiumPoints`, `skyCoin`, and `lifetimeMiles`.
/// - Detects ANA `loginStatus` (`"3"` / `"0"` / `"NOT_LOGIN"`) unauthenticated responses.
public struct ANAMileageAdapter: AirlineMileageAdapter {
    public let issuerName = "全日空"
    public let allowedRootDomains = ["ana.co.jp"]
    public let endpointMatchPatterns = [
        "amcmember/api/v1/member",
        "amcmember-decrypt/api/v1/cookie",
        "amcmember",
        "amcprofile",
        "mileage",
        "mile"
    ]

    public static let memberURL = "https://www.ana.co.jp/amcmember/api/v1/member"

    public init() {}

    public func defaultEndpoints(for credential: AirlineAuthSessionCredential) -> [AirlineCapturedEndpoint] {
        guard !credential.cookies.isEmpty || !credential.authHeaders.isEmpty else { return [] }
        return [
            AirlineCapturedEndpoint(
                urlString: Self.memberURL,
                method: "GET",
                extraHeaders: [
                    "Accept": "application/json",
                    "Referer": "https://www.ana.co.jp/zh/cn/amc/"
                ]
            )
        ]
    }

    public func isAuthExpiredResponse(statusCode: Int, finalURL: URL?, bodyText: String) -> Bool {
        if let urlStr = finalURL?.absoluteString.lowercased(),
           urlStr.contains("login") || urlStr.contains("/nfd/er.html") {
            return true
        }
        guard let data = bodyText.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return false
        }
        let loginState = (AirlineAdapterParsingHelpers.string(from: dict["loginStatus"])
            ?? AirlineAdapterParsingHelpers.string(from: dict["loginState"])
            ?? AirlineAdapterParsingHelpers.string(from: (dict["data"] as? [String: Any])?["loginStatus"]))?.uppercased()
        if loginState == "3" || loginState == "0" || loginState == "NOT_LOGIN" {
            return true
        }
        return false
    }

    public func parseJSONResponse(
        _ jsonObject: Any,
        from endpointURL: URL?,
        referenceDate: Date
    ) -> AirlineAdapterParseResult {
        guard let root = jsonObject as? [String: Any] else { return .unrecognized }
        let loginState = (AirlineAdapterParsingHelpers.string(from: root["loginStatus"])
            ?? AirlineAdapterParsingHelpers.string(from: root["loginState"])
            ?? AirlineAdapterParsingHelpers.string(from: (root["data"] as? [String: Any])?["loginStatus"]))?.uppercased()
        if loginState == "3" || loginState == "0" || loginState == "NOT_LOGIN" {
            return .ignored
        }
        if let errors = root["errors"] as? [[String: Any]], !errors.isEmpty, root["data"] == nil {
            let detail = AirlineAdapterParsingHelpers.string(from: errors.first?["code"])
                ?? AirlineAdapterParsingHelpers.string(from: errors.first?["message"])
                ?? "errors"
            return .transientError(detail)
        }
        if let errCode = AirlineAdapterParsingHelpers.string(from: root["errorCode"]), !errCode.isEmpty {
            return .transientError("errorCode=\(errCode)")
        }
        if let rc = AirlineAdapterParsingHelpers.string(from: root["resultCode"])?.uppercased(),
           rc != "0" && rc != "00" && rc != "200" && rc != "OK" && rc != "SUCCESS" {
            return .transientError("resultCode=\(rc)")
        }

        let data = (root["data"] as? [String: Any]) ?? root
        let member = (data["member"] as? [String: Any])
            ?? (data["memberInfo"] as? [String: Any])
            ?? data

        // Extract spendable AMC miles only; record `premiumPoints` & flight counts separately as qualification metrics.
        let balance = AirlineAdapterParsingHelpers.number(from: member["mileBalance"])
            ?? AirlineAdapterParsingHelpers.number(from: member["availableMiles"])
            ?? AirlineAdapterParsingHelpers.number(from: member["currentMiles"])
            ?? AirlineAdapterParsingHelpers.number(from: member["mileageBalance"])
            ?? AirlineAdapterParsingHelpers.number(from: member["totalMiles"])
            ?? AirlineAdapterParsingHelpers.number(from: member["miles"])

        let qualifyingSegments = AirlineAdapterParsingHelpers.number(from: member["flightCount"])
            ?? AirlineAdapterParsingHelpers.number(from: member["boardingCount"])
            ?? AirlineAdapterParsingHelpers.number(from: member["qualifyingSegments"])
            ?? AirlineAdapterParsingHelpers.number(from: member["segments"])
        let qualifyingMiles = AirlineAdapterParsingHelpers.number(from: member["premiumPoints"])
            ?? AirlineAdapterParsingHelpers.number(from: member["premiumPoint"])

        let memberMasked = AirlineAdapterParsingHelpers.normalizeMemberNumber(
            AirlineAdapterParsingHelpers.string(from: member["amcNumber"])
                ?? AirlineAdapterParsingHelpers.string(from: member["customerNumber"])
                ?? AirlineAdapterParsingHelpers.string(from: member["memberNo"])
                ?? AirlineAdapterParsingHelpers.string(from: member["membershipNumber"])
        )

        let rawTier = AirlineAdapterParsingHelpers.string(from: member["serviceStatus"])
            ?? AirlineAdapterParsingHelpers.string(from: member["statusCode"])
            ?? AirlineAdapterParsingHelpers.string(from: member["memberStatus"])
            ?? AirlineAdapterParsingHelpers.string(from: member["tierCode"])
            ?? AirlineAdapterParsingHelpers.string(from: member["tierName"])
        let tierName = rawTier.flatMap(mapStatus)

        let tz = governingTimeZone
        var batches: [ParsedMileageExpiryBatch] = []
        var sawExpiryStructure = false
        let expiryLists = [
            member["expiringMilesList"],
            member["expirationList"],
            member["expireList"],
            member["monthlyExpiryList"],
            member["mileageExpiry"],
            data["expiringMilesList"],
            data["expirationList"]
        ]
        for candidate in expiryLists {
            if let rows = candidate as? [[String: Any]] {
                sawExpiryStructure = true
                for row in rows {
                    guard let date = AirlineJSONParser.parseExpiryDate(
                        fromValue: row["expireDate"] ?? row["expiryDate"] ?? row["expirationDate"] ?? row["expireMonth"] ?? row["month"],
                        referenceDate: referenceDate,
                        timeZone: tz
                    ),
                    let miles = AirlineAdapterParsingHelpers.number(
                        from: row["expireMiles"] ?? row["expiringMiles"] ?? row["expiryMiles"] ?? row["miles"] ?? row["mileage"] ?? row["amount"]
                    ),
                    miles > 0, miles <= 100_000_000 else { continue }
                    batches.append(ParsedMileageExpiryBatch(expireDate: date, milesAmount: miles, note: "ANA 里程月度到期批次"))
                }
                if !batches.isEmpty {
                    break
                }
            }
        }

        let snap = ParsedMileageSnapshot(
            issuerName: issuerName,
            programName: "ANA Mileage Club",
            tierName: tierName,
            memberNumber: memberMasked,
            availableBalance: balance,
            qualifyingSegments: qualifyingSegments,
            qualifyingMiles: qualifyingMiles,
            expiringBatches: AirlineAdapterParsingHelpers.sumBatchesByDay(batches, timeZone: tz),
            expiryBatchesVerified: sawExpiryStructure
        )
        return (snap.hasUsefulData || snap.expiryBatchesVerified || tierName != nil || memberMasked != nil)
            ? .parsed(snap)
            : .unrecognized
    }

    public var htmlXPathSpec: AirlineHTMLXPathSpec? {
        AirlineHTMLXPathSpec(
            programName: "ANA Mileage Club",
            pageURLPathSubstrings: ["/amc/"],
            requiredPageXPaths: [
                "//*[contains(normalize-space(.), '里程余额') or contains(normalize-space(.), 'Mile Balance') or contains(normalize-space(.), '保有マイル')]"
            ],
            loginPageXPaths: [
                "//input[@type='password']"
            ],
            balanceXPaths: AirlineHTMLFieldXPath.labelValueGroup(forLabel: "里程余额")
                + AirlineHTMLFieldXPath.labelValueGroup(forLabel: "有效里程")
                + AirlineHTMLFieldXPath.labelValueGroup(forLabel: "Mile Balance")
                + AirlineHTMLFieldXPath.labelValueGroup(forLabel: "保有マイル"),
            qualifyingMilesXPaths: AirlineHTMLFieldXPath.labelValueGroup(forLabel: "优质积分")
                + AirlineHTMLFieldXPath.labelValueGroup(forLabel: "Premium Points")
                + AirlineHTMLFieldXPath.labelValueGroup(forLabel: "プレミアムポイント"),
            qualifyingSegmentsXPaths: AirlineHTMLFieldXPath.labelValueGroup(forLabel: "搭乘次数")
                + AirlineHTMLFieldXPath.labelValueGroup(forLabel: "Flight Count"),
            tierNameXPaths: [
                .exactLeafBadges(["钻石卡", "白金卡", "铜卡", "SFC 会员", "Diamond", "Platinum", "Bronze"], excludingAncestorTexts: ["升级", "Upgrade"])
            ] + AirlineHTMLFieldXPath.labelValueGroup(forLabel: "会员等级"),
            memberNumberXPaths: AirlineHTMLFieldXPath.labelValueGroup(forLabel: "客户号")
                + AirlineHTMLFieldXPath.labelValueGroup(forLabel: "AMC Number")
                + AirlineHTMLFieldXPath.labelValueGroup(forLabel: "お客様番号"),
            expiryTableRules: [
                .headerMatched(headerKeywords: ["到期", "有效期限", "有効期限", "Expiration", "Expiry"], defaultNote: "ANA 里程月度到期批次")
            ],
            zeroExpiryIndicatorXPaths: [
                AirlineHTMLTableXPathRule.tableScopedEmptyXPath(headerKeywords: ["到期", "有效期限", "有効期限", "Expiration", "Expiry"]),
                "//*[contains(normalize-space(.), 'No expiring') or contains(normalize-space(.), '无即将到期') or contains(normalize-space(.), '暂无即将到期') or contains(normalize-space(.), '暂无到期')]"
            ]
        )
    }

    public func normalizeHTMLTier(_ rawTier: String) -> String? {
        mapStatus(rawTier)
    }

    private func mapStatus(_ raw: String) -> String? {
        let upper = raw.uppercased()
        if upper.contains("DIA") || upper.contains("钻石") { return "钻石卡" }
        if upper.contains("PLT") || upper.contains("PLATINUM") || upper.contains("白金") { return "白金卡" }
        if upper.contains("BRZ") || upper.contains("BRONZE") || upper.contains("铜") { return "铜卡" }
        if upper.contains("SFC") { return "SFC 会员" }
        if upper == "AMC" || upper == "GENERAL" || upper == "REGULAR" || upper == "STANDARD" { return "普卡" }
        return raw.count <= 12 ? raw : nil
    }
}

// MARK: - 9. Shenzhen Airlines (PhoenixMiles · Shenzhen / sf.shenzhenair.com)

/// Shenzhen Airlines portal adapter (`sf.shenzhenair.com/szffp-web/` + shared PhoenixMiles `ffp.airchina.com.cn`).
/// Delegates PhoenixMiles JSON payloads to `AirChinaMileageAdapter` while preserving Shenzhen Airlines branding
/// and allowing generic JSON parsing for `szffp-web` portal responses captured during login.
public struct ShenzhenAirMileageAdapter: AirlineMileageAdapter {
    public let issuerName = "深圳航空"
    public let allowedRootDomains = ["shenzhenair.com", "airchina.com.cn", "airchina.com"]
    public let endpointMatchPatterns = [
        "/szffp-web/membermanage/",
        "/szffp-web/mileageoverview/",
        "memberoverview",
        "mileoverview",
        "/jsonapi/logininfo",
        "/app/memberinfo",
        "querymileageprefailure"
    ]

    public static let memberOverviewURL = "https://sf.shenzhenair.com/szffp-web/memberManage/memberOverview"
    public static let mileOverviewURL = "https://sf.shenzhenair.com/szffp-web/mileageOverview/goMileOverview"

    private let phoenixDelegate = AirChinaMileageAdapter()

    public init() {}

    public var htmlXPathSpec: AirlineHTMLXPathSpec? {
        AirChinaMileageAdapter.sharedPhoenixXPathSpec(
            programName: "凤凰知音·深航",
            defaultExpiryNote: "深航凤凰知音预失效明细",
            currentMonthNote: "深航凤凰知音本月即将到期",
            extraPageURLSubstrings: ["/szffp-web/membermanage/", "/szffp-web/mileageoverview/"]
        )
    }

    public func normalizeHTMLTier(_ rawTier: String) -> String? {
        phoenixDelegate.normalizeHTMLTier(rawTier)
    }

    public func defaultEndpoints(for credential: AirlineAuthSessionCredential) -> [AirlineCapturedEndpoint] {
        guard !credential.cookies.isEmpty || !credential.authHeaders.isEmpty else { return [] }
        let hasShenzhenCookie = credential.cookies.contains { $0.domain.lowercased().contains("shenzhenair.com") }
        guard hasShenzhenCookie else { return [] }
        let htmlHeaders = [
            "Accept": "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8",
            "Referer": Self.memberOverviewURL
        ]
        return [
            AirlineCapturedEndpoint(urlString: Self.memberOverviewURL, method: "GET", extraHeaders: htmlHeaders),
            AirlineCapturedEndpoint(urlString: Self.mileOverviewURL, method: "GET", extraHeaders: htmlHeaders)
        ]
    }

    public func isAuthExpiredResponse(statusCode: Int, finalURL: URL?, bodyText: String) -> Bool {
        if let urlStr = finalURL?.absoluteString.lowercased(),
           urlStr.contains("/szffp-web/login/") || urlStr.contains("login/intercept") || urlStr.contains("login.airchina") {
            return true
        }
        return phoenixDelegate.isAuthExpiredResponse(statusCode: statusCode, finalURL: finalURL, bodyText: bodyText)
    }

    public func parseJSONResponse(
        _ jsonObject: Any,
        from endpointURL: URL?,
        referenceDate: Date
    ) -> AirlineAdapterParseResult {
        if let host = endpointURL?.host?.lowercased(), host.contains("airchina.com") {
            switch phoenixDelegate.parseJSONResponse(jsonObject, from: endpointURL, referenceDate: referenceDate) {
            case .parsed(var snap):
                snap.issuerName = issuerName
                snap.programName = "凤凰知音·深航"
                return .parsed(snap)
            case .transientError(let detail):
                return .transientError(detail)
            case .ignored:
                return .ignored
            case .unrecognized:
                return .unrecognized
            }
        }
        return .unrecognized
    }
}

// MARK: - 10. Sichuan Airlines (Golden Panda Club / www.sichuanair.com)

/// Sichuan Airlines Golden Panda Club adapter covering `sichuanair.com` and legacy `scal.com.cn` domains.
public struct SichuanAirMileageAdapter: AirlineMileageAdapter {
    public let issuerName = "四川航空"
    public let allowedRootDomains = ["sichuanair.com", "scal.com.cn"]
    public let endpointMatchPatterns = [
        "mileageinfo",
        "/3uair/ibe/",
        "goldenpanda",
        "panda",
        "mileage"
    ]

    public static let mileageInfoURL = "https://flights.sichuanair.com/3uair/ibe/common/mileageInfo.do"

    public init() {}

    public var htmlXPathSpec: AirlineHTMLXPathSpec? {
        AirlineHTMLXPathSpec(
            programName: "金熊猫俱乐部",
            pageURLPathSubstrings: ["mileageinfo.do", "/3uair/ibe/"],
            requiredPageXPaths: [
                "//*[contains(normalize-space(.), '可用里程') or contains(normalize-space(.), '金熊猫')]"
            ],
            loginPageXPaths: [
                "//form[contains(@action, 'login')]",
                "//input[@type='password']"
            ],
            balanceXPaths: AirlineHTMLFieldXPath.labelValueGroup(forLabel: "当前可用里程")
                + AirlineHTMLFieldXPath.labelValueGroup(forLabel: "可用里程")
                + AirlineHTMLFieldXPath.labelValueGroup(forLabel: "有效里程"),
            qualifyingMilesXPaths: AirlineHTMLFieldXPath.labelValueGroup(forLabel: "定级里程")
                + AirlineHTMLFieldXPath.labelValueGroup(forLabel: "升级里程"),
            qualifyingSegmentsXPaths: AirlineHTMLFieldXPath.labelValueGroup(forLabel: "定级航段")
                + AirlineHTMLFieldXPath.labelValueGroup(forLabel: "升级航段"),
            tierNameXPaths: [
                .exactLeafBadges(["终身白金卡", "白金卡", "金卡", "银卡", "普通卡", "普卡"], excludingAncestorTexts: ["升级", "保级"])
            ] + AirlineHTMLFieldXPath.labelValueGroup(forLabel: "会员级别")
              + AirlineHTMLFieldXPath.labelValueGroup(forLabel: "会员等级"),
            memberNumberXPaths: AirlineHTMLFieldXPath.labelValueGroup(forLabel: "金熊猫卡号")
                + AirlineHTMLFieldXPath.labelValueGroup(forLabel: "会员卡号")
                + AirlineHTMLFieldXPath.labelValueGroup(forLabel: "会员号"),
            expiryTableRules: [
                .headerMatched(headerKeywords: ["失效", "到期", "有效期"], defaultNote: "川航金熊猫里程到期批次")
            ],
            zeroExpiryIndicatorXPaths: [
                AirlineHTMLTableXPathRule.tableScopedEmptyXPath(headerKeywords: ["失效", "到期", "有效期"]),
                "//*[contains(normalize-space(.), '无即将到期') or contains(normalize-space(.), '暂无即将到期') or contains(normalize-space(.), '暂无到期') or contains(normalize-space(.), '无预失效')]"
            ]
        )
    }

    public func defaultEndpoints(for credential: AirlineAuthSessionCredential) -> [AirlineCapturedEndpoint] {
        guard !credential.cookies.isEmpty || !credential.authHeaders.isEmpty else { return [] }
        return [
            AirlineCapturedEndpoint(
                urlString: Self.mileageInfoURL,
                method: "GET",
                extraHeaders: [
                    "Accept": "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8",
                    "Referer": "https://www.sichuanair.com/"
                ]
            )
        ]
    }

    public func isAuthExpiredResponse(statusCode: Int, finalURL: URL?, bodyText: String) -> Bool {
        if let urlStr = finalURL?.absoluteString.lowercased(),
           urlStr.contains("login.do") || urlStr.contains("homeredirect.do") || urlStr.contains("signouttologin") {
            return true
        }
        return false
    }
}

// MARK: - 11. Spring Airlines (SpringPass / account.ch.com)

/// Spring Airlines SpringPass (`绿翼会员`) adapter covering `ch.com` (`account.ch.com`, `passport.ch.com`, `www.ch.com`)
/// and `springairlines.com` domains.
public struct SpringAirMileageAdapter: AirlineMileageAdapter {
    public let issuerName = "春秋航空"
    public let allowedRootDomains = ["ch.com", "springairlines.com"]
    public let endpointMatchPatterns = [
        "springpass",
        "memberrights",
        "lvyi",
        "point",
        "integral"
    ]

    public init() {}

    public var htmlXPathSpec: AirlineHTMLXPathSpec? {
        AirlineHTMLXPathSpec(
            programName: "绿翼会员",
            pageURLPathSubstrings: ["/memberrights/", "/springpass"],
            requiredPageXPaths: [
                "//*[@id='J_jifen']",
                "//div[contains(@class,'user-integral')]",
                "//*[contains(normalize-space(.), '绿翼积分') or contains(normalize-space(.), '可用积分')]"
            ],
            loginPageXPaths: [
                "//form[contains(@action, 'passport.ch.com') or contains(@action, 'login')]",
                "//input[@type='password']"
            ],
            balanceXPaths: [
                .init("//*[@id='J_jifen']"),
                .init("//div[contains(@class,'user-integral')]//p")
            ] + AirlineHTMLFieldXPath.labelValueGroup(forLabel: "可用积分")
              + AirlineHTMLFieldXPath.labelValueGroup(forLabel: "当前积分")
              + AirlineHTMLFieldXPath.labelValueGroup(forLabel: "绿翼积分"),
            qualifyingSegmentsXPaths: AirlineHTMLFieldXPath.labelValueGroup(forLabel: "定级航段")
                + AirlineHTMLFieldXPath.labelValueGroup(forLabel: "乘机次数"),
            tierNameXPaths: [
                .init("//*[@id='J_UserGrade']"),
                .init("//*[contains(@class,'this-grade') and not(contains(@class,'hide'))]"),
                .init("//*[@id='J_UserGrade']/@class"),
                .exactLeafBadges(["绿翼金卡", "绿翼银卡", "金卡", "银卡", "绿翼会员"], excludingAncestorTexts: ["升级", "规则"])
            ],
            memberNumberXPaths: AirlineHTMLFieldXPath.labelValueGroup(forLabel: "会员卡号")
                + AirlineHTMLFieldXPath.labelValueGroup(forLabel: "会员号"),
            expiryTableRules: [
                .headerMatched(headerKeywords: ["有效期", "到期", "失效"], defaultNote: "春秋绿翼积分到期批次")
            ],
            zeroExpiryIndicatorXPaths: [
                AirlineHTMLTableXPathRule.tableScopedEmptyXPath(headerKeywords: ["有效期", "到期", "失效"]),
                "//*[contains(normalize-space(.), '无即将到期') or contains(normalize-space(.), '暂无即将到期') or contains(normalize-space(.), '暂无到期')]"
            ]
        )
    }

    public func normalizeHTMLTier(_ rawTier: String) -> String? {
        let lower = rawTier.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lower.isEmpty else { return nil }
        if lower == "gm" || lower.contains("金卡") || lower.contains("gold") { return "金卡" }
        if lower == "sm" || lower.contains("银卡") || lower.contains("silver") { return "银卡" }
        if lower == "m" || lower.contains("绿翼") || lower.contains("普通") { return "绿翼会员" }
        return rawTier.count <= 12 ? rawTier : nil
    }

    public func isAuthExpiredResponse(statusCode: Int, finalURL: URL?, bodyText: String) -> Bool {
        if let host = finalURL?.host?.lowercased(), host.contains("passport.ch.com") {
            return true
        }
        return false
    }
}

// MARK: - 12. Generic Fallback Adapter (Custom Airlines)

public struct GenericAirlineMileageAdapter: AirlineMileageAdapter {
    public let issuerName: String
    public let allowedRootDomains: [String]
    public let endpointMatchPatterns: [String]

    public init(
        issuerName: String,
        allowedRootDomains: [String],
        endpointMatchPatterns: [String] = []
    ) {
        self.issuerName = issuerName
        self.allowedRootDomains = allowedRootDomains
        self.endpointMatchPatterns = endpointMatchPatterns
    }
}
