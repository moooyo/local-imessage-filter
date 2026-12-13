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
        case "self-check":
            runSelfCheck(args: rest)
        case "sanitize":
            runSanitize(args: rest)
        case "diff":
            runDiff(args: rest)
        case "run":
            await runEval(args: rest)
        case "wechat-replay":
            await runWeChatReplay(args: rest)
        case "wechat-cleanup":
            await runWeChatCleanup(args: rest)
        case "recover-logs":
            await runRecoverLogs(args: rest)
        case "recheck-deals":
            await runRecheckDeals(args: rest)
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
            print("Message types:")
            for key in summary.messageTypeCounts.keys.sorted() {
                print("  - \(key): \(summary.messageTypeCounts[key, default: 0])")
            }
            print("Completion notices: \(summary.completionNoticeCount)")

            if !summary.duplicateIDs.isEmpty {
                printError("Duplicate case IDs: \(summary.duplicateIDs.joined(separator: ", "))")
            }
            for leak in summary.piiLeaks {
                printError("PII leak: \(leak)")
            }
            for err in summary.schemaErrors {
                printError("Schema error: \(err)")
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

    private static func runSelfCheck(args: [String]) {
        guard let path = args.first else {
            printError("Usage: DealRadarEval self-check <fixture.jsonl>")
            exit(1)
        }
        let url = URL(fileURLWithPath: path)
        do {
            let cases = try EvalFixtureLoader.loadExtractionCases(from: url)
            let result = EvalScorer.runSelfCheck(cases: cases)
            print("Harness Self-Check on \(url.lastPathComponent) (\(cases.count) cases):")
            print("  Oracle (gold) pass      : \(result.oraclePassed ? "PASS" : "FAIL")")
            print("  Null baseline rejected  : \(result.nullBaselineRejected ? "PASS" : "FAIL")")
            for issue in result.issues {
                printError("  - \(issue)")
            }
            exit(result.passed ? 0 : 1)
        } catch {
            printError("Self-check failed: \(error.localizedDescription)")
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
            printDiff(baseline: baseline, candidate: candidate, diffResult: diffResult)
            exit(diffResult.passed ? 0 : 1)
        } catch {
            printError("Failed to diff reports: \(error.localizedDescription)")
            exit(1)
        }
    }

    private static func runEval(args: [String]) async {
        var fixturePath: String?
        var backendRaw = "appleOnDevice"
        var suiteRaw = "extraction"
        var outputPath: String?
        var baselinePath: String?
        var recordCachePath: String?
        var replayCachePath: String?
        var providerRaw: String?
        var baseURL: String?
        var modelName: String?
        var concurrency = 1
        var reasoningEffort: String?
        var thinkingBudget: Int?

        var i = 0
        while i < args.count {
            let arg = args[i]
            func requireValue(_ flag: String) -> String {
                guard i + 1 < args.count else {
                    printError("Missing value for \(flag)")
                    exit(1)
                }
                let val = args[i + 1]
                i += 2
                return val
            }
            switch arg {
            case "--fixture":
                fixturePath = requireValue(arg)
            case "--backend":
                backendRaw = requireValue(arg)
            case "--suite":
                suiteRaw = requireValue(arg)
            case "--output":
                outputPath = requireValue(arg)
            case "--baseline":
                baselinePath = requireValue(arg)
            case "--record-cache":
                recordCachePath = requireValue(arg)
            case "--replay-cache":
                replayCachePath = requireValue(arg)
            case "--provider":
                providerRaw = requireValue(arg)
            case "--base-url":
                baseURL = requireValue(arg)
            case "--model":
                modelName = requireValue(arg)
            case "--concurrency":
                concurrency = max(1, Int(requireValue(arg)) ?? 1)
            case "--reasoning-effort":
                reasoningEffort = requireValue(arg)
            case "--thinking-budget":
                thinkingBudget = Int(requireValue(arg))
            default:
                printError("Unknown option for run: \(arg)")
                exit(1)
            }
        }

        if let reasoningEffort {
            setenv("DEALRADAR_OPENAI_REASONING_EFFORT", reasoningEffort, 1)
        }
        if let thinkingBudget {
            setenv("DEALRADAR_OPENAI_THINKING_BUDGET", String(thinkingBudget), 1)
        }

        guard let fixturePath else {
            printError("Usage: DealRadarEval run --fixture <path> [--suite extraction|triage|all] [--backend appleOnDevice|applePCC|cloudAPI] [--output <report.json>]")
            exit(1)
        }

        guard let engineMode = AIEngineMode(rawValue: backendRaw) else {
            printError("Invalid --backend value '\(backendRaw)'. Expected appleOnDevice, applePCC, or cloudAPI.")
            exit(1)
        }

        guard ["extraction", "triage", "all"].contains(suiteRaw) else {
            printError("Invalid --suite value '\(suiteRaw)'. Expected extraction, triage, or all.")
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

        // Optional Stage-1 batch triage suite
        if suiteRaw == "triage" || suiteRaw == "all" {
            let textOnlyCases = extractionCases.filter { $0.imageRelativePaths.isEmpty }
            print("Running Stage-1 batch triage on \(textOnlyCases.count) text cases (backend='\(engineMode.rawValue)')...")
            let triageReport = await runTriageSuite(
                cases: textOnlyCases,
                analyzer: analyzer,
                settings: settings,
                engineMode: engineMode,
                clock: clock
            )
            printTriageSummary(triageReport)
            if suiteRaw == "triage" {
                return
            }
        }

        // Stage-2 extraction suite (live or replay-cache)
        var predictions: [EvalPrediction] = []
        if let replayCachePath {
            do {
                predictions = try EvalFixtureLoader.loadPredictions(from: URL(fileURLWithPath: replayCachePath))
                print("Loaded \(predictions.count) cached predictions from \(replayCachePath) (offline replay).")
            } catch {
                printError("Failed to load replay cache: \(error.localizedDescription)")
                exit(1)
            }
        } else {
            predictions.reserveCapacity(extractionCases.count)
            let effectiveConcurrency = (engineMode == .cloudAPI) ? concurrency : 1
            let wallStart = clock.now
            print("Running \(extractionCases.count) extraction cases on backend '\(engineMode.rawValue)' (concurrency=\(effectiveConcurrency))...")
            let settingsSnapshot = settings
            if effectiveConcurrency <= 1 {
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
                            settings: settingsSnapshot,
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
            } else {
                var ordered = Array<EvalPrediction?>(repeating: nil, count: extractionCases.count)
                await withTaskGroup(of: (Int, EvalPrediction).self) { group in
                    var nextIndex = 0
                    func enqueueNext() {
                        guard nextIndex < extractionCases.count else { return }
                        let idx = nextIndex
                        let evalCase = extractionCases[idx]
                        nextIndex += 1
                        group.addTask {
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
                            let localAnalyzer = AIAnalyzerService()
                            let start = clock.now
                            do {
                                let result = try await localAnalyzer.analyze(
                                    input: input,
                                    settings: settingsSnapshot,
                                    overrideMode: engineMode,
                                    skipStage1Triage: true
                                )
                                let latencyMs = durationToMilliseconds(start.duration(to: clock.now))
                                return (idx, EvalPrediction(caseID: evalCase.id, result: result, latencyMs: latencyMs))
                            } catch {
                                let latencyMs = durationToMilliseconds(start.duration(to: clock.now))
                                return (idx, EvalPrediction(
                                    caseID: evalCase.id,
                                    isDeal: false,
                                    latencyMs: latencyMs,
                                    errorMessage: error.localizedDescription
                                ))
                            }
                        }
                    }
                    for _ in 0..<min(effectiveConcurrency, extractionCases.count) {
                        enqueueNext()
                    }
                    for await (idx, pred) in group {
                        ordered[idx] = pred
                        enqueueNext()
                    }
                }
                predictions = ordered.compactMap { $0 }
            }
            let wallSec = durationToMilliseconds(wallStart.duration(to: clock.now)) / 1000.0
            print(String(format: "  Wall-clock total: %.1f s (effective %.2f s/case)", wallSec, wallSec / Double(max(1, extractionCases.count))))
        }

        if let recordCachePath {
            let cacheURL = URL(fileURLWithPath: recordCachePath)
            do {
                try FileManager.default.createDirectory(
                    at: cacheURL.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                try EvalFixtureLoader.writePredictions(predictions, to: cacheURL)
                print("Prediction cache written to \(cacheURL.path)")
            } catch {
                printError("Failed to write prediction cache: \(error.localizedDescription)")
                exit(1)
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

        if let baselinePath {
            do {
                let baseline = try EvalFixtureLoader.loadReport(from: URL(fileURLWithPath: baselinePath))
                let diffResult = RegressionDiffer.diff(baseline: baseline, candidate: report)
                print("")
                printDiff(baseline: baseline, candidate: report, diffResult: diffResult)
                if !diffResult.passed {
                    exit(1)
                }
            } catch {
                printError("Failed to load baseline report: \(error.localizedDescription)")
                exit(1)
            }
        }
    }

    private static func runTriageSuite(
        cases: [ExtractionEvalCase],
        analyzer: AIAnalyzerService,
        settings: AppSettings,
        engineMode: AIEngineMode,
        clock: ContinuousClock
    ) async -> EvalTriageMetricsReport {
        let maxCount = engineMode == .cloudAPI ? settings.clampedCloudBatchSize : 6
        let maxChars = engineMode == .cloudAPI ? settings.cloudBatchMaxChars : 1200
        let chunks = AIAnalyzerService.makeDenseTriageChunks(
            items: cases,
            maxCount: maxCount,
            maxChars: maxChars,
            textLength: { $0.text.count }
        )

        var preds: [EvalTriagePrediction] = []
        preds.reserveCapacity(cases.count)

        for chunk in chunks {
            let triageItems = chunk.map { (sender: $0.sender, text: $0.text) }
            let start = clock.now
            let verdicts: [Result<Bool, Error>]
            switch engineMode {
            case .appleOnDevice, .applePCC:
                verdicts = await analyzer.triageChunkWithAppleOnDevice(items: triageItems, settings: settings)
            case .cloudAPI:
                verdicts = await analyzer.triageChunkWithCloudAPI(items: triageItems, settings: settings)
            }
            let elapsedMs = durationToMilliseconds(start.duration(to: clock.now))
            let perItemMs = chunk.isEmpty ? 0.0 : elapsedMs / Double(chunk.count)

            for (idx, evalCase) in chunk.enumerated() {
                if idx < verdicts.count {
                    switch verdicts[idx] {
                    case .success(let isDeal):
                        preds.append(EvalTriagePrediction(caseID: evalCase.id, isDeal: isDeal, latencyMs: perItemMs))
                    case .failure(let err):
                        preds.append(EvalTriagePrediction(
                            caseID: evalCase.id,
                            isDeal: false,
                            latencyMs: perItemMs,
                            errorMessage: err.localizedDescription
                        ))
                    }
                } else {
                    preds.append(EvalTriagePrediction(
                        caseID: evalCase.id,
                        isDeal: false,
                        latencyMs: perItemMs,
                        errorMessage: "Missing batch triage verdict"
                    ))
                }
            }
        }

        return EvalScorer.scoreTriage(cases: cases, predictions: preds, backend: engineMode.rawValue)
    }

    // MARK: - Formatting Helpers

    private static func durationToMilliseconds(_ duration: Duration) -> Double {
        let components = duration.components
        return Double(components.seconds) * 1000.0 + Double(components.attoseconds) / 1e15
    }

    private static func fmtOpt(_ value: Double?) -> String {
        guard let value else { return "   N/A" }
        return String(format: "%.4f", value)
    }

    private static func printTriageSummary(_ report: EvalTriageMetricsReport) {
        print("Stage-1 Triage Summary [\(report.backend)]")
        print("  Cases: \(report.evaluatedCases)/\(report.totalCases) (TP=\(report.truePositives), FP=\(report.falsePositives), TN=\(report.trueNegatives), FN=\(report.falseNegatives), InfraErr=\(report.infraErrorCount))")
        print(String(format: "  Triage Precision / Recall / F1 : %.4f / %.4f / %.4f", report.triagePrecision, report.triageRecall, report.triageF1))
        print("  Hard-Neg Rejection Rate        : \(fmtOpt(report.hardNegativeRejectionRate))")
        print(String(format: "  Latency (avg / p95)            : %.1f ms / %.1f ms", report.avgLatencyMs, report.p95LatencyMs))
        if !report.missedPositiveIDs.isEmpty {
            print("  Missed positives (FN): \(report.missedPositiveIDs.joined(separator: ", "))")
        }
        if !report.falsePositiveIDs.isEmpty {
            print("  False positives (FP): \(report.falsePositiveIDs.joined(separator: ", "))")
        }
        if !report.infraErrorIDs.isEmpty {
            print("  Infra errors: \(report.infraErrorIDs.joined(separator: ", "))")
        }
    }

    private static func printSummary(_ report: EvalMetricsReport) {
        print("Evaluation Summary [\(report.backend)]")
        print("  Cases: \(report.evaluatedCases)/\(report.totalCases) (TP=\(report.truePositives), FP=\(report.falsePositives), TN=\(report.trueNegatives), FN=\(report.falseNegatives), InfraErr=\(report.infraErrorCount))")
        print(String(format: "  Deal Precision / Recall / F1   : %.4f / %.4f / %.4f", report.dealPrecision, report.dealRecall, report.dealF1))
        print("  Hard-Neg Rejection Rate        : \(fmtOpt(report.hardNegativeRejectionRate))")
        print("  OfferKind Accuracy             : \(fmtOpt(report.offerKindAccuracy))")
        print("  Issuer Canonical Accuracy      : \(fmtOpt(report.issuerCanonicalAccuracy))")
        print("  Domain Accuracy                : \(fmtOpt(report.domainAccuracy))")
        print("  StartTime Accuracy             : \(fmtOpt(report.startTimeAccuracy))")
        print("  ExpireTime Accuracy            : \(fmtOpt(report.expireTimeAccuracy))")
        print("  Action Recall                  : \(fmtOpt(report.actionRecall))")
        print("  Action Hallucination Rate      : \(fmtOpt(report.actionHallucinationRate))")
        print("  Campaign Target Accuracy       : \(fmtOpt(report.campaignTargetAccuracy))")
        print("  Campaign Recurrence Accuracy   : \(fmtOpt(report.campaignRecurrenceAccuracy))")
        print("  Campaign Tiers F1              : \(fmtOpt(report.campaignTiersF1))")
        print("  Campaign Keywords Accuracy     : \(fmtOpt(report.campaignKeywordsAccuracy))")
        print("  Completion Notice F1           : \(fmtOpt(report.completionNoticeF1))")
        print("  Completion Hint Accuracy       : \(fmtOpt(report.completionHintAccuracy))")
        print(String(format: "  Latency (avg / p50 / p95)      : %.1f / %.1f / %.1f ms", report.avgLatencyMs, report.p50LatencyMs, report.p95LatencyMs))

        if !report.messageTypeBreakdown.isEmpty {
            print("  Slice breakdown (messageType):")
            for key in report.messageTypeBreakdown.keys.sorted() {
                if let slice = report.messageTypeBreakdown[key] {
                    print("    - \(key): \(slice.passed)/\(slice.total) passed (infraErr=\(slice.infraErrors))")
                }
            }
        }

        let failedCases = report.diagnostics.filter { !$0.passed }
        if !failedCases.isEmpty {
            print("Failed cases (\(failedCases.count)):")
            for diag in failedCases {
                print("  - \(diag.caseID): \(diag.reasons.joined(separator: "; "))")
            }
        }
    }

    private static func printDiff(
        baseline: EvalMetricsReport,
        candidate: EvalMetricsReport,
        diffResult: RegressionDiffResult
    ) {
        print("Regression Diff (baseline=\(baseline.backend) vs candidate=\(candidate.backend))")
        print(String(repeating: "-", count: 84))
        for item in diffResult.deltas {
            let status = item.passed ? "PASS" : "FAIL"
            let baseStr = item.baselineValue.map { String(format: "%7.4f", $0) } ?? "    N/A"
            let candStr = item.candidateValue.map { String(format: "%7.4f", $0) } ?? "    N/A"
            let deltaStr: String
            if let d = item.delta {
                deltaStr = String(format: "%@%.4f", d >= 0 ? "+" : "", d)
            } else {
                deltaStr = "N/A"
            }
            let line = String(
                format: "[%@] %-28@ base=%@  cand=%@  delta=%@",
                status,
                item.metricName as NSString,
                baseStr as NSString,
                candStr as NSString,
                deltaStr as NSString
            )
            print(line)
            if let reason = item.failureReason {
                print("       -> \(reason)")
            }
        }
        print(String(repeating: "-", count: 84))

        if !diffResult.regressedCaseIDs.isEmpty {
            print("Regressed cases (PASS -> FAIL): \(diffResult.regressedCaseIDs.joined(separator: ", "))")
        }
        if !diffResult.fixedCaseIDs.isEmpty {
            print("Fixed cases (FAIL -> PASS): \(diffResult.fixedCaseIDs.joined(separator: ", "))")
        }

        if diffResult.passed {
            print("Regression Gate: PASSED")
        } else {
            printError("Regression Gate: FAILED (\(diffResult.failures.count) violation(s))")
        }
    }

    private static func printUsage() {
        let usage = """
        DealRadarEval — Offline AI Evaluation Harness

        Usage:
          DealRadarEval validate <fixture.jsonl>
          DealRadarEval self-check <fixture.jsonl>
          DealRadarEval sanitize <text>
          DealRadarEval diff <baseline.json> <candidate.json>
          DealRadarEval run --fixture <path> [--suite extraction|triage|all] [--backend appleOnDevice|applePCC|cloudAPI] [--baseline <baseline.json>] [--record-cache <cache.jsonl>] [--replay-cache <cache.jsonl>] [--output <report.json>]
        """
        print(usage)
    }

    static func printError(_ message: String) {
        fputs("Error: \(message)\n", stderr)
    }
}
