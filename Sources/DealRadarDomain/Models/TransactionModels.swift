import Foundation

public enum CardKind: String, Codable, CaseIterable, Hashable, Sendable {
    case credit
    case debit
    case unknown

    public var displayName: String {
        switch self {
        case .credit: "信用卡"
        case .debit: "借记卡"
        case .unknown: "未知卡种"
        }
    }
}

public enum TransactionDirection: String, Codable, CaseIterable, Hashable, Sendable {
    case debit
    case refund
    case reversal

    public var isNegative: Bool {
        self != .debit
    }

    public var displayName: String {
        switch self {
        case .debit: "消费"
        case .refund: "退款"
        case .reversal: "冲正/撤销"
        }
    }
}

public enum PaymentChannel: String, Codable, CaseIterable, Hashable, Sendable {
    case wechatPay
    case alipay
    case unionPay
    case applePay
    case jdPay
    case meituanPay
    case douyinPay
    case pos
    case online
    case unknown

    public var displayName: String {
        switch self {
        case .wechatPay: "微信支付"
        case .alipay: "支付宝"
        case .unionPay: "云闪付"
        case .applePay: "Apple Pay"
        case .jdPay: "京东支付"
        case .meituanPay: "美团支付"
        case .douyinPay: "抖音支付"
        case .pos: "POS 刷卡"
        case .online: "线上支付"
        case .unknown: "其他渠道"
        }
    }

    /// Maps a payment channel to its canonical payment-platform issuer name in `IssuerRegistry`.
    public var canonicalPaymentIssuerName: String? {
        switch self {
        case .wechatPay: "微信支付"
        case .alipay: "支付宝"
        case .unionPay: "云闪付"
        case .applePay: "Apple Pay"
        case .jdPay: "京东支付"
        case .meituanPay: "美团支付"
        case .douyinPay: "抖音支付"
        case .pos, .online, .unknown: nil
        }
    }
}

public enum AutoProgressMode: String, Codable, CaseIterable, Hashable, Sendable {
    case pendingConfirm
    case autoApply

    public var displayName: String {
        switch self {
        case .pendingConfirm: "待确认入账"
        case .autoApply: "自动入账"
        }
    }
}

public enum TransactionExtractionMethod: String, Codable, CaseIterable, Hashable, Sendable {
    case deterministic
    case onDeviceLLM
    case manual
}

public enum TransactionMatchStatus: String, Codable, CaseIterable, Hashable, Sendable {
    case pendingConfirm
    case applied
    case rejected
    case reverted
    case superseded
}

public struct UserCard: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var issuerName: String
    public var cardLast4: String
    public var cardKind: CardKind
    public var network: String?
    public var productName: String
    public var isActive: Bool

    public init(
        id: UUID = UUID(),
        issuerName: String,
        cardLast4: String,
        cardKind: CardKind = .unknown,
        network: String? = nil,
        productName: String = "",
        isActive: Bool = true
    ) {
        self.id = id
        self.issuerName = issuerName
        self.cardLast4 = cardLast4
        self.cardKind = cardKind
        self.network = network
        self.productName = productName
        self.isActive = isActive
    }
}

public struct TransactionEvent: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var issuerName: String
    public var cardLast4: String?
    public var cardKind: CardKind
    public var transactionTime: Date
    public var amount: Double
    public var currency: String
    public var direction: TransactionDirection
    public var channel: PaymentChannel
    public var merchantName: String?
    public var sourceMessageID: String
    public var dedupHash: String
    public var sanitizedSnippet: String
    public var confidence: Double
    public var extractionMethod: TransactionExtractionMethod

    public init(
        id: UUID = UUID(),
        issuerName: String,
        cardLast4: String? = nil,
        cardKind: CardKind = .unknown,
        transactionTime: Date,
        amount: Double,
        currency: String = "CNY",
        direction: TransactionDirection = .debit,
        channel: PaymentChannel = .unknown,
        merchantName: String? = nil,
        sourceMessageID: String,
        dedupHash: String,
        sanitizedSnippet: String,
        confidence: Double = 0.95,
        extractionMethod: TransactionExtractionMethod = .deterministic
    ) {
        self.id = id
        self.issuerName = issuerName
        self.cardLast4 = cardLast4
        self.cardKind = cardKind
        self.transactionTime = transactionTime
        self.amount = amount
        self.currency = currency
        self.direction = direction
        self.channel = channel
        self.merchantName = merchantName
        self.sourceMessageID = sourceMessageID
        self.dedupHash = dedupHash
        self.sanitizedSnippet = sanitizedSnippet
        self.confidence = confidence
        self.extractionMethod = extractionMethod
    }
}

