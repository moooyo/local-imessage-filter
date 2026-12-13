import DealRadarCore
import Foundation

/// Fixture case for evaluating `OfferAIPipeline.decide(input:activeDeals:settings:)` across all 5
/// Active-Deal RAG State Machine actions (`reject`, `create_new`, `merge_into`, `progress_update`,
/// `complete_and_reward`) plus anti-corruption guardrails.
public struct StateMachineEvalCase: Codable, Equatable, Sendable {
    public let id: String
    public let schemaVersion: Int
    public let kind: EvalCaseKind
    public let tags: [String]
    public let sender: String
    public let text: String
    public let receivedAt: Date
    public let sourceKind: SourceKind
    public let activeDeals: [ActiveDealContextCard]
    public let expectedAction: OfferDecisionActionKind
    public let expectedTargetAlias: String?
    public let expectedIssuerName: String?
    public let expectedProgressValue: Double?
    public let expectedHasLinkedReward: Bool?

    public init(
        id: String,
        schemaVersion: Int = 1,
        tags: [String] = [],
        sender: String,
        text: String,
        receivedAt: Date,
        sourceKind: SourceKind = .messages,
        activeDeals: [ActiveDealContextCard] = [],
        expectedAction: OfferDecisionActionKind,
        expectedTargetAlias: String? = nil,
        expectedIssuerName: String? = nil,
        expectedProgressValue: Double? = nil,
        expectedHasLinkedReward: Bool? = nil
    ) {
        self.id = id
        self.schemaVersion = schemaVersion
        self.kind = .stateMachine
        self.tags = tags
        self.sender = sender
        self.text = text
        self.receivedAt = receivedAt
        self.sourceKind = sourceKind
        self.activeDeals = activeDeals
        self.expectedAction = expectedAction
        self.expectedTargetAlias = expectedTargetAlias
        self.expectedIssuerName = expectedIssuerName
        self.expectedProgressValue = expectedProgressValue
        self.expectedHasLinkedReward = expectedHasLinkedReward
    }
}

public struct StateMachineEvalPrediction: Codable, Equatable, Sendable {
    public let caseID: String
    public let action: OfferDecisionActionKind
    public let targetAlias: String?
    public let issuerName: String?
    public let progressValue: Double?
    public let hasLinkedReward: Bool
    public let downgradedFromAction: OfferDecisionActionKind?
    public let latencyMs: Double
    public let errorMessage: String?

    public init(
        caseID: String,
        action: OfferDecisionActionKind,
        targetAlias: String? = nil,
        issuerName: String? = nil,
        progressValue: Double? = nil,
        hasLinkedReward: Bool = false,
        downgradedFromAction: OfferDecisionActionKind? = nil,
        latencyMs: Double = 0,
        errorMessage: String? = nil
    ) {
        self.caseID = caseID
        self.action = action
        self.targetAlias = targetAlias
        self.issuerName = issuerName
        self.progressValue = progressValue
        self.hasLinkedReward = hasLinkedReward
        self.downgradedFromAction = downgradedFromAction
        self.latencyMs = latencyMs
        self.errorMessage = errorMessage
    }

    public init(caseID: String, envelope: OfferDecisionEnvelope, latencyMs: Double) {
        self.caseID = caseID
        self.action = envelope.decision.actionKind
        self.targetAlias = envelope.decision.targetAlias
        switch envelope.decision {
        case .reject:
            self.issuerName = nil
            self.progressValue = nil
            self.hasLinkedReward = false
        case .createNew(let offer):
            self.issuerName = offer.issuerName
            self.progressValue = nil
            self.hasLinkedReward = false
        case .mergeInto(_, _, _, let fallback):
            self.issuerName = fallback.issuerName
            self.progressValue = nil
            self.hasLinkedReward = false
        case .progressUpdate(_, _, let snap):
            self.issuerName = nil
            self.progressValue = snap.currentValue ?? snap.signedDelta
            self.hasLinkedReward = false
        case .completeAndReward(_, _, _, let reward):
            self.issuerName = reward?.issuerName
            self.progressValue = nil
            self.hasLinkedReward = (reward != nil)
        }
        self.downgradedFromAction = envelope.downgradedFromAction
        self.latencyMs = latencyMs
        self.errorMessage = nil
    }
}

public struct StateMachineCaseDiagnostic: Codable, Equatable, Sendable {
    public let caseID: String
    public let passed: Bool
    public let expectedAction: OfferDecisionActionKind
    public let predictedAction: OfferDecisionActionKind
    public let expectedTargetAlias: String?
    public let predictedTargetAlias: String?
    public let isInfraError: Bool
    public let reasons: [String]
    public let latencyMs: Double

