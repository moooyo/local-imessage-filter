import DealRadarCore
import Foundation

public enum MileageExpiryPolicy: String, Codable, CaseIterable, Identifiable, Sendable {
    case fixedPerBatch = "fixed_per_batch"
    case rollingActivity = "rolling_activity"
    case neverExpires = "never_expires"

    public var id: String { rawValue }
}

public struct AirlineMileageProgramPreset: Identifiable, Hashable, Sendable {
    public var id: String { issuerName }
    public let issuerName: String
    public let displayName: String
    public let displaySubtitle: String
    public let programName: String
    public let unitLabel: String
    public let expiryPolicy: MileageExpiryPolicy
    public let expiryMonths: Int
    public let portalURLString: String
    public let mileagePageURLString: String
    public let keepAliveTip: String
    public let apiMatchHints: [String]
    public let timeZoneIdentifier: String
    public let showInPicker: Bool

    public var portalURL: URL? { URL(string: portalURLString) }
    public var mileagePageURL: URL? { URL(string: mileagePageURLString) }

    /// Concise badge summarizing the program's mileage expiry policy (e.g. `滚动有效 · 36 个月` or `按批次到期 · 36 个月`).
    public var expiryPolicyBadgeText: String {
        switch expiryPolicy {
        case .rollingActivity:
            return "滚动有效 · \(expiryMonths) 个月"
        case .fixedPerBatch:
            return "按批次到期 · \(expiryMonths) 个月"
        case .neverExpires:
            return "永久有效"
        }
    }

    public init(
        issuerName: String,
        displayName: String? = nil,
        displaySubtitle: String? = nil,
        programName: String,
        unitLabel: String = "里程",
        expiryPolicy: MileageExpiryPolicy,
        expiryMonths: Int,
        portalURLString: String,
        mileagePageURLString: String,
        keepAliveTip: String,
        apiMatchHints: [String] = [],
        timeZoneIdentifier: String = "Asia/Shanghai",
        showInPicker: Bool = true
    ) {
        self.issuerName = issuerName
        self.displayName = displayName ?? issuerName
        self.displaySubtitle = displaySubtitle ?? programName
        self.programName = programName
        self.unitLabel = unitLabel
        self.expiryPolicy = expiryPolicy
        self.expiryMonths = expiryMonths
        self.portalURLString = portalURLString
        self.mileagePageURLString = mileagePageURLString
        self.keepAliveTip = keepAliveTip
        self.apiMatchHints = apiMatchHints
        self.timeZoneIdentifier = timeZoneIdentifier
        self.showInPicker = showInPicker
    }
}

