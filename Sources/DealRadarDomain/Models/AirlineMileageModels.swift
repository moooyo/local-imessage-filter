import Foundation

// MARK: - Airline Mileage Expiry Policy & Sync Enums

public enum MileageExpiryPolicy: String, Codable, CaseIterable, Identifiable, Sendable {
    /// Each earned batch expires independently after `expiryMonths` months (e.g., Air China 36m, China Southern 36m, Juneyao 36m).
    case fixedPerBatch = "fixed_per_batch"
    /// Any qualifying earn/burn activity extends the entire account balance by `expiryMonths` months (e.g., China Eastern 36m, Hainan 24m, Cathay 18m).
    case rollingActivity = "rolling_activity"
    /// Miles never expire.
    case never = "never"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .fixedPerBatch: "逐笔固定到期"
        case .rollingActivity: "活跃滚动延期"
        case .never: "永久有效"
        }
    }
}

public enum MileageSyncSource: String, Codable, CaseIterable, Sendable {
    case webview = "webview"
    case screenshot = "screenshot"
    case sms = "sms"
    case manual = "manual"
    case derivedRolling = "derived_rolling"

    public var displayName: String {
        switch self {
        case .webview: "直连 API"
        case .screenshot: "截图识别"
        case .sms: "短信解析"
        case .manual: "手动维护"
        case .derivedRolling: "滚动规则推算"
        }
    }
}

public enum MileageSessionStatus: String, Codable, CaseIterable, Sendable {
    case unlinked = "unlinked"
    case active = "active"
    case expired = "expired"

    public var displayName: String {
        switch self {
        case .unlinked: "未登录官网"
        case .active: "会话有效"
        case .expired: "会话已过期"
        }
    }
}

// MARK: - Built-in Airline Program Catalog

public struct AirlineMileageProgramPreset: Identifiable, Hashable, Sendable {
    public var id: String { issuerName }
    public let issuerName: String
    public let programName: String
    public let unitLabel: String
    public let expiryPolicy: MileageExpiryPolicy
    public let expiryMonths: Int
    public let portalURLString: String
    public let mileagePageURLString: String
    public let keepAliveTip: String
    public let smsShortcodes: [String]
    /// Keywords used to match intercepted XHR/Fetch URLs or JSON payloads inside WebView.
    public let apiMatchHints: [String]

    public var portalURL: URL? { URL(string: portalURLString) }
    public var mileagePageURL: URL? { URL(string: mileagePageURLString) }

    public init(
        issuerName: String,
        programName: String,
        unitLabel: String = "里程",
        expiryPolicy: MileageExpiryPolicy,
        expiryMonths: Int,
        portalURLString: String,
        mileagePageURLString: String,
        keepAliveTip: String,
        smsShortcodes: [String] = [],
        apiMatchHints: [String] = []
    ) {
        self.issuerName = issuerName
        self.programName = programName
        self.unitLabel = unitLabel
        self.expiryPolicy = expiryPolicy
        self.expiryMonths = expiryMonths
        self.portalURLString = portalURLString
        self.mileagePageURLString = mileagePageURLString
        self.keepAliveTip = keepAliveTip
        self.smsShortcodes = smsShortcodes
        self.apiMatchHints = apiMatchHints
    }
}

