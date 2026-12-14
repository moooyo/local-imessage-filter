import DealRadarAI
import DealRadarCore
import DealRadarDomain
@testable import DealRadarEval
import Foundation
import Testing

@Suite("M4 PolicyCompiler, Feedback-to-Recall Loop & ScanLog Audit Trace Tests")
struct DealRadarM4PolicyFeedbackAuditTests {

    private func makeTempRepo() throws -> (DealRepository, URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("dealradar-m4-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let repo = try DealRepository(
            databaseURL: dir.appendingPathComponent("deals.sqlite"),
            attachmentsDirectoryURL: dir.appendingPathComponent("Attachments", isDirectory: true)
        )
        return (repo, dir)
    }

    // MARK: - 1. Declarative PolicyCompiler & Fixture Coverage Audit

    @Test("PolicyCompiler compiles Triage, Router, and Extraction clauses from one registry and achieves 100% coverage across golden_v1 and holdout_v1")
    func policyCompilerCompilationAndFixtureCoverage() throws {
        #expect(PolicyCompiler.registry.count == 8)

        let triageClauses = PolicyCompiler.compileTriageClauses()
        let intentClauses = PolicyCompiler.compileIntentClassificationClauses(enabledLabels: "各大商业银行")
        let routerClauses = PolicyCompiler.compileRouterClauses(tier: .compact)
        let extractionClauses = PolicyCompiler.compileExtractionClauses(tier: .full)

        #expect(triageClauses.contains("【判 true（保留）】"))
        #expect(triageClauses.contains("已成功报名"))
        #expect(!triageClauses.contains("→ actionable_deal"))
        #expect(!triageClauses.contains("→ card_or_limit_ad"))
        #expect(intentClauses.allSatisfy { !$0.contains("→ card_or_limit_ad") && !$0.contains("→ actionable_deal") })
        #expect(routerClauses.contains("policy.actionable_completion_manual_claim"))
        #expect(extractionClauses.contains("auto_credited_notice"))

        let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        for fixtureName in ["golden_v1.jsonl", "holdout_v1.jsonl"] {
            let url = root.appendingPathComponent("EvalFixtures/\(fixtureName)")
            let cases = try EvalFixtureLoader.loadExtractionCases(from: url)
            let summary = EvalFixtureLoader.validate(cases, fixtureDirectory: url.deletingLastPathComponent(), auditImages: false)
            let observedIntents = Set(summary.messageTypeCounts.keys.compactMap { CanonicalMessageIntent.fromCloudMessageType($0) })
            let audit = PolicyCompiler.auditCoverage(
                observedIntents: observedIntents,
                hasActionableReward: summary.offerKindCounts[.reward, default: 0] > 0,
                hasActionableCampaign: summary.offerKindCounts[.campaign, default: 0] > 0,
                hasCompletionManualClaim: summary.completionNoticeCount > 0
            )
            #expect(audit.isComplete, "\(fixtureName) uncovered rules: \(audit.uncoveredRuleIDs)")
            #expect(audit.coveredRuleIDs.count == PolicyCompiler.registry.count)
        }
    }

    // MARK: - 2. ai_feedback_records v2 + SemanticFeedbackStore + Stage-1 Triage Fast Recall Loop

