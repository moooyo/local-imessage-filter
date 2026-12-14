import Foundation

/// Short-alias (`D1`..`D4`) active-deal summary injected into the User Prompt tail so the LLM
/// operates as a stateful CRM over existing offers without ever hallucinating 36-char UUIDs.
public struct ActiveDealContextCard: Codable, Equatable, Hashable, Sendable {
    public let alias: String
    public let dealID: UUID
    public let issuerName: String
    public let domain: DealDomain
    public let offerKind: OfferKind
    public let title: String
    public let benefitSummary: String
    public let lifecycleSummary: String
    public let periodKey: String?
    public let progressUnit: ProgressUnit?
    public let currentValue: Double?
    public let targetValue: Double?
    public let expireDateISO: String?
    public let regionScope: String
    public let verifiedCodes: [String]
    public let verifiedLinks: [String]

    public init(
        alias: String,
        dealID: UUID,
        issuerName: String,
        domain: DealDomain,
        offerKind: OfferKind,
        title: String,
        benefitSummary: String = "",
        lifecycleSummary: String = "",
        periodKey: String? = nil,
        progressUnit: ProgressUnit? = nil,
        currentValue: Double? = nil,
        targetValue: Double? = nil,
        expireDateISO: String? = nil,
        regionScope: String = RegionExtractor.nationalScope,
        verifiedCodes: [String] = [],
        verifiedLinks: [String] = []
    ) {
        self.alias = alias
        self.dealID = dealID
        self.issuerName = issuerName
        self.domain = domain
        self.offerKind = offerKind
        self.title = title
        self.benefitSummary = benefitSummary
        self.lifecycleSummary = lifecycleSummary
        self.periodKey = periodKey
        self.progressUnit = progressUnit
        self.currentValue = currentValue
        self.targetValue = targetValue
        self.expireDateISO = expireDateISO
        self.regionScope = regionScope
        self.verifiedCodes = verifiedCodes
        self.verifiedLinks = verifiedLinks
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.alias = try c.decode(String.self, forKey: .alias)
        self.dealID = try c.decode(UUID.self, forKey: .dealID)
        self.issuerName = try c.decode(String.self, forKey: .issuerName)
        self.domain = try c.decode(DealDomain.self, forKey: .domain)
        self.offerKind = try c.decode(OfferKind.self, forKey: .offerKind)
        self.title = try c.decode(String.self, forKey: .title)
        self.benefitSummary = try c.decodeIfPresent(String.self, forKey: .benefitSummary) ?? ""
        self.lifecycleSummary = try c.decodeIfPresent(String.self, forKey: .lifecycleSummary) ?? ""
        self.periodKey = try c.decodeIfPresent(String.self, forKey: .periodKey)
        self.progressUnit = try c.decodeIfPresent(ProgressUnit.self, forKey: .progressUnit)
        self.currentValue = try c.decodeIfPresent(Double.self, forKey: .currentValue)
        self.targetValue = try c.decodeIfPresent(Double.self, forKey: .targetValue)
        self.expireDateISO = try c.decodeIfPresent(String.self, forKey: .expireDateISO)
        self.regionScope = try c.decodeIfPresent(String.self, forKey: .regionScope) ?? RegionExtractor.nationalScope
        self.verifiedCodes = try c.decodeIfPresent([String].self, forKey: .verifiedCodes) ?? []
        self.verifiedLinks = try c.decodeIfPresent([String].self, forKey: .verifiedLinks) ?? []
    }

