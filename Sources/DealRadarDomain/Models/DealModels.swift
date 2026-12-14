@_exported import DealRadarExtensionKit
import Foundation

public enum CampaignRecurrence: String, Codable, CaseIterable, Identifiable, Sendable {
    case oneTime = "one_time"
    case daily = "daily"
    case weekly = "weekly"
    case monthly = "monthly"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .oneTime: "一次性"
        case .daily: "每日"
        case .weekly: "每周"
        case .monthly: "每月"
        }
    }

    public static func fromModelOutput(_ raw: String) -> CampaignRecurrence {
        let lowered = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lowered.contains("daily") || lowered.contains("每日") || lowered.contains("每天") {
            return .daily
        }
        if lowered.contains("weekly") || lowered.contains("每周") || lowered.contains("周三") || lowered.contains("周五") {
            return .weekly
        }
        if lowered.contains("monthly") || lowered.contains("每月") || lowered.contains("月月") {
            return .monthly
        }
        return .oneTime
    }

    public func currentPeriodKey(
        date: Date = Date(),
        timeZoneID: String = CampaignCalendar.defaultTimeZoneID
    ) -> String {
        CampaignCalendar.periodKey(for: self, date: date, timeZoneID: timeZoneID)
    }
}

public enum ProgressUnit: String, Codable, CaseIterable, Identifiable, Sendable {
    case cny = "cny"
    case usd = "usd"
    case count = "count"
    case points = "points"
    case checklist = "checklist"

    public var id: String { rawValue }

    public var displayName: String {
        displayName(for: .bank)
    }

    public func displayName(for domain: DealDomain) -> String {
        switch self {
        case .cny: "人民币 (¥)"
        case .usd: "美元 ($)"
        case .count: domain == .airline ? "航段 / 飞行次数" : "消费笔数"
        case .points: domain == .airline ? "累计里程 / 积分" : "里程 / 积分"
        case .checklist: "达标勾选"
        }
    }

    public func format(_ value: Double) -> String {
        format(value, domain: .bank)
    }

    public func format(_ value: Double, domain: DealDomain) -> String {
        let isWhole = value.truncatingRemainder(dividingBy: 1) == 0
        let numStr = isWhole ? String(format: "%.0f", value) : String(format: "%.2f", value)
        switch self {
        case .cny: return "¥\(numStr)"
        case .usd: return "$\(numStr)"
        case .count: return domain == .airline ? "\(numStr) 航段" : "\(numStr) 笔"
        case .points: return domain == .airline ? "\(numStr) 里程" : "\(numStr) 里程/分"
        case .checklist: return value >= 1 ? "已达标" : "未达标"
        }
    }

    public static func fromModelOutput(_ raw: String) -> ProgressUnit {
        let lowered = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lowered.contains("usd") || lowered.contains("美元") || lowered.contains("$") {
            return .usd
        }
        if lowered.contains("point") || lowered.contains("mile") || lowered.contains("里程") || lowered.contains("积分") || lowered.contains("积点") || lowered.contains("公里") {
            return .points
        }
        if lowered.contains("count") || lowered.contains("flight") || lowered.contains("segment") || lowered.contains("航段") || lowered.contains("笔") || lowered.contains("次") {
            return .count
        }
        if lowered.contains("cny") || lowered.contains("元") || lowered.contains("rmb") || lowered.contains("¥") {
            return .cny
        }
        return .checklist
    }
}

public struct CampaignTier: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var targetValue: Double
    public var rewardDescription: String

    public init(id: UUID = UUID(), targetValue: Double, rewardDescription: String) {
        self.id = id
        self.targetValue = targetValue
        self.rewardDescription = rewardDescription
    }
}

public struct CampaignCycleRecord: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var periodKey: String
    public var completedAt: Date
    public var finalValue: Double
    public var targetValue: Double
    public var lifecycleAtClose: CampaignLifecycle
    public var earnedValueCNY: Double?
    public var earnedSummary: String
    public var note: String

    public init(
        id: UUID = UUID(),
        periodKey: String,
        completedAt: Date = Date(),
        finalValue: Double,
        targetValue: Double,
        lifecycleAtClose: CampaignLifecycle,
        earnedValueCNY: Double? = nil,
        earnedSummary: String = "",
        note: String = ""
    ) {
        self.id = id
        self.periodKey = periodKey
        self.completedAt = completedAt
        self.finalValue = finalValue
        self.targetValue = targetValue
        self.lifecycleAtClose = lifecycleAtClose
        self.earnedValueCNY = earnedValueCNY
        self.earnedSummary = earnedSummary
        self.note = note
    }
}

public struct CampaignDetails: Codable, Hashable, Sendable {
    public var recurrence: CampaignRecurrence
    public var recurrenceNote: String
    public var timezoneID: String
    public var progressUnit: ProgressUnit
    /// Cached derived projections from `progressEvents` for `periodKey`.
    public var verifiedValue: Double
    public var verifiedAsOf: Date?
    public var estimatedDelta: Double
    public var currentValue: Double
    public var targetValue: Double
    public var tiers: [CampaignTier]
    public var rewardDescription: String
    public var payoutTiming: String
    public var expectedPayoutDate: Date?
    public var periodKey: String
    public var progressEvents: [CampaignProgressEvent]
    public var linkedRewardDealIDs: [UUID]
    public var completedCycles: [CampaignCycleRecord]
    public var autoMatchRules: CampaignAutoMatchRules?

