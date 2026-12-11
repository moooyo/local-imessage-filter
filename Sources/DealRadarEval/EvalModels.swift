import DealRadarCore
import Foundation

/// Evaluation suite kind supported by DealRadarEval.
public enum EvalCaseKind: String, Codable, CaseIterable, Sendable {
    case extraction
    case progress
    case grayZone = "gray_zone"
}

/// Expected tier specification inside a multi-tier campaign evaluation fixture.
public struct ExpectedTier: Codable, Equatable, Sendable {
    public let targetValue: Double
    public let rewardKeywords: [String]

    public init(targetValue: Double, rewardKeywords: [String] = []) {
        self.targetValue = targetValue
        self.rewardKeywords = rewardKeywords
    }
}

/// Expected campaign parameters for `OfferKind.campaign` evaluation fixtures.
public struct ExpectedCampaign: Codable, Equatable, Sendable {
    public let recurrence: CampaignRecurrence
    public let progressUnit: ProgressUnit
    public let targetValue: Double
    public let targetToleranceRatio: Double?
    public let tiers: [ExpectedTier]
    public let rewardKeywords: [String]
    public let payoutTimingKeywords: [String]

    public init(
        recurrence: CampaignRecurrence = .oneTime,
        progressUnit: ProgressUnit,
        targetValue: Double,
        targetToleranceRatio: Double? = nil,
        tiers: [ExpectedTier] = [],
        rewardKeywords: [String] = [],
        payoutTimingKeywords: [String] = []
    ) {
        self.recurrence = recurrence
        self.progressUnit = progressUnit
        self.targetValue = targetValue
        self.targetToleranceRatio = targetToleranceRatio
        self.tiers = tiers
        self.rewardKeywords = rewardKeywords
        self.payoutTimingKeywords = payoutTimingKeywords
    }
}

/// Ground-truth expected extraction output for a single evaluation case.
public struct ExpectedOffer: Codable, Equatable, Sendable {
    public let isDeal: Bool
    public let offerKind: OfferKind?
    public let domain: DealDomain?
    public let canonicalIssuerName: String?
    public let isCompletionNotice: Bool?
    public let completedCampaignHintKeywords: [String]?
    public let startTimeISO: String?
    public let expireTimeISO: String?
    public let expireToleranceHours: Double?
    public let requiredCodes: [String]
    public let requiredLinks: [String]
    public let allowUnverifiedActionEntries: Bool
    public let campaign: ExpectedCampaign?

    public init(
        isDeal: Bool,
        offerKind: OfferKind? = nil,
        domain: DealDomain? = nil,
        canonicalIssuerName: String? = nil,
        isCompletionNotice: Bool? = nil,
        completedCampaignHintKeywords: [String]? = nil,
        startTimeISO: String? = nil,
        expireTimeISO: String? = nil,
        expireToleranceHours: Double? = nil,
        requiredCodes: [String] = [],
        requiredLinks: [String] = [],
        allowUnverifiedActionEntries: Bool = false,
        campaign: ExpectedCampaign? = nil
    ) {
        self.isDeal = isDeal
        self.offerKind = offerKind
        self.domain = domain
        self.canonicalIssuerName = canonicalIssuerName
        self.isCompletionNotice = isCompletionNotice
        self.completedCampaignHintKeywords = completedCampaignHintKeywords
        self.startTimeISO = startTimeISO
        self.expireTimeISO = expireTimeISO
        self.expireToleranceHours = expireToleranceHours
        self.requiredCodes = requiredCodes
        self.requiredLinks = requiredLinks
        self.allowUnverifiedActionEntries = allowUnverifiedActionEntries
        self.campaign = campaign
    }
}

