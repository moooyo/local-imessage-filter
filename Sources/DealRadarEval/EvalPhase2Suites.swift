import DealRadarCore
import Foundation

// MARK: - Gray-Zone Deduplication Suite Models

/// Serializable snapshot of an offer used as input to unified state-machine duplicate evaluation (`OfferIntelligenceEngine.decide`).
public struct GrayZoneOfferSnapshot: Codable, Equatable, Sendable {
    public let issuerName: String
    public let domain: DealDomain
    public let offerKind: OfferKind
    public let title: String
    public let benefitSummary: String
    public let expireTimeISO: String?
    public let rawText: String

    public init(
        issuerName: String,
        domain: DealDomain = .bank,
        offerKind: OfferKind = .campaign,
        title: String,
        benefitSummary: String = "",
        expireTimeISO: String? = nil,
        rawText: String
    ) {
        self.issuerName = issuerName
        self.domain = domain
        self.offerKind = offerKind
        self.title = title
        self.benefitSummary = benefitSummary
        self.expireTimeISO = expireTimeISO
        self.rawText = rawText
    }

    public func toDealItem(timeZone: TimeZone = .current) -> DealItem {
        let expireDate = expireTimeISO.flatMap {
            EvalScorer.parseExpectedDate($0, role: .expire, timeZone: timeZone)
        }
        let region = RegionExtractor.extract(
            issuerName: issuerName,
            title: title,
            benefitSummary: benefitSummary,
            conditions: [],
            rawText: rawText,
            ocrText: ""
        )
        return DealItem(
            offerKind: offerKind,
            issuerName: issuerName,
            domain: domain,
            title: title,
            benefitSummary: benefitSummary,
            regionScope: region,
            expireTime: expireDate,
            rawText: rawText
        )
    }
}

/// Fixture case for evaluating gray-zone semantic deduplication via `OfferIntelligenceEngine.decide`.
public struct GrayZoneEvalCase: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public let schemaVersion: Int
    public let kind: EvalCaseKind
    public let tags: [String]
    public let existing: GrayZoneOfferSnapshot
    public let candidate: GrayZoneOfferSnapshot
    public let expectedSameOffer: Bool

    public init(
        id: String,
        schemaVersion: Int = 1,
        kind: EvalCaseKind = .grayZone,
        tags: [String] = [],
        existing: GrayZoneOfferSnapshot,
        candidate: GrayZoneOfferSnapshot,
        expectedSameOffer: Bool
    ) {
        self.id = id
        self.schemaVersion = schemaVersion
        self.kind = kind
        self.tags = tags
        self.existing = existing
        self.candidate = candidate
        self.expectedSameOffer = expectedSameOffer
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        kind = try c.decodeIfPresent(EvalCaseKind.self, forKey: .kind) ?? .grayZone
        tags = try c.decodeIfPresent([String].self, forKey: .tags) ?? []
        existing = try c.decode(GrayZoneOfferSnapshot.self, forKey: .existing)
        candidate = try c.decode(GrayZoneOfferSnapshot.self, forKey: .candidate)
        expectedSameOffer = try c.decode(Bool.self, forKey: .expectedSameOffer)
    }
}

/// Model prediction for a single `GrayZoneEvalCase`.
public struct GrayZoneEvalPrediction: Codable, Equatable, Sendable {
    public let caseID: String
    public let predictedSameOffer: Bool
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
        predictedSameOffer: Bool,
        latencyMs: Double = 0.0,
        errorMessage: String? = nil
    ) {
        self.caseID = caseID
        self.predictedSameOffer = predictedSameOffer
        self.latencyMs = latencyMs
        self.errorMessage = errorMessage
    }
}

/// Per-case diagnostic recorded when scoring gray-zone deduplication predictions.
public struct GrayZoneCaseDiagnostic: Codable, Equatable, Sendable {
    public let caseID: String
    public let passed: Bool
    public let expectedSameOffer: Bool
    public let predictedSameOffer: Bool
    public let isInfraError: Bool
    public let reasons: [String]
    public let latencyMs: Double

    public init(
        caseID: String,
        passed: Bool,
        expectedSameOffer: Bool,
        predictedSameOffer: Bool,
        isInfraError: Bool = false,
        reasons: [String],
        latencyMs: Double
    ) {
        self.caseID = caseID
        self.passed = passed
        self.expectedSameOffer = expectedSameOffer
        self.predictedSameOffer = predictedSameOffer
        self.isInfraError = isInfraError
        self.reasons = reasons
        self.latencyMs = latencyMs
    }
}

/// Aggregated metrics report for the `gray_zone` suite.
public struct GrayZoneMetricsReport: Codable, Equatable, Sendable {
    public let reportType: String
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
    public let precision: Double
    public let recall: Double
    public let f1: Double
    /// Ratio of distinct offer pairs falsely merged (`FP / (TN + FP)`).
    public let falseMergeRate: Double
    public let avgLatencyMs: Double
    public let p50LatencyMs: Double
    public let p95LatencyMs: Double
    public let diagnostics: [GrayZoneCaseDiagnostic]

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
        precision: Double,
        recall: Double,
        f1: Double,
        falseMergeRate: Double,
        avgLatencyMs: Double,
        p50LatencyMs: Double = 0.0,
        p95LatencyMs: Double = 0.0,
        diagnostics: [GrayZoneCaseDiagnostic] = []
    ) {
        self.reportType = "gray_zone"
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
        self.precision = precision
        self.recall = recall
        self.f1 = f1
        self.falseMergeRate = falseMergeRate
        self.avgLatencyMs = avgLatencyMs
        self.p50LatencyMs = p50LatencyMs
        self.p95LatencyMs = p95LatencyMs
        self.diagnostics = diagnostics
    }
}

/// Regression gating thresholds for gray-zone deduplication evaluation.
public struct GrayZoneGateThresholds: Codable, Equatable, Sendable {
    public let minPrecision: Double
    public let minRecall: Double
    public let maxFalseMergeRate: Double
    public let maxInfraErrorRate: Double
    public let maxAbsoluteAccuracyDrop: Double
    public let maxFalseMergeIncrease: Double
    public let maxLatencyIncreaseRatio: Double

    public static let `default` = GrayZoneGateThresholds()

