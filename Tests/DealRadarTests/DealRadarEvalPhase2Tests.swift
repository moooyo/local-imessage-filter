import DealRadarCore
@testable import DealRadarEval
import Foundation
import Testing

@Suite("DealRadar Offline AI Evaluation Harness Phase 2 Tests")
struct DealRadarEvalPhase2Tests {

    private func fixturesDirectoryURL() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // DealRadarTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // repo root
            .appendingPathComponent("EvalFixtures")
    }

    // MARK: - Gray-Zone Suite

    @Test("gray_zone_v1.jsonl is valid, PII-clean, balanced (8 pos / 8 neg), and passes Oracle/Null self-check")
    func grayZoneFixtureValidationAndSelfCheck() throws {
        let url = fixturesDirectoryURL().appendingPathComponent("gray_zone_v1.jsonl")
        #expect(try EvalFixtureLoader.detectFixtureKind(at: url) == .grayZone)

        let cases = try EvalFixtureLoader.loadGrayZoneCases(from: url)
        #expect(cases.count == 16)

        let summary = EvalFixtureLoader.validateGrayZone(cases)
        #expect(summary.isValid)
        #expect(summary.totalCases == 16)
        #expect(summary.positiveCases == 8)
        #expect(summary.negativeCases == 8)
        #expect(summary.duplicateIDs.isEmpty)
        #expect(summary.piiLeaks.isEmpty)
        #expect(summary.schemaErrors.isEmpty)
        #expect(summary.warnings.isEmpty)

        let selfCheck = EvalScorer.runGrayZoneSelfCheck(cases: cases)
        #expect(selfCheck.passed)
        #expect(selfCheck.oraclePassed)
        #expect(selfCheck.nullBaselineRejected)
        #expect(selfCheck.issues.isEmpty)

        // JSONL round-trip fidelity
        let encoded = try EvalFixtureLoader.encodeGrayZoneCases(cases)
        let reparsed = try EvalFixtureLoader.parseGrayZoneCases(from: encoded)
        #expect(reparsed == cases)
    }

    @Test("scoreGrayZone computes falseMergeRate accurately, isolates infra errors, and diffGrayZone enforces gates")
    func grayZoneScoringAndRegressionDiffing() throws {
        let snapA = GrayZoneOfferSnapshot(
            issuerName: "招商银行",
            domain: .bank,
            offerKind: .campaign,
            title: "8月消费达标礼",
            benefitSummary: "满20000赠88元",
            expireTimeISO: "2026-08-31",
            rawText: "【招商银行】8月累计消费满20000元赠88元刷卡金。"
        )
        let snapB = GrayZoneOfferSnapshot(
            issuerName: "招商银行",
            domain: .bank,
            offerKind: .campaign,
            title: "9月消费达标礼",
            benefitSummary: "满20000赠88元",
            expireTimeISO: "2026-09-30",
            rawText: "【招商银行】9月累计消费满20000元赠88元刷卡金。"
        )

        let cases: [GrayZoneEvalCase] = [
            GrayZoneEvalCase(id: "gz_p1", existing: snapA, candidate: snapA, expectedSameOffer: true),
            GrayZoneEvalCase(id: "gz_p2", existing: snapA, candidate: snapA, expectedSameOffer: true),
            GrayZoneEvalCase(id: "gz_n1", existing: snapA, candidate: snapB, expectedSameOffer: false),
            GrayZoneEvalCase(id: "gz_n2", existing: snapA, candidate: snapB, expectedSameOffer: false),
            GrayZoneEvalCase(id: "gz_n3", existing: snapA, candidate: snapB, expectedSameOffer: false),
            GrayZoneEvalCase(id: "gz_n4", existing: snapA, candidate: snapB, expectedSameOffer: false),
        ]

        // Baseline: perfect oracle
        let baselinePreds = cases.map { EvalScorer.makeGrayZoneOraclePrediction(for: $0) }
        let baselineReport = EvalScorer.scoreGrayZone(cases: cases, predictions: baselinePreds, backend: "baseline")
        #expect(baselineReport.reportType == "gray_zone")
        #expect(baselineReport.precision == 1.0)
        #expect(baselineReport.recall == 1.0)
        #expect(baselineReport.f1 == 1.0)
        #expect(baselineReport.falseMergeRate == 0.0)
        #expect(baselineReport.infraErrorCount == 0)

        // Verify report JSON round-trip and detectReportType
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("eval-p2-gz-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let reportURL = tmpDir.appendingPathComponent("gz_report.json")
        try EvalFixtureLoader.writeGrayZoneReport(baselineReport, to: reportURL)
        #expect(try EvalFixtureLoader.detectReportType(at: reportURL) == "gray_zone")
        let loadedReport = try EvalFixtureLoader.loadGrayZoneReport(from: reportURL)
        #expect(loadedReport.falseMergeRate == 0.0)
        #expect(loadedReport.truePositives == 2)
        #expect(loadedReport.trueNegatives == 4)

        // Candidate: 1 false merge out of 4 negatives (FMR = 0.25 > 0.08 ceiling) + 1 infra error on gz_p2
        let candidatePreds: [GrayZoneEvalPrediction] = [
            GrayZoneEvalPrediction(caseID: "gz_p1", predictedSameOffer: true, latencyMs: 120),
            GrayZoneEvalPrediction(caseID: "gz_p2", predictedSameOffer: false, latencyMs: 9999, errorMessage: "timeout"),
            GrayZoneEvalPrediction(caseID: "gz_n1", predictedSameOffer: true, latencyMs: 130), // FP (false merge)
            GrayZoneEvalPrediction(caseID: "gz_n2", predictedSameOffer: false, latencyMs: 110),
            GrayZoneEvalPrediction(caseID: "gz_n3", predictedSameOffer: false, latencyMs: 115),
            GrayZoneEvalPrediction(caseID: "gz_n4", predictedSameOffer: false, latencyMs: 125),
        ]
        let candidateReport = EvalScorer.scoreGrayZone(cases: cases, predictions: candidatePreds, backend: "candidate")
        #expect(candidateReport.infraErrorCount == 1)
        #expect(candidateReport.truePositives == 1)
        #expect(candidateReport.falsePositives == 1)
        #expect(candidateReport.trueNegatives == 3)
        #expect(candidateReport.falseNegatives == 0)
        #expect(abs(candidateReport.falseMergeRate - 0.25) < 1e-9)
        #expect(abs(candidateReport.precision - 0.5) < 1e-9)
        // Infra error latency (9999ms) must not contaminate avgLatencyMs
        #expect(candidateReport.avgLatencyMs < 200)

        let diff = RegressionDiffer.diffGrayZone(baseline: baselineReport, candidate: candidateReport)
        #expect(!diff.passed)
        #expect(diff.failures.contains { $0.hasPrefix("falseMergeRate:") })
        #expect(diff.failures.contains { $0.hasPrefix("precision:") })
        #expect(diff.failures.contains { $0.hasPrefix("infraErrorRate:") })
        #expect(diff.regressedCaseIDs == ["gz_n1", "gz_p2"])
        #expect(diff.fixedCaseIDs.isEmpty)

        // Equivalent candidate passes cleanly
        let okDiff = RegressionDiffer.diffGrayZone(baseline: baselineReport, candidate: baselineReport)
        #expect(okDiff.passed)
        #expect(okDiff.failures.isEmpty)
    }

    // MARK: - Progress Suite

    @Test("progress_v1.jsonl is valid, PII-clean, covers diverse units, and passes Oracle/Null self-check")
    func progressFixtureValidationAndSelfCheck() throws {
        let url = fixturesDirectoryURL().appendingPathComponent("progress_v1.jsonl")
        #expect(try EvalFixtureLoader.detectFixtureKind(at: url) == .progress)

        let cases = try EvalFixtureLoader.loadProgressCases(from: url)
        #expect(cases.count == 14)

        let summary = EvalFixtureLoader.validateProgress(cases)
        #expect(summary.isValid)
        #expect(summary.totalCases == 14)
        #expect(summary.completedCases >= 3)
        #expect(summary.inProgressCases >= 8)
        #expect(summary.missingValueCases >= 1)
        #expect(summary.unitCounts[.cny, default: 0] >= 5)
        #expect(summary.unitCounts[.usd, default: 0] >= 2)
        #expect(summary.unitCounts[.count, default: 0] >= 3)
        #expect(summary.unitCounts[.points, default: 0] >= 1)
        #expect(summary.duplicateIDs.isEmpty)
        #expect(summary.piiLeaks.isEmpty)
        #expect(summary.schemaErrors.isEmpty)
        #expect(summary.warnings.isEmpty)

        let selfCheck = EvalScorer.runProgressSelfCheck(cases: cases)
        #expect(selfCheck.passed)
        #expect(selfCheck.oraclePassed)
        #expect(selfCheck.nullBaselineRejected)
        #expect(selfCheck.issues.isEmpty)

        // JSONL round-trip fidelity
        let encoded = try EvalFixtureLoader.encodeProgressCases(cases)
        let reparsed = try EvalFixtureLoader.parseProgressCases(from: encoded)
        #expect(reparsed == cases)
    }

    @Test("scoreProgress handles value tolerances, nil expectations, hallucinated values, and diffProgress gating")
    func progressScoringToleranceNilAndDiffGating() throws {
        let ctx = ProgressCampaignContext(
            issuerName: "招商银行",
            domain: .bank,
            title: "消费达标礼",
            progressUnit: .cny,
            targetValue: 10000
        )

        let cases: [ProgressEvalCase] = [
            // Case 1: 1% tolerance allows 6550 vs 6500
            ProgressEvalCase(
                id: "p_tol_ok",
                campaign: ctx,
                text: "当前完成度 65%，目标 10000 元。",
                expected: ExpectedProgressUpdate(currentValue: 6500, targetValue: 10000, valueToleranceRatio: 0.01, isCompleted: false)
            ),
            // Case 2: nil expected currentValue & nil expected targetValue (unparseable snippet)
            ProgressEvalCase(
                id: "p_nil_clean",
                campaign: ctx,
                text: "报名成功，T+2 日更新进度。",
                expected: ExpectedProgressUpdate(currentValue: nil, targetValue: nil, isCompleted: false)
            ),
            // Case 3: nil expected currentValue — hallucinated number must fail
            ProgressEvalCase(
                id: "p_nil_hallucinated",
                campaign: ctx,
                text: "活动进行中，暂无明细数据。",
                expected: ExpectedProgressUpdate(currentValue: nil, targetValue: nil, isCompleted: false)
            ),
            // Case 4: completed campaign
            ProgressEvalCase(
                id: "p_done",
                campaign: ctx,
                text: "累计消费 10500 元 / 10000 元，已达标。",
                expected: ExpectedProgressUpdate(currentValue: 10500, targetValue: 10000, valueToleranceRatio: 0.0, isCompleted: true)
            ),
        ]

        // Baseline: oracle predictions
        let oraclePreds = cases.map { EvalScorer.makeProgressOraclePrediction(for: $0) }
        let baselineReport = EvalScorer.scoreProgress(cases: cases, predictions: oraclePreds, backend: "oracle")
        #expect(baselineReport.reportType == "progress")
        #expect(baselineReport.currentValueAccuracy == 1.0)
        #expect(baselineReport.targetValueAccuracy == 1.0)
        #expect(baselineReport.completionAccuracy == 1.0)
        #expect(baselineReport.exactAllFieldsRate == 1.0)

        // Verify report JSON round-trip and detectReportType
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("eval-p2-prog-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let reportURL = tmpDir.appendingPathComponent("prog_report.json")
        try EvalFixtureLoader.writeProgressReport(baselineReport, to: reportURL)
        #expect(try EvalFixtureLoader.detectReportType(at: reportURL) == "progress")
        let loadedReport = try EvalFixtureLoader.loadProgressReport(from: reportURL)
        #expect(loadedReport.exactAllFieldsRate == 1.0)

        // Candidate: p_tol_ok within 1% tolerance (6550 vs 6500 => PASS), p_nil_clean passes (even if target echoed),
        // p_nil_hallucinated hallucinates currentValue=500 => FAIL, p_done misses isCompleted => FAIL
        let candPreds: [ProgressEvalPrediction] = [
            ProgressEvalPrediction(caseID: "p_tol_ok", currentValue: 6550, targetValue: 10050, isCompleted: false, summaryNote: "ok", latencyMs: 100),
            ProgressEvalPrediction(caseID: "p_nil_clean", currentValue: nil, targetValue: 10000, isCompleted: false, summaryNote: "none", latencyMs: 110),
            ProgressEvalPrediction(caseID: "p_nil_hallucinated", currentValue: 500, targetValue: nil, isCompleted: false, summaryNote: "bad", latencyMs: 120),
            ProgressEvalPrediction(caseID: "p_done", currentValue: 10500, targetValue: 10000, isCompleted: false, summaryNote: "missed done", latencyMs: 130),
        ]
        let candReport = EvalScorer.scoreProgress(cases: cases, predictions: candPreds, backend: "cand")
        #expect(candReport.currentValueAccuracy == 0.75) // 3/4 matched (p_nil_hallucinated failed)
        #expect(candReport.targetValueAccuracy == 1.0)   // 2/2 explicit targets matched
        #expect(candReport.completionAccuracy == 0.75)   // 3/4 matched (p_done failed)
        #expect(candReport.exactAllFieldsRate == 0.5)    // 2/4 exact (p_tol_ok, p_nil_clean)

        let diff = RegressionDiffer.diffProgress(baseline: baselineReport, candidate: candReport)
        #expect(!diff.passed)
        #expect(diff.failures.contains { $0.hasPrefix("currentValueAccuracy:") })
        #expect(diff.failures.contains { $0.hasPrefix("completionAccuracy:") })
        #expect(diff.failures.contains { $0.hasPrefix("exactAllFieldsRate:") })
        #expect(diff.regressedCaseIDs == ["p_done", "p_nil_hallucinated"])

        // Passing diff on identical reports
        let passDiff = RegressionDiffer.diffProgress(baseline: baselineReport, candidate: baselineReport)
        #expect(passDiff.passed)
    }

    // MARK: - Harvest Subcommand & EvalHarvester

    @Test("EvalHarvester harvests from SQLite DealRepository, redacts all PII, enriches linked deals, and deduplicates against existing fixtures")
    func evalHarvesterEndToEndWithTemporaryRepository() async throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("eval-p2-harvest-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let dbURL = tmpDir.appendingPathComponent("test_harvest.sqlite")
        let attachmentsURL = tmpDir.appendingPathComponent("Attachments", isDirectory: true)
        let repository = try DealRepository(databaseURL: dbURL, attachmentsDirectoryURL: attachmentsURL)

        let expireDate = EvalScorer.parseExpectedDate("2026-10-31", role: .expire)!
        let linkedDeal = DealItem(
            offerKind: .campaign,
            campaign: CampaignDetails(
                recurrence: .monthly,
                progressUnit: .cny,
                targetValue: 15000,
                rewardDescription: "60元刷卡金"
            ),
            issuerName: "招行",
            domain: .bank,
            title: "10月消费满额返60元",
            benefitSummary: "满15000元返60元刷卡金",
            regionScope: "上海",
            expireTime: expireDate,
            sourceKind: .messages,
            sender: "95555",
            rawText: "【招商银行】尊敬的王明先生，尾号8492信用卡10月消费满15000元赠60元刷卡金！手机13912345678或邮箱wang.ming@realmail.com报名 https://promo.realbank.cn/oct60?uid=7788 截止2026年10月31日。"
        )
        let (savedDeal, _) = try await repository.upsertLocalDeal(linkedDeal)

        // 1. Edited metadata feedback linked to savedDeal (contains full raw PII in deal.rawText)
        let editedFeedback = AIFeedbackRecord(
            dealID: savedDeal.id,
            snippet: "【招商银行】尾号8492 10月消费满15000元赠60元刷卡金",
            isDeal: true,
            issuerName: "招行",
            domain: .bank,
            offerKind: .campaign,
            correctionKind: .editedMetadata
        )
        try await repository.recordAIFeedback(editedFeedback)

        // 2. Ignored (negative) feedback without linked deal, containing raw PII directly in snippet
        let ignoredFeedback = AIFeedbackRecord(
            dealID: nil,
            snippet: "【平安保险】尊敬的李华女士，尾号5519账户赠送百万医疗险，详情联系13788889999或点击 https://ads.realins.cn/free?token=abc 。",
            isDeal: false,
            issuerName: "平安",
            domain: .bank,
            offerKind: .reward,
            correctionKind: .ignored
        )
        try await repository.recordAIFeedback(ignoredFeedback)

        // 3. Duplicate of an existing fixture text (should be skipped by --dedup-against)
        let existingTextRaw = "【中国建设银行】龙卡持卡人专享20元星巴克代金券已发放，点击 https://ccb.real.cn/coffee?u=1 领取。"
        let existingFixtureCase = ExtractionEvalCase(
            id: "existing_01",
            sender: "95533",
            text: PIISanitizer.sanitize(existingTextRaw),
            receivedAt: Date(),
            expected: ExpectedOffer(isDeal: true, offerKind: .reward, domain: .bank, canonicalIssuerName: "中国建设银行")
        )
        let existingFixtureURL = tmpDir.appendingPathComponent("existing.jsonl")
        try EvalFixtureLoader.writeExtractionCases([existingFixtureCase], to: existingFixtureURL)

        let duplicateFeedback = AIFeedbackRecord(
            dealID: nil,
            snippet: existingTextRaw,
            isDeal: true,
            issuerName: "中国建设银行",
            domain: .bank,
            offerKind: .reward,
            correctionKind: .reclassified
        )
        try await repository.recordAIFeedback(duplicateFeedback)

        // 4. In-batch duplicate of ignoredFeedback (should also be skipped)
        let inBatchDup = AIFeedbackRecord(
            dealID: nil,
            snippet: ignoredFeedback.snippet,
            isDeal: false,
            issuerName: "平安",
            domain: .bank,
            offerKind: .reward,
            correctionKind: .ignored
        )
        try await repository.recordAIFeedback(inBatchDup)

        // Execute harvest against repository
        let harvestResult = try await EvalHarvester.harvestFromRepository(
            repository,
            limit: 50,
            dedupAgainstURLs: [existingFixtureURL]
        )

        #expect(harvestResult.totalRecordsRead == 4)
        #expect(harvestResult.cases.count == 2)
        #expect(harvestResult.skippedDuplicateCount == 2)
        #expect(harvestResult.skippedResidualPIICount == 0)

        // Write draft JSONL and reload to confirm full serialization round-trip
        let outputURL = tmpDir.appendingPathComponent("harvest_draft.jsonl")
        try EvalFixtureLoader.writeExtractionCases(harvestResult.cases, to: outputURL)
        let reloaded = try EvalFixtureLoader.loadExtractionCases(from: outputURL)
        #expect(reloaded.count == 2)

        // Zero residual PII and valid schema
        let validation = EvalFixtureLoader.validate(reloaded)
        #expect(validation.isValid)
        #expect(validation.piiLeaks.isEmpty)
        #expect(validation.schemaErrors.isEmpty)
        #expect(validation.duplicateIDs.isEmpty)

        for item in reloaded {
            #expect(item.id.hasPrefix("harvest_"))
            #expect(item.tags.contains("harvested"))
            #expect(PIISanitizer.auditForResidualPII(item.text).isEmpty)
            #expect(PIISanitizer.auditForResidualPII(item.sender, isSender: true).isEmpty)
            #expect(!item.text.contains("13912345678"))
            #expect(!item.text.contains("13788889999"))
            #expect(!item.text.contains("尾号8492"))
            #expect(!item.text.contains("尾号5519"))
            #expect(!item.text.contains("realbank.cn"))
            #expect(!item.text.contains("realins.cn"))
            #expect(!item.text.contains("wang.ming@realmail.com"))
        }

        // Verify linked DealItem enrichment on the positive case
        let positiveCase = try #require(reloaded.first { $0.expected.isDeal })
        #expect(positiveCase.sender == "95555")
        #expect(positiveCase.expected.canonicalIssuerName == "招商银行")
        #expect(positiveCase.expected.regionScope == "上海")
        #expect(positiveCase.expected.expireTimeISO == "2026-10-31")
        #expect(positiveCase.expected.campaign?.recurrence == .monthly)
        #expect(positiveCase.expected.campaign?.progressUnit == .cny)
        #expect(positiveCase.expected.campaign?.targetValue == 15000)
        #expect(positiveCase.tags.contains("edited_metadata"))

        // Verify negative ignored case
        let negativeCase = try #require(reloaded.first { !$0.expected.isDeal })
        #expect(negativeCase.expectedMessageType == "other_noise")
        #expect(negativeCase.tags.contains("ignored"))
    }

    @Test("EvalHarvester.buildCases pure transformation skips empty records, falls back to snippet, and deduplicates deterministically")
    func evalHarvesterPureBuildCases() {
        let emptyRec = AIFeedbackRecord(
            snippet: "   ",
            isDeal: false,
            issuerName: "",
            domain: .bank,
            offerKind: .reward,
            correctionKind: .ignored
        )
        let campaignRec = AIFeedbackRecord(
            snippet: "【交通银行】尾号3344持卡人9月消费满5000元返30元刷卡金，链接 https://bocom.real.cn/p?id=1",
            isDeal: true,
            issuerName: "交行",
            domain: .bank,
            offerKind: .campaign,
            correctionKind: .promotedFromLog
        )
        let dupRec = AIFeedbackRecord(
            snippet: "【交通银行】尾号3344持卡人9月消费满5000元返30元刷卡金，链接 https://bocom.real.cn/p?id=1",
            isDeal: true,
            issuerName: "交行",
            domain: .bank,
            offerKind: .campaign,
            correctionKind: .promotedFromLog
        )

        let result = EvalHarvester.buildCases(from: [emptyRec, campaignRec, dupRec])
        #expect(result.totalRecordsRead == 3)
        #expect(result.skippedEmptyCount == 1)
        #expect(result.skippedDuplicateCount == 1)
        #expect(result.skippedResidualPIICount == 0)
        #expect(result.cases.count == 1)

        let item = result.cases[0]
        #expect(item.expected.isDeal)
        #expect(item.expected.canonicalIssuerName == "交通银行")
        #expect(item.expected.campaign != nil)
        #expect(item.text.contains("尾号0000"))
        #expect(!item.text.contains("bocom.real.cn"))
        #expect(PIISanitizer.auditForResidualPII(item.text).isEmpty)
        #expect(EvalFixtureLoader.validate(result.cases).isValid)
    }
}