    public init(
        recurrence: CampaignRecurrence = .oneTime,
        recurrenceNote: String = "",
        timezoneID: String = CampaignCalendar.defaultTimeZoneID,
        progressUnit: ProgressUnit = .checklist,
        verifiedValue: Double = 0,
        verifiedAsOf: Date? = nil,
        estimatedDelta: Double = 0,
        currentValue: Double = 0,
        targetValue: Double = 0,
        tiers: [CampaignTier] = [],
        rewardDescription: String = "",
        payoutTiming: String = "",
        expectedPayoutDate: Date? = nil,
        periodKey: String = "",
        progressEvents: [CampaignProgressEvent] = [],
        linkedRewardDealIDs: [UUID] = [],
        completedCycles: [CampaignCycleRecord] = [],
        autoMatchRules: CampaignAutoMatchRules? = nil
    ) {
        self.recurrence = recurrence
        self.recurrenceNote = recurrenceNote
        self.timezoneID = timezoneID
        self.progressUnit = progressUnit
        self.verifiedValue = verifiedValue
        self.verifiedAsOf = verifiedAsOf
        self.estimatedDelta = estimatedDelta
        self.currentValue = currentValue
        self.targetValue = targetValue
        self.tiers = tiers
        self.rewardDescription = rewardDescription
        self.payoutTiming = payoutTiming
        self.expectedPayoutDate = expectedPayoutDate
        self.periodKey = periodKey.isEmpty ? CampaignCalendar.periodKey(for: recurrence, date: Date(), timeZoneID: timezoneID) : periodKey
        self.progressEvents = progressEvents
        self.linkedRewardDealIDs = linkedRewardDealIDs
        self.completedCycles = completedCycles
        self.autoMatchRules = autoMatchRules
        if !progressEvents.isEmpty {
            let derived = CampaignProgressLedger.derive(
                events: progressEvents,
                periodKey: self.periodKey,
                targetValue: targetValue,
                tiers: tiers,
                unit: progressUnit
            )
            self.verifiedValue = derived.verifiedValue
            self.verifiedAsOf = derived.verifiedAsOf
            self.estimatedDelta = derived.estimatedDelta
            self.currentValue = derived.currentValue
        }
    }

    public var derivedProgress: DerivedCampaignProgress {
        CampaignProgressLedger.derive(
            events: progressEvents,
            periodKey: periodKey,
            targetValue: targetValue,
            tiers: tiers,
            unit: progressUnit
        )
    }

    public mutating func applyDerived(_ derived: DerivedCampaignProgress) {
        verifiedValue = derived.verifiedValue
        verifiedAsOf = derived.verifiedAsOf
        estimatedDelta = derived.estimatedDelta
        currentValue = derived.currentValue
    }

    @discardableResult
    public mutating func recomputeDerivedProgress() -> DerivedCampaignProgress {
        let derived = derivedProgress
        applyDerived(derived)
        return derived
    }

    public var totalRecordedEarningsCNY: Double {
        completedCycles.compactMap(\.earnedValueCNY).reduce(0, +)
    }

    public var effectiveTarget: Double {
        if targetValue > 0 { return targetValue }
        if let maxTier = tiers.map(\.targetValue).max(), maxTier > 0 { return maxTier }
        return progressUnit == .checklist ? 1 : 0
    }

    public func progressFraction(lifecycle: CampaignLifecycle?) -> Double {
        if lifecycle == .awaitingPayout || lifecycle == .completed {
            return 1.0
        }
        let target = effectiveTarget
        guard target > 0 else { return 0 }
        return min(1.0, max(0.0, currentValue / target))
    }

    public var progressFraction: Double {
        let target = effectiveTarget
        guard target > 0 else { return 0 }
        return min(1.0, max(0.0, currentValue / target))
    }

    public func progressSummaryText(lifecycle: CampaignLifecycle? = nil, domain: DealDomain = .bank) -> String {
        let target = effectiveTarget
        if progressUnit == .checklist || target <= 0 {
            return (lifecycle == .awaitingPayout || lifecycle == .completed || currentValue >= 1) ? "已达标" : "待完成"
        }
        return "\(progressUnit.format(currentValue, domain: domain)) / \(progressUnit.format(target, domain: domain))"
    }

    public var progressSummaryText: String {
        progressSummaryText(lifecycle: nil, domain: .bank)
    }
}

public enum ActionEntryKind: String, Codable, CaseIterable, Sendable {
    case couponCode
    case passphrase
    case link
    case qrCode
    case steps

    public var displayName: String {
        switch self {
        case .couponCode: "优惠码"
        case .passphrase: "口令"
        case .link: "活动链接"
        case .qrCode: "图片 / 二维码"
        case .steps: "参与方式"
        }
    }

    public var symbolName: String {
        switch self {
        case .couponCode: "ticket"
        case .passphrase: "text.quote"
        case .link: "link"
        case .qrCode: "qrcode"
        case .steps: "arrow.turn.down.right"
        }
    }
}

public struct ActionEntry: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var kind: ActionEntryKind
    public var label: String
    public var value: String
    public var isShortURL: Bool
    public var verifiedInSource: Bool
    public var imagePath: String?

    public init(
        id: UUID = UUID(),
        kind: ActionEntryKind,
        label: String,
        value: String,
        isShortURL: Bool = false,
        verifiedInSource: Bool = true,
        imagePath: String? = nil
    ) {
        self.id = id
        self.kind = kind
        self.label = label
        self.value = value
        self.isShortURL = isShortURL
        self.verifiedInSource = verifiedInSource
        self.imagePath = imagePath
    }

    public var displayHost: String? {
        guard kind == .link || kind == .qrCode else { return nil }
        let candidate = value.contains("://") ? value : "https://\(value)"
        return URL(string: candidate)?.host
    }

    public var launchURL: URL? {
        guard kind == .link || kind == .qrCode else { return nil }
        let candidate = value.contains("://") ? value : "https://\(value)"
        guard let url = URL(string: candidate),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            return nil
        }
        return url
    }
}

public enum SourceKind: String, Codable, Sendable {
    case messages
    case wechat
    case manualPaste
    case manualImage
    case snippetRescan