/// Primary golden fixture for Stage-1 triage and Stage-2 single-message extraction.
public struct ExtractionEvalCase: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public let schemaVersion: Int
    public let kind: EvalCaseKind
    public let tags: [String]
    public let expectedMessageType: String
    public let sender: String
    public let text: String
    public let imageRelativePaths: [String]
    public let receivedAt: Date
    public let sourceKind: SourceKind
    public let userHint: String?
    public let expected: ExpectedOffer

    public init(
        id: String,
        schemaVersion: Int = 1,
        kind: EvalCaseKind = .extraction,
        tags: [String] = [],
        expectedMessageType: String = "actionable_deal",
        sender: String,
        text: String,
        imageRelativePaths: [String] = [],
        receivedAt: Date,
        sourceKind: SourceKind = .messages,
        userHint: String? = nil,
        expected: ExpectedOffer
    ) {
        self.id = id
        self.schemaVersion = schemaVersion
        self.kind = kind
        self.tags = tags
        self.expectedMessageType = expectedMessageType
        self.sender = sender
        self.text = text
        self.imageRelativePaths = imageRelativePaths
        self.receivedAt = receivedAt
        self.sourceKind = sourceKind
        self.userHint = userHint
        self.expected = expected
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        kind = try c.decodeIfPresent(EvalCaseKind.self, forKey: .kind) ?? .extraction
        tags = try c.decodeIfPresent([String].self, forKey: .tags) ?? []
        expectedMessageType = try c.decodeIfPresent(String.self, forKey: .expectedMessageType) ?? "actionable_deal"
        sender = try c.decode(String.self, forKey: .sender)
        text = try c.decode(String.self, forKey: .text)
        imageRelativePaths = try c.decodeIfPresent([String].self, forKey: .imageRelativePaths) ?? []
        receivedAt = try c.decode(Date.self, forKey: .receivedAt)
        sourceKind = try c.decodeIfPresent(SourceKind.self, forKey: .sourceKind) ?? .messages
        userHint = try c.decodeIfPresent(String.self, forKey: .userHint)
        expected = try c.decode(ExpectedOffer.self, forKey: .expected)
    }
}

/// Model prediction captured for a single `ExtractionEvalCase`.
public struct EvalPrediction: Codable, Equatable, Sendable {
    public let caseID: String
    public let isDeal: Bool
    public let offerKind: OfferKind
    public let domain: DealDomain
    public let issuerName: String
    public let isCompletionNotice: Bool
    public let completedCampaignHint: String
    public let startTime: Date?
    public let expireTime: Date?
    public let actionEntries: [ActionEntry]
    public let campaignDetails: CampaignDetails?
    public let ocrText: String
    public let confidence: Double
    public let needsReview: Bool
    public let latencyMs: Double
    public let errorMessage: String?

    public var isInfraError: Bool {
        if let err = errorMessage {
            return !err.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        return false
    }

    public init(
        caseID: String,
        isDeal: Bool,
        offerKind: OfferKind = .reward,
        domain: DealDomain = .bank,
        issuerName: String = "",
        isCompletionNotice: Bool = false,
        completedCampaignHint: String = "",
        startTime: Date? = nil,
        expireTime: Date? = nil,
        actionEntries: [ActionEntry] = [],
        campaignDetails: CampaignDetails? = nil,
        ocrText: String = "",
        confidence: Double = 0.0,
        needsReview: Bool = false,
        latencyMs: Double = 0.0,
        errorMessage: String? = nil
    ) {
        self.caseID = caseID
        self.isDeal = isDeal
        self.offerKind = offerKind
        self.domain = domain
        self.issuerName = issuerName
        self.isCompletionNotice = isCompletionNotice
        self.completedCampaignHint = completedCampaignHint
        self.startTime = startTime
        self.expireTime = expireTime
        self.actionEntries = actionEntries
        self.campaignDetails = campaignDetails
        self.ocrText = ocrText
        self.confidence = confidence
        self.needsReview = needsReview
        self.latencyMs = latencyMs
        self.errorMessage = errorMessage
    }

    public init(caseID: String, result: DealAnalysisResult, latencyMs: Double) {
        self.init(
            caseID: caseID,
            isDeal: result.isDeal,
            offerKind: result.offerKind,
            domain: result.domain,
            issuerName: result.issuerName,
            isCompletionNotice: result.isCompletionNotice,
            completedCampaignHint: result.completedCampaignHint,
            startTime: result.startTime,
            expireTime: result.expireTime,
            actionEntries: result.actionEntries,
            campaignDetails: result.campaignDetails,
            ocrText: result.ocrText,
            confidence: result.confidence,
            needsReview: result.needsReview,
            latencyMs: latencyMs,
            errorMessage: nil
        )
    }
}

/// Stage-1 batch triage prediction for a single case.
public struct EvalTriagePrediction: Codable, Equatable, Sendable {
    public let caseID: String
    public let isDeal: Bool
    public let latencyMs: Double
    public let errorMessage: String?

