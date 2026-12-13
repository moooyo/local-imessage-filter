import DealRadarAI
import DealRadarCore
import DealRadarDomain
import DealRadarExtensionKit
import Foundation
import Testing

/// Deterministic in-memory mock proving `IngestionEngine` and `MileageOperationsService`
/// run completely decoupled from `DealRadarAI`, Vision, FoundationModels, Keychain, and HTTP.
private actor MockPipelineRecorder {
    var analyzeCalls: Int = 0
    var analyzeMultipleCalls: Int = 0
    var grayZoneJudgeCalls: Int = 0
    var progressCalls: Int = 0
    var mileageCalls: Int = 0

    func recordAnalyze() { analyzeCalls += 1 }
    func recordAnalyzeMultiple() { analyzeMultipleCalls += 1 }
    func recordGrayZoneJudge() { grayZoneJudgeCalls += 1 }
    func recordProgress() { progressCalls += 1 }
    func recordMileage() { mileageCalls += 1 }
}

private final class MockOfferAIPipeline: OfferAIPipeline {
    let recorder = MockPipelineRecorder()
    let stubbedResult: DealAnalysisResult
    let stubbedGrayZoneVerdict: Bool
    let stubbedProgress: ProgressUpdateResult
    let stubbedMileage: ParsedMileageSnapshot

    init(
        stubbedResult: DealAnalysisResult,
        stubbedGrayZoneVerdict: Bool = false,
        stubbedProgress: ProgressUpdateResult = ProgressUpdateResult(currentValue: 12_000, targetValue: 20_000, isCompleted: false, summaryNote: "已刷 12,000 元"),
        stubbedMileage: ParsedMileageSnapshot = ParsedMileageSnapshot(tierName: "金卡", availableBalance: 66_800, qualifyingSegments: 14, summaryNote: "Mock 里程快照")
    ) {
        self.stubbedResult = stubbedResult
        self.stubbedGrayZoneVerdict = stubbedGrayZoneVerdict
        self.stubbedProgress = stubbedProgress
        self.stubbedMileage = stubbedMileage
    }

    func checkAppleAIAvailability() -> AppleAIAvailabilityStatus {
        .available(modelName: "Mock-3B", supportsVision: true, contextSize: 8192)
    }

    func isApplePCCAvailable() -> Bool { false }

    func testCloudConnection(settings: AppSettings, apiKey: String) async throws -> String {
        "Mock OK (\(apiKey.count) chars)"
    }

    func extractOCRAndQRCodes(from imageURLs: [URL]) async -> (ocrText: String, qrCodes: [DetectedQRCode]) {
        ("MOCK OCR", [])
    }

    func triageChunk(
        items: [(sender: String, text: String)],
        settings: AppSettings,
        overrideMode: AIEngineMode?,
        recallExamples: [UserFeedbackExample]
    ) async -> TriageChunkOutcome {
        TriageChunkOutcome(results: items.map { _ in .success(true) })
    }

    func analyze(
        input: DealAnalysisInput,
        settings: AppSettings,
        overrideMode: AIEngineMode?,
        skipStage1Triage: Bool,
        precomputedOCR: (ocrText: String, qrCodes: [DetectedQRCode])?
    ) async throws -> DealAnalysisResult {
        await recorder.recordAnalyze()
        return stubbedResult
    }

    func analyzeMultiple(
        input: DealAnalysisInput,
        settings: AppSettings,
        overrideMode: AIEngineMode?,
        precomputedOCR: (ocrText: String, qrCodes: [DetectedQRCode])?
    ) async throws -> [DealAnalysisResult] {
        await recorder.recordAnalyzeMultiple()
        return [stubbedResult]
    }

    func judgeSameOffer(
        candidate: DealItem,
        existing: DealItem,
        settings: AppSettings
    ) async -> Bool {
        await recorder.recordGrayZoneJudge()
        return stubbedGrayZoneVerdict
    }

    func analyzeProgressUpdate(
        campaign: DealItem,
        text: String,
        imageURLs: [URL],
        settings: AppSettings
    ) async throws -> ProgressUpdateResult {
        await recorder.recordProgress()
        return stubbedProgress
    }

    func analyzeMileageSnapshot(
        account: MileageAccount,
        text: String,
        interceptedJSONBlobs: [String],
        imageURLs: [URL],
        settings: AppSettings
    ) async -> ParsedMileageSnapshot {
        await recorder.recordMileage()
        return stubbedMileage
    }

    func replayFinalize(
        snapshot: RawExtractionSnapshot,
        settings: AppSettings,
        policy: PostValidationPolicy
    ) -> DealAnalysisResult {
        stubbedResult
    }
}

@Suite("M1 Symmetric AI Decoupling & Protocol Injection Tests")
struct DealRadarM1DecouplingTests {

    private func makeTempRepo() throws -> (DealRepository, URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("dealradar-m1-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let repo = try DealRepository(
            databaseURL: dir.appendingPathComponent("deals.sqlite"),
            attachmentsDirectoryURL: dir.appendingPathComponent("Attachments", isDirectory: true)
        )
        return (repo, dir)
    }