    public var displayName: String {
        switch self {
        case .messages: "信息"
        case .wechat: "微信"
        case .manualPaste: "粘贴文本"
        case .manualImage: "粘贴图片"
        case .snippetRescan: "划词摘录"
        }
    }

    public var symbolName: String {
        switch self {
        case .messages: "message"
        case .wechat: "ellipsis.message"
        case .manualPaste: "doc.on.clipboard"
        case .manualImage: "photo"
        case .snippetRescan: "text.viewfinder"
        }
    }
}

/// Finer-grained channel classification distinguishing WeChat groups (`@chatroom`)
/// from WeChat official/subscription accounts, SMS/iMessage, and manual imports.
public enum SourceChannelKind: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case messages
    case wechatGroup
    case wechatSubscription
    case manualPaste
    case manualImage
    case snippetRescan

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .messages: "短信"
        case .wechatGroup: "微信群"
        case .wechatSubscription: "微信订阅号"
        case .manualPaste: "粘贴文本"
        case .manualImage: "粘贴图片"
        case .snippetRescan: "划词摘录"
        }
    }

    public var shortLabel: String {
        switch self {
        case .messages: "短信"
        case .wechatGroup: "微信群"
        case .wechatSubscription: "订阅号"
        case .manualPaste: "手动"
        case .manualImage: "海报"
        case .snippetRescan: "摘录"
        }
    }

    public var symbolName: String {
        switch self {
        case .messages: "message.fill"
        case .wechatGroup: "person.2.fill"
        case .wechatSubscription: "newspaper.fill"
        case .manualPaste: "doc.on.clipboard"
        case .manualImage: "photo"
        case .snippetRescan: "text.viewfinder"
        }
    }

    public var isWeChat: Bool {
        self == .wechatGroup || self == .wechatSubscription
    }

    public static func resolve(sourceKind: SourceKind, sourceMessageID: String?) -> SourceChannelKind {
        switch sourceKind {
        case .messages:
            return .messages
        case .wechat:
            if let msgID = sourceMessageID, msgID.contains("@chatroom") {
                return .wechatGroup
            }
            return .wechatSubscription
        case .manualPaste:
            return .manualPaste
        case .manualImage:
            return .manualImage
        case .snippetRescan:
            return .snippetRescan
        }
    }
}

/// Source channel filter for `DealListQuery` supporting finer WeChat group vs. subscription separation.
public enum DealSourceFilter: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case messages
    case wechatAll
    case wechatGroup
    case wechatSubscription
    case manual

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .messages: "短信"
        case .wechatAll: "全部微信"
        case .wechatGroup: "仅微信群"
        case .wechatSubscription: "仅微信订阅号"
        case .manual: "手动录入"
        }
    }

    public var symbolName: String {
        switch self {
        case .messages: "message.fill"
        case .wechatAll: "ellipsis.message.fill"
        case .wechatGroup: "person.2.fill"
        case .wechatSubscription: "newspaper.fill"
        case .manual: "square.and.pencil"
        }
    }
}

/// Regional scope filter for `DealListQuery`.
public enum DealRegionFilter: Equatable, Hashable, Sendable {
    case all
    case nationalOnly
    case region(name: String, includeNational: Bool)

    public var isActive: Bool {
        self != .all
    }

    public var selectedRegionName: String? {
        if case .region(let name, _) = self { return name }
        return nil
    }

    public var includesNational: Bool {
        if case .region(_, let includeNational) = self { return includeNational }
        return true
    }

    public var displayLabel: String {
        switch self {
        case .all:
            return "全部地区"
        case .nationalOnly:
            return "仅全国"
        case .region(let name, let includeNational):
            return includeNational ? "\(name) + 全国" : "仅\(name)"
        }
    }
}

/// SQL-pushed channel filter for Scan Logs (`全部 / 微信 / 短信 / 手动`).
public enum ScanLogChannelFilter: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case all
    case wechat
    case messages
    case manual

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .all: "全部"
        case .wechat: "微信"
        case .messages: "短信"
        case .manual: "手动"
        }
    }

    public var symbolName: String {
        switch self {
        case .all: "tray.full"
        case .wechat: "ellipsis.message.fill"
        case .messages: "message.fill"
        case .manual: "square.and.pencil"
        }
    }

    public func matches(_ sourceKind: SourceKind) -> Bool {
        switch self {
        case .all:
            true
        case .wechat:
            sourceKind == .wechat
        case .messages:
            sourceKind == .messages
        case .manual:
            sourceKind == .manualPaste || sourceKind == .manualImage || sourceKind == .snippetRescan
        }
    }
}

public struct AssociatedSource: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var sourceKind: SourceKind
    public var sender: String
    public var sourceMessageID: String?
    public var rawText: String
    public var receivedAt: Date

    public init(
        id: UUID = UUID(),
        sourceKind: SourceKind,
        sender: String,
        sourceMessageID: String? = nil,
        rawText: String,
        receivedAt: Date = Date()
    ) {
        self.id = id
        self.sourceKind = sourceKind
        self.sender = sender
        self.sourceMessageID = sourceMessageID
        self.rawText = rawText
        self.receivedAt = receivedAt
    }

    public var sourceChannelKind: SourceChannelKind {
        SourceChannelKind.resolve(sourceKind: sourceKind, sourceMessageID: sourceMessageID)
    }

    public var displaySenderLabel: String {
        let trimmed = sender.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? sourceChannelKind.displayName : trimmed
    }
}

public enum ExpiryUrgency: Equatable, Sendable {
    case expired
    case today
    case soon(days: Int)
    case upcoming(Date)
    case unknown
}

