import Foundation
import Testing
@testable import DealRadarCore
@testable import DealRadarEval

@Suite("DealRadarEval Bench Matrix & Cross-Model Comparison Tests")
struct DealRadarEvalBenchCompareTests {

    private var repoRootURL: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    @Test("EvalFixtures/models.json loads cleanly, has unique IDs, and contains zero hardcoded API secrets")
    func modelsRegistryLoadsAndContainsNoSecrets() throws {
        let url = repoRootURL.appendingPathComponent("EvalFixtures/models.json")
        let raw = try String(contentsOf: url, encoding: .utf8)
        #expect(!raw.contains("sk-"))
        #expect(!raw.contains("AIza"))

        let config = try EvalBenchConfig.load(from: url)
        #expect(config.schemaVersion == 1)
        #expect(config.profiles.count >= 4)

        let ids = config.profiles.map(\.id)
        #expect(Set(ids).count == ids.count)
        #expect(ids.contains("apple-3b"))
        #expect(ids.contains("qwen35-4b"))
        #expect(ids.contains("qwen4-35b"))

        // Verify every referenced baselinePrefix actually matches existing baseline files on disk.
        let baselinesDir = repoRootURL.appendingPathComponent(config.baselinesDir)
        for profile in config.profiles where profile.baselinePrefix != nil {
            let prefix = profile.baselinePrefix!
            let holdoutFile = baselinesDir.appendingPathComponent("\(prefix)_holdout_v1_extraction.json")
            #expect(FileManager.default.fileExists(atPath: holdoutFile.path))
        }
    }

    @Test("EvalSuiteTarget.resolve expands aliases and rejects unknown suite names")
    func suiteTargetAliasResolution() throws {
        let all = try EvalSuiteTarget.resolve("all")
        #expect(all.count == 8)

        let fast = try EvalSuiteTarget.resolve("fast")
        #expect(fast == [.holdoutTriage, .holdoutExtraction, .multiOffer, .grayZone, .progress])

        let custom = try EvalSuiteTarget.resolve("holdout_extraction, multi_offer, holdout_extraction")
        #expect(custom == [.holdoutExtraction, .multiOffer])

        #expect(throws: Error.self) {
            _ = try EvalSuiteTarget.resolve("nonexistent_suite")
        }
    }

    @Test("EvalComparisonEngine ranks models, computes exact disagreement cases, and renders Markdown/JSON")
    func comparisonEngineLeaderboardAndDisagreements() throws {
        let modelA = ModelSuiteScoreRow(
            suiteKey: EvalSuiteTarget.holdoutExtraction.rawValue,
            reportType: "extraction",
            backend: "appleOnDevice",
            sourceFile: "apple_holdout.json",
            totalCases: 3,
            passedCases: 2,
            infraErrorCount: 0,
            primaryScoreName: "F1",
            primaryScore: 0.90,
            secondaryMetricSummary: "pass=2/3",
            avgLatencyMs: 4000,
            p95LatencyMs: 6500,
            caseFailures: ["case_2": "expireTime missing"],
            casePassSet: ["case_1", "case_3"]
        )
        let modelB = ModelSuiteScoreRow(
            suiteKey: EvalSuiteTarget.holdoutExtraction.rawValue,
            reportType: "extraction",
            backend: "cloudAPI:Qwen4-35B(off)",
            sourceFile: "qwen35b_holdout.json",
            totalCases: 3,
            passedCases: 3,
            infraErrorCount: 0,
            primaryScoreName: "F1",
            primaryScore: 1.00,
            secondaryMetricSummary: "pass=3/3",
            avgLatencyMs: 5200,
            p95LatencyMs: 8380,
            caseFailures: [:],
            casePassSet: ["case_1", "case_2", "case_3"]
        )

        let report = EvalComparisonEngine.buildComparison(rows: [modelA, modelB])
        #expect(report.models == ["appleOnDevice", "cloudAPI:Qwen4-35B(off)"])
        #expect(report.suites.count == 1)

        let section = try #require(report.suites.first)
        // Model B ranked #1 due to higher primaryScore
        #expect(section.rows[0].backend == "cloudAPI:Qwen4-35B(off)")
        #expect(section.rows[1].backend == "appleOnDevice")

        // Only case_2 disagreed (case_1 and case_3 agreed on PASS)
        #expect(section.disagreements.count == 1)
        #expect(section.disagreements[0].caseID == "case_2")
        #expect(section.disagreements[0].passedModels == ["cloudAPI:Qwen4-35B(off)"])
        #expect(section.disagreements[0].failedModels["appleOnDevice"] == "expireTime missing")

        let md = try EvalComparisonEngine.render(report, format: .markdown, includeDisagreements: true)
        #expect(md.contains("## Overview Matrix"))
        #expect(md.contains("`case_2`"))
        #expect(md.contains("expireTime missing"))

        let jsonStr = try EvalComparisonEngine.render(report, format: .json, includeDisagreements: true)
        let decoded = try {
            let dec = JSONDecoder()
            dec.dateDecodingStrategy = .iso8601
            return try dec.decode(EvalComparisonReport.self, from: Data(jsonStr.utf8))
        }()
        #expect(decoded.suites.count == 1)
        #expect(decoded.suites[0].disagreements.count == 1)
    }

    @Test("EvalComparisonEngine compares all 24 committed baselines across 8 suites cleanly")
    func comparesAllCommittedBaselines() throws {
        let baselinesDir = repoRootURL.appendingPathComponent("EvalFixtures/baselines")
        let urls = try EvalComparisonEngine.discoverReportURLs(from: [baselinesDir])
        #expect(urls.count == 24)

        let report = try EvalComparisonEngine.compare(reportURLs: urls)
        #expect(report.models.count == 3)
        #expect(report.suites.count == 8)

        let md = try EvalComparisonEngine.render(report, format: .markdown, includeDisagreements: true)
        #expect(md.contains("holdout/extract"))
        #expect(md.contains("multi_offer"))
        #expect(md.contains("gray_zone"))
        #expect(md.contains("progress"))
        #expect(md.contains("state_machine"))
    }
}