public enum AirlineMileageCatalog {
    public static let presets: [AirlineMileageProgramPreset] = [
        AirlineMileageProgramPreset(
            issuerName: "中国国航", displayName: "凤凰知音", displaySubtitle: "国航 · 深航",
            programName: "凤凰知音", unitLabel: "公里",
            expiryPolicy: .fixedPerBatch, expiryMonths: 36,
            portalURLString: "https://ffp.airchina.com.cn/",
            mileagePageURLString: "https://ffp.airchina.com.cn/app/index/member/",
            keepAliveTip: "自乘机/消费当月起 36 个月有效，到期自动作废；仅年度卓越终身白金卡可按月主动申请延期至第 13 个月月底（普通白金/终白无自动免过期；国航与深航共用账户）。",
            apiMatchHints: ["logininfo", "memberinfo", "querymileageprefailure", "apigateway", "mileage", "phoenix", "ffp", "expire"]
        ),
        AirlineMileageProgramPreset(
            issuerName: "中国东方航空", programName: "东方万里行", unitLabel: "积分",
            expiryPolicy: .rollingActivity, expiryMonths: 36,
            portalURLString: "https://www.ceair.com/easternmiles/zh/index.html",
            mileagePageURLString: "https://www.ceair.com/easternmiles/zh/integralDetails.html",
            keepAliveTip: "36 个月滚动有效：任意一次乘机、转分或小额兑换即可全额续期 36 个月。",
            apiMatchHints: ["mumember", "retrievecalcualteupgradapoint", "calculateretain", "calculateupgrade", "retrieveaccountsummary", "searchuser", "easternmiles", "point", "expire"]
        ),
        AirlineMileageProgramPreset(
            issuerName: "中国南方航空", programName: "明珠俱乐部", unitLabel: "公里",
            expiryPolicy: .fixedPerBatch, expiryMonths: 36,
            portalURLString: "https://skypearl.csair.com/skypearl/home.html?lang=zh",
            mileagePageURLString: "https://skypearl.csair.com/skypearl/mileage.html?lang=zh",
            keepAliveTip: "自入账当月起满 36 个月月底失效；银/金/铂金卡享里程保护（级别期及到期后 12 个月内不失效）；金/铂金卡期内飞 CZ/OQ 784 票本机票累积里程终身有效。",
            apiMatchHints: ["common/top", "mileage/manage/query", "skypearl", "mileage", "expire", "csair"]
        ),
        AirlineMileageProgramPreset(
            issuerName: "吉祥航空", programName: "吉祥航空会员", unitLabel: "积分",
            expiryPolicy: .fixedPerBatch, expiryMonths: 36,
            portalURLString: "https://www.juneyaoair.com/home",
            mileagePageURLString: "https://www.juneyaoair.com/home",
            keepAliveTip: "积分自入账当月起第 36 个自然月月底失效，1 积分可抵 1 元机票款。",
            apiMatchHints: ["toquerymemberremainscore", "tocatchexpiringscore", "toquerysegmentdetail", "accountleveldetail", "accountbasicinfo", "accountasset", "accountbff", "juneyao", "expire"]
        ),
        AirlineMileageProgramPreset(
            issuerName: "海南航空", programName: "金鹏俱乐部", unitLabel: "积分",
            expiryPolicy: .rollingActivity, expiryMonths: 24,
            portalURLString: "https://ffp.hnair.com/FFPClub/cn/home/index.html",
            mileagePageURLString: "https://ffp.hnair.com/FFPClub/cn/home/index.html",
            keepAliveTip: "24 个月滚动有效：任意一次消费积分变动即可全额顺延 24 个月。",
            apiMatchHints: ["loaduserlogin", "ffpclub", "bizpromptstate", "point", "mile", "expire"]
        ),
        AirlineMileageProgramPreset(
            issuerName: "厦门航空", programName: "白鹭俱乐部", unitLabel: "积分",
            expiryPolicy: .fixedPerBatch, expiryMonths: 36,
            portalURLString: "https://ffp.xiamenair.com/",
            mileagePageURLString: "https://ffp.xiamenair.com/scoreDetail",
            keepAliveTip: "有效期至第 4 个连续公历年的 12 月 31 日；黑钻卡期内乘 MF/NS/RY 航班累积的乘机积分延长 1 年（至第 5 个公历年 12 月 31 日）。",
            apiMatchHints: ["queryannualcumulative", "querypointvaliddatelist", "egretclub/my/egret/info", "ffpclub/getoutline", "user/mem/info", "egret", "point", "expire"]
        ),
        AirlineMileageProgramPreset(
            issuerName: "深圳航空", displayName: "凤凰知音", displaySubtitle: "国航 · 深航",
            programName: "凤凰知音·深航", unitLabel: "公里",
            expiryPolicy: .fixedPerBatch, expiryMonths: 36,
            portalURLString: "https://sf.shenzhenair.com/szffp-web/memberManage/memberOverview",
            mileagePageURLString: "https://sf.shenzhenair.com/szffp-web/mileageOverview/goMileOverview",
            keepAliveTip: "采用凤凰知音里程体系：自乘机/消费当月起 36 个月有效；仅年度卓越终身白金卡可按月主动申请延期至第 13 个月月底（普通白金/终白无自动免过期）。",
            apiMatchHints: ["szffp-web", "memberoverview", "mileoverview", "membermanage", "mileageoverview", "logininfo", "querymileageprefailure", "mileage", "phoenix", "expire"],
            showInPicker: false
        ),
        AirlineMileageProgramPreset(
            issuerName: "四川航空", programName: "金熊猫俱乐部", unitLabel: "公里",
            expiryPolicy: .fixedPerBatch, expiryMonths: 36,
            portalURLString: "https://www.sichuanair.com/",
            mileagePageURLString: "https://flights.sichuanair.com/3uair/ibe/common/mileageInfo.do",
            keepAliveTip: "飞行/级别里程有效期 36 个月（失效当月最后一天 23:59 作废）；金卡、白金卡有效期内不失效，终身白金卡终身不失效（银卡无豁免）。",
            apiMatchHints: ["mileageinfo", "3uair", "goldenpanda", "panda", "sichuanair", "mileage", "member", "point", "expire"]
        ),
        AirlineMileageProgramPreset(
            issuerName: "春秋航空", programName: "绿翼会员", unitLabel: "积分",
            expiryPolicy: .fixedPerBatch, expiryMonths: 36,
            portalURLString: "https://account.ch.com/CN/MemberRights/NewIndex",
            mileagePageURLString: "https://account.ch.com/springPass-management",
            keepAliveTip: "乘机累积的绿翼积分有效期截至第三年年底（12 月 31 日，最长 36 个月）；现金购买的积分无有效期限制。",
            apiMatchHints: ["springpass", "memberrights", "lvyi", "springairlines", "point", "score", "integral", "member", "expire"]
        ),
        AirlineMileageProgramPreset(
            issuerName: "国泰航空", programName: "亚洲万里通", unitLabel: "里数",
            expiryPolicy: .rollingActivity, expiryMonths: 18,
            portalURLString: "https://www.cathaypacific.com/cx/sc_CN/membership/my-account.html",
            mileagePageURLString: "https://www.cathaypacific.com/cx/sc_CN/membership/my-account.html",
            keepAliveTip: "18 个月滚动有效：每 18 个月有任意一次里数赚取或兑换即可全额续期 18 个月。",
            apiMatchHints: ["milesdetails", "asiamiles", "memberprofile", "cathay", "miles", "balance", "expiry"]
        ),
        AirlineMileageProgramPreset(
            issuerName: "全日空", programName: "ANA Mileage Club", unitLabel: "里程",
            expiryPolicy: .fixedPerBatch, expiryMonths: 36,
            portalURLString: "https://www.ana.co.jp/zh/cn/",
            mileagePageURLString: "https://www.ana.co.jp/zh/cn/",
            keepAliveTip: "固定 36 个月（日本时间失效）；钻石卡有效期内里程不失效；百万里程会员（ANA 集团承运累计满 100 万英里）终身无有效期。",
            apiMatchHints: ["amcmember/api/v1/member", "amcmember", "amcprofile", "amc", "mileage", "expire", "balance"],
            timeZoneIdentifier: "Asia/Tokyo"
        ),
    ]