public struct DealItem: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var offerKind: OfferKind
    public var campaign: CampaignDetails?
    public var issuerName: String
    public var domain: DealDomain
    public var title: String
    public var benefitSummary: String
    public var regionScope: String
    public var conditions: [String]
    public var startTime: Date?
    public var expireTime: Date?
    public var rawTimeText: String
    public var actionEntries: [ActionEntry]
    public var confidence: Double
    public var needsReview: Bool
    public var aiReason: String
    public var lifecycle: DealLifecycle
    public var lifecycleChangedAt: Date?
    public var restoreEpoch: Int
    public var isRead: Bool
    public var sourceKind: SourceKind
    public var sender: String
    public var sourceMessageID: String?
    public var contentHash: String
    public var rawText: String
    public var imageFilePaths: [String]
    public var ocrText: String
    public var discoveredAt: Date
    public var updatedAt: Date
    public var hlcTimestamp: String?
    public var isDeleted: Bool
    public var deletedAt: Date?
    public var mergedIntoID: UUID?
    public var userEdited: Bool
    public var associatedSources: [AssociatedSource]
    public var ruleSpec: OfferRuleSpec?
    public var enrollmentCompleted: Bool

    public init(
        id: UUID = UUID(),
        offerKind: OfferKind = .reward,
        campaign: CampaignDetails? = nil,
        issuerName: String,
        domain: DealDomain = .bank,
        title: String,
        benefitSummary: String = "",
        regionScope: String = RegionExtractor.nationalScope,
        conditions: [String] = [],
        startTime: Date? = nil,
        expireTime: Date? = nil,
        rawTimeText: String = "",
        actionEntries: [ActionEntry] = [],
        confidence: Double = 0.85,
        needsReview: Bool = false,
        aiReason: String = "",
        lifecycle: DealLifecycle? = nil,
        lifecycleChangedAt: Date? = nil,
        restoreEpoch: Int = 0,
        isRead: Bool = false,
        sourceKind: SourceKind = .messages,
        sender: String = "",
        sourceMessageID: String? = nil,
        contentHash: String = "",
        rawText: String = "",
        imageFilePaths: [String] = [],
        ocrText: String = "",
        discoveredAt: Date = Date(),
        updatedAt: Date? = nil,
        hlcTimestamp: String? = nil,
        isDeleted: Bool = false,
        deletedAt: Date? = nil,
        mergedIntoID: UUID? = nil,
        userEdited: Bool = false,
        associatedSources: [AssociatedSource] = [],
        ruleSpec: OfferRuleSpec? = nil,
        enrollmentCompleted: Bool = false
    ) {
        self.id = id
        self.offerKind = offerKind
        self.campaign = offerKind == .campaign ? (campaign ?? CampaignDetails(rewardDescription: benefitSummary)) : campaign
        self.issuerName = issuerName
        self.domain = domain
        self.title = title
        self.benefitSummary = benefitSummary
        self.regionScope = RegionExtractor.normalize(regionScope)
        self.conditions = conditions
        self.startTime = startTime
        self.expireTime = expireTime
        self.rawTimeText = rawTimeText
        self.actionEntries = actionEntries
        self.confidence = confidence
        self.needsReview = needsReview
        self.aiReason = aiReason
        if let lifecycle {
            switch (offerKind, lifecycle) {
            case (.reward, .reward), (.campaign, .campaign):
                self.lifecycle = lifecycle
            case (.reward, .campaign(let c)):
                switch c {
                case .completed: self.lifecycle = .reward(.redeemed)
                case .ignored: self.lifecycle = .reward(.ignored)
                default: self.lifecycle = .reward(.available)
                }
            case (.campaign, .reward(let r)):
                switch r {
                case .redeemed: self.lifecycle = .campaign(.completed)
                case .ignored: self.lifecycle = .campaign(.ignored)
                case .available: self.lifecycle = .campaign(.inProgress)
                }
            }
        } else {
            self.lifecycle = DealLifecycle.defaultLifecycle(for: offerKind)
        }
        self.lifecycleChangedAt = lifecycleChangedAt
        self.restoreEpoch = restoreEpoch
        self.isRead = isRead
        self.sourceKind = sourceKind
        self.sender = sender
        self.sourceMessageID = sourceMessageID
        self.contentHash = contentHash
        self.rawText = rawText
        self.imageFilePaths = imageFilePaths
        self.ocrText = ocrText
        self.discoveredAt = discoveredAt
        self.updatedAt = updatedAt ?? discoveredAt
        self.hlcTimestamp = hlcTimestamp
        self.isDeleted = isDeleted
        self.deletedAt = deletedAt
        self.mergedIntoID = mergedIntoID
        self.userEdited = userEdited
        self.associatedSources = associatedSources
        self.ruleSpec = ruleSpec
        self.enrollmentCompleted = enrollmentCompleted
    }

    /// Returns the persisted structured `OfferRuleSpec` AST when present, or compiles it deterministically on demand.
    public var effectiveRuleSpec: OfferRuleSpec {
        ruleSpec ?? OfferConditionCompiler.compile(from: self, receivedAt: discoveredAt)
    }

    public static let staleUndatedAgeDays: TimeInterval = 30
    public static let staleUndatedRecurringAgeDays: TimeInterval = 45

    public var campaignLifecycle: CampaignLifecycle? {
        if case .campaign(let c) = lifecycle { return c }
        return nil
    }

    public var rewardLifecycle: RewardLifecycle? {
        if case .reward(let r) = lifecycle { return r }
        return nil
    }

    public var isDone: Bool {
        lifecycle.isTerminalDone
    }

    public var isIgnored: Bool {
        lifecycle.isIgnored
    }

    public var isActionable: Bool {
        lifecycle.isActionable
    }

    public var sourceChannelKind: SourceChannelKind {
        SourceChannelKind.resolve(sourceKind: sourceKind, sourceMessageID: sourceMessageID)
    }

    public var displaySenderLabel: String {
        let trimmed = sender.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? sourceChannelKind.displayName : trimmed
    }

    public var isRegionalScope: Bool {
        regionScope != RegionExtractor.nationalScope
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        offerKind = try c.decode(OfferKind.self, forKey: .offerKind)
        campaign = try c.decodeIfPresent(CampaignDetails.self, forKey: .campaign)
        issuerName = try c.decode(String.self, forKey: .issuerName)
        domain = try c.decode(DealDomain.self, forKey: .domain)
        title = try c.decode(String.self, forKey: .title)
        benefitSummary = try c.decode(String.self, forKey: .benefitSummary)
        regionScope = RegionExtractor.normalize(try c.decodeIfPresent(String.self, forKey: .regionScope))
        conditions = try c.decode([String].self, forKey: .conditions)
        startTime = try c.decodeIfPresent(Date.self, forKey: .startTime)
        expireTime = try c.decodeIfPresent(Date.self, forKey: .expireTime)
        rawTimeText = try c.decode(String.self, forKey: .rawTimeText)
        actionEntries = try c.decode([ActionEntry].self, forKey: .actionEntries)
        confidence = try c.decode(Double.self, forKey: .confidence)
        needsReview = try c.decode(Bool.self, forKey: .needsReview)
        aiReason = try c.decode(String.self, forKey: .aiReason)
        lifecycle = try c.decode(DealLifecycle.self, forKey: .lifecycle)
        lifecycleChangedAt = try c.decodeIfPresent(Date.self, forKey: .lifecycleChangedAt)
        restoreEpoch = try c.decode(Int.self, forKey: .restoreEpoch)
        isRead = try c.decode(Bool.self, forKey: .isRead)
        sourceKind = try c.decode(SourceKind.self, forKey: .sourceKind)
        sender = try c.decode(String.self, forKey: .sender)
        sourceMessageID = try c.decodeIfPresent(String.self, forKey: .sourceMessageID)
        contentHash = try c.decode(String.self, forKey: .contentHash)
        rawText = try c.decode(String.self, forKey: .rawText)
        imageFilePaths = try c.decode([String].self, forKey: .imageFilePaths)
        ocrText = try c.decode(String.self, forKey: .ocrText)
        discoveredAt = try c.decode(Date.self, forKey: .discoveredAt)
        updatedAt = try c.decode(Date.self, forKey: .updatedAt)
        hlcTimestamp = try c.decodeIfPresent(String.self, forKey: .hlcTimestamp)
        isDeleted = try c.decode(Bool.self, forKey: .isDeleted)
        deletedAt = try c.decodeIfPresent(Date.self, forKey: .deletedAt)
        mergedIntoID = try c.decodeIfPresent(UUID.self, forKey: .mergedIntoID)
        userEdited = try c.decode(Bool.self, forKey: .userEdited)
        associatedSources = try c.decode([AssociatedSource].self, forKey: .associatedSources)
        ruleSpec = try c.decodeIfPresent(OfferRuleSpec.self, forKey: .ruleSpec)
        enrollmentCompleted = try c.decodeIfPresent(Bool.self, forKey: .enrollmentCompleted) ?? false
    }

    /// Pure derived expiration predicate matching SQLite `WHERE` queries identically.
    /// Expiration is never persisted in `lifecycle`.
    public func isEffectivelyExpired(now: Date = Date()) -> Bool {
        guard lifecycle.isActionable else { return false }
        return isExpiredOrStale(now: now)
    }

    public func isActiveCampaign(now: Date = Date()) -> Bool {
        offerKind == .campaign && lifecycle.isActionable && !isEffectivelyExpired(now: now)
    }

    public func isPendingReward(now: Date = Date()) -> Bool {
        offerKind == .reward && lifecycle.isActionable && !isEffectivelyExpired(now: now)
    }

    public var isActiveCampaign: Bool {
        isActiveCampaign(now: Date())
    }

    public var isPendingReward: Bool {
        isPendingReward(now: Date())
    }

    public var campaignProgressFraction: Double {
        campaign?.progressFraction(lifecycle: campaignLifecycle) ?? 0
    }

    public var campaignProgressSummaryText: String {
        campaign?.progressSummaryText(lifecycle: campaignLifecycle, domain: domain) ?? ""
    }

    public func isExpiredOrStale(now: Date = Date()) -> Bool {
        if let expireTime {
            return expireTime < now
        }
        // User-tracked recurring campaigns stay alive across cycles; untouched historical undated ones expire after 45 days.
        if offerKind == .campaign, let recurrence = campaign?.recurrence, recurrence != .oneTime {
            if userEdited {
                return false
            }
            return now.timeIntervalSince(discoveredAt) > Self.staleUndatedRecurringAgeDays * 86_400
        }
        if !userEdited && now.timeIntervalSince(discoveredAt) > Self.staleUndatedAgeDays * 86_400 {
            return true
        }
        return false
    }

    public func expiryUrgency(now: Date = Date()) -> ExpiryUrgency {
        if isEffectivelyExpired(now: now) {
            return .expired
        }
        guard let expireTime else {
            return .unknown
        }
        if expireTime < now {
            return .expired
        }
        let calendar = Calendar.current
        if calendar.isDate(expireTime, inSameDayAs: now) {
            return .today
        }
        let hours = expireTime.timeIntervalSince(now) / 3600
        if hours <= 72 {
            return .soon(days: max(1, Int(ceil(hours / 24))))
        }
        return .upcoming(expireTime)
    }

    public func isExpiringWithin48Hours(now: Date = Date()) -> Bool {
        guard lifecycle.isActionable, !isEffectivelyExpired(now: now), let expireTime else { return false }
        let delta = expireTime.timeIntervalSince(now)
        return delta > 0 && delta <= 48 * 3600
    }
}