    @Test("IngestionEngine runs end-to-end ingest, reanalyzeDeal (preserving ledger), and progress checkpoint strictly through MockOfferAIPipeline")
    func ingestionEngineWorksWithMockOfferAIPipeline() async throws {
        let (repo, dir) = try makeTempRepo()
        defer { try? FileManager.default.removeItem(at: dir) }

        let mockResult = DealAnalysisResult(
            isDeal: true,
            offerKind: .campaign,
            campaignDetails: CampaignDetails(
                recurrence: .monthly,
                progressUnit: .cny,
                targetValue: 20_000,
                rewardDescription: "88元刷卡金"
            ),
            confidence: 0.96,
            reason: "Mock campaign extraction",
            issuerName: "招商银行",
            domain: .bank,
            title: "本月累计消费满2万元返88元刷卡金",
            benefitSummary: "满2万返88元刷卡金",
            actionEntries: [ActionEntry(kind: .link, label: "报名链接", value: "https://cmbchina.com/mock")],
            providerName: "MockPipeline"
        )
        let mockPipeline = MockOfferAIPipeline(stubbedResult: mockResult)
        let engine = IngestionEngine(repository: repo, aiPipeline: mockPipeline)
        let settings = AppSettings()

        // 1. Ingest via protocol without touching Apple FM or HTTP
        let envelope = RawIngestEnvelope(
            sender: "95555",
            text: "【招商银行】本月累计消费满20000元返88元刷卡金 https://cmbchina.com/mock",
            receivedAt: Date(),
            sourceKind: .messages,
            sourceMessageID: "mock-msg-1"
        )
        let outcome = try await engine.ingest(envelope, settings: settings, options: .liveMessages)
        #expect(outcome.insertedDeals.count == 1)
        let inserted = try #require(outcome.insertedDeals.first)
        #expect(await mockPipeline.recorder.analyzeCalls == 1)

        // 2. Append progress via MockOfferAIPipeline
        let (parsedProgress, reachedTarget) = try await engine.analyzeAndApplyProgressUpdate(
            dealID: inserted.id,
            text: "已累计消费 12000 元",
            imageURLs: [],
            settings: settings
        )
        #expect(parsedProgress.currentValue == 12_000)
        #expect(reachedTarget == false)
        #expect(await mockPipeline.recorder.progressCalls == 1)

        // 3. Re-analyze preserves event-sourced progress ledger
        let (reanalyzed, _) = try await engine.reanalyzeDeal(
            try #require(await repo.loadDeal(id: inserted.id)),
            settings: settings
        )
        #expect(reanalyzed.campaign?.currentValue == 12_000)
        #expect(await mockPipeline.recorder.analyzeCalls == 2)
    }

    @Test("MileageOperationsService runs snapshot analysis purely through MockOfferAIPipeline")
    func mileageOperationsWorksWithMockOfferAIPipeline() async throws {
        let (repo, dir) = try makeTempRepo()
        defer { try? FileManager.default.removeItem(at: dir) }

        let seeded = try await repo.seedPresetMileageAccounts([AirlineMileageCatalog.presets[0]])
        let account = try #require(seeded.first)

        let dummyDeal = DealAnalysisResult(
            isDeal: false,
            offerKind: .reward,
            confidence: 0,
            reason: "",
            issuerName: "",
            domain: .bank,
            title: "",
            benefitSummary: ""
        )
        let mockPipeline = MockOfferAIPipeline(stubbedResult: dummyDeal)
        let service = MileageOperationsService(repository: repo, aiPipeline: mockPipeline)

        let applied = await service.analyzeAndApplySnapshot(
            accountID: account.id,
            text: "Mock snapshot",
            imageURLs: [],
            settings: AppSettings()
        )
        #expect(applied.updated?.currentBalance == 66_800)
        #expect(applied.updated?.qualifyingSegments == 14)
        #expect(await mockPipeline.recorder.mileageCalls == 1)
    }

    @Test("CloudHTTPTransport honors explicit AIThinkingConfig without reading ProcessInfo.environment, and QRCodeRenderer lives in ExtensionKit")
    func explicitThinkingConfigAndExtensionKitQRCodeRenderer() throws {
        let enabledBody = CloudHTTPTransport.buildOpenAICompatibleBody(
            model: "Qwen4-35B-A3B",
            systemPrompt: "sys",
            userPayload: "usr",
            maxTokens: 1024,
            isLocalOrLAN: true,
            responseFormatMode: .plain,
            schemaName: nil,
            jsonSchema: nil,
            includeQwenNoThinking: true,
            thinkingOptions: AIThinkingConfig(reasoningEffort: "medium", thinkingBudget: 1024)
        )
        #expect(enabledBody["reasoning_effort"] as? String == "medium")
        #expect(enabledBody["thinking_budget"] as? Int == 1024)
        let kwargs = enabledBody["chat_template_kwargs"] as? [String: Any]
        #expect(kwargs?["enable_thinking"] as? Bool == true)

        let cgQR = QRCodeRenderer.generateCGImage(from: "https://example.invalid/m1", dimension: 180)
        #expect(cgQR != nil)
        #expect(cgQR?.width ?? 0 >= 150)
    }
}
