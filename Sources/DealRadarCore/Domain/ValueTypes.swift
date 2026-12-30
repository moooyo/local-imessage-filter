import CryptoKit
import Foundation

// MARK: - Deterministic UUIDv5 & ISO-8601 Time Utilities

public enum DeterministicUUID {
    /// Fixed Rewards Filter namespace UUID for deterministic record IDs.
    public static let namespace = UUID(uuidString: "7B4E2F10-9C3A-4E81-B6D2-3A5F09E1C4A8")!

    /// Generates an RFC 4122 version-5 deterministic UUID string (36-char uppercase ASCII)
    /// from `name` under `namespace`.
    public static func make(name: String, namespace: UUID = DeterministicUUID.namespace) -> String {
        var nsBytes = [UInt8](repeating: 0, count: 16)
        withUnsafeBytes(of: namespace.uuid) { raw in
            for i in 0..<16 { nsBytes[i] = raw[i] }
        }
        var data = Data(nsBytes)
        data.append(Data(name.utf8))
        let digest = Insecure.SHA1.hash(data: data)
        var bytes = Array(digest.prefix(16))
        // Set version = 5 (0101xxxx) and RFC 4122 variant (10xxxxxx)
        bytes[6] = (bytes[6] & 0x0F) | 0x50
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        let uuid = uuid_t(
            bytes[0], bytes[1], bytes[2], bytes[3],
            bytes[4], bytes[5], bytes[6], bytes[7],
            bytes[8], bytes[9], bytes[10], bytes[11],
            bytes[12], bytes[13], bytes[14], bytes[15]
        )
        return UUID(uuid: uuid).uuidString
    }

    /// Deterministic UUIDv5 for `participations.id` scoped to `(offerId, periodKey, subjectHoldingId)`.
    public static func participationID(
        offerId: String,
        periodKey: String,
        subjectHoldingId: String?
    ) -> String {
        make(name: "participation:\(offerId):\(periodKey):\(subjectHoldingId ?? "")")
    }

    /// Deterministic UUIDv5 for AI-granted `entitlements.id` from `originKey`.
    public static func entitlementID(originKey: String) -> String {
        make(name: "entitlement:\(originKey)")
    }

    /// Deterministic UUIDv5 for embedded `logs_json` entries from `originKey`.
    public static func logEntryID(originKey: String) -> String {
        make(name: "log:\(originKey)")
    }
}

public enum ISO8601Timestamp {
    private static let formatterLock = NSLock()
    private static let calendarLock = NSLock()
    private static let utcTimeZone = TimeZone(secondsFromGMT: 0)!
    static let shanghaiTimeZone = TimeZone(identifier: "Asia/Shanghai") ?? utcTimeZone

    static let utcGregorianCalendar: Calendar = {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = utcTimeZone
        return cal
    }()

    static let shanghaiGregorianCalendar: Calendar = {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = shanghaiTimeZone
        return cal
    }()

    static let utcISO8601Calendar: Calendar = {
        var cal = Calendar(identifier: .iso8601)
        cal.timeZone = utcTimeZone
        return cal
    }()

    private nonisolated(unsafe) static var calendarCache: [String: Calendar] = [:]

    static func gregorianCalendar(for timeZone: TimeZone) -> Calendar {
        if timeZone == shanghaiTimeZone { return shanghaiGregorianCalendar }
        if timeZone == utcTimeZone { return utcGregorianCalendar }
        let id = timeZone.identifier
        return calendarLock.withLock {
            if let cached = calendarCache[id] { return cached }
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = timeZone
            if calendarCache.count >= 64 { calendarCache.removeAll(keepingCapacity: true) }
            calendarCache[id] = cal
            return cal
        }
    }

    static func gregorianCalendar(forIdentifier timeZoneIdentifier: String) -> Calendar {
        if timeZoneIdentifier == "Asia/Shanghai" { return shanghaiGregorianCalendar }
        if timeZoneIdentifier == "UTC" || timeZoneIdentifier == "GMT" { return utcGregorianCalendar }
        return calendarLock.withLock {
            if let cached = calendarCache[timeZoneIdentifier] { return cached }
            let tz = TimeZone(identifier: timeZoneIdentifier) ?? utcTimeZone
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = tz
            if calendarCache.count >= 64 { calendarCache.removeAll(keepingCapacity: true) }
            calendarCache[timeZoneIdentifier] = cal
            return cal
        }
    }

    private nonisolated(unsafe) static let fractionalFormatter: ISO8601DateFormatter = {
        let fmt = ISO8601DateFormatter()
        fmt.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        fmt.timeZone = utcTimeZone
        return fmt
    }()

