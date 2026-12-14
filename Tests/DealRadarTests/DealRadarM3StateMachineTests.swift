import DealRadarAI
import DealRadarCore
import DealRadarDomain
@testable import DealRadarEval
import Foundation
import Testing

private actor StubDecisionCounter {
    var calls: Int = 0
    func increment() { calls += 1 }
}

private final class StubStatePipeline: OfferAIPipeline {
    let counter = StubDecisionCounter()
    let stubbedEnvelope: OfferDecisionEnvelope

    init(stubbedEnvelope: OfferDecisionEnvelope) {
        self.stubbedEnvelope = stubbedEnvelope
    }

    func checkAppleAIAvailability() -> AppleAIAvailabilityStatus {
        .available(modelName: "Stub", supportsVision: true, contextSize: 8192)
    }
    func isApplePCCAvailable() -> Bool { false }
    func testCloudConnection(settings: AppSettings, apiKey: String) async throws -> String { "OK" }
    func extractOCRAndQRCodes(from imageURLs: [URL]) async -> (ocrText: String, qrCodes: [DetectedQRCode]) { ("", []) }
    func triageChunk(items: [(sender: String, text: String)], settings: AppSettings, overrideMode: AIEngineMode?, recallExamples: [UserFeedbackExample]) async -> TriageChunkOutcome {
        TriageChunkOutcome(results: items.map { _ in .success(true) })
    }
    func decide(input: DealAnalysisInput, activeDeals: [ActiveDealContextCard], scope: OfferDecisionScope, settings: AppSettings, overrideMode: AIEngineMode?, precomputedOCR: (ocrText: String, qrCodes: [DetectedQRCode])?) async throws -> OfferDecisionEnvelope {
        await counter.increment()
        return stubbedEnvelope
    }
    func analyzeMileageSnapshot(account: MileageAccount, text: String, interceptedJSONBlobs: [String], imageURLs: [URL], settings: AppSettings) async -> ParsedMileageSnapshot {
        ParsedMileageSnapshot()
    }
    func replayFinalize(snapshot: RawExtractionSnapshot, settings: AppSettings, policy: PostValidationPolicy) -> DealAnalysisResult {
        DealAnalysisResult(isDeal: false, offerKind: .reward, confidence: 0, reason: "", issuerName: "", domain: .bank, title: "", benefitSummary: "")
    }
}

@Suite("M3 Unified Active-Deal RAG State Machine, Guard Stage & Cascade Routing Tests")
struct DealRadarM3StateMachineTests {

    private func makeTempRepo() throws -> (DealRepository, URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("dealradar-m3-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let repo = try DealRepository(
            databaseURL: dir.appendingPathComponent("deals.sqlite"),
            attachmentsDirectoryURL: dir.appendingPathComponent("Attachments", isDirectory: true)
        )
        return (repo, dir)
    }

    // MARK: - 1. ActiveDealContextRetriever (<1ms SQLite Top-4 D1..D4)

    @Test("ActiveDealContextRetriever ranks same-issuer active campaigns first and assigns compact D1..D4 aliases")
    func activeDealContextRetrieverRanksAndAssignsShortAliases() async throws {
        let (repo, dir) = try makeTempRepo()
        defer { try? FileManager.default.removeItem(at: dir) }

        let now = Date()
        let cmbCampaign = DealItem(
            offerKind: .campaign,
            campaign: CampaignDetails(
                recurrence: .monthly,
                progressUnit: .cny,
                currentValue: 5_000,
                targetValue: 20_000,
                rewardDescription: "88元刷卡金",
                periodKey: "2026-12"
            ),
            issuerName: "招商银行",
            domain: .bank,
            title: "12月消费达标礼满20000元返88元刷卡金",
            benefitSummary: "满2万返88元刷卡金",
            actionEntries: [ActionEntry(kind: .link, label: "报名链接", value: "https://cmbchina.com/dec20k", verifiedInSource: true)],
            discoveredAt: now
        )
        let cmbReward = DealItem(
            offerKind: .reward,
            issuerName: "招商银行",
            domain: .bank,
            title: "掌上生活周五美食立减50元",
            benefitSummary: "满100减50",
            discoveredAt: now.addingTimeInterval(-3600)
        )
        let icbcCampaign = DealItem(
            offerKind: .campaign,
            campaign: CampaignDetails(progressUnit: .cny, targetValue: 10_000, rewardDescription: "50元立减金"),
            issuerName: "中国工商银行",
            domain: .bank,
            title: "12月工行满1万返50",
            benefitSummary: "满1万返50",
            discoveredAt: now
        )

        _ = try await repo.upsertLocalDeal(cmbCampaign, origin: .localIngestion)
        _ = try await repo.upsertLocalDeal(cmbReward, origin: .localIngestion)
        _ = try await repo.upsertLocalDeal(icbcCampaign, origin: .localIngestion)

        let retriever = ActiveDealContextRetriever(repository: repo)
        let cards = await retriever.retrieveTopCandidates(
            sender: "95555",
            text: "【招商银行】您的12月消费达标礼当前已累计消费12500元，距20000元还差7500元。",
            receivedAt: now,
            limit: 4
        )

        #expect(cards.count == 2)
        #expect(cards[0].alias == "D1")
        #expect(cards[0].dealID == cmbCampaign.id)
        #expect(cards[0].issuerName == "招商银行")
        #expect(cards[1].alias == "D2")
        #expect(cards[1].dealID == cmbReward.id)
        // ICBC must be excluded when sender/text explicitly ground to CMB
        #expect(!cards.contains(where: { $0.dealID == icbcCampaign.id }))
        #expect(cards[0].promptLine.contains("D1 | 招商银行"))
    }

