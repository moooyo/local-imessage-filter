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
    public let expireTime: Date?
    public let actionEntries: [ActionEntry]
    public let campaignDetails: CampaignDetails?
    public let ocrText: String
    public let confidence: Double
    public let needsReview: Bool
    public let latencyMs: Double
    public let errorMessage: String?

    public init(
        caseID: String,
        isDeal: Bool,
        offerKind: OfferKind = .reward,
        domain: DealDomain = .bank,
        issuerName: String = "",
        isCompletionNotice: Bool = false,
        completedCampaignHint: String = "",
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

/// Per-case failure diagnostic recorded during scoring.
public struct EvalCaseDiagnostic: Codable, Equatable, Sendable {
    public let caseID: String
    public let passed: Bool
    public let expectedIsDeal: Bool
    public let predictedIsDeal: Bool
    public let reasons: [String]
    public let latencyMs: Double

    public init(
        caseID: String,
        passed: Bool,
        expectedIsDeal: Bool,
        predictedIsDeal: Bool,
        reasons: [String],
        latencyMs: Double
    ) {
        self.caseID = caseID
        self.passed = passed
        self.expectedIsDeal = expectedIsDeal
        self.predictedIsDeal = predictedIsDeal
        self.reasons = reasons
        self.latencyMs = latencyMs
    }
}

/// Aggregated evaluation metrics report produced by `EvalScorer`.
public struct EvalMetricsReport: Codable, Equatable, Sendable {
    public let backend: String
    public let generatedAt: Date
    public let totalCases: Int
    public let evaluatedCases: Int
    public let truePositives: Int
    public let falsePositives: Int
    public let trueNegatives: Int
    public let falseNegatives: Int
    public let dealPrecision: Double
    public let dealRecall: Double
    public let dealF1: Double
    public let offerKindAccuracy: Double
    public let issuerCanonicalAccuracy: Double
    public let domainAccuracy: Double
    public let expireTimeAccuracy: Double
    public let actionHallucinationRate: Double
    public let campaignTargetAccuracy: Double
    public let completionNoticeF1: Double
    public let avgLatencyMs: Double
    public let diagnostics: [EvalCaseDiagnostic]

    public init(
        backend: String = "unknown",
        generatedAt: Date = Date(),
        totalCases: Int,
        evaluatedCases: Int,
        truePositives: Int,
        falsePositives: Int,
        trueNegatives: Int,
        falseNegatives: Int,
        dealPrecision: Double,
        dealRecall: Double,
        dealF1: Double,
        offerKindAccuracy: Double,
        issuerCanonicalAccuracy: Double,
        domainAccuracy: Double,
        expireTimeAccuracy: Double,
        actionHallucinationRate: Double,
        campaignTargetAccuracy: Double,
        completionNoticeF1: Double,
        avgLatencyMs: Double,
        diagnostics: [EvalCaseDiagnostic] = []
    ) {
        self.backend = backend
        self.generatedAt = generatedAt
        self.totalCases = totalCases
        self.evaluatedCases = evaluatedCases
        self.truePositives = truePositives
        self.falsePositives = falsePositives
        self.trueNegatives = trueNegatives
        self.falseNegatives = falseNegatives
        self.dealPrecision = dealPrecision
        self.dealRecall = dealRecall
        self.dealF1 = dealF1
        self.offerKindAccuracy = offerKindAccuracy
        self.issuerCanonicalAccuracy = issuerCanonicalAccuracy
        self.domainAccuracy = domainAccuracy
        self.expireTimeAccuracy = expireTimeAccuracy
        self.actionHallucinationRate = actionHallucinationRate
        self.campaignTargetAccuracy = campaignTargetAccuracy
        self.completionNoticeF1 = completionNoticeF1
        self.avgLatencyMs = avgLatencyMs
        self.diagnostics = diagnostics
    }
}

/// Comparison delta for a single metric between baseline and candidate reports.
public struct MetricDelta: Codable, Equatable, Sendable {
    public let metricName: String
    public let baselineValue: Double
    public let candidateValue: Double
    public let delta: Double
    public let passed: Bool
    public let failureReason: String?

    public init(
        metricName: String,
        baselineValue: Double,
        candidateValue: Double,
        delta: Double,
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

/// Pass/fail regression gating thresholds (absolute floors + relative drop budgets).
public struct EvalGateThresholds: Codable, Equatable, Sendable {
    // Absolute floors (higher is better)
    public let minDealPrecision: Double
    public let minDealRecall: Double
    public let minDealF1: Double
    public let minOfferKindAccuracy: Double
    public let minIssuerCanonicalAccuracy: Double
    public let minDomainAccuracy: Double
    public let minExpireTimeAccuracy: Double
    public let minCampaignTargetAccuracy: Double
    public let minCompletionNoticeF1: Double

    // Absolute ceiling (lower is better)
    public let maxActionHallucinationRate: Double

    // Relative drop / increase budgets compared to baseline
    public let maxRelativeAccuracyDrop: Double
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
        minExpireTimeAccuracy: Double = 0.93,
        minCampaignTargetAccuracy: Double = 0.92,
        minCompletionNoticeF1: Double = 0.92,
        maxActionHallucinationRate: Double = 0.01,
        maxRelativeAccuracyDrop: Double = 0.015,
        maxHallucinationIncrease: Double = 0.005,
        maxLatencyIncreaseRatio: Double = 0.15
    ) {
        self.minDealPrecision = minDealPrecision
        self.minDealRecall = minDealRecall
        self.minDealF1 = minDealF1
        self.minOfferKindAccuracy = minOfferKindAccuracy
        self.minIssuerCanonicalAccuracy = minIssuerCanonicalAccuracy
        self.minDomainAccuracy = minDomainAccuracy
        self.minExpireTimeAccuracy = minExpireTimeAccuracy
        self.minCampaignTargetAccuracy = minCampaignTargetAccuracy
        self.minCompletionNoticeF1 = minCompletionNoticeF1
        self.maxActionHallucinationRate = maxActionHallucinationRate
        self.maxRelativeAccuracyDrop = maxRelativeAccuracyDrop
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

/// Coverage and schema validation summary for a JSONL fixture file.
public struct EvalFixtureValidationSummary: Equatable, Sendable {
    public let totalCases: Int
    public let positiveCases: Int
    public let negativeCases: Int
    public let domainCounts: [DealDomain: Int]
    public let offerKindCounts: [OfferKind: Int]
    public let completionNoticeCount: Int
    public let duplicateIDs: [String]
    public let warnings: [String]

    public var isValid: Bool {
        totalCases > 0 && duplicateIDs.isEmpty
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

/// JSONL loader and writer for evaluation fixtures and JSON metrics reports.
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
        var completionNoticeCount = 0
        var warnings: [String] = []

        for item in cases {
            if !seenIDs.insert(item.id).inserted {
                duplicateIDs.append(item.id)
            }
            if item.expected.isDeal {
                positiveCases += 1
                if let domain = item.expected.domain {
                    domainCounts[domain, default: 0] += 1
                } else {
                    warnings.append("Case \(item.id): positive deal missing expected.domain")
                }
                if let offerKind = item.expected.offerKind {
                    offerKindCounts[offerKind, default: 0] += 1
                } else {
                    warnings.append("Case \(item.id): positive deal missing expected.offerKind")
                }
                if item.expected.isCompletionNotice == true {
                    completionNoticeCount += 1
                }
                if item.expected.offerKind == .campaign && item.expected.campaign == nil {
                    warnings.append("Case \(item.id): campaign deal missing expected.campaign")
                }
            } else {
                negativeCases += 1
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

        return EvalFixtureValidationSummary(
            totalCases: cases.count,
            positiveCases: positiveCases,
            negativeCases: negativeCases,
            domainCounts: domainCounts,
            offerKindCounts: offerKindCounts,
            completionNoticeCount: completionNoticeCount,
            duplicateIDs: duplicateIDs,
            warnings: warnings
        )
    }
}