    @Test("Rescued False Negative persists with failedStage/offendingRuleID, surfaces via SemanticFeedbackStore into Stage-1 Triage tail, and aggregates rule hotspots")
    func falseNegativeRescueToTriageRecallAndMediumLoopHotspots() async throws {
        let (repo, dir) = try makeTempRepo()
        defer { try? FileManager.default.removeItem(at: dir) }

        // User rescues two False Negatives killed by a validation rule & Stage-1 Triage
        let fn1 = AIFeedbackRecord(
            snippet: "【平安银行】持卡人专属加油满200立减25元电子券已开放领取",
            isDeal: true,
            issuerName: "平安银行",
            domain: .bank,
            offerKind: .reward,
            correctionKind: .rescuedFalseNegative,
            failedStage: .triage,
            offendingRuleID: nil
        )
        let fn2 = AIFeedbackRecord(
            snippet: "【招商银行】积分叠加刷卡金活动：消费满3000元赠50元立减金",
            isDeal: true,
            issuerName: "招商银行",
            domain: .bank,
            offerKind: .campaign,
            correctionKind: .rescuedFalseNegative,
            failedStage: .validationRule,
            offendingRuleID: "routine_points_burn_reject"
        )
        let fn3 = AIFeedbackRecord(
            snippet: "【招商银行】周末积分加码赠30元刷卡金",
            isDeal: true,
            issuerName: "招商银行",
            domain: .bank,
            offerKind: .reward,
            correctionKind: .rescuedFalseNegative,
            failedStage: .validationRule,
            offendingRuleID: "routine_points_burn_reject"
        )
        let badMerge = AIFeedbackRecord(
            snippet: "【中国银行】星巴克新券码 BOC-9921",
            isDeal: true,
            issuerName: "中国银行",
            domain: .bank,
            offerKind: .reward,
            correctionKind: .revertedBadMerge,
            failedStage: .router
        )

        try await repo.recordAIFeedback(fn1)
        try await repo.recordAIFeedback(fn2)
        try await repo.recordAIFeedback(fn3)
        try await repo.recordAIFeedback(badMerge)

        let loaded = try await repo.loadAIFeedbackRecords(limit: 20)
        #expect(loaded.count == 4)
        #expect(loaded.contains(where: { $0.correctionKind == .rescuedFalseNegative && $0.failedStage == .triage }))
        #expect(loaded.contains(where: { $0.correctionKind == .revertedBadMerge && $0.failedStage == .router }))

        // Fast loop: SemanticFeedbackStore retrieves rescued FN for Stage-1 Triage User Prompt tail
        let store = SemanticFeedbackStore(repository: repo)
        let triageExamples = try await store.retrieveTriageRecallExamples(
            for: ["【平安银行】本周加油满200立减25元优惠券开放领取"],
            limit: 2
        )
        #expect(!triageExamples.isEmpty)
        #expect(triageExamples[0].issuerName == "平安银行")
        #expect(triageExamples[0].isFalseNegativeRescue == true)

        let tailBlock = OfferPromptBuilder.formatTriageRecallCorrectionsBlock(triageExamples)
        #expect(tailBlock.contains("<recall_corrections>"))
        #expect(tailBlock.contains("[漏召回纠正]"))
        #expect(tailBlock.contains("平安银行"))

        // Medium loop: offending rule hotspots aggregate counts descending for targeted ablate
        let hotspots = try await store.loadOffendingRuleHotspots(minCount: 2)
        #expect(hotspots.count == 1)
        #expect(hotspots[0].ruleID == "routine_points_burn_reject")
        #expect(hotspots[0].count == 2)
    }

    // MARK: - 3. ScanLogEntry Audit Observability Round-Trip (v11 Migration)

    @Test("ScanLogEntry persists and hydrates stateAction, routingTier, and RuleAuditEvent trace in SQLite")
    func scanLogAuditTraceRoundTripInSQLite() async throws {
        let (repo, dir) = try makeTempRepo()
        defer { try? FileManager.default.removeItem(at: dir) }

        let trace = [
            RuleAuditEvent(
                ruleID: "verbatim_action_backfill",
                stage: .actionVerification,
                action: .backfilled,
                field: "links",
                before: "[]",
                after: "[\"https://cmbchina.com/dec\"]",
                note: "Restored verbatim URL"
            ),
            RuleAuditEvent(
                ruleID: "state_guard.cross_issuer_mismatch",
                stage: .stateTransitionGuard,
                action: .overrodeField,
                field: "decision.action",
                before: "merge_into(D1:招商银行)",
                after: "create_new(中国工商银行)",
                note: "Blocked cross-issuer merge"
            )
        ]

        let entry = ScanLogEntry(
            sourceKind: .messages,
            sender: "95588",
            sourceMessageID: "m4-audit-log-1",
            contentHash: "hash-m4-1",
            snippet: "【中国工商银行】12月满2万返88",
            rawText: "【中国工商银行】12月满2万返88",
            outcome: .archived,
            aiReason: "已创建新活动",
            providerName: "Tier-1 Edge",
            stateAction: .createNew,
            routingTier: .tier1Edge,
            validationTrace: trace
        )

        try await repo.upsertScanLog(entry)
        let loaded = try await repo.loadAllScanLogs(limit: 10)
        let hydrated = try #require(loaded.first(where: { $0.id == entry.id }))

        #expect(hydrated.stateAction == .createNew)
        #expect(hydrated.routingTier == .tier1Edge)
        #expect(hydrated.validationTrace == trace)
    }