    // MARK: - 2. Stage-6 StateTransitionGuardStage (All 4 Hard Anti-Corruption Invariants)

    @Test("StateTransitionGuardStage enforces unknown-alias, cross-issuer, conflicting-code, cross-period, and low-confidence progress guards")
    func stateTransitionGuardAllFourInvariants() {
        let now = ISO8601DateFormatter().date(from: "2026-12-10T10:00:00+08:00")!
        let existingID = UUID()
        let cmbCard = ActiveDealContextCard(
            alias: "D1",
            dealID: existingID,
            issuerName: "招商银行",
            domain: .bank,
            offerKind: .campaign,
            title: "12月消费满20000返88元",
            periodKey: "2026-12",
            progressUnit: .cny,
            currentValue: 5000,
            targetValue: 20_000,
            verifiedCodes: ["CMB-OLD-1111"]
        )

        func makeOffer(issuer: String, code: String? = nil, target: Double = 20_000) -> DealAnalysisResult {
            DealAnalysisResult(
                isDeal: true,
                offerKind: .campaign,
                campaignDetails: CampaignDetails(progressUnit: .cny, targetValue: target, rewardDescription: "88元"),
                confidence: 0.92,
                reason: "ok",
                issuerName: issuer,
                domain: .bank,
                title: "消费满额返现",
                benefitSummary: "满额返现",
                actionEntries: code.map { [ActionEntry(kind: .couponCode, label: "兑换码", value: $0, verifiedInSource: true)] } ?? []
            )
        }

        // Invariant 1: Unknown alias ("D9") downgrades mergeInto -> createNew
        let input1 = DealAnalysisInput(sender: "95555", text: "【招商银行】消费返现", receivedAt: now)
        let facts1 = GroundedMessageFacts.extract(input: input1, ocrText: "")
        let env1 = OfferDecisionEnvelope(
            decision: .mergeInto(targetDealID: UUID(), targetAlias: "D9", delta: OfferMergeDelta(), fallbackOffer: makeOffer(issuer: "招商银行")),
            routingTier: .tier1Edge,
            executionTopology: .twoStageLocal,
            confidence: 0.9,
            providerName: "test"
        )
        let guarded1 = StateTransitionGuardStage.apply(to: env1, input: input1, facts: facts1, activeDeals: [cmbCard])
        #expect(guarded1.decision.actionKind == .createNew)
        #expect(guarded1.downgradedFromAction == .mergeInto)
        #expect(guarded1.validationTrace.contains(where: { $0.ruleID == "state_guard.unknown_alias" }))

        // Invariant 2: Cross-issuer merge (ICBC incoming -> CMB D1) downgrades to createNew
        let input2 = DealAnalysisInput(sender: "95588", text: "【中国工商银行】12月消费满20000元返88元", receivedAt: now)
        let facts2 = GroundedMessageFacts.extract(input: input2, ocrText: "")
        let env2 = OfferDecisionEnvelope(
            decision: .mergeInto(targetDealID: existingID, targetAlias: "D1", delta: OfferMergeDelta(), fallbackOffer: makeOffer(issuer: "中国工商银行")),
            routingTier: .tier1Edge,
            executionTopology: .twoStageLocal,
            confidence: 0.9,
            providerName: "test"
        )
        let guarded2 = StateTransitionGuardStage.apply(to: env2, input: input2, facts: facts2, activeDeals: [cmbCard])
        #expect(guarded2.decision.actionKind == .createNew)
        #expect(guarded2.validationTrace.contains(where: { $0.ruleID == "state_guard.cross_issuer_mismatch" }))

        // Invariant 3: Conflicting verified coupon code downgrades mergeInto -> createNew
        let input3 = DealAnalysisInput(sender: "95555", text: "【招商银行】您的新兑换码 CMB-NEW-9999", receivedAt: now)
        let facts3 = GroundedMessageFacts.extract(input: input3, ocrText: "")
        let delta3 = OfferMergeDelta(newActionEntries: [ActionEntry(kind: .couponCode, label: "兑换码", value: "CMB-NEW-9999", verifiedInSource: true)])
        let env3 = OfferDecisionEnvelope(
            decision: .mergeInto(targetDealID: existingID, targetAlias: "D1", delta: delta3, fallbackOffer: makeOffer(issuer: "招商银行", code: "CMB-NEW-9999")),
            routingTier: .tier1Edge,
            executionTopology: .twoStageLocal,
            confidence: 0.9,
            providerName: "test"
        )
        let guarded3 = StateTransitionGuardStage.apply(to: env3, input: input3, facts: facts3, activeDeals: [cmbCard])
        #expect(guarded3.decision.actionKind == .createNew)
        #expect(guarded3.validationTrace.contains(where: { $0.ruleID == "state_guard.conflicting_coupon_code" }))

        // Invariant 4a: Cross-period merge (2027年1月 -> 2026-12 D1) downgrades to createNew
        let input4 = DealAnalysisInput(sender: "95555", text: "【招商银行】2027年1月消费达标礼满20000返88元", receivedAt: now)
        let facts4 = GroundedMessageFacts.extract(input: input4, ocrText: "")
        let env4 = OfferDecisionEnvelope(
            decision: .mergeInto(targetDealID: existingID, targetAlias: "D1", delta: OfferMergeDelta(), fallbackOffer: makeOffer(issuer: "招商银行")),
            routingTier: .tier1Edge,
            executionTopology: .twoStageLocal,
            confidence: 0.9,
            providerName: "test"
        )
        let guarded4 = StateTransitionGuardStage.apply(to: env4, input: input4, facts: facts4, activeDeals: [cmbCard])
        #expect(guarded4.decision.actionKind == .createNew)
        #expect(guarded4.validationTrace.contains(where: { $0.ruleID == "state_guard.cross_period_conflict" }))

        // Invariant 4b: Low-confidence progressUpdate (< 0.72) marks requiresConfirmation = true
        let input5 = DealAnalysisInput(sender: "95555", text: "【招商银行】您的消费进度约 10000 元", receivedAt: now)
        let facts5 = GroundedMessageFacts.extract(input: input5, ocrText: "")
        let env5 = OfferDecisionEnvelope(
            decision: .progressUpdate(
                targetDealID: existingID,
                targetAlias: "D1",
                snapshot: OfferProgressSnapshot(currentValue: 10_000, confidence: 0.62)
            ),
            routingTier: .tier1Edge,
            executionTopology: .twoStageLocal,
            confidence: 0.62,
            providerName: "test"
        )
        let guarded5 = StateTransitionGuardStage.apply(to: env5, input: input5, facts: facts5, activeDeals: [cmbCard])
        if case .progressUpdate(_, _, let snap) = guarded5.decision {
            #expect(snap.requiresConfirmation == true)
        } else {
            Issue.record("Expected progressUpdate decision")
        }
        #expect(guarded5.validationTrace.contains(where: { $0.ruleID == "state_guard.low_confidence_progress_downgrade" }))
    }