    public init(
        caseID: String,
        passed: Bool,
        expectedAction: OfferDecisionActionKind,
        predictedAction: OfferDecisionActionKind,
        expectedTargetAlias: String?,
        predictedTargetAlias: String?,
        isInfraError: Bool,
        reasons: [String],
        latencyMs: Double
    ) {
        self.caseID = caseID
        self.passed = passed
        self.expectedAction = expectedAction
        self.predictedAction = predictedAction
        self.expectedTargetAlias = expectedTargetAlias
        self.predictedTargetAlias = predictedTargetAlias
        self.isInfraError = isInfraError
        self.reasons = reasons
        self.latencyMs = latencyMs
    }
}

public struct StateMachineMetricsReport: Codable, Equatable, Sendable {
    public let reportType: String
    public let backend: String
    public let generatedAt: Date
    public let totalCases: Int
    public let evaluatedCases: Int
    public let infraErrorCount: Int
    public let infraErrorRate: Double
    public let actionAccuracy: Double
    public let targetAliasAccuracy: Double?
    public let exactTransitionRate: Double
    public let avgLatencyMs: Double
    public let p50LatencyMs: Double
    public let p95LatencyMs: Double
    public let diagnostics: [StateMachineCaseDiagnostic]

    public init(
        backend: String = "unknown",
        generatedAt: Date = Date(),
        totalCases: Int,
        evaluatedCases: Int,
        infraErrorCount: Int = 0,
        infraErrorRate: Double = 0,
        actionAccuracy: Double,
        targetAliasAccuracy: Double?,
        exactTransitionRate: Double,
        avgLatencyMs: Double,
        p50LatencyMs: Double,
        p95LatencyMs: Double,
        diagnostics: [StateMachineCaseDiagnostic]
    ) {
        self.reportType = "state_machine"
        self.backend = backend
        self.generatedAt = generatedAt
        self.totalCases = totalCases
        self.evaluatedCases = evaluatedCases
        self.infraErrorCount = infraErrorCount
        self.infraErrorRate = infraErrorRate
        self.actionAccuracy = actionAccuracy
        self.targetAliasAccuracy = targetAliasAccuracy
        self.exactTransitionRate = exactTransitionRate
        self.avgLatencyMs = avgLatencyMs
        self.p50LatencyMs = p50LatencyMs
        self.p95LatencyMs = p95LatencyMs
        self.diagnostics = diagnostics
    }
}

public struct StateMachineValidationSummary: Equatable, Sendable {
    public let totalCases: Int
    public let actionCounts: [OfferDecisionActionKind: Int]
    public let duplicateIDs: [String]
    public let piiLeaks: [String]
    public let schemaErrors: [String]

    public var isValid: Bool {
        duplicateIDs.isEmpty && piiLeaks.isEmpty && schemaErrors.isEmpty && totalCases > 0
    }
}