    public var isInfraError: Bool {
        if let err = errorMessage {
            return !err.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        return false
    }

    public init(caseID: String, isDeal: Bool, latencyMs: Double = 0, errorMessage: String? = nil) {
        self.caseID = caseID
        self.isDeal = isDeal
        self.latencyMs = latencyMs
        self.errorMessage = errorMessage
    }
}

/// Aggregated Stage-1 triage metrics report.
public struct EvalTriageMetricsReport: Codable, Equatable, Sendable {
    public let backend: String
    public let generatedAt: Date
    public let totalCases: Int
    public let evaluatedCases: Int
    public let infraErrorCount: Int
    public let truePositives: Int
    public let falsePositives: Int
    public let trueNegatives: Int
    public let falseNegatives: Int
    public let triagePrecision: Double
    public let triageRecall: Double
    public let triageF1: Double
    public let hardNegativeRejectionRate: Double?
    public let avgLatencyMs: Double
    public let p95LatencyMs: Double
    public let missedPositiveIDs: [String]
    public let falsePositiveIDs: [String]
    public let infraErrorIDs: [String]

    public var infraErrorRate: Double {
        totalCases > 0 ? Double(infraErrorCount) / Double(totalCases) : 0.0
    }
}

/// Per-case failure diagnostic recorded during scoring.
public struct EvalCaseDiagnostic: Codable, Equatable, Sendable {
    public let caseID: String
    public let passed: Bool
    public let expectedIsDeal: Bool
    public let predictedIsDeal: Bool
    public let isInfraError: Bool
    public let reasons: [String]
    public let latencyMs: Double

    public init(
        caseID: String,
        passed: Bool,
        expectedIsDeal: Bool,
        predictedIsDeal: Bool,
        isInfraError: Bool = false,
        reasons: [String],
        latencyMs: Double
    ) {
        self.caseID = caseID
        self.passed = passed
        self.expectedIsDeal = expectedIsDeal
        self.predictedIsDeal = predictedIsDeal
        self.isInfraError = isInfraError
        self.reasons = reasons
        self.latencyMs = latencyMs
    }
}

/// Per-slice error breakdown (e.g. by expectedMessageType or domain).
public struct EvalSliceBreakdown: Codable, Equatable, Sendable {
    public let total: Int
    public let passed: Int
    public let infraErrors: Int

    public var passRate: Double? {
        let scored = total - infraErrors
        return scored > 0 ? Double(passed) / Double(scored) : nil
    }

    public init(total: Int, passed: Int, infraErrors: Int) {
        self.total = total
        self.passed = passed
        self.infraErrors = infraErrors
    }
}

/// Aggregated evaluation metrics report produced by `EvalScorer`.
/// TP-conditioned extraction metrics are optional (`Double?`) so 0-sample runs never produce vacuous `1.0` scores.
public struct EvalMetricsReport: Codable, Equatable, Sendable {
    public let backend: String
    public let generatedAt: Date
    public let totalCases: Int
    public let evaluatedCases: Int
    public let infraErrorCount: Int
    public let infraErrorRate: Double
    public let truePositives: Int
    public let falsePositives: Int
    public let trueNegatives: Int
    public let falseNegatives: Int

