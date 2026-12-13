import DealRadarCore
import Foundation
#if os(macOS)
import IOKit.pwr_mgt
#endif

// MARK: - Declarative Model Registry & Suite Targets

/// Single model backend configuration declared in `EvalFixtures/models.json`.
/// Secrets are never stored here; cloud profiles optionally name an environment variable via `apiKeyEnvVar`.
public struct EvalModelProfile: Codable, Equatable, Sendable {
    public let id: String
    public let displayName: String
    public let backend: AIEngineMode
    public let provider: CloudAPIProvider?
    public let baseURL: String?
    public let model: String?
    public let reasoningEffort: String?
    public let thinkingBudget: Int?
    public let concurrency: Int
    public let baselinePrefix: String?
    public let apiKeyEnvVar: String?

    public init(
        id: String,
        displayName: String? = nil,
        backend: AIEngineMode,
        provider: CloudAPIProvider? = nil,
        baseURL: String? = nil,
        model: String? = nil,
        reasoningEffort: String? = nil,
        thinkingBudget: Int? = nil,
        concurrency: Int = 1,
        baselinePrefix: String? = nil,
        apiKeyEnvVar: String? = nil
    ) {
        self.id = id
        self.displayName = displayName ?? id
        self.backend = backend
        self.provider = provider
        self.baseURL = baseURL
        self.model = model
        self.reasoningEffort = reasoningEffort
        self.thinkingBudget = thinkingBudget
        self.concurrency = max(1, concurrency)
        self.baselinePrefix = baselinePrefix
        self.apiKeyEnvVar = apiKeyEnvVar
    }

    enum CodingKeys: String, CodingKey {
        case id, displayName, backend, provider, baseURL, model
        case reasoningEffort, thinkingBudget, concurrency, baselinePrefix, apiKeyEnvVar
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        displayName = try c.decodeIfPresent(String.self, forKey: .displayName) ?? id
        backend = try c.decode(AIEngineMode.self, forKey: .backend)
        provider = try c.decodeIfPresent(CloudAPIProvider.self, forKey: .provider)
        baseURL = try c.decodeIfPresent(String.self, forKey: .baseURL)
        model = try c.decodeIfPresent(String.self, forKey: .model)
        reasoningEffort = try c.decodeIfPresent(String.self, forKey: .reasoningEffort)
        thinkingBudget = try c.decodeIfPresent(Int.self, forKey: .thinkingBudget)
        concurrency = max(1, try c.decodeIfPresent(Int.self, forKey: .concurrency) ?? 1)
        baselinePrefix = try c.decodeIfPresent(String.self, forKey: .baselinePrefix)
        apiKeyEnvVar = try c.decodeIfPresent(String.self, forKey: .apiKeyEnvVar)
    }
}

/// Top-level `EvalFixtures/models.json` registry file.
public struct EvalBenchConfig: Codable, Equatable, Sendable {
    public let schemaVersion: Int
    public let fixturesDir: String
    public let baselinesDir: String
    public let profiles: [EvalModelProfile]

    public init(
        schemaVersion: Int = 1,
        fixturesDir: String = "EvalFixtures",
        baselinesDir: String = "EvalFixtures/baselines",
        profiles: [EvalModelProfile]
    ) {
        self.schemaVersion = schemaVersion
        self.fixturesDir = fixturesDir
        self.baselinesDir = baselinesDir
        self.profiles = profiles
    }

    public static func load(from url: URL) throws -> EvalBenchConfig {
        let data = try Data(contentsOf: url)
        return try JSONDecoder().decode(EvalBenchConfig.self, from: data)
    }
}

/// Canonical evaluation suite targets runnable by `DealRadarEval bench` and grouped by `DealRadarEval compare`.
public enum EvalSuiteTarget: String, Codable, CaseIterable, Hashable, Sendable {
    case holdoutTriage = "holdout_v1_triage"
    case holdoutExtraction = "holdout_v1_extraction"
    case goldenTriage = "golden_v1_triage"
    case goldenExtraction = "golden_v1_extraction"
    case multiOffer = "multi_offer_v1"
    case grayZone = "gray_zone_v1"
    case progress = "progress_v1"
    case stateMachine = "state_machine_v1"