    private nonisolated(unsafe) static let wholeSecondFormatter: ISO8601DateFormatter = {
        let fmt = ISO8601DateFormatter()
        fmt.formatOptions = [.withInternetDateTime]
        fmt.timeZone = utcTimeZone
        return fmt
    }()

    public static func string(from date: Date = Date()) -> String {
        formatterLock.withLock {
            fractionalFormatter.string(from: date)
        }
    }

    public static func date(from string: String) -> Date? {
        // RFC3339 internet date-time requires at least 19 characters (e.g. "2026-12-01T00:00:00Z").
        // Short-circuiting skips the lock on date-only strings, and branching on `.` avoids a failing
        // fractional-second parse on every whole-second timestamp.
        let utf8 = string.utf8
        guard utf8.count >= 19 else { return nil }
        let hasFraction = utf8.contains(UInt8(ascii: "."))
        return formatterLock.withLock {
            if hasFraction {
                return fractionalFormatter.date(from: string) ?? wholeSecondFormatter.date(from: string)
            } else {
                return wholeSecondFormatter.date(from: string) ?? fractionalFormatter.date(from: string)
            }
        }
    }

    public static func civilDate(from date: Date, timeZoneIdentifier: String = "Asia/Shanghai") -> CivilDate {
        let cal = gregorianCalendar(forIdentifier: timeZoneIdentifier)
        let comps = cal.dateComponents([.year, .month, .day], from: date)
        return CivilDate(year: comps.year ?? 1970, month: comps.month ?? 1, day: comps.day ?? 1)
    }

    public static func civilDate(from timestamp: String, timeZoneIdentifier: String = "Asia/Shanghai") -> CivilDate? {
        if let direct = CivilDate(isoString: String(timestamp.prefix(10))) {
            if timestamp.count == 10 { return direct }
        }
        guard let date = date(from: timestamp) else { return nil }
        let cal = gregorianCalendar(forIdentifier: timeZoneIdentifier)
        let comps = cal.dateComponents([.year, .month, .day], from: date)
        guard let y = comps.year, let m = comps.month, let d = comps.day else { return nil }
        return CivilDate(year: y, month: m, day: d)
    }
}

// MARK: - Core Value Types

public enum MeasureUnit: String, Codable, Hashable, CaseIterable, Sendable {
    case cny
    case usd
    case hkd
    case count
    case points
    case miles
    case percent
}

public struct ScaledQuantity: Codable, Hashable, Sendable {
    /// Uniform fixed scale = 2 (hundredths) across all units:
    ///   1245050  (.cny)     => ¥12,450.50
    ///   350      (.points)  => 3.5 points (supports 0.5-point shared pool deductions)
    ///   150      (.percent) => 1.5% cashback
    ///   10000000 (.miles)   => 100,000 miles (Int64 holds up to 9e16 whole units)
    public static let scale: Int = 2
    public static let scaleFactor: Int64 = 100

    public let minorUnits: Int64
    public let unit: MeasureUnit

    public init(minorUnits: Int64, unit: MeasureUnit) {
        self.minorUnits = minorUnits
        self.unit = unit
    }

    public init(decimal: Decimal, unit: MeasureUnit) {
        var scaled = decimal * Decimal(Self.scaleFactor)
        var rounded = Decimal()
        NSDecimalRound(&rounded, &scaled, 0, .plain)
        self.minorUnits = NSDecimalNumber(decimal: rounded).int64Value
        self.unit = unit
    }

    public init(double: Double, unit: MeasureUnit) {
        self.init(decimal: Decimal(string: String(double)) ?? Decimal(double), unit: unit)
    }

    public var decimalValue: Decimal {
        Decimal(minorUnits) / Decimal(Self.scaleFactor)
    }

    public var formattedString: String {
        let sign = minorUnits < 0 ? "-" : ""
        let absUnits = minorUnits.magnitude
        let whole = absUnits / 100
        let frac = absUnits % 100
        let numStr: String
        if frac == 0 {
            numStr = "\(sign)\(whole)"
        } else if frac % 10 == 0 {
            numStr = "\(sign)\(whole).\(frac / 10)"
        } else {
            numStr = String(format: "%@%llu.%02llu", sign, whole, frac)
        }
        switch unit {
        case .cny: return "¥\(numStr)"
        case .usd: return "$\(numStr)"
        case .hkd: return "HK$\(numStr)"
        case .count: return "\(numStr)次"
        case .points: return "\(numStr)点"
        case .miles: return "\(numStr)里程"
        case .percent: return "\(numStr)%"
        }
    }
}

public struct CivilDate: Codable, Hashable, Comparable, Sendable, CustomStringConvertible {
    public let year: Int
    public let month: Int
    public let day: Int