public extension EvalScorer {
    static func evaluateStateMachine(
        cases: [StateMachineEvalCase],
        predictions: [StateMachineEvalPrediction],
        backend: String = "unknown"
    ) -> StateMachineMetricsReport {
        let predByID = Dictionary(uniqueKeysWithValues: predictions.map { ($0.caseID, $0) })
        var infraErrors = 0
        var actionHits = 0
        var targetTotal = 0
        var targetHits = 0
        var exactHits = 0
        var latencies: [Double] = []
        var diagnostics: [StateMachineCaseDiagnostic] = []

        for c in cases {
            guard let p = predByID[c.id] else {
                infraErrors += 1
                diagnostics.append(StateMachineCaseDiagnostic(
                    caseID: c.id,
                    passed: false,
                    expectedAction: c.expectedAction,
                    predictedAction: .reject,
                    expectedTargetAlias: c.expectedTargetAlias,
                    predictedTargetAlias: nil,
                    isInfraError: true,
                    reasons: ["Missing prediction"],
                    latencyMs: 0
                ))
                continue
            }
            if let err = p.errorMessage, !err.isEmpty {
                infraErrors += 1
                diagnostics.append(StateMachineCaseDiagnostic(
                    caseID: c.id,
                    passed: false,
                    expectedAction: c.expectedAction,
                    predictedAction: p.action,
                    expectedTargetAlias: c.expectedTargetAlias,
                    predictedTargetAlias: p.targetAlias,
                    isInfraError: true,
                    reasons: ["Infra error: \(err)"],
                    latencyMs: p.latencyMs
                ))
                continue
            }

            latencies.append(p.latencyMs)
            var reasons: [String] = []

            if p.action == c.expectedAction {
                actionHits += 1
            } else {
                reasons.append("action expected \(c.expectedAction.rawValue), got \(p.action.rawValue)")
            }

            if let expAlias = c.expectedTargetAlias, !expAlias.isEmpty {
                targetTotal += 1
                let gotAlias = (p.targetAlias ?? "").uppercased()
                if gotAlias == expAlias.uppercased() {
                    targetHits += 1
                } else {
                    reasons.append("targetAlias expected \(expAlias), got \(gotAlias.isEmpty ? "nil" : gotAlias)")
                }
            }

            if let expIssuer = c.expectedIssuerName, !expIssuer.isEmpty, c.expectedAction == .createNew {
                let gotIssuer = p.issuerName ?? ""
                if gotIssuer != expIssuer {
                    reasons.append("issuer expected \(expIssuer), got \(gotIssuer)")
                }
            }

            if let expVal = c.expectedProgressValue, c.expectedAction == .progressUpdate {
                if let gotVal = p.progressValue {
                    let tol = max(1.0, abs(expVal) * 0.02)
                    if abs(gotVal - expVal) > tol {
                        reasons.append("progressValue expected \(expVal), got \(gotVal)")
                    }
                } else {
                    reasons.append("progressValue missing (expected \(expVal))")
                }
            }

            if let expReward = c.expectedHasLinkedReward, c.expectedAction == .completeAndReward {
                if p.hasLinkedReward != expReward {
                    reasons.append("hasLinkedReward expected \(expReward), got \(p.hasLinkedReward)")
                }
            }

            let passed = reasons.isEmpty
            if passed { exactHits += 1 }
            diagnostics.append(StateMachineCaseDiagnostic(
                caseID: c.id,
                passed: passed,
                expectedAction: c.expectedAction,
                predictedAction: p.action,
                expectedTargetAlias: c.expectedTargetAlias,
                predictedTargetAlias: p.targetAlias,
                isInfraError: false,
                reasons: reasons,
                latencyMs: p.latencyMs
            ))
        }

        let evalCount = max(0, cases.count - infraErrors)
        let sortedLat = latencies.sorted()
        let avgLat = latencies.isEmpty ? 0 : latencies.reduce(0, +) / Double(latencies.count)
        let p50 = sortedLat.isEmpty ? 0 : sortedLat[sortedLat.count / 2]
        let p95 = sortedLat.isEmpty ? 0 : sortedLat[min(sortedLat.count - 1, Int(Double(sortedLat.count - 1) * 0.95))]

        return StateMachineMetricsReport(
            backend: backend,
            totalCases: cases.count,
            evaluatedCases: evalCount,
            infraErrorCount: infraErrors,
            infraErrorRate: cases.isEmpty ? 0 : Double(infraErrors) / Double(cases.count),
            actionAccuracy: evalCount == 0 ? 0 : Double(actionHits) / Double(evalCount),
            targetAliasAccuracy: targetTotal == 0 ? nil : Double(targetHits) / Double(targetTotal),
            exactTransitionRate: evalCount == 0 ? 0 : Double(exactHits) / Double(evalCount),
            avgLatencyMs: avgLat,
            p50LatencyMs: p50,
            p95LatencyMs: p95,
            diagnostics: diagnostics
        )
    }

    static func compareStateMachine(
        baseline: StateMachineMetricsReport,
        candidate: StateMachineMetricsReport,
        maxAbsoluteDrop: Double = 0.02
    ) -> RegressionDiffResult {
        var deltas: [MetricDelta] = []
        var failures: [String] = []

        func checkHigher(_ name: String, base: Double, cand: Double, floor: Double) {
            let minAllowed = max(floor, base - maxAbsoluteDrop)
            let ok = cand + 1e-9 >= minAllowed
            let reason = ok ? nil : "\(name)=\(String(format: "%.4f", cand)) < allowed \(String(format: "%.4f", minAllowed))"
            if let reason { failures.append(reason) }
            deltas.append(MetricDelta(
                metricName: name,
                baselineValue: base,
                candidateValue: cand,
                delta: cand - base,
                passed: ok,
                failureReason: reason
            ))
        }

        let infraOk = candidate.infraErrorRate <= 0.0
        if !infraOk { failures.append("infraErrorRate=\(candidate.infraErrorRate) > 0") }
        deltas.append(MetricDelta(
            metricName: "infraErrorRate",
            baselineValue: baseline.infraErrorRate,
            candidateValue: candidate.infraErrorRate,
            delta: candidate.infraErrorRate - baseline.infraErrorRate,
            passed: infraOk,
            failureReason: infraOk ? nil : "Non-zero infraErrorRate"
        ))

        checkHigher("actionAccuracy", base: baseline.actionAccuracy, cand: candidate.actionAccuracy, floor: 0.80)
        if let bTgt = baseline.targetAliasAccuracy, let cTgt = candidate.targetAliasAccuracy {
            checkHigher("targetAliasAccuracy", base: bTgt, cand: cTgt, floor: 0.80)
        }
        checkHigher("exactTransitionRate", base: baseline.exactTransitionRate, cand: candidate.exactTransitionRate, floor: 0.75)

        let latOk = baseline.p95LatencyMs <= 0 || candidate.p95LatencyMs <= baseline.p95LatencyMs * 1.50
        if !latOk { failures.append("p95LatencyMs increased >50%") }
        deltas.append(MetricDelta(
            metricName: "p95LatencyMs",
            baselineValue: baseline.p95LatencyMs,
            candidateValue: candidate.p95LatencyMs,
            delta: candidate.p95LatencyMs - baseline.p95LatencyMs,
            passed: latOk,
            failureReason: latOk ? nil : "p95LatencyMs > 1.5x baseline"
        ))

        let basePass = Set(baseline.diagnostics.filter(\.passed).map(\.caseID))
        let candPass = Set(candidate.diagnostics.filter(\.passed).map(\.caseID))
        return RegressionDiffResult(
            passed: failures.isEmpty,
            deltas: deltas,
            failures: failures,
            regressedCaseIDs: Array(basePass.subtracting(candPass)).sorted(),
            fixedCaseIDs: Array(candPass.subtracting(basePass)).sorted()
        )
    }