public struct DynamicIssuerTab: Identifiable, Hashable, Sendable {
    public let domain: DealDomain
    public let name: String
    public let activeCount: Int
    public let totalCount: Int

    public init(domain: DealDomain, name: String, activeCount: Int, totalCount: Int) {
        self.domain = domain
        self.name = name
        self.activeCount = activeCount
        self.totalCount = totalCount
    }

    public var id: String { "\(domain.rawValue)::\(name)" }
}

public enum ScanOutcome: String, Codable, CaseIterable, Identifiable, Sendable {
    case archived
    case notDeal
    case failed

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .archived: "已收录"
        case .notDeal: "判定非优惠"
        case .failed: "识别失败"
        }
    }
}

public struct ScanLogEntry: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var timestamp: Date
    public var messageDate: Date?
    public var sourceKind: SourceKind
    public var sender: String
    public var sourceMessageID: String?
    public var contentHash: String
    public var snippet: String
    public var rawText: String
    public var imageFilePaths: [String]
    public var outcome: ScanOutcome
    public var aiReason: String
    public var errorMessage: String?
    public var providerName: String
    public var linkedDealID: UUID?
    public var stateAction: OfferDecisionActionKind?
    public var routingTier: RoutingTier?
    public var validationTrace: [RuleAuditEvent]

    public var effectiveMessageDate: Date {
        messageDate ?? timestamp
    }

    public var sourceChannelKind: SourceChannelKind {
        SourceChannelKind.resolve(sourceKind: sourceKind, sourceMessageID: sourceMessageID)
    }

    public var displaySenderLabel: String {
        let trimmed = sender.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? sourceChannelKind.displayName : trimmed
    }

    /// Mirrors `DealRepository.loadScanLogs` SQL filtering so live in-memory list insertions
    /// never inject rows from another channel, outcome, sender, or search query into the visible tab.
    public func matchesFilter(
        channel: ScanLogChannelFilter,
        outcome: ScanOutcome?,
        sender senderFilter: String?,
        searchQuery: String
    ) -> Bool {
        guard channel.matches(sourceKind) else { return false }
        if let outcome, self.outcome != outcome { return false }
        if let senderFilter = senderFilter?.trimmingCharacters(in: .whitespacesAndNewlines), !senderFilter.isEmpty {
            guard self.sender == senderFilter else { return false }
        }
        let trimmedSearch = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedSearch.isEmpty {
            let fields = [sender, snippet, rawText, aiReason, errorMessage ?? ""]
            guard fields.contains(where: { $0.localizedCaseInsensitiveContains(trimmedSearch) }) else {
                return false
            }
        }
        return true
    }

    public init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        messageDate: Date? = nil,
        sourceKind: SourceKind,
        sender: String,
        sourceMessageID: String? = nil,
        contentHash: String = "",
        snippet: String,
        rawText: String,
        imageFilePaths: [String] = [],
        outcome: ScanOutcome,
        aiReason: String = "",
        errorMessage: String? = nil,
        providerName: String = "",
        linkedDealID: UUID? = nil,
        stateAction: OfferDecisionActionKind? = nil,
        routingTier: RoutingTier? = nil,
        validationTrace: [RuleAuditEvent] = []
    ) {
        self.id = id
        self.timestamp = timestamp
        self.messageDate = messageDate
        self.sourceKind = sourceKind
        self.sender = sender
        self.sourceMessageID = sourceMessageID
        self.contentHash = contentHash
        self.snippet = snippet
        self.rawText = rawText
        self.imageFilePaths = imageFilePaths
        self.outcome = outcome
        self.aiReason = aiReason
        self.errorMessage = errorMessage
        self.providerName = providerName
        self.linkedDealID = linkedDealID
        self.stateAction = stateAction
        self.routingTier = routingTier
        self.validationTrace = validationTrace
    }
}

