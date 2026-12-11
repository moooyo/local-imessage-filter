import DealRadarCore
@testable import DealRadarEval
import Foundation
import Testing

@Suite("DealRadar Offline AI Evaluation Harness Tests")
struct DealRadarEvalTests {

    private func goldenFixtureURL() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // DealRadarTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // repo root
            .appendingPathComponent("EvalFixtures")
            .appendingPathComponent("golden_v1.jsonl")
    }

    // MARK: - Golden Fixture Loading & Coverage

    @Test("Golden JSONL fixture loads cleanly and covers all domains, kinds, completion notices, and hard negatives")
    func goldenFixtureLoadingAndCoverage() throws {
        let url = goldenFixtureURL()
        let cases = try EvalFixtureLoader.loadExtractionCases(from: url)
        #expect(cases.count == 20)

        let summary = EvalFixtureLoader.validate(cases)
        #expect(summary.isValid)
        #expect(summary.duplicateIDs.isEmpty)
        #expect(summary.positiveCases == 15)
        #expect(summary.negativeCases == 5)
        #expect(summary.completionNoticeCount >= 2)

        for domain in DealDomain.allCases {
            #expect(summary.domainCounts[domain, default: 0] >= 1)
        }
        for kind in OfferKind.allCases {
            #expect(summary.offerKindCounts[kind, default: 0] >= 1)
        }

        // Verify JSONL encode/decode round-trip fidelity
        let encoded = try EvalFixtureLoader.encodeExtractionCases(cases)
        let reparsed = try EvalFixtureLoader.parseExtractionCases(from: encoded)
        #expect(reparsed == cases)
    }

    // MARK: - PII Sanitizer

    @Test("PIISanitizer redacts sensitive tokens while preserving official shortcodes and institution brackets")
    func piiSanitizerRedactionAndPreservation() {
        let rawSMS = """
        【招商银行】尊敬的持卡人，您卡号6222021234567890123（尾号8492）已报名活动，\
        联系手机13912345678，短信验证码为739201，兑换码：AB12-CD34，\
        点击 https://t.cn/A6RealToken?uid=9981 领取。如有疑问致电95555或95533、95588、95516。
        """

        let sanitized = PIISanitizer.sanitize(rawSMS)

        // Preserved signals
        #expect(sanitized.contains("【招商银行】"))
        #expect(sanitized.contains("95555"))
        #expect(sanitized.contains("95533"))
        #expect(sanitized.contains("95588"))
        #expect(sanitized.contains("95516"))

        // Redacted PII
        #expect(!sanitized.contains("6222021234567890123"))
        #expect(sanitized.contains("6222020000000000000"))

        #expect(!sanitized.contains("尾号8492"))
        #expect(sanitized.contains("尾号0000"))

        #expect(!sanitized.contains("13912345678"))
        #expect(sanitized.contains("13800000000"))

        #expect(!sanitized.contains("739201"))
        #expect(sanitized.contains("验证码为000000"))

        #expect(!sanitized.contains("AB12-CD34"))
        #expect(sanitized.contains("兑换码：XX00-XX00"))

        #expect(!sanitized.contains("https://t.cn/A6RealToken"))
        #expect(sanitized.contains("https://example.invalid/redacted"))

        // Determinism check
        #expect(PIISanitizer.sanitize(rawSMS) == sanitized)
    }

    @Test("PIISanitizer redacts OTP before keyword and sanitizes personal mobile senders without touching official gateways")
    func piiSanitizerSenderAndReverseOTP() {
        let otpText = "【中国工商银行】482910为您的短信验证码，5分钟内有效。"
        let sanitizedOTP = PIISanitizer.sanitize(otpText)
        #expect(sanitizedOTP.contains("【中国工商银行】"))
        #expect(!sanitizedOTP.contains("482910"))
        #expect(sanitizedOTP.contains("000000为您的短信验证码"))

        #expect(PIISanitizer.sanitizeSender("95555") == "95555")
        #expect(PIISanitizer.sanitizeSender("1069095588") == "1069095588")
        #expect(PIISanitizer.sanitizeSender("13987654321") == "13800000000")
    }

    // MARK: - EvalScorer

    @Test("EvalScorer computes exact metrics including alias canonicalization, expiry tolerance, and action hallucination detection")
    func evalScorerExactMetrics() {
        let anchor = ISO8601DateFormatter().date(from: "2026-08-03T09:00:00Z")!
        let aug31 = EvalScorer.parseExpectedDate("2026-08-31")!
        let sep10 = EvalScorer.parseExpectedDate("2026-09-10")!

        let cases: [ExtractionEvalCase] = [
            // Case 1: Positive campaign (will be predicted accurately with issuer alias + within 24h expiry)
            ExtractionEvalCase(
                id: "c1_campaign",
                sender: "95555",
                text: "【招商银行】累计消费满20000元赠88元刷卡金，链接 https://example.invalid/cmb-aug88",
                receivedAt: anchor,
                expected: ExpectedOffer(
                    isDeal: true,
                    offerKind: .campaign,
                    domain: .bank,
                    canonicalIssuerName: "招商银行",
                    isCompletionNotice: false,
                    expireTimeISO: "2026-08-31",
                    expireToleranceHours: 24,
                    requiredLinks: ["https://example.invalid/cmb-aug88"],
                    campaign: ExpectedCampaign(
                        recurrence: .oneTime,
                        progressUnit: .cny,
                        targetValue: 20000
                    )
                )
            ),
            // Case 2: Positive completion reward (will have hallucinated coupon code & wrong expiry)
            ExtractionEvalCase(
                id: "c2_completion",
                sender: "95188",
                text: "【支付宝】恭喜您在8月月月刷达标，获得15元立减金兑换码 DEMO-8821-K9，2026年9月10日前兑换。",
                receivedAt: anchor,
                expected: ExpectedOffer(
                    isDeal: true,
                    offerKind: .reward,
                    domain: .payment,
                    canonicalIssuerName: "支付宝",
                    isCompletionNotice: true,
                    expireTimeISO: "2026-09-10",
                    expireToleranceHours: 24,
                    requiredCodes: ["DEMO-8821-K9"]
                )
            ),
            // Case 3: Positive airline deal (will be missed -> FN)
            ExtractionEvalCase(
                id: "c3_missed",
                sender: "95583",
                text: "【中国国航】乘坐国内航班满2次赠2000里程。",
                receivedAt: anchor,
                expected: ExpectedOffer(
                    isDeal: true,
                    offerKind: .campaign,
                    domain: .airline,
                    canonicalIssuerName: "中国国航",
                    isCompletionNotice: false,
                    expireTimeISO: nil,
                    campaign: ExpectedCampaign(
                        recurrence: .oneTime,
                        progressUnit: .count,
                        targetValue: 2
                    )
                )
            ),
            // Case 4: Hard negative OTP (correctly rejected -> TN)
            ExtractionEvalCase(
                id: "c4_neg_tn",
                expectedMessageType: "other_noise",
                sender: "95555",
                text: "【招商银行】您的短信验证码为000000。",
                receivedAt: anchor,
                expected: ExpectedOffer(isDeal: false)
            ),
            // Case 5: Hard negative retail ad (falsely accepted -> FP)
            ExtractionEvalCase(
                id: "c5_neg_fp",
                expectedMessageType: "other_noise",
                sender: "106900005678",
                text: "【京东买药】满199减30。",
                receivedAt: anchor,
                expected: ExpectedOffer(isDeal: false)
            )
        ]

        let predictions: [EvalPrediction] = [
            // c1: TP, alias "招行信用卡" resolves to "招商银行", expiry +12h (within ±24h), verified link, exact campaign target
            EvalPrediction(
                caseID: "c1_campaign",
                isDeal: true,
                offerKind: .campaign,
                domain: .bank,
                issuerName: "招行信用卡",
                isCompletionNotice: false,
                expireTime: aug31.addingTimeInterval(12 * 3600),
                actionEntries: [
                    ActionEntry(kind: .link, label: "报名链接", value: "https://example.invalid/cmb-aug88")
                ],
                campaignDetails: CampaignDetails(
                    recurrence: .oneTime,
                    progressUnit: .cny,
                    targetValue: 20000
                ),
                latencyMs: 100
            ),
            // c2: TP, correct kind/domain/issuer/completionNotice, but expiry off by 72h & hallucinated coupon code!
            EvalPrediction(
                caseID: "c2_completion",
                isDeal: true,
                offerKind: .reward,
                domain: .payment,
                issuerName: "Alipay",
                isCompletionNotice: true,
                expireTime: sep10.addingTimeInterval(72 * 3600),
                actionEntries: [
                    ActionEntry(kind: .couponCode, label: "兑换码", value: "HALLUCINATED-9999")
                ],
                latencyMs: 200
            ),
            // c3: FN
            EvalPrediction(
                caseID: "c3_missed",
                isDeal: false,
                latencyMs: 150
            ),
            // c4: TN
            EvalPrediction(
                caseID: "c4_neg_tn",
                isDeal: false,
                latencyMs: 50
            ),
            // c5: FP
            EvalPrediction(
                caseID: "c5_neg_fp",
                isDeal: true,
                offerKind: .reward,
                domain: .payment,
                issuerName: "京东支付",
                latencyMs: 100
            )
        ]

        let report = EvalScorer.score(cases: cases, predictions: predictions, backend: "testBackend")

        #expect(report.totalCases == 5)
        #expect(report.evaluatedCases == 5)
        #expect(report.truePositives == 2)
        #expect(report.falsePositives == 1)
        #expect(report.trueNegatives == 1)
        #expect(report.falseNegatives == 1)

        // Precision = 2/3, Recall = 2/3, F1 = 2/3
        #expect(abs(report.dealPrecision - (2.0 / 3.0)) < 1e-9)
        #expect(abs(report.dealRecall - (2.0 / 3.0)) < 1e-9)
        #expect(abs(report.dealF1 - (2.0 / 3.0)) < 1e-9)

        // Over 2 TPs: offerKind 2/2, issuer 2/2 (via canonicalName), domain 2/2, expire 1/2, hallucination 1/2, campaign 1/1, completion F1 1.0
        #expect(abs(report.offerKindAccuracy - 1.0) < 1e-9)
        #expect(abs(report.issuerCanonicalAccuracy - 1.0) < 1e-9)
        #expect(abs(report.domainAccuracy - 1.0) < 1e-9)
        #expect(abs(report.expireTimeAccuracy - 0.5) < 1e-9)
        #expect(abs(report.actionHallucinationRate - 0.5) < 1e-9)
        #expect(abs(report.campaignTargetAccuracy - 1.0) < 1e-9)
        #expect(abs(report.completionNoticeF1 - 1.0) < 1e-9)
        #expect(abs(report.avgLatencyMs - 120.0) < 1e-9)

        // Verify diagnostics pinpoint hallucinated action entry on c2
        let c2Diag = report.diagnostics.first { $0.caseID == "c2_completion" }
        #expect(c2Diag?.passed == false)
        #expect(c2Diag?.reasons.contains(where: { $0.contains("unverified actionEntries") }) == true)
    }

    // MARK: - RegressionDiffer

    @Test("RegressionDiffer passes on healthy candidate and fails on floor, relative drop, hallucination, and latency regressions")
    func regressionDifferGating() {
        let baseline = EvalMetricsReport(
            backend: "appleOnDevice",
            totalCases: 20,
            evaluatedCases: 20,
            truePositives: 15,
            falsePositives: 0,
            trueNegatives: 5,
            falseNegatives: 0,
            dealPrecision: 0.99,
            dealRecall: 0.99,
            dealF1: 0.99,
            offerKindAccuracy: 0.98,
            issuerCanonicalAccuracy: 0.99,
            domainAccuracy: 0.99,
            expireTimeAccuracy: 0.96,
            actionHallucinationRate: 0.0,
            campaignTargetAccuracy: 0.95,
            completionNoticeF1: 0.96,
            avgLatencyMs: 200.0,
            diagnostics: [
                EvalCaseDiagnostic(caseID: "case_a", passed: true, expectedIsDeal: true, predictedIsDeal: true, reasons: [], latencyMs: 180),
                EvalCaseDiagnostic(caseID: "case_b", passed: false, expectedIsDeal: true, predictedIsDeal: false, reasons: ["FN"], latencyMs: 220)
            ]
        )

        // 1. Healthy candidate passes
        let healthyCandidate = EvalMetricsReport(
            backend: "appleOnDevice",
            totalCases: 20,
            evaluatedCases: 20,
            truePositives: 15,
            falsePositives: 0,
            trueNegatives: 5,
            falseNegatives: 0,
            dealPrecision: 0.99,
            dealRecall: 0.99,
            dealF1: 0.99,
            offerKindAccuracy: 0.98,
            issuerCanonicalAccuracy: 0.99,
            domainAccuracy: 0.99,
            expireTimeAccuracy: 0.97,
            actionHallucinationRate: 0.0,
            campaignTargetAccuracy: 0.96,
            completionNoticeF1: 0.96,
            avgLatencyMs: 210.0, // +5% within 15% budget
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

        // 2. Regressed candidate fails multiple gates:
        //    - dealF1 drops by -0.025 (exceeds 0.015 relative drop budget even though 0.965 > 0.955 floor)
        //    - offerKindAccuracy drops to 0.90 (below 0.94 floor)
        //    - actionHallucinationRate rises to 0.05 (above 0.01 ceiling)
        //    - avgLatencyMs rises to 260ms (+30% > +15% budget)
        let regressedCandidate = EvalMetricsReport(
            backend: "appleOnDevice",
            totalCases: 20,
            evaluatedCases: 20,
            truePositives: 14,
            falsePositives: 1,
            trueNegatives: 4,
            falseNegatives: 1,
            dealPrecision: 0.965,
            dealRecall: 0.965,
            dealF1: 0.965,
            offerKindAccuracy: 0.90,
            issuerCanonicalAccuracy: 0.99,
            domainAccuracy: 0.99,
            expireTimeAccuracy: 0.96,
            actionHallucinationRate: 0.05,
            campaignTargetAccuracy: 0.95,
            completionNoticeF1: 0.96,
            avgLatencyMs: 260.0,
            diagnostics: [
                EvalCaseDiagnostic(caseID: "case_a", passed: false, expectedIsDeal: true, predictedIsDeal: false, reasons: ["FN"], latencyMs: 260),
                EvalCaseDiagnostic(caseID: "case_b", passed: false, expectedIsDeal: true, predictedIsDeal: false, reasons: ["FN"], latencyMs: 260)
            ]
        )

        let failResult = RegressionDiffer.diff(baseline: baseline, candidate: regressedCandidate)
        #expect(!failResult.passed)
        #expect(failResult.regressedCaseIDs == ["case_a"])
        #expect(failResult.failures.contains(where: { $0.contains("dealF1") && $0.contains("regressed beyond budget") }))
        #expect(failResult.failures.contains(where: { $0.contains("offerKindAccuracy") && $0.contains("below absolute floor") }))
        #expect(failResult.failures.contains(where: { $0.contains("actionHallucinationRate") && $0.contains("above absolute ceiling") }))
        #expect(failResult.failures.contains(where: { $0.contains("avgLatencyMs") && $0.contains("latency regressed") }))
    }
}