    // MARK: - 3. RTT-Adaptive Topology Selection & CascadeRoutingBackend

    @Test("StateExecutionTopology selects twoStageLocal for Edge/LAN and singlePassCloud for Public Cloud; CascadeRoutingBackend escalates only gray/complex inputs")
    func rttAdaptiveTopologyAndCascadeRouting() async throws {
        var lanSettings = AppSettings()
        lanSettings.aiEngineMode = .cloudAPI
        lanSettings.cloudProvider = .openAICompatible
        lanSettings.cloudBaseURL = "http://127.0.0.1:8000/v1"
        #expect(StateExecutionTopology.recommended(for: lanSettings, mode: .appleOnDevice) == .twoStageLocal)
        #expect(StateExecutionTopology.recommended(for: lanSettings, mode: .cloudAPI) == .twoStageLocal)

        var cloudSettings = AppSettings()
        cloudSettings.aiEngineMode = .cloudAPI
        cloudSettings.cloudProvider = .anthropic
        cloudSettings.cloudBaseURL = "https://api.anthropic.com"
        #expect(StateExecutionTopology.recommended(for: cloudSettings, mode: .cloudAPI) == .singlePassCloud)

        // CascadeRoutingBackend: high-confidence Tier 1 stays offline without calling Tier 2
        let highConfEnv = OfferDecisionEnvelope(
            decision: .reject(intent: "other_noise", reason: "high-conf reject"),
            routingTier: .tier1Edge,
            executionTopology: .twoStageLocal,
            confidence: 0.94,
            providerName: "Tier1"
        )
        let grayConfEnv = OfferDecisionEnvelope(
            decision: .reject(intent: "other_noise", reason: "unsure"),
            routingTier: .tier1Edge,
            executionTopology: .twoStageLocal,
            confidence: 0.58,
            providerName: "Tier1"
        )
        let tier2CreateEnv = OfferDecisionEnvelope(
            decision: .createNew(offer: DealAnalysisResult(isDeal: true, offerKind: .reward, confidence: 0.96, reason: "t2", issuerName: "招商银行", domain: .bank, title: "T2立减", benefitSummary: "满100减30")),
            routingTier: .tier2Cloud,
            executionTopology: .twoStageLocal,
            confidence: 0.96,
            providerName: "Tier2"
        )

        let t1High = StubStatePipeline(stubbedEnvelope: highConfEnv)
        let t2Unused = StubStatePipeline(stubbedEnvelope: tier2CreateEnv)
        let cascadeOffline = CascadeRoutingBackend(tier1Pipeline: t1High, tier2Pipeline: t2Unused)

        // 1. Tier-0 pure transaction guard: 0 calls to both Tier 1 and Tier 2
        let pureTxn = DealAnalysisInput(sender: "95555", text: "【招商银行】您尾号0000信用卡12月10日消费300.00元，可用额度50000元。")
        let t0Result = try await cascadeOffline.decide(input: pureTxn, activeDeals: [], settings: lanSettings, overrideMode: nil, precomputedOCR: nil)
        #expect(t0Result.routingTier == .tier0Deterministic)
        #expect(await t1High.counter.calls == 0)
        #expect(await t2Unused.counter.calls == 0)

        // 2. High-confidence Tier 1: skips Tier 2 completely
        let promoInput = DealAnalysisInput(sender: "95555", text: "【招商银行】满100减30")
        let t1Res = try await cascadeOffline.decide(input: promoInput, activeDeals: [], settings: lanSettings, overrideMode: nil, precomputedOCR: nil)
        #expect(t1Res.routingTier == .tier1Edge)
        #expect(await t1High.counter.calls == 1)
        #expect(await t2Unused.counter.calls == 0)

        // 3. Gray-confidence Tier 1 (0.58) escalates to Tier 2 and records disagreement
        let t1Gray = StubStatePipeline(stubbedEnvelope: grayConfEnv)
        let t2Escalated = StubStatePipeline(stubbedEnvelope: tier2CreateEnv)
        final class DisagreementCollector: @unchecked Sendable {
            private let lock = NSLock()
            private var items: [CascadeDisagreementRecord] = []
            func append(_ r: CascadeDisagreementRecord) {
                lock.lock()
                items.append(r)
                lock.unlock()
            }
            var snapshot: [CascadeDisagreementRecord] {
                lock.lock()
                defer { lock.unlock() }
                return items
            }
        }
        let collector = DisagreementCollector()
        let cascadeEscalate = CascadeRoutingBackend(
            tier1Pipeline: t1Gray,
            tier2Pipeline: t2Escalated,
            onDisagreement: { collector.append($0) }
        )
        let t2Res = try await cascadeEscalate.decide(input: promoInput, activeDeals: [], settings: lanSettings, overrideMode: nil, precomputedOCR: nil)
        #expect(t2Res.routingTier == .tier2Cloud)
        #expect(t2Res.decision.actionKind == .createNew)
        #expect(await t1Gray.counter.calls == 1)
        #expect(await t2Escalated.counter.calls == 1)
        let loggedDisagreements = collector.snapshot
        #expect(loggedDisagreements.count == 1)
        #expect(loggedDisagreements[0].tier1Action == .reject)
        #expect(loggedDisagreements[0].tier2Action == .createNew)
    }

