import Foundation

/// Controls default time-of-day when parsing date-only strings (`YYYY-MM-DD`).
public enum DateParseRole: Sendable {
    case start
    case expire
}

/// Decoded QR code payload anchored to its source image path.
public struct DetectedQRCode: Codable, Sendable, Equatable {
    public let payload: String
    public let imagePath: String

    public init(payload: String, imagePath: String) {
        self.payload = payload
        self.imagePath = imagePath
    }
}

/// Explicit, immutable thinking/reasoning configuration for local/LAN OpenAI-compatible servers (e.g. oMLX).
/// Passed explicitly via `AIExecutionConfig` so `DealRadarAI` never reads `ProcessInfo.processInfo.environment`.
public struct AIThinkingConfig: Codable, Equatable, Sendable {
    public let reasoningEffort: String?
    public let thinkingBudget: Int?

    public init(reasoningEffort: String? = nil, thinkingBudget: Int? = nil) {
        self.reasoningEffort = reasoningEffort
        self.thinkingBudget = thinkingBudget
    }

    public static let disabled = AIThinkingConfig(reasoningEffort: nil, thinkingBudget: nil)

    public var isThinkingEnabled: Bool {
        if let effort = reasoningEffort?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           !effort.isEmpty, effort != "off", effort != "none" {
            return true
        }
        if let budget = thinkingBudget, budget > 0 {
            return true
        }
        return false
    }
}

/// Explicit execution parameters injected into `OfferIntelligenceEngine` by composition roots.
public struct AIExecutionConfig: Sendable {
    public let apiKeyResolver: @Sendable (AppSettings) -> String
    public let thinkingConfigProvider: @Sendable () -> AIThinkingConfig
    public let onCascadeDisagreement: (@Sendable (CascadeDisagreementRecord) -> Void)?

    public init(
        apiKeyResolver: @escaping @Sendable (AppSettings) -> String = { _ in "" },
        thinkingConfigProvider: @escaping @Sendable () -> AIThinkingConfig = { .disabled },
        onCascadeDisagreement: (@Sendable (CascadeDisagreementRecord) -> Void)? = nil
    ) {
        self.apiKeyResolver = apiKeyResolver
        self.thinkingConfigProvider = thinkingConfigProvider
        self.onCascadeDisagreement = onCascadeDisagreement
    }
}

public struct DealAnalysisInput: Sendable {
    public var sender: String
    public var text: String
    public var imageURLs: [URL]
    public var receivedAt: Date
    public var sourceKind: SourceKind
    public var channelProfile: ChannelProfile
    public var sourceMessageID: String?
    public var userHint: String?
    public var feedbackExamples: [UserFeedbackExample]
    public var document: NormalizedMessageDocument?
    public var activeDealContexts: [ActiveDealContextCard]

    public init(
        sender: String,
        text: String,
        imageURLs: [URL] = [],
        receivedAt: Date = Date(),
        sourceKind: SourceKind = .messages,
        channelProfile: ChannelProfile? = nil,
        sourceMessageID: String? = nil,
        userHint: String? = nil,
        feedbackExamples: [UserFeedbackExample] = [],
        document: NormalizedMessageDocument? = nil,
        activeDealContexts: [ActiveDealContextCard] = []
    ) {
        self.sender = sender
        self.text = text
        self.imageURLs = imageURLs
        self.receivedAt = receivedAt
        self.sourceKind = sourceKind
        self.channelProfile = channelProfile
            ?? document?.channelProfile
            ?? ChannelProfile.infer(sourceKind: sourceKind, sourceMessageID: sourceMessageID, text: text)
        self.sourceMessageID = sourceMessageID
        self.userHint = userHint
        self.feedbackExamples = feedbackExamples
        self.document = document
        self.activeDealContexts = activeDealContexts
    }
}

/// Diagnostic result for a single Stage-1 batch triage chunk, capturing whether batch decoding fell back to per-item calls.
public struct TriageChunkOutcome: Sendable {
    public let results: [Result<Bool, Error>]
    public let batchDidFallback: Bool
    public let fallbackItemCount: Int