    static func runStateMachineSelfCheck(cases: [StateMachineEvalCase]) -> EvalSelfCheckResult {
        var issues: [String] = []
        let oraclePreds = cases.map { c in
            StateMachineEvalPrediction(
                caseID: c.id,
                action: c.expectedAction,
                targetAlias: c.expectedTargetAlias,
                issuerName: c.expectedIssuerName,
                progressValue: c.expectedProgressValue,
                hasLinkedReward: c.expectedHasLinkedReward ?? false,
                latencyMs: 10
            )
        }
        let oracleReport = evaluateStateMachine(cases: cases, predictions: oraclePreds, backend: "oracle")
        let oraclePassed = oracleReport.exactTransitionRate == 1.0 && oracleReport.actionAccuracy == 1.0
        if !oraclePassed {
            issues.append("Oracle exactTransitionRate=\(oracleReport.exactTransitionRate) expected 1.0")
        }

        let nullPreds = cases.map { c in
            StateMachineEvalPrediction(caseID: c.id, action: .reject, latencyMs: 1)
        }
        let nullReport = evaluateStateMachine(cases: cases, predictions: nullPreds, backend: "null")
        let nullRejected = nullReport.exactTransitionRate < 0.50
        if !nullRejected {
            issues.append("Null baseline exactTransitionRate=\(nullReport.exactTransitionRate) unexpectedly high")
        }
        return EvalSelfCheckResult(
            passed: oraclePassed && nullRejected && issues.isEmpty,
            oraclePassed: oraclePassed,
            nullBaselineRejected: nullRejected,
            issues: issues
        )
    }
}

public extension EvalFixtureLoader {
    static func loadStateMachineCases(from url: URL) throws -> [StateMachineEvalCase] {
        let raw = try String(contentsOf: url, encoding: .utf8)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        var cases: [StateMachineEvalCase] = []
        for (idx, line) in raw.components(separatedBy: .newlines).enumerated() {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, !trimmed.hasPrefix("#") else { continue }
            guard let data = trimmed.data(using: .utf8) else { continue }
            do {
                cases.append(try decoder.decode(StateMachineEvalCase.self, from: data))
            } catch {
                throw NSError(domain: "DealRadarEval", code: 400, userInfo: [
                    NSLocalizedDescriptionKey: "Line \(idx + 1): \(error.localizedDescription)"
                ])
            }
        }
        return cases
    }

    static func validateStateMachine(_ cases: [StateMachineEvalCase]) -> StateMachineValidationSummary {
        var seen = Set<String>()
        var dupes: [String] = []
        var leaks: [String] = []
        var schemaErrors: [String] = []
        var counts: [OfferDecisionActionKind: Int] = [:]

        for c in cases {
            if !seen.insert(c.id).inserted { dupes.append(c.id) }
            counts[c.expectedAction, default: 0] += 1
            let pii = PIISanitizer.auditForResidualPII(c.text)
            for item in pii {
                leaks.append("\(c.id): \(item)")
            }
            if [.mergeInto, .progressUpdate, .completeAndReward].contains(c.expectedAction),
               (c.expectedTargetAlias ?? "").isEmpty {
                schemaErrors.append("\(c.id): expectedTargetAlias required for \(c.expectedAction.rawValue)")
            }
        }
        return StateMachineValidationSummary(
            totalCases: cases.count,
            actionCounts: counts,
            duplicateIDs: dupes,
            piiLeaks: leaks,
            schemaErrors: schemaErrors
        )
    }

    static func writeStateMachineReport(_ report: StateMachineMetricsReport, to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(report)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }

    static func loadStateMachineReport(from url: URL) throws -> StateMachineMetricsReport {
        let data = try Data(contentsOf: url)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(StateMachineMetricsReport.self, from: data)
    }
}