    public init(year: Int, month: Int, day: Int) {
        self.year = year
        self.month = month
        self.day = day
    }

    public init?(isoString: String) {
        let parts = isoString.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "-")
        guard parts.count == 3,
              let y = Int(parts[0]),
              let m = Int(parts[1]),
              let d = Int(parts[2]),
              (1900...2200).contains(y),
              (1...12).contains(m),
              (1...Self.daysInMonth(year: y, month: m)).contains(d) else {
            return nil
        }
        self.year = y
        self.month = m
        self.day = d
    }

    public static func daysInMonth(year: Int, month: Int) -> Int {
        switch month {
        case 1, 3, 5, 7, 8, 10, 12: return 31
        case 4, 6, 9, 11: return 30
        case 2: return ((year % 4 == 0 && year % 100 != 0) || year % 400 == 0) ? 29 : 28
        default: return 0
        }
    }

    public var isoString: String {
        String(format: "%04d-%02d-%02d", year, month, day)
    }

    public var description: String { isoString }

    public func date(in timeZoneIdentifier: String = "Asia/Shanghai", hour: Int = 9, minute: Int = 0) -> Date? {
        let cal = ISO8601Timestamp.gregorianCalendar(forIdentifier: timeZoneIdentifier)
        let comps = DateComponents(year: year, month: month, day: day, hour: hour, minute: minute, second: 0)
        return cal.date(from: comps)
    }

    public func addingDays(_ days: Int) -> CivilDate {
        guard days != 0 else { return self }
        // Howard Hinnant's proleptic Gregorian civil<->serial-day arithmetic (zero Foundation/ICU overhead).
        let y = year - (month <= 2 ? 1 : 0)
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let doy = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        let z = era * 146_097 + doe + days

        let nextEra = (z >= 0 ? z : z - 146_096) / 146_097
        let nextDoe = z - nextEra * 146_097
        let nextYoe = (nextDoe - nextDoe / 1_460 + nextDoe / 36_524 - nextDoe / 146_096) / 365
        let nextY = nextYoe + nextEra * 400
        let nextDoy = nextDoe - (365 * nextYoe + nextYoe / 4 - nextYoe / 100)
        let mp = (5 * nextDoy + 2) / 153
        let nextDay = nextDoy - (153 * mp + 2) / 5 + 1
        let nextMonth = mp + (mp < 10 ? 3 : -9)
        let finalYear = nextY + (nextMonth <= 2 ? 1 : 0)
        return CivilDate(year: finalYear, month: nextMonth, day: nextDay)
    }

    public static func < (lhs: CivilDate, rhs: CivilDate) -> Bool {
        if lhs.year != rhs.year { return lhs.year < rhs.year }
        if lhs.month != rhs.month { return lhs.month < rhs.month }
        return lhs.day < rhs.day
    }
}

public enum DropCadence: String, Codable, Hashable, CaseIterable, Sendable {
    case daily
    case weekly
    case monthly
    case oneTime = "one_time"
}

public struct DropSchedule: Codable, Hashable, Sendable {
    public let cadence: DropCadence
    public let hour: Int
    public let minute: Int
    public let timezone: String
    public let weekdays: [Int]? // 1=Mon...7=Sun when cadence == .weekly
    public let dayOfMonth: Int? // 1...31 when cadence == .monthly
    public let oneTimeDate: CivilDate? // when cadence == .oneTime

    public init(
        cadence: DropCadence,
        hour: Int,
        minute: Int,
        timezone: String = "Asia/Shanghai",
        weekdays: [Int]? = nil,
        dayOfMonth: Int? = nil,
        oneTimeDate: CivilDate? = nil
    ) {
        self.cadence = cadence
        self.hour = hour
        self.minute = minute
        self.timezone = timezone
        self.weekdays = weekdays
        self.dayOfMonth = dayOfMonth
        self.oneTimeDate = oneTimeDate
    }
}

public enum AttachmentRole: String, Codable, Hashable, CaseIterable, Sendable {
    case poster
    case manualPhoto = "manual_photo"
    case credential
    case document
}

public struct AttachmentRef: Codable, Hashable, Sendable {
    public let sha256: String
    public let ext: String
    public let role: AttachmentRole
    public let sourceId: String?
    /// One stored asset can be attributed to more than one independently movable source.
    private var otherSources: [String]?
    var sourceIDs: Set<String> {
        Set((otherSources ?? []) + [sourceId].compactMap { $0 })
    }

    func attributed(to ids: Set<String>) -> Self? {
        guard !ids.isEmpty else { return sourceIDs.isEmpty ? self : nil }
        let sorted = ids.sorted()
        var result = Self(sha256: sha256, ext: ext, role: role, sourceId: sorted.first, caption: caption)
        if sorted.count > 1 { result.otherSources = Array(sorted.dropFirst()) }
        return result
    }