    // MARK: - 4. IngestionEngine.ingestWithStateMachine Atomic Commit (All 5 Actions)

    @Test("IngestionEngine.ingestWithStateMachine commits progressUpdate, mergeInto, and completeAndReward with bidirectional reward links")
    func ingestionEngineStateMachineAtomicCommit() async throws {
        let (repo, dir) = try makeTempRepo()
        defer { try? FileManager.default.removeItem(at: dir) }

        let now = Date()
        let baseCampaign = DealItem(
            offerKind: .campaign,
            campaign: CampaignDetails(
                recurrence: .monthly,
                progressUnit: .cny,
                currentValue: 4_000,
                targetValue: 20_000,
                rewardDescription: "88元刷卡金",
                periodKey: "2026-12"
            ),
            issuerName: "招商银行",
            domain: .bank,
            title: "12月消费达标礼满20000元返88元刷卡金",
            benefitSummary: "满2万返88元刷卡金",
            discoveredAt: now.addingTimeInterval(-86_400)
        )
        let (seededCampaign, _) = try await repo.upsertLocalDeal(baseCampaign, origin: .localIngestion)

        // 1. progressUpdate -> updates authoritative checkpoint in SQLite ledger
        let progressPipeline = StubStatePipeline(stubbedEnvelope: OfferDecisionEnvelope(
            decision: .progressUpdate(
                targetDealID: seededCampaign.id,
                targetAlias: "D1",
                snapshot: OfferProgressSnapshot(kind: .checkpoint, currentValue: 12_500, targetValue: 20_000, isCompleted: false, summaryNote: "已消费12500元", confidence: 0.95)
            ),
            routingTier: .tier1Edge,
            executionTopology: .twoStageLocal,
            confidence: 0.95,
            providerName: "StubSM"
        ))
        let engine1 = IngestionEngine(repository: repo, aiPipeline: progressPipeline)
        let (_, progressOutcome) = try await engine1.ingestWithStateMachine(
            RawIngestEnvelope(sender: "95555", text: "【招商银行】已累计消费12500元", receivedAt: now, sourceKind: .messages, sourceMessageID: "sm-prog-1"),
            settings: AppSettings()
        )
        #expect(progressOutcome.mergedDeals.first?.campaign?.currentValue == 12_500)

        // 2. mergeInto -> appends new verified link & companion source while keeping 12,500 progress intact!
        let mergePipeline = StubStatePipeline(stubbedEnvelope: OfferDecisionEnvelope(
            decision: .mergeInto(
                targetDealID: seededCampaign.id,
                targetAlias: "D1",
                delta: OfferMergeDelta(
                    additionalConditions: ["限主卡持卡人"],
                    newActionEntries: [ActionEntry(kind: .link, label: "直达链接", value: "https://cmbchina.com/direct", verifiedInSource: true)],
                    note: "微信群补充直达链接"
                ),
                fallbackOffer: DealAnalysisResult(isDeal: true, offerKind: .campaign, confidence: 0.9, reason: "", issuerName: "招商银行", domain: .bank, title: "", benefitSummary: "")
            ),
            routingTier: .tier1Edge,
            executionTopology: .twoStageLocal,
            confidence: 0.92,
            providerName: "StubSM"
        ))
        let engine2 = IngestionEngine(repository: repo, aiPipeline: mergePipeline)
        let (_, mergeOutcome) = try await engine2.ingestWithStateMachine(
            RawIngestEnvelope(sender: "wx_group", text: "补充链接 https://cmbchina.com/direct", receivedAt: now.addingTimeInterval(60), sourceKind: .wechat, sourceMessageID: "sm-merge-1"),
            settings: AppSettings()
        )
        let merged = try #require(mergeOutcome.mergedDeals.first)
        #expect(merged.campaign?.currentValue == 12_500)
        #expect(merged.actionEntries.contains(where: { $0.value == "https://cmbchina.com/direct" }))
        #expect(merged.associatedSources.count == 1)

        // 3. completeAndReward -> advances campaign to .completed and links new reward deal!
        let rewardOffer = DealAnalysisResult(
            isDeal: true,
            offerKind: .reward,
            isCompletionNotice: true,
            confidence: 0.97,
            reason: "达标奖励",
            issuerName: "招商银行",
            domain: .bank,
            title: "88元刷卡金兑换码",
            benefitSummary: "88元刷卡金",
            actionEntries: [ActionEntry(kind: .couponCode, label: "兑换码", value: "CMB-WIN-8826", verifiedInSource: true)],
            providerName: "StubSM"
        )
        let completePipeline = StubStatePipeline(stubbedEnvelope: OfferDecisionEnvelope(
            decision: .completeAndReward(
                targetDealID: seededCampaign.id,
                targetAlias: "D1",
                completionNote: "已达标20000元档位",
                newReward: rewardOffer
            ),
            routingTier: .tier1Edge,
            executionTopology: .twoStageLocal,
            confidence: 0.97,
            providerName: "StubSM"
        ))
        let engine3 = IngestionEngine(repository: repo, aiPipeline: completePipeline)
        let (_, completeOutcome) = try await engine3.ingestWithStateMachine(
            RawIngestEnvelope(sender: "95555", text: "【招商银行】恭喜达标！兑换码 CMB-WIN-8826", receivedAt: now.addingTimeInterval(120), sourceKind: .messages, sourceMessageID: "sm-comp-1"),
            settings: AppSettings()
        )
        let newReward = try #require(completeOutcome.insertedDeals.first)
        let completedCampaign = try #require(completeOutcome.autoCompletedCampaigns.first)
        #expect(completedCampaign.campaignLifecycle == CampaignLifecycle.completed)
        #expect(completedCampaign.campaign?.linkedRewardDealIDs.contains(newReward.id) == true)
    }