    public let dealPrecision: Double
    public let dealRecall: Double
    public let dealF1: Double
    public let hardNegativeRejectionRate: Double?

    public let offerKindAccuracy: Double?
    public let issuerCanonicalAccuracy: Double?
    public let domainAccuracy: Double?
    public let startTimeAccuracy: Double?
    public let expireTimeAccuracy: Double?
    public let actionRecall: Double?
    public let actionHallucinationRate: Double?
    public let campaignTargetAccuracy: Double?
    public let campaignRecurrenceAccuracy: Double?
    public let campaignTiersF1: Double?
    public let campaignKeywordsAccuracy: Double?
    public let completionNoticeF1: Double?
    public let completionHintAccuracy: Double?

    public let avgLatencyMs: Double
    public let p50LatencyMs: Double
    public let p95LatencyMs: Double
    public let messageTypeBreakdown: [String: EvalSliceBreakdown]
    public let diagnostics: [EvalCaseDiagnostic]

    public init(
        backend: String = "unknown",
        generatedAt: Date = Date(),
        totalCases: Int,
        evaluatedCases: Int,
        infraErrorCount: Int = 0,
        infraErrorRate: Double = 0.0,
        truePositives: Int,
        falsePositives: Int,
        trueNegatives: Int,
        falseNegatives: Int,
        dealPrecision: Double,
        dealRecall: Double,
        dealF1: Double,
        hardNegativeRejectionRate: Double? = nil,
        offerKindAccuracy: Double?,
        issuerCanonicalAccuracy: Double?,
        domainAccuracy: Double?,
        startTimeAccuracy: Double? = nil,
        expireTimeAccuracy: Double?,
        actionRecall: Double? = nil,
        actionHallucinationRate: Double?,
        campaignTargetAccuracy: Double?,
        campaignRecurrenceAccuracy: Double? = nil,
        campaignTiersF1: Double? = nil,
        campaignKeywordsAccuracy: Double? = nil,
        completionNoticeF1: Double?,
        completionHintAccuracy: Double? = nil,
        avgLatencyMs: Double,
        p50LatencyMs: Double = 0.0,
        p95LatencyMs: Double = 0.0,
        messageTypeBreakdown: [String: EvalSliceBreakdown] = [:],
        diagnostics: [EvalCaseDiagnostic] = []
    ) {
        self.backend = backend
        self.generatedAt = generatedAt
        self.totalCases = totalCases
        self.evaluatedCases = evaluatedCases
        self.infraErrorCount = infraErrorCount
        self.infraErrorRate = infraErrorRate
        self.truePositives = truePositives
        self.falsePositives = falsePositives
        self.trueNegatives = trueNegatives
        self.falseNegatives = falseNegatives
        self.dealPrecision = dealPrecision
        self.dealRecall = dealRecall
        self.dealF1 = dealF1
        self.hardNegativeRejectionRate = hardNegativeRejectionRate
        self.offerKindAccuracy = offerKindAccuracy
        self.issuerCanonicalAccuracy = issuerCanonicalAccuracy
        self.domainAccuracy = domainAccuracy
        self.startTimeAccuracy = startTimeAccuracy
        self.expireTimeAccuracy = expireTimeAccuracy
        self.actionRecall = actionRecall
        self.actionHallucinationRate = actionHallucinationRate
        self.campaignTargetAccuracy = campaignTargetAccuracy
        self.campaignRecurrenceAccuracy = campaignRecurrenceAccuracy
        self.campaignTiersF1 = campaignTiersF1
        self.campaignKeywordsAccuracy = campaignKeywordsAccuracy
        self.completionNoticeF1 = completionNoticeF1
        self.completionHintAccuracy = completionHintAccuracy
        self.avgLatencyMs = avgLatencyMs
        self.p50LatencyMs = p50LatencyMs
        self.p95LatencyMs = p95LatencyMs
        self.messageTypeBreakdown = messageTypeBreakdown
        self.diagnostics = diagnostics
    }
}

/// Comparison delta for a single metric between baseline and candidate reports.
public struct MetricDelta: Codable, Equatable, Sendable {
    public let metricName: String
    public let baselineValue: Double?
    public let candidateValue: Double?
    public let delta: Double?
    public let passed: Bool
    public let failureReason: String?

