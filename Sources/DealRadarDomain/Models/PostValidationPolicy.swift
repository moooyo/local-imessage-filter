import Foundation

/// Categorizes ablatable post-LLM heuristic rule groups inside `OfferValidationPipeline.finalizeResult`.
///
/// Hard safety & privacy invariants (pure-transaction privacy guard, verbatim URL/code verification,
/// placeholder URL removal, anonymous/phishing/ungrounded issuer blocking, and user domain scope)
/// are intentionally NOT part of this enum and remain permanently enabled under every policy.
public enum PostValidationRuleGroup: String, Codable, CaseIterable, Hashable, Sendable {
    // Semantic rejection patches
    case routinePointsBurnReject = "routine_points_burn_reject"
    case grayMarketSocialSpamReject = "gray_market_social_spam_reject"
    case retailPaymentAttributionReject = "retail_payment_attribution_reject"
    case personalCreditedBragReject = "personal_credited_brag_reject"

    // Issuer grounding & attribution patches
    case issuerCanonicalOverride = "issuer_canonical_override"
    case paymentToBankPromotion = "payment_to_bank_promotion"
    case coBrandCardNetworkToBank = "cobrand_card_network_to_bank"

    // Action, deadline & offerKind/campaign field patches
    case verbatimActionBackfill = "verbatim_action_backfill"
    case explicitDeadlineAndRollover = "explicit_deadline_and_rollover"
    case completionNoticeCueGuard = "completion_notice_cue_guard"
    case offerKindNormalization = "offer_kind_normalization"
    case campaignFieldBackfill = "campaign_field_backfill"

    public enum Category: String, Codable, Sendable {
        case semanticReject = "semantic_reject"
        case issuerAttribution = "issuer_attribution"
        case fieldCorrection = "field_correction"
    }

    public var category: Category {
        switch self {
        case .routinePointsBurnReject, .grayMarketSocialSpamReject,
             .retailPaymentAttributionReject, .personalCreditedBragReject:
            return .semanticReject
        case .issuerCanonicalOverride, .paymentToBankPromotion, .coBrandCardNetworkToBank:
            return .issuerAttribution
        case .verbatimActionBackfill, .explicitDeadlineAndRollover, .completionNoticeCueGuard,
             .offerKindNormalization, .campaignFieldBackfill:
            return .fieldCorrection
        }
    }

    public var summary: String {
        switch self {
        case .routinePointsBurnReject:
            return "Reject routine points-for-cash offset & ordinary mall points exchange"
        case .grayMarketSocialSpamReject:
            return "Reject gray-market cashout/scalper ads and social-boost spam"
        case .retailPaymentAttributionReject:
            return "Reject retail/pharmacy/delivery promos misfiled under payment channels"
        case .personalCreditedBragReject:
            return "Reject personal 'already credited/claimed' brag posts"
        case .issuerCanonicalOverride:
            return "Override/recover canonical issuer from sender shortcodes, official URLs, and text cues"
        case .paymentToBankPromotion:
            return "Promote bank-funded payment-channel offers to funding bank and normalize AlipayHK"
        case .coBrandCardNetworkToBank:
            return "Promote single-bank co-branded card offers from card network to issuing bank"
        case .verbatimActionBackfill:
            return "Backfill verbatim source URLs and explicit passphrases omitted by LLM"
        case .explicitDeadlineAndRollover:
            return "Override expireTime with deterministic deadline cues and Q1 cross-year rollover"
        case .completionNoticeCueGuard:
            return "Require explicit completion cue before honoring model isCompletionNotice=true"
        case .offerKindNormalization:
            return "Normalize campaign<->reward offerKind via deterministic policy cues"
        case .campaignFieldBackfill:
            return "Backfill/override campaign tiers, targetValue, recurrence, unit, and payout timing"
        }
    }
}

/// Ordered stages inside `OfferValidationPipeline`.
public enum OfferValidationStage: String, Codable, CaseIterable, Sendable {
    case issuerAttribution = "issuer_attribution"
    case safetyAndSemanticGate = "safety_and_semantic_gate"
    case actionVerification = "action_verification"
    case temporalGrounding = "temporal_grounding"
    case offerKindAndCampaign = "offer_kind_and_campaign"
}

/// Structured audit entry emitted whenever a deterministic validation rule rejects an offer
/// or overrides/backfills an LLM-predicted field.
public struct RuleAuditEvent: Codable, Equatable, Sendable {
    public enum Action: String, Codable, Sendable {
        case rejected
        case overrodeField = "overrode_field"
        case backfilled
        case droppedUnverified = "dropped_unverified"
    }

