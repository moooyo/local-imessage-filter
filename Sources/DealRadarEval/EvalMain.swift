import DealRadarCore
import Foundation

@main
public struct DealRadarEvalMain {
    public static func main() async {
        let args = Array(CommandLine.arguments.dropFirst())
        guard let subcommand = args.first else {
            printUsage()
            exit(1)
        }

        let rest = Array(args.dropFirst())
        switch subcommand {
        case "validate":
            runValidate(args: rest)
        case "sanitize":
            runSanitize(args: rest)
        case "diff":
            runDiff(args: rest)
        case "run":
            await runEval(args: rest)
        case "-h", "--help", "help":
            printUsage()
            exit(0)
        default:
            printError("Unknown subcommand: \(subcommand)")
            printUsage()
            exit(1)
        }
    }

    // MARK: - Subcommands

    private static func runValidate(args: [String]) {
        guard let path = args.first else {
            printError("Usage: DealRadarEval validate <fixture.jsonl>")
            exit(1)
        }
        let url = URL(fileURLWithPath: path)
        do {
            let cases = try EvalFixtureLoader.loadExtractionCases(from: url)
            let summary = EvalFixtureLoader.validate(cases)

            print("Fixture: \(url.path)")
            print("Total cases: \(summary.totalCases) (positive: \(summary.positiveCases), negative: \(summary.negativeCases))")
            print("Domains:")
            for domain in DealDomain.allCases {
                print("  - \(domain.rawValue): \(summary.domainCounts[domain, default: 0])")
            }
            print("Offer kinds:")
            for kind in OfferKind.allCases {
                print("  - \(kind.rawValue): \(summary.offerKindCounts[kind, default: 0])")
            }
            print("Completion notices: \(summary.completionNoticeCount)")

            if !summary.duplicateIDs.isEmpty {
                printError("Duplicate case IDs: \(summary.duplicateIDs.joined(separator: ", "))")
            }
            for warning in summary.warnings {
                print("Warning: \(warning)")
            }

            if !summary.isValid {
                exit(1)
            }
            print("Validation PASSED.")
        } catch {
            printError("Failed to validate fixture: \(error.localizedDescription)")
            exit(1)
        }
    }

    private static func runSanitize(args: [String]) {
        guard !args.isEmpty else {
            printError("Usage: DealRadarEval sanitize <text>")
            exit(1)
        }
        let rawText = args.joined(separator: " ")
        print(PIISanitizer.sanitize(rawText))
    }

    private static func runDiff(args: [String]) {
        guard args.count >= 2 else {
            printError("Usage: DealRadarEval diff <baseline.json> <candidate.json>")
            exit(1)
        }
        let baselineURL = URL(fileURLWithPath: args[0])
        let candidateURL = URL(fileURLWithPath: args[1])

        do {
            let baseline = try EvalFixtureLoader.loadReport(from: baselineURL)
            let candidate = try EvalFixtureLoader.loadReport(from: candidateURL)
            let diffResult = RegressionDiffer.diff(baseline: baseline, candidate: candidate)

            print("Regression Diff (baseline=\(baseline.backend) vs candidate=\(candidate.backend))")
            print(String(repeating: "-", count: 78))
            for item in diffResult.deltas {
                let status = item.passed ? "PASS" : "FAIL"
                let sign = item.delta >= 0 ? "+" : ""
                let line = String(
                    format: "[%@] %-24@ base=%7.4f  cand=%7.4f  delta=%@%.4f",
                    status,
                    item.metricName as NSString,
                    item.baselineValue,
                    item.candidateValue,
                    sign,
                    item.delta
                )
                print(line)
                if let reason = item.failureReason {
                    print("       -> \(reason)")
                }
            }
            print(String(repeating: "-", count: 78))

            if !diffResult.regressedCaseIDs.isEmpty {
                print("Regressed cases (PASS -> FAIL): \(diffResult.regressedCaseIDs.joined(separator: ", "))")
            }
            if !diffResult.fixedCaseIDs.isEmpty {
                print("Fixed cases (FAIL -> PASS): \(diffResult.fixedCaseIDs.joined(separator: ", "))")
            }

            if diffResult.passed {
                print("Regression Gate: PASSED")
                exit(0)
            } else {
                printError("Regression Gate: FAILED (\(diffResult.failures.count) violation(s))")
                exit(1)
            }
        } catch {
            printError("Failed to diff reports: \(error.localizedDescription)")
            exit(1)
        }
    }