    public init(
        results: [Result<Bool, Error>],
        batchDidFallback: Bool = false,
        fallbackItemCount: Int = 0
    ) {
        self.results = results
        self.batchDidFallback = batchDidFallback
        self.fallbackItemCount = fallbackItemCount
    }
}

public struct DealAnalysisResult: Sendable {
    public var isDeal: Bool
    public var offerKind: OfferKind
    public var campaignDetails: CampaignDetails?
    public var suggestedCampaignLifecycle: CampaignLifecycle
    public var isCompletionNotice: Bool
    public var completedCampaignHint: String
    public var confidence: Double
    public var reason: String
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
    public var needsReview: Bool
    public var ocrText: String
    public var providerName: String
    public var validationTrace: [RuleAuditEvent]

    public init(
        isDeal: Bool,
        offerKind: OfferKind,
        campaignDetails: CampaignDetails? = nil,
        suggestedCampaignLifecycle: CampaignLifecycle = .inProgress,
        isCompletionNotice: Bool = false,
        completedCampaignHint: String = "",
        confidence: Double,
        reason: String,
        issuerName: String,
        domain: DealDomain,
        title: String,
        benefitSummary: String,
        regionScope: String = RegionExtractor.nationalScope,
        conditions: [String] = [],
        startTime: Date? = nil,
        expireTime: Date? = nil,
        rawTimeText: String = "",
        actionEntries: [ActionEntry] = [],
        needsReview: Bool = false,
        ocrText: String = "",
        providerName: String = "",
        validationTrace: [RuleAuditEvent] = []
    ) {
        self.isDeal = isDeal
        self.offerKind = offerKind
        self.campaignDetails = campaignDetails
        self.suggestedCampaignLifecycle = suggestedCampaignLifecycle
        self.isCompletionNotice = isCompletionNotice
        self.completedCampaignHint = completedCampaignHint
        self.confidence = confidence
        self.reason = reason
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
        self.needsReview = needsReview
        self.ocrText = ocrText
        self.providerName = providerName
        self.validationTrace = validationTrace
    }
}

public struct ProgressUpdateResult: Sendable {
    public var currentValue: Double?
    public var targetValue: Double?
    public var isCompleted: Bool
    public var summaryNote: String
    public var ocrText: String

    public init(
        currentValue: Double? = nil,
        targetValue: Double? = nil,
        isCompleted: Bool = false,
        summaryNote: String = "",
        ocrText: String = ""
    ) {
        self.currentValue = currentValue
        self.targetValue = targetValue
        self.isCompleted = isCompleted
        self.summaryNote = summaryNote
        self.ocrText = ocrText
    }
}

public enum AppleAIAvailabilityStatus: Equatable, Sendable {
    case available(modelName: String, supportsVision: Bool, contextSize: Int)
    case unavailable(reason: String)

    public var isAvailable: Bool {
        if case .available = self { return true }
        return false
    }
}

/// Core protocol decoupling `DealRadarCore` (storage, ingestion, mileage) and UI Stores from `DealRadarAI`.
/// All concrete Vision / FoundationModels / Cloud HTTP implementations live exclusively inside `DealRadarAI`.
public protocol OfferAIPipeline: Sendable {
    func checkAppleAIAvailability() -> AppleAIAvailabilityStatus
    func isApplePCCAvailable() -> Bool
    func testCloudConnection(settings: AppSettings, apiKey: String) async throws -> String
    func fetchAvailableCloudModels(baseURL: String, apiKey: String) async throws -> [String]

    func extractOCRAndQRCodes(from imageURLs: [URL]) async -> (ocrText: String, qrCodes: [DetectedQRCode])
    func analyzePosterImages(from imageURLs: [URL]) async -> [AnalyzedPosterImage]

    func triageChunk(
        items: [(sender: String, text: String)],
        settings: AppSettings,
        overrideMode: AIEngineMode?,
        recallExamples: [UserFeedbackExample]
    ) async -> TriageChunkOutcome