    /// Builds a compact `ActiveDealContextCard` from a persisted `DealItem`.
    public init(alias: String, from deal: DealItem) {
        let dateFmt = DateFormatter()
        dateFmt.calendar = Calendar(identifier: .gregorian)
        dateFmt.locale = Locale(identifier: "en_US_POSIX")
        dateFmt.timeZone = TimeZone(identifier: "Asia/Shanghai") ?? .current
        dateFmt.dateFormat = "yyyy-MM-dd"

        let verifiedCodes = deal.actionEntries
            .filter { ($0.kind == .couponCode || $0.kind == .passphrase) && $0.verifiedInSource && !$0.value.isEmpty }
            .map(\.value)
        let verifiedLinks = deal.actionEntries
            .filter { ($0.kind == .link || $0.kind == .qrCode) && $0.verifiedInSource && !$0.value.isEmpty }
            .map(\.value)
        let lifecycleLabel: String = switch deal.lifecycle {
        case .reward(let r): r.displayName
        case .campaign(let c): c.displayName
        }

        self.init(
            alias: alias,
            dealID: deal.id,
            issuerName: deal.issuerName,
            domain: deal.domain,
            offerKind: deal.offerKind,
            title: deal.title,
            benefitSummary: deal.benefitSummary,
            lifecycleSummary: lifecycleLabel,
            periodKey: deal.campaign?.periodKey,
            progressUnit: deal.campaign?.progressUnit,
            currentValue: deal.campaign?.currentValue,
            targetValue: deal.campaign?.effectiveTarget,
            expireDateISO: deal.expireTime.map { dateFmt.string(from: $0) },
            regionScope: deal.regionScope,
            verifiedCodes: verifiedCodes,
            verifiedLinks: verifiedLinks
        )
    }

    /// Ultra-compact single-line prompt serialization (`<= 55` tokens per card, keeping 4 cards `<= 220` tokens).
    public var promptLine: String {
        let kindLabel = offerKind == .campaign ? "活动" : "权益"
        let statusPart = lifecycleSummary.isEmpty ? kindLabel : "\(kindLabel)·\(lifecycleSummary)"
        var parts: [String] = [alias, issuerName, statusPart, String(title.prefix(34))]
        if offerKind == .campaign, let unit = progressUnit, let target = targetValue, target > 0 {
            let cur = currentValue ?? 0
            parts.append("进度\(unit.format(cur))/\(unit.format(target))")
        } else if !benefitSummary.isEmpty {
            parts.append(String(benefitSummary.prefix(24)))
        }
        if regionScope != RegionExtractor.nationalScope && !regionScope.isEmpty {
            parts.append("地区\(regionScope)")
        }
        if let periodKey, !periodKey.isEmpty, periodKey != "once" {
            parts.append("周期\(periodKey)")
        }
        if let expireDateISO, !expireDateISO.isEmpty {
            parts.append("截止\(expireDateISO)")
        }
        if let firstCode = verifiedCodes.first, !firstCode.isEmpty {
            parts.append("码:\(firstCode)")
        }
        return parts.joined(separator: " | ")
    }
}

/// Structured incremental update merged into an existing active deal when `OfferDecision` is `.mergeInto`.
public struct OfferMergeDelta: Codable, Equatable, Sendable {
    public var updatedBenefitSummary: String?
    public var additionalConditions: [String]
    public var extendedExpireTime: Date?
    public var newActionEntries: [ActionEntry]
    public var note: String

    public init(
        updatedBenefitSummary: String? = nil,
        additionalConditions: [String] = [],
        extendedExpireTime: Date? = nil,
        newActionEntries: [ActionEntry] = [],
        note: String = ""
    ) {
        self.updatedBenefitSummary = updatedBenefitSummary
        self.additionalConditions = additionalConditions
        self.extendedExpireTime = extendedExpireTime
        self.newActionEntries = newActionEntries
        self.note = note
    }
}

/// Unified campaign progress update snapshot emitted by `.progressUpdate` (covering both bank progress SMS
/// and user-uploaded app screenshots).
public struct OfferProgressSnapshot: Codable, Equatable, Sendable {
    public var kind: ProgressEventKind
    public var currentValue: Double?
    public var signedDelta: Double?
    public var targetValue: Double?
    public var isCompleted: Bool
    public var summaryNote: String
    public var confidence: Double
    /// Set to `true` by `StateTransitionGuardStage` when confidence `< 0.72` so low-confidence
    /// progress updates never silently overwrite verified ledger values.
    public var requiresConfirmation: Bool

    public init(
        kind: ProgressEventKind = .checkpoint,
        currentValue: Double? = nil,
        signedDelta: Double? = nil,
        targetValue: Double? = nil,
        isCompleted: Bool = false,
        summaryNote: String = "",
        confidence: Double = 0.9,
        requiresConfirmation: Bool = false
    ) {
        self.kind = kind
        self.currentValue = currentValue
        self.signedDelta = signedDelta
        self.targetValue = targetValue
        self.isCompleted = isCompleted
        self.summaryNote = summaryNote
        self.confidence = confidence
        self.requiresConfirmation = requiresConfirmation
    }