    public init(
        minPrecision: Double = 0.92,
        minRecall: Double = 0.85,
        maxFalseMergeRate: Double = 0.08,
        maxInfraErrorRate: Double = 0.0,
        maxAbsoluteAccuracyDrop: Double = 0.02,
        maxFalseMergeIncrease: Double = 0.02,
        maxLatencyIncreaseRatio: Double = 0.20
    ) {
        self.minPrecision = minPrecision
        self.minRecall = minRecall
        self.maxFalseMergeRate = maxFalseMergeRate
        self.maxInfraErrorRate = maxInfraErrorRate
        self.maxAbsoluteAccuracyDrop = maxAbsoluteAccuracyDrop
        self.maxFalseMergeIncrease = maxFalseMergeIncrease
        self.maxLatencyIncreaseRatio = maxLatencyIncreaseRatio
    }
}

/// Validation summary for a `gray_zone` JSONL fixture.
public struct GrayZoneFixtureValidationSummary: Equatable, Sendable {
    public let totalCases: Int
    public let positiveCases: Int
    public let negativeCases: Int
    public let duplicateIDs: [String]
    public let piiLeaks: [String]
    public let schemaErrors: [String]
    public let warnings: [String]

    public var isValid: Bool {
        totalCases > 0 && duplicateIDs.isEmpty && piiLeaks.isEmpty && schemaErrors.isEmpty
    }
}

// MARK: - Progress Update Suite Models

/// Tracked campaign metadata passed to `OfferIntelligenceEngine.decide(..., scope: .targetedProgress(...))`.
public struct ProgressCampaignContext: Codable, Equatable, Sendable {
    public let issuerName: String
    public let domain: DealDomain
    public let title: String
    public let progressUnit: ProgressUnit
    public let targetValue: Double

    public init(
        issuerName: String,
        domain: DealDomain = .bank,
        title: String,
        progressUnit: ProgressUnit,
        targetValue: Double
    ) {
        self.issuerName = issuerName
        self.domain = domain
        self.title = title
        self.progressUnit = progressUnit
        self.targetValue = targetValue
    }

    public func toDealItem() -> DealItem {
        let details = CampaignDetails(
            progressUnit: progressUnit,
            targetValue: targetValue
        )
        return DealItem(
            offerKind: .campaign,
            campaign: details,
            issuerName: issuerName,
            domain: domain,
            title: title
        )
    }
}

/// Ground-truth expected values extracted from a campaign progress update snippet or screenshot.
public struct ExpectedProgressUpdate: Codable, Equatable, Sendable {
    public let currentValue: Double?
    public let targetValue: Double?
    public let valueToleranceRatio: Double?
    public let isCompleted: Bool

    public init(
        currentValue: Double? = nil,
        targetValue: Double? = nil,
        valueToleranceRatio: Double? = nil,
        isCompleted: Bool
    ) {
        self.currentValue = currentValue
        self.targetValue = targetValue
        self.valueToleranceRatio = valueToleranceRatio
        self.isCompleted = isCompleted
    }
}

/// Fixture case for evaluating targeted progress extraction via `OfferIntelligenceEngine.decide`.
public struct ProgressEvalCase: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public let schemaVersion: Int
    public let kind: EvalCaseKind
    public let tags: [String]
    public let campaign: ProgressCampaignContext
    public let text: String
    public let imageRelativePaths: [String]
    public let expected: ExpectedProgressUpdate

    public init(
        id: String,
        schemaVersion: Int = 1,
        kind: EvalCaseKind = .progress,
        tags: [String] = [],
        campaign: ProgressCampaignContext,
        text: String,
        imageRelativePaths: [String] = [],
        expected: ExpectedProgressUpdate
    ) {
        self.id = id
        self.schemaVersion = schemaVersion
        self.kind = kind
        self.tags = tags
        self.campaign = campaign
        self.text = text
        self.imageRelativePaths = imageRelativePaths
        self.expected = expected
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        kind = try c.decodeIfPresent(EvalCaseKind.self, forKey: .kind) ?? .progress
        tags = try c.decodeIfPresent([String].self, forKey: .tags) ?? []
        campaign = try c.decode(ProgressCampaignContext.self, forKey: .campaign)
        text = try c.decode(String.self, forKey: .text)
        imageRelativePaths = try c.decodeIfPresent([String].self, forKey: .imageRelativePaths) ?? []
        expected = try c.decode(ExpectedProgressUpdate.self, forKey: .expected)
    }
}

/// Model prediction for a single `ProgressEvalCase`.
public struct ProgressEvalPrediction: Codable, Equatable, Sendable {
    public let caseID: String
    public let currentValue: Double?
    public let targetValue: Double?
    public let isCompleted: Bool
    public let summaryNote: String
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
        currentValue: Double? = nil,
        targetValue: Double? = nil,
        isCompleted: Bool = false,
        summaryNote: String = "",
        latencyMs: Double = 0.0,
        errorMessage: String? = nil
    ) {
        self.caseID = caseID
        self.currentValue = currentValue
        self.targetValue = targetValue
        self.isCompleted = isCompleted
        self.summaryNote = summaryNote
        self.latencyMs = latencyMs
        self.errorMessage = errorMessage
    }

    public init(caseID: String, result: ProgressUpdateResult, latencyMs: Double) {
        self.init(
            caseID: caseID,
            currentValue: result.currentValue,
            targetValue: result.targetValue,
            isCompleted: result.isCompleted,
            summaryNote: result.summaryNote,
            latencyMs: latencyMs,
            errorMessage: nil
        )
    }
}

/// Per-case diagnostic recorded when scoring progress update predictions.
public struct ProgressCaseDiagnostic: Codable, Equatable, Sendable {
    public let caseID: String
    public let passed: Bool
    public let expectedCurrentValue: Double?
    public let predictedCurrentValue: Double?
    public let expectedTargetValue: Double?
    public let predictedTargetValue: Double?
    public let expectedIsCompleted: Bool
    public let predictedIsCompleted: Bool
    public let isInfraError: Bool
    public let reasons: [String]
    public let latencyMs: Double

    public init(
        caseID: String,
        passed: Bool,
        expectedCurrentValue: Double?,
        predictedCurrentValue: Double?,
        expectedTargetValue: Double?,
        predictedTargetValue: Double?,
        expectedIsCompleted: Bool,
        predictedIsCompleted: Bool,
        isInfraError: Bool = false,
        reasons: [String],
        latencyMs: Double
    ) {
        self.caseID = caseID
        self.passed = passed
        self.expectedCurrentValue = expectedCurrentValue
        self.predictedCurrentValue = predictedCurrentValue
        self.expectedTargetValue = expectedTargetValue
        self.predictedTargetValue = predictedTargetValue
        self.expectedIsCompleted = expectedIsCompleted
        self.predictedIsCompleted = predictedIsCompleted
        self.isInfraError = isInfraError
        self.reasons = reasons
        self.latencyMs = latencyMs
    }
}

