import Foundation

/// Single-stage rule unit in `OfferValidationPipeline`.
protocol OfferValidationRule: Sendable {
    var stage: OfferValidationStage { get }
    func apply(to context: inout OfferValidationContext)
}

/// Mutable draft state carried through the 5-stage deterministic validation pipeline.
struct OfferValidationContext: Sendable {
    // Immutable inputs
    let input: DealAnalysisInput
    let ocrText: String
    let detectedQRCodes: [DetectedQRCode]
    let settings: AppSettings
    let providerName: String
    let facts: GroundedMessageFacts
    let policy: PostValidationPolicy

    // Raw model fields
    let rawIsDeal: Bool
    let offerKindRaw: String
    let recurrenceRaw: String
    let recurrenceNote: String
    let progressUnitRaw: String
    let targetValue: Double
    let tiersSummary: [String]
    let rewardDescription: String
    let payoutTiming: String
    let rawIsCompletionNotice: Bool
    let completedCampaignHint: String
    let rawConfidence: Double
    let title: String
    let benefitSummary: String
    let conditions: [String]
    let startTimeRaw: String
    let expireTimeRaw: String
    let rawTimeText: String
    let codes: [String]
    let links: [String]
    let participationGuide: String

    // Mutable validated state
    var isDeal: Bool
    var reason: String
    var issuerName: String
    var domain: DealDomain
    var looksLikeBareHostOrAbbrev: Bool = false
    var isWeChatGroupNameIssuer: Bool = false

    var actionEntries: [ActionEntry] = []
    var hasUnverifiedCodeOrLink: Bool = false

    var startTime: Date?
    var expireTime: Date?
    var effectiveRawTime: String = ""
    var clampedConfidence: Double
    var needsReview: Bool = false

    var effectiveIsCompletionNotice: Bool = false
    var offerKind: OfferKind = .reward
    var campaignDetails: CampaignDetails?
    var suggestedCampaignLifecycle: CampaignLifecycle = .inProgress

    // Structured audit trail of every rule that modified or rejected the offer
    var trace: [RuleAuditEvent] = []

    var sourceWithSender: String { facts.sourceWithSender }
    var groundingHints: MessageGroundingHints { facts.issuerHints }
    var combinedSource: String { facts.combinedSource }

    init(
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
        input: DealAnalysisInput,
        ocrText: String,
        settings: AppSettings,
        providerName: String,
        facts: GroundedMessageFacts,
        policy: PostValidationPolicy
    ) {
        let modelDomain = DealDomain.fromModelOutput(domainRaw) ?? .bank
        let cleanedIssuer = issuerRaw.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolved = IssuerRegistry.resolve(rawIssuer: cleanedIssuer, modelDomain: modelDomain)

        self.input = input
        self.ocrText = ocrText
        self.detectedQRCodes = detectedQRCodes
        self.settings = settings
        self.providerName = providerName
        self.facts = facts
        self.policy = policy

        self.rawIsDeal = isDeal
        self.offerKindRaw = offerKindRaw
        self.recurrenceRaw = recurrenceRaw
        self.recurrenceNote = recurrenceNote
        self.progressUnitRaw = progressUnitRaw
        self.targetValue = targetValue
        self.tiersSummary = tiersSummary
        self.rewardDescription = rewardDescription
        self.payoutTiming = payoutTiming
        self.rawIsCompletionNotice = isCompletionNotice
        self.completedCampaignHint = completedCampaignHint
        self.rawConfidence = confidence
        self.title = title
        self.benefitSummary = benefitSummary
        self.conditions = conditions
        self.startTimeRaw = startTimeRaw
        self.expireTimeRaw = expireTimeRaw
        self.rawTimeText = rawTimeText
        self.codes = codes
        self.links = links
        self.participationGuide = participationGuide

        self.isDeal = isDeal
        self.reason = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        self.issuerName = resolved.issuerName
        self.domain = resolved.domain
        self.clampedConfidence = min(1.0, max(0.0, confidence))
    }