public enum AirlineMileageCatalog {
    /// Featured presets prioritized for Chinese Big 3 + Juneyao Airlines, plus common partners.
    public static let presets: [AirlineMileageProgramPreset] = [
        AirlineMileageProgramPreset(
            issuerName: "中国国航",
            programName: "凤凰知音",
            unitLabel: "公里",
            expiryPolicy: .fixedPerBatch,
            expiryMonths: 36,
            portalURLString: "https://ffp.airchina.com.cn/",
            mileagePageURLString: "https://ffp.airchina.com.cn/app/index/member/",
            keepAliveTip: "自入账当月起满 36 个自然月月底清零；白金卡期间免过期。临期可兑换机票、升舱或知音商城礼品。",
            smsShortcodes: ["95583"],
            apiMatchHints: ["logininfo", "memberinfo", "querymileageprefailure", "apigateway", "mileage", "phoenix", "ffp", "expire"]
        ),
        AirlineMileageProgramPreset(
            issuerName: "中国东方航空",
            programName: "东方万里行",
            unitLabel: "积分",
            expiryPolicy: .rollingActivity,
            expiryMonths: 36,
            portalURLString: "https://www.ceair.com/easternmiles/zh/index.html",
            mileagePageURLString: "https://www.ceair.com/easternmiles/zh/integralDetails.html",
            keepAliveTip: "2021年9月后入账积分为 36 个月滚动有效：任意一次乘机、信用卡转分或小额商城兑换即可全额续期 36 个月。",
            smsShortcodes: ["95530"],
            apiMatchHints: ["mumember", "retrievecalcualteupgradapoint", "calculateretain", "calculateupgrade", "retrieveaccountsummary", "searchuser", "easternmiles", "point", "expire"]
        ),
        AirlineMileageProgramPreset(
            issuerName: "中国南方航空",
            programName: "明珠俱乐部",
            unitLabel: "公里",
            expiryPolicy: .fixedPerBatch,
            expiryMonths: 36,
            portalURLString: "https://skypearl.csair.com/skypearl/home.html?lang=zh",
            mileagePageURLString: "https://skypearl.csair.com/skypearl/mileage.html?lang=zh",
            keepAliveTip: "自入账当月起满 36 个月月底失效；明珠金/铂金卡期间免过期，普卡/银卡到期前可付费延期或提前兑换。",
            smsShortcodes: ["95539"],
            apiMatchHints: ["common/top", "mileage/manage/query", "skypearl", "mileage", "expire", "csair"]
        ),
        AirlineMileageProgramPreset(
            issuerName: "吉祥航空",
            programName: "吉祥航空会员",
            unitLabel: "积分",
            expiryPolicy: .fixedPerBatch,
            expiryMonths: 36,
            portalURLString: "https://www.juneyaoair.com/personalCenter/accountView",
            mileagePageURLString: "https://www.juneyaoair.com/personalCenter/integral/integralDetail",
            keepAliveTip: "积分自入账当月起第 36 个自然月月底失效，1 积分可抵 1 元机票款，临期购票时直接抵扣最划算。",
            smsShortcodes: ["95520"],
            apiMatchHints: ["toquerymemberremainscore", "tocatchexpiringscore", "toquerysegmentdetail", "accountleveldetail", "accountbasicinfo", "accountasset", "accountbff", "juneyao", "expire"]
        ),
        AirlineMileageProgramPreset(
            issuerName: "海南航空",
            programName: "金鹏俱乐部",
            unitLabel: "积分",
            expiryPolicy: .rollingActivity,
            expiryMonths: 24,
            portalURLString: "https://ffp.hnair.com/FFPClub/cn/home/index.html",
            mileagePageURLString: "https://ffp.hnair.com/FFPClub/cn/home/index.html",
            keepAliveTip: "24 个月滚动有效：任意一次消费积分变动即可全额顺延 24 个月。",
            smsShortcodes: ["95339"],
            apiMatchHints: ["loaduserlogin", "ffpclub", "bizpromptstate", "point", "mile", "expire"]
        ),
        AirlineMileageProgramPreset(
            issuerName: "厦门航空",
            programName: "白鹭俱乐部",
            unitLabel: "积分",
            expiryPolicy: .fixedPerBatch,
            expiryMonths: 36,
            portalURLString: "https://ffp.xiamenair.com/",
            mileagePageURLString: "https://ffp.xiamenair.com/scoreDetail",
            keepAliveTip: "积分自入账之日起第 36 个自然月月底失效，可在厦航 App 兑换免票或升舱。",
            smsShortcodes: ["95557"],
            apiMatchHints: ["queryannualcumulative", "querypointvaliddatelist", "egretclub/my/egret/info", "ffpclub/getoutline", "user/mem/info", "egret", "point", "expire"]
        ),
        AirlineMileageProgramPreset(
            issuerName: "国泰航空",
            programName: "亚洲万里通",
            unitLabel: "里数",
            expiryPolicy: .rollingActivity,
            expiryMonths: 18,
            portalURLString: "https://www.cathaypacific.com/cx/sc_CN/membership/my-account.html",
            mileagePageURLString: "https://www.cathaypacific.com/cx/sc_CN/membership/my-account/account-overview.html",
            keepAliveTip: "18 个月滚动有效：每 18 个月有任意一次里数赚取或兑换（如信用卡转分、购物）即可全额续期 18 个月。",
            smsShortcodes: [],
            apiMatchHints: ["milesdetails", "asiamiles", "memberprofile", "cathay", "miles", "balance", "expiry"]
        ),
        AirlineMileageProgramPreset(
            issuerName: "全日空",
            programName: "ANA Mileage Club",
            unitLabel: "里程",
            expiryPolicy: .fixedPerBatch,
            expiryMonths: 36,
            portalURLString: "https://www.ana.co.jp/zh/cn/amc/",
            mileagePageURLString: "https://www.ana.co.jp/zh/cn/amc/",
            keepAliveTip: "固定 36 个月（入账后第 36 个月月底）失效。",
            smsShortcodes: [],
            apiMatchHints: ["amcmember/api/v1/member", "amcmember", "amcprofile", "amc", "mileage", "expire", "balance"]
        )
    ]