    public var fixtureFilename: String {
        switch self {
        case .holdoutTriage, .holdoutExtraction: return "holdout_v1.jsonl"
        case .goldenTriage, .goldenExtraction: return "golden_v1.jsonl"
        case .multiOffer: return "multi_offer_v1.jsonl"
        case .grayZone: return "gray_zone_v1.jsonl"
        case .progress: return "progress_v1.jsonl"
        case .stateMachine: return "state_machine_v1.jsonl"
        }
    }

    public var cliSuiteArgument: String {
        switch self {
        case .holdoutTriage, .goldenTriage: return "triage"
        case .holdoutExtraction, .goldenExtraction: return "extraction"
        case .multiOffer: return "multi_offer"
        case .grayZone: return "gray_zone"
        case .progress: return "progress"
        case .stateMachine: return "state_machine"
        }
    }

    public var supportsRawRecording: Bool {
        self == .holdoutExtraction || self == .goldenExtraction
    }

    public var shortLabel: String {
        switch self {
        case .holdoutTriage: return "holdout/triage"
        case .holdoutExtraction: return "holdout/extract"
        case .goldenTriage: return "golden/triage"
        case .goldenExtraction: return "golden/extract"
        case .multiOffer: return "multi_offer"
        case .grayZone: return "gray_zone"
        case .progress: return "progress"
        case .stateMachine: return "state_machine"
        }
    }

    /// Resolves comma-separated suite tokens and group aliases (`all`, `fast`, `extraction`, `triage`).
    public static func resolve(_ spec: String) throws -> [EvalSuiteTarget] {
        let tokens = spec
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
        guard !tokens.isEmpty else { return Self.allCases }

        var resolved: [EvalSuiteTarget] = []
        var seen = Set<EvalSuiteTarget>()
        func add(_ target: EvalSuiteTarget) {
            if seen.insert(target).inserted {
                resolved.append(target)
            }
        }

        for token in tokens {
            switch token {
            case "all":
                Self.allCases.forEach(add)
            case "fast":
                [.holdoutTriage, .holdoutExtraction, .multiOffer, .grayZone, .progress].forEach(add)
            case "extraction":
                [.holdoutExtraction, .goldenExtraction].forEach(add)
            case "triage":
                [.holdoutTriage, .goldenTriage].forEach(add)
            case "holdout":
                [.holdoutTriage, .holdoutExtraction].forEach(add)
            case "golden":
                [.goldenTriage, .goldenExtraction].forEach(add)
            case "holdout_triage", "holdout_v1_triage":
                add(.holdoutTriage)
            case "holdout_extraction", "holdout_v1_extraction":
                add(.holdoutExtraction)
            case "golden_triage", "golden_v1_triage":
                add(.goldenTriage)
            case "golden_extraction", "golden_v1_extraction":
                add(.goldenExtraction)
            case "multi_offer", "multi_offer_v1":
                add(.multiOffer)
            case "gray_zone", "gray_zone_v1":
                add(.grayZone)
            case "progress", "progress_v1":
                add(.progress)
            case "state_machine", "state_machine_v1":
                add(.stateMachine)
            default:
                throw NSError(domain: "DealRadarEval.Bench", code: 400, userInfo: [
                    NSLocalizedDescriptionKey: "Unknown suite token '\(token)'. Expected all, fast, extraction, triage, holdout, golden, or specific suite names."
                ])
            }
        }
        return resolved
    }
}

// MARK: - macOS Idle Sleep Prevention Assertion

/// RAII wrapper holding a macOS `PreventUserIdleSystemSleep` power assertion during long benchmark runs
/// so local Apple AI / oMLX inference never stalls for tens of minutes when the screen locks.
public final class EvalSleepAssertion: @unchecked Sendable {
    #if os(macOS)
    private var assertionID: IOPMAssertionID = 0
    private var isActive = false
    #endif

    public init(reason: String = "DealRadarEval benchmark matrix in progress") {
        #if os(macOS)
        let status = IOPMAssertionCreateWithName(
            kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            reason as CFString,
            &assertionID
        )
        isActive = (status == kIOReturnSuccess)
        #endif
    }

