import DealRadarCore
import Foundation

/// Role of an expected date-only string (`YYYY-MM-DD`) when converted to a concrete `Date`.
public enum ExpectedDateRole: Sendable {
    case start
    case expire
}

/// Automated metrics scorer for extraction and Stage-1 triage evaluation runs.
public enum EvalScorer {
    public static func score(
        cases: [ExtractionEvalCase],
        predictions: [EvalPrediction],
        backend: String = "unknown",
        defaultExpireToleranceHours: Double = 2.0,
        defaultStartToleranceHours: Double = 2.0,
        timeZone: TimeZone = .current
    ) -> EvalMetricsReport {
        var predictionMap: [String: EvalPrediction] = [:]
        var duplicatePredictionIDs = Set<String>()
        for pred in predictions {
            if predictionMap[pred.caseID] != nil {
                duplicatePredictionIDs.insert(pred.caseID)
            }
            predictionMap[pred.caseID] = pred
        }

        var evaluatedCases = 0
        var infraErrorCount = 0
        var tp = 0
        var fp = 0
        var tn = 0
        var fn = 0

        var offerKindMatched = 0
        var offerKindTotal = 0

        var issuerMatched = 0
        var issuerTotal = 0

        var domainMatched = 0
        var domainTotal = 0

        var startMatched = 0
        var startTotal = 0

        var expireMatched = 0
        var expireTotal = 0

        var actionRequiredMatched = 0
        var actionRequiredTotal = 0
        var hallucinatedActionCases = 0

        var campaignTargetMatched = 0
        var campaignTargetTotal = 0

        var campaignRecurrenceMatched = 0
        var campaignRecurrenceTotal = 0

        var tierTP = 0
        var tierFP = 0
        var tierFN = 0
        var tierCasesEvaluated = 0

        var campaignKeywordsMatched = 0
        var campaignKeywordsTotal = 0

        var completionTP = 0
        var completionFP = 0
        var completionFN = 0
        var completionCasesEvaluated = 0

        var completionHintMatched = 0
        var completionHintTotal = 0

        var successfulLatencies: [Double] = []
        var sliceTotals: [String: Int] = [:]
        var slicePassed: [String: Int] = [:]
        var sliceInfraErrors: [String: Int] = [:]

        var diagnostics: [EvalCaseDiagnostic] = []
        diagnostics.reserveCapacity(cases.count)

        for evalCase in cases {
            let sliceKey = evalCase.expectedMessageType
            sliceTotals[sliceKey, default: 0] += 1

            guard let pred = predictionMap[evalCase.id] else {
                infraErrorCount += 1
                sliceInfraErrors[sliceKey, default: 0] += 1
                diagnostics.append(EvalCaseDiagnostic(
                    caseID: evalCase.id,
                    passed: false,
                    expectedIsDeal: evalCase.expected.isDeal,
                    predictedIsDeal: false,
                    isInfraError: true,
                    reasons: ["Missing prediction"],
                    latencyMs: 0
                ))
                continue
            }

            evaluatedCases += 1
            var caseReasons: [String] = []

            if duplicatePredictionIDs.contains(evalCase.id) {
                caseReasons.append("Duplicate prediction recorded for caseID '\(evalCase.id)'")
            }

            // Isolate infrastructure/runtime errors so crashes never contaminate TN/FN or model latency.
            if pred.isInfraError {
                infraErrorCount += 1
                sliceInfraErrors[sliceKey, default: 0] += 1
                caseReasons.append("Infra/runtime error: \(pred.errorMessage ?? "unknown")")
                diagnostics.append(EvalCaseDiagnostic(
                    caseID: evalCase.id,
                    passed: false,
                    expectedIsDeal: evalCase.expected.isDeal,
                    predictedIsDeal: pred.isDeal,
                    isInfraError: true,
                    reasons: caseReasons,
                    latencyMs: pred.latencyMs
                ))
                continue
            }

            successfulLatencies.append(pred.latencyMs)

            let expected = evalCase.expected
            switch (expected.isDeal, pred.isDeal) {
            case (true, true):
                tp += 1
            case (false, true):
                fp += 1
                caseReasons.append("False positive: expected non-deal (\(evalCase.expectedMessageType)), predicted deal")
            case (false, false):
                tn += 1
            case (true, false):
                fn += 1
                caseReasons.append("False negative: expected deal, predicted non-deal")
            }

            if expected.isDeal && pred.isDeal {
                // 1. OfferKind accuracy
                if let expectedKind = expected.offerKind {
                    offerKindTotal += 1
                    if pred.offerKind == expectedKind {
                        offerKindMatched += 1
                    } else {
                        caseReasons.append("offerKind mismatch: expected \(expectedKind.rawValue), got \(pred.offerKind.rawValue)")
                    }
                }

                // 2. Exact canonical issuer accuracy (independent of production IssuerRegistry so canonicalization bugs surface)
                if let expectedIssuer = expected.canonicalIssuerName {
                    issuerTotal += 1
                    let normExpected = normalizeCanonicalIssuer(expectedIssuer)
                    let normPredicted = normalizeCanonicalIssuer(pred.issuerName)
                    if normPredicted == normExpected {
                        issuerMatched += 1
                    } else {
                        caseReasons.append("issuer mismatch: expected '\(expectedIssuer)', got '\(pred.issuerName)'")
                    }
                }

                // 3. Domain accuracy
                if let expectedDomain = expected.domain {
                    domainTotal += 1
                    if pred.domain == expectedDomain {
                        domainMatched += 1
                    } else {
                        caseReasons.append("domain mismatch: expected \(expectedDomain.rawValue), got \(pred.domain.rawValue)")
                    }
                }

                // 4. StartTime accuracy (scored whenever expected.startTimeISO is specified)
                if let expectedStartISO = expected.startTimeISO {
                    startTotal += 1
                    let toleranceHours = expected.expireToleranceHours ?? defaultStartToleranceHours
                    if let expectedDate = parseExpectedDate(expectedStartISO, role: .start, timeZone: timeZone),
                       let predictedDate = pred.startTime {
                        let diffHours = abs(predictedDate.timeIntervalSince(expectedDate)) / 3600.0
                        if diffHours <= toleranceHours {
                            startMatched += 1
                        } else {
                            caseReasons.append(String(format: "startTime outside tolerance: diff %.1fh > %.1fh (expected %@)", diffHours, toleranceHours, expectedStartISO))
                        }
                    } else {
                        caseReasons.append("startTime missing: expected \(expectedStartISO), got nil")
                    }
                }

                // 5. ExpireTime accuracy (also catches hallucinated expiry on undated deals)
                expireTotal += 1
                if let expectedISO = expected.expireTimeISO {
                    let toleranceHours = expected.expireToleranceHours ?? defaultExpireToleranceHours
                    if let expectedDate = parseExpectedDate(expectedISO, role: .expire, timeZone: timeZone),
                       let predictedDate = pred.expireTime {
                        let diffHours = abs(predictedDate.timeIntervalSince(expectedDate)) / 3600.0
                        if diffHours <= toleranceHours {
                            expireMatched += 1
                        } else {
                            caseReasons.append(String(format: "expireTime outside tolerance: diff %.1fh > %.1fh (expected %@)", diffHours, toleranceHours, expectedISO))
                        }
                    } else {
                        caseReasons.append("expireTime missing: expected \(expectedISO), got nil")
                    }
                } else {
                    if pred.expireTime == nil {
                        expireMatched += 1
                    } else {
                        caseReasons.append("expireTime hallucinated on undated offer")
                    }
                }

                // Consistency guard: startTime must never be >= expireTime
                if let start = pred.startTime, let expire = pred.expireTime, start >= expire {
                    caseReasons.append("invalid time window: startTime >= expireTime")
                }

                // 6. ActionEntry hallucination check (independent word-boundary verifier)
                let unverifiedEntries = pred.actionEntries.filter { entry in
                    guard entry.kind == .couponCode || entry.kind == .passphrase || entry.kind == .link else {
                        return false
                    }
                    return !isTokenGroundedInSource(
                        entry.value,
                        kind: entry.kind,
                        sourceText: evalCase.text,
                        ocrText: pred.ocrText
                    )
                }
                if !unverifiedEntries.isEmpty && !expected.allowUnverifiedActionEntries {
                    hallucinatedActionCases += 1
                    let desc = unverifiedEntries
                        .map { "\($0.kind.rawValue):'\($0.value)'" }
                        .joined(separator: ", ")
                    caseReasons.append("unverified actionEntries: [\(desc)]")
                }

                // 7. ActionEntry recall (requiredCodes + requiredLinks)
                let predictedCodeValues = pred.actionEntries
                    .filter { $0.kind == .couponCode || $0.kind == .passphrase }
                    .map { normalizeCodeValue($0.value) }
                for reqCode in expected.requiredCodes {
                    actionRequiredTotal += 1
                    let normReq = normalizeCodeValue(reqCode)
                    if predictedCodeValues.contains(normReq) {
                        actionRequiredMatched += 1
                    } else {
                        caseReasons.append("missing requiredCode: '\(reqCode)'")
                    }
                }

                let predictedLinkValues = pred.actionEntries
                    .filter { $0.kind == .link || $0.kind == .qrCode }
                    .map { normalizeLinkValue($0.value) }
                for reqLink in expected.requiredLinks {
                    actionRequiredTotal += 1
                    let normReq = normalizeLinkValue(reqLink)
                    if predictedLinkValues.contains(normReq) {
                        actionRequiredMatched += 1
                    } else {
                        caseReasons.append("missing requiredLink: '\(reqLink)'")
                    }
                }

                // 8. Campaign fields (target, recurrence, tiers F1, reward/payout keywords)
                if let expectedCampaign = expected.campaign {
                    campaignTargetTotal += 1
                    campaignRecurrenceTotal += 1

                    if let predCampaign = pred.campaignDetails {
                        // 8a. ProgressUnit + TargetValue
                        let unitMatches = predCampaign.progressUnit == expectedCampaign.progressUnit
                        let actualTarget = predCampaign.targetValue > 0
                            ? predCampaign.targetValue
                            : (predCampaign.tiers.map(\.targetValue).max() ?? 0)
                        let toleranceRatio = expectedCampaign.targetToleranceRatio ?? 0.0
                        let allowedDiff = max(1e-6, abs(expectedCampaign.targetValue) * toleranceRatio)
                        let targetMatches = abs(actualTarget - expectedCampaign.targetValue) <= allowedDiff

                        if unitMatches && targetMatches {
                            campaignTargetMatched += 1
                        } else {
                            caseReasons.append(
                                "campaign target mismatch: expected (\(expectedCampaign.progressUnit.rawValue), \(expectedCampaign.targetValue)), got (\(predCampaign.progressUnit.rawValue), \(actualTarget))"
                            )
                        }

                        // 8b. Recurrence
                        if predCampaign.recurrence == expectedCampaign.recurrence {
                            campaignRecurrenceMatched += 1
                        } else {
                            caseReasons.append(
                                "campaign recurrence mismatch: expected \(expectedCampaign.recurrence.rawValue), got \(predCampaign.recurrence.rawValue)"
                            )
                        }

                        // 8c. Tiers F1 (when expected fixture specifies multi-tier breakdown)
                        if !expectedCampaign.tiers.isEmpty {
                            tierCasesEvaluated += 1
                            var matchedPredIndices = Set<Int>()
                            for expTier in expectedCampaign.tiers {
                                let tierAllowedDiff = max(1e-6, abs(expTier.targetValue) * toleranceRatio)
                                if let matchIdx = predCampaign.tiers.enumerated().first(where: { idx, pTier in
                                    !matchedPredIndices.contains(idx)
                                        && abs(pTier.targetValue - expTier.targetValue) <= tierAllowedDiff
                                        && containsAllKeywords(expTier.rewardKeywords, in: pTier.rewardDescription)
                                })?.offset {
                                    matchedPredIndices.insert(matchIdx)
                                    tierTP += 1
                                } else {
                                    tierFN += 1
                                    caseReasons.append("missing/mismatched campaign tier: target=\(expTier.targetValue), keywords=\(expTier.rewardKeywords)")
                                }
                            }
                            let unmatchedPred = predCampaign.tiers.count - matchedPredIndices.count
                            if unmatchedPred > 0 {
                                tierFP += unmatchedPred
                                caseReasons.append("unexpected extra campaign tiers: \(unmatchedPred)")
                            }
                        }

                        // 8d. Reward keywords & payout timing keywords
                        if !expectedCampaign.rewardKeywords.isEmpty {
                            campaignKeywordsTotal += 1
                            if containsAllKeywords(expectedCampaign.rewardKeywords, in: predCampaign.rewardDescription) {
                                campaignKeywordsMatched += 1
                            } else {
                                caseReasons.append("campaign rewardDescription missing keywords \(expectedCampaign.rewardKeywords): got '\(predCampaign.rewardDescription)'")
                            }
                        }
                        if !expectedCampaign.payoutTimingKeywords.isEmpty {
                            campaignKeywordsTotal += 1
                            if containsAllKeywords(expectedCampaign.payoutTimingKeywords, in: predCampaign.payoutTiming) {
                                campaignKeywordsMatched += 1
                            } else {
                                caseReasons.append("campaign payoutTiming missing keywords \(expectedCampaign.payoutTimingKeywords): got '\(predCampaign.payoutTiming)'")
                            }
                        }
                    } else {
                        caseReasons.append("campaign details missing for expected campaign")
                        if !expectedCampaign.tiers.isEmpty {
                            tierCasesEvaluated += 1
                            tierFN += expectedCampaign.tiers.count
                        }
                        if !expectedCampaign.rewardKeywords.isEmpty {
                            campaignKeywordsTotal += 1
                        }
                        if !expectedCampaign.payoutTimingKeywords.isEmpty {
                            campaignKeywordsTotal += 1
                        }
                    }
                }

                // 9. Completion notice F1 + completedCampaignHintKeywords
                let expectedCompletion = expected.isCompletionNotice ?? false
                let predictedCompletion = pred.isCompletionNotice
                if expectedCompletion || predictedCompletion {
                    completionCasesEvaluated += 1
                }
                switch (expectedCompletion, predictedCompletion) {
                case (true, true):
                    completionTP += 1
                case (false, true):
                    completionFP += 1
                    caseReasons.append("isCompletionNotice false positive")
                case (true, false):
                    completionFN += 1
                    caseReasons.append("isCompletionNotice false negative")
                case (false, false):
                    break
                }

                if expectedCompletion, let hintKeywords = expected.completedCampaignHintKeywords, !hintKeywords.isEmpty {
                    completionHintTotal += 1
                    if predictedCompletion && containsAllKeywords(hintKeywords, in: pred.completedCampaignHint) {
                        completionHintMatched += 1
                    } else {
                        caseReasons.append("completedCampaignHint missing keywords \(hintKeywords): got '\(pred.completedCampaignHint)'")
                    }
                }
            }

            let passed = caseReasons.isEmpty
            if passed {
                slicePassed[sliceKey, default: 0] += 1
            }

            diagnostics.append(EvalCaseDiagnostic(
                caseID: evalCase.id,
                passed: passed,
                expectedIsDeal: expected.isDeal,
                predictedIsDeal: pred.isDeal,
                isInfraError: false,
                reasons: caseReasons,
                latencyMs: pred.latencyMs
            ))
        }

        let precision: Double = (tp + fp) > 0
            ? Double(tp) / Double(tp + fp)
            : (fn == 0 ? 1.0 : 0.0)
        let recall: Double = (tp + fn) > 0
            ? Double(tp) / Double(tp + fn)
            : 0.0
        let f1: Double = (precision + recall) > 0
            ? (2.0 * precision * recall) / (precision + recall)
            : 0.0

        let hardNegDenom = tn + fp
        let hardNegativeRejectionRate: Double? = hardNegDenom > 0
            ? Double(tn) / Double(hardNegDenom)
            : nil

        let offerKindAccuracy: Double? = offerKindTotal > 0 ? Double(offerKindMatched) / Double(offerKindTotal) : nil
        let issuerCanonicalAccuracy: Double? = issuerTotal > 0 ? Double(issuerMatched) / Double(issuerTotal) : nil
        let domainAccuracy: Double? = domainTotal > 0 ? Double(domainMatched) / Double(domainTotal) : nil
        let startTimeAccuracy: Double? = startTotal > 0 ? Double(startMatched) / Double(startTotal) : nil
        let expireTimeAccuracy: Double? = expireTotal > 0 ? Double(expireMatched) / Double(expireTotal) : nil
        let actionRecall: Double? = actionRequiredTotal > 0 ? Double(actionRequiredMatched) / Double(actionRequiredTotal) : nil
        let actionHallucinationRate: Double? = tp > 0 ? Double(hallucinatedActionCases) / Double(tp) : nil
        let campaignTargetAccuracy: Double? = campaignTargetTotal > 0 ? Double(campaignTargetMatched) / Double(campaignTargetTotal) : nil
        let campaignRecurrenceAccuracy: Double? = campaignRecurrenceTotal > 0 ? Double(campaignRecurrenceMatched) / Double(campaignRecurrenceTotal) : nil

        let campaignTiersF1: Double? = tierCasesEvaluated > 0
            ? ((2 * tierTP + tierFP + tierFN) > 0 ? Double(2 * tierTP) / Double(2 * tierTP + tierFP + tierFN) : 0.0)
            : nil
        let campaignKeywordsAccuracy: Double? = campaignKeywordsTotal > 0
            ? Double(campaignKeywordsMatched) / Double(campaignKeywordsTotal)
            : nil

        let completionNoticeF1: Double? = completionCasesEvaluated > 0
            ? Double(2 * completionTP) / Double(2 * completionTP + completionFP + completionFN)
            : nil
        let completionHintAccuracy: Double? = completionHintTotal > 0
            ? Double(completionHintMatched) / Double(completionHintTotal)
            : nil

        let avgLatencyMs = successfulLatencies.isEmpty
            ? 0.0
            : successfulLatencies.reduce(0.0, +) / Double(successfulLatencies.count)
        let p50LatencyMs = percentile(successfulLatencies, p: 0.50)
        let p95LatencyMs = percentile(successfulLatencies, p: 0.95)
        let infraErrorRate = cases.isEmpty ? 0.0 : Double(infraErrorCount) / Double(cases.count)

        var breakdown: [String: EvalSliceBreakdown] = [:]
        for (key, total) in sliceTotals {
            breakdown[key] = EvalSliceBreakdown(
                total: total,
                passed: slicePassed[key, default: 0],
                infraErrors: sliceInfraErrors[key, default: 0]
            )
        }

        return EvalMetricsReport(
            backend: backend,
            generatedAt: Date(),
            totalCases: cases.count,
            evaluatedCases: evaluatedCases,
            infraErrorCount: infraErrorCount,
            infraErrorRate: infraErrorRate,
            truePositives: tp,
            falsePositives: fp,
            trueNegatives: tn,
            falseNegatives: fn,
            dealPrecision: precision,
            dealRecall: recall,
            dealF1: f1,
            hardNegativeRejectionRate: hardNegativeRejectionRate,
            offerKindAccuracy: offerKindAccuracy,
            issuerCanonicalAccuracy: issuerCanonicalAccuracy,
            domainAccuracy: domainAccuracy,
            startTimeAccuracy: startTimeAccuracy,
            expireTimeAccuracy: expireTimeAccuracy,
            actionRecall: actionRecall,
            actionHallucinationRate: actionHallucinationRate,
            campaignTargetAccuracy: campaignTargetAccuracy,
            campaignRecurrenceAccuracy: campaignRecurrenceAccuracy,
            campaignTiersF1: campaignTiersF1,
            campaignKeywordsAccuracy: campaignKeywordsAccuracy,
            completionNoticeF1: completionNoticeF1,
            completionHintAccuracy: completionHintAccuracy,
            avgLatencyMs: avgLatencyMs,
            p50LatencyMs: p50LatencyMs,
            p95LatencyMs: p95LatencyMs,
            messageTypeBreakdown: breakdown,
            diagnostics: diagnostics
        )
    }

