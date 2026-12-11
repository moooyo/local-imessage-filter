import DealRadarCore
import Foundation

/// Automated metrics scorer for extraction evaluation runs.
public enum EvalScorer {
    public static func score(
        cases: [ExtractionEvalCase],
        predictions: [EvalPrediction],
        backend: String = "unknown",
        defaultExpireToleranceHours: Double = 24.0
    ) -> EvalMetricsReport {
        let predictionMap = Dictionary(uniqueKeysWithValues: predictions.map { ($0.caseID, $0) })

        var evaluatedCases = 0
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

        var expireMatched = 0
        var expireTotal = 0

        var hallucinatedActionCases = 0

        var campaignMatched = 0
        var campaignTotal = 0

        var completionTP = 0
        var completionFP = 0
        var completionFN = 0

        var totalLatencyMs = 0.0
        var diagnostics: [EvalCaseDiagnostic] = []
        diagnostics.reserveCapacity(cases.count)

        for evalCase in cases {
            guard let pred = predictionMap[evalCase.id] else {
                diagnostics.append(EvalCaseDiagnostic(
                    caseID: evalCase.id,
                    passed: false,
                    expectedIsDeal: evalCase.expected.isDeal,
                    predictedIsDeal: false,
                    reasons: ["Missing prediction"],
                    latencyMs: 0
                ))
                if evalCase.expected.isDeal {
                    fn += 1
                }
                continue
            }

            evaluatedCases += 1
            totalLatencyMs += pred.latencyMs
            var caseReasons: [String] = []

            if let err = pred.errorMessage, !err.isEmpty {
                caseReasons.append("Runtime error: \(err)")
            }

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

                // 2. Canonical issuer accuracy via IssuerRegistry.canonicalName(for:)
                if let expectedIssuer = expected.canonicalIssuerName {
                    issuerTotal += 1
                    let canonicalExpected = IssuerRegistry.canonicalName(for: expectedIssuer)
                    let canonicalPredicted = IssuerRegistry.canonicalName(for: pred.issuerName)
                    if canonicalPredicted == canonicalExpected {
                        issuerMatched += 1
                    } else {
                        caseReasons.append("issuer mismatch: expected '\(canonicalExpected)', got '\(canonicalPredicted)' (raw: '\(pred.issuerName)')")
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

                // 4. ExpireTime tolerance accuracy (also catches hallucinated expiry on undated deals)
                expireTotal += 1
                if let expectedISO = expected.expireTimeISO {
                    let toleranceHours = expected.expireToleranceHours ?? defaultExpireToleranceHours
                    if let expectedDate = parseExpectedDate(expectedISO),
                       let predictedDate = pred.expireTime {
                        let diffHours = abs(predictedDate.timeIntervalSince(expectedDate)) / 3600.0
                        if diffHours <= toleranceHours {
                            expireMatched += 1
                        } else {
                            caseReasons.append(String(format: "expireTime outside tolerance: diff %.1fh > %.1fh", diffHours, toleranceHours))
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

                // 5. ActionEntry hallucination rate via DeduplicationService.verifyActionEntries
                let verification = DeduplicationService.verifyActionEntries(
                    pred.actionEntries,
                    sourceText: evalCase.text,
                    ocrText: pred.ocrText
                )
                if verification.hasUnverifiedCodeOrLink && !expected.allowUnverifiedActionEntries {
                    hallucinatedActionCases += 1
                    let unverified = verification.entries
                        .filter { !$0.verifiedInSource }
                        .map { "\($0.kind.rawValue):'\($0.value)'" }
                        .joined(separator: ", ")
                    caseReasons.append("unverified actionEntries: [\(unverified)]")
                }

                // 6. Campaign target accuracy
                if let expectedCampaign = expected.campaign {
                    campaignTotal += 1
                    if let predCampaign = pred.campaignDetails {
                        let unitMatches = predCampaign.progressUnit == expectedCampaign.progressUnit
                        let actualTarget = predCampaign.targetValue > 0
                            ? predCampaign.targetValue
                            : (predCampaign.tiers.map(\.targetValue).max() ?? 0)
                        let toleranceRatio = expectedCampaign.targetToleranceRatio ?? 0.0
                        let allowedDiff = max(1e-6, abs(expectedCampaign.targetValue) * toleranceRatio)
                        let targetMatches = abs(actualTarget - expectedCampaign.targetValue) <= allowedDiff

                        if unitMatches && targetMatches {
                            campaignMatched += 1
                        } else {
                            caseReasons.append(
                                "campaign mismatch: expected (\(expectedCampaign.progressUnit.rawValue), \(expectedCampaign.targetValue)), got (\(predCampaign.progressUnit.rawValue), \(actualTarget))"
                            )
                        }
                    } else {
                        caseReasons.append("campaign details missing for expected campaign")
                    }
                }

                // 7. Completion notice F1
                let expectedCompletion = expected.isCompletionNotice ?? false
                let predictedCompletion = pred.isCompletionNotice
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
            }

            diagnostics.append(EvalCaseDiagnostic(
                caseID: evalCase.id,
                passed: caseReasons.isEmpty,
                expectedIsDeal: expected.isDeal,
                predictedIsDeal: pred.isDeal,
                reasons: caseReasons,
                latencyMs: pred.latencyMs
            ))
        }

        let precision: Double = (tp + fp) > 0
            ? Double(tp) / Double(tp + fp)
            : (fn == 0 ? 1.0 : 0.0)
        let recall: Double = (tp + fn) > 0
            ? Double(tp) / Double(tp + fn)
            : 1.0
        let f1: Double = (precision + recall) > 0
            ? (2.0 * precision * recall) / (precision + recall)
            : 0.0

        let offerKindAccuracy = offerKindTotal > 0 ? Double(offerKindMatched) / Double(offerKindTotal) : 1.0
        let issuerCanonicalAccuracy = issuerTotal > 0 ? Double(issuerMatched) / Double(issuerTotal) : 1.0
        let domainAccuracy = domainTotal > 0 ? Double(domainMatched) / Double(domainTotal) : 1.0
        let expireTimeAccuracy = expireTotal > 0 ? Double(expireMatched) / Double(expireTotal) : 1.0
        let actionHallucinationRate = tp > 0 ? Double(hallucinatedActionCases) / Double(tp) : 0.0
        let campaignTargetAccuracy = campaignTotal > 0 ? Double(campaignMatched) / Double(campaignTotal) : 1.0

        let completionNoticeF1: Double
        if completionTP + completionFP + completionFN == 0 {
            completionNoticeF1 = 1.0
        } else {
            completionNoticeF1 = Double(2 * completionTP) / Double(2 * completionTP + completionFP + completionFN)
        }

        let avgLatencyMs = evaluatedCases > 0 ? totalLatencyMs / Double(evaluatedCases) : 0.0

        return EvalMetricsReport(
            backend: backend,
            generatedAt: Date(),
            totalCases: cases.count,
            evaluatedCases: evaluatedCases,
            truePositives: tp,
            falsePositives: fp,
            trueNegatives: tn,
            falseNegatives: fn,
            dealPrecision: precision,
            dealRecall: recall,
            dealF1: f1,
            offerKindAccuracy: offerKindAccuracy,
            issuerCanonicalAccuracy: issuerCanonicalAccuracy,
            domainAccuracy: domainAccuracy,
            expireTimeAccuracy: expireTimeAccuracy,
            actionHallucinationRate: actionHallucinationRate,
            campaignTargetAccuracy: campaignTargetAccuracy,
            completionNoticeF1: completionNoticeF1,
            avgLatencyMs: avgLatencyMs,
            diagnostics: diagnostics
        )
    }

    /// Parses expected ISO-8601 date strings (`YYYY-MM-DD`, `YYYY-MM-DD HH:mm`, or full ISO-8601).
    public static func parseExpectedDate(_ raw: String) -> Date? {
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
        if let parsed = AIAnalyzerService.parseDateString(trimmed) {
            return parsed
        }
        return nil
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
            baseline base: Double,
            candidate cand: Double,
            floor: Double,
            maxDrop: Double
        ) {
            let delta = cand - base
            var reasons: [String] = []
            if cand < floor - 1e-9 {
                reasons.append(String(format: "below absolute floor (%.4f < %.4f)", cand, floor))
            }
            if delta < -(maxDrop + 1e-9) {
                reasons.append(String(format: "regressed beyond budget (%.4f < -%.4f)", delta, maxDrop))
            }
            let passed = reasons.isEmpty
            let reason = passed ? nil : reasons.joined(separator: "; ")
            deltas.append(MetricDelta(
                metricName: name,
                baselineValue: base,
                candidateValue: cand,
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
            baseline base: Double,
            candidate cand: Double,
            ceiling: Double,
            maxIncrease: Double
        ) {
            let delta = cand - base
            var reasons: [String] = []
            if cand > ceiling + 1e-9 {
                reasons.append(String(format: "above absolute ceiling (%.4f > %.4f)", cand, ceiling))
            }
            if delta > maxIncrease + 1e-9 {
                reasons.append(String(format: "increased beyond budget (+%.4f > +%.4f)", delta, maxIncrease))
            }
            let passed = reasons.isEmpty
            let reason = passed ? nil : reasons.joined(separator: "; ")
            deltas.append(MetricDelta(
                metricName: name,
                baselineValue: base,
                candidateValue: cand,
                delta: delta,
                passed: passed,
                failureReason: reason
            ))
            if let reason {
                failures.append("\(name): \(reason)")
            }
        }

        let maxDrop = thresholds.maxRelativeAccuracyDrop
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
            name: "expireTimeAccuracy",
            baseline: baseline.expireTimeAccuracy,
            candidate: candidate.expireTimeAccuracy,
            floor: thresholds.minExpireTimeAccuracy,
            maxDrop: maxDrop
        )
        checkHigherIsBetter(
            name: "campaignTargetAccuracy",
            baseline: baseline.campaignTargetAccuracy,
            candidate: candidate.campaignTargetAccuracy,
            floor: thresholds.minCampaignTargetAccuracy,
            maxDrop: maxDrop
        )
        checkHigherIsBetter(
            name: "completionNoticeF1",
            baseline: baseline.completionNoticeF1,
            candidate: candidate.completionNoticeF1,
            floor: thresholds.minCompletionNoticeF1,
            maxDrop: maxDrop
        )
        checkLowerIsBetter(
            name: "actionHallucinationRate",
            baseline: baseline.actionHallucinationRate,
            candidate: candidate.actionHallucinationRate,
            ceiling: thresholds.maxActionHallucinationRate,
            maxIncrease: thresholds.maxHallucinationIncrease
        )

        // Latency relative regression check
        let latencyDelta = candidate.avgLatencyMs - baseline.avgLatencyMs
        var latencyReason: String? = nil
        if baseline.avgLatencyMs > 0 {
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

        // Per-case flip report (PASS -> FAIL and FAIL -> PASS)
        let baselinePassed = Dictionary(uniqueKeysWithValues: baseline.diagnostics.map { ($0.caseID, $0.passed) })
        let candidatePassed = Dictionary(uniqueKeysWithValues: candidate.diagnostics.map { ($0.caseID, $0.passed) })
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