    public func release() {
        #if os(macOS)
        guard isActive else { return }
        IOPMAssertionRelease(assertionID)
        isActive = false
        #endif
    }

    deinit {
        release()
    }
}

// MARK: - Cross-Model Comparison Engine (`DealRadarEval compare`)

public struct ModelSuiteScoreRow: Codable, Equatable, Sendable {
    public let suiteKey: String
    public let reportType: String
    public let backend: String
    public let sourceFile: String
    public let totalCases: Int
    public let passedCases: Int
    public let infraErrorCount: Int
    public let primaryScoreName: String
    public let primaryScore: Double
    public let secondaryMetricSummary: String
    public let avgLatencyMs: Double
    public let p95LatencyMs: Double
    /// Per-case pass/fail status (`nil` failure reason = passed, non-nil = failed with reason).
    public let caseFailures: [String: String]
    public let casePassSet: Set<String>
}

public struct CaseDisagreement: Codable, Equatable, Sendable {
    public let suiteKey: String
    public let caseID: String
    public let passedModels: [String]
    public let failedModels: [String: String]
}

public struct SuiteComparisonSection: Codable, Equatable, Sendable {
    public let suiteKey: String
    public let reportType: String
    public let rows: [ModelSuiteScoreRow]
    public let disagreements: [CaseDisagreement]
}

public struct EvalComparisonReport: Codable, Equatable, Sendable {
    public let generatedAt: Date
    public let models: [String]
    public let suites: [SuiteComparisonSection]

    public init(
        generatedAt: Date = Date(),
        models: [String],
        suites: [SuiteComparisonSection]
    ) {
        self.generatedAt = generatedAt
        self.models = models
        self.suites = suites
    }
}

public enum EvalComparisonFormat: String, Sendable {
    case markdown
    case text
    case json
}

/// Pure, deterministic cross-model leaderboard and disagreement matrix builder.
public enum EvalComparisonEngine {

    /// Expands a list of file and/or directory URLs into sorted report `.json` URLs (ignoring raw recordings,
    /// ablation reports, and bench summaries).
    public static func discoverReportURLs(from inputs: [URL]) throws -> [URL] {
        let fm = FileManager.default
        var results: [URL] = []
        for url in inputs {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else {
                throw NSError(domain: "DealRadarEval.Compare", code: 404, userInfo: [
                    NSLocalizedDescriptionKey: "Path does not exist: \(url.path)"
                ])
            }
            if isDir.boolValue {
                let contents = try fm.contentsOfDirectory(
                    at: url,
                    includingPropertiesForKeys: nil,
                    options: [.skipsHiddenFiles]
                )
                for file in contents where file.pathExtension.lowercased() == "json" {
                    let name = file.lastPathComponent.lowercased()
                    if name.hasSuffix("_raw.json") || name.contains("ablation") || name == "bench_summary.json" || name == "models.json" {
                        continue
                    }
                    results.append(file)
                }
            } else if url.pathExtension.lowercased() == "json" {
                results.append(url)
            }
        }
        return results.sorted { $0.path < $1.path }
    }

    /// Infers canonical suite key (e.g. `holdout_v1_extraction`, `golden_v1_triage`, `multi_offer_v1`)
    /// from filename conventions + reportType + case count.
    public static func inferSuiteKey(filename: String, reportType: String, totalCases: Int) -> String {
        let lower = filename.lowercased()
        switch reportType {
        case "triage":
            if lower.contains("holdout") { return EvalSuiteTarget.holdoutTriage.rawValue }
            if lower.contains("golden") { return EvalSuiteTarget.goldenTriage.rawValue }
            return totalCases <= 45 ? EvalSuiteTarget.holdoutTriage.rawValue : EvalSuiteTarget.goldenTriage.rawValue
        case "extraction":
            if lower.contains("holdout") { return EvalSuiteTarget.holdoutExtraction.rawValue }
            if lower.contains("golden") { return EvalSuiteTarget.goldenExtraction.rawValue }
            return totalCases <= 45 ? EvalSuiteTarget.holdoutExtraction.rawValue : EvalSuiteTarget.goldenExtraction.rawValue
        case "multi_offer":
            return EvalSuiteTarget.multiOffer.rawValue
        case "gray_zone":
            return EvalSuiteTarget.grayZone.rawValue
        case "progress":
            return EvalSuiteTarget.progress.rawValue
        default:
            return reportType
        }
    }