    @Test("AppSettings decodes enableCascadeRouting safely and liveMessages preset routes through Active-Deal State Machine")
    func cascadeSettingsRoundTripAndLiveMessagesStateMachineWiring() throws {
        // Legacy JSON missing enableCascadeRouting defaults safely to false
        let legacyJSON = Data(#"{"aiEngineMode":"cloudAPI"}"#.utf8)
        let decodedLegacy = try JSONDecoder().decode(AppSettings.self, from: legacyJSON)
        #expect(decodedLegacy.enableCascadeRouting == false)

        var updated = AppSettings()
        updated.enableCascadeRouting = true
        let encoded = try JSONEncoder().encode(updated)
        let roundTripped = try JSONDecoder().decode(AppSettings.self, from: encoded)
        #expect(roundTripped.enableCascadeRouting == true)

        #expect(IngestOptions.liveMessages.enableMultiOfferSplit == false)
        #expect(IngestOptions.remoteInbox.enableMultiOfferSplit == true)
        #expect(IngestOptions.wechatBundle.enableMultiOfferSplit == true)
        #expect(IngestOptions.iosShare.enableMultiOfferSplit == true)
        #expect(IngestOptions.manualQuickImport.enableMultiOfferSplit == true)
        #expect(IngestOptions.manualQuickImport.duplicatePolicy == .reportDuplicate)
    }

    @Test("Progress arithmetic reconciliation, PolicyCompiler live prompt wiring, and StateTransitionGuardStage enrollment-receipt protection")
    func progressArithmeticPolicyRuntimeWiringAndGuardHardening() throws {
        // 1. Progress arithmetic: percentage-only (65% copied as 65.0 -> 6500.0) & remaining-only (还差 2400 -> 5600.0)
        let rawPct = ProgressUpdateResult(currentValue: 65, targetValue: 10_000, isCompleted: false, summaryNote: "已完成65%")
        let fixedPct = OfferIntelligenceEngine.reconcileProgressArithmetic(
            parsed: rawPct,
            sourceText: "平安口袋银行进度条：本月消费返现任务目标 10000 元，当前已完成 65%，尚未达标。",
            effectiveTarget: 10_000
        )
        #expect(fixedPct.currentValue == 6500)

        let rawGap = ProgressUpdateResult(currentValue: nil, targetValue: 8000, isCompleted: false, summaryNote: "还差2400元")
        let fixedGap = OfferIntelligenceEngine.reconcileProgressArithmetic(
            parsed: rawGap,
            sourceText: "发现精彩任务提醒：本期消费目标 8000 元，您距离达标还差 2400 元，加油刷卡即可领 30 元刷卡金！",
            effectiveTarget: 8000
        )
        #expect(fixedGap.currentValue == 5600)

        // 2. PolicyCompiler compiled directly into live Triage, Extraction, and StateRouter prompts
        let settings = AppSettings()
        let triagePrompt = OfferPromptBuilder.buildTriageInstructions(settings: settings)
        let extractPrompt = OfferPromptBuilder.buildStaticSystemInstructions(settings: settings)
        let intentPrompt = OfferPromptBuilder.buildIntentClassificationInstructions(settings: settings, userHint: nil)
        #expect(triagePrompt.contains("PolicyCompiler"))
        #expect(extractPrompt.contains("PolicyCompiler"))
        #expect(intentPrompt.contains("PolicyCompiler"))

        // 3. Completion reward predicate recognizes claim-URL phrasing ("请在...点击 https://... 领取")
        #expect(OfferGuardPredicates.isUnmistakableCompletionRewardWithManualAction(
            sender: "AmericanExpress",
            sourceText: "【美国运通】恭喜您已完成12月境外消费挑战赛1000美元目标！50美元返现奖励已解锁，请在2027年1月10日前点击 https://example.invalid/amex-claim50 领取。"
        ))