    // MARK: - 5. state_machine_v1.jsonl Fixture Validity & Self-Check

    @Test("EvalFixtures/state_machine_v1.jsonl covers all 5 actions, is PII-clean, and passes Oracle/Null self-check")
    func stateMachineFixtureValidationAndSelfCheck() throws {
        let fixtureURL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("EvalFixtures/state_machine_v1.jsonl")
        let cases = try EvalFixtureLoader.loadStateMachineCases(from: fixtureURL)
        #expect(cases.count == 16)

        let validation = EvalFixtureLoader.validateStateMachine(cases)
        #expect(validation.isValid, "Validation issues: dupes=\(validation.duplicateIDs) pii=\(validation.piiLeaks) schema=\(validation.schemaErrors)")
        for action in OfferDecisionActionKind.allCases {
            #expect(validation.actionCounts[action, default: 0] >= 3, "Expected >=3 cases for \(action.rawValue)")
        }

        let selfCheck = EvalScorer.runStateMachineSelfCheck(cases: cases)
        #expect(selfCheck.passed, "Self-check issues: \(selfCheck.issues)")
    }

    @Test("Unified single-track ingest routes manualQuickImport .mergeInto to duplicatePairs and commits heterogeneous multi-card decisions")
    func unifiedSingleTrackQuickImportDuplicateAndMultiCardDecisions() async throws {
        let (repo, dir) = try makeTempRepo()
        defer { try? FileManager.default.removeItem(at: dir) }

        let now = Date()
        let existingCampaign = DealItem(
            offerKind: .campaign,
            campaign: CampaignDetails(
                recurrence: .monthly,
                progressUnit: .cny,
                currentValue: 4000,
                targetValue: 20_000,
                rewardDescription: "100元刷卡金"
            ),
            issuerName: "招商银行",
            domain: .bank,
            title: "招行12月消费满2万返100元",
            benefitSummary: "满2万返100元刷卡金",
            sourceKind: .messages,
            sender: "95555",
            rawText: "【招商银行】12月消费满2万元返100元刷卡金",
            discoveredAt: now.addingTimeInterval(-86_400)
        )
        _ = try await repo.upsertLocalDeal(existingCampaign, origin: .localIngestion)

        // 1. manualQuickImport (`.reportDuplicate`) converts state-machine `.mergeInto` into duplicatePairs without mutating DB.
        let mergeFallback = DealAnalysisResult(
            isDeal: true,
            offerKind: .campaign,
            confidence: 0.94,
            reason: "与已有活动相同",
            issuerName: "招商银行",
            domain: .bank,
            title: "招行12月刷2万送100",
            benefitSummary: "满2万返100元",
            providerName: "Stub"
        )
        let mergeStub = StubStatePipeline(stubbedEnvelope: OfferDecisionEnvelope(
            decision: .mergeInto(
                targetDealID: existingCampaign.id,
                targetAlias: "D1",
                delta: OfferMergeDelta(note: "微信群复述同一活动"),
                fallbackOffer: mergeFallback
            ),
            routingTier: .tier1Edge,
            executionTopology: .twoStageLocal,
            confidence: 0.94,
            providerName: "Stub"
        ))
        let quickEngine = IngestionEngine(repository: repo, aiPipeline: mergeStub)
        let quickOutcome = try await quickEngine.ingest(
            RawIngestEnvelope(
                sender: "手动录入",
                text: "招行12月刷2万送100刷卡金",
                receivedAt: now,
                sourceKind: .manualPaste
            ),
            settings: AppSettings(),
            options: .manualQuickImport,
            now: now
        )
        #expect(quickOutcome.insertedDeals.isEmpty)
        #expect(quickOutcome.mergedDeals.isEmpty)
        #expect(quickOutcome.duplicateMatches.count == 1)
        #expect(quickOutcome.duplicatePairs.count == 1)
        #expect(quickOutcome.duplicatePairs.first?.existing.id == existingCampaign.id)

        // 2. Heterogeneous multi-card commit: Card 1 creates a new ICBC reward while Card 2 updates CMB campaign progress.
        final class MultiCardStubPipeline: OfferAIPipeline {
            let targetCampaignID: UUID
            init(targetCampaignID: UUID) { self.targetCampaignID = targetCampaignID }
            func checkAppleAIAvailability() -> AppleAIAvailabilityStatus { .unavailable(reason: "stub") }
            func isApplePCCAvailable() -> Bool { false }
            func testCloudConnection(settings: AppSettings, apiKey: String) async throws -> String { "OK" }
            func extractOCRAndQRCodes(from imageURLs: [URL]) async -> (ocrText: String, qrCodes: [DetectedQRCode]) { ("", []) }
            func triageChunk(items: [(sender: String, text: String)], settings: AppSettings, overrideMode: AIEngineMode?, recallExamples: [UserFeedbackExample]) async -> TriageChunkOutcome {
                TriageChunkOutcome(results: items.map { _ in .success(true) })
            }
            func decide(input: DealAnalysisInput, activeDeals: [ActiveDealContextCard], scope: OfferDecisionScope, settings: AppSettings, overrideMode: AIEngineMode?, precomputedOCR: (ocrText: String, qrCodes: [DetectedQRCode])?) async throws -> OfferDecisionEnvelope {
                OfferDecisionEnvelope(decision: .reject(intent: "other_noise", reason: "unused"), routingTier: .tier1Edge, executionTopology: .twoStageLocal, confidence: 0.5, providerName: "Stub")
            }
            func decideMultiple(input: DealAnalysisInput, activeDealsProvider: @escaping @Sendable (DealAnalysisInput, String) async -> [ActiveDealContextCard], settings: AppSettings, overrideMode: AIEngineMode?, precomputedOCR: (ocrText: String, qrCodes: [DetectedQRCode])?) async throws -> [OfferDecisionEnvelope] {
                let card2Input = DealAnalysisInput(
                    sender: input.sender,
                    text: "招商银行12月消费满2万已累计15000元",
                    receivedAt: input.receivedAt,
                    sourceKind: input.sourceKind
                )
                let retrieved = await activeDealsProvider(card2Input, "")
                let expectedID = self.targetCampaignID
                #expect(retrieved.contains(where: { $0.dealID == expectedID }))
                let icbcOffer = DealAnalysisResult(
                    isDeal: true,
                    offerKind: .reward,
                    confidence: 0.95,
                    reason: "工行新立减金",
                    issuerName: "中国工商银行",
                    domain: .bank,
                    title: "工行微信立减金20元",
                    benefitSummary: "满100立减20元",
                    providerName: "MultiStub"
                )
                return [
                    OfferDecisionEnvelope(
                        decision: .createNew(offer: icbcOffer),
                        routingTier: .tier2Cloud,
                        executionTopology: .twoStageLocal,
                        confidence: 0.95,
                        providerName: "MultiStub"
                    ),
                    OfferDecisionEnvelope(
                        decision: .progressUpdate(
                            targetDealID: targetCampaignID,
                            targetAlias: "D1",
                            snapshot: OfferProgressSnapshot(kind: .checkpoint, currentValue: 15_000, targetValue: 20_000, isCompleted: false, summaryNote: "已累计消费15000元", confidence: 0.93)
                        ),
                        routingTier: .tier2Cloud,
                        executionTopology: .twoStageLocal,
                        confidence: 0.93,
                        providerName: "MultiStub"
                    )
                ]
            }
            func analyzeMileageSnapshot(account: MileageAccount, text: String, interceptedJSONBlobs: [String], imageURLs: [URL], settings: AppSettings) async -> ParsedMileageSnapshot { ParsedMileageSnapshot() }
            func replayFinalize(snapshot: RawExtractionSnapshot, settings: AppSettings, policy: PostValidationPolicy) -> DealAnalysisResult {
                DealAnalysisResult(isDeal: false, offerKind: .reward, confidence: 0, reason: "", issuerName: "", domain: .bank, title: "", benefitSummary: "")
            }
        }

        let multiEngine = IngestionEngine(repository: repo, aiPipeline: MultiCardStubPipeline(targetCampaignID: existingCampaign.id))
        let multiOutcome = try await multiEngine.ingest(
            RawIngestEnvelope(
                sender: "羊毛群",
                text: "1. 工行满100立减20元\n2. 招商银行12月消费满2万已累计15000元",
                receivedAt: now,
                sourceKind: .wechat,
                sourceMessageID: "wx:multi-hetero-1"
            ),
            settings: AppSettings(),
            options: .wechatBundle,
            now: now
        )
        #expect(multiOutcome.insertedDeals.count == 1)
        #expect(multiOutcome.insertedDeals.first?.issuerName == "中国工商银行")
        #expect(multiOutcome.mergedDeals.count == 1)
        #expect(multiOutcome.mergedDeals.first?.id == existingCampaign.id)
        #expect(multiOutcome.mergedDeals.first?.campaign?.currentValue == 15_000)
        #expect(multiOutcome.scanLogEntry?.outcome == ScanOutcome.archived)
    }