    /// Scores Stage-1 batch triage predictions without contaminating TN/FN on infra errors.
    public static func scoreTriage(
        cases: [ExtractionEvalCase],
        predictions: [EvalTriagePrediction],
        backend: String = "unknown"
    ) -> EvalTriageMetricsReport {
        var predMap: [String: EvalTriagePrediction] = [:]
        for p in predictions {
            predMap[p.caseID] = p
        }

        var evaluated = 0
        var infraErrors = 0
        var tp = 0
        var fp = 0
        var tn = 0
        var fn = 0
        var latencies: [Double] = []
        var missedPositiveIDs: [String] = []
        var falsePositiveIDs: [String] = []
        var infraErrorIDs: [String] = []

        for evalCase in cases {
            guard let pred = predMap[evalCase.id] else {
                infraErrors += 1
                infraErrorIDs.append(evalCase.id)
                continue
            }
            evaluated += 1
            if pred.isInfraError {
                infraErrors += 1
                infraErrorIDs.append(evalCase.id)
                continue
            }
            latencies.append(pred.latencyMs)
            switch (evalCase.expected.isDeal, pred.isDeal) {
            case (true, true): tp += 1
            case (false, true):
                fp += 1
                falsePositiveIDs.append(evalCase.id)
            case (false, false): tn += 1
            case (true, false):
                fn += 1
                missedPositiveIDs.append(evalCase.id)
            }
        }

        let precision = (tp + fp) > 0 ? Double(tp) / Double(tp + fp) : (fn == 0 ? 1.0 : 0.0)
        let recall = (tp + fn) > 0 ? Double(tp) / Double(tp + fn) : 0.0
        let f1 = (precision + recall) > 0 ? (2.0 * precision * recall) / (precision + recall) : 0.0
        let hardNegDenom = tn + fp
        let hardNegRate: Double? = hardNegDenom > 0 ? Double(tn) / Double(hardNegDenom) : nil
        let avgMs = latencies.isEmpty ? 0.0 : latencies.reduce(0.0, +) / Double(latencies.count)
        let p95Ms = percentile(latencies, p: 0.95)

        return EvalTriageMetricsReport(
            backend: backend,
            generatedAt: Date(),
            totalCases: cases.count,
            evaluatedCases: evaluated,
            infraErrorCount: infraErrors,
            truePositives: tp,
            falsePositives: fp,
            trueNegatives: tn,
            falseNegatives: fn,
            triagePrecision: precision,
            triageRecall: recall,
            triageF1: f1,
            hardNegativeRejectionRate: hardNegRate,
            avgLatencyMs: avgMs,
            p95LatencyMs: p95Ms,
            missedPositiveIDs: missedPositiveIDs,
            falsePositiveIDs: falsePositiveIDs,
            infraErrorIDs: infraErrorIDs
        )
    }