    public init(
        metricName: String,
        baselineValue: Double?,
        candidateValue: Double?,
        delta: Double?,
        passed: Bool,
        failureReason: String? = nil
    ) {
        self.metricName = metricName
        self.baselineValue = baselineValue
        self.candidateValue = candidateValue
        self.delta = delta
        self.passed = passed
        self.failureReason = failureReason
    }
}

/// Pass/fail regression gating thresholds (absolute floors + absolute drop budgets).
public struct EvalGateThresholds: Codable, Equatable, Sendable {
    // Absolute floors (higher is better)
    public let minDealPrecision: Double
    public let minDealRecall: Double
    public let minDealF1: Double
    public let minOfferKindAccuracy: Double
    public let minIssuerCanonicalAccuracy: Double
    public let minDomainAccuracy: Double
    public let minStartTimeAccuracy: Double
    public let minExpireTimeAccuracy: Double
    public let minActionRecall: Double
    public let minCampaignTargetAccuracy: Double
    public let minCampaignRecurrenceAccuracy: Double
    public let minCampaignTiersF1: Double
    public let minCampaignKeywordsAccuracy: Double
    public let minCompletionNoticeF1: Double
    public let minCompletionHintAccuracy: Double

    // Absolute ceilings (lower is better)
    public let maxActionHallucinationRate: Double
    public let maxInfraErrorRate: Double

    // Absolute drop / increase budgets compared to baseline
    public let maxAbsoluteAccuracyDrop: Double
    public let maxHallucinationIncrease: Double
    public let maxLatencyIncreaseRatio: Double

    public static let `default` = EvalGateThresholds()

    public init(
        minDealPrecision: Double = 0.95,
        minDealRecall: Double = 0.96,
        minDealF1: Double = 0.955,
        minOfferKindAccuracy: Double = 0.94,
        minIssuerCanonicalAccuracy: Double = 0.96,
        minDomainAccuracy: Double = 0.97,
        minStartTimeAccuracy: Double = 0.90,
        minExpireTimeAccuracy: Double = 0.93,
        minActionRecall: Double = 0.95,
        minCampaignTargetAccuracy: Double = 0.92,
        minCampaignRecurrenceAccuracy: Double = 0.90,
        minCampaignTiersF1: Double = 0.88,
        minCampaignKeywordsAccuracy: Double = 0.90,
        minCompletionNoticeF1: Double = 0.92,
        minCompletionHintAccuracy: Double = 0.90,
        maxActionHallucinationRate: Double = 0.01,
        maxInfraErrorRate: Double = 0.0,
        maxAbsoluteAccuracyDrop: Double = 0.015,
        maxHallucinationIncrease: Double = 0.005,
        maxLatencyIncreaseRatio: Double = 0.15
    ) {
        self.minDealPrecision = minDealPrecision
        self.minDealRecall = minDealRecall
        self.minDealF1 = minDealF1
        self.minOfferKindAccuracy = minOfferKindAccuracy
        self.minIssuerCanonicalAccuracy = minIssuerCanonicalAccuracy
        self.minDomainAccuracy = minDomainAccuracy
        self.minStartTimeAccuracy = minStartTimeAccuracy
        self.minExpireTimeAccuracy = minExpireTimeAccuracy
        self.minActionRecall = minActionRecall
        self.minCampaignTargetAccuracy = minCampaignTargetAccuracy
        self.minCampaignRecurrenceAccuracy = minCampaignRecurrenceAccuracy
        self.minCampaignTiersF1 = minCampaignTiersF1
        self.minCampaignKeywordsAccuracy = minCampaignKeywordsAccuracy
        self.minCompletionNoticeF1 = minCompletionNoticeF1
        self.minCompletionHintAccuracy = minCompletionHintAccuracy
        self.maxActionHallucinationRate = maxActionHallucinationRate
        self.maxInfraErrorRate = maxInfraErrorRate
        self.maxAbsoluteAccuracyDrop = maxAbsoluteAccuracyDrop
        self.maxHallucinationIncrease = maxHallucinationIncrease
        self.maxLatencyIncreaseRatio = maxLatencyIncreaseRatio
    }
}

/// Output of `RegressionDiffer.diff(baseline:candidate:thresholds:)`.
public struct RegressionDiffResult: Codable, Equatable, Sendable {
    public let passed: Bool
    public let deltas: [MetricDelta]
    public let failures: [String]
    public let regressedCaseIDs: [String]
    public let fixedCaseIDs: [String]