    public let ruleID: String
    public let stage: OfferValidationStage
    public let action: Action
    public let field: String
    public let before: String
    public let after: String
    public let note: String

    public init(
        ruleID: String,
        stage: OfferValidationStage,
        action: Action,
        field: String,
        before: String = "",
        after: String = "",
        note: String = ""
    ) {
        self.ruleID = ruleID
        self.stage = stage
        self.action = action
        self.field = field
        self.before = before
        self.after = after
        self.note = note
    }
}

/// Toggleable policy controlling which heuristic post-validation rule groups execute inside `OfferValidationPipeline`.
public struct PostValidationPolicy: Codable, Equatable, Sendable {
    public var disabledRules: Set<PostValidationRuleGroup>

    public init(disabledRules: Set<PostValidationRuleGroup> = []) {
        self.disabledRules = disabledRules
    }

    /// Full rule set (all 12 heuristic rule groups + all hard safety invariants enabled).
    public static let allEnabled = PostValidationPolicy(disabledRules: [])

    /// Hard safety & privacy invariants only — all 12 heuristic rule groups disabled.
    public static let bareMinimum = PostValidationPolicy(disabledRules: Set(PostValidationRuleGroup.allCases))

    /// Three-model ablation-verified redundant semantic-rejection heuristic groups
    /// (0 impact across 121 golden + holdout cases on 3B, 4B, and 35B; already covered by OfferPolicySpec).
    public static let redundantRules: Set<PostValidationRuleGroup> = [
        .retailPaymentAttributionReject,
        .personalCreditedBragReject
    ]

    /// Three-model ablation-verified edge-3B-only heuristic groups (needed by Apple 3B, 0 impact on 4B & 35B).
    /// Note: `verbatimActionBackfill` and `completionNoticeCueGuard` stay universal because both are
    /// zero-false-positive deterministic invariants verified against explicit source text cues.
    public static let edge3BOnlyRules: Set<PostValidationRuleGroup> = [
        .routinePointsBurnReject
    ]

    /// Recommended production policy for Apple On-Device 3B:
    /// enables the 6 universal rules + 3 edge-3B rules, while skipping the 3 proven-redundant heuristics.
    public static let edge3BRecommended = PostValidationPolicy(disabledRules: redundantRules)

    /// Recommended production policy for Cloud / local Qwen 4B+ models:
    /// enables only the 6 universal rules + hard safety invariants, skipping edge-3B-only & redundant patches.
    public static let cloudRecommended = PostValidationPolicy(disabledRules: redundantRules.union(edge3BOnlyRules))

    /// Selects the ablation-verified policy tier for a given inference engine mode.
    public static func forEngineMode(_ mode: AIEngineMode) -> PostValidationPolicy {
        switch mode {
        case .appleOnDevice:
            return .edge3BRecommended
        case .applePCC, .cloudAPI:
            return .cloudRecommended
        }
    }

    /// Leave-one-out policy with a single heuristic rule group disabled.
    public static func disabling(_ group: PostValidationRuleGroup) -> PostValidationPolicy {
        PostValidationPolicy(disabledRules: [group])
    }

    public func isEnabled(_ group: PostValidationRuleGroup) -> Bool {
        !disabledRules.contains(group)
    }
}

/// Serializable pre-`finalizeResult` snapshot of raw LLM extraction output + deterministic inputs,
/// enabling zero-variance, sub-millisecond offline rule ablation without re-invoking any model.
public struct RawExtractionSnapshot: Codable, Equatable, Sendable {
    public let wasShortCircuitedAsPureTransaction: Bool
    public let isDeal: Bool
    public let offerKindRaw: String
    public let recurrenceRaw: String
    public let recurrenceNote: String
    public let progressUnitRaw: String
    public let targetValue: Double
    public let tiersSummary: [String]
    public let rewardDescription: String
    public let payoutTiming: String
    public let isCompletionNotice: Bool
    public let completedCampaignHint: String
    public let confidence: Double
    public let reason: String
    public let domainRaw: String
    public let issuerRaw: String
    public let title: String
    public let benefitSummary: String
    public let conditions: [String]
    public let startTimeRaw: String
    public let expireTimeRaw: String
    public let rawTimeText: String
    public let codes: [String]
    public let links: [String]
    public let participationGuide: String
    public let detectedQRCodes: [DetectedQRCode]
    public let sender: String
    public let text: String
    public let imageFilePaths: [String]
    public let receivedAt: Date
    public let sourceKind: SourceKind
    public let sourceMessageID: String?
    public let userHint: String?
    public let ocrText: String
    public let providerName: String