    /// Runs an Oracle (known-good) and Null (all-false) sanity self-check against a fixture corpus
    /// to verify that the scorer passes gold answers and rejects degenerate baselines.
    public static func runSelfCheck(
        cases: [ExtractionEvalCase],
        timeZone: TimeZone = .current
    ) -> EvalSelfCheckResult {
        var issues: [String] = []
        guard !cases.isEmpty else {
            return EvalSelfCheckResult(passed: false, oraclePassed: false, nullBaselineRejected: false, issues: ["Empty fixture set"])
        }

        let oraclePredictions = cases.map { makeOraclePrediction(for: $0, timeZone: timeZone) }
        let oracleReport = score(cases: cases, predictions: oraclePredictions, backend: "oracle", timeZone: timeZone)

        var oracleOK = true
        if oracleReport.infraErrorCount != 0 {
            oracleOK = false
            issues.append("Oracle produced \(oracleReport.infraErrorCount) infra errors")
        }
        if oracleReport.dealF1 < 0.999999 {
            oracleOK = false
            issues.append("Oracle dealF1 was \(oracleReport.dealF1) (< 1.0)")
        }
        let failedOracle = oracleReport.diagnostics.filter { !$0.passed }
        if !failedOracle.isEmpty {
            oracleOK = false
            for d in failedOracle.prefix(5) {
                issues.append("Oracle failed on \(d.caseID): \(d.reasons.joined(separator: "; "))")
            }
        }
        if (oracleReport.actionHallucinationRate ?? 0.0) > 0.0 {
            oracleOK = false
            issues.append("Oracle had non-zero actionHallucinationRate")
        }

        let nullPredictions = cases.map { EvalPrediction(caseID: $0.id, isDeal: false, latencyMs: 1.0) }
        let nullReport = score(cases: cases, predictions: nullPredictions, backend: "null", timeZone: timeZone)
        let nullDiff = RegressionDiffer.diff(baseline: oracleReport, candidate: nullReport)

        var nullRejected = true
        let hasPositives = cases.contains { $0.expected.isDeal }
        if hasPositives {
            if nullReport.dealRecall != 0.0 {
                nullRejected = false
                issues.append("Null baseline dealRecall should be 0.0, got \(nullReport.dealRecall)")
            }
            if nullReport.offerKindAccuracy != nil || nullReport.issuerCanonicalAccuracy != nil || nullReport.actionRecall != nil {
                nullRejected = false
                issues.append("Null baseline produced non-nil TP-conditioned accuracy instead of nil")
            }
            if nullDiff.passed {
                nullRejected = false
                issues.append("RegressionDiffer failed to reject Null baseline")
            }
        }

        return EvalSelfCheckResult(
            passed: oracleOK && nullRejected,
            oraclePassed: oracleOK,
            nullBaselineRejected: nullRejected,
            issues: issues
        )
    }