    public let caption: String?

    public init(
        sha256: String,
        ext: String,
        role: AttachmentRole,
        sourceId: String? = nil,
        caption: String? = nil
    ) {
        self.sha256 = sha256.lowercased()
        self.ext = ext.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        self.role = role
        self.sourceId = sourceId
        self.caption = caption
    }

    public var filename: String {
        "\(sha256).\(ext)"
    }
}

// MARK: - Domain Enums

public enum OfferCategory: String, Codable, Hashable, CaseIterable, Sendable {
    case taskCampaign = "task_campaign"
    case timedDrop = "timed_drop"
    case directDiscount = "direct_discount"
    case cardApply = "card_apply"
    case pointsBonus = "points_bonus"
}

public enum AudienceScope: String, Codable, Hashable, CaseIterable, Sendable {
    case all
    case newCustomer = "new_customer"
    case existingCustomer = "existing_customer"
    case invited
    case unknown
}

public enum WalletFamily: String, Codable, Hashable, CaseIterable, Sendable {
    case voucherInstance = "voucher_instance"
    case allowancePool = "allowance_pool"
    case pointsMilesAccount = "points_miles_account"
    case membershipStatus = "membership_status"
    case standingPrivilege = "standing_privilege"
    case recurringClaimRight = "recurring_claim_right"
}

public enum HoldingKind: String, Codable, Hashable, CaseIterable, Sendable {
    case card
    case account
    case membership
    case region
}

public enum CardNetwork: String, Codable, Hashable, CaseIterable, Sendable {
    case unionpay
    case visa
    case mastercard
    case amex
    case jcb
}

public enum CardTier: String, Codable, Hashable, CaseIterable, Comparable, Sendable {
    case classic
    case gold
    case platinum
    case infinite

    public var rank: Int {
        switch self {
        case .classic: return 1
        case .gold: return 2
        case .platinum: return 3
        case .infinite: return 4
        }
    }

    public static func < (lhs: CardTier, rhs: CardTier) -> Bool {
        lhs.rank < rhs.rank
    }
}

public enum CardType: String, Codable, Hashable, CaseIterable, Sendable {
    case credit
    case debit
}

public enum FitOverride: String, Codable, Hashable, CaseIterable, Sendable {
    case eligible
    case ineligible
}

public enum FitStatus: String, Codable, Hashable, CaseIterable, Sendable {
    case eligible = "适用"
    case pending = "待定"
    case ineligible = "不适用"
}

public enum EnrollmentState: String, Codable, Hashable, CaseIterable, Sendable {
    case notEnrolled = "not_enrolled"
    case enrolled
    case skipped
}

public enum ReminderLevel: String, Codable, Hashable, CaseIterable, Sendable {
    case off
    case normal
    case mustGrab = "must_grab"
}

public enum EntitlementState: String, Codable, Hashable, CaseIterable, Sendable {
    case promised
    case claimable
    case available
    case used
    case expired
    case fulfilled
    case credited
}

public enum SourceKind: String, Codable, Hashable, CaseIterable, Sendable {
    case messages
    case wxGroup = "wx_group"
    case wxOfficial = "wx_official"
    case manual
    case poster
}

public enum LaneStatus: String, Codable, Hashable, CaseIterable, Sendable {
    case pending
    case done
    case failed
    case skipped
}

// MARK: - JSON Codec Helper

public enum CoreJSON {
    public static func encode<T: Encodable>(_ value: T) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(value),
              let str = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return str
    }

    public static func decode<T: Decodable>(_ type: [T].Type, from json: String, default fallback: [T]) -> [T] {
        if json == "[]" { return [] }
        if json.isEmpty { return fallback }
        guard let data = json.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(type, from: data) else {
            return fallback
        }
        return decoded
    }

    public static func decode<K: Decodable & Hashable, V: Decodable>(
        _ type: [K: V].Type,
        from json: String,
        default fallback: [K: V]
    ) -> [K: V] {
        if json == "{}" { return [:] }
        if json.isEmpty { return fallback }
        guard let data = json.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(type, from: data) else {
            return fallback
        }
        return decoded
    }

    public static func decode<T: Decodable>(_ type: T.Type, from json: String, default fallback: T) -> T {
        if json.isEmpty { return fallback }
        guard let data = json.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(type, from: data) else {
            return fallback
        }
        return decoded
    }

    public static func decodeOptional<T: Decodable>(_ type: T.Type, from json: String?) -> T? {
        guard let json, !json.isEmpty, json != "null", let data = json.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }
}