public enum SidebarDestination: Hashable, Sendable {
    case pendingRewards
    case activeCampaigns
    case expiringSoon
    case completed
    case allDeals
    case mileage
    case issuer(domain: DealDomain, name: String)
    case failedLogs
    case scanLog
    case expired

    public var title: String {
        switch self {
        case .pendingRewards: "待领奖励"
        case .activeCampaigns: "进行中活动"
        case .expiringSoon: "即将过期"
        case .completed: "已完成 / 已使用"
        case .allDeals: "全部优惠"
        case .mileage: "航司里程"
        case .issuer(_, let name): name
        case .failedLogs: "识别失败"
        case .scanLog: "扫描记录"
        case .expired: "已过期"
        }
    }
}

public enum DealSortOrder: String, CaseIterable, Identifiable, Sendable {
    case newest
    case expiringSoon

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .newest: "最新发现优先"
        case .expiringSoon: "即将过期优先"
        }
    }
}

public enum AIEngineMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case appleOnDevice
    case applePCC
    case cloudAPI

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .appleOnDevice: "本机 Apple AI"
        case .applePCC: "Apple 私有云计算"
        case .cloudAPI: "自定义云端 AI API"
        }
    }
}

public enum CloudAPIProvider: String, Codable, CaseIterable, Identifiable, Sendable {
    case openAICompatible
    case anthropic
    case gemini

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .openAICompatible: "OpenAI 兼容接口"
        case .anthropic: "Anthropic (Claude)"
        case .gemini: "Google Gemini"
        }
    }

    public var defaultBaseURL: String {
        switch self {
        case .openAICompatible: "https://api.openai.com/v1"
        case .anthropic: "https://api.anthropic.com"
        case .gemini: "https://generativelanguage.googleapis.com"
        }
    }

    public var defaultModel: String {
        switch self {
        case .openAICompatible: "gpt-4.1-mini"
        case .anthropic: "claude-haiku-5-5"
        case .gemini: "gemini-2.5-flash"
        }
    }
}

