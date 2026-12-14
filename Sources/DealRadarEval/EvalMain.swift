import DealRadarAI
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
        case "sanitize-image":
            runSanitizeImage(args: rest)
        case "diff":
            runDiff(args: rest)
        case "harvest":
            await runHarvest(args: rest)
        case "ablate":
            runAblate(args: rest)
        case "bench":
            runBench(args: rest)
        case "compare":
            runCompare(args: rest)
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
        var path: String?
        var auditImages = true

        for arg in args {
            if arg == "--skip-image-audit" {
                auditImages = false
            } else if !arg.hasPrefix("-") && path == nil {
                path = arg
            } else {
                printError("Unknown option for validate: \(arg)")
                exit(1)
            }
        }

        guard let path else {
            printError("Usage: DealRadarEval validate <fixture.jsonl> [--skip-image-audit]")
            exit(1)
        }
        let url = URL(fileURLWithPath: path)
        let fixtureDir = url.deletingLastPathComponent()

        do {
            let detectedKind = try EvalFixtureLoader.detectFixtureKind(at: url)
            if detectedKind == .multiOffer {
                let cases = try EvalFixtureLoader.loadMultiOfferCases(from: url)
                let summary = EvalFixtureLoader.validateMultiOffer(
                    cases,
                    fixtureDirectory: fixtureDir,
                    auditImages: auditImages
                )
                print("Fixture (multi_offer): \(url.path)")
                print("Total cases: \(summary.totalCases) (0-offer: \(summary.zeroOfferCases), 1-offer: \(summary.singleOfferCases), 2+ offers: \(summary.multiOfferCases), expected offers: \(summary.totalExpectedOffers))")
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
                return
            }

            if detectedKind == .grayZone {
                let cases = try EvalFixtureLoader.loadGrayZoneCases(from: url)
                let summary = EvalFixtureLoader.validateGrayZone(cases)
                print("Fixture (gray_zone): \(url.path)")
                print("Total cases: \(summary.totalCases) (same-offer positive: \(summary.positiveCases), distinct negative: \(summary.negativeCases))")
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
                return
            }

            if detectedKind == .stateMachine {
                let cases = try EvalFixtureLoader.loadStateMachineCases(from: url)
                let summary = EvalFixtureLoader.validateStateMachine(cases)
                print("Fixture (state_machine): \(url.path)")
                print("Total cases: \(summary.totalCases)")
                for action in OfferDecisionActionKind.allCases where summary.actionCounts[action, default: 0] > 0 {
                    print("  - \(action.rawValue): \(summary.actionCounts[action, default: 0])")
                }
                if !summary.duplicateIDs.isEmpty {
                    printError("Duplicate case IDs: \(summary.duplicateIDs.joined(separator: ", "))")
                }
                for leak in summary.piiLeaks { printError("PII leak: \(leak)") }
                for err in summary.schemaErrors { printError("Schema error: \(err)") }
                if !summary.isValid { exit(1) }
                print("Validation PASSED.")
                return
            }

            if detectedKind == .progress {
                let cases = try EvalFixtureLoader.loadProgressCases(from: url)
                let summary = EvalFixtureLoader.validateProgress(
                    cases,
                    fixtureDirectory: fixtureDir,
                    auditImages: auditImages
                )
                print("Fixture (progress): \(url.path)")
                print("Total cases: \(summary.totalCases) (completed: \(summary.completedCases), in-progress: \(summary.inProgressCases), missing-value: \(summary.missingValueCases))")
                print("Units:")
                for unit in ProgressUnit.allCases where summary.unitCounts[unit, default: 0] > 0 {
                    print("  - \(unit.rawValue): \(summary.unitCounts[unit, default: 0])")
                }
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
                return
            }

            let cases = try EvalFixtureLoader.loadExtractionCases(from: url)
            let summary = EvalFixtureLoader.validate(
                cases,
                fixtureDirectory: fixtureDir,
                auditImages: auditImages
            )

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

            let observedIntents: Set<CanonicalMessageIntent> = Set(
                summary.messageTypeCounts.keys.compactMap { CanonicalMessageIntent.fromCloudMessageType($0) }
            )
            let policyAudit = PolicyCompiler.auditCoverage(
                observedIntents: observedIntents,
                hasActionableReward: summary.offerKindCounts[.reward, default: 0] > 0,
                hasActionableCampaign: summary.offerKindCounts[.campaign, default: 0] > 0,
                hasCompletionManualClaim: summary.completionNoticeCount > 0
            )
            print("PolicyCompiler coverage: \(policyAudit.coveredRuleIDs.count)/\(policyAudit.totalRules) rules covered")
            if !policyAudit.uncoveredRuleIDs.isEmpty {
                print("Warning: Uncovered PolicyCompiler rules: \(policyAudit.uncoveredRuleIDs.joined(separator: ", "))")
            }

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
            let kind = try EvalFixtureLoader.detectFixtureKind(at: url)
            if kind == .multiOffer {
                let cases = try EvalFixtureLoader.loadMultiOfferCases(from: url)
                let result = EvalScorer.runMultiOfferSelfCheck(cases: cases)
                print("Multi-Offer Self-Check on \(url.lastPathComponent) (\(cases.count) cases):")
                print("  Oracle (gold) pass      : \(result.oraclePassed ? "PASS" : "FAIL")")
                print("  Null baseline rejected  : \(result.nullBaselineRejected ? "PASS" : "FAIL")")
                for issue in result.issues {
                    printError("  - \(issue)")
                }
                exit(result.passed ? 0 : 1)
            }

            if kind == .grayZone {
                let cases = try EvalFixtureLoader.loadGrayZoneCases(from: url)
                let result = EvalScorer.runGrayZoneSelfCheck(cases: cases)
                print("Gray-Zone Self-Check on \(url.lastPathComponent) (\(cases.count) cases):")
                print("  Oracle (gold) pass      : \(result.oraclePassed ? "PASS" : "FAIL")")
                print("  Null baseline rejected  : \(result.nullBaselineRejected ? "PASS" : "FAIL")")
                for issue in result.issues {
                    printError("  - \(issue)")
                }
                exit(result.passed ? 0 : 1)
            }

            if kind == .stateMachine {
                let cases = try EvalFixtureLoader.loadStateMachineCases(from: url)
                let result = EvalScorer.runStateMachineSelfCheck(cases: cases)
                print("State-Machine Self-Check on \(url.lastPathComponent) (\(cases.count) cases):")
                print("  Oracle (gold) pass      : \(result.oraclePassed ? "PASS" : "FAIL")")
                print("  Null baseline rejected  : \(result.nullBaselineRejected ? "PASS" : "FAIL")")
                for issue in result.issues { printError("  - \(issue)") }
                exit(result.passed ? 0 : 1)
            }

            if kind == .progress {
                let cases = try EvalFixtureLoader.loadProgressCases(from: url)
                let result = EvalScorer.runProgressSelfCheck(cases: cases)
                print("Progress Self-Check on \(url.lastPathComponent) (\(cases.count) cases):")
                print("  Oracle (gold) pass      : \(result.oraclePassed ? "PASS" : "FAIL")")
                print("  Null baseline rejected  : \(result.nullBaselineRejected ? "PASS" : "FAIL")")
                for issue in result.issues {
                    printError("  - \(issue)")
                }
                exit(result.passed ? 0 : 1)
            }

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

    private static func runSanitizeImage(args: [String]) {
        var inputs: [String] = []
        var outputPath: String?
        var redactAllQR = false
        var keepURLs = false

        var i = 0
        while i < args.count {
            let arg = args[i]
            switch arg {
            case "--output", "-o":
                guard i + 1 < args.count else {
                    printError("Missing value for \(arg)")
                    exit(1)
                }
                outputPath = args[i + 1]
                i += 2
            case "--redact-all-qr":
                redactAllQR = true
                i += 1
            case "--keep-urls":
                keepURLs = true
                i += 1
            default:
                if arg.hasPrefix("-") {
                    printError("Unknown option for sanitize-image: \(arg)")
                    exit(1)
                }
                inputs.append(arg)
                i += 1
            }
        }

        guard !inputs.isEmpty, let outputPath else {
            printError("Usage: DealRadarEval sanitize-image <input-image...> --output <output.png|output-dir> [--redact-all-qr] [--keep-urls]")
            exit(1)
        }

        let options = ImageSanitizeOptions(
            redactURLs: !keepURLs,
            redactAllQRCodes: redactAllQR
        )

        let outURL = URL(fileURLWithPath: outputPath)
        var isDir: ObjCBool = false
        let outputIsDirectory = inputs.count > 1
            || (FileManager.default.fileExists(atPath: outURL.path, isDirectory: &isDir) && isDir.boolValue)
            || outputPath.hasSuffix("/")

        var anyResidualLeaks = false
        for inputPath in inputs {
            let inURL = URL(fileURLWithPath: inputPath)
            let destURL: URL
            if outputIsDirectory {
                let stem = inURL.deletingPathExtension().lastPathComponent
                destURL = outURL.appendingPathComponent("\(stem).sanitized.png")
            } else {
                destURL = outURL
            }

            do {
                let report = try ImagePIISanitizer.sanitizeImage(at: inURL, to: destURL, options: options)
                print("Sanitized: \(inURL.lastPathComponent) -> \(destURL.path)")
                print("  Redacted regions : \(report.redactedItems.count) (\(report.redactedItems.map(\.kind).joined(separator: ", ")))")
                print("  QR codes         : \(report.detectedQRPayloads.count) detected, \(report.redactedQRCount) redacted")
                if !report.detectedQRPayloads.isEmpty {
                    for payload in report.detectedQRPayloads {
                        print("    - QR: \(payload.prefix(80))")
                    }
                }
                if report.isClean {
                    print("  Post-audit       : CLEAN (0 residual PII leaks)")
                } else {
                    anyResidualLeaks = true
                    printError("  Post-audit FAILED (\(report.residualPIILeaks.count) residual leak(s)):")
                    for leak in report.residualPIILeaks {
                        printError("    - \(leak)")
                    }
                }
            } catch {
                printError("Failed to sanitize image \(inputPath): \(error.localizedDescription)")
                exit(1)
            }
        }

        if anyResidualLeaks {
            exit(1)
        }
    }

    private static func runDiff(args: [String]) {
        guard args.count >= 2 else {
            printError("Usage: DealRadarEval diff <baseline.json> <candidate.json>")
            exit(1)
        }
        let baselineURL = URL(fileURLWithPath: args[0])
        let candidateURL = URL(fileURLWithPath: args[1])

        do {
            let baseType = try EvalFixtureLoader.detectReportType(at: baselineURL)
            let candType = try EvalFixtureLoader.detectReportType(at: candidateURL)
            guard baseType == candType else {
                printError("Mismatched report types: baseline='\(baseType)' vs candidate='\(candType)'")
                exit(1)
            }

            switch baseType {
            case "triage":
                let baseline = try EvalFixtureLoader.loadTriageReport(from: baselineURL)
                let candidate = try EvalFixtureLoader.loadTriageReport(from: candidateURL)
                let diffResult = RegressionDiffer.diffTriage(baseline: baseline, candidate: candidate)
                printDiff(baselineBackend: baseline.backend, candidateBackend: candidate.backend, suiteLabel: "Stage-1 Triage", diffResult: diffResult)
                exit(diffResult.passed ? 0 : 1)
            case "multi_offer":
                let baseline = try EvalFixtureLoader.loadMultiOfferReport(from: baselineURL)
                let candidate = try EvalFixtureLoader.loadMultiOfferReport(from: candidateURL)
                let diffResult = RegressionDiffer.diffMultiOffer(baseline: baseline, candidate: candidate)
                printDiff(baselineBackend: baseline.backend, candidateBackend: candidate.backend, suiteLabel: "Multi-Offer", diffResult: diffResult)
                exit(diffResult.passed ? 0 : 1)
            case "gray_zone":
                let baseline = try EvalFixtureLoader.loadGrayZoneReport(from: baselineURL)
                let candidate = try EvalFixtureLoader.loadGrayZoneReport(from: candidateURL)
                let diffResult = RegressionDiffer.diffGrayZone(baseline: baseline, candidate: candidate)
                printDiff(baselineBackend: baseline.backend, candidateBackend: candidate.backend, suiteLabel: "Gray-Zone Dedup", diffResult: diffResult)
                exit(diffResult.passed ? 0 : 1)
            case "progress":
                let baseline = try EvalFixtureLoader.loadProgressReport(from: baselineURL)
                let candidate = try EvalFixtureLoader.loadProgressReport(from: candidateURL)
                let diffResult = RegressionDiffer.diffProgress(baseline: baseline, candidate: candidate)
                printDiff(baselineBackend: baseline.backend, candidateBackend: candidate.backend, suiteLabel: "Progress Update", diffResult: diffResult)
                exit(diffResult.passed ? 0 : 1)
            default:
                let baseline = try EvalFixtureLoader.loadReport(from: baselineURL)
                let candidate = try EvalFixtureLoader.loadReport(from: candidateURL)
                let diffResult = RegressionDiffer.diff(baseline: baseline, candidate: candidate)
                printDiff(baselineBackend: baseline.backend, candidateBackend: candidate.backend, suiteLabel: "Extraction", diffResult: diffResult)
                exit(diffResult.passed ? 0 : 1)
            }
        } catch {
            printError("Failed to diff reports: \(error.localizedDescription)")
            exit(1)
        }
    }

    private static func runEval(args: [String]) async {
        var fixturePath: String?
        var backendRaw = "appleOnDevice"
        var suiteRaw: String?
        var outputPath: String?
        var baselinePath: String?
        var triageOutputPath: String?
        var triageBaselinePath: String?
        var recordCachePath: String?
        var recordRawPath: String?
        var replayCachePath: String?
        var providerRaw: String?
        var baseURL: String?
        var modelName: String?
        var apiKey: String?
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
            case "--triage-output":
                triageOutputPath = requireValue(arg)
            case "--triage-baseline":
                triageBaselinePath = requireValue(arg)
            case "--record-cache":
                recordCachePath = requireValue(arg)
            case "--record-raw":
                recordRawPath = requireValue(arg)
            case "--replay-cache":
                replayCachePath = requireValue(arg)
            case "--provider":
                providerRaw = requireValue(arg)
            case "--base-url":
                baseURL = requireValue(arg)
            case "--model":
                modelName = requireValue(arg)
            case "--api-key":
                apiKey = requireValue(arg)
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

        let thinkingConfig = AIThinkingConfig(
            reasoningEffort: reasoningEffort,
            thinkingBudget: thinkingBudget
        )

        guard let fixturePath else {
            printError("Usage: DealRadarEval run --fixture <path> [--suite extraction|triage|multi_offer|gray_zone|progress|all] [--backend appleOnDevice|applePCC|cloudAPI] [--output <report.json>]")
            exit(1)
        }

        guard let engineMode = AIEngineMode(rawValue: backendRaw) else {
            printError("Invalid --backend value '\(backendRaw)'. Expected appleOnDevice, applePCC, or cloudAPI.")
            exit(1)
        }

        let fixtureURL = URL(fileURLWithPath: fixturePath)
        let fixtureDir = fixtureURL.deletingLastPathComponent()

        let resolvedSuite: String
        if let suiteRaw {
            resolvedSuite = suiteRaw
        } else {
            let detected = (try? EvalFixtureLoader.detectFixtureKind(at: fixtureURL)) ?? .extraction
            switch detected {
            case .multiOffer: resolvedSuite = "multi_offer"
            case .grayZone: resolvedSuite = "gray_zone"
            case .progress: resolvedSuite = "progress"
            case .stateMachine: resolvedSuite = "state_machine"
            case .extraction: resolvedSuite = "extraction"
            }
        }

        guard ["extraction", "triage", "multi_offer", "gray_zone", "progress", "state_machine", "all"].contains(resolvedSuite) else {
            printError("Invalid --suite value '\(resolvedSuite)'. Expected extraction, triage, multi_offer, gray_zone, progress, state_machine, or all.")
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

        let isOfflineReplay = (replayCachePath != nil && resolvedSuite == "extraction")
        let keyPlan = prepareCloudAPIKeyPlan(
            settings: settings,
            cliAPIKey: apiKey,
            isOfflineReplay: isOfflineReplay,
            environment: ProcessInfo.processInfo.environment
        )
        if let err = keyPlan.errorMessage {
            printError(err)
            exit(1)
        }
        let analyzer = OfferIntelligenceEngine(
            executionConfig: AIExecutionConfig(
                apiKeyResolver: CloudAPIKeyResolver.makeResolver(for: keyPlan),
                thinkingConfigProvider: { thinkingConfig }
            )
        )
        let clock = ContinuousClock()
        let backendLabel = makeBackendLabel(engineMode: engineMode, modelName: modelName, reasoningEffort: reasoningEffort, thinkingBudget: thinkingBudget)

        // Multi-offer suite
        if resolvedSuite == "multi_offer" {
            await runMultiOfferSuite(
                fixtureURL: fixtureURL,
                fixtureDir: fixtureDir,
                analyzer: analyzer,
                settings: settings,
                engineMode: engineMode,
                backendLabel: backendLabel,
                concurrency: concurrency,
                outputPath: outputPath,
                baselinePath: baselinePath,
                clock: clock
            )
            return
        }

        // Gray-zone deduplication suite
        if resolvedSuite == "gray_zone" {
            await runGrayZoneSuite(
                fixtureURL: fixtureURL,
                analyzer: analyzer,
                settings: settings,
                engineMode: engineMode,
                backendLabel: backendLabel,
                concurrency: concurrency,
                outputPath: outputPath,
                baselinePath: baselinePath,
                clock: clock
            )
            return
        }

        // Unified Active-Deal RAG State Machine suite
        if resolvedSuite == "state_machine" {
            await runStateMachineSuite(
                fixtureURL: fixtureURL,
                analyzer: analyzer,
                settings: settings,
                engineMode: engineMode,
                backendLabel: backendLabel,
                concurrency: concurrency,
                outputPath: outputPath,
                baselinePath: baselinePath,
                clock: clock
            )
            return
        }

        // Campaign progress update suite
        if resolvedSuite == "progress" {
            await runProgressSuite(
                fixtureURL: fixtureURL,
                fixtureDir: fixtureDir,
                analyzer: analyzer,
                settings: settings,
                engineMode: engineMode,
                backendLabel: backendLabel,
                concurrency: concurrency,
                outputPath: outputPath,
                baselinePath: baselinePath,
                clock: clock
            )
            return
        }

        let cases: [ExtractionEvalCase]
        do {
            cases = try EvalFixtureLoader.loadExtractionCases(from: fixtureURL)
        } catch {
            printError("Failed to load fixture: \(error.localizedDescription)")
            exit(1)
        }

        let extractionCases = cases.filter { $0.kind == .extraction }
        var triageGateFailed = false

        // Optional Stage-1 batch triage suite
        if resolvedSuite == "triage" || resolvedSuite == "all" {
            let textOnlyCases = extractionCases.filter { $0.imageRelativePaths.isEmpty }
            print("Running Stage-1 batch triage on \(textOnlyCases.count) text cases (backend='\(backendLabel)')...")
            let triageReport = await runTriageSuite(
                cases: textOnlyCases,
                analyzer: analyzer,
                settings: settings,
                engineMode: engineMode,
                backendLabel: backendLabel,
                clock: clock
            )
            printTriageSummary(triageReport)

            let resolvedTriageOutput = (resolvedSuite == "triage") ? outputPath : triageOutputPath
            if let resolvedTriageOutput {
                let outURL = URL(fileURLWithPath: resolvedTriageOutput)
                do {
                    try FileManager.default.createDirectory(at: outURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try EvalFixtureLoader.writeTriageReport(triageReport, to: outURL)
                    print("Triage report written to \(outURL.path)")
                } catch {
                    printError("Failed to write triage report: \(error.localizedDescription)")
                    exit(1)
                }
            }

            let resolvedTriageBaseline = (resolvedSuite == "triage") ? baselinePath : triageBaselinePath
            if let resolvedTriageBaseline {
                do {
                    let base = try EvalFixtureLoader.loadTriageReport(from: URL(fileURLWithPath: resolvedTriageBaseline))
                    let diffResult = RegressionDiffer.diffTriage(baseline: base, candidate: triageReport)
                    print("")
                    printDiff(baselineBackend: base.backend, candidateBackend: triageReport.backend, suiteLabel: "Stage-1 Triage", diffResult: diffResult)
                    if !diffResult.passed {
                        triageGateFailed = true
                    }
                } catch {
                    printError("Failed to load triage baseline: \(error.localizedDescription)")
                    exit(1)
                }
            }

            if resolvedSuite == "triage" {
                if triageGateFailed { exit(1) }
                return
            }
        }

        // Stage-2 extraction suite (live or replay-cache)
        var predictions: [EvalPrediction] = []
        var rawEntries: [RecordedExtractionCase] = []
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
            let shouldRecordRaw = (recordRawPath != nil)
            let effectiveConcurrency = (engineMode == .cloudAPI) ? concurrency : 1
            let wallStart = clock.now
            print("Running \(extractionCases.count) extraction cases on backend '\(backendLabel)' (concurrency=\(effectiveConcurrency))...")
            let settingsSnapshot = settings
            if effectiveConcurrency <= 1 {
                for evalCase in extractionCases {
                    let imageURLs = evalCase.imageRelativePaths.map {
                        EvalFixtureLoader.resolveImageURL(relativePath: $0, fixtureDirectory: fixtureDir)
                    }
                    let input = DealAnalysisInput(
                        sender: evalCase.sender,
                        text: evalCase.text,
                        imageURLs: imageURLs,
                        receivedAt: evalCase.receivedAt,
                        sourceKind: evalCase.sourceKind,
                        userHint: evalCase.userHint
                    )
                    let recorder = shouldRecordRaw ? RawExtractionRecorder() : nil
                    let start = clock.now
                    do {
                        let result = try await OfferIntelligenceEngine.$currentRecorder.withValue(recorder) {
                            try await analyzer.decide(
                                input: input,
                                activeDeals: [],
                                scope: .automatic,
                                settings: settingsSnapshot,
                                overrideMode: engineMode
                            ).asDealAnalysisResult
                        }
                        let latencyMs = durationToMilliseconds(start.duration(to: clock.now))
                        predictions.append(EvalPrediction(caseID: evalCase.id, result: result, latencyMs: latencyMs))
                        if shouldRecordRaw {
                            rawEntries.append(RecordedExtractionCase(caseID: evalCase.id, latencyMs: latencyMs, snapshot: recorder?.snapshot))
                        }
                    } catch {
                        let latencyMs = durationToMilliseconds(start.duration(to: clock.now))
                        predictions.append(EvalPrediction(
                            caseID: evalCase.id,
                            isDeal: false,
                            latencyMs: latencyMs,
                            errorMessage: error.localizedDescription
                        ))
                        if shouldRecordRaw {
                            rawEntries.append(RecordedExtractionCase(
                                caseID: evalCase.id,
                                latencyMs: latencyMs,
                                snapshot: nil,
                                errorMessage: error.localizedDescription
                            ))
                        }
                    }
                }
            } else {
                // Share the single `OfferIntelligenceEngine` (`Sendable`) across workers so HTTP keep-alive & connection pooling stay warm.
                var ordered = Array<EvalPrediction?>(repeating: nil, count: extractionCases.count)
                var orderedRaw = Array<RecordedExtractionCase?>(repeating: nil, count: extractionCases.count)
                await withTaskGroup(of: (Int, EvalPrediction, RecordedExtractionCase?).self) { group in
                    var nextIndex = 0
                    func enqueueNext() {
                        guard nextIndex < extractionCases.count else { return }
                        let idx = nextIndex
                        let evalCase = extractionCases[idx]
                        nextIndex += 1
                        group.addTask {
                            let imageURLs = evalCase.imageRelativePaths.map {
                                EvalFixtureLoader.resolveImageURL(relativePath: $0, fixtureDirectory: fixtureDir)
                            }
                            let input = DealAnalysisInput(
                                sender: evalCase.sender,
                                text: evalCase.text,
                                imageURLs: imageURLs,
                                receivedAt: evalCase.receivedAt,
                                sourceKind: evalCase.sourceKind,
                                userHint: evalCase.userHint
                            )
                            let recorder = shouldRecordRaw ? RawExtractionRecorder() : nil
                            let start = clock.now
                            do {
                                let result = try await OfferIntelligenceEngine.$currentRecorder.withValue(recorder) {
                                    try await analyzer.decide(
                                        input: input,
                                        activeDeals: [],
                                        scope: .automatic,
                                        settings: settingsSnapshot,
                                        overrideMode: engineMode
                                    ).asDealAnalysisResult
                                }
                                let latencyMs = durationToMilliseconds(start.duration(to: clock.now))
                                let pred = EvalPrediction(caseID: evalCase.id, result: result, latencyMs: latencyMs)
                                let rawEntry = shouldRecordRaw
                                    ? RecordedExtractionCase(caseID: evalCase.id, latencyMs: latencyMs, snapshot: recorder?.snapshot)
                                    : nil
                                return (idx, pred, rawEntry)
                            } catch {
                                let latencyMs = durationToMilliseconds(start.duration(to: clock.now))
                                let pred = EvalPrediction(
                                    caseID: evalCase.id,
                                    isDeal: false,
                                    latencyMs: latencyMs,
                                    errorMessage: error.localizedDescription
                                )
                                let rawEntry = shouldRecordRaw
                                    ? RecordedExtractionCase(
                                        caseID: evalCase.id,
                                        latencyMs: latencyMs,
                                        snapshot: nil,
                                        errorMessage: error.localizedDescription
                                    )
                                    : nil
                                return (idx, pred, rawEntry)
                            }
                        }
                    }
                    for _ in 0..<min(effectiveConcurrency, extractionCases.count) {
                        enqueueNext()
                    }
                    for await (idx, pred, rawEntry) in group {
                        ordered[idx] = pred
                        orderedRaw[idx] = rawEntry
                        enqueueNext()
                    }
                }
                predictions = ordered.compactMap { $0 }
                if shouldRecordRaw {
                    rawEntries = orderedRaw.compactMap { $0 }
                }
            }
            let wallSec = durationToMilliseconds(wallStart.duration(to: clock.now)) / 1000.0
            print(String(format: "  Wall-clock total: %.1f s (effective %.2f s/case)", wallSec, wallSec / Double(max(1, extractionCases.count))))
        }

        if let recordRawPath {
            let rawURL = URL(fileURLWithPath: recordRawPath)
            let recording = RawExtractionRecordingFile(
                backend: backendLabel,
                fixtureName: fixtureURL.lastPathComponent,
                entries: rawEntries
            )
            do {
                try FileManager.default.createDirectory(at: rawURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                try EvalAblationRunner.writeRecording(recording, to: rawURL)
                print("Raw pre-validation recording written to \(rawURL.path) (\(rawEntries.count) cases)")
            } catch {
                printError("Failed to write raw recording: \(error.localizedDescription)")
                exit(1)
            }
        }

        if let recordCachePath {
            let cacheURL = URL(fileURLWithPath: recordCachePath)
            do {
                try FileManager.default.createDirectory(at: cacheURL.deletingLastPathComponent(), withIntermediateDirectories: true)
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
            backend: backendLabel
        )

        printSummary(report)

        if let outputPath {
            let outputURL = URL(fileURLWithPath: outputPath)
            do {
                try FileManager.default.createDirectory(at: outputURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                try EvalFixtureLoader.writeReport(report, to: outputURL)
                print("Report written to \(outputURL.path)")
            } catch {
                printError("Failed to write report: \(error.localizedDescription)")
                exit(1)
            }
        }

        var extractionGateFailed = false
        if let baselinePath {
            do {
                let baseline = try EvalFixtureLoader.loadReport(from: URL(fileURLWithPath: baselinePath))
                let diffResult = RegressionDiffer.diff(baseline: baseline, candidate: report)
                print("")
                printDiff(baselineBackend: baseline.backend, candidateBackend: report.backend, suiteLabel: "Extraction", diffResult: diffResult)
                if !diffResult.passed {
                    extractionGateFailed = true
                }
            } catch {
                printError("Failed to load baseline report: \(error.localizedDescription)")
                exit(1)
            }
        }

        if triageGateFailed || extractionGateFailed {
            exit(1)
        }
    }

    private static func runTriageSuite(
        cases: [ExtractionEvalCase],
        analyzer: OfferIntelligenceEngine,
        settings: AppSettings,
        engineMode: AIEngineMode,
        backendLabel: String,
        clock: ContinuousClock
    ) async -> EvalTriageMetricsReport {
        let maxCount = engineMode == .cloudAPI ? settings.clampedCloudBatchSize : 6
        let maxChars = engineMode == .cloudAPI ? settings.cloudBatchMaxChars : 1200
        // Bucket eval cases by inferred `ChannelProfile` to mirror production's per-channel KV-cached triage pools.
        let chunks: [(ChannelProfile, [ExtractionEvalCase])] = ChannelProfile.allCases.flatMap { profile in
            let bucket = cases.filter {
                ChannelProfile.infer(sourceKind: $0.sourceKind, text: $0.text) == profile
            }
            guard !bucket.isEmpty else { return [(ChannelProfile, [ExtractionEvalCase])]() }
            return TriageBatchChunker.makeDenseChunks(
                items: bucket,
                maxCount: maxCount,
                maxChars: maxChars,
                textLength: { $0.text.count }
            ).map { (profile, $0) }
        }

        var preds: [EvalTriagePrediction] = []
        preds.reserveCapacity(cases.count)
        var batchFallbackCount = 0
        var fallbackItemCount = 0

        for (profile, chunk) in chunks {
            let triageItems = chunk.map { (sender: $0.sender, text: $0.text) }
            let start = clock.now
            let outcome = await analyzer.triageChunk(
                items: triageItems,
                settings: settings,
                overrideMode: engineMode,
                recallExamples: [],
                channelProfile: profile
            )
            let elapsedMs = durationToMilliseconds(start.duration(to: clock.now))
            let perItemMs = chunk.isEmpty ? 0.0 : elapsedMs / Double(chunk.count)
            if outcome.batchDidFallback {
                batchFallbackCount += 1
            }
            fallbackItemCount += outcome.fallbackItemCount

            for (idx, evalCase) in chunk.enumerated() {
                if idx < outcome.results.count {
                    switch outcome.results[idx] {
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

        return EvalScorer.scoreTriage(
            cases: cases,
            predictions: preds,
            backend: backendLabel,
            batchCount: chunks.count,
            batchFallbackCount: batchFallbackCount,
            fallbackItemCount: fallbackItemCount
        )
    }

    private static func runMultiOfferSuite(
        fixtureURL: URL,
        fixtureDir: URL,
        analyzer: OfferIntelligenceEngine,
        settings: AppSettings,
        engineMode: AIEngineMode,
        backendLabel: String,
        concurrency: Int,
        outputPath: String?,
        baselinePath: String?,
        clock: ContinuousClock
    ) async {
        let cases: [MultiOfferEvalCase]
        do {
            cases = try EvalFixtureLoader.loadMultiOfferCases(from: fixtureURL)
        } catch {
            printError("Failed to load multi_offer fixture: \(error.localizedDescription)")
            exit(1)
        }

        let effectiveConcurrency = (engineMode == .cloudAPI) ? concurrency : 1
        let wallStart = clock.now
        print("Running \(cases.count) multi_offer cases on backend '\(backendLabel)' (concurrency=\(effectiveConcurrency))...")

        var ordered = Array<MultiOfferEvalPrediction?>(repeating: nil, count: cases.count)
        let settingsSnapshot = settings
        await withTaskGroup(of: (Int, MultiOfferEvalPrediction).self) { group in
            var nextIndex = 0
            func enqueueNext() {
                guard nextIndex < cases.count else { return }
                let idx = nextIndex
                let evalCase = cases[idx]
                nextIndex += 1
                group.addTask {
                    let imageURLs = evalCase.imageRelativePaths.map {
                        EvalFixtureLoader.resolveImageURL(relativePath: $0, fixtureDirectory: fixtureDir)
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
                        let decisions = try await analyzer.decideMultiple(
                            input: input,
                            activeDealsProvider: { _, _ in [] },
                            settings: settingsSnapshot,
                            overrideMode: engineMode
                        )
                        let results = decisions.map(\.asDealAnalysisResult)
                        let latencyMs = durationToMilliseconds(start.duration(to: clock.now))
                        return (idx, MultiOfferEvalPrediction(caseID: evalCase.id, results: results, latencyMs: latencyMs))
                    } catch {
                        let latencyMs = durationToMilliseconds(start.duration(to: clock.now))
                        return (idx, MultiOfferEvalPrediction(
                            caseID: evalCase.id,
                            offers: [],
                            latencyMs: latencyMs,
                            errorMessage: error.localizedDescription
                        ))
                    }
                }
            }
            for _ in 0..<min(effectiveConcurrency, cases.count) {
                enqueueNext()
            }
            for await (idx, pred) in group {
                ordered[idx] = pred
                enqueueNext()
            }
        }

        let wallSec = durationToMilliseconds(wallStart.duration(to: clock.now)) / 1000.0
        print(String(format: "  Wall-clock total: %.1f s (effective %.2f s/case)", wallSec, wallSec / Double(max(1, cases.count))))

        let predictions = ordered.compactMap { $0 }
        let report = EvalScorer.scoreMultiOffer(cases: cases, predictions: predictions, backend: backendLabel)
        printMultiOfferSummary(report)

        if let outputPath {
            let outURL = URL(fileURLWithPath: outputPath)
            do {
                try FileManager.default.createDirectory(at: outURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                try EvalFixtureLoader.writeMultiOfferReport(report, to: outURL)
                print("Multi-offer report written to \(outURL.path)")
            } catch {
                printError("Failed to write multi-offer report: \(error.localizedDescription)")
                exit(1)
            }
        }

        if let baselinePath {
            do {
                let baseline = try EvalFixtureLoader.loadMultiOfferReport(from: URL(fileURLWithPath: baselinePath))
                let diffResult = RegressionDiffer.diffMultiOffer(baseline: baseline, candidate: report)
                print("")
                printDiff(baselineBackend: baseline.backend, candidateBackend: report.backend, suiteLabel: "Multi-Offer", diffResult: diffResult)
                if !diffResult.passed {
                    exit(1)
                }
            } catch {
                printError("Failed to load multi-offer baseline: \(error.localizedDescription)")
                exit(1)
            }
        }
    }

    private static func runGrayZoneSuite(
        fixtureURL: URL,
        analyzer: OfferIntelligenceEngine,
        settings: AppSettings,
        engineMode: AIEngineMode,
        backendLabel: String,
        concurrency: Int,
        outputPath: String?,
        baselinePath: String?,
        clock: ContinuousClock
    ) async {
        let cases: [GrayZoneEvalCase]
        do {
            cases = try EvalFixtureLoader.loadGrayZoneCases(from: fixtureURL)
        } catch {
            printError("Failed to load gray_zone fixture: \(error.localizedDescription)")
            exit(1)
        }

        var settingsSnapshot = settings
        settingsSnapshot.aiEngineMode = engineMode
        let effectiveConcurrency = (engineMode == .cloudAPI) ? concurrency : 1
        let wallStart = clock.now
        print("Running \(cases.count) gray_zone cases on backend '\(backendLabel)' (concurrency=\(effectiveConcurrency))...")

        var ordered = Array<GrayZoneEvalPrediction?>(repeating: nil, count: cases.count)
        let frozenSettings = settingsSnapshot
        await withTaskGroup(of: (Int, GrayZoneEvalPrediction).self) { group in
            var nextIndex = 0
            func enqueueNext() {
                guard nextIndex < cases.count else { return }
                let idx = nextIndex
                let evalCase = cases[idx]
                nextIndex += 1
                group.addTask {
                    let existingItem = evalCase.existing.toDealItem()
                    let candidateItem = evalCase.candidate.toDealItem()
                    let existingCard = ActiveDealContextCard(alias: "D1", from: existingItem)
                    let candidateText: String = {
                        let raw = candidateItem.rawText.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !raw.isEmpty { return raw }
                        return "【\(candidateItem.issuerName)】\(candidateItem.title) \(candidateItem.benefitSummary)"
                    }()
                    let candidateInput = DealAnalysisInput(
                        sender: candidateItem.sender.isEmpty ? candidateItem.issuerName : candidateItem.sender,
                        text: candidateText,
                        receivedAt: candidateItem.discoveredAt,
                        sourceKind: candidateItem.sourceKind,
                        channelProfile: .manual,
                        activeDealContexts: [existingCard]
                    )
                    let start = clock.now
                    let isSame: Bool
                    if let envelope = try? await analyzer.decide(
                        input: candidateInput,
                        activeDeals: [existingCard],
                        scope: .automatic,
                        settings: frozenSettings,
                        overrideMode: engineMode
                    ) {
                        switch envelope.decision {
                        case .mergeInto(let id, _, _, _),
                             .progressUpdate(let id, _, _),
                             .completeAndReward(let id, _, _, _):
                            isSame = (id == existingItem.id)
                        case .createNew, .reject:
                            isSame = false
                        }
                    } else {
                        isSame = false
                    }
                    let latencyMs = durationToMilliseconds(start.duration(to: clock.now))
                    return (idx, GrayZoneEvalPrediction(caseID: evalCase.id, predictedSameOffer: isSame, latencyMs: latencyMs))
                }
            }
            for _ in 0..<min(effectiveConcurrency, cases.count) {
                enqueueNext()
            }
            for await (idx, pred) in group {
                ordered[idx] = pred
                enqueueNext()
            }
        }

        let wallSec = durationToMilliseconds(wallStart.duration(to: clock.now)) / 1000.0
        print(String(format: "  Wall-clock total: %.1f s (effective %.2f s/case)", wallSec, wallSec / Double(max(1, cases.count))))

        let predictions = ordered.compactMap { $0 }
        let report = EvalScorer.scoreGrayZone(cases: cases, predictions: predictions, backend: backendLabel)
        printGrayZoneSummary(report)

        if let outputPath {
            let outURL = URL(fileURLWithPath: outputPath)
            do {
                try FileManager.default.createDirectory(at: outURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                try EvalFixtureLoader.writeGrayZoneReport(report, to: outURL)
                print("Gray-zone report written to \(outURL.path)")
            } catch {
                printError("Failed to write gray-zone report: \(error.localizedDescription)")
                exit(1)
            }
        }

        if let baselinePath {
            do {
                let baseline = try EvalFixtureLoader.loadGrayZoneReport(from: URL(fileURLWithPath: baselinePath))
                let diffResult = RegressionDiffer.diffGrayZone(baseline: baseline, candidate: report)
                print("")
                printDiff(baselineBackend: baseline.backend, candidateBackend: report.backend, suiteLabel: "Gray-Zone Dedup", diffResult: diffResult)
                if !diffResult.passed {
                    exit(1)
                }
            } catch {
                printError("Failed to load gray-zone baseline: \(error.localizedDescription)")
                exit(1)
            }
        }
    }

    private static func runStateMachineSuite(
        fixtureURL: URL,
        analyzer: OfferIntelligenceEngine,
        settings: AppSettings,
        engineMode: AIEngineMode,
        backendLabel: String,
        concurrency: Int,
        outputPath: String?,
        baselinePath: String?,
        clock: ContinuousClock
    ) async {
        let cases: [StateMachineEvalCase]
        do {
            cases = try EvalFixtureLoader.loadStateMachineCases(from: fixtureURL)
        } catch {
            printError("Failed to load state_machine fixture: \(error.localizedDescription)")
            exit(1)
        }

        let effectiveConcurrency = (engineMode == .cloudAPI) ? max(1, concurrency) : 1
        print("Running \(cases.count) state_machine cases on backend '\(backendLabel)' (concurrency=\(effectiveConcurrency))...")
        let wallStart = clock.now
        var ordered = Array<StateMachineEvalPrediction?>(repeating: nil, count: cases.count)
        let settingsSnapshot = settings

        await withTaskGroup(of: (Int, StateMachineEvalPrediction).self) { group in
            var nextIndex = 0
            func enqueueNext() {
                guard nextIndex < cases.count else { return }
                let idx = nextIndex
                let c = cases[idx]
                nextIndex += 1
                group.addTask {
                    let input = DealAnalysisInput(
                        sender: c.sender,
                        text: c.text,
                        imageURLs: [],
                        receivedAt: c.receivedAt,
                        sourceKind: c.sourceKind,
                        activeDealContexts: c.activeDeals
                    )
                    let start = clock.now
                    do {
                        let env = try await analyzer.decide(
                            input: input,
                            activeDeals: c.activeDeals,
                            settings: settingsSnapshot,
                            overrideMode: engineMode
                        )
                        let ms = durationToMilliseconds(start.duration(to: clock.now))
                        return (idx, StateMachineEvalPrediction(caseID: c.id, envelope: env, latencyMs: ms))
                    } catch {
                        let ms = durationToMilliseconds(start.duration(to: clock.now))
                        return (idx, StateMachineEvalPrediction(
                            caseID: c.id,
                            action: .reject,
                            latencyMs: ms,
                            errorMessage: error.localizedDescription
                        ))
                    }
                }
            }
            for _ in 0..<min(effectiveConcurrency, cases.count) { enqueueNext() }
            for await (idx, pred) in group {
                ordered[idx] = pred
                enqueueNext()
            }
        }

        let wallSec = durationToMilliseconds(wallStart.duration(to: clock.now)) / 1000.0
        print(String(format: "  Wall-clock total: %.1f s (effective %.2f s/case)", wallSec, wallSec / Double(max(1, cases.count))))

        let predictions = ordered.compactMap { $0 }
        let report = EvalScorer.evaluateStateMachine(cases: cases, predictions: predictions, backend: backendLabel)
        let tgtStr = report.targetAliasAccuracy.map { String(format: "%.4f", $0) } ?? "N/A"
        print("State-Machine Summary [\(report.backend)]")
        print("  Cases: \(report.evaluatedCases)/\(report.totalCases) (InfraErr=\(report.infraErrorCount))")
        print(String(format: "  Action Accuracy       : %.4f", report.actionAccuracy))
        print("  Target Alias Accuracy : \(tgtStr)")
        print(String(format: "  Exact Transition Rate : %.4f", report.exactTransitionRate))
        print(String(format: "  Latency (avg/p50/p95) : %.1f / %.1f / %.1f ms", report.avgLatencyMs, report.p50LatencyMs, report.p95LatencyMs))
        let failed = report.diagnostics.filter { !$0.passed }
        if !failed.isEmpty {
            print("Failed cases (\(failed.count)):")
            for f in failed {
                print("  - \(f.caseID): \(f.reasons.joined(separator: "; "))")
            }
        }

        if let outputPath {
            let outURL = URL(fileURLWithPath: outputPath)
            do {
                try EvalFixtureLoader.writeStateMachineReport(report, to: outURL)
                print("State-machine report written to \(outURL.path)")
            } catch {
                printError("Failed to write state_machine report: \(error.localizedDescription)")
                exit(1)
            }
        }

        if let baselinePath {
            do {
                let baseline = try EvalFixtureLoader.loadStateMachineReport(from: URL(fileURLWithPath: baselinePath))
                let diffResult = EvalScorer.compareStateMachine(baseline: baseline, candidate: report)
                print("")
                printDiff(baselineBackend: baseline.backend, candidateBackend: report.backend, suiteLabel: "State Machine", diffResult: diffResult)
                if !diffResult.passed {
                    exit(1)
                }
            } catch {
                printError("Failed to compare state_machine baseline: \(error.localizedDescription)")
                exit(1)
            }
        }
    }

    private static func runProgressSuite(
        fixtureURL: URL,
        fixtureDir: URL,
        analyzer: OfferIntelligenceEngine,
        settings: AppSettings,
        engineMode: AIEngineMode,
        backendLabel: String,
        concurrency: Int,
        outputPath: String?,
        baselinePath: String?,
        clock: ContinuousClock
    ) async {
        let cases: [ProgressEvalCase]
        do {
            cases = try EvalFixtureLoader.loadProgressCases(from: fixtureURL)
        } catch {
            printError("Failed to load progress fixture: \(error.localizedDescription)")
            exit(1)
        }

        var settingsSnapshot = settings
        settingsSnapshot.aiEngineMode = engineMode
        let effectiveConcurrency = (engineMode == .cloudAPI) ? concurrency : 1
        let wallStart = clock.now
        print("Running \(cases.count) progress cases on backend '\(backendLabel)' (concurrency=\(effectiveConcurrency))...")

        var ordered = Array<ProgressEvalPrediction?>(repeating: nil, count: cases.count)
        let frozenSettings = settingsSnapshot
        await withTaskGroup(of: (Int, ProgressEvalPrediction).self) { group in
            var nextIndex = 0
            func enqueueNext() {
                guard nextIndex < cases.count else { return }
                let idx = nextIndex
                let evalCase = cases[idx]
                nextIndex += 1
                group.addTask {
                    let campaignDeal = evalCase.campaign.toDealItem()
                    let imageURLs = evalCase.imageRelativePaths.map {
                        EvalFixtureLoader.resolveImageURL(relativePath: $0, fixtureDirectory: fixtureDir)
                    }
                    let targetCard = ActiveDealContextCard(alias: "D1", from: campaignDeal)
                    let progressInput = DealAnalysisInput(
                        sender: campaignDeal.sender,
                        text: evalCase.text,
                        imageURLs: imageURLs,
                        receivedAt: Date(),
                        sourceKind: imageURLs.isEmpty ? .manualPaste : .manualImage,
                        channelProfile: .manual,
                        activeDealContexts: [targetCard]
                    )
                    let start = clock.now
                    do {
                        let envelope = try await analyzer.decide(
                            input: progressInput,
                            activeDeals: [targetCard],
                            scope: .targetedProgress(targetCard),
                            settings: frozenSettings,
                            overrideMode: engineMode
                        )
                        let result: ProgressUpdateResult
                        if case .progressUpdate(_, _, let snapshot) = envelope.decision {
                            result = snapshot.asProgressUpdateResult
                        } else {
                            result = ProgressUpdateResult(
                                currentValue: nil,
                                targetValue: nil,
                                isCompleted: false,
                                summaryNote: envelope.asDealAnalysisResult.reason
                            )
                        }
                        let latencyMs = durationToMilliseconds(start.duration(to: clock.now))
                        return (idx, ProgressEvalPrediction(caseID: evalCase.id, result: result, latencyMs: latencyMs))
                    } catch {
                        let latencyMs = durationToMilliseconds(start.duration(to: clock.now))
                        return (idx, ProgressEvalPrediction(
                            caseID: evalCase.id,
                            latencyMs: latencyMs,
                            errorMessage: error.localizedDescription
                        ))
                    }
                }
            }
            for _ in 0..<min(effectiveConcurrency, cases.count) {
                enqueueNext()
            }
            for await (idx, pred) in group {
                ordered[idx] = pred
                enqueueNext()
            }
        }

        let wallSec = durationToMilliseconds(wallStart.duration(to: clock.now)) / 1000.0
        print(String(format: "  Wall-clock total: %.1f s (effective %.2f s/case)", wallSec, wallSec / Double(max(1, cases.count))))

        let predictions = ordered.compactMap { $0 }
        let report = EvalScorer.scoreProgress(cases: cases, predictions: predictions, backend: backendLabel)
        printProgressSummary(report)

        if let outputPath {
            let outURL = URL(fileURLWithPath: outputPath)
            do {
                try FileManager.default.createDirectory(at: outURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                try EvalFixtureLoader.writeProgressReport(report, to: outURL)
                print("Progress report written to \(outURL.path)")
            } catch {
                printError("Failed to write progress report: \(error.localizedDescription)")
                exit(1)
            }
        }

        if let baselinePath {
            do {
                let baseline = try EvalFixtureLoader.loadProgressReport(from: URL(fileURLWithPath: baselinePath))
                let diffResult = RegressionDiffer.diffProgress(baseline: baseline, candidate: report)
                print("")
                printDiff(baselineBackend: baseline.backend, candidateBackend: report.backend, suiteLabel: "Progress Update", diffResult: diffResult)
                if !diffResult.passed {
                    exit(1)
                }
            } catch {
                printError("Failed to load progress baseline: \(error.localizedDescription)")
                exit(1)
            }
        }
    }

    private static func runHarvest(args: [String]) async {
        var dbPath: String?
        var outputPath: String?
        var limit = 200
        var dedupPaths: [String] = []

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
            case "--db":
                dbPath = requireValue(arg)
            case "--output", "-o":
                outputPath = requireValue(arg)
            case "--limit":
                let raw = requireValue(arg)
                guard let parsed = Int(raw), parsed > 0 else {
                    printError("Invalid --limit value '\(raw)'. Expected positive integer.")
                    exit(1)
                }
                limit = parsed
            case "--dedup-against":
                dedupPaths.append(requireValue(arg))
            default:
                printError("Unknown option for harvest: \(arg)")
                exit(1)
            }
        }

        guard let outputPath else {
            printError("Usage: DealRadarEval harvest [--db <path>] --output <draft.jsonl> [--limit N] [--dedup-against <existing.jsonl>...]")
            exit(1)
        }

        do {
            let dbURL: URL
            if let dbPath {
                dbURL = URL(fileURLWithPath: dbPath)
                guard FileManager.default.fileExists(atPath: dbURL.path) else {
                    printError("Database not found at \(dbURL.path)")
                    exit(1)
                }
            } else {
                dbURL = try DatabaseContainer.defaultDatabaseURL()
            }

            let repository = try DealRepository(databaseURL: dbURL)
            let dedupURLs = dedupPaths.map { URL(fileURLWithPath: $0) }
            let result = try await EvalHarvester.harvestFromRepository(
                repository,
                limit: limit,
                dedupAgainstURLs: dedupURLs
            )

            let outURL = URL(fileURLWithPath: outputPath)
            try FileManager.default.createDirectory(at: outURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try EvalFixtureLoader.writeExtractionCases(result.cases, to: outURL)

            print("Harvest Summary (db=\(dbURL.path))")
            print("  Feedback records read : \(result.totalRecordsRead)")
            print("  Cascade disagreements : \(result.cascadeDisagreementsRead)")
            print("  Harvested draft cases : \(result.cases.count)")
            print("  Skipped duplicates    : \(result.skippedDuplicateCount)")
            print("  Skipped empty         : \(result.skippedEmptyCount)")
            print("  Skipped residual PII  : \(result.skippedResidualPIICount)")
            for detail in result.residualPIIDetails {
                printError("  [PII skipped] \(detail)")
            }
            print("Draft fixture written to \(outURL.path)")
        } catch {
            printError("Harvest failed: \(error.localizedDescription)")
            exit(1)
        }
    }

    // MARK: - Formatting Helpers

    private static func makeBackendLabel(
        engineMode: AIEngineMode,
        modelName: String?,
        reasoningEffort: String?,
        thinkingBudget: Int?
    ) -> String {
        guard engineMode == .cloudAPI, let modelName, !modelName.isEmpty else {
            return engineMode.rawValue
        }
        if let budget = thinkingBudget, budget > 0 {
            return "\(engineMode.rawValue):\(modelName)(b\(budget))"
        }
        if let effort = reasoningEffort, !effort.isEmpty {
            return "\(engineMode.rawValue):\(modelName)(\(effort))"
        }
        return "\(engineMode.rawValue):\(modelName)"
    }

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
        print(String(format: "  Batch Fallback Rate            : %.4f (%d/%d batches, %d items)", report.batchFallbackRate, report.batchFallbackCount, report.batchCount, report.fallbackItemCount))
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
        print("  RegionScope Accuracy           : \(fmtOpt(report.regionScopeAccuracy))")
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
        print("  NeedsReview Rate / Err Capture : \(fmtOpt(report.needsReviewRate)) / \(fmtOpt(report.needsReviewErrorCaptureRate))")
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

    private static func printMultiOfferSummary(_ report: MultiOfferMetricsReport) {
        print("Multi-Offer Summary [\(report.backend)]")
        print("  Cases: \(report.evaluatedCases)/\(report.totalCases) (ExpectedOffers=\(report.totalExpectedOffers), PredictedOffers=\(report.totalPredictedOffers), Matched=\(report.matchedOffers), InfraErr=\(report.infraErrorCount))")
        print(String(format: "  Offer Precision / Recall / F1  : %.4f / %.4f / %.4f", report.offerPrecision, report.offerRecall, report.offerF1))
        print(String(format: "  Exact Count / Over / Under     : %.4f / %.4f / %.4f", report.exactCountMatchRate, report.overSplitRate, report.underSplitRate))
        print("  Action Recall                  : \(fmtOpt(report.actionRecall))")
        print("  Action Hallucination Rate      : \(fmtOpt(report.actionHallucinationRate))")
        print("  Cross-Offer Pollution Rate     : \(fmtOpt(report.crossOfferPollutionRate))")
        print(String(format: "  Latency (avg / p50 / p95)      : %.1f / %.1f / %.1f ms", report.avgLatencyMs, report.p50LatencyMs, report.p95LatencyMs))

        let failedCases = report.diagnostics.filter { !$0.passed }
        if !failedCases.isEmpty {
            print("Failed cases (\(failedCases.count)):")
            for diag in failedCases {
                print("  - \(diag.caseID) (exp=\(diag.expectedOfferCount), pred=\(diag.predictedOfferCount)): \(diag.reasons.joined(separator: "; "))")
            }
        }
    }

    private static func printGrayZoneSummary(_ report: GrayZoneMetricsReport) {
        print("Gray-Zone Dedup Summary [\(report.backend)]")
        print("  Cases: \(report.evaluatedCases)/\(report.totalCases) (TP=\(report.truePositives), FP=\(report.falsePositives), TN=\(report.trueNegatives), FN=\(report.falseNegatives), InfraErr=\(report.infraErrorCount))")
        print(String(format: "  Precision / Recall / F1        : %.4f / %.4f / %.4f", report.precision, report.recall, report.f1))
        print(String(format: "  False Merge Rate (FP/(TN+FP))  : %.4f", report.falseMergeRate))
        print(String(format: "  Latency (avg / p50 / p95)      : %.1f / %.1f / %.1f ms", report.avgLatencyMs, report.p50LatencyMs, report.p95LatencyMs))

        let failedCases = report.diagnostics.filter { !$0.passed }
        if !failedCases.isEmpty {
            print("Failed cases (\(failedCases.count)):")
            for diag in failedCases {
                print("  - \(diag.caseID): \(diag.reasons.joined(separator: "; "))")
            }
        }
    }

    private static func printProgressSummary(_ report: ProgressMetricsReport) {
        print("Progress Update Summary [\(report.backend)]")
        print("  Cases: \(report.evaluatedCases)/\(report.totalCases) (InfraErr=\(report.infraErrorCount))")
        print("  Current Value Accuracy         : \(fmtOpt(report.currentValueAccuracy))")
        print("  Target Value Accuracy          : \(fmtOpt(report.targetValueAccuracy))")
        print(String(format: "  Completion Accuracy            : %.4f", report.completionAccuracy))
        print(String(format: "  Exact All-Fields Rate          : %.4f", report.exactAllFieldsRate))
        print(String(format: "  Latency (avg / p50 / p95)      : %.1f / %.1f / %.1f ms", report.avgLatencyMs, report.p50LatencyMs, report.p95LatencyMs))

        let failedCases = report.diagnostics.filter { !$0.passed }
        if !failedCases.isEmpty {
            print("Failed cases (\(failedCases.count)):")
            for diag in failedCases {
                print("  - \(diag.caseID): \(diag.reasons.joined(separator: "; "))")
            }
        }
    }

    private static func printDiff(
        baselineBackend: String,
        candidateBackend: String,
        suiteLabel: String,
        diffResult: RegressionDiffResult
    ) {
        print("\(suiteLabel) Regression Diff (baseline=\(baselineBackend) vs candidate=\(candidateBackend))")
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

    private static func runAblate(args: [String]) {
        var fixturePath: String?
        var rawPaths: [String] = []
        var outputPath: String?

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
            case "--raw":
                rawPaths.append(requireValue(arg))
            case "--output", "--out":
                outputPath = requireValue(arg)
            default:
                if !arg.hasPrefix("-") && fixturePath == nil {
                    fixturePath = arg
                    i += 1
                } else {
                    printError("Unknown option for ablate: \(arg)")
                    exit(1)
                }
            }
        }

        guard let fixturePath, !rawPaths.isEmpty else {
            printError("Usage: DealRadarEval ablate <fixture.jsonl> --raw <raw1.json> [--raw <raw2.json> ...] [--output <report.json>]")
            exit(1)
        }

        let fixtureURL = URL(fileURLWithPath: fixturePath)
        let cases: [ExtractionEvalCase]
        let recordings: [RawExtractionRecordingFile]
        do {
            cases = try EvalFixtureLoader.loadExtractionCases(from: fixtureURL)
            recordings = try rawPaths.map { try EvalAblationRunner.loadRecording(from: URL(fileURLWithPath: $0)) }
        } catch {
            printError("Failed to load ablation inputs: \(error.localizedDescription)")
            exit(1)
        }

        let report = EvalAblationRunner.runMultiModelAblation(
            fixtureName: fixtureURL.lastPathComponent,
            cases: cases,
            recordings: recordings
        )

        printAblationReport(report)

        if let outputPath {
            let outURL = URL(fileURLWithPath: outputPath)
            do {
                try FileManager.default.createDirectory(at: outURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                try EvalAblationRunner.writeAblationReport(report, to: outURL)
                print("Rule ablation report written to \(outURL.path)")
            } catch {
                printError("Failed to write ablation report: \(error.localizedDescription)")
                exit(1)
            }
        }
    }

    private static func printAblationReport(_ report: EvalRuleAblationReport) {
        print("Rule Ablation Report — Fixture: \(report.fixtureName)")
        print(String(repeating: "=", count: 90))
        for model in report.models {
            let base = model.allEnabled
            let bare = model.bareMinimum
            print(String(
                format: "Model: %@ (%@) | all_enabled: %d/%d pass (F1=%.4f) | bare_minimum: %d/%d pass (Δpass=%+d, ΔF1=%+.4f)",
                model.backend,
                model.isEdge3BBackend ? "edge-3B" : "larger-model",
                base.passedCases,
                base.totalEvaluated,
                base.dealF1,
                bare.metrics.passedCases,
                bare.metrics.totalEvaluated,
                bare.deltaPassedCases,
                bare.deltaDealF1
            ))
            for loo in model.leaveOneOut where loo.hasMeaningfulRegression || loo.hasMeaningfulImprovement {
                let ruleName = loo.disabledRules.first?.rawValue ?? loo.variantName
                var details: [String] = [String(format: "Δpass=%+d ΔF1=%+.4f", loo.deltaPassedCases, loo.deltaDealF1)]
                if let d = loo.deltaOfferKindAccuracy, abs(d) >= 0.0005 { details.append(String(format: "Δkind=%+.4f", d)) }
                if let d = loo.deltaIssuerAccuracy, abs(d) >= 0.0005 { details.append(String(format: "Δissuer=%+.4f", d)) }
                if let d = loo.deltaActionRecall, abs(d) >= 0.0005 { details.append(String(format: "Δact=%+.4f", d)) }
                if let d = loo.deltaExpireAccuracy, abs(d) >= 0.0005 { details.append(String(format: "Δexp=%+.4f", d)) }
                if let d = loo.deltaCampaignTargetAccuracy, abs(d) >= 0.0005 { details.append(String(format: "Δtgt=%+.4f", d)) }
                if !loo.regressedCaseIDs.isEmpty { details.append("regressed=[\(loo.regressedCaseIDs.joined(separator: ","))]") }
                if !loo.improvedCaseIDs.isEmpty { details.append("improved=[\(loo.improvedCaseIDs.joined(separator: ","))]") }
                print("  - without \(ruleName): \(details.joined(separator: " | "))")
            }
        }
        print(String(repeating: "-", count: 90))
        print("Cross-Model Rule Verdicts:")
        for v in report.ruleVerdicts {
            let line = String(
                format: "  [%-21@] %-34@ regressed=%d improved=%d",
                v.verdict.rawValue as NSString,
                v.rule.rawValue as NSString,
                v.regressedModels.count,
                v.improvedModels.count
            )
            print(line)
        }
        print(String(repeating: "=", count: 90))
    }

    // MARK: - Benchmark Matrix (`bench`) & Cross-Model Leaderboard (`compare`)

    private static func runBench(args: [String]) {
        var configPath = "EvalFixtures/models.json"
        var modelsSpec: String?
        var suitesSpec = "fast"
        var outDirPath: String?
        var baselinesDirOverride: String?
        var recordRaw = false
        var enableGate = false
        var listModels = false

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
            case "--config":
                configPath = requireValue(arg)
            case "--models":
                modelsSpec = requireValue(arg)
            case "--suites":
                suitesSpec = requireValue(arg)
            case "--out", "--output":
                outDirPath = requireValue(arg)
            case "--baselines-dir":
                baselinesDirOverride = requireValue(arg)
            case "--record-raw":
                recordRaw = true
                i += 1
            case "--gate":
                enableGate = true
                i += 1
            case "--list-models":
                listModels = true
                i += 1
            default:
                printError("Unknown option for bench: \(arg)")
                exit(1)
            }
        }

        let config: EvalBenchConfig
        do {
            config = try EvalBenchConfig.load(from: URL(fileURLWithPath: configPath))
        } catch {
            printError("Failed to load model config '\(configPath)': \(error.localizedDescription)")
            exit(1)
        }

        if listModels {
            print("Available model profiles in \(configPath):")
            for p in config.profiles {
                let modelStr = p.model ?? p.backend.rawValue
                let baseStr = p.baselinePrefix.map { " [baseline: \($0)]" } ?? ""
                print("  - \(p.id) (\(p.displayName)) | \(p.backend.rawValue) / \(modelStr) | concurrency=\(p.concurrency)\(baseStr)")
            }
            return
        }

        let selectedProfiles: [EvalModelProfile]
        if let modelsSpec {
            let requestedIDs = modelsSpec
                .split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            if requestedIDs == ["all"] {
                selectedProfiles = config.profiles
            } else {
                var matched: [EvalModelProfile] = []
                for reqID in requestedIDs {
                    guard let profile = config.profiles.first(where: { $0.id == reqID }) else {
                        let available = config.profiles.map(\.id).joined(separator: ", ")
                        printError("Unknown model profile '\(reqID)'. Available: \(available)")
                        exit(1)
                    }
                    matched.append(profile)
                }
                selectedProfiles = matched
            }
        } else {
            // Default to local profiles with baselines if `--models` omitted.
            selectedProfiles = config.profiles.filter { $0.baselinePrefix != nil }
        }

        guard !selectedProfiles.isEmpty else {
            printError("No model profiles selected. Pass --models <id1,id2> or --list-models.")
            exit(1)
        }

        let suites: [EvalSuiteTarget]
        do {
            suites = try EvalSuiteTarget.resolve(suitesSpec)
        } catch {
            printError(error.localizedDescription)
            exit(1)
        }

        let timestampFmt = DateFormatter()
        timestampFmt.dateFormat = "yyyyMMdd_HHmmss"
        let resolvedOutDir = outDirPath ?? "/tmp/dealradar-bench-\(timestampFmt.string(from: Date()))"
        let outURL = URL(fileURLWithPath: resolvedOutDir, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: outURL, withIntermediateDirectories: true)
        } catch {
            printError("Failed to create output directory '\(resolvedOutDir)': \(error.localizedDescription)")
            exit(1)
        }

        let baselinesDir = baselinesDirOverride ?? config.baselinesDir
        let executablePath = CommandLine.arguments[0]

        // Hold a macOS idle-sleep prevention assertion for the entire serial matrix so local GPU runs never stall.
        let sleepAssertion = EvalSleepAssertion(reason: "DealRadarEval bench matrix (\(selectedProfiles.count) models x \(suites.count) suites)")
        defer { sleepAssertion.release() }

        print("Starting DealRadarEval Bench Matrix")
        print("  Models (\(selectedProfiles.count), strictly serial): \(selectedProfiles.map(\.id).joined(separator: ", "))")
        print("  Suites (\(suites.count)): \(suites.map(\.shortLabel).joined(separator: ", "))")
        print("  Output: \(outURL.path)")
        if recordRaw { print("  Raw Recording: ENABLED (extraction suites)") }
        if enableGate { print("  Regression Gate: ENABLED (baselines: \(baselinesDir))") }
        print("")

        var cells: [BenchCellResult] = []
        var producedReportURLs: [URL] = []
        let totalSteps = selectedProfiles.count * suites.count
        var stepIdx = 0

        for profile in selectedProfiles {
            for suite in suites {
                stepIdx += 1
                let fixturePath = URL(fileURLWithPath: config.fixturesDir)
                    .appendingPathComponent(suite.fixtureFilename).path
                let safeProfileID = profile.id.replacingOccurrences(of: "/", with: "_")
                let reportPath = outURL.appendingPathComponent("\(safeProfileID)_\(suite.rawValue).json").path
                let rawPath: String? = (recordRaw && suite.supportsRawRecording)
                    ? outURL.appendingPathComponent("\(safeProfileID)_\(suite.rawValue)_raw.json").path
                    : nil

                var resolvedBaselinePath: String?
                if enableGate, let prefix = profile.baselinePrefix {
                    let candidate = URL(fileURLWithPath: baselinesDir)
                        .appendingPathComponent("\(prefix)_\(suite.rawValue).json").path
                    if FileManager.default.fileExists(atPath: candidate) {
                        resolvedBaselinePath = candidate
                    }
                }

                var childArgs = [
                    "run",
                    "--fixture", fixturePath,
                    "--suite", suite.cliSuiteArgument,
                    "--backend", profile.backend.rawValue,
                    "--concurrency", String(profile.concurrency),
                    "--output", reportPath
                ]
                if let provider = profile.provider {
                    childArgs += ["--provider", provider.rawValue]
                }
                if let baseURL = profile.baseURL {
                    childArgs += ["--base-url", baseURL]
                }
                if let model = profile.model {
                    childArgs += ["--model", model]
                }
                if let effort = profile.reasoningEffort {
                    childArgs += ["--reasoning-effort", effort]
                }
                if let budget = profile.thinkingBudget {
                    childArgs += ["--thinking-budget", String(budget)]
                }
                if let rawPath {
                    childArgs += ["--record-raw", rawPath]
                }
                if let resolvedBaselinePath {
                    childArgs += ["--baseline", resolvedBaselinePath]
                }

                print("[\(stepIdx)/\(totalSteps)] \(profile.displayName) × \(suite.shortLabel)...")
                fflush(stdout)
                let start = ContinuousClock.now
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: executablePath)
                proc.arguments = childArgs

                var childEnv = ProcessInfo.processInfo.environment
                childEnv.removeValue(forKey: "DEALRADAR_OPENAI_REASONING_EFFORT")
                childEnv.removeValue(forKey: "DEALRADAR_OPENAI_THINKING_BUDGET")
                if let keyEnv = profile.apiKeyEnvVar,
                   let val = childEnv[keyEnv]?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !val.isEmpty {
                    childEnv["DEALRADAR_API_KEY"] = val
                }
                proc.environment = childEnv

                do {
                    try proc.run()
                    proc.waitUntilExit()
                } catch {
                    printError("Failed to launch child eval process: \(error.localizedDescription)")
                    exit(1)
                }
                let elapsedSec = durationToMilliseconds(start.duration(to: .now)) / 1000.0
                let code = proc.terminationStatus
                if FileManager.default.fileExists(atPath: reportPath) {
                    producedReportURLs.append(URL(fileURLWithPath: reportPath))
                }
                cells.append(BenchCellResult(
                    profileID: profile.id,
                    suite: suite,
                    reportPath: reportPath,
                    rawRecordingPath: rawPath,
                    baselinePath: resolvedBaselinePath,
                    exitCode: code,
                    durationSeconds: elapsedSec,
                    gatePassed: (code == 0)
                ))
                print(String(format: "  -> finished in %.1fs (exit=%d)", elapsedSec, code))
                print("")
            }
        }

        let summary = BenchRunSummary(generatedAt: Date(), outputDirectory: outURL.path, cells: cells)
        let summaryURL = outURL.appendingPathComponent("bench_summary.json")
        if let data = try? {
            let enc = JSONEncoder()
            enc.outputFormatting = [.prettyPrinted, .sortedKeys]
            enc.dateEncodingStrategy = .iso8601
            return try enc.encode(summary)
        }() {
            try? data.write(to: summaryURL, options: .atomic)
        }

        if !producedReportURLs.isEmpty {
            do {
                let comparison = try EvalComparisonEngine.compare(reportURLs: producedReportURLs)
                let md = try EvalComparisonEngine.render(comparison, format: .markdown, includeDisagreements: true)
                let mdURL = outURL.appendingPathComponent("comparison.md")
                try md.write(to: mdURL, atomically: true, encoding: .utf8)
                print(md)
                print("Benchmark summary: \(summaryURL.path)")
                print("Comparison report: \(mdURL.path)")
            } catch {
                printError("Failed to generate comparison report: \(error.localizedDescription)")
            }
        }

        if enableGate && !summary.allPassed {
            printError("One or more benchmark cells failed their regression gate.")
            exit(1)
        }
    }

    private static func runCompare(args: [String]) {
        var inputPaths: [String] = []
        var format: EvalComparisonFormat = .markdown
        var includeDisagreements = true
        var outputPath: String?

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
            case "--format":
                let raw = requireValue(arg).lowercased()
                guard let parsed = EvalComparisonFormat(rawValue: raw) else {
                    printError("Invalid --format '\(raw)'. Expected markdown, text, or json.")
                    exit(1)
                }
                format = parsed
            case "--no-disagreements":
                includeDisagreements = false
                i += 1
            case "--disagreements":
                includeDisagreements = true
                i += 1
            case "--out", "--output":
                outputPath = requireValue(arg)
            default:
                if !arg.hasPrefix("-") {
                    inputPaths.append(arg)
                    i += 1
                } else {
                    printError("Unknown option for compare: \(arg)")
                    exit(1)
                }
            }
        }

        guard !inputPaths.isEmpty else {
            printError("Usage: DealRadarEval compare <report.json|dir...> [--format markdown|text|json] [--no-disagreements] [--out <file>]")
            exit(1)
        }

        do {
            let urls = try EvalComparisonEngine.discoverReportURLs(from: inputPaths.map { URL(fileURLWithPath: $0) })
            guard !urls.isEmpty else {
                printError("No evaluation report JSON files found in: \(inputPaths.joined(separator: ", "))")
                exit(1)
            }
            let report = try EvalComparisonEngine.compare(reportURLs: urls)
            let rendered = try EvalComparisonEngine.render(
                report,
                format: format,
                includeDisagreements: includeDisagreements
            )
            print(rendered)
            if let outputPath {
                let outURL = URL(fileURLWithPath: outputPath)
                try FileManager.default.createDirectory(at: outURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                try rendered.write(to: outURL, atomically: true, encoding: .utf8)
                print("\nComparison written to \(outURL.path)")
            }
        } catch {
            printError("Failed to compare reports: \(error.localizedDescription)")
            exit(1)
        }
    }

    private static func printUsage() {
        let usage = """
        DealRadarEval — Offline AI Evaluation Harness

        Usage:
          DealRadarEval validate <fixture.jsonl> [--skip-image-audit]
          DealRadarEval self-check <fixture.jsonl>
          DealRadarEval sanitize <text>
          DealRadarEval sanitize-image <input...> --output <file|dir> [--redact-all-qr] [--keep-urls]
          DealRadarEval diff <baseline.json> <candidate.json>
          DealRadarEval harvest [--db <path>] --output <draft.jsonl> [--limit N] [--dedup-against <existing.jsonl>...]
          DealRadarEval ablate <fixture.jsonl> --raw <raw1.json> [--raw <raw2.json> ...] [--output <report.json>]
          DealRadarEval bench [--config EvalFixtures/models.json] [--models id1,id2|all] [--suites fast|all|extraction|triage|...] [--out <dir>] [--record-raw] [--gate] [--list-models]
          DealRadarEval compare <report.json|dir...> [--format markdown|text|json] [--no-disagreements] [--out <file>]
          DealRadarEval run --fixture <path> [--suite extraction|triage|multi_offer|gray_zone|progress|all] [--backend appleOnDevice|applePCC|cloudAPI] [--provider <name>] [--base-url <url>] [--model <name>] [--api-key <key>] [--concurrency N] [--reasoning-effort <level>] [--thinking-budget N] [--output <report.json>] [--baseline <baseline.json>] [--triage-output <triage.json>] [--triage-baseline <triage-baseline.json>] [--record-cache <cache.jsonl>] [--record-raw <raw.json>] [--replay-cache <cache.jsonl>]
        """
        print(usage)
    }

    typealias CloudAPIKeyPlan = CloudAPIKeyResolver.CLICloudAPIKeyPlan

    static func prepareCloudAPIKeyPlan(
        settings: AppSettings,
        cliAPIKey: String?,
        isOfflineReplay: Bool,
        environment: [String: String],
        keychainLoader: (CloudAPIProvider) -> String = KeychainService.loadAPIKey(for:)
    ) -> CloudAPIKeyPlan {
        CloudAPIKeyResolver.prepareCLICloudAPIKeyPlan(
            settings: settings,
            cliAPIKey: cliAPIKey,
            isOfflineReplay: isOfflineReplay,
            environment: environment,
            keychainLoader: keychainLoader
        )
    }

    static func printError(_ message: String) {
        fputs("Error: \(message)\n", stderr)
    }
}