    @Test("StateTransitionGuardStage downgrades cross-region, title-inferred cross-month, and title-inferred cross-tier merges to .createNew")
    func stateGuardBlocksCrossRegionCrossMonthAndCrossTierMerges() {
        let now = Date()

        // 1. Cross-region guard: 上海 vs 北京
        let shanghaiCard = ActiveDealContextCard(
            alias: "D1",
            dealID: UUID(),
            issuerName: "中国农业银行",
            domain: .bank,
            offerKind: .reward,
            title: "农行上海地区商超满100减30",
            benefitSummary: "上海地区指定商超满100元立减30元",
            regionScope: "上海"
        )
        let beijingOffer = DealAnalysisResult(
            isDeal: true,
            offerKind: .reward,
            confidence: 0.92,
            reason: "北京地区立减",
            issuerName: "中国农业银行",
            domain: .bank,
            title: "农行北京地区餐饮满100减30",
            benefitSummary: "北京地区指定餐饮满100元立减30元",
            regionScope: "北京",
            providerName: "Test"
        )
        let beijingInput = DealAnalysisInput(sender: "95599", text: "【中国农业银行】北京分行专属优惠：北京地区餐饮满100元立减30元", receivedAt: now)
        let beijingFacts = GroundedMessageFacts.extract(input: beijingInput, ocrText: "", detectedQRCodes: [])
        let guardedRegion = StateTransitionGuardStage.apply(
            to: OfferDecisionEnvelope(
                decision: .mergeInto(targetDealID: shanghaiCard.dealID, targetAlias: "D1", delta: OfferMergeDelta(), fallbackOffer: beijingOffer),
                routingTier: .tier1Edge,
                executionTopology: .twoStageLocal,
                confidence: 0.9,
                providerName: "Test"
            ),
            input: beijingInput,
            facts: beijingFacts,
            activeDeals: [shanghaiCard]
        )
        #expect(guardedRegion.decision.actionKind == .createNew)
        #expect(guardedRegion.validationTrace.contains(where: { $0.ruleID == "state_guard.cross_region_conflict" }))

        // 2. Title-inferred cross-month guard even when periodKey is nil
        let augCard = ActiveDealContextCard(
            alias: "D1",
            dealID: UUID(),
            issuerName: "招商银行",
            domain: .bank,
            offerKind: .campaign,
            title: "8月消费达标礼",
            benefitSummary: "8月累计消费满20000元赠88元刷卡金",
            expireDateISO: "2026-08-31"
        )
        let sepOffer = DealAnalysisResult(
            isDeal: true,
            offerKind: .campaign,
            confidence: 0.92,
            reason: "9月消费达标礼",
            issuerName: "招商银行",
            domain: .bank,
            title: "9月消费达标礼",
            benefitSummary: "9月累计消费满20000元赠88元刷卡金",
            providerName: "Test"
        )
        let sepInput = DealAnalysisInput(sender: "95555", text: "【招商银行】9月消费达标礼已开启！2026年9月1日至9月30日累计消费满20000元赠88元刷卡金。", receivedAt: now)
        let sepFacts = GroundedMessageFacts.extract(input: sepInput, ocrText: "", detectedQRCodes: [])
        let guardedMonth = StateTransitionGuardStage.apply(
            to: OfferDecisionEnvelope(
                decision: .mergeInto(targetDealID: augCard.dealID, targetAlias: "D1", delta: OfferMergeDelta(), fallbackOffer: sepOffer),
                routingTier: .tier1Edge,
                executionTopology: .twoStageLocal,
                confidence: 0.9,
                providerName: "Test"
            ),
            input: sepInput,
            facts: sepFacts,
            activeDeals: [augCard]
        )
        #expect(guardedMonth.decision.actionKind == .createNew)
        #expect(guardedMonth.validationTrace.contains(where: { $0.ruleID == "state_guard.cross_period_conflict" }))

        // 3. Title-inferred cross-tier guard even when targetValue is nil
        let tier5kCard = ActiveDealContextCard(
            alias: "D1",
            dealID: UUID(),
            issuerName: "中国工商银行",
            domain: .bank,
            offerKind: .campaign,
            title: "工行普惠消费满5000返30元",
            benefitSummary: "累计消费满5000元返30元刷卡金"
        )
        let tier20kOffer = DealAnalysisResult(
            isDeal: true,
            offerKind: .campaign,
            confidence: 0.92,
            reason: "白金卡2万档",
            issuerName: "中国工商银行",
            domain: .bank,
            title: "工行白金卡尊享满20000返120元",
            benefitSummary: "白金卡累计消费满20000元返120元刷卡金",
            providerName: "Test"
        )
        let tier20kInput = DealAnalysisInput(sender: "95588", text: "【中国工商银行】9月白金卡专享消费礼：累计消费满20000元返120元刷卡金。", receivedAt: now)
        let tier20kFacts = GroundedMessageFacts.extract(input: tier20kInput, ocrText: "", detectedQRCodes: [])
        let guardedTier = StateTransitionGuardStage.apply(
            to: OfferDecisionEnvelope(
                decision: .mergeInto(targetDealID: tier5kCard.dealID, targetAlias: "D1", delta: OfferMergeDelta(), fallbackOffer: tier20kOffer),
                routingTier: .tier1Edge,
                executionTopology: .twoStageLocal,
                confidence: 0.9,
                providerName: "Test"
            ),
            input: tier20kInput,
            facts: tier20kFacts,
            activeDeals: [tier5kCard]
        )
        #expect(guardedTier.decision.actionKind == .createNew)
        #expect(guardedTier.validationTrace.contains(where: { $0.ruleID == "state_guard.conflicting_campaign_target" }))
    }