    /// The user's four primary domestic airlines: Air China, China Eastern, China Southern, Juneyao Airlines.
    public static var featuredDomesticFour: [AirlineMileageProgramPreset] {
        let names = ["中国国航", "中国东方航空", "中国南方航空", "吉祥航空"]
        return names.compactMap { preset(for: $0) }
    }

    public static func preset(for issuerName: String) -> AirlineMileageProgramPreset? {
        let canonical = IssuerRegistry.matchKnownIssuer(rawIssuer: issuerName)?.canonicalName ?? issuerName
        return presets.first { $0.issuerName == canonical }
    }

    private static let presetAccountNamespace = UUID(uuidString: "7B1E4C90-2A3F-4F81-9E5A-112233445566")!

    /// Deterministic UUID for any canonical airline so independent Mac + iPhone preset creation
    /// converges cleanly onto the same CloudKit record without duplicate accounts.
    public static func deterministicAccountID(for issuerName: String) -> UUID {
        let canonical = IssuerRegistry.matchKnownIssuer(rawIssuer: issuerName)?.canonicalName ?? issuerName
        return CampaignCalendar.deterministicCycleID(dealID: presetAccountNamespace, periodKey: "mileage-\(canonical)")
    }
}

// MARK: - Core Mileage Entities

public struct MileageExpiryBatch: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var accountID: UUID
    public var expireDate: Date
    public var milesAmount: Double
    public var source: MileageSyncSource
    public var isResolved: Bool
    public var isDeleted: Bool
    public var note: String
    public var updatedAt: Date

    public init(
        id: UUID = UUID(),
        accountID: UUID,
        expireDate: Date,
        milesAmount: Double,
        source: MileageSyncSource = .manual,
        isResolved: Bool = false,
        isDeleted: Bool = false,
        note: String = "",
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.accountID = accountID
        self.expireDate = CampaignProgressEvent.truncateToWholeSecond(expireDate)
        self.milesAmount = max(0, milesAmount)
        self.source = source
        self.isResolved = isResolved
        self.isDeleted = isDeleted
        self.note = note
        self.updatedAt = CampaignProgressEvent.truncateToWholeSecond(updatedAt)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        accountID = try c.decode(UUID.self, forKey: .accountID)
        expireDate = try c.decode(Date.self, forKey: .expireDate)
        milesAmount = try c.decode(Double.self, forKey: .milesAmount)
        source = try c.decode(MileageSyncSource.self, forKey: .source)
        isResolved = try c.decode(Bool.self, forKey: .isResolved)
        isDeleted = try c.decodeIfPresent(Bool.self, forKey: .isDeleted) ?? false
        note = try c.decode(String.self, forKey: .note)
        updatedAt = try c.decode(Date.self, forKey: .updatedAt)
    }

    public func daysUntilExpiry(now: Date = Date()) -> Int {
        let cal = CampaignCalendar.isoCalendar()
        let startNow = cal.startOfDay(for: now)
        let startExp = cal.startOfDay(for: expireDate)
        return cal.dateComponents([.day], from: startNow, to: startExp).day ?? 0
    }
}