    /// Synthesizes an exact gold prediction from an `ExtractionEvalCase`'s expected ground truth.
    public static func makeOraclePrediction(
        for evalCase: ExtractionEvalCase,
        timeZone: TimeZone = .current
    ) -> EvalPrediction {
        let exp = evalCase.expected
        guard exp.isDeal else {
            return EvalPrediction(caseID: evalCase.id, isDeal: false, latencyMs: 1.0)
        }
        var entries: [ActionEntry] = []
        for code in exp.requiredCodes {
            let isPassphrase = code.contains("#") || code.contains("￥") || code.contains("¥")
                || code.range(of: #"\p{Han}"#, options: .regularExpression) != nil
            entries.append(ActionEntry(kind: isPassphrase ? .passphrase : .couponCode, label: "code", value: code))
        }
        for link in exp.requiredLinks {
            entries.append(ActionEntry(kind: .link, label: "link", value: link))
        }
        let campaignDetails: CampaignDetails? = exp.campaign.map { c in
            CampaignDetails(
                recurrence: c.recurrence,
                progressUnit: c.progressUnit,
                targetValue: c.targetValue,
                tiers: c.tiers.map { CampaignTier(targetValue: $0.targetValue, rewardDescription: $0.rewardKeywords.joined(separator: " ")) },
                rewardDescription: c.rewardKeywords.joined(separator: " "),
                payoutTiming: c.payoutTimingKeywords.joined(separator: " ")
            )
        }
        return EvalPrediction(
            caseID: evalCase.id,
            isDeal: true,
            offerKind: exp.offerKind ?? .reward,
            domain: exp.domain ?? .bank,
            issuerName: exp.canonicalIssuerName ?? "",
            isCompletionNotice: exp.isCompletionNotice ?? false,
            completedCampaignHint: (exp.completedCampaignHintKeywords ?? []).joined(separator: " "),
            startTime: exp.startTimeISO.flatMap { parseExpectedDate($0, role: .start, timeZone: timeZone) },
            expireTime: exp.expireTimeISO.flatMap { parseExpectedDate($0, role: .expire, timeZone: timeZone) },
            actionEntries: entries,
            campaignDetails: campaignDetails,
            confidence: 1.0,
            needsReview: false,
            latencyMs: 1.0
        )
    }

    // MARK: - Independent Verification & Date Parsing Helpers

    /// Parses expected ISO-8601 date strings (`YYYY-MM-DD`, `YYYY-MM-DD HH:mm`, or full ISO-8601)
    /// with strict calendar validation (rejecting rollovers such as `2026-02-30`) and role-aware
    /// time-of-day defaults (`00:00:00` for `.start`, `23:59:00` for `.expire`).
    public static func parseExpectedDate(
        _ raw: String,
        role: ExpectedDateRole = .expire,
        timeZone: TimeZone = .current
    ) -> Date? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let isoFormatter = ISO8601DateFormatter()
        isoFormatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = isoFormatter.date(from: trimmed) {
            return date
        }
        isoFormatter.formatOptions = [.withInternetDateTime]
        if let date = isoFormatter.date(from: trimmed) {
            return date
        }

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone

        // Match YYYY-MM-DD or YYYY-MM-DD HH:mm(:ss)
        let pattern = #"^(\d{4})[-/\.](\d{1,2})[-/\.](\d{1,2})(?:[ T](\d{1,2}):(\d{2})(?::(\d{2}))?)?$"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)),
              let yR = Range(match.range(at: 1), in: trimmed),
              let mR = Range(match.range(at: 2), in: trimmed),
              let dR = Range(match.range(at: 3), in: trimmed),
              let year = Int(trimmed[yR]),
              let month = Int(trimmed[mR]),
              let day = Int(trimmed[dR]) else {
            return nil
        }

        var comps = DateComponents()
        comps.calendar = calendar
        comps.timeZone = timeZone
        comps.year = year
        comps.month = month
        comps.day = day

        if match.range(at: 4).location != NSNotFound,
           let hR = Range(match.range(at: 4), in: trimmed),
           let minR = Range(match.range(at: 5), in: trimmed),
           let hour = Int(trimmed[hR]),
           let minute = Int(trimmed[minR]) {
            comps.hour = hour
            comps.minute = minute
            if match.range(at: 6).location != NSNotFound,
               let sR = Range(match.range(at: 6), in: trimmed),
               let second = Int(trimmed[sR]) {
                comps.second = second
            } else {
                comps.second = 0
            }
        } else {
            switch role {
            case .start:
                comps.hour = 0
                comps.minute = 0
                comps.second = 0
            case .expire:
                comps.hour = 23
                comps.minute = 59
                comps.second = 0
            }
        }

        guard comps.isValidDate(in: calendar) else {
            return nil
        }
        return calendar.date(from: comps)
    }