    @Test("StateTransitionGuardStage enforces debit-vs-credit, reward voucher tier, and deterministic-first campaign target guards across actions")
    func stateGuardBlocksCardKindRewardTierAndDeterministicCampaignTarget() {
        let now = Date()

        // 1. Debit vs credit card mismatch blocked on .progressUpdate
        let debitCard = ActiveDealContextCard(
            alias: "D1",
            dealID: UUID(),
            issuerName: "中国建设银行",
            domain: .bank,
            offerKind: .reward,
            title: "建行储蓄卡微信绑卡首刷立减8元",
            benefitSummary: "借记卡首次绑定微信支付满10减8元"
        )
        let creditInput = DealAnalysisInput(
            sender: "95533",
            text: "【中国建设银行】建行龙卡信用卡美团专享：在美团App绑卡支付满50元立减15元。",
            receivedAt: now
        )
        let creditFacts = GroundedMessageFacts.extract(input: creditInput, ocrText: "", detectedQRCodes: [])
        let guardedCardKind = StateTransitionGuardStage.apply(
            to: OfferDecisionEnvelope(
                decision: .progressUpdate(
                    targetDealID: debitCard.dealID,
                    targetAlias: "D1",
                    snapshot: OfferProgressSnapshot(kind: .checkpoint, currentValue: 50, targetValue: 50, isCompleted: false, summaryNote: "", confidence: 0.9)
                ),
                routingTier: .tier1Edge,
                executionTopology: .twoStageLocal,
                confidence: 0.9,
                providerName: "Test"
            ),
            input: creditInput,
            facts: creditFacts,
            activeDeals: [debitCard]
        )
        #expect(guardedCardKind.decision.actionKind == .reject)
        #expect(guardedCardKind.validationTrace.contains(where: { $0.ruleID == "state_guard.card_kind_conflict" }))

        // 2. Reward voucher tier mismatch (满50减10 vs 满100减30) blocked on .mergeInto, while matching voucher (满60减20) passes
        let boc50Card = ActiveDealContextCard(
            alias: "D1",
            dealID: UUID(),
            issuerName: "中国银行",
            domain: .bank,
            offerKind: .reward,
            title: "中行信用卡微信立减金满50减10",
            benefitSummary: "微信支付满50元立减10元"
        )
        let boc100Offer = DealAnalysisResult(
            isDeal: true,
            offerKind: .reward,
            confidence: 0.9,
            reason: "大额立减金",
            issuerName: "中国银行",
            domain: .bank,
            title: "中行信用卡微信立减金满100减30",
            benefitSummary: "微信支付满100元立减30元",
            providerName: "Test"
        )
        let boc100Input = DealAnalysisInput(sender: "95566", text: "【中国银行】中秋大额微信立减金：单笔消费满100元立减30元。", receivedAt: now)
        let boc100Facts = GroundedMessageFacts.extract(input: boc100Input, ocrText: "", detectedQRCodes: [])
        let guardedVoucher = StateTransitionGuardStage.apply(
            to: OfferDecisionEnvelope(
                decision: .mergeInto(targetDealID: boc50Card.dealID, targetAlias: "D1", delta: OfferMergeDelta(), fallbackOffer: boc100Offer),
                routingTier: .tier1Edge,
                executionTopology: .twoStageLocal,
                confidence: 0.9,
                providerName: "Test"
            ),
            input: boc100Input,
            facts: boc100Facts,
            activeDeals: [boc50Card]
        )
        #expect(guardedVoucher.decision.actionKind == .createNew)
        #expect(guardedVoucher.validationTrace.contains(where: { $0.ruleID == "state_guard.conflicting_reward_voucher_tier" }))

        // 3. Colloquial multi-tier source text ("刷满5000给20元、刷满20000直接送88元") matches 20000 target without false downgrade
        let cmb20kCard = ActiveDealContextCard(
            alias: "D1",
            dealID: UUID(),
            issuerName: "招商银行",
            domain: .bank,
            offerKind: .campaign,
            title: "8月消费达标礼",
            benefitSummary: "累计消费满20000元赠88元刷卡金"
        )
        let cmbLowerFallback = DealAnalysisResult(
            isDeal: true,
            offerKind: .campaign,
            campaignDetails: CampaignDetails(progressUnit: .cny, targetValue: 5_000, rewardDescription: "20元"),
            confidence: 0.9,
            reason: "招行8月活动",
            issuerName: "招商银行",
            domain: .bank,
            title: "招行8月刷卡满额返88元活动",
            benefitSummary: "8月底前刷满2万返88元刷卡金",
            providerName: "Test"
        )
        let cmbInput = DealAnalysisInput(
            sender: "wx_group",
            text: "[微信海报转发] 招行8月消费达标活动别忘了报名！8月31日截止，刷满5000给20元、刷满20000直接送88元刷卡金。",
            receivedAt: now
        )
        let cmbFacts = GroundedMessageFacts.extract(input: cmbInput, ocrText: "", detectedQRCodes: [])
        let allowedCmb = StateTransitionGuardStage.apply(
            to: OfferDecisionEnvelope(
                decision: .mergeInto(targetDealID: cmb20kCard.dealID, targetAlias: "D1", delta: OfferMergeDelta(), fallbackOffer: cmbLowerFallback),
                routingTier: .tier1Edge,
                executionTopology: .twoStageLocal,
                confidence: 0.9,
                providerName: "Test"
            ),
            input: cmbInput,
            facts: cmbFacts,
            activeDeals: [cmb20kCard]
        )
        #expect(allowedCmb.decision.actionKind == .mergeInto)
    }