public struct MileageEvent: Identifiable, Codable, Hashable, Sendable {
    public let id: UUID
    public let accountID: UUID
    public let kind: ProgressEventKind
    public let effectiveAt: Date
    public let asOf: Date?
    public let signedDelta: Double?
    public let authoritativeValue: Double?
    public let source: MileageSyncSource
    public let sourceMessageID: String?
    public let sourceLabel: String
    public let note: String
    public var isExcluded: Bool
    public let createdAt: Date
    public var hlcTimestamp: String

    public init(
        id: UUID = UUID(),
        accountID: UUID,
        kind: ProgressEventKind,
        effectiveAt: Date = Date(),
        asOf: Date? = nil,
        signedDelta: Double? = nil,
        authoritativeValue: Double? = nil,
        source: MileageSyncSource,
        sourceMessageID: String? = nil,
        sourceLabel: String = "",
        note: String = "",
        isExcluded: Bool = false,
        createdAt: Date = Date(),
        hlcTimestamp: String
    ) {
        self.id = id
        self.accountID = accountID
        self.kind = kind
        self.effectiveAt = CampaignProgressEvent.truncateToWholeSecond(effectiveAt)
        self.asOf = asOf.map(CampaignProgressEvent.truncateToWholeSecond)
        self.signedDelta = signedDelta
        self.authoritativeValue = authoritativeValue.map { max(0, $0) }
        self.source = source
        self.sourceMessageID = sourceMessageID
        self.sourceLabel = sourceLabel.isEmpty ? source.displayName : sourceLabel
        self.note = note
        self.isExcluded = isExcluded
        self.createdAt = CampaignProgressEvent.truncateToWholeSecond(createdAt)
        self.hlcTimestamp = hlcTimestamp
    }

    /// Deterministic UUID for SMS-derived mileage events so two devices ingesting the same SMS
    /// produce identical event IDs and never collide on `UNIQUE(account_id, source_message_id)`.
    public static func deterministicSMSID(accountID: UUID, sourceMessageID: String) -> UUID {
        CampaignCalendar.deterministicCycleID(dealID: accountID, periodKey: "mileage-sms-\(sourceMessageID)")
    }
}

public struct DerivedMileageBalance: Equatable, Hashable, Sendable {
    public let verifiedBalance: Double
    public let verifiedAsOf: Date?
    public let estimatedDelta: Double
    public let currentBalance: Double
    public let activeCheckpointID: UUID?
    public let supersededDeltaIDs: Set<UUID>

    public func formattedBreakdown(unitLabel: String) -> String {
        let fmt: (Double) -> String = { val in
            let rounded = val.rounded()
            return NumberFormatter.localizedString(from: NSNumber(value: rounded), number: .decimal)
        }
        guard activeCheckpointID != nil else {
            return abs(estimatedDelta) < 0.5
                ? "0 \(unitLabel)"
                : "手动估算 \(fmt(currentBalance)) \(unitLabel)"
        }
        if abs(estimatedDelta) < 0.5 {
            return "已核对 \(fmt(verifiedBalance)) \(unitLabel)"
        }
        let sign = estimatedDelta > 0 ? "+" : "-"
        return "已核对 \(fmt(verifiedBalance)) \(sign) 估算 \(fmt(abs(estimatedDelta))) \(unitLabel)"
    }
}