    func triageChunk(
        items: [(sender: String, text: String)],
        settings: AppSettings,
        overrideMode: AIEngineMode?,
        recallExamples: [UserFeedbackExample],
        channelProfile: ChannelProfile
    ) async -> TriageChunkOutcome

    func analyze(
        input: DealAnalysisInput,
        settings: AppSettings,
        overrideMode: AIEngineMode?,
        skipStage1Triage: Bool,
        precomputedOCR: (ocrText: String, qrCodes: [DetectedQRCode])?
    ) async throws -> DealAnalysisResult

    func analyzeMultiple(
        input: DealAnalysisInput,
        settings: AppSettings,
        overrideMode: AIEngineMode?,
        precomputedOCR: (ocrText: String, qrCodes: [DetectedQRCode])?
    ) async throws -> [DealAnalysisResult]

    func decide(
        input: DealAnalysisInput,
        activeDeals: [ActiveDealContextCard],
        settings: AppSettings,
        overrideMode: AIEngineMode?,
        precomputedOCR: (ocrText: String, qrCodes: [DetectedQRCode])?
    ) async throws -> OfferDecisionEnvelope

    func judgeSameOffer(
        candidate: DealItem,
        existing: DealItem,
        settings: AppSettings
    ) async -> Bool

    func analyzeProgressUpdate(
        campaign: DealItem,
        text: String,
        imageURLs: [URL],
        settings: AppSettings
    ) async throws -> ProgressUpdateResult

    func analyzeMileageSnapshot(
        account: MileageAccount,
        text: String,
        interceptedJSONBlobs: [String],
        imageURLs: [URL],
        settings: AppSettings
    ) async -> ParsedMileageSnapshot

    func replayFinalize(
        snapshot: RawExtractionSnapshot,
        settings: AppSettings,
        policy: PostValidationPolicy
    ) -> DealAnalysisResult
}

public extension OfferAIPipeline {
    func fetchAvailableCloudModels(baseURL: String, apiKey: String) async throws -> [String] {
        []
    }

    func analyzePosterImages(from imageURLs: [URL]) async -> [AnalyzedPosterImage] {
        guard !imageURLs.isEmpty else { return [] }
        let (ocr, qrs) = await extractOCRAndQRCodes(from: imageURLs)
        let firstPath = imageURLs.first?.path ?? ""
        let spatialQRs = qrs.map {
            SpatialQRCode(payload: $0.payload, box: NormalizedRect(x: 0, y: 0, width: 1, height: 1), imagePath: $0.imagePath)
        }
        return [
            AnalyzedPosterImage(
                imagePath: firstPath,
                rawTextBoxes: [],
                qrCodes: spatialQRs,
                regions: ocr.isEmpty ? [] : [
                    PosterLayoutRegion(
                        index: 1,
                        boundingBox: NormalizedRect(x: 0, y: 0, width: 1, height: 1),
                        lines: ocr.components(separatedBy: .newlines),
                        formattedText: ocr,
                        boundQRCodes: spatialQRs
                    )
                ],
                renderedText: ocr
            )
        ]
    }

    func triageChunk(
        items: [(sender: String, text: String)],
        settings: AppSettings,
        overrideMode: AIEngineMode? = nil,
        recallExamples: [UserFeedbackExample] = [],
        channelProfile: ChannelProfile = .sms
    ) async -> TriageChunkOutcome {
        await triageChunk(
            items: items,
            settings: settings,
            overrideMode: overrideMode,
            recallExamples: recallExamples
        )
    }

    func triageChunk(
        items: [(sender: String, text: String)],
        settings: AppSettings,
        overrideMode: AIEngineMode? = nil,
        recallExamples: [UserFeedbackExample] = []
    ) async -> TriageChunkOutcome {
        await triageChunk(
            items: items,
            settings: settings,
            overrideMode: overrideMode,
            recallExamples: recallExamples
        )
    }