    mutating func recordAudit(
        ruleID: String,
        stage: OfferValidationStage,
        action: RuleAuditEvent.Action,
        field: String,
        before: String = "",
        after: String = "",
        note: String = ""
    ) {
        trace.append(RuleAuditEvent(
            ruleID: ruleID,
            stage: stage,
            action: action,
            field: field,
            before: before,
            after: after,
            note: note
        ))
    }

    mutating func reject(ruleID: String, stage: OfferValidationStage, reason newReason: String) {
        guard isDeal else { return }
        isDeal = false
        reason = newReason
        recordAudit(
            ruleID: ruleID,
            stage: stage,
            action: .rejected,
            field: "isDeal",
            before: "true",
            after: "false",
            note: newReason
        )
    }

    func buildResult() -> DealAnalysisResult {
        let cleanedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanedBenefit = benefitSummary.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanedConditions = conditions.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        let resolvedRegionScope = RegionExtractor.extract(
            issuerName: issuerName,
            title: cleanedTitle,
            benefitSummary: cleanedBenefit,
            conditions: cleanedConditions,
            rawText: input.text,
            ocrText: ocrText
        )

        return DealAnalysisResult(
            isDeal: isDeal,
            offerKind: offerKind,
            campaignDetails: campaignDetails,
            suggestedCampaignLifecycle: suggestedCampaignLifecycle,
            isCompletionNotice: effectiveIsCompletionNotice,
            completedCampaignHint: effectiveIsCompletionNotice ? completedCampaignHint.trimmingCharacters(in: .whitespacesAndNewlines) : "",
            confidence: clampedConfidence,
            reason: reason,
            issuerName: issuerName,
            domain: domain,
            title: cleanedTitle,
            benefitSummary: cleanedBenefit,
            regionScope: resolvedRegionScope,
            conditions: cleanedConditions,
            startTime: startTime,
            expireTime: expireTime,
            rawTimeText: effectiveRawTime,
            actionEntries: actionEntries,
            needsReview: needsReview,
            ocrText: ocrText,
            providerName: providerName,
            validationTrace: trace
        )
    }
}

/// Ordered 5-stage deterministic validation pipeline.
public enum OfferValidationPipeline {
    private static let stages: [any OfferValidationRule] = [
        IssuerAttributionStageRule(),
        SafetyAndSemanticGateStageRule(),
        ActionVerificationStageRule(),
        TemporalGroundingStageRule(),
        OfferKindAndCampaignStageRule()
    ]

    static func run(_ context: inout OfferValidationContext) -> DealAnalysisResult {
        for stage in stages {
            stage.apply(to: &context)
        }
        return context.buildResult()
    }