public struct CampaignAutoMatchRules: Codable, Hashable, Sendable {
    public var enabled: Bool
    public var autoApply: Bool
    public var requiresManualConfirm: Bool
    public var allowedCardLast4s: Set<String>
    public var allowedCardKinds: Set<CardKind>
    public var allowedNetworks: Set<String>
    public var allowedChannels: Set<PaymentChannel>
    /// Gregorian calendar weekdays (`1 = Sun, 2 = Mon, ..., 6 = Fri, 7 = Sat`). Empty means any day.
    public var allowedWeekdays: Set<Int>
    public var requiredCurrency: String?
    public var minSingleAmount: Double?
    public var maxSingleAmount: Double?
    public var excludedMerchantKeywords: [String]
    public var maxCountPerDay: Int?

    public init(
        enabled: Bool = true,
        autoApply: Bool = false,
        requiresManualConfirm: Bool = false,
        allowedCardLast4s: Set<String> = [],
        allowedCardKinds: Set<CardKind> = [],
        allowedNetworks: Set<String> = [],
        allowedChannels: Set<PaymentChannel> = [],
        allowedWeekdays: Set<Int> = [],
        requiredCurrency: String? = nil,
        minSingleAmount: Double? = nil,
        maxSingleAmount: Double? = nil,
        excludedMerchantKeywords: [String] = [],
        maxCountPerDay: Int? = nil
    ) {
        self.enabled = enabled
        self.autoApply = autoApply
        self.requiresManualConfirm = requiresManualConfirm
        self.allowedCardLast4s = allowedCardLast4s
        self.allowedCardKinds = allowedCardKinds
        self.allowedNetworks = allowedNetworks
        self.allowedChannels = allowedChannels
        self.allowedWeekdays = allowedWeekdays
        self.requiredCurrency = requiredCurrency
        self.minSingleAmount = minSingleAmount
        self.maxSingleAmount = maxSingleAmount
        self.excludedMerchantKeywords = excludedMerchantKeywords
        self.maxCountPerDay = maxCountPerDay
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        autoApply = try c.decodeIfPresent(Bool.self, forKey: .autoApply) ?? false
        requiresManualConfirm = try c.decodeIfPresent(Bool.self, forKey: .requiresManualConfirm) ?? false
        allowedCardLast4s = try c.decodeIfPresent(Set<String>.self, forKey: .allowedCardLast4s) ?? []
        allowedCardKinds = try c.decodeIfPresent(Set<CardKind>.self, forKey: .allowedCardKinds) ?? []
        allowedNetworks = try c.decodeIfPresent(Set<String>.self, forKey: .allowedNetworks) ?? []
        allowedChannels = try c.decodeIfPresent(Set<PaymentChannel>.self, forKey: .allowedChannels) ?? []
        allowedWeekdays = try c.decodeIfPresent(Set<Int>.self, forKey: .allowedWeekdays) ?? []
        requiredCurrency = try c.decodeIfPresent(String.self, forKey: .requiredCurrency)
        minSingleAmount = try c.decodeIfPresent(Double.self, forKey: .minSingleAmount)
        maxSingleAmount = try c.decodeIfPresent(Double.self, forKey: .maxSingleAmount)
        excludedMerchantKeywords = try c.decodeIfPresent([String].self, forKey: .excludedMerchantKeywords) ?? []
        maxCountPerDay = try c.decodeIfPresent(Int.self, forKey: .maxCountPerDay)
    }