public enum ExpiryReminderLeadTime: Int, Codable, CaseIterable, Identifiable, Sendable {
    case off = 0
    case threeHours = 3
    case twentyFourHours = 24

    public var id: Int { rawValue }

    public var displayName: String {
        switch self {
        case .off: "关闭"
        case .threeHours: "提前 3 小时"
        case .twentyFourHours: "提前 24 小时"
        }
    }
}

public enum CloudVisionStrategy: String, Codable, CaseIterable, Identifiable, Sendable {
    case sendImagesAndOCR = "send_images_and_ocr"
    case ocrTextOnlyToCloud = "ocr_text_only_to_cloud"
    case routeImagesToLocalAI = "route_images_to_local_ai"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .sendImagesAndOCR: "发送原图 + 本地 OCR（支持视觉的上游）"
        case .ocrTextOnlyToCloud: "本地 Vision OCR/二维码 → 纯文本发上游（推荐纯文本 4090）"
        case .routeImagesToLocalAI: "含图消息改走本机 Apple AI"
        }
    }
}

/// Controls Stage-2 thinking behavior for local/LAN OpenAI-compatible models (e.g. oMLX).
/// Stage-1 Triage and lightweight routing always stay locked at `off + strict json_schema` for throughput.
public enum LocalExtractionThinkingMode: String, Codable, CaseIterable, Identifiable, Sendable {
    /// Always disable thinking across all stages (`off + strict json_schema`, fastest).
    case off
    /// Keep Stage-1 Triage at `off + strict json_schema`, and enable benchmark-optimal Stage-2 thinking
    /// (`low` for Qwen4, `thinking_budget=1024` for Qwen3.5/Qwen3) with automatic fallback to `off + strict json_schema`
    /// on any JSON parse/decode failure.
    case auto

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .off: "关闭（最快 · 严格 JSON）"
        case .auto: "智能分阶段（初筛关闭 · 抽取轻思考）"
        }
    }
}