    /// Independent token-boundary verifier used by the scorer so production verifier bugs cannot mask hallucinations.
    public static func isTokenGroundedInSource(
        _ rawToken: String,
        kind: ActionEntryKind,
        sourceText: String,
        ocrText: String
    ) -> Bool {
        let token = rawToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { return false }

        let haystack = "\(sourceText)\n\(ocrText)"
        let loweredHaystack = haystack.lowercased()

        if kind == .link {
            let normLink = normalizeLinkValue(token)
            guard !normLink.isEmpty else { return false }
            let compactHaystack = loweredHaystack.replacingOccurrences(of: " ", with: "")
            return loweredHaystack.contains(normLink) || compactHaystack.contains(normLink)
        }

        // Coupon code / passphrase grounding:
        // Pure ASCII alphanumeric/hyphen tokens must respect ASCII token boundaries so "10" does not match "1000"
        // and "pay" does not match "alipay".
        let isPureASCII = token.unicodeScalars.allSatisfy { $0.isASCII }
        if isPureASCII {
            let escaped = NSRegularExpression.escapedPattern(for: token)
            let pattern = "(?<![A-Za-z0-9])\(escaped)(?![A-Za-z0-9])"
            if let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) {
                let range = NSRange(haystack.startIndex..<haystack.endIndex, in: haystack)
                return regex.firstMatch(in: haystack, range: range) != nil
            }
            return false
        }