/// Aggregated metrics report for the `progress` suite.
public struct ProgressMetricsReport: Codable, Equatable, Sendable {
    public let reportType: String
    public let backend: String
    public let generatedAt: Date
    public let totalCases: Int
    public let evaluatedCases: Int
    public let infraErrorCount: Int
    public let infraErrorRate: Double
    public let currentValueAccuracy: Double?
    public let targetValueAccuracy: Double?
    public let completionAccuracy: Double
    public let exactAllFieldsRate: Double
    public let avgLatencyMs: Double
    public let p50LatencyMs: Double
    public let p95LatencyMs: Double
    public let diagnostics: [ProgressCaseDiagnostic]

    public init(
        backend: String = "unknown",
        generatedAt: Date = Date(),
        totalCases: Int,
        evaluatedCases: Int,
        infraErrorCount: Int = 0,
        infraErrorRate: Double = 0.0,
        currentValueAccuracy: Double?,
        targetValueAccuracy: Double?,
        completionAccuracy: Double,
        exactAllFieldsRate: Double,
        avgLatencyMs: Double,
        p50LatencyMs: Double = 0.0,
        p95LatencyMs: Double = 0.0,
        diagnostics: [ProgressCaseDiagnostic] = []
    ) {
        self.reportType = "progress"
        self.backend = backend
        self.generatedAt = generatedAt
        self.totalCases = totalCases
        self.evaluatedCases = evaluatedCases
        self.infraErrorCount = infraErrorCount
        self.infraErrorRate = infraErrorRate
        self.currentValueAccuracy = currentValueAccuracy
        self.targetValueAccuracy = targetValueAccuracy
        self.completionAccuracy = completionAccuracy
        self.exactAllFieldsRate = exactAllFieldsRate
        self.avgLatencyMs = avgLatencyMs
        self.p50LatencyMs = p50LatencyMs
        self.p95LatencyMs = p95LatencyMs
        self.diagnostics = diagnostics
    }
}

/// Regression gating thresholds for campaign progress parsing evaluation.
public struct ProgressGateThresholds: Codable, Equatable, Sendable {
    public let minCurrentValueAccuracy: Double
    public let minTargetValueAccuracy: Double
    public let minCompletionAccuracy: Double
    public let minExactAllFieldsRate: Double
    public let maxInfraErrorRate: Double
    public let maxAbsoluteAccuracyDrop: Double
    public let maxLatencyIncreaseRatio: Double

    public static let `default` = ProgressGateThresholds()

    public init(
        minCurrentValueAccuracy: Double = 0.90,
        minTargetValueAccuracy: Double = 0.88,
        minCompletionAccuracy: Double = 0.92,
        minExactAllFieldsRate: Double = 0.85,
        maxInfraErrorRate: Double = 0.0,
        maxAbsoluteAccuracyDrop: Double = 0.02,
        maxLatencyIncreaseRatio: Double = 0.20
    ) {
        self.minCurrentValueAccuracy = minCurrentValueAccuracy
        self.minTargetValueAccuracy = minTargetValueAccuracy
        self.minCompletionAccuracy = minCompletionAccuracy
        self.minExactAllFieldsRate = minExactAllFieldsRate
        self.maxInfraErrorRate = maxInfraErrorRate
        self.maxAbsoluteAccuracyDrop = maxAbsoluteAccuracyDrop
        self.maxLatencyIncreaseRatio = maxLatencyIncreaseRatio
    }
}

/// Validation summary for a `progress` JSONL fixture.
public struct ProgressFixtureValidationSummary: Equatable, Sendable {
    public let totalCases: Int
    public let completedCases: Int
    public let inProgressCases: Int
    public let missingValueCases: Int
    public let unitCounts: [ProgressUnit: Int]
    public let duplicateIDs: [String]
    public let piiLeaks: [String]
    public let schemaErrors: [String]
    public let warnings: [String]

    public var isValid: Bool {
        totalCases > 0 && duplicateIDs.isEmpty && piiLeaks.isEmpty && schemaErrors.isEmpty
    }
}

// MARK: - Fixture Loading, Saving & Validation

extension EvalFixtureLoader {
    // MARK: Gray-Zone

    public static func loadGrayZoneCases(from url: URL) throws -> [GrayZoneEvalCase] {
        let content = try String(contentsOf: url, encoding: .utf8)
        return try parseGrayZoneCases(from: content)
    }