public struct AppSettings: Codable, Equatable, Sendable {
    public var messagesMonitoringEnabled: Bool = true
    public var launchAtLogin: Bool = false
    public var aiEngineMode: AIEngineMode = .appleOnDevice
    public var cloudProvider: CloudAPIProvider = .openAICompatible
    public var cloudBaseURL: String = CloudAPIProvider.openAICompatible.defaultBaseURL
    public var cloudModel: String = CloudAPIProvider.openAICompatible.defaultModel
    public var cloudConcurrency: Int = 8
    public var cloudBatchSize: Int = 16
    /// Controls how image-bearing messages are handled when `aiEngineMode == .cloudAPI`.
    public var cloudVisionStrategy: CloudVisionStrategy = .sendImagesAndOCR
    public var cloudPrivacyAcknowledged: Bool = false
    public var enabledDomains: Set<DealDomain> = Set(DealDomain.allCases)
    public var userPreferencePrompt: String = ""
    public var excludedKeywords: [String] = []
    public var notifyNewDeals: Bool = true
    public var expiryReminderLeadTime: ExpiryReminderLeadTime = .twentyFourHours
    public var cloudKitSyncEnabled: Bool = false
    /// Enables NAS / self-hosted WebDAV incremental sync (with optional local AES-256-GCM E2EE).
    public var webDAVSyncEnabled: Bool = false
    public var webDAVBaseURL: String = ""
    public var webDAVUsername: String = ""
    public var hasCompletedOnboarding: Bool = false
    /// Periodically refreshes airline mileage accounts that have a saved local Keychain API credential.
    public var mileageAutoRefreshEnabled: Bool = true
    /// Minimum hours between automatic scheduled direct API refreshes per airline (clamped to 1...48).
    public var mileageAutoRefreshIntervalHours: Int = 6
    /// Global mode for strictly local SMS transaction auto-progress matching (`pendingConfirm` vs `autoApply`).
    public var transactionAutoProgressMode: AutoProgressMode = .pendingConfirm
    /// When `aiEngineMode == .cloudAPI` and on-device Apple AI is available, runs Tier-1 Apple 3B first
    /// and escalates only gray-confidence (`0.35..<0.82`), `needsReview`, or multi-region posters to Tier 2.
    public var enableCascadeRouting: Bool = false
    /// Stage-split thinking mode for local/LAN OpenAI-compatible models (Stage-1 always stays `off`).
    public var localExtractionThinkingMode: LocalExtractionThinkingMode = .off

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        messagesMonitoringEnabled = try c.decodeIfPresent(Bool.self, forKey: .messagesMonitoringEnabled) ?? true
        launchAtLogin = try c.decodeIfPresent(Bool.self, forKey: .launchAtLogin) ?? false
        aiEngineMode = try c.decodeIfPresent(AIEngineMode.self, forKey: .aiEngineMode) ?? .appleOnDevice
        cloudProvider = try c.decodeIfPresent(CloudAPIProvider.self, forKey: .cloudProvider) ?? .openAICompatible
        cloudBaseURL = try c.decodeIfPresent(String.self, forKey: .cloudBaseURL) ?? CloudAPIProvider.openAICompatible.defaultBaseURL
        cloudModel = try c.decodeIfPresent(String.self, forKey: .cloudModel) ?? CloudAPIProvider.openAICompatible.defaultModel
        cloudConcurrency = try c.decodeIfPresent(Int.self, forKey: .cloudConcurrency) ?? 8
        cloudBatchSize = try c.decodeIfPresent(Int.self, forKey: .cloudBatchSize) ?? 16
        cloudVisionStrategy = try c.decodeIfPresent(CloudVisionStrategy.self, forKey: .cloudVisionStrategy) ?? .sendImagesAndOCR
        cloudPrivacyAcknowledged = try c.decodeIfPresent(Bool.self, forKey: .cloudPrivacyAcknowledged) ?? false
        enabledDomains = try c.decodeIfPresent(Set<DealDomain>.self, forKey: .enabledDomains) ?? Set(DealDomain.allCases)
        userPreferencePrompt = try c.decodeIfPresent(String.self, forKey: .userPreferencePrompt) ?? ""
        excludedKeywords = try c.decodeIfPresent([String].self, forKey: .excludedKeywords) ?? []
        notifyNewDeals = try c.decodeIfPresent(Bool.self, forKey: .notifyNewDeals) ?? true
        expiryReminderLeadTime = try c.decodeIfPresent(ExpiryReminderLeadTime.self, forKey: .expiryReminderLeadTime) ?? .twentyFourHours
        cloudKitSyncEnabled = try c.decodeIfPresent(Bool.self, forKey: .cloudKitSyncEnabled) ?? false
        webDAVSyncEnabled = try c.decodeIfPresent(Bool.self, forKey: .webDAVSyncEnabled) ?? false
        webDAVBaseURL = try c.decodeIfPresent(String.self, forKey: .webDAVBaseURL) ?? ""
        webDAVUsername = try c.decodeIfPresent(String.self, forKey: .webDAVUsername) ?? ""
        hasCompletedOnboarding = try c.decodeIfPresent(Bool.self, forKey: .hasCompletedOnboarding) ?? false
        mileageAutoRefreshEnabled = try c.decodeIfPresent(Bool.self, forKey: .mileageAutoRefreshEnabled) ?? true
        mileageAutoRefreshIntervalHours = try c.decodeIfPresent(Int.self, forKey: .mileageAutoRefreshIntervalHours) ?? 6
        transactionAutoProgressMode = try c.decodeIfPresent(AutoProgressMode.self, forKey: .transactionAutoProgressMode) ?? .pendingConfirm
        enableCascadeRouting = try c.decodeIfPresent(Bool.self, forKey: .enableCascadeRouting) ?? false
        localExtractionThinkingMode = try c.decodeIfPresent(LocalExtractionThinkingMode.self, forKey: .localExtractionThinkingMode) ?? .off
    }

    /// Resolves the effective Stage-2 thinking configuration for local/LAN OpenAI-compatible inference.
    /// Explicit CLI/test overrides win when enabled; otherwise `.auto` maps Qwen4 -> `low` and Qwen3/3.5 -> `budget 1024`.
    public func resolvedStage2ThinkingConfig(override: AIThinkingConfig = .disabled) -> AIThinkingConfig {
        if override.isThinkingEnabled {
            return override
        }
        guard localExtractionThinkingMode == .auto,
              cloudProvider == .openAICompatible,
              isLocalOrLANEndpoint else {
            return .disabled
        }
        let lower = cloudModel.lowercased()
        if lower.contains("qwen4") {
            return AIThinkingConfig(reasoningEffort: "low")
        }
        if lower.contains("qwen3") {
            return AIThinkingConfig(thinkingBudget: 1024)
        }
        return .disabled
    }

    public var clampedMileageAutoRefreshIntervalHours: Int {
        min(48, max(1, mileageAutoRefreshIntervalHours))
    }

    public var clampedCloudConcurrency: Int {
        min(32, max(1, cloudConcurrency))
    }

    public var clampedCloudBatchSize: Int {
        min(24, max(1, cloudBatchSize))
    }

    public var cloudBatchMaxChars: Int {
        max(1200, clampedCloudBatchSize * 280)
    }

    public var isLocalOrLANEndpoint: Bool {
        Self.isLocalOrLANURL(cloudBaseURL)
    }

    public static func isLocalOrLANURL(_ rawURL: String) -> Bool {
        guard let host = URL(string: rawURL.trimmingCharacters(in: .whitespacesAndNewlines))?.host?.lowercased() else {
            return false
        }
        if host == "localhost" || host == "127.0.0.1" || host == "::1" || host.hasSuffix(".local") {
            return true
        }
        if host.hasPrefix("10.") || host.hasPrefix("192.168.") {
            return true
        }
        if host.hasPrefix("172.") {
            let parts = host.split(separator: ".")
            if parts.count >= 2, let second = Int(parts[1]), (16...31).contains(second) {
                return true
            }
        }
        return false
    }
}

public enum RescanTimeRange: String, CaseIterable, Identifiable, Sendable {
    case last24Hours
    case last7Days
    case last30Days
    case last90Days
    case last1Year
    case allTime
    case custom

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .last24Hours: "24 小时"
        case .last7Days: "7 天"
        case .last30Days: "30 天"
        case .last90Days: "90 天"
        case .last1Year: "1 年"
        case .allTime: "全部"
        case .custom: "自定义"
        }
    }
}

public enum RescanMode: String, CaseIterable, Identifiable, Sendable {
    case unscannedAndFailed
    case includeNotDeals
    case full

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .unscannedAndFailed: "仅未扫描与失败项"
        case .includeNotDeals: "含此前判定非优惠项"
        case .full: "全量重新分析"
        }
    }

    public var subtitle: String {
        switch self {
        case .unscannedAndFailed: "速度最快，跳过已处理消息"
        case .includeNotDeals: "适合调整关注范围后找回漏判优惠"
        case .full: "保留你手动标记的进度、已使用状态和编辑内容"
        }
    }
}

public struct ScanProgress: Equatable, Sendable {
    public var total: Int
    public var completed: Int
    public var newlyFound: Int
    public var isPaused: Bool
    public var statusLabel: String

    public init(total: Int, completed: Int = 0, newlyFound: Int = 0, isPaused: Bool = false, statusLabel: String = "正在扫描") {
        self.total = total
        self.completed = completed
        self.newlyFound = newlyFound
        self.isPaused = isPaused
        self.statusLabel = statusLabel
    }

    public var fraction: Double {
        guard total > 0 else { return 0 }
        return min(1.0, Double(completed) / Double(total))
    }
}