    public static func loadRow(from url: URL) throws -> ModelSuiteScoreRow? {
        let reportType = try EvalFixtureLoader.detectReportType(at: url)
        let filename = url.lastPathComponent

        switch reportType {
        case "extraction":
            let r = try EvalFixtureLoader.loadReport(from: url)
            let suiteKey = inferSuiteKey(filename: filename, reportType: reportType, totalCases: r.totalCases)
            var failures: [String: String] = [:]
            var passSet = Set<String>()
            for d in r.diagnostics {
                if d.passed {
                    passSet.insert(d.caseID)
                } else {
                    failures[d.caseID] = d.reasons.joined(separator: "; ")
                }
            }
            let actStr = r.actionRecall.map { String(format: "%.2f", $0) } ?? "N/A"
            let expStr = r.expireTimeAccuracy.map { String(format: "%.2f", $0) } ?? "N/A"
            let tgtStr = r.campaignTargetAccuracy.map { String(format: "%.2f", $0) } ?? "N/A"
            return ModelSuiteScoreRow(
                suiteKey: suiteKey,
                reportType: reportType,
                backend: r.backend,
                sourceFile: filename,
                totalCases: r.totalCases,
                passedCases: passSet.count,
                infraErrorCount: r.infraErrorCount,
                primaryScoreName: "F1",
                primaryScore: r.dealF1,
                secondaryMetricSummary: "pass=\(passSet.count)/\(r.totalCases) act=\(actStr) exp=\(expStr) tgt=\(tgtStr)",
                avgLatencyMs: r.avgLatencyMs,
                p95LatencyMs: r.p95LatencyMs,
                caseFailures: failures,
                casePassSet: passSet
            )

        case "triage":
            let r = try EvalFixtureLoader.loadTriageReport(from: url)
            let suiteKey = inferSuiteKey(filename: filename, reportType: reportType, totalCases: r.totalCases)
            var failures: [String: String] = [:]
            for id in r.missedPositiveIDs { failures[id] = "FN (missed positive)" }
            for id in r.falsePositiveIDs { failures[id] = "FP (false positive)" }
            for id in r.infraErrorIDs { failures[id] = "Infra error" }
            let passed = max(0, r.totalCases - failures.count)
            return ModelSuiteScoreRow(
                suiteKey: suiteKey,
                reportType: reportType,
                backend: r.backend,
                sourceFile: filename,
                totalCases: r.totalCases,
                passedCases: passed,
                infraErrorCount: r.infraErrorCount,
                primaryScoreName: "Recall/F1",
                primaryScore: r.triageF1,
                secondaryMetricSummary: String(format: "rec=%.4f prec=%.4f fb=%.2f", r.triageRecall, r.triagePrecision, r.batchFallbackRate),
                avgLatencyMs: r.avgLatencyMs,
                p95LatencyMs: r.p95LatencyMs,
                caseFailures: failures,
                casePassSet: [] // Triage reports record only failure IDs
            )

        case "multi_offer":
            let r = try EvalFixtureLoader.loadMultiOfferReport(from: url)
            let suiteKey = inferSuiteKey(filename: filename, reportType: reportType, totalCases: r.totalCases)
            var failures: [String: String] = [:]
            var passSet = Set<String>()
            for d in r.diagnostics {
                if d.passed {
                    passSet.insert(d.caseID)
                } else {
                    failures[d.caseID] = d.reasons.joined(separator: "; ")
                }
            }
            let actStr = r.actionRecall.map { String(format: "%.2f", $0) } ?? "N/A"
            let pollStr = r.crossOfferPollutionRate.map { String(format: "%.2f", $0) } ?? "N/A"
            return ModelSuiteScoreRow(
                suiteKey: suiteKey,
                reportType: reportType,
                backend: r.backend,
                sourceFile: filename,
                totalCases: r.totalCases,
                passedCases: passSet.count,
                infraErrorCount: r.infraErrorCount,
                primaryScoreName: "OfferF1",
                primaryScore: r.offerF1,
                secondaryMetricSummary: String(format: "exact=%.2f act=%@ poll=%@", r.exactCountMatchRate, actStr, pollStr),
                avgLatencyMs: r.avgLatencyMs,
                p95LatencyMs: r.p95LatencyMs,
                caseFailures: failures,
                casePassSet: passSet
            )

        case "gray_zone":
            let r = try EvalFixtureLoader.loadGrayZoneReport(from: url)
            let suiteKey = inferSuiteKey(filename: filename, reportType: reportType, totalCases: r.totalCases)
            var failures: [String: String] = [:]
            var passSet = Set<String>()
            for d in r.diagnostics {
                if d.passed {
                    passSet.insert(d.caseID)
                } else {
                    failures[d.caseID] = d.reasons.isEmpty ? "mismatch" : d.reasons.joined(separator: "; ")
                }
            }
            return ModelSuiteScoreRow(
                suiteKey: suiteKey,
                reportType: reportType,
                backend: r.backend,
                sourceFile: filename,
                totalCases: r.totalCases,
                passedCases: passSet.count,
                infraErrorCount: r.infraErrorCount,
                primaryScoreName: "F1",
                primaryScore: r.f1,
                secondaryMetricSummary: String(format: "prec=%.2f rec=%.2f fmr=%.2f", r.precision, r.recall, r.falseMergeRate),
                avgLatencyMs: r.avgLatencyMs,
                p95LatencyMs: r.p95LatencyMs,
                caseFailures: failures,
                casePassSet: passSet
            )

        case "progress":
            let r = try EvalFixtureLoader.loadProgressReport(from: url)
            let suiteKey = inferSuiteKey(filename: filename, reportType: reportType, totalCases: r.totalCases)
            var failures: [String: String] = [:]
            var passSet = Set<String>()
            for d in r.diagnostics {
                if d.passed {
                    passSet.insert(d.caseID)
                } else {
                    failures[d.caseID] = d.reasons.joined(separator: "; ")
                }
            }
            let curStr = r.currentValueAccuracy.map { String(format: "%.2f", $0) } ?? "N/A"
            let tgtStr = r.targetValueAccuracy.map { String(format: "%.2f", $0) } ?? "N/A"
            return ModelSuiteScoreRow(
                suiteKey: suiteKey,
                reportType: reportType,
                backend: r.backend,
                sourceFile: filename,
                totalCases: r.totalCases,
                passedCases: passSet.count,
                infraErrorCount: r.infraErrorCount,
                primaryScoreName: "ExactAll",
                primaryScore: r.exactAllFieldsRate,
                secondaryMetricSummary: String(format: "cur=%@ tgt=%@ done=%.2f", curStr, tgtStr, r.completionAccuracy),
                avgLatencyMs: r.avgLatencyMs,
                p95LatencyMs: r.p95LatencyMs,
                caseFailures: failures,
                casePassSet: passSet
            )

        case "state_machine":
            let r = try EvalFixtureLoader.loadStateMachineReport(from: url)
            let suiteKey = EvalSuiteTarget.stateMachine.rawValue
            var failures: [String: String] = [:]
            var passSet = Set<String>()
            for d in r.diagnostics {
                if d.passed {
                    passSet.insert(d.caseID)
                } else {
                    failures[d.caseID] = d.reasons.joined(separator: "; ")
                }
            }
            let tgtStr = r.targetAliasAccuracy.map { String(format: "%.2f", $0) } ?? "N/A"
            return ModelSuiteScoreRow(
                suiteKey: suiteKey,
                reportType: reportType,
                backend: r.backend,
                sourceFile: filename,
                totalCases: r.totalCases,
                passedCases: passSet.count,
                infraErrorCount: r.infraErrorCount,
                primaryScoreName: "Exact",
                primaryScore: r.exactTransitionRate,
                secondaryMetricSummary: String(format: "act=%.2f tgt=%@", r.actionAccuracy, tgtStr),
                avgLatencyMs: r.avgLatencyMs,
                p95LatencyMs: r.p95LatencyMs,
                caseFailures: failures,
                casePassSet: passSet
            )

        default:
            return nil
        }
    }