    @Test("OfferValidationPipeline rejects pure enrollment confirmation receipts during Stage-2 single-message extraction")
    func validationPipelineRejectsPureEnrollmentReceipts() {
        let now = Date()
        let receipts = [
            ("95555", "【招商银行】您已成功报名“8月消费达标礼”活动，无需重复报名，祝您用卡愉快！", "招商银行"),
            ("95516", "【中国银联】尊敬的持卡人，您尾号0000银联卡已成功登记参加境外返现活动，活动期间符合条件的交易将自动累计，无需再次登记。", "中国银联")
        ]
        for (sender, text, issuer) in receipts {
            let input = DealAnalysisInput(sender: sender, text: text, receivedAt: now)
            let result = OfferValidationPipeline.finalizeResult(
                isDeal: true,
                offerKindRaw: "campaign",
                recurrenceRaw: "monthly",
                recurrenceNote: "",
                progressUnitRaw: "cny",
                targetValue: 0,
                tiersSummary: [],
                rewardDescription: "",
                payoutTiming: "",
                isCompletionNotice: false,
                completedCampaignHint: "",
                confidence: 0.92,
                reason: "报名回执",
                domainRaw: "bank",
                issuerRaw: issuer,
                title: "消费达标礼",
                benefitSummary: "已成功报名",
                conditions: [],
                startTimeRaw: "",
                expireTimeRaw: "",
                rawTimeText: "",
                codes: [],
                links: [],
                participationGuide: "",
                detectedQRCodes: [],
                input: input,
                ocrText: "",
                settings: AppSettings(),
                providerName: "TestModel",
                policy: .bareMinimum
            )
            #expect(result.isDeal == false)
            #expect(result.validationTrace.contains(where: { $0.ruleID == "safety.pure_enrollment_receipt" }))
        }
    }
}