        // CJK or mixed passphrases: allow whitespace normalization while requiring exact substring match.
        let compactHaystack = loweredHaystack.replacingOccurrences(of: " ", with: "")
        let compactNeedle = token.lowercased().replacingOccurrences(of: " ", with: "")
        return loweredHaystack.contains(token.lowercased()) || compactHaystack.contains(compactNeedle)
    }

    private static func normalizeCanonicalIssuer(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: " ", with: "")
            .lowercased()
    }

    private static func normalizeCodeValue(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: " ", with: "")
            .lowercased()
    }

    private static func normalizeLinkValue(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: ".,;:!?，。；：！？"))
            .lowercased()
        if s.hasPrefix("https://") {
            s = String(s.dropFirst("https://".count))
        } else if s.hasPrefix("http://") {
            s = String(s.dropFirst("http://".count))
        }
        while s.hasSuffix("/") {
            s.removeLast()
        }
        return s
    }

    private static func containsAllKeywords(_ keywords: [String], in text: String) -> Bool {
        guard !keywords.isEmpty else { return true }
        let lowered = text.lowercased().replacingOccurrences(of: " ", with: "")
        return keywords.allSatisfy { kw in
            let normKW = kw.trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
                .replacingOccurrences(of: " ", with: "")
            return !normKW.isEmpty && lowered.contains(normKW)
        }
    }

    private static func percentile(_ values: [Double], p: Double) -> Double {
        guard !values.isEmpty else { return 0.0 }
        let sorted = values.sorted()
        let rank = p * Double(sorted.count - 1)
        let lower = Int(floor(rank))
        let upper = Int(ceil(rank))
        if lower == upper {
            return sorted[lower]
        }
        let weight = rank - Double(lower)
        return sorted[lower] * (1.0 - weight) + sorted[upper] * weight
    }
}