    /// Aggregates loaded report rows into a structured cross-model comparison report with disagreement matrices.
    public static func buildComparison(rows: [ModelSuiteScoreRow]) -> EvalComparisonReport {
        let suiteOrder = EvalSuiteTarget.allCases.map(\.rawValue)
        let grouped = Dictionary(grouping: rows, by: \.suiteKey)
        let allModels = Array(Set(rows.map(\.backend))).sorted()

        let orderedSuiteKeys = grouped.keys.sorted { lhs, rhs in
            let li = suiteOrder.firstIndex(of: lhs) ?? Int.max
            let ri = suiteOrder.firstIndex(of: rhs) ?? Int.max
            return li != ri ? li < ri : lhs < rhs
        }

        let sections: [SuiteComparisonSection] = orderedSuiteKeys.compactMap { suiteKey in
            guard var suiteRows = grouped[suiteKey], !suiteRows.isEmpty else { return nil }
            // Rank models by primaryScore desc, then passedCases desc, then p95LatencyMs asc.
            suiteRows.sort { a, b in
                if abs(a.primaryScore - b.primaryScore) > 1e-6 { return a.primaryScore > b.primaryScore }
                if a.passedCases != b.passedCases { return a.passedCases > b.passedCases }
                return a.p95LatencyMs < b.p95LatencyMs
            }

            let disagreements = computeDisagreements(suiteKey: suiteKey, rows: suiteRows)
            return SuiteComparisonSection(
                suiteKey: suiteKey,
                reportType: suiteRows[0].reportType,
                rows: suiteRows,
                disagreements: disagreements
            )
        }

        return EvalComparisonReport(models: allModels, suites: sections)
    }