    /// Distinct loyalty programs shown in onboarding & quick-connect pickers (unifying Air China & Shenzhen under PhoenixMiles).
    public static var pickerPresets: [AirlineMileageProgramPreset] {
        presets.filter(\.showInPicker)
    }

    public static func preset(for issuerName: String) -> AirlineMileageProgramPreset? {
        let canonical = IssuerRegistry.canonicalName(for: issuerName)
        return presets.first { $0.issuerName == canonical }
    }

    public static func displayName(for issuerName: String) -> String {
        preset(for: issuerName)?.displayName ?? IssuerRegistry.canonicalName(for: issuerName)
    }

    public static func timeZone(for issuerName: String?) -> TimeZone {
        if let issuerName,
           let id = preset(for: issuerName)?.timeZoneIdentifier,
           let tz = TimeZone(identifier: id) {
            return tz
        }
        return TimeZone(identifier: "Asia/Shanghai") ?? TimeZone(secondsFromGMT: 8 * 3600)!
    }
}

/// Deterministic JSONP unwrapping, expiry-date parsing, and generic JSON-blob fallback helpers
/// used exclusively by Mac official airline API replay adapters (never SMS).
public enum AirlineJSONParser {
    private static let shanghaiCalendar: Calendar = {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Shanghai") ?? TimeZone(secondsFromGMT: 8 * 3600)!
        return cal
    }()