    public static func parseGrayZoneCases(from content: String) throws -> [GrayZoneEvalCase] {
        let decoder = makeDecoder()
        var results: [GrayZoneEvalCase] = []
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
                results.append(try decoder.decode(GrayZoneEvalCase.self, from: data))
            } catch {
                throw EvalFixtureError.invalidLine(lineNumber: index + 1, underlying: error.localizedDescription)
            }
        }
        return results
    }

    public static func encodeGrayZoneCases(_ cases: [GrayZoneEvalCase]) throws -> String {
        let encoder = makeEncoder(prettyPrinted: false)
        var lines: [String] = []
        lines.reserveCapacity(cases.count)
        for item in cases {
            let data = try encoder.encode(item)
            guard let line = String(data: data, encoding: .utf8) else {
                throw EvalFixtureError.encodingFailed("Failed to encode gray_zone case \(item.id)")
            }
            lines.append(line)
        }
        return lines.joined(separator: "\n") + (lines.isEmpty ? "" : "\n")
    }

    public static func writeGrayZoneCases(_ cases: [GrayZoneEvalCase], to url: URL) throws {
        let content = try encodeGrayZoneCases(cases)
        try content.write(to: url, atomically: true, encoding: .utf8)
    }

    public static func loadGrayZoneReport(from url: URL) throws -> GrayZoneMetricsReport {
        let data = try Data(contentsOf: url)
        return try makeDecoder().decode(GrayZoneMetricsReport.self, from: data)
    }

    public static func writeGrayZoneReport(_ report: GrayZoneMetricsReport, to url: URL) throws {
        let data = try makeEncoder(prettyPrinted: true).encode(report)
        try data.write(to: url, options: .atomic)
    }

    public static func validateGrayZone(_ cases: [GrayZoneEvalCase]) -> GrayZoneFixtureValidationSummary {
        var seenIDs = Set<String>()
        var duplicateIDs: [String] = []
        var positiveCases = 0
        var negativeCases = 0
        var piiLeaks: [String] = []
        var schemaErrors: [String] = []
        var warnings: [String] = []

        func auditSnapshot(_ snap: GrayZoneOfferSnapshot, caseID: String, role: String) {
            if snap.issuerName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                schemaErrors.append("Case \(caseID) \(role): missing issuerName")
            }
            if snap.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                schemaErrors.append("Case \(caseID) \(role): missing title")
            }
            if snap.rawText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                schemaErrors.append("Case \(caseID) \(role): missing rawText")
            }
            if let expISO = snap.expireTimeISO,
               EvalScorer.parseExpectedDate(expISO, role: .expire) == nil {
                schemaErrors.append("Case \(caseID) \(role): invalid expireTimeISO '\(expISO)'")
            }
            for leak in PIISanitizer.auditForResidualPII(snap.rawText) {
                piiLeaks.append("Case \(caseID) \(role).rawText: \(leak)")
            }
            for leak in PIISanitizer.auditForResidualPII(snap.title) {
                piiLeaks.append("Case \(caseID) \(role).title: \(leak)")
            }
            for leak in PIISanitizer.auditForResidualPII(snap.benefitSummary) {
                piiLeaks.append("Case \(caseID) \(role).benefitSummary: \(leak)")
            }
        }

        for item in cases {
            if !seenIDs.insert(item.id).inserted {
                duplicateIDs.append(item.id)
            }
            if item.kind != .grayZone {
                schemaErrors.append("Case \(item.id): expected kind='gray_zone', got '\(item.kind.rawValue)'")
            }
            auditSnapshot(item.existing, caseID: item.id, role: "existing")
            auditSnapshot(item.candidate, caseID: item.id, role: "candidate")
            if item.expectedSameOffer {
                positiveCases += 1
            } else {
                negativeCases += 1
            }
        }

        if positiveCases == 0 {
            warnings.append("No positive (expectedSameOffer=true) gray-zone cases found")
        }
        if negativeCases == 0 {
            warnings.append("No hard-negative (expectedSameOffer=false) gray-zone cases found")
        }

        return GrayZoneFixtureValidationSummary(
            totalCases: cases.count,
            positiveCases: positiveCases,
            negativeCases: negativeCases,
            duplicateIDs: duplicateIDs,
            piiLeaks: piiLeaks,
            schemaErrors: schemaErrors,
            warnings: warnings
        )
    }

    // MARK: Progress

    public static func loadProgressCases(from url: URL) throws -> [ProgressEvalCase] {
        let content = try String(contentsOf: url, encoding: .utf8)
        return try parseProgressCases(from: content)
    }

    public static func parseProgressCases(from content: String) throws -> [ProgressEvalCase] {
        let decoder = makeDecoder()
        var results: [ProgressEvalCase] = []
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
                results.append(try decoder.decode(ProgressEvalCase.self, from: data))
            } catch {
                throw EvalFixtureError.invalidLine(lineNumber: index + 1, underlying: error.localizedDescription)
            }
        }
        return results
    }

    public static func encodeProgressCases(_ cases: [ProgressEvalCase]) throws -> String {
        let encoder = makeEncoder(prettyPrinted: false)
        var lines: [String] = []
        lines.reserveCapacity(cases.count)
        for item in cases {
            let data = try encoder.encode(item)
            guard let line = String(data: data, encoding: .utf8) else {
                throw EvalFixtureError.encodingFailed("Failed to encode progress case \(item.id)")
            }
            lines.append(line)
        }
        return lines.joined(separator: "\n") + (lines.isEmpty ? "" : "\n")
    }

    public static func writeProgressCases(_ cases: [ProgressEvalCase], to url: URL) throws {
        let content = try encodeProgressCases(cases)
        try content.write(to: url, atomically: true, encoding: .utf8)
    }

    public static func loadProgressReport(from url: URL) throws -> ProgressMetricsReport {
        let data = try Data(contentsOf: url)
        return try makeDecoder().decode(ProgressMetricsReport.self, from: data)
    }

    public static func writeProgressReport(_ report: ProgressMetricsReport, to url: URL) throws {
        let data = try makeEncoder(prettyPrinted: true).encode(report)
        try data.write(to: url, options: .atomic)
    }

    public static func validateProgress(
        _ cases: [ProgressEvalCase],
        fixtureDirectory: URL? = nil,
        auditImages: Bool = false
    ) -> ProgressFixtureValidationSummary {
        var seenIDs = Set<String>()
        var duplicateIDs: [String] = []
        var completedCases = 0
        var inProgressCases = 0
        var missingValueCases = 0
        var unitCounts: [ProgressUnit: Int] = [:]
        var piiLeaks: [String] = []
        var schemaErrors: [String] = []
        var warnings: [String] = []

        for item in cases {
            if !seenIDs.insert(item.id).inserted {
                duplicateIDs.append(item.id)
            }
            if item.kind != .progress {
                schemaErrors.append("Case \(item.id): expected kind='progress', got '\(item.kind.rawValue)'")
            }
            if item.campaign.issuerName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                schemaErrors.append("Case \(item.id): campaign missing issuerName")
            }
            if item.campaign.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                schemaErrors.append("Case \(item.id): campaign missing title")
            }
            if item.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && item.imageRelativePaths.isEmpty {
                schemaErrors.append("Case \(item.id): must provide either text or imageRelativePaths")
            }
            if let tol = item.expected.valueToleranceRatio, tol < 0 {
                schemaErrors.append("Case \(item.id): valueToleranceRatio must be >= 0")
            }

            for leak in PIISanitizer.auditForResidualPII(item.text) {
                piiLeaks.append("Case \(item.id) text: \(leak)")
            }
            for leak in PIISanitizer.auditForResidualPII(item.campaign.title) {
                piiLeaks.append("Case \(item.id) campaign.title: \(leak)")
            }

            if let dir = fixtureDirectory {
                for relPath in item.imageRelativePaths {
                    let imgURL = resolveImageURL(relativePath: relPath, fixtureDirectory: dir)
                    if !FileManager.default.fileExists(atPath: imgURL.path) {
                        schemaErrors.append("Case \(item.id): missing referenced image '\(relPath)'")
                    } else if auditImages {
                        do {
                            for leak in try ImagePIISanitizer.auditImageForResidualPII(at: imgURL) {
                                piiLeaks.append("Case \(item.id) image '\(relPath)': \(leak)")
                            }
                        } catch {
                            schemaErrors.append("Case \(item.id): failed to audit image '\(relPath)': \(error.localizedDescription)")
                        }
                    }
                }
            }

            unitCounts[item.campaign.progressUnit, default: 0] += 1
            if item.expected.isCompleted {
                completedCases += 1
            } else {
                inProgressCases += 1
            }
            if item.expected.currentValue == nil {
                missingValueCases += 1
            }
        }

        if completedCases == 0 {
            warnings.append("No completed (isCompleted=true) progress cases found")
        }
        if inProgressCases == 0 {
            warnings.append("No in-progress (isCompleted=false) progress cases found")
        }
        if missingValueCases == 0 {
            warnings.append("No missing/unparseable currentValue=nil control cases found")
        }

        return ProgressFixtureValidationSummary(
            totalCases: cases.count,
            completedCases: completedCases,
            inProgressCases: inProgressCases,
            missingValueCases: missingValueCases,
            unitCounts: unitCounts,
            duplicateIDs: duplicateIDs,
            piiLeaks: piiLeaks,
            schemaErrors: schemaErrors,
            warnings: warnings
        )
    }
}