    func analyze(
        input: DealAnalysisInput,
        settings: AppSettings,
        overrideMode: AIEngineMode? = nil,
        skipStage1Triage: Bool = true,
        precomputedOCR: (ocrText: String, qrCodes: [DetectedQRCode])? = nil
    ) async throws -> DealAnalysisResult {
        try await analyze(
            input: input,
            settings: settings,
            overrideMode: overrideMode,
            skipStage1Triage: skipStage1Triage,
            precomputedOCR: precomputedOCR
        )
    }

    func analyzeMultiple(
        input: DealAnalysisInput,
        settings: AppSettings,
        overrideMode: AIEngineMode? = nil,
        precomputedOCR: (ocrText: String, qrCodes: [DetectedQRCode])? = nil
    ) async throws -> [DealAnalysisResult] {
        try await analyzeMultiple(
            input: input,
            settings: settings,
            overrideMode: overrideMode,
            precomputedOCR: precomputedOCR
        )
    }

    func analyzeMileageSnapshot(
        account: MileageAccount,
        text: String,
        interceptedJSONBlobs: [String] = [],
        imageURLs: [URL] = [],
        settings: AppSettings
    ) async -> ParsedMileageSnapshot {
        await analyzeMileageSnapshot(
            account: account,
            text: text,
            interceptedJSONBlobs: interceptedJSONBlobs,
            imageURLs: imageURLs,
            settings: settings
        )
    }

    func decide(
        input: DealAnalysisInput,
        activeDeals: [ActiveDealContextCard] = [],
        settings: AppSettings,
        overrideMode: AIEngineMode? = nil,
        precomputedOCR: (ocrText: String, qrCodes: [DetectedQRCode])? = nil
    ) async throws -> OfferDecisionEnvelope {
        let res = try await analyze(
            input: input,
            settings: settings,
            overrideMode: overrideMode,
            skipStage1Triage: true,
            precomputedOCR: precomputedOCR
        )
        let mode = overrideMode ?? settings.aiEngineMode
        let topology = StateExecutionTopology.recommended(for: settings, mode: mode)
        let tier: RoutingTier = (mode == .appleOnDevice) ? .tier1Edge : .tier2Cloud
        if !res.isDeal {
            return OfferDecisionEnvelope(
                decision: .reject(intent: "other_noise", reason: res.reason),
                routingTier: tier,
                executionTopology: topology,
                confidence: res.confidence,
                providerName: res.providerName,
                validationTrace: res.validationTrace
            )
        }
        return OfferDecisionEnvelope(
            decision: .createNew(offer: res),
            routingTier: tier,
            executionTopology: topology,
            confidence: res.confidence,
            providerName: res.providerName,
            validationTrace: res.validationTrace
        )
    }

    func replayFinalize(
        snapshot: RawExtractionSnapshot,
        settings: AppSettings = AppSettings(),
        policy: PostValidationPolicy = .allEnabled
    ) -> DealAnalysisResult {
        replayFinalize(snapshot: snapshot, settings: settings, policy: policy)
    }
}

/// Deterministic chunking helper shared across batch scanning and triage without requiring `DealRadarAI`.
public enum TriageBatchChunker {
    public static func makeDenseChunks<T>(
        items: [T],
        maxCount: Int,
        maxChars: Int,
        textLength: (T) -> Int
    ) -> [[T]] {
        guard !items.isEmpty else { return [] }
        let safeMaxCount = max(1, maxCount)
        let safeMaxChars = max(120, maxChars)
        var chunks: [[T]] = []
        var current: [T] = []
        var currentChars = 0

        for item in items {
            let len = max(1, textLength(item))
            if !current.isEmpty && (current.count >= safeMaxCount || currentChars + len > safeMaxChars) {
                chunks.append(current)
                current = []
                currentChars = 0
            }
            current.append(item)
            currentChars += len
        }
        if !current.isEmpty {
            chunks.append(current)
        }
        return chunks
    }
}