public struct MileageAccount: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var issuerName: String
    public var programName: String
    public var unitLabel: String
    public var memberNumberMasked: String
    public var tierName: String
    public var expiryPolicy: MileageExpiryPolicy
    public var expiryMonths: Int
    public var verifiedBalance: Double
    public var verifiedAsOf: Date?
    public var estimatedDelta: Double
    public var currentBalance: Double
    public var qualifyingSegments: Double
    public var qualifyingMiles: Double
    public var lastActivityAt: Date?
    public var lastSyncSource: MileageSyncSource
    public var sessionStatus: MileageSessionStatus
    public var notes: String
    public var batches: [MileageExpiryBatch]
    public var events: [MileageEvent]
    public var createdAt: Date
    public var updatedAt: Date
    public var hlcTimestamp: String?
    public var isDeleted: Bool

    public init(
        id: UUID = UUID(),
        issuerName: String,
        programName: String? = nil,
        unitLabel: String? = nil,
        memberNumberMasked: String = "",
        tierName: String = "",
        expiryPolicy: MileageExpiryPolicy? = nil,
        expiryMonths: Int? = nil,
        verifiedBalance: Double = 0,
        verifiedAsOf: Date? = nil,
        estimatedDelta: Double = 0,
        currentBalance: Double? = nil,
        qualifyingSegments: Double = 0,
        qualifyingMiles: Double = 0,
        lastActivityAt: Date? = nil,
        lastSyncSource: MileageSyncSource = .manual,
        sessionStatus: MileageSessionStatus = .unlinked,
        notes: String = "",
        batches: [MileageExpiryBatch] = [],
        events: [MileageEvent] = [],
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        hlcTimestamp: String? = nil,
        isDeleted: Bool = false
    ) {
        let preset = AirlineMileageCatalog.preset(for: issuerName)
        let resolvedCanonical = preset?.issuerName
            ?? IssuerRegistry.matchKnownIssuer(rawIssuer: issuerName)?.canonicalName
            ?? issuerName
        self.id = id
        self.issuerName = resolvedCanonical
        self.programName = programName ?? preset?.programName ?? "\(resolvedCanonical)常旅客"
        self.unitLabel = unitLabel ?? preset?.unitLabel ?? "里程"
        self.memberNumberMasked = memberNumberMasked
        self.tierName = tierName
        self.expiryPolicy = expiryPolicy ?? preset?.expiryPolicy ?? .fixedPerBatch
        self.expiryMonths = expiryMonths ?? preset?.expiryMonths ?? 36
        self.verifiedBalance = max(0, verifiedBalance)
        self.verifiedAsOf = verifiedAsOf.map(CampaignProgressEvent.truncateToWholeSecond)
        self.estimatedDelta = estimatedDelta
        self.currentBalance = max(0, currentBalance ?? (verifiedBalance + estimatedDelta))
        self.qualifyingSegments = max(0, qualifyingSegments)
        self.qualifyingMiles = max(0, qualifyingMiles)
        self.lastActivityAt = lastActivityAt.map(CampaignProgressEvent.truncateToWholeSecond)
        self.lastSyncSource = lastSyncSource
        self.sessionStatus = sessionStatus
        self.notes = notes
        self.batches = batches
        self.events = events
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.hlcTimestamp = hlcTimestamp
        self.isDeleted = isDeleted
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        issuerName = try c.decode(String.self, forKey: .issuerName)
        programName = try c.decode(String.self, forKey: .programName)
        unitLabel = try c.decode(String.self, forKey: .unitLabel)
        memberNumberMasked = try c.decode(String.self, forKey: .memberNumberMasked)
        tierName = try c.decode(String.self, forKey: .tierName)
        expiryPolicy = try c.decode(MileageExpiryPolicy.self, forKey: .expiryPolicy)
        expiryMonths = try c.decode(Int.self, forKey: .expiryMonths)
        verifiedBalance = try c.decode(Double.self, forKey: .verifiedBalance)
        verifiedAsOf = try c.decodeIfPresent(Date.self, forKey: .verifiedAsOf)
        estimatedDelta = try c.decode(Double.self, forKey: .estimatedDelta)
        currentBalance = try c.decode(Double.self, forKey: .currentBalance)
        qualifyingSegments = max(0, try c.decodeIfPresent(Double.self, forKey: .qualifyingSegments) ?? 0)
        qualifyingMiles = max(0, try c.decodeIfPresent(Double.self, forKey: .qualifyingMiles) ?? 0)
        lastActivityAt = try c.decodeIfPresent(Date.self, forKey: .lastActivityAt)
        lastSyncSource = try c.decode(MileageSyncSource.self, forKey: .lastSyncSource)
        sessionStatus = try c.decode(MileageSessionStatus.self, forKey: .sessionStatus)
        notes = try c.decode(String.self, forKey: .notes)
        batches = try c.decode([MileageExpiryBatch].self, forKey: .batches)
        events = try c.decode([MileageEvent].self, forKey: .events)
        createdAt = try c.decode(Date.self, forKey: .createdAt)
        updatedAt = try c.decode(Date.self, forKey: .updatedAt)
        hlcTimestamp = try c.decodeIfPresent(String.self, forKey: .hlcTimestamp)
        isDeleted = try c.decodeIfPresent(Bool.self, forKey: .isDeleted) ?? false
    }

    public var preset: AirlineMileageProgramPreset? {
        AirlineMileageCatalog.preset(for: issuerName)
    }

    /// Pure deterministic balance derivation matching `CampaignProgressLedger.derive` semantics.
    public var derivedBalance: DerivedMileageBalance {
        let activeEvents = events.filter { !$0.isExcluded }
        let latestCheckpoint = activeEvents
            .filter { $0.kind == .checkpoint && $0.asOf != nil && $0.authoritativeValue != nil }
            .max { lhs, rhs in
                let la = lhs.asOf ?? .distantPast
                let ra = rhs.asOf ?? .distantPast
                if la != ra { return la < ra }
                if lhs.hlcTimestamp != rhs.hlcTimestamp {
                    return lhs.hlcTimestamp < rhs.hlcTimestamp
                }
                return lhs.id.uuidString < rhs.id.uuidString
            }

        let verified = max(0, latestCheckpoint?.authoritativeValue ?? 0)
        let verifiedAt = latestCheckpoint?.asOf
        var superseded = Set<UUID>()
        var deltaSum: Double = 0
        for ev in activeEvents where ev.kind == .delta {
            guard let d = ev.signedDelta else { continue }
            if let cutoff = verifiedAt, ev.effectiveAt <= cutoff {
                superseded.insert(ev.id)
            } else {
                deltaSum += d
            }
        }
        let total = max(0, verified + deltaSum)
        return DerivedMileageBalance(
            verifiedBalance: verified,
            verifiedAsOf: verifiedAt,
            estimatedDelta: deltaSum,
            currentBalance: total,
            activeCheckpointID: latestCheckpoint?.id,
            supersededDeltaIDs: superseded
        )
    }

    @discardableResult
    public mutating func recomputeDerivedBalance() -> DerivedMileageBalance {
        let d = derivedBalance
        verifiedBalance = d.verifiedBalance
        verifiedAsOf = d.verifiedAsOf
        estimatedDelta = d.estimatedDelta
        currentBalance = d.currentBalance
        return d
    }

    /// Returns active upcoming expiry batches (excluding soft-deleted and resolved rows).
    /// For `.rollingActivity` programs (e.g., China Eastern / Hainan / Cathay), automatically synthesizes
    /// a rolling keep-alive deadline batch from `lastActivityAt + expiryMonths` whenever no upcoming
    /// explicit batch exists and `currentBalance > 0`.
    public func effectiveExpiryBatches(now: Date = Date()) -> [MileageExpiryBatch] {
        let cal = CampaignCalendar.isoCalendar()
        let startOfToday = cal.startOfDay(for: now)
        let unresolved = batches
            .filter { !$0.isDeleted && !$0.isResolved && $0.milesAmount > 0 }
            .sorted { $0.expireDate < $1.expireDate }
        let hasUpcomingExplicit = unresolved.contains { $0.expireDate >= startOfToday }
        if !unresolved.isEmpty && (expiryPolicy != .rollingActivity || hasUpcomingExplicit) {
            return unresolved
        }
        if expiryPolicy == .rollingActivity,
           currentBalance > 0,
           expiryMonths > 0,
           let anchor = lastActivityAt ?? verifiedAsOf {
            if let targetMonth = cal.date(byAdding: .month, value: expiryMonths, to: anchor),
               let monthInterval = cal.dateInterval(of: .month, for: targetMonth) {
                let endOfTargetMonth = monthInterval.end.addingTimeInterval(-1)
                let rolling = MileageExpiryBatch(
                    id: CampaignCalendar.deterministicCycleID(dealID: id, periodKey: "rolling-\(expiryMonths)m"),
                    accountID: id,
                    expireDate: endOfTargetMonth,
                    milesAmount: currentBalance,
                    source: .derivedRolling,
                    isResolved: false,
                    note: "滚动延期保活截止日（任意变动顺延 \(expiryMonths) 个月）",
                    updatedAt: now
                )
                return (unresolved + [rolling]).sorted { $0.expireDate < $1.expireDate }
            }
        }
        return unresolved
    }

    /// Returns the earliest unresolved batch expiring today or in the future so stale past batches
    /// never block upcoming expiry reminders or Widget countdowns.
    public func nextExpiryBatch(now: Date = Date()) -> MileageExpiryBatch? {
        let startOfToday = CampaignCalendar.isoCalendar().startOfDay(for: now)
        return effectiveExpiryBatches(now: now).first(where: { $0.expireDate >= startOfToday })
    }

    public func expiringMiles(withinDays days: Int, now: Date = Date()) -> Double {
        let cutoff = now.addingTimeInterval(Double(days) * 86_400)
        return effectiveExpiryBatches(now: now)
            .filter { $0.expireDate >= now.addingTimeInterval(-86_400) && $0.expireDate <= cutoff }
            .reduce(0) { $0 + $1.milesAmount }
    }

    public func formattedBalance(_ value: Double? = nil) -> String {
        let v = (value ?? currentBalance).rounded()
        let formatted = NumberFormatter.localizedString(from: NSNumber(value: v), number: .decimal)
        return "\(formatted) \(unitLabel)"
    }

    public func formattedSegments(_ value: Double? = nil) -> String {
        let v = max(0, value ?? qualifyingSegments)
        if abs(v.rounded() - v) < 0.05 {
            return "\(Int(v.rounded())) 航段"
        }
        return String(format: "%.1f 航段", v)
    }

    public func formattedQualifyingMiles(_ value: Double? = nil) -> String {
        let v = max(0, value ?? qualifyingMiles).rounded()
        let formatted = NumberFormatter.localizedString(from: NSNumber(value: v), number: .decimal)
        return "\(formatted) 定级\(unitLabel)"
    }
}