    public init(
        wasShortCircuitedAsPureTransaction: Bool = false,
        isDeal: Bool,
        offerKindRaw: String,
        recurrenceRaw: String,
        recurrenceNote: String,
        progressUnitRaw: String,
        targetValue: Double,
        tiersSummary: [String],
        rewardDescription: String,
        payoutTiming: String,
        isCompletionNotice: Bool,
        completedCampaignHint: String,
        confidence: Double,
        reason: String,
        domainRaw: String,
        issuerRaw: String,
        title: String,
        benefitSummary: String,
        conditions: [String],
        startTimeRaw: String,
        expireTimeRaw: String,
        rawTimeText: String,
        codes: [String],
        links: [String],
        participationGuide: String,
        detectedQRCodes: [DetectedQRCode],
        sender: String,
        text: String,
        imageFilePaths: [String],
        receivedAt: Date,
        sourceKind: SourceKind,
        sourceMessageID: String?,
        userHint: String?,
        ocrText: String,
        providerName: String
    ) {
        self.wasShortCircuitedAsPureTransaction = wasShortCircuitedAsPureTransaction
        self.isDeal = isDeal
        self.offerKindRaw = offerKindRaw
        self.recurrenceRaw = recurrenceRaw
        self.recurrenceNote = recurrenceNote
        self.progressUnitRaw = progressUnitRaw
        self.targetValue = targetValue
        self.tiersSummary = tiersSummary
        self.rewardDescription = rewardDescription
        self.payoutTiming = payoutTiming
        self.isCompletionNotice = isCompletionNotice
        self.completedCampaignHint = completedCampaignHint
        self.confidence = confidence
        self.reason = reason
        self.domainRaw = domainRaw
        self.issuerRaw = issuerRaw
        self.title = title
        self.benefitSummary = benefitSummary
        self.conditions = conditions
        self.startTimeRaw = startTimeRaw
        self.expireTimeRaw = expireTimeRaw
        self.rawTimeText = rawTimeText
        self.codes = codes
        self.links = links
        self.participationGuide = participationGuide
        self.detectedQRCodes = detectedQRCodes
        self.sender = sender
        self.text = text
        self.imageFilePaths = imageFilePaths
        self.receivedAt = receivedAt
        self.sourceKind = sourceKind
        self.sourceMessageID = sourceMessageID
        self.userHint = userHint
        self.ocrText = ocrText
        self.providerName = providerName
    }

    public func makeAnalysisInput() -> DealAnalysisInput {
        DealAnalysisInput(
            sender: sender,
            text: text,
            imageURLs: imageFilePaths.map { URL(fileURLWithPath: $0) },
            receivedAt: receivedAt,
            sourceKind: sourceKind,
            sourceMessageID: sourceMessageID,
            userHint: userHint
        )
    }

    public static func pureTransactionShortCircuit(input: DealAnalysisInput) -> RawExtractionSnapshot {
        RawExtractionSnapshot(
            wasShortCircuitedAsPureTransaction: true,
            isDeal: false,
            offerKindRaw: "reward",
            recurrenceRaw: "",
            recurrenceNote: "",
            progressUnitRaw: "",
            targetValue: 0,
            tiersSummary: [],
            rewardDescription: "",
            payoutTiming: "",
            isCompletionNotice: false,
            completedCampaignHint: "",
            confidence: 0.99,
            reason: "普通消费/交易变动提醒，无优惠或活动信息",
            domainRaw: "bank",
            issuerRaw: "",
            title: "",
            benefitSummary: "",
            conditions: [],
            startTimeRaw: "",
            expireTimeRaw: "",
            rawTimeText: "",
            codes: [],
            links: [],
            participationGuide: "",
            detectedQRCodes: [],
            sender: input.sender,
            text: input.text,
            imageFilePaths: input.imageURLs.map(\.path),
            receivedAt: input.receivedAt,
            sourceKind: input.sourceKind,
            sourceMessageID: input.sourceMessageID,
            userHint: input.userHint,
            ocrText: "",
            providerName: "Deterministic Transaction Guard"
        )
    }
}

/// Task-isolated recorder capturing the raw pre-validation snapshot during a single `OfferIntelligenceEngine.analyze` call.
public final class RawExtractionRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var _snapshot: RawExtractionSnapshot?

    public init() {}

    public func record(_ snapshot: RawExtractionSnapshot) {
        lock.lock()
        _snapshot = snapshot
        lock.unlock()
    }

    public var snapshot: RawExtractionSnapshot? {
        lock.lock()
        defer { lock.unlock() }
        return _snapshot
    }
}