    public static func compare(reportURLs: [URL]) throws -> EvalComparisonReport {
        let rows = try reportURLs.compactMap { try loadRow(from: $0) }
        return buildComparison(rows: rows)
    }

    private static func computeDisagreements(
        suiteKey: String,
        rows: [ModelSuiteScoreRow]
    ) -> [CaseDisagreement] {
        guard rows.count >= 2 else { return [] }

        var allCaseIDs = Set<String>()
        for row in rows {
            allCaseIDs.formUnion(row.caseFailures.keys)
            allCaseIDs.formUnion(row.casePassSet)
        }

        var disagreements: [CaseDisagreement] = []
        for caseID in allCaseIDs.sorted() {
            var passed: [String] = []
            var failed: [String: String] = [:]
            for row in rows {
                if let reason = row.caseFailures[caseID] {
                    failed[row.backend] = reason
                } else if row.casePassSet.contains(caseID) || row.reportType == "triage" {
                    passed.append(row.backend)
                }
            }
            if !passed.isEmpty && !failed.isEmpty {
                disagreements.append(CaseDisagreement(
                    suiteKey: suiteKey,
                    caseID: caseID,
                    passedModels: passed,
                    failedModels: failed
                ))
            }
        }
        return disagreements
    }

    /// Renders a comparison report as Markdown or compact plain text.
    public static func render(
        _ report: EvalComparisonReport,
        format: EvalComparisonFormat,
        includeDisagreements: Bool = true
    ) throws -> String {
        switch format {
        case .json:
            let enc = JSONEncoder()
            enc.outputFormatting = [.prettyPrinted, .sortedKeys]
            enc.dateEncodingStrategy = .iso8601
            let data = try enc.encode(report)
            return String(data: data, encoding: .utf8) ?? "{}"

        case .markdown:
            var out: [String] = []
            out.append("# DealRadar Multi-Model Evaluation Comparison")
            out.append("")

            // 1. Cross-Suite Overview Matrix
            if !report.models.isEmpty && !report.suites.isEmpty {
                out.append("## Overview Matrix (Primary Score / P95 Latency)")
                out.append("")
                let header = "| Suite | " + report.models.joined(separator: " | ") + " |"
                let sep = "| :--- | " + report.models.map { _ in ":---:" }.joined(separator: " | ") + " |"
                out.append(header)
                out.append(sep)
                for section in report.suites {
                    let byModel = Dictionary(uniqueKeysWithValues: section.rows.map { ($0.backend, $0) })
                    let cells = report.models.map { model -> String in
                        guard let row = byModel[model] else { return "—" }
                        let p95Sec = row.p95LatencyMs >= 1000
                            ? String(format: "%.1fs", row.p95LatencyMs / 1000.0)
                            : String(format: "%.0fms", row.p95LatencyMs)
                        return String(format: "%.4f (%d/%d · %@)", row.primaryScore, row.passedCases, row.totalCases, p95Sec)
                    }
                    let label = EvalSuiteTarget(rawValue: section.suiteKey)?.shortLabel ?? section.suiteKey
                    out.append("| `\(label)` | " + cells.joined(separator: " | ") + " |")
                }
                out.append("")
            }

            // 2. Per-Suite Leaderboard & Disagreements
            for section in report.suites {
                let label = EvalSuiteTarget(rawValue: section.suiteKey)?.shortLabel ?? section.suiteKey
                out.append("## Suite: `\(label)`")
                out.append("")
                out.append("| Rank | Model | Primary | Passed | Details | Avg ms | P95 ms |")
                out.append("| :---: | :--- | :---: | :---: | :--- | ---: | ---: |")
                for (idx, row) in section.rows.enumerated() {
                    out.append(String(
                        format: "| %d | %@ | **%.4f** | %d/%d | `%@` | %.0f | %.0f |",
                        idx + 1,
                        row.backend,
                        row.primaryScore,
                        row.passedCases,
                        row.totalCases,
                        row.secondaryMetricSummary,
                        row.avgLatencyMs,
                        row.p95LatencyMs
                    ))
                }
                if includeDisagreements && !section.disagreements.isEmpty {
                    out.append("")
                    out.append("**Disagreement cases (\(section.disagreements.count)):**")
                    for d in section.disagreements {
                        let failDesc = d.failedModels
                            .sorted { $0.key < $1.key }
                            .map { "`\($0.key)`: \($0.value)" }
                            .joined(separator: " ; ")
                        out.append("- `\(d.caseID)` — PASS: \(d.passedModels.joined(separator: ", ")) | FAIL: \(failDesc)")
                    }
                }
                out.append("")
            }
            return out.joined(separator: "\n")

        case .text:
            var out: [String] = []
            out.append("DealRadar Multi-Model Evaluation Comparison")
            out.append(String(repeating: "=", count: 96))
            for section in report.suites {
                let label = EvalSuiteTarget(rawValue: section.suiteKey)?.shortLabel ?? section.suiteKey
                out.append("Suite: \(label) (\(section.rows.count) model(s))")
                for (idx, row) in section.rows.enumerated() {
                    out.append(String(
                        format: "  #%d %-44@ %@=%.4f  pass=%2d/%-2d  p95=%7.0fms  [%@]",
                        idx + 1,
                        row.backend as NSString,
                        row.primaryScoreName as NSString,
                        row.primaryScore,
                        row.passedCases,
                        row.totalCases,
                        row.p95LatencyMs,
                        row.secondaryMetricSummary as NSString
                    ))
                }
                if includeDisagreements && !section.disagreements.isEmpty {
                    out.append("  Disagreements (\(section.disagreements.count)):")
                    for d in section.disagreements {
                        let failModels = d.failedModels.keys.sorted().joined(separator: ", ")
                        out.append("    - \(d.caseID): PASS=[\(d.passedModels.joined(separator: ", "))] FAIL=[\(failModels)]")
                    }
                }
                out.append(String(repeating: "-", count: 96))
            }
            return out.joined(separator: "\n")
        }
    }
}

// MARK: - Benchmark Matrix Runner Summary

public struct BenchCellResult: Codable, Equatable, Sendable {
    public let profileID: String
    public let suite: EvalSuiteTarget
    public let reportPath: String
    public let rawRecordingPath: String?
    public let baselinePath: String?
    public let exitCode: Int32
    public let durationSeconds: Double
    public let gatePassed: Bool
}

public struct BenchRunSummary: Codable, Equatable, Sendable {
    public let generatedAt: Date
    public let outputDirectory: String
    public let cells: [BenchCellResult]

    public var allPassed: Bool {
        cells.allSatisfy { $0.exitCode == 0 && $0.gatePassed }
    }
}