    private static let jsonpPrefixRegex = try! NSRegularExpression(pattern: #"^[A-Za-z_$][A-Za-z0-9_$.]*$"#)
    private static let ymdDateRegexes: [NSRegularExpression] = [
        try! NSRegularExpression(pattern: #"^(\d{4})[-/\.](\d{1,2})[-/\.](\d{1,2})(?:[T\s]\d{1,2}:\d{2}(?::\d{2}(?:\.\d+)?)?(?:Z|[+-]\d{2}:?\d{2})?)?$"#),
        try! NSRegularExpression(pattern: #"^(\d{4})年(\d{1,2})月(\d{1,2})[日号]?(?:\s*\d{1,2}:\d{2}(?::\d{2})?)?$"#),
    ]
    private static let ymDateRegexes: [NSRegularExpression] = [
        try! NSRegularExpression(pattern: #"^(\d{4})[-/\.](\d{1,2})$"#),
        try! NSRegularExpression(pattern: #"^(\d{4})年(\d{1,2})月$"#),
    ]
    private static let tierNameRegex = try! NSRegularExpression(
        pattern: #"(卡|金|银|白金|普|vip|gold|silver|platinum)"#,
        options: [.caseInsensitive]
    )

    public static func isoCalendar() -> Calendar {
        shanghaiCalendar
    }

    public static func calendar(for timeZone: TimeZone) -> Calendar {
        if timeZone == shanghaiCalendar.timeZone {
            return shanghaiCalendar
        }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        return cal
    }

    public static func calendar(forIssuer issuerName: String?) -> Calendar {
        calendar(for: AirlineMileageCatalog.timeZone(for: issuerName))
    }

    public static func unwrapJSONP(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("{") || trimmed.hasPrefix("[") { return trimmed }
        guard let openIdx = trimmed.firstIndex(of: "("),
              let closeIdx = trimmed.lastIndex(of: ")"),
              openIdx < closeIdx else {
            return trimmed
        }
        let prefix = trimmed[..<openIdx].trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prefix.isEmpty,
              jsonpPrefixRegex.firstMatch(in: prefix, range: NSRange(prefix.startIndex..<prefix.endIndex, in: prefix)) != nil else {
            return trimmed
        }
        let inner = trimmed[trimmed.index(after: openIdx)..<closeIdx].trimmingCharacters(in: .whitespacesAndNewlines)
        return (inner.hasPrefix("{") || inner.hasPrefix("[")) ? inner : trimmed
    }

    public static func parseJSONBlobs(
        _ blobs: [String],
        defaultIssuer: String? = nil,
        referenceDate: Date = Date()
    ) -> ParsedMileageSnapshot {
        let timeZone = AirlineMileageCatalog.timeZone(for: defaultIssuer)
        var balance: Double?
        var balancePriority = 0
        var qSeg: Double?
        var qMiles: Double?
        var batches: [ParsedMileageExpiryBatch] = []
        var tier: String?
        var memberNumber: String?

        for blob in blobs {
            let unwrapped = unwrapJSONP(blob)
            guard let data = unwrapped.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) else {
                continue
            }
            if let root = obj as? [String: Any] {
                if AirlineAdapterParsingHelpers.bool(from: root["success"]) == false
                    || AirlineAdapterParsingHelpers.bool(from: root["isLogin"]) == false
                    || AirlineAdapterParsingHelpers.bool(from: root["login"]) == false
                    || AirlineAdapterParsingHelpers.bool(from: root["authenticated"]) == false {
                    continue
                }
            }
            var blobBatches: [ParsedMileageExpiryBatch] = []
            extractFromJSONObject(
                obj,
                balance: &balance,
                balancePriority: &balancePriority,
                qualifyingSegments: &qSeg,
                qualifyingMiles: &qMiles,
                batches: &blobBatches,
                tierName: &tier,
                memberNumber: &memberNumber,
                referenceDate: referenceDate,
                timeZone: timeZone
            )
            batches.append(contentsOf: AirlineAdapterParsingHelpers.sumBatchesByDay(blobBatches, timeZone: timeZone))
        }

        let mergedBatches = AirlineAdapterParsingHelpers.mergeBatches(batches, timeZone: timeZone)
        let preset = defaultIssuer.flatMap { AirlineMileageCatalog.preset(for: $0) }
        return ParsedMileageSnapshot(
            issuerName: defaultIssuer,
            programName: preset?.programName,
            tierName: tier,
            memberNumber: memberNumber,
            availableBalance: balance,
            qualifyingSegments: qSeg,
            qualifyingMiles: qMiles,
            expiringBatches: mergedBatches,
            summaryNote: "Official Airline API"
        )
    }

    public static func parseExpiryDate(
        fromValue value: Any?,
        referenceDate: Date = Date(),
        timeZone: TimeZone? = nil
    ) -> Date? {
        guard let value else { return nil }
        if let s = value as? String {
            return parseExpiryDate(s, referenceDate: referenceDate, timeZone: timeZone)
        }
        if let n = numberValue(from: value) {
            let cal = timeZone.map(calendar(for:)) ?? isoCalendar()
            return parseEpochExpiryDate(n, calendar: cal)
        }
        return nil
    }

    public static func parseExpiryDate(
        _ raw: String,
        referenceDate: Date = Date(),
        timeZone: TimeZone? = nil
    ) -> Date? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let cal = timeZone.map(calendar(for:)) ?? isoCalendar()

        if trimmed.allSatisfy(\.isNumber), (trimmed.count == 10 || trimmed.count == 13),
           let num = Double(trimmed), let dt = parseEpochExpiryDate(num, calendar: cal) {
            return dt
        }
        if trimmed.count == 8, trimmed.allSatisfy(\.isNumber),
           let y = Int(trimmed.prefix(4)),
           let mo = Int(trimmed.dropFirst(4).prefix(2)),
           let d = Int(trimmed.suffix(2)),
           (2020...2045).contains(y), (1...12).contains(mo), (1...31).contains(d),
           let dt = validatedEndOfDay(year: y, month: mo, day: d, calendar: cal) {
            return dt
        }
        if trimmed.count == 6, trimmed.allSatisfy(\.isNumber),
           let y = Int(trimmed.prefix(4)), let mo = Int(trimmed.suffix(2)),
           (2020...2045).contains(y), (1...12).contains(mo),
           let first = cal.date(from: DateComponents(year: y, month: mo, day: 1)),
           let interval = cal.dateInterval(of: .month, for: first) {
            return interval.end.addingTimeInterval(-1)
        }
        let trimmedRange = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
        for regex in ymdDateRegexes {
            if let m = regex.firstMatch(in: trimmed, range: trimmedRange),
               let yR = Range(m.range(at: 1), in: trimmed),
               let mR = Range(m.range(at: 2), in: trimmed),
               let dR = Range(m.range(at: 3), in: trimmed),
               let y = Int(trimmed[yR]), let mo = Int(trimmed[mR]), let d = Int(trimmed[dR]),
               (2020...2045).contains(y), (1...12).contains(mo), (1...31).contains(d),
               let dt = validatedEndOfDay(year: y, month: mo, day: d, calendar: cal) {
                return dt
            }
        }
        for regex in ymDateRegexes {
            if let m = regex.firstMatch(in: trimmed, range: trimmedRange),
               let yR = Range(m.range(at: 1), in: trimmed),
               let mR = Range(m.range(at: 2), in: trimmed),
               let y = Int(trimmed[yR]), let mo = Int(trimmed[mR]),
               (2020...2045).contains(y), (1...12).contains(mo),
               let first = cal.date(from: DateComponents(year: y, month: mo, day: 1)),
               let interval = cal.dateInterval(of: .month, for: first) {
                return interval.end.addingTimeInterval(-1)
            }
        }
        return nil
    }

    private static func parseEpochExpiryDate(_ rawEpoch: Double, calendar cal: Calendar) -> Date? {
        guard rawEpoch.isFinite else { return nil }
        let seconds: Double
        if rawEpoch >= 1_577_836_800_000 && rawEpoch <= 2_398_291_200_000 {
            seconds = rawEpoch / 1000.0
        } else if rawEpoch >= 1_577_836_800 && rawEpoch <= 2_398_291_200 {
            seconds = rawEpoch
        } else {
            return nil
        }
        let date = Date(timeIntervalSince1970: seconds)
        let comps = cal.dateComponents([.year, .month, .day], from: date)
        guard let y = comps.year, let m = comps.month, let d = comps.day, (2020...2045).contains(y) else { return nil }
        return cal.date(from: DateComponents(year: y, month: m, day: d, hour: 23, minute: 59, second: 59))
    }

    private static func validatedEndOfDay(year: Int, month: Int, day: Int, calendar: Calendar) -> Date? {
        guard let date = calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 23, minute: 59, second: 59)) else {
            return nil
        }
        let check = calendar.dateComponents([.year, .month, .day], from: date)
        return (check.year == year && check.month == month && check.day == day) ? date : nil
    }

    private static func numberValue(from value: Any) -> Double? {
        AirlineAdapterParsingHelpers.number(from: value)
    }

    private static func extractFromJSONObject(
        _ obj: Any,
        balance: inout Double?,
        balancePriority: inout Int,
        qualifyingSegments: inout Double?,
        qualifyingMiles: inout Double?,
        batches: inout [ParsedMileageExpiryBatch],
        tierName: inout String?,
        memberNumber: inout String?,
        referenceDate: Date,
        timeZone: TimeZone
    ) {
        if let dict = obj as? [String: Any] {
            var rowDate: Date?
            var rowMiles: Double?
            var isSummaryBalanceObject = false
            for (k, v) in dict {
                let lk = k.lowercased()
                let isMileageKey = lk.contains("mile") || lk.contains("point") || lk.contains("score")
                    || lk.contains("integral") || lk.contains("amount") || lk.contains("balance") || lk.contains("blance")
                let isExplicitExpiryDateKey = (
                    ((lk.contains("expire") || lk.contains("expiry") || lk.contains("invalid") || lk.contains("overdue") || lk.contains("failure"))
                        && !isMileageKey)
                    || lk == "periodenddate" || lk == "pointexpirydate" || lk == "duedate"
                ) && !lk.contains("tier") && !lk.contains("level") && !lk.contains("card")
                if isExplicitExpiryDateKey {
                    rowDate = rowDate ?? parseExpiryDate(fromValue: v, referenceDate: referenceDate, timeZone: timeZone)
                }
            }
            let hasExplicitExpiryDate = (rowDate != nil)
            for (k, v) in dict {
                let lk = k.lowercased()
                let isMileageKey = lk.contains("mile") || lk.contains("point") || lk.contains("score")
                    || lk.contains("integral") || lk.contains("amount") || lk.contains("balance") || lk.contains("blance")
                let isExplicitExpiryMilesKey = lk.contains("expire") || lk.contains("expiring")
                    || lk.contains("invalid") || lk.contains("overdue") || lk.contains("failure")
                let isNonSpendable = lk.contains("freeze") || lk.contains("frozen") || lk.contains("cumul")
                    || lk.contains("history") || lk.contains("lifetime") || lk.contains("accrued")
                    || lk.contains("qualif") || lk.contains("elite") || lk.contains("upgrade")
                    || lk.contains("tier") || lk.contains("level") || lk.contains("eqm") || lk.contains("eqp")
                    || lk.contains("eqs") || lk.contains("eqr") || (lk.contains("consume") && !lk.contains("remain"))
                    || (lk.contains("conumse") && !lk.contains("remain")) || lk.contains("redeem")
                    || lk.contains("getpoint") || lk.contains("perpetual")
                    || lk.hasPrefix("um") || lk.hasPrefix("uc") || lk.hasPrefix("up")

                if isMileageKey, let n = numberValue(from: v), n >= 0, n <= 100_000_000 {
                    let prio: Int
                    if isExplicitExpiryMilesKey || isNonSpendable { prio = 0 }
                    else if lk.contains("avail") || lk.contains("usable") || lk.contains("useful") || lk.contains("remain") || lk == "mileageblance" || lk == "mileagebalance" || lk == "currentbalance" { prio = 3 }
                    else if (lk.contains("valid") && !lk.contains("invalid")) || lk.contains("balance") || lk.contains("blance") { prio = 2 }
                    else if !hasExplicitExpiryDate && (lk == "mileage" || lk == "points" || lk == "score" || lk.contains("total")) { prio = 1 }
                    else { prio = 0 }
                    if prio > 0 {
                        if prio >= 2 { isSummaryBalanceObject = true }
                        if prio > balancePriority || (prio == balancePriority && (balance == nil || n > (balance ?? 0))) {
                            balance = n
                            balancePriority = prio
                        }
                    }
                    if n > 0 && (prio < 2 || isExplicitExpiryMilesKey) && !isNonSpendable {
                        if rowMiles == nil || isExplicitExpiryMilesKey { rowMiles = n }
                    }
                    if qualifyingMiles == nil && !isExplicitExpiryMilesKey
                        && (lk.contains("qualif") || lk.contains("upgrade") || lk == "uppoint" || lk == "clubpoints" || lk == "statuspoints" || lk.contains("premiumpoint") || lk.contains("ratingpoint"))
                        && !lk.contains("segment") && !lk.contains("sector") && !lk.contains("percent") && !lk.contains("next") && !lk.contains("need") {
                        qualifyingMiles = n
                    }
                } else if qualifyingSegments == nil
                    && (lk.contains("segment") || lk.contains("sector") || lk == "ucpoint" || lk == "flightcount" || lk == "boardingcount")
                    && !lk.contains("next") && !lk.contains("need") && !lk.contains("target") && !lk.contains("levelup") && !lk.contains("prosegment") && !lk.contains("percent") {
                    if let n = numberValue(from: v), n >= 0, n <= 5000 { qualifyingSegments = n }
                } else if (lk.contains("tier") || lk.contains("level") || lk.contains("grade") || lk.contains("cardtype")) && tierName == nil {
                    if let s = v as? String, !s.isEmpty, s.count <= 16,
                       tierNameRegex.firstMatch(in: s, range: NSRange(s.startIndex..<s.endIndex, in: s)) != nil {
                        tierName = s
                    }
                } else if (lk.contains("cardno") || lk.contains("memberno") || lk.contains("membernumber") || lk.contains("ffpno") || lk.contains("ffpcardno")) && memberNumber == nil {
                    if let normalized = AirlineAdapterParsingHelpers.normalizeMemberNumber(AirlineAdapterParsingHelpers.string(from: v)) {
                        memberNumber = normalized
                    }
                }
            }
            if let d = rowDate, let m = rowMiles, m > 0, !isSummaryBalanceObject {
                batches.append(ParsedMileageExpiryBatch(expireDate: d, milesAmount: m, note: "官网接口抓取"))
            }
            for (_, v) in dict {
                extractFromJSONObject(v, balance: &balance, balancePriority: &balancePriority, qualifyingSegments: &qualifyingSegments, qualifyingMiles: &qualifyingMiles, batches: &batches, tierName: &tierName, memberNumber: &memberNumber, referenceDate: referenceDate, timeZone: timeZone)
            }
        } else if let arr = obj as? [Any] {
            for item in arr {
                extractFromJSONObject(item, balance: &balance, balancePriority: &balancePriority, qualifyingSegments: &qualifyingSegments, qualifyingMiles: &qualifyingMiles, batches: &batches, tierName: &tierName, memberNumber: &memberNumber, referenceDate: referenceDate, timeZone: timeZone)
            }
        }
    }
}