        // 4. Enrollment receipt guard rejects malformed `.progressUpdate`
        let targetID = UUID()
        let card = ActiveDealContextCard(
            alias: "D1",
            dealID: targetID,
            issuerName: "中国建设银行",
            domain: .bank,
            offerKind: .campaign,
            title: "12月龙卡消费满10000元返50元立减金",
            benefitSummary: "满1万返50元",
            lifecycleSummary: "进行中",
            periodKey: "2026-12",
            progressUnit: .cny,
            currentValue: 0,
            targetValue: 10_000
        )
        let input = DealAnalysisInput(
            sender: "95533",
            text: "【中国建设银行】您已成功报名12月龙卡信用卡消费达标活动，请按规则参与。",
            sourceKind: .messages
        )
        let facts = GroundedMessageFacts.extract(input: input, ocrText: "", detectedQRCodes: [])
        let env = OfferDecisionEnvelope(
            decision: .progressUpdate(
                targetDealID: targetID,
                targetAlias: "D1",
                snapshot: OfferProgressSnapshot(currentValue: nil, isCompleted: false, summaryNote: "已报名", confidence: 0.85)
            ),
            routingTier: .tier1Edge,
            executionTopology: .twoStageLocal,
            confidence: 0.85,
            providerName: "test"
        )
        let guarded = StateTransitionGuardStage.apply(to: env, input: input, facts: facts, activeDeals: [card])
        #expect(guarded.decision.actionKind == .reject)
        #expect(guarded.validationTrace.contains(where: { $0.ruleID == "state_guard.enrollment_receipt_not_progress" }))
    }

    @Test("CascadeDisagreementRecord persists, queries, counts, and clears cleanly in SQLite (v12 migration)")
    func cascadeDisagreementSQLiteRoundTrip() async throws {
        let (repo, dir) = try makeTempRepo()
        defer { try? FileManager.default.removeItem(at: dir) }

        let older = CascadeDisagreementRecord(
            timestamp: Date(timeIntervalSince1970: 1_765_000_000),
            sourceSnippet: "【招商银行】消费满20000元返88元",
            tier1Action: .reject,
            tier1Confidence: 0.52,
            tier2Action: .createNew,
            tier2Confidence: 0.96,
            escalationReason: "tier1_gray_confidence:0.52"
        )
        let newer = CascadeDisagreementRecord(
            timestamp: Date(timeIntervalSince1970: 1_765_000_120),
            sourceSnippet: "【中国国航】活动截止延长至2027年1月15日",
            tier1Action: .progressUpdate,
            tier1Confidence: 0.68,
            tier2Action: .mergeInto,
            tier2Confidence: 0.94,
            escalationReason: "tier1_state_machine_active_deals_margin:0.68"
        )

        try await repo.recordCascadeDisagreement(older)
        try await repo.recordCascadeDisagreement(newer)

        #expect(await repo.countCascadeDisagreements() == 2)
        let loaded = try await repo.loadCascadeDisagreements(limit: 5)
        #expect(loaded.count == 2)
        #expect(loaded[0].tier1Action == .progressUpdate)
        #expect(loaded[0].tier2Action == .mergeInto)
        #expect(loaded[0].escalationReason == "tier1_state_machine_active_deals_margin:0.68")
        #expect(loaded[1].tier2Action == .createNew)

        try await repo.clearCascadeDisagreements()
        #expect(await repo.countCascadeDisagreements() == 0)
    }

    @Test("EvalHarvester.harvestFromRepository automatically harvests, PII-sanitizes, and deduplicates cascade_disagreements")
    func harvestIncludesCascadeDisagreementsWithSanitizationAndDedup() async throws {
        let (repo, dir) = try makeTempRepo()
        defer { try? FileManager.default.removeItem(at: dir) }

        try await repo.recordCascadeDisagreement(CascadeDisagreementRecord(
            sourceSnippet: "【招商银行】尾号9876卡12月累计消费满20000元返88元刷卡金，详询13812345678",
            tier1Action: .reject,
            tier1Confidence: 0.55,
            tier2Action: .createNew,
            tier2Confidence: 0.96,
            escalationReason: "tier1_gray_confidence:0.55"
        ))
        // Duplicate snippet should be deduplicated cleanly
        try await repo.recordCascadeDisagreement(CascadeDisagreementRecord(
            sourceSnippet: "【招商银行】尾号9876卡12月累计消费满20000元返88元刷卡金，详询13812345678",
            tier1Action: .reject,
            tier1Confidence: 0.50,
            tier2Action: .createNew,
            tier2Confidence: 0.95,
            escalationReason: "tier1_gray_confidence:0.50"
        ))

        let harvested = try await EvalHarvester.harvestFromRepository(repo, limit: 50)
        #expect(harvested.cascadeDisagreementsRead == 2)
        #expect(harvested.cases.count == 1)
        #expect(harvested.skippedDuplicateCount == 1)
        let draft = try #require(harvested.cases.first)
        #expect(draft.id.hasPrefix("cascade_"))
        #expect(draft.tags.contains("cascade_disagreement"))
        #expect(draft.tags.contains("t1_reject"))
        #expect(draft.tags.contains("t2_create_new"))
        #expect(draft.expected.isDeal == true)
        #expect(draft.expected.canonicalIssuerName == "招商银行")
        #expect(!draft.text.contains("13812345678"))
        #expect(!draft.text.contains("9876"))
    }

    @Test("CloudHTTPTransport enforces greedy temperature=0 and OfferTemporalParser backfills single-month campaign end-of-month expiry")
    func greedyTemperatureZeroAndSingleMonthEndOfMonthFallback() throws {
        let body = CloudHTTPTransport.buildOpenAICompatibleBody(
            model: "Qwen3.5-4B-8bit",
            systemPrompt: "sys",
            userPayload: "usr",
            maxTokens: 1024,
            isLocalOrLAN: true,
            responseFormatMode: .plain,
            schemaName: nil,
            jsonSchema: nil,
            includeQwenNoThinking: true,
            thinkingOptions: .disabled
        )
        #expect(body["temperature"] as? Int == 0)

        let anchor = ISO8601DateFormatter().date(from: "2026-10-03T10:00:00+08:00")!
        let octEnd = OfferTemporalParser.extractExplicitDeadlineDate(
            from: "【中国建设银行】10月消费达标礼：10月使用建行信用卡累计消费满12000元即赠50元美团外卖代金券，无需报名。",
            anchorDate: anchor
        )
        let cal = Calendar(identifier: .gregorian)
        let octComps = try #require(octEnd.map { cal.dateComponents([.year, .month, .day], from: $0) })
        #expect(octComps.year == 2026 && octComps.month == 10 && octComps.day == 31)

        // Undated completion reward without month phrasing remains nil
        let undated = OfferTemporalParser.extractExplicitDeadlineDate(
            from: "【厦门航空】恭喜您在“白鹭秋日飞行挑战”中已达标，1500白鹭积分奖励已解锁，请登录厦航App点击领取。",
            anchorDate: anchor
        )
        #expect(undated == nil)
    }

    @Test("Three-layer ChannelProfile adapts prompts per channel, trusts Official Account senders, and removes @chatroom hacks from Offer Kernel")
    func channelAdaptivePromptsGroundingAndKernelIsolation() {
        // 1. Inference across SMS, WeChat group, WeChat subscription, and manual
        #expect(ChannelProfile.infer(sourceKind: .messages, text: "【招商银行】满100减20") == .sms)
        #expect(ChannelProfile.infer(sourceKind: .wechat, sourceMessageID: "wx:123@chatroom:1", text: "群友爆料") == .wechatGroup)
        #expect(ChannelProfile.infer(sourceKind: .wechat, sourceMessageID: "wx:gh_cmb:1", text: "周三五折") == .wechatSubscription)
        #expect(ChannelProfile.infer(sourceKind: .wechat, text: "【微信订阅号：招商银行信用卡】本月活动") == .wechatSubscription)
        #expect(ChannelProfile.infer(sourceKind: .manualPaste, text: "随便粘贴") == .manual)

        // 2. Per-channel prompt trimming: SMS drops group chatter / OCR bloat; Subscription drops OTP/phishing/group chatter
        let settings = AppSettings()
        let smsPrompt = OfferPromptBuilder.buildStaticSystemInstructions(settings: settings, channelProfile: .sms)
        let subPrompt = OfferPromptBuilder.buildStaticSystemInstructions(settings: settings, channelProfile: .wechatSubscription)
        let groupPrompt = OfferPromptBuilder.buildStaticSystemInstructions(settings: settings, channelProfile: .wechatGroup)
        #expect(smsPrompt.count < groupPrompt.count)
        #expect(!smsPrompt.contains("群友晒"))
        #expect(!smsPrompt.contains("手机状态栏"))
        #expect(!subPrompt.contains("群友晒"))
        #expect(!subPrompt.contains("验证码"))
        #expect(groupPrompt.contains("群友晒"))

        let smsTriage = OfferPromptBuilder.buildTriageInstructions(settings: settings, channelProfile: .sms)
        let subTriage = OfferPromptBuilder.buildTriageInstructions(settings: settings, channelProfile: .wechatSubscription)
        #expect(!smsTriage.contains("万30收"))
        #expect(!subTriage.contains("验证码"))
        #expect(!subTriage.contains("万30收"))

        // 3. Official subscription account display name acts as a trusted issuer prior
        let subInput = DealAnalysisInput(
            sender: "招商银行信用卡",
            text: "本周五10点抢50元美食代金券，满100元可用。",
            sourceKind: .wechat,
            channelProfile: .wechatSubscription
        )
        let subFacts = GroundedMessageFacts.extract(input: subInput, ocrText: "")
        #expect(subFacts.issuerHints.senderIssuer?.canonicalName == "招商银行")
        #expect(subFacts.isPureTransaction == false)

        // 4. WeChat group sender is untrusted (even with a non-@chatroom message ID)
        let groupInput = DealAnalysisInput(
            sender: "羊毛情报小分队",
            text: "发个优惠链接 https://example.invalid/promo",
            sourceKind: .wechat,
            channelProfile: .wechatGroup,
            sourceMessageID: "custom-group-id-1"
        )
        let groupFacts = GroundedMessageFacts.extract(input: groupInput, ocrText: "")
        #expect(groupFacts.issuerHints.senderIssuer == nil)
        let validated = OfferValidationPipeline.finalizeResult(
            isDeal: true,
            offerKindRaw: "reward",
            recurrenceRaw: "one_time",
            recurrenceNote: "",
            progressUnitRaw: "cny",
            targetValue: 0,
            tiersSummary: [],
            rewardDescription: "",
            payoutTiming: "",
            isCompletionNotice: false,
            completedCampaignHint: "",
            confidence: 0.85,
            reason: "test",
            domainRaw: "bank",
            issuerRaw: "羊毛情报小分队",
            title: "优惠链接",
            benefitSummary: "满100减20",
            conditions: [],
            startTimeRaw: "",
            expireTimeRaw: "",
            rawTimeText: "",
            codes: [],
            links: ["https://example.invalid/promo"],
            participationGuide: "",
            detectedQRCodes: [],
            input: groupInput,
            ocrText: "",
            settings: settings,
            providerName: "test",
            precomputedFacts: groupFacts
        )
        #expect(validated.isDeal == false)
    }

    @Test("CloudHTTPTransport parses and deduplicates OpenAI-compatible /v1/models payloads for oMLX discovery")
    func parseOpenAICompatibleModelListForOMLX() throws {
        let json = Data(#"""
        {
          "object": "list",
          "data": [
            {"id": "Qwen3.5-4B-8bit", "object": "model"},
            {"id": "Qwen4-35B-A3B-Uncensored-MLX-oQ4e-MTP", "object": "model"},
            {"id": "Qwen3.5-4B-8bit", "object": "model"},
            {"id": "   ", "object": "model"}
          ]
        }
        """#.utf8)
        let ids = try CloudHTTPTransport.parseOpenAIModelIDs(from: json)
        #expect(ids == ["Qwen3.5-4B-8bit", "Qwen4-35B-A3B-Uncensored-MLX-oQ4e-MTP"])

        #expect(try CloudHTTPTransport.openAICompatibleModelsURL(from: "http://127.0.0.1:8000").absoluteString == "http://127.0.0.1:8000/v1/models")
        #expect(try CloudHTTPTransport.openAICompatibleModelsURL(from: "http://127.0.0.1:8000/v1/").absoluteString == "http://127.0.0.1:8000/v1/models")
        #expect(try CloudHTTPTransport.openAICompatibleModelsURL(from: "https://ark.cn-beijing.volces.com/api/v3").absoluteString == "https://ark.cn-beijing.volces.com/api/v3/models")
        #expect(try CloudHTTPTransport.openAICompatibleModelsURL(from: "https://generativelanguage.googleapis.com/v1beta/openai").absoluteString == "https://generativelanguage.googleapis.com/v1beta/openai/models")
        #expect(try CloudHTTPTransport.openAICompatibleModelsURL(from: "http://127.0.0.1:8000/v1/models").absoluteString == "http://127.0.0.1:8000/v1/models")
    }
}