    /// Concise human-readable tags describing the active transaction matching rules for UI badges.
    public var summaryTags: [String] {
        guard enabled else { return ["已关闭动账匹配"] }
        var tags: [String] = []
        if !allowedCardLast4s.isEmpty {
            let sorted = allowedCardLast4s.sorted().map { "*\($0)" }.joined(separator: "/")
            tags.append("卡 \(sorted)")
        }
        if !allowedCardKinds.isEmpty {
            tags.append(allowedCardKinds.map(\.displayName).sorted().joined(separator: "/"))
        }
        if !allowedChannels.isEmpty {
            tags.append(allowedChannels.map(\.displayName).sorted().joined(separator: "/"))
        }
        if !allowedWeekdays.isEmpty {
            let names = [1: "周日", 2: "周一", 3: "周二", 4: "周三", 5: "周四", 6: "周五", 7: "周六"]
            let label = allowedWeekdays.sorted().compactMap { names[$0] }.joined(separator: "/")
            if !label.isEmpty { tags.append(label) }
        }
        if let min = minSingleAmount, min > 0 {
            let fmt = min.truncatingRemainder(dividingBy: 1) == 0 ? String(format: "%.0f", min) : String(format: "%.2f", min)
            tags.append("单笔≥\(requiredCurrency == "USD" ? "$" : "¥")\(fmt)")
        }
        if let cap = maxCountPerDay, cap > 0 {
            tags.append("每日限\(cap)笔")
        }
        if requiresManualConfirm {
            tags.append("限指定商户·需确认")
        } else if autoApply {
            tags.append("自动入账")
        } else {
            tags.append("待确认入账")
        }
        return tags
    }
}

public struct TransactionMatchRecord: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var transactionID: UUID
    public var dealID: UUID
    public var periodKey: String
    public var deltaValue: Double
    public var unit: ProgressUnit
    public var status: TransactionMatchStatus
    public var matchedAt: Date
    public var reason: String
    public var transactionDedupHash: String?

    public init(
        id: UUID = UUID(),
        transactionID: UUID,
        dealID: UUID,
        periodKey: String,
        deltaValue: Double,
        unit: ProgressUnit,
        status: TransactionMatchStatus,
        matchedAt: Date = Date(),
        reason: String = "",
        transactionDedupHash: String? = nil
    ) {
        self.id = id
        self.transactionID = transactionID
        self.dealID = dealID
        self.periodKey = periodKey
        self.deltaValue = deltaValue
        self.unit = unit
        self.status = status
        self.matchedAt = matchedAt
        self.reason = reason
        self.transactionDedupHash = transactionDedupHash
    }
}

public struct TransactionMatchProposal: Identifiable, Hashable, Sendable {
    public var id: UUID
    public var transaction: TransactionEvent
    public var dealID: UUID
    public var periodKey: String
    public var deltaValue: Double
    public var unit: ProgressUnit
    public var recommendedStatus: TransactionMatchStatus
    public var resolvedCard: UserCard?
    public var reason: String

    public init(
        id: UUID = UUID(),
        transaction: TransactionEvent,
        dealID: UUID,
        periodKey: String,
        deltaValue: Double,
        unit: ProgressUnit,
        recommendedStatus: TransactionMatchStatus,
        resolvedCard: UserCard? = nil,
        reason: String
    ) {
        self.id = id
        self.transaction = transaction
        self.dealID = dealID
        self.periodKey = periodKey
        self.deltaValue = deltaValue
        self.unit = unit
        self.recommendedStatus = recommendedStatus
        self.resolvedCard = resolvedCard
        self.reason = reason
    }

    public func makeRecord(
        status: TransactionMatchStatus? = nil,
        matchedAt: Date? = nil
    ) -> TransactionMatchRecord {
        TransactionMatchRecord(
            id: id,
            transactionID: transaction.id,
            dealID: dealID,
            periodKey: periodKey,
            deltaValue: deltaValue,
            unit: unit,
            status: status ?? recommendedStatus,
            matchedAt: matchedAt ?? transaction.transactionTime,
            reason: reason,
            transactionDedupHash: transaction.dedupHash
        )
    }
}