    private static func runEval(args: [String]) async {
        var fixturePath: String?
        var backendRaw = "appleOnDevice"
        var outputPath: String?
        var providerRaw: String?
        var baseURL: String?
        var modelName: String?

        var i = 0
        while i < args.count {
            let arg = args[i]
            switch arg {
            case "--fixture":
                guard i + 1 < args.count else {
                    printError("Missing value for --fixture")
                    exit(1)
                }
                fixturePath = args[i + 1]
                i += 2
            case "--backend":
                guard i + 1 < args.count else {
                    printError("Missing value for --backend")
                    exit(1)
                }
                backendRaw = args[i + 1]
                i += 2
            case "--output":
                guard i + 1 < args.count else {
                    printError("Missing value for --output")
                    exit(1)
                }
                outputPath = args[i + 1]
                i += 2
            case "--provider":
                guard i + 1 < args.count else {
                    printError("Missing value for --provider")
                    exit(1)
                }
                providerRaw = args[i + 1]
                i += 2
            case "--base-url":
                guard i + 1 < args.count else {
                    printError("Missing value for --base-url")
                    exit(1)
                }
                baseURL = args[i + 1]
                i += 2
            case "--model":
                guard i + 1 < args.count else {
                    printError("Missing value for --model")
                    exit(1)
                }
                modelName = args[i + 1]
                i += 2
            default:
                printError("Unknown option for run: \(arg)")
                exit(1)
            }
        }

        guard let fixturePath else {
            printError("Usage: DealRadarEval run --fixture <path> [--backend appleOnDevice|cloudAPI] [--output <report.json>]")
            exit(1)
        }

        guard let engineMode = AIEngineMode(rawValue: backendRaw) else {
            printError("Invalid --backend value '\(backendRaw)'. Expected appleOnDevice, applePCC, or cloudAPI.")
            exit(1)
        }

        var settings = AppSettings()
        settings.aiEngineMode = engineMode
        if let providerRaw, let provider = CloudAPIProvider(rawValue: providerRaw) {
            settings.cloudProvider = provider
        }
        if let baseURL {
            settings.cloudBaseURL = baseURL
        }
        if let modelName {
            settings.cloudModel = modelName
        }

        let fixtureURL = URL(fileURLWithPath: fixturePath)
        let fixtureDir = fixtureURL.deletingLastPathComponent()

        let cases: [ExtractionEvalCase]
        do {
            cases = try EvalFixtureLoader.loadExtractionCases(from: fixtureURL)
        } catch {
            printError("Failed to load fixture: \(error.localizedDescription)")
            exit(1)
        }

        let extractionCases = cases.filter { $0.kind == .extraction }
        let analyzer = AIAnalyzerService()
        let clock = ContinuousClock()
        var predictions: [EvalPrediction] = []
        predictions.reserveCapacity(extractionCases.count)

        print("Running \(extractionCases.count) extraction cases on backend '\(engineMode.rawValue)'...")
        for evalCase in extractionCases {
            let imageURLs = evalCase.imageRelativePaths.map { relPath -> URL in
                let mediaCandidate = fixtureDir.appendingPathComponent("media").appendingPathComponent(relPath)
                if FileManager.default.fileExists(atPath: mediaCandidate.path) {
                    return mediaCandidate
                }
                return fixtureDir.appendingPathComponent(relPath)
            }

            let input = DealAnalysisInput(
                sender: evalCase.sender,
                text: evalCase.text,
                imageURLs: imageURLs,
                receivedAt: evalCase.receivedAt,
                sourceKind: evalCase.sourceKind,
                userHint: evalCase.userHint
            )

            let start = clock.now
            do {
                let result = try await analyzer.analyze(
                    input: input,
                    settings: settings,
                    overrideMode: engineMode,
                    skipStage1Triage: true
                )
                let elapsed = start.duration(to: clock.now)
                let latencyMs = durationToMilliseconds(elapsed)
                predictions.append(EvalPrediction(caseID: evalCase.id, result: result, latencyMs: latencyMs))
            } catch {
                let elapsed = start.duration(to: clock.now)
                let latencyMs = durationToMilliseconds(elapsed)
                predictions.append(EvalPrediction(
                    caseID: evalCase.id,
                    isDeal: false,
                    latencyMs: latencyMs,
                    errorMessage: error.localizedDescription
                ))
            }
        }

        let report = EvalScorer.score(
            cases: extractionCases,
            predictions: predictions,
            backend: engineMode.rawValue
        )

        printSummary(report)

        if let outputPath {
            let outputURL = URL(fileURLWithPath: outputPath)
            do {
                try FileManager.default.createDirectory(
                    at: outputURL.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                try EvalFixtureLoader.writeReport(report, to: outputURL)
                print("Report written to \(outputURL.path)")
            } catch {
                printError("Failed to write report: \(error.localizedDescription)")
                exit(1)
            }
        }
    }

    // MARK: - Helpers

    private static func durationToMilliseconds(_ duration: Duration) -> Double {
        let components = duration.components
        return Double(components.seconds) * 1000.0 + Double(components.attoseconds) / 1e15
    }

    private static func printSummary(_ report: EvalMetricsReport) {
        print("Evaluation Summary [\(report.backend)]")
        print("  Cases: \(report.evaluatedCases)/\(report.totalCases) (TP=\(report.truePositives), FP=\(report.falsePositives), TN=\(report.trueNegatives), FN=\(report.falseNegatives))")
        print(String(format: "  Deal Precision / Recall / F1 : %.4f / %.4f / %.4f", report.dealPrecision, report.dealRecall, report.dealF1))
        print(String(format: "  OfferKind Accuracy           : %.4f", report.offerKindAccuracy))
        print(String(format: "  Issuer Canonical Accuracy    : %.4f", report.issuerCanonicalAccuracy))
        print(String(format: "  Domain Accuracy              : %.4f", report.domainAccuracy))
        print(String(format: "  ExpireTime Accuracy          : %.4f", report.expireTimeAccuracy))
        print(String(format: "  Action Hallucination Rate    : %.4f", report.actionHallucinationRate))
        print(String(format: "  Campaign Target Accuracy     : %.4f", report.campaignTargetAccuracy))
        print(String(format: "  Completion Notice F1         : %.4f", report.completionNoticeF1))
        print(String(format: "  Avg Latency                  : %.1f ms", report.avgLatencyMs))

        let failedCases = report.diagnostics.filter { !$0.passed }
        if !failedCases.isEmpty {
            print("Failed cases (\(failedCases.count)):")
            for diag in failedCases {
                print("  - \(diag.caseID): \(diag.reasons.joined(separator: "; "))")
            }
        }
    }

    private static func printUsage() {
        let usage = """
        DealRadarEval — Offline AI Evaluation Harness

        Usage:
          DealRadarEval validate <fixture.jsonl>
          DealRadarEval sanitize <text>
          DealRadarEval diff <baseline.json> <candidate.json>
          DealRadarEval run --fixture <path> [--backend appleOnDevice|cloudAPI] [--output <report.json>]
        """
        print(usage)
    }

    private static func printError(_ message: String) {
        fputs("Error: \(message)\n", stderr)
    }
}