    /// Converts this state-machine progress snapshot into the lightweight UI `ProgressUpdateResult`.
    public var asProgressUpdateResult: ProgressUpdateResult {
        ProgressUpdateResult(
            currentValue: currentValue,
            targetValue: targetValue,
            isCompleted: isCompleted,
            summaryNote: summaryNote
        )
    }
}

/// Controls how `OfferStateMachine.decide(...)` scopes its decision for an incoming input.
public enum OfferDecisionScope: Equatable, Sendable {
    /// Standard 5-way state machine routing over `activeDeals` (`D1..D4`).
    case automatic
    /// User explicitly invoked progress extraction on a specific tracked campaign (`D1`),
    /// routing straight into Stage-B progress extraction without wasting a 5-way router call.
    case targetedProgress(ActiveDealContextCard)
}

/// Canonical 5-way action kind for the unified Active-Deal RAG State Machine.
public enum OfferDecisionActionKind: String, Codable, CaseIterable, Hashable, Sendable {
    case reject = "reject"
    case createNew = "create_new"
    case mergeInto = "merge_into"
    case progressUpdate = "progress_update"
    case completeAndReward = "complete_and_reward"

    public static func fromModelOutput(_ raw: String?) -> OfferDecisionActionKind {
        let norm = (raw ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "-", with: "_")
            .replacingOccurrences(of: " ", with: "_")
        switch norm {
        case "reject", "ignore", "none", "not_deal":
            return .reject
        case "create_new", "create", "new", "new_deal":
            return .createNew
        case "merge_into", "merge", "update_existing", "duplicate":
            return .mergeInto
        case "progress_update", "progress", "update_progress":
            return .progressUpdate
        case "complete_and_reward", "complete", "completion_reward", "reward_unlock":
            return .completeAndReward
        default:
            return .createNew
        }
    }
}

/// Unified 5-action state machine output replacing separate extraction, gray-zone duplicate judging,
/// progress extraction, and fuzzy `completedCampaignHint` matching.
public enum OfferDecision: Sendable {
    case reject(intent: String, reason: String)
    case createNew(offer: DealAnalysisResult)
    case mergeInto(targetDealID: UUID, targetAlias: String, delta: OfferMergeDelta, fallbackOffer: DealAnalysisResult)
    case progressUpdate(targetDealID: UUID, targetAlias: String, snapshot: OfferProgressSnapshot)
    case completeAndReward(targetDealID: UUID, targetAlias: String, completionNote: String, newReward: DealAnalysisResult?)

    public var actionKind: OfferDecisionActionKind {
        switch self {
        case .reject: return .reject
        case .createNew: return .createNew
        case .mergeInto: return .mergeInto
        case .progressUpdate: return .progressUpdate
        case .completeAndReward: return .completeAndReward
        }
    }

    public var targetDealID: UUID? {
        switch self {
        case .reject, .createNew:
            return nil
        case .mergeInto(let id, _, _, _),
             .progressUpdate(let id, _, _),
             .completeAndReward(let id, _, _, _):
            return id
        }
    }

    public var targetAlias: String? {
        switch self {
        case .reject, .createNew:
            return nil
        case .mergeInto(_, let alias, _, _),
             .progressUpdate(_, let alias, _),
             .completeAndReward(_, let alias, _, _):
            return alias
        }
    }
}

/// Execution topology automatically chosen from backend network RTT characteristics.
public enum StateExecutionTopology: String, Codable, Equatable, Sendable {
    /// Apple On-Device 3B & Local/LAN oMLX (RTT ≈ 0ms):
    /// Stage A `StateRouter` (~60 tok, strict) -> Stage B narrow `TypedActionExtractor` (0 extraction tokens on `.reject`).
    case twoStageLocal = "two_stage_local"
    /// Public Cloud APIs (Anthropic / OpenAI / Gemini; RTT 400-800ms):
    /// Single HTTP roundtrip emitting state decision + typed payload together.
    case singlePassCloud = "single_pass_cloud"

