import DealRadarAI
import DealRadarCore
import DealRadarDomain
import DealRadarExtensionKit
import DealRadarMacIngestion
import Foundation
import Testing

/// Deterministic in-memory mock proving `IngestionEngine` and `MileageOperationsService`
/// run completely decoupled from `DealRadarAI`, Vision, FoundationModels, Keychain, and HTTP.
private actor MockPipelineRecorder {
    var decideCalls: Int = 0
    var decideMultipleCalls: Int = 0
    var targetedProgressCalls: Int = 0
    var mileageCalls: Int = 0

    func recordDecide() { decideCalls += 1 }
    func recordDecideMultiple() { decideMultipleCalls += 1 }
    func recordTargetedProgress() { targetedProgressCalls += 1 }
    func recordMileage() { mileageCalls += 1 }
}

private final class MockOfferAIPipeline: OfferAIPipeline {
    let recorder = MockPipelineRecorder()
    let stubbedResult: DealAnalysisResult
    let stubbedProgress: ProgressUpdateResult
    let stubbedMileage: ParsedMileageSnapshot

    init(
        stubbedResult: DealAnalysisResult,
        stubbedProgress: ProgressUpdateResult = ProgressUpdateResult(currentValue: 12_000, targetValue: 20_000, isCompleted: false, summaryNote: "已刷 12,000 元"),
        stubbedMileage: ParsedMileageSnapshot = ParsedMileageSnapshot(tierName: "金卡", availableBalance: 66_800, qualifyingSegments: 14, summaryNote: "Mock 里程快照")
    ) {
        self.stubbedResult = stubbedResult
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

    func decide(
        input: DealAnalysisInput,
        activeDeals: [ActiveDealContextCard],
        scope: OfferDecisionScope,
        settings: AppSettings,
        overrideMode: AIEngineMode?,
        precomputedOCR: (ocrText: String, qrCodes: [DetectedQRCode])?
    ) async throws -> OfferDecisionEnvelope {
        if case .targetedProgress(let target) = scope {
            await recorder.recordTargetedProgress()
            return OfferDecisionEnvelope(
                decision: .progressUpdate(
                    targetDealID: target.dealID,
                    targetAlias: target.alias,
                    snapshot: OfferProgressSnapshot(
                        kind: .checkpoint,
                        currentValue: stubbedProgress.currentValue,
                        targetValue: stubbedProgress.targetValue,
                        isCompleted: stubbedProgress.isCompleted,
                        summaryNote: stubbedProgress.summaryNote,
                        confidence: 0.96
                    )
                ),
                routingTier: .tier1Edge,
                executionTopology: .twoStageLocal,
                confidence: 0.96,
                providerName: "MockPipeline"
            )
        }
        await recorder.recordDecide()
        return OfferDecisionEnvelope(
            decision: stubbedResult.isDeal
                ? .createNew(offer: stubbedResult)
                : .reject(intent: "other_noise", reason: stubbedResult.reason),
            routingTier: .tier1Edge,
            executionTopology: .twoStageLocal,
            confidence: stubbedResult.confidence,
            providerName: stubbedResult.providerName
        )
    }

    func decideMultiple(
        input: DealAnalysisInput,
        activeDealsProvider: @escaping @Sendable (DealAnalysisInput, String) async -> [ActiveDealContextCard],
        settings: AppSettings,
        overrideMode: AIEngineMode?,
        precomputedOCR: (ocrText: String, qrCodes: [DetectedQRCode])?
    ) async throws -> [OfferDecisionEnvelope] {
        await recorder.recordDecideMultiple()
        let active = await activeDealsProvider(input, precomputedOCR?.ocrText ?? "")
        return [try await decide(input: input, activeDeals: active, scope: .automatic, settings: settings, overrideMode: overrideMode, precomputedOCR: precomputedOCR)]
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
        #expect(await mockPipeline.recorder.decideCalls == 1)

        // 2. Append progress via MockOfferAIPipeline (targetedProgress scope inside decide)
        let (parsedProgress, reachedTarget) = try await engine.analyzeAndApplyProgressUpdate(
            dealID: inserted.id,
            text: "已累计消费 12000 元",
            imageURLs: [],
            settings: settings
        )
        #expect(parsedProgress.currentValue == 12_000)
        #expect(reachedTarget == false)
        #expect(await mockPipeline.recorder.targetedProgressCalls == 1)

        // 3. Re-analyze preserves event-sourced progress ledger
        let (reanalyzed, _) = try await engine.reanalyzeDeal(
            try #require(await repo.loadDeal(id: inserted.id)),
            settings: settings
        )
        #expect(reanalyzed.campaign?.currentValue == 12_000)
        #expect(await mockPipeline.recorder.decideCalls == 2)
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

    @Test("Stage-split local thinking keeps Stage-1 Triage locked to off+strict-schema and falls back to off+strict-schema when Stage-2 thinking JSON fails to decode")
    func stageSplitThinkingResolutionAndFallback() async throws {
        // 1. Model-family Stage-2 thinking resolution
        var qwen4Settings = AppSettings()
        qwen4Settings.cloudProvider = .openAICompatible
        qwen4Settings.cloudBaseURL = "http://127.0.0.1:8000/v1"
        qwen4Settings.cloudModel = "Qwen4-35B-A3B-Uncensored-MLX-oQ4e-MTP"
        #expect(qwen4Settings.resolvedStage2ThinkingConfig() == .disabled)
        qwen4Settings.localExtractionThinkingMode = .auto
        #expect(qwen4Settings.resolvedStage2ThinkingConfig() == AIThinkingConfig(reasoningEffort: "low"))

        var qwen35Settings = qwen4Settings
        qwen35Settings.cloudModel = "Qwen3.5-4B-8bit"
        #expect(qwen35Settings.resolvedStage2ThinkingConfig() == AIThinkingConfig(thinkingBudget: 1024))

        var publicSettings = qwen35Settings
        publicSettings.cloudBaseURL = "https://api.openai.com/v1"
        #expect(publicSettings.resolvedStage2ThinkingConfig() == .disabled)

        // Legacy JSON without localExtractionThinkingMode defaults cleanly to .off
        let decodedLegacy = try JSONDecoder().decode(AppSettings.self, from: Data(#"{"aiEngineMode":"cloudAPI"}"#.utf8))
        #expect(decodedLegacy.localExtractionThinkingMode == .off)

        // 2. End-to-end URLProtocol verification of Stage-1 lock and Stage-2 decode-failure fallback
        final class MockThinkingURLProtocol: URLProtocol, @unchecked Sendable {
            nonisolated(unsafe) static var capturedBodies: [[String: Any]] = []
            nonisolated(unsafe) static var nextResponses: [String] = []
            static let lock = NSLock()

            override class func canInit(with request: URLRequest) -> Bool { true }
            override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

            override func startLoading() {
                var bodyData = request.httpBody
                if bodyData == nil, let stream = request.httpBodyStream {
                    stream.open()
                    var collected = Data()
                    var buffer = [UInt8](repeating: 0, count: 4096)
                    while stream.hasBytesAvailable {
                        let read = stream.read(&buffer, maxLength: buffer.count)
                        if read > 0 { collected.append(buffer, count: read) } else { break }
                    }
                    stream.close()
                    bodyData = collected
                }
                let parsedBody = bodyData.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]

                Self.lock.lock()
                Self.capturedBodies.append(parsedBody)
                let content = Self.nextResponses.isEmpty ? "{}" : Self.nextResponses.removeFirst()
                Self.lock.unlock()

                let payload: [String: Any] = [
                    "choices": [["message": ["content": content]]]
                ]
                let data = (try? JSONSerialization.data(withJSONObject: payload)) ?? Data()
                let resp = HTTPURLResponse(
                    url: request.url!,
                    statusCode: 200,
                    httpVersion: nil,
                    headerFields: ["Content-Type": "application/json"]
                )!
                client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: data)
                client?.urlProtocolDidFinishLoading(self)
            }

            override func stopLoading() {}
        }

        MockThinkingURLProtocol.lock.withLock {
            MockThinkingURLProtocol.capturedBodies = []
            MockThinkingURLProtocol.nextResponses = [
                #"{"isDeal": true}"#,
                "<think>long reasoning...</think> {\"isDeal\": true, \"title\": \"truncated",
                #"{"isDeal": true, "title": "fallback-ok"}"#
            ]
        }

        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [MockThinkingURLProtocol.self]
        let session = URLSession(configuration: cfg)
        let transport = CloudHTTPTransport(
            executionConfig: AIExecutionConfig(thinkingConfigProvider: { AIThinkingConfig(thinkingBudget: 1024) }),
            urlSession: session
        )

        let triageSchema: [String: Any] = [
            "type": "object",
            "properties": ["isDeal": ["type": "boolean"]],
            "required": ["isDeal"],
            "additionalProperties": false
        ]
        let extractSchema: [String: Any] = [
            "type": "object",
            "properties": [
                "isDeal": ["type": "boolean"],
                "title": ["type": "string"]
            ],
            "required": ["isDeal", "title"],
            "additionalProperties": false
        ]

        // Stage-1 call (allowThinking: false) MUST disable thinking and enforce strict json_schema
        _ = try await transport.invoke(
            settings: qwen35Settings,
            apiKey: "",
            systemPrompt: "triage",
            userText: "msg",
            imageURLs: [],
            maxTokens: 64,
            schemaName: "single_triage",
            jsonSchema: triageSchema,
            allowThinking: false
        )

        // Stage-2 call with thinking enabled returns truncated JSON first -> falls back to off + strict json_schema
        struct MiniExtract: Decodable { let isDeal: Bool; let title: String }
        let extracted = try await transport.invokeAndDecodeWithThinkingFallback(
            MiniExtract.self,
            settings: qwen35Settings,
            apiKey: "",
            systemPrompt: "extract",
            userText: "msg",
            imageURLs: [],
            maxTokens: 512,
            schemaName: "deal_extraction",
            jsonSchema: extractSchema
        )
        #expect(extracted.isDeal == true)
        #expect(extracted.title == "fallback-ok")

        let bodies = MockThinkingURLProtocol.lock.withLock { MockThinkingURLProtocol.capturedBodies }

        #expect(bodies.count == 3)
        // Call 0: Stage-1 triage -> enable_thinking=false, response_format=json_schema
        #expect((bodies[0]["chat_template_kwargs"] as? [String: Any])?["enable_thinking"] as? Bool == false)
        #expect((bodies[0]["response_format"] as? [String: Any])?["type"] as? String == "json_schema")
        #expect(bodies[0]["thinking_budget"] == nil)
        // Call 1: Stage-2 thinking attempt -> enable_thinking=true, thinking_budget=1024, plain (no response_format)
        #expect((bodies[1]["chat_template_kwargs"] as? [String: Any])?["enable_thinking"] as? Bool == true)
        #expect(bodies[1]["thinking_budget"] as? Int == 1024)
        #expect(bodies[1]["response_format"] == nil)
        // Call 2: Stage-2 fallback after decode failure -> enable_thinking=false, response_format=json_schema
        #expect((bodies[2]["chat_template_kwargs"] as? [String: Any])?["enable_thinking"] as? Bool == false)
        #expect((bodies[2]["response_format"] as? [String: Any])?["type"] as? String == "json_schema")
        #expect(bodies[2]["thinking_budget"] == nil)
    }

    @Test("IngestionEngine.ingestBatch skips already-processed messages, runs Stage-1 triage with recall injection + Stage-2 extraction, and retries failed ScanLogEntries")
    func ingestionEngineBatchPoolAndFailedLogRetry() async throws {
        let (repo, dir) = try makeTempRepo()
        defer { try? FileManager.default.removeItem(at: dir) }

        // Seed one rescued False Negative so Stage-1 batch triage receives recallExamples
        try await repo.recordAIFeedback(AIFeedbackRecord(
            snippet: "【平安银行】专属加油满200立减25元优惠券开放领取",
            isDeal: true,
            issuerName: "平安银行",
            domain: .bank,
            offerKind: .reward,
            correctionKind: .rescuedFalseNegative,
            failedStage: .triage
        ))

        // Seed one already-processed non-failed log so .unscannedAndFailed skips it
        try await repo.upsertScanLog(ScanLogEntry(
            sourceKind: .messages,
            sender: "95555",
            sourceMessageID: "already-scanned-1",
            contentHash: DeduplicationService.contentHash(text: "验证码 123456", imagePaths: []),
            snippet: "验证码 123456",
            rawText: "验证码 123456",
            outcome: .notDeal,
            aiReason: "历史已扫描"
        ))

        actor BatchMockState {
            var observedRecallCount = 0
            var failFirstExtract = true
            func recordRecall(_ count: Int) { observedRecallCount = max(observedRecallCount, count) }
            func consumeFailFirst() -> Bool {
                if failFirstExtract {
                    failFirstExtract = false
                    return true
                }
                return false
            }
        }

        final class BatchMockPipeline: OfferAIPipeline {
            let state = BatchMockState()
            func checkAppleAIAvailability() -> AppleAIAvailabilityStatus { .unavailable(reason: "mock") }
            func isApplePCCAvailable() -> Bool { false }
            func testCloudConnection(settings: AppSettings, apiKey: String) async throws -> String { "OK" }
            func extractOCRAndQRCodes(from imageURLs: [URL]) async -> (ocrText: String, qrCodes: [DetectedQRCode]) { ("", []) }

            func triageChunk(
                items: [(sender: String, text: String)],
                settings: AppSettings,
                overrideMode: AIEngineMode?,
                recallExamples: [UserFeedbackExample]
            ) async -> TriageChunkOutcome {
                await state.recordRecall(recallExamples.count)
                return TriageChunkOutcome(results: items.map { item in
                    .success(item.text.contains("满200立减25") || item.text.contains("满5000返50"))
                })
            }

            func decide(
                input: DealAnalysisInput,
                activeDeals: [ActiveDealContextCard],
                scope: OfferDecisionScope,
                settings: AppSettings,
                overrideMode: AIEngineMode?,
                precomputedOCR: (ocrText: String, qrCodes: [DetectedQRCode])?
            ) async throws -> OfferDecisionEnvelope {
                if input.text.contains("满5000返50"), await state.consumeFailFirst() {
                    throw NSError(domain: "BatchMock", code: 503, userInfo: [NSLocalizedDescriptionKey: "Temporary 503"])
                }
                let offer = DealAnalysisResult(
                    isDeal: true,
                    offerKind: .reward,
                    confidence: 0.95,
                    reason: "Batch extracted deal",
                    issuerName: input.text.contains("平安") ? "平安银行" : "招商银行",
                    domain: .bank,
                    title: input.text.contains("平安") ? "加油满200立减25元券" : "消费满5000返50元刷卡金",
                    benefitSummary: input.text.contains("平安") ? "满200立减25元" : "满5000返50元",
                    providerName: "BatchMock"
                )
                return OfferDecisionEnvelope(
                    decision: .createNew(offer: offer),
                    routingTier: .tier2Cloud,
                    executionTopology: .twoStageLocal,
                    confidence: offer.confidence,
                    providerName: offer.providerName
                )
            }

            func analyzeMileageSnapshot(account: MileageAccount, text: String, interceptedJSONBlobs: [String], imageURLs: [URL], settings: AppSettings) async -> ParsedMileageSnapshot {
                ParsedMileageSnapshot()
            }
            func replayFinalize(snapshot: RawExtractionSnapshot, settings: AppSettings, policy: PostValidationPolicy) -> DealAnalysisResult {
                DealAnalysisResult(isDeal: false, offerKind: .reward, confidence: 0, reason: "", issuerName: "", domain: .bank, title: "", benefitSummary: "")
            }
        }

        let pipeline = BatchMockPipeline()
        let engine = IngestionEngine(repository: repo, aiPipeline: pipeline)
        var settings = AppSettings()
        settings.aiEngineMode = .cloudAPI
        settings.cloudConcurrency = 4

        let envelopes = [
            RawIngestEnvelope(sender: "95555", text: "验证码 123456", sourceKind: .messages, sourceMessageID: "already-scanned-1"),
            RawIngestEnvelope(sender: "1069", text: "快递已放入丰巢柜", sourceKind: .messages, sourceMessageID: "noise-1"),
            RawIngestEnvelope(sender: "95511", text: "【平安银行】本周加油满200立减25元券开放领取", sourceKind: .messages, sourceMessageID: "deal-1"),
            RawIngestEnvelope(sender: "95555", text: "【招商银行】本月消费满5000返50元刷卡金", sourceKind: .messages, sourceMessageID: "deal-flaky-2")
        ]

        let summary = await engine.ingestBatch(
            envelopes,
            rescanMode: .unscannedAndFailed,
            settings: settings,
            fallbackProviderName: "BatchMock"
        )

        #expect(summary.total == 4)
        #expect(summary.skipped == 1)
        #expect(summary.analyzed == 3)
        #expect(summary.newlyFound == 1)
        #expect(summary.failed == 1)
        #expect(summary.wasCancelled == false)
        #expect(await pipeline.state.observedRecallCount >= 1)

        // Verify the failed scan log is recorded and recovered cleanly by retryFailedScanLogs
        let failedLogs = try await repo.loadAllScanLogs(limit: 20).filter { $0.outcome == .failed }
        #expect(failedLogs.count == 1)
        #expect(failedLogs[0].sourceMessageID == "deal-flaky-2")

        let retrySummary = await engine.retryFailedScanLogs(failedLogs, settings: settings)
        #expect(retrySummary.total == 1)
        #expect(retrySummary.resolved == 1)
        #expect(retrySummary.newlyFound == 1)
        #expect(retrySummary.stillFailed == 0)

        let remainingFailed = try await repo.loadAllScanLogs(limit: 20).filter { $0.outcome == .failed }
        #expect(remainingFailed.isEmpty)
        let allDeals = try await repo.loadAllDeals()
        #expect(allDeals.count == 2)
    }

    @Test("IngestionEngine.ingestWeChatReplay runs Stage-1 triage recall injection, Stage-2 extraction, and advances per-talker cursors strictly below failed sortSeq")
    func ingestionEngineWeChatReplayPoolAndSafeCursorCeiling() async throws {
        let (repo, dir) = try makeTempRepo()
        defer { try? FileManager.default.removeItem(at: dir) }

        let accountID = "wx-test-acc"
        let talker = "123456@chatroom"
        let baseDate = Date(timeIntervalSince1970: 1_765_000_000)

        // Seed existing cursor at sortSeq=10 so replay advances cursor safely
        try await repo.advanceWeChatCursors([
            WeChatSyncCursor(
                accountID: accountID,
                talker: talker,
                lastSortSeq: 10,
                lastCreateTime: Int64(baseDate.timeIntervalSince1970) - 3600,
                lastServerID: 10,
                updatedAt: baseDate.addingTimeInterval(-3600)
            )
        ])

        // Seed one rescued False Negative for Stage-1 triage recall injection
        try await repo.recordAIFeedback(AIFeedbackRecord(
            snippet: "【交通银行】周五大润发满100立减20元券开抢",
            isDeal: true,
            issuerName: "交通银行",
            domain: .bank,
            offerKind: .reward,
            correctionKind: .rescuedFalseNegative,
            failedStage: .triage
        ))

        actor WXMockState {
            var observedRecall = 0
            func recordRecall(_ n: Int) { observedRecall = max(observedRecall, n) }
        }

        final class WeChatMockPipeline: OfferAIPipeline {
            let state = WXMockState()
            func checkAppleAIAvailability() -> AppleAIAvailabilityStatus { .unavailable(reason: "mock") }
            func isApplePCCAvailable() -> Bool { false }
            func testCloudConnection(settings: AppSettings, apiKey: String) async throws -> String { "OK" }
            func extractOCRAndQRCodes(from imageURLs: [URL]) async -> (ocrText: String, qrCodes: [DetectedQRCode]) { ("", []) }

            func triageChunk(
                items: [(sender: String, text: String)],
                settings: AppSettings,
                overrideMode: AIEngineMode?,
                recallExamples: [UserFeedbackExample]
            ) async -> TriageChunkOutcome {
                await state.recordRecall(recallExamples.count)
                return TriageChunkOutcome(results: items.map { item in
                    .success(item.text.contains("满100立减20") || item.text.contains("触发失败") || item.text.contains("满500返30"))
                })
            }

            func decide(
                input: DealAnalysisInput,
                activeDeals: [ActiveDealContextCard],
                scope: OfferDecisionScope,
                settings: AppSettings,
                overrideMode: AIEngineMode?,
                precomputedOCR: (ocrText: String, qrCodes: [DetectedQRCode])?
            ) async throws -> OfferDecisionEnvelope {
                if input.text.contains("触发失败") {
                    throw NSError(domain: "WXMock", code: 502, userInfo: [NSLocalizedDescriptionKey: "Gateway 502"])
                }
                let isBocom = input.text.contains("交通银行")
                let offer = DealAnalysisResult(
                    isDeal: true,
                    offerKind: .reward,
                    confidence: 0.94,
                    reason: "WeChat bundle deal",
                    issuerName: isBocom ? "交通银行" : "中国银行",
                    domain: .bank,
                    title: isBocom ? "周五大润发满100立减20" : "周末满500返30刷卡金",
                    benefitSummary: isBocom ? "满100立减20元" : "满500返30元",
                    providerName: "WXMock"
                )
                return OfferDecisionEnvelope(
                    decision: .createNew(offer: offer),
                    routingTier: .tier2Cloud,
                    executionTopology: .twoStageLocal,
                    confidence: offer.confidence,
                    providerName: offer.providerName
                )
            }

            func analyzeMileageSnapshot(account: MileageAccount, text: String, interceptedJSONBlobs: [String], imageURLs: [URL], settings: AppSettings) async -> ParsedMileageSnapshot {
                ParsedMileageSnapshot()
            }
            func replayFinalize(snapshot: RawExtractionSnapshot, settings: AppSettings, policy: PostValidationPolicy) -> DealAnalysisResult {
                DealAnalysisResult(isDeal: false, offerKind: .reward, confidence: 0, reason: "", issuerName: "", domain: .bank, title: "", benefitSummary: "")
            }
        }

        let pipeline = WeChatMockPipeline()
        let engine = IngestionEngine(repository: repo, aiPipeline: pipeline)
        let reader = WeChatDatabaseReader()
        var settings = AppSettings()
        settings.aiEngineMode = .cloudAPI
        settings.cloudConcurrency = 4

        // Four messages from different senders (separate bundles) with ascending sortSeq:
        // seq 20: noise (rejected by Stage-1) -> OK
        // seq 30: deal (Bocom) -> OK -> safe cursor ceiling should advance to 30!
        // seq 40: flaky deal -> FAILS -> cursor MUST NOT cross 40!
        // seq 50: deal (BOC) -> OK (completed out of order / after failure, still persisted, cursor held at 30)
        let messages = [
            WeChatDecodedMessage(
                sourceMessageID: "wx:\(talker):20",
                talker: talker,
                talkerDisplayName: "羊毛交流群",
                talkerCategory: .group,
                senderUsername: "u1",
                senderDisplayName: "群友A",
                sortSeq: 20,
                serverID: 20,
                createTime: baseDate.addingTimeInterval(60),
                msgType: 1,
                textContent: "早安大家"
            ),
            WeChatDecodedMessage(
                sourceMessageID: "wx:\(talker):30",
                talker: talker,
                talkerDisplayName: "羊毛交流群",
                talkerCategory: .group,
                senderUsername: "u2",
                senderDisplayName: "群友B",
                sortSeq: 30,
                serverID: 30,
                createTime: baseDate.addingTimeInterval(300),
                msgType: 1,
                textContent: "【交通银行】周五大润发满100立减20元券开抢"
            ),
            WeChatDecodedMessage(
                sourceMessageID: "wx:\(talker):40",
                talker: talker,
                talkerDisplayName: "羊毛交流群",
                talkerCategory: .group,
                senderUsername: "u3",
                senderDisplayName: "群友C",
                sortSeq: 40,
                serverID: 40,
                createTime: baseDate.addingTimeInterval(600),
                msgType: 1,
                textContent: "【招商银行】触发失败测试活动"
            ),
            WeChatDecodedMessage(
                sourceMessageID: "wx:\(talker):50",
                talker: talker,
                talkerDisplayName: "羊毛交流群",
                talkerCategory: .group,
                senderUsername: "u4",
                senderDisplayName: "群友D",
                sortSeq: 50,
                serverID: 50,
                createTime: baseDate.addingTimeInterval(900),
                msgType: 1,
                textContent: "【中国银行】周末满500返30刷卡金"
            )
        ]

        let summary = await engine.ingestWeChatReplay(
            messages: messages,
            account: nil,
            accountID: accountID,
            weChatConfig: WeChatSyncConfig(),
            reader: reader,
            rescanMode: .unscannedAndFailed,
            settings: settings,
            fallbackProviderName: "WXMock"
        )

        #expect(summary.totalBundles == 4)
        #expect(summary.found == 2)
        #expect(summary.failed == 1)
        #expect(summary.wasCancelled == false)
        #expect(await pipeline.state.observedRecall >= 1)

        // Cursor must advance to 30 (strictly below failed sortSeq 40, NOT 50!)
        let cursors = try await repo.loadWeChatCursors(accountID: accountID)
        #expect(cursors[talker]?.lastSortSeq == 30)

        // Stage-1 rejected bundle should carry stateAction == .reject in ScanLogEntry
        let logs = try await repo.loadAllScanLogs(limit: 20)
        let noiseLog = logs.first { $0.sourceMessageID == "wx:\(talker):20" }
        #expect(noiseLog?.outcome == .notDeal)
        #expect(noiseLog?.stateAction == .reject)
    }

    @Test("DealRadarCore stays completely WebKit-free and injects URLMetadataFetcher / AirlineMileageDirectClient via protocols")
    func coreIsWebKitFreeAndInjectsWebIngestionProtocols() async throws {
        // 1. Static source-tree boundary invariant: zero WebKit / AirlineWebScraper / URLMetadataService in DealRadarCore.
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let coreDir = repoRoot.appendingPathComponent("Sources/DealRadarCore", isDirectory: true)
        let enumerator = try #require(FileManager.default.enumerator(at: coreDir, includingPropertiesForKeys: nil))
        var coreSwiftCount = 0
        while let url = enumerator.nextObject() as? URL {
            guard url.pathExtension == "swift" else { continue }
            coreSwiftCount += 1
            let src = try String(contentsOf: url, encoding: .utf8)
            #expect(!src.contains("import WebKit"), "Unexpected `import WebKit` in \(url.lastPathComponent)")
            #expect(!src.contains("AirlineWebScraper"), "Unexpected `AirlineWebScraper` in \(url.lastPathComponent)")
            #expect(!src.contains("URLMetadataService"), "Unexpected `URLMetadataService` in \(url.lastPathComponent)")
        }
        #expect(coreSwiftCount >= 25)

        // 2. Protocol-injected URLMetadataFetcher & AirlineMileageDirectClient run cleanly without WebKit.
        struct StubURLFetcher: URLMetadataFetcher {
            func isMostlyBareURL(_ text: String) -> Bool { text.hasPrefix("https://") }
            func extractFirstURL(from text: String) -> URL? { URL(string: text) }
            func fetchMetadata(for url: URL) async -> FetchedURLMetadata {
                FetchedURLMetadata(
                    originalURL: url.absoluteString,
                    finalURL: url.absoluteString,
                    title: "招行十元风暴",
                    description: "满1万领50元刷卡金",
                    bodySnippet: "招商银行信用卡12月消费达标活动，累计满1万元即可领取50元刷卡金。",
                    isOpaqueAppRedirect: false
                )
            }
        }

        struct StubDirectClient: AirlineMileageDirectClient {
            func directAPIEndpointCount(for credential: AirlineAuthSessionCredential) -> Int { 2 }
            func isDueForScheduledRefresh(credential: AirlineAuthSessionCredential, intervalHours: Int, now: Date) -> Bool { true }
            func refreshDirectly(for account: MileageAccount, credentialOverride: AirlineAuthSessionCredential?) async -> AirlineDirectAPIRefreshOutcome {
                .success(
                    snapshot: ParsedMileageSnapshot(
                        availableBalance: 88_800,
                        qualifyingSegments: 22,
                        summaryNote: "Stub Direct API"
                    ),
                    endpointCount: 2,
                    elapsedMs: 42
                )
            }
        }

        let (repo, dir) = try makeTempRepo()
        defer { try? FileManager.default.removeItem(at: dir) }

        let stubDeal = DealAnalysisResult(
            isDeal: true,
            offerKind: .reward,
            confidence: 0.95,
            reason: "Enriched bare URL",
            issuerName: "招商银行",
            domain: .bank,
            title: "招行十元风暴",
            benefitSummary: "满1万领50元刷卡金",
            providerName: "Mock"
        )
        let mockPipeline = MockOfferAIPipeline(stubbedResult: stubDeal)
        let engine = IngestionEngine(
            repository: repo,
            aiPipeline: mockPipeline,
            urlMetadataFetcher: StubURLFetcher()
        )
        let ingestOutcome = try await engine.ingest(
            RawIngestEnvelope(sender: "手动录入", text: "https://cmbchina.com/offer/10", sourceKind: .manualPaste),
            settings: AppSettings(),
            options: .manualQuickImport
        )
        #expect(ingestOutcome.didEnrichBareURL == true)
        #expect(ingestOutcome.insertedDeals.count == 1)

        let account = MileageAccount(
            issuerName: "中国国航",
            programName: "凤凰知音",
            verifiedBalance: 50_000,
            verifiedAsOf: Date().addingTimeInterval(-3600)
        )
        let saved = try await repo.upsertMileageAccount(account)
        let mileageService = MileageOperationsService(
            repository: repo,
            aiPipeline: mockPipeline,
            directClient: StubDirectClient()
        )
        let refreshResult = await mileageService.refreshAccountDirectly(accountID: saved.id)
        #expect(refreshResult.updatedAccount?.verifiedBalance == 88_800)
        #expect(refreshResult.mileageGain == 38_800)
    }
}
