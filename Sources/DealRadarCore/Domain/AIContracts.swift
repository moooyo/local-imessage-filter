import Foundation

// MARK: - Pass 1 Discover Card (8 fields)

public struct DiscoverCard: Codable, Hashable, Sendable {
    public let issuer: String
    public let title: String
    public let benefit: String
    public let category: OfferCategory
    public let audience: AudienceScope
    public let cadence: String?
    public let deadline: String?
    public let path: String?

    public init(
        issuer: String,
        title: String,
        benefit: String,
        category: OfferCategory,
        audience: AudienceScope,
        cadence: String? = nil,
        deadline: String? = nil,
        path: String? = nil
    ) {
        self.issuer = issuer
        self.title = title
        self.benefit = benefit
        self.category = category
        self.audience = audience
        self.cadence = cadence
        self.deadline = deadline
        self.path = path
    }
}

// MARK: - Match Choice

public struct MatchChoice: Codable, Hashable, Sendable {
    public let match: String // "A", "B", ..., or "NONE"

    public init(match: String) {
        self.match = match
    }

    public var isNone: Bool {
        match.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() == "NONE"
    }
}

// MARK: - 18-Field FactRead Contract

public enum FactCategory: String, Codable, Hashable, CaseIterable, Sendable {
    case enrollment
    case achievement
    case progress
    case awardPromised = "award_promised"
    case claimUnlocked = "claim_unlocked"
    case awardDelivered = "award_delivered"
    case usage
    case balanceCheckpoint = "balance_checkpoint"
    case communityReport = "community_report"

    public var isPoolReceipt: Bool { self == .usage || self == .balanceCheckpoint }
}

public enum FactPolarity: String, Codable, Hashable, CaseIterable, Sendable {
    case confirmed
    case negatedOrFailed = "negated_or_failed"
    case expectedFuture = "expected_future"
    case attributedOther = "attributed_other"
}

public enum ProgressKind: String, Codable, Hashable, CaseIterable, Sendable {
    case total
    case delta
    case remainingGap = "remaining_gap"
    case achieved
}

public enum RewardKind: String, Codable, Hashable, CaseIterable, Sendable {
    case voucher
    case cashCredit = "cash_credit"
}

public struct FactReadItem: Codable, Hashable, Sendable {
    public let src: String
    public let category: FactCategory
    public let polarity: FactPolarity
    public let issuer: String
    public let campaignName: String?
    public let summary: String
    public let quantity: Int?
    public let amount: Double?
    public let unit: MeasureUnit?
    public let progressKind: ProgressKind?
    public let cutoffDate: String?
    public let credentialCode: String?
    public let expiresAt: String?
    public let period: String?
    public let cardLast4: String?
    public let rewardKind: RewardKind?
    public let payoutDeadline: String?
    /// Verbatim, action-specific excerpt within the cited block. Validated against the original before use.
    public let evidenceQuote: String?

    public init(
        src: String,
        category: FactCategory,
        polarity: FactPolarity,
        issuer: String,
        campaignName: String? = nil,
        summary: String,
        quantity: Int? = nil,
        amount: Double? = nil,
        unit: MeasureUnit? = nil,
        progressKind: ProgressKind? = nil,
        cutoffDate: String? = nil,
        credentialCode: String? = nil,
        expiresAt: String? = nil,
        period: String? = nil,
        cardLast4: String? = nil,
        rewardKind: RewardKind? = nil,
        payoutDeadline: String? = nil,
        evidenceQuote: String? = nil
    ) {
        self.src = src
        self.category = category
        self.polarity = polarity
        self.issuer = issuer
        self.campaignName = campaignName
        self.summary = summary
        self.quantity = quantity
        self.amount = amount
        self.unit = unit
        self.progressKind = progressKind
        self.cutoffDate = cutoffDate
        self.credentialCode = credentialCode
        self.expiresAt = expiresAt
        self.period = period
        self.cardLast4 = cardLast4
        self.rewardKind = rewardKind
        self.payoutDeadline = payoutDeadline
        self.evidenceQuote = evidenceQuote
    }
}

// MARK: - Visual Poster & LinkSafety Contracts

public struct PosterCodeAttribution: Codable, Hashable, Sendable {
    public let qrId: String
    public let purpose: QRPurpose
    public let ownerOffer: String
    public let isPrimaryAction: Bool

    public init(qrId: String, purpose: QRPurpose, ownerOffer: String, isPrimaryAction: Bool) {
        self.qrId = qrId
        self.purpose = purpose
        self.ownerOffer = ownerOffer
        self.isPrimaryAction = isPrimaryAction
    }
}

public struct LinkSafetyDecision: Codable, Hashable, Sendable {
    public let isOneTimeOrPersonal: Bool

    public init(isOneTimeOrPersonal: Bool) {
        self.isOneTimeOrPersonal = isOneTimeOrPersonal
    }
}