    public static func finalizeResult(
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
        input: DealAnalysisInput,
        ocrText: String,
        settings: AppSettings,
        providerName: String,
        precomputedFacts: GroundedMessageFacts? = nil,
        policy: PostValidationPolicy = .allEnabled
    ) -> DealAnalysisResult {
        if let recorder = OfferIntelligenceEngine.currentRecorder {
            recorder.record(RawExtractionSnapshot(
                isDeal: isDeal,
                offerKindRaw: offerKindRaw,
                recurrenceRaw: recurrenceRaw,
                recurrenceNote: recurrenceNote,
                progressUnitRaw: progressUnitRaw,
                targetValue: targetValue,
                tiersSummary: tiersSummary,
                rewardDescription: rewardDescription,
                payoutTiming: payoutTiming,
                isCompletionNotice: isCompletionNotice,
                completedCampaignHint: completedCampaignHint,
                confidence: confidence,
                reason: reason,
                domainRaw: domainRaw,
                issuerRaw: issuerRaw,
                title: title,
                benefitSummary: benefitSummary,
                conditions: conditions,
                startTimeRaw: startTimeRaw,
                expireTimeRaw: expireTimeRaw,
                rawTimeText: rawTimeText,
                codes: codes,
                links: links,
                participationGuide: participationGuide,
                detectedQRCodes: detectedQRCodes,
                sender: input.sender,
                text: input.text,
                imageFilePaths: input.imageURLs.map(\.path),
                receivedAt: input.receivedAt,
                sourceKind: input.sourceKind,
                sourceMessageID: input.sourceMessageID,
                userHint: input.userHint,
                ocrText: ocrText,
                providerName: providerName
            ))
        }

        let facts = precomputedFacts ?? GroundedMessageFacts.extract(
            input: input,
            ocrText: ocrText,
            detectedQRCodes: detectedQRCodes
        )
        var context = OfferValidationContext(
            isDeal: isDeal,
            offerKindRaw: offerKindRaw,
            recurrenceRaw: recurrenceRaw,
            recurrenceNote: recurrenceNote,
            progressUnitRaw: progressUnitRaw,
            targetValue: targetValue,
            tiersSummary: tiersSummary,
            rewardDescription: rewardDescription,
            payoutTiming: payoutTiming,
            isCompletionNotice: isCompletionNotice,
            completedCampaignHint: completedCampaignHint,
            confidence: confidence,
            reason: reason,
            domainRaw: domainRaw,
            issuerRaw: issuerRaw,
            title: title,
            benefitSummary: benefitSummary,
            conditions: conditions,
            startTimeRaw: startTimeRaw,
            expireTimeRaw: expireTimeRaw,
            rawTimeText: rawTimeText,
            codes: codes,
            links: links,
            participationGuide: participationGuide,
            detectedQRCodes: detectedQRCodes,
            input: input,
            ocrText: ocrText,
            settings: settings,
            providerName: providerName,
            facts: facts,
            policy: policy
        )
        return run(&context)
    }

    public static func replayFinalize(
        snapshot: RawExtractionSnapshot,
        settings: AppSettings = AppSettings(),
        policy: PostValidationPolicy = .allEnabled
    ) -> DealAnalysisResult {
        if snapshot.wasShortCircuitedAsPureTransaction {
            return DealAnalysisResult(
                isDeal: false,
                offerKind: .reward,
                confidence: snapshot.confidence,
                reason: snapshot.reason,
                issuerName: "",
                domain: .bank,
                title: "",
                benefitSummary: "",
                conditions: [],
                startTime: nil,
                expireTime: nil,
                rawTimeText: "",
                actionEntries: [],
                needsReview: false,
                ocrText: "",
                providerName: snapshot.providerName
            )
        }
        return finalizeResult(
            isDeal: snapshot.isDeal,
            offerKindRaw: snapshot.offerKindRaw,
            recurrenceRaw: snapshot.recurrenceRaw,
            recurrenceNote: snapshot.recurrenceNote,
            progressUnitRaw: snapshot.progressUnitRaw,
            targetValue: snapshot.targetValue,
            tiersSummary: snapshot.tiersSummary,
            rewardDescription: snapshot.rewardDescription,
            payoutTiming: snapshot.payoutTiming,
            isCompletionNotice: snapshot.isCompletionNotice,
            completedCampaignHint: snapshot.completedCampaignHint,
            confidence: snapshot.confidence,
            reason: snapshot.reason,
            domainRaw: snapshot.domainRaw,
            issuerRaw: snapshot.issuerRaw,
            title: snapshot.title,
            benefitSummary: snapshot.benefitSummary,
            conditions: snapshot.conditions,
            startTimeRaw: snapshot.startTimeRaw,
            expireTimeRaw: snapshot.expireTimeRaw,
            rawTimeText: snapshot.rawTimeText,
            codes: snapshot.codes,
            links: snapshot.links,
            participationGuide: snapshot.participationGuide,
            detectedQRCodes: snapshot.detectedQRCodes,
            input: snapshot.makeAnalysisInput(),
            ocrText: snapshot.ocrText,
            settings: settings,
            providerName: snapshot.providerName,
            policy: policy
        )
    }
}