// MARK: - Parsed Snapshot (Shared by Deterministic Text/JSON Parser & AI Vision)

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

// MARK: - CRDT Merge Service for Cross-Device Mileage Sync

public enum MileageSyncMergeService {
    /// Commutative, associative, idempotent merge of two `MileageAccount` replicas sharing `id`.
    /// Preserves local device's `sessionStatus` (WebKit cookies are strictly machine-local).
    public static func merge(local: MileageAccount, remote: MileageAccount) -> MileageAccount {
        let localHLC = local.hlcTimestamp ?? ""
        let remoteHLC = remote.hlcTimestamp ?? ""
        let cmp: ComparisonResult
        if localHLC != remoteHLC {
            cmp = localHLC < remoteHLC ? .orderedAscending : .orderedDescending
        } else if local.updatedAt != remote.updatedAt {
            cmp = local.updatedAt < remote.updatedAt ? .orderedAscending : .orderedDescending
        } else {
            cmp = .orderedSame
        }

        let preferRemote: Bool
        if cmp == .orderedAscending {
            preferRemote = true
        } else if cmp == .orderedDescending {
            preferRemote = false
        } else {
            let lKey = "\(local.programName)|\(local.tierName)|\(local.notes)"
            let rKey = "\(remote.programName)|\(remote.tierName)|\(remote.notes)"
            preferRemote = rKey > lKey
        }

        var merged = preferRemote ? remote : local
        let other = preferRemote ? local : remote

        // Keep strictly local WebKit cookie status.
        merged.sessionStatus = local.sessionStatus
        merged.createdAt = min(local.createdAt, remote.createdAt)
        merged.updatedAt = max(local.updatedAt, remote.updatedAt)
        merged.hlcTimestamp = (localHLC >= remoteHLC ? local.hlcTimestamp : remote.hlcTimestamp) ?? local.hlcTimestamp ?? remote.hlcTimestamp

        if local.isDeleted && remote.isDeleted {
            merged.isDeleted = true
        } else if local.isDeleted || remote.isDeleted {
            // Tombstone wins unless the live replica has a strictly newer HLC/timestamp.
            let deletedSideIsRemote = remote.isDeleted
            let liveIsStrictlyNewer = deletedSideIsRemote ? (cmp == .orderedDescending) : (cmp == .orderedAscending)
            merged.isDeleted = !liveIsStrictlyNewer
        }

        // Preserve non-empty metadata and qualification metrics across devices.
        if merged.tierName.isEmpty && !other.tierName.isEmpty { merged.tierName = other.tierName }
        if merged.memberNumberMasked.isEmpty && !other.memberNumberMasked.isEmpty { merged.memberNumberMasked = other.memberNumberMasked }
        if merged.qualifyingSegments == 0 && other.qualifyingSegments > 0 { merged.qualifyingSegments = other.qualifyingSegments }
        if merged.qualifyingMiles == 0 && other.qualifyingMiles > 0 { merged.qualifyingMiles = other.qualifyingMiles }
        if let la = local.lastActivityAt, let ra = remote.lastActivityAt {
            merged.lastActivityAt = max(la, ra)
        } else {
            merged.lastActivityAt = local.lastActivityAt ?? remote.lastActivityAt
        }

        // LWW-Element-Set CRDT merge over immutable `MileageEvent`s keyed by `id`,
        // with secondary deduplication by non-empty `sourceMessageID` so concurrent SMS ingestion never violates UNIQUE.
        var eventsByID: [UUID: MileageEvent] = [:]
        for ev in local.events + remote.events {
            if let existing = eventsByID[ev.id] {
                if ev.hlcTimestamp > existing.hlcTimestamp
                    || (ev.hlcTimestamp == existing.hlcTimestamp && ev.isExcluded && !existing.isExcluded) {
                    eventsByID[ev.id] = ev
                }
            } else {
                eventsByID[ev.id] = ev
            }
        }
        var eventsByMsgID: [String: MileageEvent] = [:]
        var dedupedEvents: [MileageEvent] = []
        for ev in eventsByID.values {
            if let msgID = ev.sourceMessageID, !msgID.isEmpty {
                if let existing = eventsByMsgID[msgID] {
                    if ev.hlcTimestamp > existing.hlcTimestamp
                        || (ev.hlcTimestamp == existing.hlcTimestamp && ev.id.uuidString < existing.id.uuidString) {
                        eventsByMsgID[msgID] = ev
                    }
                } else {
                    eventsByMsgID[msgID] = ev
                }
            } else {
                dedupedEvents.append(ev)
            }
        }
        dedupedEvents.append(contentsOf: eventsByMsgID.values)
        merged.events = dedupedEvents.sorted { lhs, rhs in
            if lhs.effectiveAt != rhs.effectiveAt { return lhs.effectiveAt > rhs.effectiveAt }
            if lhs.hlcTimestamp != rhs.hlcTimestamp { return lhs.hlcTimestamp > rhs.hlcTimestamp }
            return lhs.id.uuidString < rhs.id.uuidString
        }

        // LWW merge over `MileageExpiryBatch`es keyed by `id` (respecting `isDeleted` tombstones symmetrically,
        // with full deterministic tie-breakers so merge(A, B) == merge(B, A) even within the same second).
        var batchesByID: [UUID: MileageExpiryBatch] = [:]
        for batch in local.batches + remote.batches {
            if let existing = batchesByID[batch.id] {
                let candidateWins: Bool
                if batch.updatedAt != existing.updatedAt {
                    candidateWins = batch.updatedAt > existing.updatedAt
                } else if batch.isDeleted != existing.isDeleted {
                    candidateWins = batch.isDeleted
                } else if batch.isResolved != existing.isResolved {
                    candidateWins = batch.isResolved
                } else if batch.milesAmount != existing.milesAmount {
                    candidateWins = batch.milesAmount > existing.milesAmount
                } else if batch.expireDate != existing.expireDate {
                    candidateWins = batch.expireDate < existing.expireDate
                } else if batch.source.rawValue != existing.source.rawValue {
                    candidateWins = batch.source.rawValue < existing.source.rawValue
                } else {
                    candidateWins = batch.note < existing.note
                }
                if candidateWins {
                    batchesByID[batch.id] = batch
                }
            } else {
                batchesByID[batch.id] = batch
            }
        }
        merged.batches = batchesByID.values.sorted { lhs, rhs in
            if lhs.expireDate != rhs.expireDate { return lhs.expireDate < rhs.expireDate }
            return lhs.id.uuidString < rhs.id.uuidString
        }

        if !merged.events.isEmpty {
            merged.recomputeDerivedBalance()
        }
        return merged
    }
}