    public init(
        passed: Bool,
        deltas: [MetricDelta],
        failures: [String],
        regressedCaseIDs: [String] = [],
        fixedCaseIDs: [String] = []
    ) {
        self.passed = passed
        self.deltas = deltas
        self.failures = failures
        self.regressedCaseIDs = regressedCaseIDs
        self.fixedCaseIDs = fixedCaseIDs
    }
}

/// Result of running the harness Oracle + Null self-check against a fixture set.
public struct EvalSelfCheckResult: Equatable, Sendable {
    public let passed: Bool
    public let oraclePassed: Bool
    public let nullBaselineRejected: Bool
    public let issues: [String]
}

/// Coverage, PII-leak, and schema validation summary for a JSONL fixture file.
public struct EvalFixtureValidationSummary: Equatable, Sendable {
    public let totalCases: Int
    public let positiveCases: Int
    public let negativeCases: Int
    public let domainCounts: [DealDomain: Int]
    public let offerKindCounts: [OfferKind: Int]
    public let messageTypeCounts: [String: Int]
    public let completionNoticeCount: Int
    public let duplicateIDs: [String]
    public let piiLeaks: [String]
    public let schemaErrors: [String]
    public let warnings: [String]

    public var isValid: Bool {
        totalCases > 0 && duplicateIDs.isEmpty && piiLeaks.isEmpty && schemaErrors.isEmpty
    }
}

/// Errors thrown while loading or encoding JSONL fixtures.
public enum EvalFixtureError: Error, LocalizedError, Sendable {
    case invalidLine(lineNumber: Int, underlying: String)
    case encodingFailed(String)