/// Compares a candidate `EvalMetricsReport` against a committed baseline and enforces regression gates.
public enum RegressionDiffer {
    public static func diff(
        baseline: EvalMetricsReport,
        candidate: EvalMetricsReport,
        thresholds: EvalGateThresholds = .default
    ) -> RegressionDiffResult {
        var deltas: [MetricDelta] = []
        var failures: [String] = []

        func checkHigherIsBetter(
            name: String,
            baseline base: Double?,
            candidate cand: Double?,
            floor: Double,
            maxDrop: Double
        ) {
            if base == nil && cand == nil {
                return
            }
            guard let candVal = cand else {
                let reason = "metric unavailable (0 applicable TP samples)"
                deltas.append(MetricDelta(
                    metricName: name,
                    baselineValue: base,
                    candidateValue: nil,
                    delta: nil,
                    passed: false,
                    failureReason: reason
                ))
                failures.append("\(name): \(reason)")
                return
            }
            let delta = base.map { candVal - $0 }
            var reasons: [String] = []
            if candVal < floor - 1e-9 {
                reasons.append(String(format: "below absolute floor (%.4f < %.4f)", candVal, floor))
            }
            if let d = delta, d < -(maxDrop + 1e-9) {
                reasons.append(String(format: "regressed beyond budget (%.4f < -%.4f)", d, maxDrop))
            }
            let passed = reasons.isEmpty
            let reason = passed ? nil : reasons.joined(separator: "; ")
            deltas.append(MetricDelta(
                metricName: name,
                baselineValue: base,
                candidateValue: candVal,
                delta: delta,
                passed: passed,
                failureReason: reason
            ))
            if let reason {
                failures.append("\(name): \(reason)")
            }
        }

        func checkLowerIsBetter(
            name: String,
            baseline base: Double?,
            candidate cand: Double?,
            ceiling: Double,
            maxIncrease: Double
        ) {
            if base == nil && cand == nil {
                return
            }
            guard let candVal = cand else {
                let reason = "metric unavailable (0 applicable TP samples)"
                deltas.append(MetricDelta(
                    metricName: name,
                    baselineValue: base,
                    candidateValue: nil,
                    delta: nil,
                    passed: false,
                    failureReason: reason
                ))
                failures.append("\(name): \(reason)")
                return
            }
            let delta = base.map { candVal - $0 }
            var reasons: [String] = []
            if candVal > ceiling + 1e-9 {
                reasons.append(String(format: "above absolute ceiling (%.4f > %.4f)", candVal, ceiling))
            }
            if let d = delta, d > maxIncrease + 1e-9 {
                reasons.append(String(format: "increased beyond budget (+%.4f > +%.4f)", d, maxIncrease))
            }
            let passed = reasons.isEmpty
            let reason = passed ? nil : reasons.joined(separator: "; ")
            deltas.append(MetricDelta(
                metricName: name,
                baselineValue: base,
                candidateValue: candVal,
                delta: delta,
                passed: passed,
                failureReason: reason
            ))
            if let reason {
                failures.append("\(name): \(reason)")
            }
        }

        let maxDrop = thresholds.maxAbsoluteAccuracyDrop

        // Infra error ceiling (must always be checked first)
        checkLowerIsBetter(
            name: "infraErrorRate",
            baseline: baseline.infraErrorRate,
            candidate: candidate.infraErrorRate,
            ceiling: thresholds.maxInfraErrorRate,
            maxIncrease: 0.0
        )

        checkHigherIsBetter(
            name: "dealPrecision",
            baseline: baseline.dealPrecision,
            candidate: candidate.dealPrecision,
            floor: thresholds.minDealPrecision,
            maxDrop: maxDrop
        )
        checkHigherIsBetter(
            name: "dealRecall",
            baseline: baseline.dealRecall,
            candidate: candidate.dealRecall,
            floor: thresholds.minDealRecall,
            maxDrop: maxDrop
        )
        checkHigherIsBetter(
            name: "dealF1",
            baseline: baseline.dealF1,
            candidate: candidate.dealF1,
            floor: thresholds.minDealF1,
            maxDrop: maxDrop
        )
        checkHigherIsBetter(
            name: "offerKindAccuracy",
            baseline: baseline.offerKindAccuracy,
            candidate: candidate.offerKindAccuracy,
            floor: thresholds.minOfferKindAccuracy,
            maxDrop: maxDrop
        )
        checkHigherIsBetter(
            name: "issuerCanonicalAccuracy",
            baseline: baseline.issuerCanonicalAccuracy,
            candidate: candidate.issuerCanonicalAccuracy,
            floor: thresholds.minIssuerCanonicalAccuracy,
            maxDrop: maxDrop
        )
        checkHigherIsBetter(
            name: "domainAccuracy",
            baseline: baseline.domainAccuracy,
            candidate: candidate.domainAccuracy,
            floor: thresholds.minDomainAccuracy,
            maxDrop: maxDrop
        )
        checkHigherIsBetter(
            name: "startTimeAccuracy",
            baseline: baseline.startTimeAccuracy,
            candidate: candidate.startTimeAccuracy,
            floor: thresholds.minStartTimeAccuracy,
            maxDrop: maxDrop
        )
        checkHigherIsBetter(
            name: "expireTimeAccuracy",
            baseline: baseline.expireTimeAccuracy,
            candidate: candidate.expireTimeAccuracy,
            floor: thresholds.minExpireTimeAccuracy,
            maxDrop: maxDrop
        )
        checkHigherIsBetter(
            name: "actionRecall",
            baseline: baseline.actionRecall,
            candidate: candidate.actionRecall,
            floor: thresholds.minActionRecall,
            maxDrop: maxDrop
        )
        checkLowerIsBetter(
            name: "actionHallucinationRate",
            baseline: baseline.actionHallucinationRate,
            candidate: candidate.actionHallucinationRate,
            ceiling: thresholds.maxActionHallucinationRate,
            maxIncrease: thresholds.maxHallucinationIncrease
        )
        checkHigherIsBetter(
            name: "campaignTargetAccuracy",
            baseline: baseline.campaignTargetAccuracy,
            candidate: candidate.campaignTargetAccuracy,
            floor: thresholds.minCampaignTargetAccuracy,
            maxDrop: maxDrop
        )
        checkHigherIsBetter(
            name: "campaignRecurrenceAccuracy",
            baseline: baseline.campaignRecurrenceAccuracy,
            candidate: candidate.campaignRecurrenceAccuracy,
            floor: thresholds.minCampaignRecurrenceAccuracy,
            maxDrop: maxDrop
        )
        checkHigherIsBetter(
            name: "campaignTiersF1",
            baseline: baseline.campaignTiersF1,
            candidate: candidate.campaignTiersF1,
            floor: thresholds.minCampaignTiersF1,
            maxDrop: maxDrop
        )
        checkHigherIsBetter(
            name: "campaignKeywordsAccuracy",
            baseline: baseline.campaignKeywordsAccuracy,
            candidate: candidate.campaignKeywordsAccuracy,
            floor: thresholds.minCampaignKeywordsAccuracy,
            maxDrop: maxDrop
        )
        checkHigherIsBetter(
            name: "completionNoticeF1",
            baseline: baseline.completionNoticeF1,
            candidate: candidate.completionNoticeF1,
            floor: thresholds.minCompletionNoticeF1,
            maxDrop: maxDrop
        )
        checkHigherIsBetter(
            name: "completionHintAccuracy",
            baseline: baseline.completionHintAccuracy,
            candidate: candidate.completionHintAccuracy,
            floor: thresholds.minCompletionHintAccuracy,
            maxDrop: maxDrop
        )

        // Latency relative regression check
        let latencyDelta = candidate.avgLatencyMs - baseline.avgLatencyMs
        var latencyReason: String? = nil
        if baseline.avgLatencyMs > 0 && candidate.avgLatencyMs > 0 {
            let increaseRatio = latencyDelta / baseline.avgLatencyMs
            if increaseRatio > thresholds.maxLatencyIncreaseRatio + 1e-9 {
                latencyReason = String(
                    format: "latency regressed by +%.1f%% (limit +%.1f%%)",
                    increaseRatio * 100,
                    thresholds.maxLatencyIncreaseRatio * 100
                )
            }
        }
        deltas.append(MetricDelta(
            metricName: "avgLatencyMs",
            baselineValue: baseline.avgLatencyMs,
            candidateValue: candidate.avgLatencyMs,
            delta: latencyDelta,
            passed: latencyReason == nil,
            failureReason: latencyReason
        ))
        if let latencyReason {
            failures.append("avgLatencyMs: \(latencyReason)")
        }

        // Per-case flip report (duplicate-safe folding)
        var baselinePassed: [String: Bool] = [:]
        for d in baseline.diagnostics {
            baselinePassed[d.caseID] = d.passed
        }
        var candidatePassed: [String: Bool] = [:]
        for d in candidate.diagnostics {
            candidatePassed[d.caseID] = d.passed
        }
        var regressedCaseIDs: [String] = []
        var fixedCaseIDs: [String] = []
        for (caseID, candPass) in candidatePassed {
            guard let basePass = baselinePassed[caseID] else { continue }
            if basePass && !candPass {
                regressedCaseIDs.append(caseID)
            } else if !basePass && candPass {
                fixedCaseIDs.append(caseID)
            }
        }
        regressedCaseIDs.sort()
        fixedCaseIDs.sort()

        return RegressionDiffResult(
            passed: failures.isEmpty,
            deltas: deltas,
            failures: failures,
            regressedCaseIDs: regressedCaseIDs,
            fixedCaseIDs: fixedCaseIDs
        )
    }
}