// MARK: - Scoring & Self-Checks

extension EvalScorer {
    // MARK: Gray-Zone Scoring

    public static func scoreGrayZone(
        cases: [GrayZoneEvalCase],
        predictions: [GrayZoneEvalPrediction],
        backend: String = "unknown"
    ) -> GrayZoneMetricsReport {
        var predMap: [String: GrayZoneEvalPrediction] = [:]
        var duplicateIDs = Set<String>()
        for pred in predictions {
            if predMap[pred.caseID] != nil {
                duplicateIDs.insert(pred.caseID)
            }
            predMap[pred.caseID] = pred
        }

        var evaluatedCases = 0
        var infraErrorCount = 0
        var tp = 0
        var fp = 0
        var tn = 0
        var fn = 0
        var latencies: [Double] = []
        var diagnostics: [GrayZoneCaseDiagnostic] = []
        diagnostics.reserveCapacity(cases.count)

        for evalCase in cases {
            guard let pred = predMap[evalCase.id] else {
                infraErrorCount += 1
                diagnostics.append(GrayZoneCaseDiagnostic(
                    caseID: evalCase.id,
                    passed: false,
                    expectedSameOffer: evalCase.expectedSameOffer,
                    predictedSameOffer: false,
                    isInfraError: true,
                    reasons: ["Missing prediction"],
                    latencyMs: 0
                ))
                continue
            }

            evaluatedCases += 1
            var reasons: [String] = []
            if duplicateIDs.contains(evalCase.id) {
                reasons.append("Duplicate prediction recorded for caseID '\(evalCase.id)'")
            }

            if pred.isInfraError {
                infraErrorCount += 1
                reasons.append("Infra/runtime error: \(pred.errorMessage ?? "unknown")")
                diagnostics.append(GrayZoneCaseDiagnostic(
                    caseID: evalCase.id,
                    passed: false,
                    expectedSameOffer: evalCase.expectedSameOffer,
                    predictedSameOffer: pred.predictedSameOffer,
                    isInfraError: true,
                    reasons: reasons,
                    latencyMs: pred.latencyMs
                ))
                continue
            }

            latencies.append(pred.latencyMs)
            switch (evalCase.expectedSameOffer, pred.predictedSameOffer) {
            case (true, true):
                tp += 1
            case (false, true):
                fp += 1
                reasons.append("False merge (FP): expected distinct offers, predicted same offer")
            case (false, false):
                tn += 1
            case (true, false):
                fn += 1
                reasons.append("Missed merge (FN): expected same offer, predicted distinct offers")
            }

            diagnostics.append(GrayZoneCaseDiagnostic(
                caseID: evalCase.id,
                passed: reasons.isEmpty,
                expectedSameOffer: evalCase.expectedSameOffer,
                predictedSameOffer: pred.predictedSameOffer,
                isInfraError: false,
                reasons: reasons,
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
        let falseMergeRate: Double = (tn + fp) > 0
            ? Double(fp) / Double(tn + fp)
            : 0.0

        let avgMs = latencies.isEmpty ? 0.0 : latencies.reduce(0.0, +) / Double(latencies.count)
        let p50Ms = phase2Percentile(latencies, p: 0.50)
        let p95Ms = phase2Percentile(latencies, p: 0.95)
        let infraRate = cases.isEmpty ? 0.0 : Double(infraErrorCount) / Double(cases.count)

        return GrayZoneMetricsReport(
            backend: backend,
            generatedAt: Date(),
            totalCases: cases.count,
            evaluatedCases: evaluatedCases,
            infraErrorCount: infraErrorCount,
            infraErrorRate: infraRate,
            truePositives: tp,
            falsePositives: fp,
            trueNegatives: tn,
            falseNegatives: fn,
            precision: precision,
            recall: recall,
            f1: f1,
            falseMergeRate: falseMergeRate,
            avgLatencyMs: avgMs,
            p50LatencyMs: p50Ms,
            p95LatencyMs: p95Ms,
            diagnostics: diagnostics
        )
    }

    public static func makeGrayZoneOraclePrediction(for evalCase: GrayZoneEvalCase) -> GrayZoneEvalPrediction {
        GrayZoneEvalPrediction(
            caseID: evalCase.id,
            predictedSameOffer: evalCase.expectedSameOffer,
            latencyMs: 1.0
        )
    }

    public static func runGrayZoneSelfCheck(cases: [GrayZoneEvalCase]) -> EvalSelfCheckResult {
        var issues: [String] = []
        guard !cases.isEmpty else {
            return EvalSelfCheckResult(
                passed: false,
                oraclePassed: false,
                nullBaselineRejected: false,
                issues: ["Empty gray_zone fixture set"]
            )
        }

        let oraclePreds = cases.map { makeGrayZoneOraclePrediction(for: $0) }
        let oracleReport = scoreGrayZone(cases: cases, predictions: oraclePreds, backend: "oracle")

        var oracleOK = true
        if oracleReport.infraErrorCount != 0 {
            oracleOK = false
            issues.append("Gray-zone Oracle produced \(oracleReport.infraErrorCount) infra errors")
        }
        if oracleReport.precision < 0.999999 || oracleReport.recall < 0.999999 || oracleReport.falseMergeRate > 1e-9 {
            oracleOK = false
            issues.append("Gray-zone Oracle metrics imperfect: P=\(oracleReport.precision), R=\(oracleReport.recall), FMR=\(oracleReport.falseMergeRate)")
        }
        for d in oracleReport.diagnostics where !d.passed {
            oracleOK = false
            issues.append("Gray-zone Oracle failed on \(d.caseID): \(d.reasons.joined(separator: "; "))")
        }

        // Reject all-false (null) baseline when positive cases exist
        let nullPreds = cases.map { GrayZoneEvalPrediction(caseID: $0.id, predictedSameOffer: false, latencyMs: 1.0) }
        let nullReport = scoreGrayZone(cases: cases, predictions: nullPreds, backend: "null")
        let nullDiff = RegressionDiffer.diffGrayZone(baseline: oracleReport, candidate: nullReport)

        var nullRejected = true
        if cases.contains(where: \.expectedSameOffer) {
            if nullReport.recall != 0.0 || nullDiff.passed {
                nullRejected = false
                issues.append("RegressionDiffer.diffGrayZone failed to reject all-false Null baseline")
            }
        }
        // Also verify all-true baseline is rejected when negative cases exist
        if cases.contains(where: { !$0.expectedSameOffer }) {
            let allTruePreds = cases.map { GrayZoneEvalPrediction(caseID: $0.id, predictedSameOffer: true, latencyMs: 1.0) }
            let allTrueReport = scoreGrayZone(cases: cases, predictions: allTruePreds, backend: "all_true")
            let allTrueDiff = RegressionDiffer.diffGrayZone(baseline: oracleReport, candidate: allTrueReport)
            if allTrueReport.falseMergeRate < 0.999999 || allTrueDiff.passed {
                nullRejected = false
                issues.append("RegressionDiffer.diffGrayZone failed to reject all-true baseline")
            }
        }

        return EvalSelfCheckResult(
            passed: oracleOK && nullRejected,
            oraclePassed: oracleOK,
            nullBaselineRejected: nullRejected,
            issues: issues
        )
    }

    // MARK: Progress Scoring

    public static func scoreProgress(
        cases: [ProgressEvalCase],
        predictions: [ProgressEvalPrediction],
        backend: String = "unknown",
        defaultValueToleranceRatio: Double = 0.0
    ) -> ProgressMetricsReport {
        var predMap: [String: ProgressEvalPrediction] = [:]
        var duplicateIDs = Set<String>()
        for pred in predictions {
            if predMap[pred.caseID] != nil {
                duplicateIDs.insert(pred.caseID)
            }
            predMap[pred.caseID] = pred
        }

        var evaluatedCases = 0
        var infraErrorCount = 0
        var nonInfraCases = 0

        var currentMatched = 0
        var currentTotal = 0
        var targetMatched = 0
        var targetTotal = 0
        var completionMatched = 0
        var exactAllMatched = 0

        var latencies: [Double] = []
        var diagnostics: [ProgressCaseDiagnostic] = []
        diagnostics.reserveCapacity(cases.count)

        for evalCase in cases {
            let exp = evalCase.expected
            guard let pred = predMap[evalCase.id] else {
                infraErrorCount += 1
                diagnostics.append(ProgressCaseDiagnostic(
                    caseID: evalCase.id,
                    passed: false,
                    expectedCurrentValue: exp.currentValue,
                    predictedCurrentValue: nil,
                    expectedTargetValue: exp.targetValue,
                    predictedTargetValue: nil,
                    expectedIsCompleted: exp.isCompleted,
                    predictedIsCompleted: false,
                    isInfraError: true,
                    reasons: ["Missing prediction"],
                    latencyMs: 0
                ))
                continue
            }

            evaluatedCases += 1
            var reasons: [String] = []
            if duplicateIDs.contains(evalCase.id) {
                reasons.append("Duplicate prediction recorded for caseID '\(evalCase.id)'")
            }

            if pred.isInfraError {
                infraErrorCount += 1
                reasons.append("Infra/runtime error: \(pred.errorMessage ?? "unknown")")
                diagnostics.append(ProgressCaseDiagnostic(
                    caseID: evalCase.id,
                    passed: false,
                    expectedCurrentValue: exp.currentValue,
                    predictedCurrentValue: pred.currentValue,
                    expectedTargetValue: exp.targetValue,
                    predictedTargetValue: pred.targetValue,
                    expectedIsCompleted: exp.isCompleted,
                    predictedIsCompleted: pred.isCompleted,
                    isInfraError: true,
                    reasons: reasons,
                    latencyMs: pred.latencyMs
                ))
                continue
            }

            nonInfraCases += 1
            latencies.append(pred.latencyMs)

            let tolRatio = max(0.0, exp.valueToleranceRatio ?? defaultValueToleranceRatio)

            // 1. Current value (always scored so hallucinated numbers on unparseable snippets are penalized)
            currentTotal += 1
            if let expectedCur = exp.currentValue {
                if let predictedCur = pred.currentValue {
                    let allowed = max(1e-6, abs(expectedCur) * tolRatio)
                    if abs(predictedCur - expectedCur) <= allowed {
                        currentMatched += 1
                    } else {
                        reasons.append("currentValue mismatch: expected \(expectedCur), got \(predictedCur)")
                    }
                } else {
                    reasons.append("currentValue missing: expected \(expectedCur), got nil")
                }
            } else {
                if pred.currentValue == nil {
                    currentMatched += 1
                } else {
                    reasons.append("currentValue hallucinated: expected nil, got \(pred.currentValue!)")
                }
            }

            // 2. Target value (scored whenever the fixture specifies an explicit expected targetValue)
            if let expectedTarget = exp.targetValue {
                targetTotal += 1
                if let predictedTarget = pred.targetValue {
                    let allowed = max(1e-6, abs(expectedTarget) * tolRatio)
                    if abs(predictedTarget - expectedTarget) <= allowed {
                        targetMatched += 1
                    } else {
                        reasons.append("targetValue mismatch: expected \(expectedTarget), got \(predictedTarget)")
                    }
                } else {
                    reasons.append("targetValue missing: expected \(expectedTarget), got nil")
                }
            }

            // 3. Completion boolean
            if pred.isCompleted == exp.isCompleted {
                completionMatched += 1
            } else {
                reasons.append("isCompleted mismatch: expected \(exp.isCompleted), got \(pred.isCompleted)")
            }

            let passed = reasons.isEmpty
            if passed {
                exactAllMatched += 1
            }

            diagnostics.append(ProgressCaseDiagnostic(
                caseID: evalCase.id,
                passed: passed,
                expectedCurrentValue: exp.currentValue,
                predictedCurrentValue: pred.currentValue,
                expectedTargetValue: exp.targetValue,
                predictedTargetValue: pred.targetValue,
                expectedIsCompleted: exp.isCompleted,
                predictedIsCompleted: pred.isCompleted,
                isInfraError: false,
                reasons: reasons,
                latencyMs: pred.latencyMs
            ))
        }

        let currentAcc: Double? = currentTotal > 0 ? Double(currentMatched) / Double(currentTotal) : nil
        let targetAcc: Double? = targetTotal > 0 ? Double(targetMatched) / Double(targetTotal) : nil
        let completionAcc: Double = nonInfraCases > 0 ? Double(completionMatched) / Double(nonInfraCases) : 0.0
        let exactRate: Double = nonInfraCases > 0 ? Double(exactAllMatched) / Double(nonInfraCases) : 0.0

        let avgMs = latencies.isEmpty ? 0.0 : latencies.reduce(0.0, +) / Double(latencies.count)
        let p50Ms = phase2Percentile(latencies, p: 0.50)
        let p95Ms = phase2Percentile(latencies, p: 0.95)
        let infraRate = cases.isEmpty ? 0.0 : Double(infraErrorCount) / Double(cases.count)

        return ProgressMetricsReport(
            backend: backend,
            generatedAt: Date(),
            totalCases: cases.count,
            evaluatedCases: evaluatedCases,
            infraErrorCount: infraErrorCount,
            infraErrorRate: infraRate,
            currentValueAccuracy: currentAcc,
            targetValueAccuracy: targetAcc,
            completionAccuracy: completionAcc,
            exactAllFieldsRate: exactRate,
            avgLatencyMs: avgMs,
            p50LatencyMs: p50Ms,
            p95LatencyMs: p95Ms,
            diagnostics: diagnostics
        )
    }

    public static func makeProgressOraclePrediction(for evalCase: ProgressEvalCase) -> ProgressEvalPrediction {
        ProgressEvalPrediction(
            caseID: evalCase.id,
            currentValue: evalCase.expected.currentValue,
            targetValue: evalCase.expected.targetValue,
            isCompleted: evalCase.expected.isCompleted,
            summaryNote: "oracle",
            latencyMs: 1.0
        )
    }

    public static func runProgressSelfCheck(cases: [ProgressEvalCase]) -> EvalSelfCheckResult {
        var issues: [String] = []
        guard !cases.isEmpty else {
            return EvalSelfCheckResult(
                passed: false,
                oraclePassed: false,
                nullBaselineRejected: false,
                issues: ["Empty progress fixture set"]
            )
        }

        let oraclePreds = cases.map { makeProgressOraclePrediction(for: $0) }
        let oracleReport = scoreProgress(cases: cases, predictions: oraclePreds, backend: "oracle")

        var oracleOK = true
        if oracleReport.infraErrorCount != 0 {
            oracleOK = false
            issues.append("Progress Oracle produced \(oracleReport.infraErrorCount) infra errors")
        }
        if oracleReport.exactAllFieldsRate < 0.999999 || oracleReport.completionAccuracy < 0.999999 {
            oracleOK = false
            issues.append("Progress Oracle failed: exact=\(oracleReport.exactAllFieldsRate), completion=\(oracleReport.completionAccuracy)")
        }
        for d in oracleReport.diagnostics where !d.passed {
            oracleOK = false
            issues.append("Progress Oracle failed on \(d.caseID): \(d.reasons.joined(separator: "; "))")
        }

        let nullPreds = cases.map {
            ProgressEvalPrediction(
                caseID: $0.id,
                currentValue: nil,
                targetValue: nil,
                isCompleted: false,
                summaryNote: "",
                latencyMs: 1.0
            )
        }
        let nullReport = scoreProgress(cases: cases, predictions: nullPreds, backend: "null")
        let nullDiff = RegressionDiffer.diffProgress(baseline: oracleReport, candidate: nullReport)

        var nullRejected = true
        let hasNonTrivial = cases.contains { $0.expected.currentValue != nil || $0.expected.targetValue != nil || $0.expected.isCompleted }
        if hasNonTrivial && nullDiff.passed {
            nullRejected = false
            issues.append("RegressionDiffer.diffProgress failed to reject Null baseline")
        }

        return EvalSelfCheckResult(
            passed: oracleOK && nullRejected,
            oraclePassed: oracleOK,
            nullBaselineRejected: nullRejected,
            issues: issues
        )
    }

    private static func phase2Percentile(_ values: [Double], p: Double) -> Double {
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

// MARK: - Regression Diffing

extension RegressionDiffer {
    /// Compares a candidate `GrayZoneMetricsReport` against a baseline and enforces gray-zone dedup gates.
    public static func diffGrayZone(
        baseline: GrayZoneMetricsReport,
        candidate: GrayZoneMetricsReport,
        thresholds: GrayZoneGateThresholds = .default
    ) -> RegressionDiffResult {
        var deltas: [MetricDelta] = []
        var failures: [String] = []

        func checkHigh(_ name: String, _ base: Double?, _ cand: Double?, floor: Double, maxDrop: Double) {
            if base == nil && cand == nil { return }
            guard let candVal = cand else {
                let reason = "metric unavailable"
                deltas.append(MetricDelta(metricName: name, baselineValue: base, candidateValue: nil, delta: nil, passed: false, failureReason: reason))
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
            let reason = reasons.isEmpty ? nil : reasons.joined(separator: "; ")
            deltas.append(MetricDelta(metricName: name, baselineValue: base, candidateValue: candVal, delta: delta, passed: reason == nil, failureReason: reason))
            if let reason { failures.append("\(name): \(reason)") }
        }

        func checkLow(_ name: String, _ base: Double?, _ cand: Double?, ceiling: Double, maxIncrease: Double) {
            if base == nil && cand == nil { return }
            guard let candVal = cand else { return }
            let delta = base.map { candVal - $0 }
            var reasons: [String] = []
            if candVal > ceiling + 1e-9 {
                reasons.append(String(format: "above absolute ceiling (%.4f > %.4f)", candVal, ceiling))
            }
            if let d = delta, d > maxIncrease + 1e-9 {
                reasons.append(String(format: "increased beyond budget (+%.4f > +%.4f)", d, maxIncrease))
            }
            let reason = reasons.isEmpty ? nil : reasons.joined(separator: "; ")
            deltas.append(MetricDelta(metricName: name, baselineValue: base, candidateValue: candVal, delta: delta, passed: reason == nil, failureReason: reason))
            if let reason { failures.append("\(name): \(reason)") }
        }

        checkLow("infraErrorRate", baseline.infraErrorRate, candidate.infraErrorRate, ceiling: thresholds.maxInfraErrorRate, maxIncrease: 0.0)
        checkHigh("precision", baseline.precision, candidate.precision, floor: thresholds.minPrecision, maxDrop: thresholds.maxAbsoluteAccuracyDrop)
        checkHigh("recall", baseline.recall, candidate.recall, floor: thresholds.minRecall, maxDrop: thresholds.maxAbsoluteAccuracyDrop)
        checkHigh("f1", baseline.f1, candidate.f1, floor: 0.0, maxDrop: thresholds.maxAbsoluteAccuracyDrop)
        checkLow("falseMergeRate", baseline.falseMergeRate, candidate.falseMergeRate, ceiling: thresholds.maxFalseMergeRate, maxIncrease: thresholds.maxFalseMergeIncrease)

        let latDelta = candidate.p95LatencyMs - baseline.p95LatencyMs
        var latReason: String? = nil
        if baseline.p95LatencyMs > 0 && candidate.p95LatencyMs > 0 {
            let ratio = latDelta / baseline.p95LatencyMs
            if ratio > thresholds.maxLatencyIncreaseRatio + 1e-9 {
                latReason = String(format: "p95 latency regressed by +%.1f%% (limit +%.1f%%)", ratio * 100, thresholds.maxLatencyIncreaseRatio * 100)
            }
        }
        deltas.append(MetricDelta(metricName: "p95LatencyMs", baselineValue: baseline.p95LatencyMs, candidateValue: candidate.p95LatencyMs, delta: latDelta, passed: latReason == nil, failureReason: latReason))
        if let latReason { failures.append("p95LatencyMs: \(latReason)") }

        var basePassed: [String: Bool] = [:]
        for d in baseline.diagnostics { basePassed[d.caseID] = d.passed }
        var candPassed: [String: Bool] = [:]
        for d in candidate.diagnostics { candPassed[d.caseID] = d.passed }

        var regressed: [String] = []
        var fixed: [String] = []
        for (id, cp) in candPassed {
            guard let bp = basePassed[id] else { continue }
            if bp && !cp { regressed.append(id) }
            else if !bp && cp { fixed.append(id) }
        }
        regressed.sort()
        fixed.sort()

        return RegressionDiffResult(
            passed: failures.isEmpty,
            deltas: deltas,
            failures: failures,
            regressedCaseIDs: regressed,
            fixedCaseIDs: fixed
        )
    }

    /// Compares a candidate `ProgressMetricsReport` against a baseline and enforces progress parsing gates.
    public static func diffProgress(
        baseline: ProgressMetricsReport,
        candidate: ProgressMetricsReport,
        thresholds: ProgressGateThresholds = .default
    ) -> RegressionDiffResult {
        var deltas: [MetricDelta] = []
        var failures: [String] = []

        func checkHigh(_ name: String, _ base: Double?, _ cand: Double?, floor: Double, maxDrop: Double) {
            if base == nil && cand == nil { return }
            guard let candVal = cand else {
                let reason = "metric unavailable"
                deltas.append(MetricDelta(metricName: name, baselineValue: base, candidateValue: nil, delta: nil, passed: false, failureReason: reason))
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
            let reason = reasons.isEmpty ? nil : reasons.joined(separator: "; ")
            deltas.append(MetricDelta(metricName: name, baselineValue: base, candidateValue: candVal, delta: delta, passed: reason == nil, failureReason: reason))
            if let reason { failures.append("\(name): \(reason)") }
        }

        func checkLow(_ name: String, _ base: Double?, _ cand: Double?, ceiling: Double, maxIncrease: Double) {
            if base == nil && cand == nil { return }
            guard let candVal = cand else { return }
            let delta = base.map { candVal - $0 }
            var reasons: [String] = []
            if candVal > ceiling + 1e-9 {
                reasons.append(String(format: "above absolute ceiling (%.4f > %.4f)", candVal, ceiling))
            }
            if let d = delta, d > maxIncrease + 1e-9 {
                reasons.append(String(format: "increased beyond budget (+%.4f > +%.4f)", d, maxIncrease))
            }
            let reason = reasons.isEmpty ? nil : reasons.joined(separator: "; ")
            deltas.append(MetricDelta(metricName: name, baselineValue: base, candidateValue: candVal, delta: delta, passed: reason == nil, failureReason: reason))
            if let reason { failures.append("\(name): \(reason)") }
        }

        checkLow("infraErrorRate", baseline.infraErrorRate, candidate.infraErrorRate, ceiling: thresholds.maxInfraErrorRate, maxIncrease: 0.0)
        checkHigh("currentValueAccuracy", baseline.currentValueAccuracy, candidate.currentValueAccuracy, floor: thresholds.minCurrentValueAccuracy, maxDrop: thresholds.maxAbsoluteAccuracyDrop)
        checkHigh("targetValueAccuracy", baseline.targetValueAccuracy, candidate.targetValueAccuracy, floor: thresholds.minTargetValueAccuracy, maxDrop: thresholds.maxAbsoluteAccuracyDrop)
        checkHigh("completionAccuracy", baseline.completionAccuracy, candidate.completionAccuracy, floor: thresholds.minCompletionAccuracy, maxDrop: thresholds.maxAbsoluteAccuracyDrop)
        checkHigh("exactAllFieldsRate", baseline.exactAllFieldsRate, candidate.exactAllFieldsRate, floor: thresholds.minExactAllFieldsRate, maxDrop: thresholds.maxAbsoluteAccuracyDrop)

        let latDelta = candidate.p95LatencyMs - baseline.p95LatencyMs
        var latReason: String? = nil
        if baseline.p95LatencyMs > 0 && candidate.p95LatencyMs > 0 {
            let ratio = latDelta / baseline.p95LatencyMs
            if ratio > thresholds.maxLatencyIncreaseRatio + 1e-9 {
                latReason = String(format: "p95 latency regressed by +%.1f%% (limit +%.1f%%)", ratio * 100, thresholds.maxLatencyIncreaseRatio * 100)
            }
        }
        deltas.append(MetricDelta(metricName: "p95LatencyMs", baselineValue: baseline.p95LatencyMs, candidateValue: candidate.p95LatencyMs, delta: latDelta, passed: latReason == nil, failureReason: latReason))
        if let latReason { failures.append("p95LatencyMs: \(latReason)") }

        var basePassed: [String: Bool] = [:]
        for d in baseline.diagnostics { basePassed[d.caseID] = d.passed }
        var candPassed: [String: Bool] = [:]
        for d in candidate.diagnostics { candPassed[d.caseID] = d.passed }

        var regressed: [String] = []
        var fixed: [String] = []
        for (id, cp) in candPassed {
            guard let bp = basePassed[id] else { continue }
            if bp && !cp { regressed.append(id) }
            else if !bp && cp { fixed.append(id) }
        }
        regressed.sort()
        fixed.sort()

        return RegressionDiffResult(
            passed: failures.isEmpty,
            deltas: deltas,
            failures: failures,
            regressedCaseIDs: regressed,
            fixedCaseIDs: fixed
        )
    }
}
