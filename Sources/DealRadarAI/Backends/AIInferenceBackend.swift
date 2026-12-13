import Foundation

/// Strategy protocol implemented independently by `AppleOnDeviceBackend`, `ApplePCCBackend`,
/// and `CloudAPIBackend` (and future `CascadeRoutingBackend`).
/// Eliminates duplicated `switch activeMode` dispatch across `OfferIntelligenceEngine`.
public protocol AIInferenceBackend: Sendable {
    var engineMode: AIEngineMode { get }

    func triageChunkDiagnostics(
        items: [(sender: String, text: String)],
        settings: AppSettings,
        recallExamples: [UserFeedbackExample],
        channelProfile: ChannelProfile
    ) async -> TriageChunkOutcome

    func analyzeSingle(
        input: DealAnalysisInput,
        ocrText: String,
        detectedQRCodes: [DetectedQRCode],
        facts: GroundedMessageFacts,
        settings: AppSettings,
        skipStage1Triage: Bool
    ) async throws -> DealAnalysisResult

    func splitOffers(
        promptBody: String,
        imageURLs: [URL],
        splitInstructions: String,
        settings: AppSettings
    ) async throws -> (cards: [(issuer: String, title: String, details: String)], fallbackSegments: [String])

    func judgeSameOffer(
        instructions: String,
        prompt: String,
        settings: AppSettings
    ) async throws -> Bool

    func analyzeProgress(
        instructions: String,
        promptBody: String,
        imageURLs: [URL],
        ocrText: String,
        settings: AppSettings
    ) async throws -> ProgressUpdateResult

    func analyzeMileageSnapshot(
        account: MileageAccount,
        combinedText: String,
        imageURLs: [URL],
        deterministic: ParsedMileageSnapshot,
        settings: AppSettings
    ) async -> ParsedMileageSnapshot
}
