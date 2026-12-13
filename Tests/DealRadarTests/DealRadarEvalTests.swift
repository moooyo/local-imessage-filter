import CoreGraphics
import CoreText
import DealRadarCore
@testable import DealRadarEval
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers

@Suite("DealRadar Offline AI Evaluation Harness Tests")
struct DealRadarEvalTests {

    private func fixturesDirectoryURL() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // DealRadarTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // repo root
            .appendingPathComponent("EvalFixtures")
    }

    // MARK: - Golden & Holdout Fixture Validation + Self-Check

    @Test("Golden dev fixture (85 cases) and Holdout fixture (36 cases) are valid, PII-clean, disjoint, and pass Oracle/Null self-check")
    func goldenAndHoldoutFixturesCoverageAndSelfCheck() throws {
        let dir = fixturesDirectoryURL()
        let goldenCases = try EvalFixtureLoader.loadExtractionCases(from: dir.appendingPathComponent("golden_v1.jsonl"))
        let holdoutCases = try EvalFixtureLoader.loadExtractionCases(from: dir.appendingPathComponent("holdout_v1.jsonl"))

        #expect(goldenCases.count == 85)
        #expect(holdoutCases.count == 36)

        // Dev and holdout sets must be strictly disjoint
        let goldenIDs = Set(goldenCases.map(\.id))
        let holdoutIDs = Set(holdoutCases.map(\.id))
        #expect(goldenIDs.isDisjoint(with: holdoutIDs))

        let goldenSummary = EvalFixtureLoader.validate(goldenCases)
        #expect(goldenSummary.isValid)
        #expect(goldenSummary.duplicateIDs.isEmpty)
        #expect(goldenSummary.piiLeaks.isEmpty)
        #expect(goldenSummary.schemaErrors.isEmpty)
        #expect(goldenSummary.warnings.isEmpty)
        #expect(goldenSummary.positiveCases == 52)
        #expect(goldenSummary.negativeCases == 33)
        #expect(goldenSummary.completionNoticeCount >= 3)

        let holdoutSummary = EvalFixtureLoader.validate(holdoutCases)
        #expect(holdoutSummary.isValid)
        #expect(holdoutSummary.duplicateIDs.isEmpty)
        #expect(holdoutSummary.piiLeaks.isEmpty)
        #expect(holdoutSummary.schemaErrors.isEmpty)
        #expect(holdoutSummary.warnings.isEmpty)
        #expect(holdoutSummary.positiveCases == 21)
        #expect(holdoutSummary.negativeCases == 15)

        for summary in [goldenSummary, holdoutSummary] {
            for domain in DealDomain.allCases {
                #expect(summary.domainCounts[domain, default: 0] >= 1)
            }
            for kind in OfferKind.allCases {
                #expect(summary.offerKindCounts[kind, default: 0] >= 1)
            }
            for negType in ["other_noise", "card_or_limit_ad", "enrollment_receipt", "auto_credited_notice", "insurance_or_wealth"] {
                #expect(summary.messageTypeCounts[negType, default: 0] >= 1)
            }
        }

        // Oracle + Null self-check must pass on both corpora
        let goldenSelfCheck = EvalScorer.runSelfCheck(cases: goldenCases)
        #expect(goldenSelfCheck.passed)
        #expect(goldenSelfCheck.oraclePassed)
        #expect(goldenSelfCheck.nullBaselineRejected)
        #expect(goldenSelfCheck.issues.isEmpty)

        let holdoutSelfCheck = EvalScorer.runSelfCheck(cases: holdoutCases)
        #expect(holdoutSelfCheck.passed)
        #expect(holdoutSelfCheck.oraclePassed)
        #expect(holdoutSelfCheck.nullBaselineRejected)
        #expect(holdoutSelfCheck.issues.isEmpty)

        // JSONL encode/decode round-trip fidelity
        let encoded = try EvalFixtureLoader.encodeExtractionCases(goldenCases)
        let reparsed = try EvalFixtureLoader.parseExtractionCases(from: encoded)
        #expect(reparsed == goldenCases)
    }

    // MARK: - PII Sanitizer

    @Test("PIISanitizer redacts sensitive PII including IDs, emails, names, formatted phones, accounts, and hashed URLs while preserving official shortcodes")
    func piiSanitizerComprehensiveRedaction() {
        let rawSMS = """
        【招商银行】尊敬的王明先生，您身份证11010119900512881X与卡号6222021234567890123（尾号8492），\
        保单号123456789012已登记。联系手机+86 139-1234-5678 或 137 8888 9999，邮箱 wang.ming@realmail.com，\
        短信验证码为739201，兑换码：AB12-CD34，口令 #DY88AB99#，\
        短链 https://t.cn/A6RealToken?uid=9981 与官网 https://bank.real.cn/promo/aug?token=xyz 。\
        致电95555或95533、95588、95516。
        """

        let sanitized = PIISanitizer.sanitize(rawSMS)

        // Preserved official signals
        #expect(sanitized.contains("【招商银行】"))
        #expect(sanitized.contains("95555"))
        #expect(sanitized.contains("95533"))
        #expect(sanitized.contains("95588"))
        #expect(sanitized.contains("95516"))

        // Redacted PII
        #expect(!sanitized.contains("王明"))
        #expect(sanitized.contains("尊敬的张先生"))

        #expect(!sanitized.contains("11010119900512881X"))
        #expect(sanitized.contains(PIISanitizer.redactedChineseID))

        #expect(!sanitized.contains("6222021234567890123"))
        #expect(sanitized.contains("6222020000000000000"))

        #expect(!sanitized.contains("123456789012"))
        #expect(sanitized.contains("保单号000000000000"))

        #expect(!sanitized.contains("尾号8492"))
        #expect(sanitized.contains("尾号0000"))

        #expect(!sanitized.contains("139-1234-5678"))
        #expect(!sanitized.contains("137 8888 9999"))
        #expect(sanitized.contains("13800000000"))

        #expect(!sanitized.contains("wang.ming@realmail.com"))
        #expect(sanitized.contains(PIISanitizer.redactedEmail))

        #expect(!sanitized.contains("739201"))
        #expect(sanitized.contains("验证码为000000"))

        #expect(!sanitized.contains("AB12-CD34"))
        #expect(sanitized.contains("兑换码：XX00-XX00"))

        #expect(!sanitized.contains("#DY88AB99#"))
        #expect(sanitized.contains("#XX00XX00#"))

        // URL redaction preserves short-URL distinction and uniqueness
        let shortExpected = PIISanitizer.redactedURL(for: "https://t.cn/A6RealToken?uid=9981")
        let regularExpected = PIISanitizer.redactedURL(for: "https://bank.real.cn/promo/aug?token=xyz")
        #expect(shortExpected.hasPrefix("https://t.invalid/r/"))
        #expect(regularExpected.hasPrefix("https://example.invalid/r/"))
        #expect(shortExpected != regularExpected)
        #expect(sanitized.contains(shortExpected))
        #expect(sanitized.contains(regularExpected))

        // Residual audit reports zero leaks on sanitized text and catches leaks on raw text
        #expect(PIISanitizer.auditForResidualPII(sanitized).isEmpty)
        #expect(PIISanitizer.auditForResidualPII(rawSMS).count >= 4)

        // Determinism
        #expect(PIISanitizer.sanitize(rawSMS) == sanitized)
    }

    @Test("PIISanitizer distinguishes all-digit 18-digit Chinese IDs from cards, preserves generic salutations, and sanitizes email/phone senders")
    func piiSanitizerEdgeCasesAndSenders() {
        let allDigitID = "【中国银行】尊敬的持卡人，身份证号310101198811220012，482910为您的短信验证码。"
        let sanitized = PIISanitizer.sanitize(allDigitID)
        #expect(sanitized.contains("尊敬的持卡人"))
        #expect(!sanitized.contains("310101198811220012"))
        #expect(sanitized.contains(PIISanitizer.redactedChineseID))
        #expect(!sanitized.contains("622202"))
        #expect(sanitized.contains("000000为您的短信验证码"))

        #expect(PIISanitizer.sanitizeSender("95555") == "95555")
        #expect(PIISanitizer.sanitizeSender("1069095588") == "1069095588")
        #expect(PIISanitizer.sanitizeSender("1069095555001") == "1069095555001")
        #expect(PIISanitizer.sanitizeSender("13987654321") == "13800000000")
        #expect(PIISanitizer.sanitizeSender("+86 139-8765-4321") == "13800000000")
        #expect(PIISanitizer.sanitizeSender("alice@icloud.com") == PIISanitizer.redactedEmail)
    }

    // MARK: - EvalScorer: All Previously Unscored Fields, Token Boundaries & Infra Isolation

    @Test("EvalScorer scores all 8 previously unscored fields and enforces strict calendar & word-boundary checks")
    func evalScorerFullFieldCoverage() {
        let tz = TimeZone(identifier: "Asia/Shanghai")!
        let anchor = ISO8601DateFormatter().date(from: "2026-08-03T09:00:00Z")!

        // Calendar rollover guard: 2026-02-30 must return nil, start defaults to 00:00, expire to 23:59
        #expect(EvalScorer.parseExpectedDate("2026-02-30", role: .expire, timeZone: tz) == nil)
        let aug01Start = EvalScorer.parseExpectedDate("2026-08-01", role: .start, timeZone: tz)!
        let aug01End = EvalScorer.parseExpectedDate("2026-08-01", role: .expire, timeZone: tz)!
        #expect(abs(aug01End.timeIntervalSince(aug01Start) - (23 * 3600 + 59 * 60)) < 1.0)

        // Independent word-boundary check catches substring cheating ("10" inside "1000", "pay" inside "alipay")
        #expect(!EvalScorer.isTokenGroundedInSource("10", kind: .couponCode, sourceText: "满1000元立减", ocrText: ""))
        #expect(!EvalScorer.isTokenGroundedInSource("pay", kind: .couponCode, sourceText: "Use alipay app", ocrText: ""))
        #expect(EvalScorer.isTokenGroundedInSource("CCB-DEMO-7K9P", kind: .couponCode, sourceText: "兑换码：CCB-DEMO-7K9P。", ocrText: ""))
        #expect(EvalScorer.isTokenGroundedInSource("微信支付领10元立减金", kind: .passphrase, sourceText: "搜索口令：微信支付领10元立减金即可", ocrText: ""))

        let evalCases: [ExtractionEvalCase] = [
            // Case 1: Campaign with startTime, recurrence, tiers, rewardKeywords, payoutTimingKeywords, requiredLinks
            ExtractionEvalCase(
                id: "c_full_campaign",
                sender: "95555",
                text: "【招商银行】2026年8月1日至2026年8月31日，累计消费满5000元赠20元刷卡金，满20000元赠88元刷卡金，次月15日前入账。https://example.invalid/r/cmb01",
                receivedAt: anchor,
                expected: ExpectedOffer(
                    isDeal: true,
                    offerKind: .campaign,
                    domain: .bank,
                    canonicalIssuerName: "招商银行",
                    isCompletionNotice: false,
                    startTimeISO: "2026-08-01",
                    expireTimeISO: "2026-08-31",
                    expireToleranceHours: 2,
                    requiredLinks: ["https://example.invalid/r/cmb01"],
                    campaign: ExpectedCampaign(
                        recurrence: .oneTime,
                        progressUnit: .cny,
                        targetValue: 20000,
                        tiers: [
                            ExpectedTier(targetValue: 5000, rewardKeywords: ["20元", "刷卡金"]),
                            ExpectedTier(targetValue: 20000, rewardKeywords: ["88元", "刷卡金"])
                        ],
                        rewardKeywords: ["88元", "刷卡金"],
                        payoutTimingKeywords: ["次月15日"]
                    )
                )
            ),
            // Case 2: Reward with Chinese passphrase & completion hint keywords
            ExtractionEvalCase(
                id: "c_passphrase_completion",
                sender: "95188",
                text: "【支付宝】恭喜您在“8月月月刷”达标，搜索口令：微信支付领10元立减金 兑换，2026年9月10日前有效。",
                receivedAt: anchor,
                expected: ExpectedOffer(
                    isDeal: true,
                    offerKind: .reward,
                    domain: .payment,
                    canonicalIssuerName: "支付宝",
                    isCompletionNotice: true,
                    completedCampaignHintKeywords: ["月月刷"],
                    expireTimeISO: "2026-09-10",
                    expireToleranceHours: 2,
                    requiredCodes: ["微信支付领10元立减金"]
                )
            )
        ]

        // Prediction 1 deliberately exposes: wrong startTime (23:59 bug!), wrong recurrence (.monthly), missing 2nd tier,
        // missing payoutTiming keywords, dropped requiredLink, non-canonical issuer "招行信用卡".
        // Prediction 2 deliberately exposes: dropped Chinese passphrase, missing completedCampaignHint.
        let flawedPredictions: [EvalPrediction] = [
            EvalPrediction(
                caseID: "c_full_campaign",
                isDeal: true,
                offerKind: .campaign,
                domain: .bank,
                issuerName: "招行信用卡",
                startTime: EvalScorer.parseExpectedDate("2026-08-01", role: .expire, timeZone: tz), // 23:59 bug!
                expireTime: EvalScorer.parseExpectedDate("2026-08-31", role: .expire, timeZone: tz),
                actionEntries: [], // Dropped link!
                campaignDetails: CampaignDetails(
                    recurrence: .monthly, // Wrong recurrence!
                    progressUnit: .cny,
                    targetValue: 20000,
                    tiers: [CampaignTier(targetValue: 5000, rewardDescription: "20元刷卡金")], // Missing 20000 tier!
                    rewardDescription: "88元刷卡金",
                    payoutTiming: "" // Missing payoutTiming!
                ),
                latencyMs: 120
            ),
            EvalPrediction(
                caseID: "c_passphrase_completion",
                isDeal: true,
                offerKind: .reward,
                domain: .payment,
                issuerName: "支付宝",
                isCompletionNotice: true,
                completedCampaignHint: "", // Missing hint!
                expireTime: EvalScorer.parseExpectedDate("2026-09-10", role: .expire, timeZone: tz),
                actionEntries: [], // Dropped Chinese passphrase!
                latencyMs: 80
            )
        ]

        let report = EvalScorer.score(cases: evalCases, predictions: flawedPredictions, backend: "test", timeZone: tz)
        #expect(report.issuerCanonicalAccuracy == 0.5) // "招行信用卡" must NOT silently pass!
        #expect(report.startTimeAccuracy == 0.0)       // 23:59 startTime bug caught!
        #expect(report.actionRecall == 0.0)            // Dropped link & Chinese passphrase caught!
        #expect(report.campaignRecurrenceAccuracy == 0.0)
        #expect(abs((report.campaignTiersF1 ?? 0) - (2.0 / 3.0)) < 1e-9) // 1 TP, 0 FP, 1 FN -> F1 = 2/3
        #expect(report.campaignKeywordsAccuracy == 0.5) // reward ok, payout missing
        #expect(report.completionHintAccuracy == 0.0)
    }

    @Test("EvalScorer isolates infra errors from TN/FN & latency, prevents vacuous 1.0 on all-false, and handles duplicate IDs safely")
    func evalScorerInfraIsolationAndNoVacuousOne() {
        let anchor = ISO8601DateFormatter().date(from: "2026-08-03T09:00:00Z")!
        let cases: [ExtractionEvalCase] = [
            ExtractionEvalCase(
                id: "pos_1",
                sender: "95555",
                text: "【招商银行】满100减30",
                receivedAt: anchor,
                expected: ExpectedOffer(
                    isDeal: true,
                    offerKind: .reward,
                    domain: .bank,
                    canonicalIssuerName: "招商银行"
                )
            ),
            ExtractionEvalCase(
                id: "neg_1",
                expectedMessageType: "other_noise",
                sender: "95555",
                text: "【招商银行】验证码000000",
                receivedAt: anchor,
                expected: ExpectedOffer(isDeal: false)
            )
        ]

        // Infra error on negative case must NOT count as TN and must NOT pollute latency
        let errorPreds: [EvalPrediction] = [
            EvalPrediction(caseID: "pos_1", isDeal: false, latencyMs: 100),
            EvalPrediction(caseID: "neg_1", isDeal: false, latencyMs: 9999, errorMessage: "HTTP 503 Service Unavailable"),
            EvalPrediction(caseID: "neg_1", isDeal: false, latencyMs: 9999, errorMessage: "HTTP 503 Service Unavailable") // Duplicate ID must not trap!
        ]

        let report = EvalScorer.score(cases: cases, predictions: errorPreds, backend: "broken")
        #expect(report.infraErrorCount == 1)
        #expect(abs(report.infraErrorRate - 0.5) < 1e-9)
        #expect(report.trueNegatives == 0) // Crash on neg_1 did NOT inflate TN!
        #expect(report.falseNegatives == 1)
        #expect(report.avgLatencyMs == 100.0) // 9999ms error latency excluded!

        // All TP-conditioned metrics must be nil (never vacuous 1.0)
        #expect(report.offerKindAccuracy == nil)
        #expect(report.issuerCanonicalAccuracy == nil)
        #expect(report.domainAccuracy == nil)
        #expect(report.expireTimeAccuracy == nil)
        #expect(report.actionHallucinationRate == nil)
    }

    @Test("EvalScorer.scoreTriage computes Stage-1 batch recall, hard-negative rejection, and isolates infra errors")
    func evalScorerStage1Triage() {
        let anchor = ISO8601DateFormatter().date(from: "2026-08-03T09:00:00Z")!
        let cases: [ExtractionEvalCase] = [
            ExtractionEvalCase(id: "p1", sender: "95555", text: "deal 1", receivedAt: anchor, expected: ExpectedOffer(isDeal: true, offerKind: .reward, domain: .bank)),
            ExtractionEvalCase(id: "p2", sender: "95588", text: "deal 2", receivedAt: anchor, expected: ExpectedOffer(isDeal: true, offerKind: .reward, domain: .bank)),
            ExtractionEvalCase(id: "n1", expectedMessageType: "other_noise", sender: "95555", text: "otp", receivedAt: anchor, expected: ExpectedOffer(isDeal: false)),
            ExtractionEvalCase(id: "n2", expectedMessageType: "card_or_limit_ad", sender: "95555", text: "apply card", receivedAt: anchor, expected: ExpectedOffer(isDeal: false))
        ]
        let preds: [EvalTriagePrediction] = [
            EvalTriagePrediction(caseID: "p1", isDeal: true, latencyMs: 50),
            EvalTriagePrediction(caseID: "p2", isDeal: false, latencyMs: 60),
            EvalTriagePrediction(caseID: "n1", isDeal: false, latencyMs: 40),
            EvalTriagePrediction(caseID: "n2", isDeal: false, latencyMs: 9000, errorMessage: "Guardrail error")
        ]

        let triage = EvalScorer.scoreTriage(cases: cases, predictions: preds, backend: "appleOnDevice")
        #expect(triage.truePositives == 1)
        #expect(triage.falseNegatives == 1)
        #expect(triage.trueNegatives == 1)
        #expect(triage.infraErrorCount == 1)
        #expect(abs(triage.triageRecall - 0.5) < 1e-9)
        #expect(triage.hardNegativeRejectionRate == 1.0)
        #expect(triage.missedPositiveIDs == ["p2"])
        #expect(triage.infraErrorIDs == ["n2"])
        #expect(abs(triage.avgLatencyMs - 50.0) < 1e-9)
    }

    // MARK: - RegressionDiffer

    @Test("RegressionDiffer passes healthy candidate and rejects floor drops, infra errors, nil metrics, hallucination, and latency spikes")
    func regressionDifferGating() {
        let baseline = EvalMetricsReport(
            backend: "appleOnDevice",
            totalCases: 60,
            evaluatedCases: 60,
            infraErrorCount: 0,
            infraErrorRate: 0.0,
            truePositives: 37,
            falsePositives: 0,
            trueNegatives: 23,
            falseNegatives: 0,
            dealPrecision: 0.99,
            dealRecall: 0.99,
            dealF1: 0.99,
            hardNegativeRejectionRate: 1.0,
            offerKindAccuracy: 0.98,
            issuerCanonicalAccuracy: 0.99,
            domainAccuracy: 0.99,
            startTimeAccuracy: 0.95,
            expireTimeAccuracy: 0.96,
            actionRecall: 0.98,
            actionHallucinationRate: 0.0,
            campaignTargetAccuracy: 0.95,
            campaignRecurrenceAccuracy: 0.95,
            campaignTiersF1: 0.95,
            campaignKeywordsAccuracy: 0.95,
            completionNoticeF1: 0.96,
            completionHintAccuracy: 0.95,
            avgLatencyMs: 200.0,
            p50LatencyMs: 190.0,
            p95LatencyMs: 260.0,
            diagnostics: [
                EvalCaseDiagnostic(caseID: "case_a", passed: true, expectedIsDeal: true, predictedIsDeal: true, reasons: [], latencyMs: 180),
                EvalCaseDiagnostic(caseID: "case_b", passed: false, expectedIsDeal: true, predictedIsDeal: false, reasons: ["FN"], latencyMs: 220)
            ]
        )

        let healthyCandidate = EvalMetricsReport(
            backend: "appleOnDevice",
            totalCases: 60,
            evaluatedCases: 60,
            infraErrorCount: 0,
            infraErrorRate: 0.0,
            truePositives: 37,
            falsePositives: 0,
            trueNegatives: 23,
            falseNegatives: 0,
            dealPrecision: 0.99,
            dealRecall: 0.99,
            dealF1: 0.99,
            hardNegativeRejectionRate: 1.0,
            offerKindAccuracy: 0.98,
            issuerCanonicalAccuracy: 0.99,
            domainAccuracy: 0.99,
            startTimeAccuracy: 0.96,
            expireTimeAccuracy: 0.97,
            actionRecall: 0.98,
            actionHallucinationRate: 0.0,
            campaignTargetAccuracy: 0.96,
            campaignRecurrenceAccuracy: 0.95,
            campaignTiersF1: 0.95,
            campaignKeywordsAccuracy: 0.95,
            completionNoticeF1: 0.96,
            completionHintAccuracy: 0.95,
            avgLatencyMs: 210.0,
            p50LatencyMs: 200.0,
            p95LatencyMs: 270.0,
            diagnostics: [
                EvalCaseDiagnostic(caseID: "case_a", passed: true, expectedIsDeal: true, predictedIsDeal: true, reasons: [], latencyMs: 190),
                EvalCaseDiagnostic(caseID: "case_b", passed: true, expectedIsDeal: true, predictedIsDeal: true, reasons: [], latencyMs: 230)
            ]
        )

        let passResult = RegressionDiffer.diff(baseline: baseline, candidate: healthyCandidate)
        #expect(passResult.passed)
        #expect(passResult.failures.isEmpty)
        #expect(passResult.fixedCaseIDs == ["case_b"])
        #expect(passResult.regressedCaseIDs.isEmpty)

        // Regressed candidate fails multiple gates including infraErrorRate, actionRecall, nil tiers F1, and p95 latency
        let regressedCandidate = EvalMetricsReport(
            backend: "appleOnDevice",
            totalCases: 60,
            evaluatedCases: 60,
            infraErrorCount: 2,
            infraErrorRate: 2.0 / 60.0,
            truePositives: 34,
            falsePositives: 1,
            trueNegatives: 22,
            falseNegatives: 1,
            dealPrecision: 0.965,
            dealRecall: 0.965,
            dealF1: 0.965,
            offerKindAccuracy: 0.90,
            issuerCanonicalAccuracy: 0.99,
            domainAccuracy: 0.99,
            startTimeAccuracy: 0.95,
            expireTimeAccuracy: 0.96,
            actionRecall: 0.80,
            actionHallucinationRate: 0.05,
            campaignTargetAccuracy: 0.95,
            campaignRecurrenceAccuracy: 0.95,
            campaignTiersF1: nil, // Missing metric must fail gate!
            campaignKeywordsAccuracy: 0.95,
            completionNoticeF1: 0.96,
            completionHintAccuracy: 0.95,
            avgLatencyMs: 260.0,
            p50LatencyMs: 250.0,
            p95LatencyMs: 360.0,
            diagnostics: [
                EvalCaseDiagnostic(caseID: "case_a", passed: false, expectedIsDeal: true, predictedIsDeal: false, reasons: ["FN"], latencyMs: 260),
                EvalCaseDiagnostic(caseID: "case_b", passed: false, expectedIsDeal: true, predictedIsDeal: false, reasons: ["FN"], latencyMs: 260)
            ]
        )

        let failResult = RegressionDiffer.diff(baseline: baseline, candidate: regressedCandidate)
        #expect(!failResult.passed)
        #expect(failResult.regressedCaseIDs == ["case_a"])
        #expect(failResult.failures.contains(where: { $0.contains("infraErrorRate") }))
        #expect(failResult.failures.contains(where: { $0.contains("dealF1") && $0.contains("regressed beyond budget") }))
        #expect(failResult.failures.contains(where: { $0.contains("offerKindAccuracy") && $0.contains("below absolute floor") }))
        #expect(failResult.failures.contains(where: { $0.contains("actionRecall") && $0.contains("below absolute floor") }))
        #expect(failResult.failures.contains(where: { $0.contains("campaignTiersF1") && $0.contains("unavailable") }))
        #expect(failResult.failures.contains(where: { $0.contains("actionHallucinationRate") && $0.contains("above absolute ceiling") }))
        #expect(failResult.failures.contains(where: { $0.contains("p95LatencyMs") && $0.contains("p95 latency regressed") }))
    }

    // MARK: - RegionScope, NeedsReview Calibration & Triage Regression Gate

    @Test("EvalScorer scores regionScopeAccuracy and needsReview calibration, and diffTriage enforces recall/fallback/p95 gates")
    func regionScopeNeedsReviewAndTriageGate() {
        let anchor = ISO8601DateFormatter().date(from: "2026-12-10T10:00:00Z")!
        let cases: [ExtractionEvalCase] = [
            ExtractionEvalCase(
                id: "reg_1",
                sender: "95588",
                text: "【中国工商银行】上海地区信用卡领20元立减金",
                receivedAt: anchor,
                expected: ExpectedOffer(
                    isDeal: true,
                    offerKind: .reward,
                    domain: .bank,
                    canonicalIssuerName: "中国工商银行",
                    regionScope: "上海"
                )
            ),
            ExtractionEvalCase(
                id: "reg_2",
                sender: "95555",
                text: "【招商银行】深圳地区信用卡领15元满减券",
                receivedAt: anchor,
                expected: ExpectedOffer(
                    isDeal: true,
                    offerKind: .reward,
                    domain: .bank,
                    canonicalIssuerName: "招商银行",
                    regionScope: "深圳"
                )
            )
        ]

        let preds: [EvalPrediction] = [
            EvalPrediction(caseID: "reg_1", isDeal: true, offerKind: .reward, domain: .bank, issuerName: "中国工商银行", regionScope: "上海", needsReview: false, latencyMs: 100),
            EvalPrediction(caseID: "reg_2", isDeal: true, offerKind: .reward, domain: .bank, issuerName: "招商银行", regionScope: "全国", needsReview: true, latencyMs: 120)
        ]

        let report = EvalScorer.score(cases: cases, predictions: preds, backend: "test")
        #expect(report.regionScopeAccuracy == 0.5)
        #expect(report.needsReviewRate == 0.5)
        #expect(report.needsReviewErrorCaptureRate == 1.0)

        let triageBase = EvalScorer.scoreTriage(
            cases: cases,
            predictions: [
                EvalTriagePrediction(caseID: "reg_1", isDeal: true, latencyMs: 40),
                EvalTriagePrediction(caseID: "reg_2", isDeal: true, latencyMs: 50)
            ],
            backend: "base",
            batchCount: 2,
            batchFallbackCount: 0,
            fallbackItemCount: 0
        )
        let triageRegressed = EvalScorer.scoreTriage(
            cases: cases,
            predictions: [
                EvalTriagePrediction(caseID: "reg_1", isDeal: true, latencyMs: 100),
                EvalTriagePrediction(caseID: "reg_2", isDeal: false, latencyMs: 120)
            ],
            backend: "cand",
            batchCount: 2,
            batchFallbackCount: 1,
            fallbackItemCount: 2
        )

        #expect(triageBase.batchFallbackRate == 0.0)
        #expect(triageRegressed.batchFallbackRate == 0.5)
        let diff = RegressionDiffer.diffTriage(baseline: triageBase, candidate: triageRegressed)
        #expect(!diff.passed)
        #expect(diff.failures.contains(where: { $0.contains("triageRecall") }))
        #expect(diff.failures.contains(where: { $0.contains("batchFallbackRate") }))
        #expect(diff.failures.contains(where: { $0.contains("p95LatencyMs") }))
        #expect(diff.regressedCaseIDs == ["reg_2"])
    }

    // MARK: - Multi-Offer Splitting Suite

    @Test("Multi-offer fixture (multi_offer_v1.jsonl) is valid, PII-clean, passes self-check, and scorer catches over-split and cross-offer pollution")
    func multiOfferFixtureAndScorer() throws {
        let dir = fixturesDirectoryURL()
        let url = dir.appendingPathComponent("multi_offer_v1.jsonl")
        let cases = try EvalFixtureLoader.loadMultiOfferCases(from: url)
        #expect(cases.count >= 10)

        let summary = EvalFixtureLoader.validateMultiOffer(cases, fixtureDirectory: dir, auditImages: false)
        #expect(summary.isValid)
        #expect(summary.duplicateIDs.isEmpty)
        #expect(summary.piiLeaks.isEmpty)
        #expect(summary.schemaErrors.isEmpty)
        #expect(summary.singleOfferCases >= 3)
        #expect(summary.multiOfferCases >= 5)
        #expect(summary.zeroOfferCases >= 1)

        let selfCheck = EvalScorer.runMultiOfferSelfCheck(cases: cases)
        #expect(selfCheck.passed)
        #expect(selfCheck.oraclePassed)
        #expect(selfCheck.nullBaselineRejected)

        // Verify over-split and cross-offer URL pollution are caught on a 2-offer case
        let twoOfferCase = try #require(cases.first(where: { $0.id == "mo_two_banks_distinct_urls_03" }))
        let singleCardCase = try #require(cases.first(where: { $0.id == "mo_single_card_rules_abc_01" }))

        let flawedPreds: [MultiOfferEvalPrediction] = [
            // Cross-offer pollution: BOC offer also contains CMB's URL!
            MultiOfferEvalPrediction(
                caseID: twoOfferCase.id,
                offers: [
                    EvalPrediction(
                        caseID: "p0",
                        isDeal: true,
                        offerKind: .reward,
                        domain: .bank,
                        issuerName: "中国银行",
                        expireTime: EvalScorer.parseExpectedDate("2026-12-31", role: .expire),
                        actionEntries: [
                            ActionEntry(kind: .link, label: "link", value: "https://example.invalid/r/boc5010"),
                            ActionEntry(kind: .link, label: "link", value: "https://example.invalid/r/cmb15tel")
                        ],
                        latencyMs: 100
                    ),
                    EvalPrediction(
                        caseID: "p1",
                        isDeal: true,
                        offerKind: .reward,
                        domain: .bank,
                        issuerName: "招商银行",
                        expireTime: EvalScorer.parseExpectedDate("2026-12-28", role: .expire),
                        actionEntries: [
                            ActionEntry(kind: .link, label: "link", value: "https://example.invalid/r/cmb15tel")
                        ],
                        latencyMs: 100
                    )
                ],
                latencyMs: 150
            ),
            // Over-split: single card split into 2 offers and dropped its parent URL!
            MultiOfferEvalPrediction(
                caseID: singleCardCase.id,
                offers: [
                    EvalPrediction(caseID: "s0", isDeal: true, offerKind: .reward, domain: .bank, issuerName: "中国农业银行", actionEntries: [], latencyMs: 80),
                    EvalPrediction(caseID: "s1", isDeal: true, offerKind: .reward, domain: .bank, issuerName: "中国农业银行", actionEntries: [], latencyMs: 80)
                ],
                latencyMs: 120
            )
        ]

        let report = EvalScorer.scoreMultiOffer(cases: [twoOfferCase, singleCardCase], predictions: flawedPreds, backend: "test")
        #expect(report.overSplitRate == 0.5)
        #expect(report.exactCountMatchRate == 0.5)
        #expect((report.crossOfferPollutionRate ?? 0) > 0.0)
        #expect((report.actionRecall ?? 1.0) < 1.0)
    }

    // MARK: - Vision Image PII Sanitizer

    @Test("ImagePIISanitizer redacts PII spans at character level, preserves promo text, strips EXIF, and passes post-export Vision re-audit")
    func imagePIISanitizerEndToEnd() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("dealradar-img-sanitize-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let inputURL = tmpDir.appendingPathComponent("raw_poster.jpg")
        let outputURL = tmpDir.appendingPathComponent("sanitized_poster.png")

        // Render a crisp synthetic bank promo screenshot containing real PII + EXIF metadata
        let width = 1200
        let height = 640
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let ctx = try #require(CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        ctx.setFillColor(red: 0.98, green: 0.98, blue: 0.96, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))

        let lines: [(String, CGFloat)] = [
            ("招商银行信用卡 满100减30立减金", 520),
            ("尾号8492 持卡人专享福利", 410),
            ("联系手机 13912345678", 300),
            ("邮箱 wang.ming@realmail.com", 190)
        ]
        let font = CTFontCreateWithName("PingFangSC-Regular" as CFString, 42, nil)
        for (text, y) in lines {
            let attrs: [NSAttributedString.Key: Any] = [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(red: 0.1, green: 0.1, blue: 0.1, alpha: 1.0)
            ]
            let attrStr = NSAttributedString(string: text, attributes: attrs)
            let ctLine = CTLineCreateWithAttributedString(attrStr)
            ctx.textPosition = CGPoint(x: 60, y: y)
            CTLineDraw(ctLine, ctx)
        }

        let rawCGImage = try #require(ctx.makeImage())
        let dest = try #require(CGImageDestinationCreateWithURL(inputURL as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        let exifProps: [CFString: Any] = [
            kCGImagePropertyExifDictionary: [
                kCGImagePropertyExifUserComment: "Sensitive Device Metadata"
            ]
        ]
        CGImageDestinationAddImage(dest, rawCGImage, exifProps as CFDictionary)
        #expect(CGImageDestinationFinalize(dest))

        // Before sanitization, auditing the raw image must detect residual PII
        let preLeaks = try ImagePIISanitizer.auditImageForResidualPII(at: inputURL)
        #expect(!preLeaks.isEmpty)

        // Run character-level Vision PII sanitizer
        let report = try ImagePIISanitizer.sanitizeImage(at: inputURL, to: outputURL)
        #expect(report.isClean)
        #expect(report.residualPIILeaks.isEmpty)
        #expect(report.redactedItems.count >= 3)

        // Promo text must remain legible while PII tokens are gone
        #expect(report.postAuditOCRText.contains("招商银行"))
        #expect(report.postAuditOCRText.contains("100"))
        #expect(!report.postAuditOCRText.contains("8492"))
        #expect(!report.postAuditOCRText.contains("13912345678"))
        #expect(!report.postAuditOCRText.contains("realmail.com"))

        // Sensitive EXIF/GPS/TIFF metadata must be stripped on exported PNG
        let outSource = try #require(CGImageSourceCreateWithURL(outputURL as CFURL, nil))
        let outProps = CGImageSourceCopyPropertiesAtIndex(outSource, 0, nil) as? [CFString: Any]
        let outExif = outProps?[kCGImagePropertyExifDictionary] as? [CFString: Any]
        #expect(outExif?[kCGImagePropertyExifUserComment] == nil)
        #expect(outProps?[kCGImagePropertyGPSDictionary] == nil)
        #expect(outProps?[kCGImagePropertyTIFFDictionary] == nil)
    }

    // MARK: - DealRadarEval Keychain Bypass & Single-Shot Key Resolution

    @Test("resolveCloudAPIKey honors DEALRADAR_API_KEY and LAN skip without touching Keychain")
    func resolveCloudAPIKeyEnvironmentOverrides() {
        var lanSettings = AppSettings()
        lanSettings.aiEngineMode = .cloudAPI
        lanSettings.cloudProvider = .openAICompatible
        lanSettings.cloudBaseURL = "http://127.0.0.1:8000/v1"

        var publicSettings = AppSettings()
        publicSettings.aiEngineMode = .cloudAPI
        publicSettings.cloudProvider = .openAICompatible
        publicSettings.cloudBaseURL = "https://api.openai.com/v1"

        var keychainCalls = 0
        let loader: (CloudAPIProvider) -> String = { _ in
            keychainCalls += 1
            return "from-keychain"
        }

        // Explicit DEALRADAR_API_KEY bypasses Keychain for both public and LAN providers
        let explicitPublic = CloudAPIKeyResolver.resolveCloudAPIKey(
            for: publicSettings,
            environment: ["DEALRADAR_API_KEY": "  sk-explicit  "],
            keychainLoader: loader
        )
        #expect(explicitPublic == "sk-explicit")
        #expect(keychainCalls == 0)

        // DEALRADAR_SKIP_KEYCHAIN_LAN=1 bypasses Keychain for local/LAN OpenAI-compatible endpoints
        let lanNoKey = CloudAPIKeyResolver.resolveCloudAPIKey(
            for: lanSettings,
            environment: ["DEALRADAR_SKIP_KEYCHAIN_LAN": "1"],
            keychainLoader: loader
        )
        #expect(lanNoKey == "")
        #expect(keychainCalls == 0)

        let lanWithEnvKey = CloudAPIKeyResolver.resolveCloudAPIKey(
            for: lanSettings,
            environment: ["DEALRADAR_SKIP_KEYCHAIN_LAN": "1", "DEALRADAR_LAN_API_KEY": " lan-token "],
            keychainLoader: loader
        )
        #expect(lanWithEnvKey == "lan-token")
        #expect(keychainCalls == 0)

        // Public endpoints still fall back to Keychain when DEALRADAR_API_KEY is unset
        let publicFallback = CloudAPIKeyResolver.resolveCloudAPIKey(
            for: publicSettings,
            environment: ["DEALRADAR_SKIP_KEYCHAIN_LAN": "1"],
            keychainLoader: loader
        )
        #expect(publicFallback == "from-keychain")
        #expect(keychainCalls == 1)
    }

    @Test("DealRadarEval defaults local/LAN endpoints to skip Keychain and pre-resolves public keys once")
    func evalCloudAPIKeyPlanPreventsRepeatedKeychainPrompts() {
        var lanSettings = AppSettings()
        lanSettings.aiEngineMode = .cloudAPI
        lanSettings.cloudProvider = .openAICompatible
        lanSettings.cloudBaseURL = "http://127.0.0.1:8000/v1"

        var publicSettings = AppSettings()
        publicSettings.aiEngineMode = .cloudAPI
        publicSettings.cloudProvider = .openAICompatible
        publicSettings.cloudBaseURL = "https://api.openai.com/v1"

        // 1. Default LAN eval run skips Keychain completely (0 prompts)
        var calls = 0
        let lanPlan = DealRadarEvalMain.prepareCloudAPIKeyPlan(
            settings: lanSettings,
            cliAPIKey: nil,
            isOfflineReplay: false,
            environment: [:],
            keychainLoader: { _ in calls += 1; return "should-not-read" }
        )
        #expect(lanPlan.shouldSetSkipKeychainLAN == true)
        #expect(lanPlan.resolvedAPIKeyToCache == nil)
        #expect(lanPlan.errorMessage == nil)
        #expect(calls == 0)
        let lanResolver = CloudAPIKeyResolver.makeResolver(for: lanPlan, environment: [:])
        #expect(lanResolver(lanSettings) == "")

        // 2. Explicit --api-key bypasses Keychain for public cloud endpoints
        let cliPlan = DealRadarEvalMain.prepareCloudAPIKeyPlan(
            settings: publicSettings,
            cliAPIKey: "  sk-cli-123  ",
            isOfflineReplay: false,
            environment: [:],
            keychainLoader: { _ in calls += 1; return "should-not-read" }
        )
        #expect(cliPlan.resolvedAPIKeyToCache == "sk-cli-123")
        #expect(cliPlan.errorMessage == nil)
        #expect(calls == 0)
        let cliResolver = CloudAPIKeyResolver.makeResolver(for: cliPlan, environment: [:])
        #expect(cliResolver(publicSettings) == "sk-cli-123")

        // 3. Explicit DEALRADAR_API_KEY env bypasses Keychain
        let envPlan = DealRadarEvalMain.prepareCloudAPIKeyPlan(
            settings: publicSettings,
            cliAPIKey: nil,
            isOfflineReplay: false,
            environment: ["DEALRADAR_API_KEY": "sk-env-456"],
            keychainLoader: { _ in calls += 1; return "should-not-read" }
        )
        #expect(envPlan.resolvedAPIKeyToCache == nil)
        #expect(envPlan.errorMessage == nil)
        #expect(calls == 0)

        // 4. Public cloud without explicit key resolves Keychain ONCE and caches it for all workers
        let publicKeychainPlan = DealRadarEvalMain.prepareCloudAPIKeyPlan(
            settings: publicSettings,
            cliAPIKey: nil,
            isOfflineReplay: false,
            environment: [:],
            keychainLoader: { _ in calls += 1; return "sk-keychain-789" }
        )
        #expect(publicKeychainPlan.resolvedAPIKeyToCache == "sk-keychain-789")
        #expect(publicKeychainPlan.errorMessage == nil)
        #expect(calls == 1)

        // 5. Public cloud with denied/missing Keychain fails fast instead of prompting per fixture
        calls = 0
        let missingPublicPlan = DealRadarEvalMain.prepareCloudAPIKeyPlan(
            settings: publicSettings,
            cliAPIKey: nil,
            isOfflineReplay: false,
            environment: [:],
            keychainLoader: { _ in calls += 1; return "" }
        )
        #expect(missingPublicPlan.resolvedAPIKeyToCache == nil)
        #expect(missingPublicPlan.errorMessage != nil)
        #expect(calls == 1)

        // 6. Explicit DEALRADAR_SKIP_KEYCHAIN_LAN=0 probes Keychain once and suppresses further prompts if empty/denied
        calls = 0
        let optInLanDeniedPlan = DealRadarEvalMain.prepareCloudAPIKeyPlan(
            settings: lanSettings,
            cliAPIKey: nil,
            isOfflineReplay: false,
            environment: ["DEALRADAR_SKIP_KEYCHAIN_LAN": "0"],
            keychainLoader: { _ in calls += 1; return "" }
        )
        #expect(optInLanDeniedPlan.shouldSetSkipKeychainLAN == true)
        #expect(optInLanDeniedPlan.errorMessage == nil)
        #expect(calls == 1)

        // 7. Offline replay never touches Keychain even for public cloud settings
        calls = 0
        let replayPlan = DealRadarEvalMain.prepareCloudAPIKeyPlan(
            settings: publicSettings,
            cliAPIKey: nil,
            isOfflineReplay: true,
            environment: [:],
            keychainLoader: { _ in calls += 1; return "should-not-read" }
        )
        #expect(replayPlan.errorMessage == nil)
        #expect(calls == 0)
    }
}