    public static func recommended(for settings: AppSettings, mode: AIEngineMode) -> StateExecutionTopology {
        switch mode {
        case .appleOnDevice, .applePCC:
            return .twoStageLocal
        case .cloudAPI:
            return settings.isLocalOrLANEndpoint ? .twoStageLocal : .singlePassCloud
        }
    }
}

/// Routing tier recorded for observability and `CascadeRoutingBackend` telemetry.
public enum RoutingTier: String, Codable, Equatable, Sendable {
    case tier0Deterministic = "tier0_deterministic"
    case tier1Edge = "tier1_edge"
    case tier2Cloud = "tier2_cloud"
}

/// Full audited output of `OfferAIPipeline.decide(...)`.
public struct OfferDecisionEnvelope: Sendable {
    public var decision: OfferDecision
    public var routingTier: RoutingTier
    public var executionTopology: StateExecutionTopology
    public var confidence: Double
    public var providerName: String
    public var validationTrace: [RuleAuditEvent]
    public var downgradedFromAction: OfferDecisionActionKind?

    public init(
        decision: OfferDecision,
        routingTier: RoutingTier,
        executionTopology: StateExecutionTopology,
        confidence: Double,
        providerName: String,
        validationTrace: [RuleAuditEvent] = [],
        downgradedFromAction: OfferDecisionActionKind? = nil
    ) {
        self.decision = decision
        self.routingTier = routingTier
        self.executionTopology = executionTopology
        self.confidence = confidence
        self.providerName = providerName
        self.validationTrace = validationTrace
        self.downgradedFromAction = downgradedFromAction
    }

    /// Extracts the underlying `DealAnalysisResult` payload when present, or synthesizes a
    /// non-deal rejection result for single-card callers (`reanalyzeDeal`, eval harnesses).
    public var asDealAnalysisResult: DealAnalysisResult {
        switch decision {
        case .createNew(let offer):
            return offer
        case .mergeInto(_, _, _, let fallbackOffer):
            return fallbackOffer
        case .completeAndReward(_, _, let note, let newReward):
            if let newReward {
                return newReward
            }
            return DealAnalysisResult(
                isDeal: false,
                offerKind: .reward,
                confidence: confidence,
                reason: note,
                issuerName: "",
                domain: .bank,
                title: "",
                benefitSummary: "",
                providerName: providerName,
                validationTrace: validationTrace
            )
        case .progressUpdate(_, _, let snapshot):
            return DealAnalysisResult(
                isDeal: false,
                offerKind: .campaign,
                confidence: confidence,
                reason: snapshot.summaryNote,
                issuerName: "",
                domain: .bank,
                title: "",
                benefitSummary: "",
                providerName: providerName,
                validationTrace: validationTrace
            )
        case .reject(_, let reason):
            return DealAnalysisResult(
                isDeal: false,
                offerKind: .reward,
                confidence: confidence,
                reason: reason,
                issuerName: "",
                domain: .bank,
                title: "",
                benefitSummary: "",
                providerName: providerName,
                validationTrace: validationTrace
            )
        }
    }
}

/// Diagnostic disagreement event logged when `CascadeRoutingBackend` escalates from Tier 1 (Apple 3B)
/// to Tier 2 (Local 35B / Cloud API) and the two models disagree (used for `DealRadarEval harvest`).
public struct CascadeDisagreementRecord: Codable, Equatable, Sendable {
    public let timestamp: Date
    public let sourceSnippet: String
    public let tier1Action: OfferDecisionActionKind
    public let tier1Confidence: Double
    public let tier2Action: OfferDecisionActionKind
    public let tier2Confidence: Double
    public let escalationReason: String

    public init(
        timestamp: Date = Date(),
        sourceSnippet: String,
        tier1Action: OfferDecisionActionKind,
        tier1Confidence: Double,
        tier2Action: OfferDecisionActionKind,
        tier2Confidence: Double,
        escalationReason: String
    ) {
        self.timestamp = timestamp
        self.sourceSnippet = sourceSnippet
        self.tier1Action = tier1Action
        self.tier1Confidence = tier1Confidence
        self.tier2Action = tier2Action
        self.tier2Confidence = tier2Confidence
        self.escalationReason = escalationReason
    }
}