    public var errorDescription: String? {
        switch self {
        case let .invalidLine(lineNumber, underlying):
            return "Invalid JSONL fixture at line \(lineNumber): \(underlying)"
        case let .encodingFailed(reason):
            return "Failed to encode fixture: \(reason)"
        }
    }
}

/// JSONL loader and writer for evaluation fixtures, prediction caches, and JSON metrics reports.
public enum EvalFixtureLoader {
    public static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    public static func makeEncoder(prettyPrinted: Bool = false) -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = prettyPrinted
            ? [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            : [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }

    public static func loadExtractionCases(from url: URL) throws -> [ExtractionEvalCase] {
        let content = try String(contentsOf: url, encoding: .utf8)
        return try parseExtractionCases(from: content)
    }

    public static func parseExtractionCases(from content: String) throws -> [ExtractionEvalCase] {
        let decoder = makeDecoder()
        var results: [ExtractionEvalCase] = []
        let lines = content.components(separatedBy: .newlines)

        for (index, rawLine) in lines.enumerated() {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || trimmed.hasPrefix("//") || trimmed.hasPrefix("#") {
                continue
            }
            guard let data = trimmed.data(using: .utf8) else {
                throw EvalFixtureError.invalidLine(lineNumber: index + 1, underlying: "Non-UTF8 data")
            }
            do {
                let evalCase = try decoder.decode(ExtractionEvalCase.self, from: data)
                results.append(evalCase)
            } catch {
                throw EvalFixtureError.invalidLine(lineNumber: index + 1, underlying: error.localizedDescription)
            }
        }
        return results
    }

    public static func encodeExtractionCases(_ cases: [ExtractionEvalCase]) throws -> String {
        let encoder = makeEncoder(prettyPrinted: false)
        var lines: [String] = []
        lines.reserveCapacity(cases.count)
        for item in cases {
            let data = try encoder.encode(item)
            guard let line = String(data: data, encoding: .utf8) else {
                throw EvalFixtureError.encodingFailed("Failed to convert JSON bytes to UTF-8 string for \(item.id)")
            }
            lines.append(line)
        }
        return lines.joined(separator: "\n") + (lines.isEmpty ? "" : "\n")
    }

    public static func writeExtractionCases(_ cases: [ExtractionEvalCase], to url: URL) throws {
        let content = try encodeExtractionCases(cases)
        try content.write(to: url, atomically: true, encoding: .utf8)
    }

    public static func loadPredictions(from url: URL) throws -> [EvalPrediction] {
        let content = try String(contentsOf: url, encoding: .utf8)
        let decoder = makeDecoder()
        var results: [EvalPrediction] = []
        for (index, rawLine) in content.components(separatedBy: .newlines).enumerated() {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { continue }
            guard let data = trimmed.data(using: .utf8) else {
                throw EvalFixtureError.invalidLine(lineNumber: index + 1, underlying: "Non-UTF8 prediction cache line")
            }
            results.append(try decoder.decode(EvalPrediction.self, from: data))
        }
        return results
    }

    public static func writePredictions(_ predictions: [EvalPrediction], to url: URL) throws {
        let encoder = makeEncoder(prettyPrinted: false)
        var lines: [String] = []
        lines.reserveCapacity(predictions.count)
        for item in predictions {
            let data = try encoder.encode(item)
            guard let line = String(data: data, encoding: .utf8) else {
                throw EvalFixtureError.encodingFailed("Failed to encode prediction for \(item.caseID)")
            }
            lines.append(line)
        }
        let body = lines.joined(separator: "\n") + (lines.isEmpty ? "" : "\n")
        try body.write(to: url, atomically: true, encoding: .utf8)
    }

    public static func loadReport(from url: URL) throws -> EvalMetricsReport {
        let data = try Data(contentsOf: url)
        return try makeDecoder().decode(EvalMetricsReport.self, from: data)
    }

    public static func writeReport(_ report: EvalMetricsReport, to url: URL) throws {
        let data = try makeEncoder(prettyPrinted: true).encode(report)
        try data.write(to: url, options: .atomic)
    }

    public static func validate(_ cases: [ExtractionEvalCase]) -> EvalFixtureValidationSummary {
        var seenIDs = Set<String>()
        var duplicateIDs: [String] = []
        var positiveCases = 0
        var negativeCases = 0
        var domainCounts: [DealDomain: Int] = [:]
        var offerKindCounts: [OfferKind: Int] = [:]
        var messageTypeCounts: [String: Int] = [:]
        var completionNoticeCount = 0
        var piiLeaks: [String] = []
        var schemaErrors: [String] = []
        var warnings: [String] = []

        for item in cases {
            if !seenIDs.insert(item.id).inserted {
                duplicateIDs.append(item.id)
            }
            messageTypeCounts[item.expectedMessageType, default: 0] += 1

            let textLeaks = PIISanitizer.auditForResidualPII(item.text)
            for leak in textLeaks {
                piiLeaks.append("Case \(item.id) text: \(leak)")
            }
            let senderLeaks = PIISanitizer.auditForResidualPII(item.sender, isSender: true)
            for leak in senderLeaks {
                piiLeaks.append("Case \(item.id) sender: \(leak)")
            }

            if item.expected.isDeal {
                positiveCases += 1
                if item.expectedMessageType != "actionable_deal" {
                    schemaErrors.append("Case \(item.id): positive deal must have expectedMessageType='actionable_deal'")
                }
                if let domain = item.expected.domain {
                    domainCounts[domain, default: 0] += 1
                } else {
                    schemaErrors.append("Case \(item.id): positive deal missing expected.domain")
                }
                if let offerKind = item.expected.offerKind {
                    offerKindCounts[offerKind, default: 0] += 1
                } else {
                    schemaErrors.append("Case \(item.id): positive deal missing expected.offerKind")
                }
                if item.expected.isCompletionNotice == true {
                    completionNoticeCount += 1
                }
                if item.expected.offerKind == .campaign && item.expected.campaign == nil {
                    schemaErrors.append("Case \(item.id): campaign deal missing expected.campaign")
                }
                if let startISO = item.expected.startTimeISO,
                   EvalScorer.parseExpectedDate(startISO, role: .start) == nil {
                    schemaErrors.append("Case \(item.id): invalid startTimeISO '\(startISO)'")
                }
                if let expireISO = item.expected.expireTimeISO,
                   EvalScorer.parseExpectedDate(expireISO, role: .expire) == nil {
                    schemaErrors.append("Case \(item.id): invalid expireTimeISO '\(expireISO)'")
                }
                // For text-only fixtures, every required code/link must actually appear in the input text.
                if item.imageRelativePaths.isEmpty {
                    for code in item.expected.requiredCodes {
                        if !EvalScorer.isTokenGroundedInSource(code, kind: .couponCode, sourceText: item.text, ocrText: "") {
                            schemaErrors.append("Case \(item.id): requiredCode '\(code)' not grounded in fixture text")
                        }
                    }
                    for link in item.expected.requiredLinks {
                        if !EvalScorer.isTokenGroundedInSource(link, kind: .link, sourceText: item.text, ocrText: "") {
                            schemaErrors.append("Case \(item.id): requiredLink '\(link)' not grounded in fixture text")
                        }
                    }
                }
            } else {
                negativeCases += 1
                if item.expectedMessageType == "actionable_deal" {
                    schemaErrors.append("Case \(item.id): negative case cannot have expectedMessageType='actionable_deal'")
                }
            }
        }

        for domain in DealDomain.allCases where domainCounts[domain, default: 0] == 0 {
            warnings.append("Missing positive coverage for domain: \(domain.rawValue)")
        }
        for kind in OfferKind.allCases where offerKindCounts[kind, default: 0] == 0 {
            warnings.append("Missing positive coverage for offerKind: \(kind.rawValue)")
        }
        if negativeCases == 0 {
            warnings.append("No negative control cases found")
        }
        let expectedNegTypes = ["other_noise", "card_or_limit_ad", "enrollment_receipt", "auto_credited_notice", "insurance_or_wealth"]
        for negType in expectedNegTypes where messageTypeCounts[negType, default: 0] == 0 {
            warnings.append("Missing hard-negative coverage for messageType: \(negType)")
        }

        return EvalFixtureValidationSummary(
            totalCases: cases.count,
            positiveCases: positiveCases,
            negativeCases: negativeCases,
            domainCounts: domainCounts,
            offerKindCounts: offerKindCounts,
            messageTypeCounts: messageTypeCounts,
            completionNoticeCount: completionNoticeCount,
            duplicateIDs: duplicateIDs,
            piiLeaks: piiLeaks,
            schemaErrors: schemaErrors,
            warnings: warnings
        )
    }
}
