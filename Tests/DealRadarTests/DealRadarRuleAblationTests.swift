import Foundation
import Testing
@testable import DealRadarCore
@testable import DealRadarEval

@Suite("Offline Raw Recording & Rule Ablation Tests")
struct DealRadarRuleAblationTests {

    private func makeDate(year: Int = 2026, month: Int = 5, day: Int = 10) -> Date {
        var comps = DateComponents()
        comps.year = year
        comps.month = month
        comps.day = day
        comps.hour = 12
        return Calendar.current.date(from: comps)!
    }

    @Test("TaskLocal RawExtractionRecorder captures exact snapshot and isolates concurrent tasks")
    func taskLocalRecorderIsolationAndRoundTrip() async throws {
        let analyzer = AIAnalyzerService()
        let now = makeDate()

        let results = await withTaskGroup(of: (String, RawExtractionSnapshot?, DealAnalysisResult).self) { group in
            for idx in 1...4 {
                group.addTask {
                    let recorder = RawExtractionRecorder()
                    let text = "【招商银行】您尾号8848信用卡05月10日消费人民币\(idx * 100).00元，可用额度42000元。"
                    let input = DealAnalysisInput(sender: "95555", text: text, receivedAt: now)
                    let res = try! await AIAnalyzerService.$currentRecorder.withValue(recorder) {
                        try await analyzer.analyze(input: input, settings: AppSettings(), overrideMode: .appleOnDevice)
                    }
                    return ("case_\(idx)", recorder.snapshot, res)
                }
            }
            var collected: [(String, RawExtractionSnapshot?, DealAnalysisResult)] = []
            for await item in group { collected.append(item) }
            return collected
        }

        #expect(results.count == 4)
        for (_, snap, liveRes) in results {
            let snapshot = try #require(snap)
            #expect(snapshot.wasShortCircuitedAsPureTransaction == true)

            let data = try JSONEncoder().encode(snapshot)
            let decoded = try JSONDecoder().decode(RawExtractionSnapshot.self, from: data)
            #expect(decoded == snapshot)

            let replayed = analyzer.replayFinalize(snapshot: decoded, policy: .allEnabled)
            #expect(replayed.isDeal == liveRes.isDeal)
            #expect(replayed.reason == liveRes.reason)
            #expect(replayed.providerName == liveRes.providerName)
        }
    }

    @Test("PostValidationPolicy disables only targeted heuristic rules while preserving hard safety invariants")
    func policyTogglesHeuristicsWithoutWeakeningSafetyInvariants() {
        let analyzer = AIAnalyzerService()
        let now = makeDate()

        // 1. Routine points-burn promo: rejected under .allEnabled, passes when routinePointsBurnReject disabled
        let pointsSnap = RawExtractionSnapshot(
            isDeal: true,
            offerKindRaw: "reward",
            recurrenceRaw: "",
            recurrenceNote: "",
            progressUnitRaw: "",
            targetValue: 0,
            tiersSummary: [],
            rewardDescription: "",
            payoutTiming: "",
            isCompletionNotice: false,
            completedCampaignHint: "",
            confidence: 0.92,
            reason: "积分抵现",
            domainRaw: "bank",
            issuerRaw: "招商银行",
            title: "招行积分抵现",
            benefitSummary: "使用积分抵扣消费",
            conditions: [],
            startTimeRaw: "",
            expireTimeRaw: "",
            rawTimeText: "",
            codes: [],
            links: ["https://fake.hallucinated.example/promo"],
            participationGuide: "",
            detectedQRCodes: [],
            sender: "95555",
            text: "【招商银行】您的招行信用卡支持积分抵现，消费时可用积分抵扣现金。",
            imageFilePaths: [],
            receivedAt: now,
            sourceKind: .messages,
            sourceMessageID: nil,
            userHint: nil,
            ocrText: "",
            providerName: "TestModel"
        )

        let fullResult = analyzer.replayFinalize(snapshot: pointsSnap, policy: .allEnabled)
        #expect(fullResult.isDeal == false)

        let withoutPointsGuard = analyzer.replayFinalize(
            snapshot: pointsSnap,
            policy: .disabling(.routinePointsBurnReject)
        )
        #expect(withoutPointsGuard.isDeal == true)
        // Hard safety invariant: hallucinated link is STILL dropped even under .bareMinimum!
        let bareResult = analyzer.replayFinalize(snapshot: pointsSnap, policy: .bareMinimum)
        #expect(bareResult.isDeal == true)
        #expect(bareResult.actionEntries.filter { $0.kind == .link }.isEmpty)

        // 2. Verbatim URL backfill toggle
        let urlSnap = RawExtractionSnapshot(
            isDeal: true,
            offerKindRaw: "reward",
            recurrenceRaw: "",
            recurrenceNote: "",
            progressUnitRaw: "",
            targetValue: 0,
            tiersSummary: [],
            rewardDescription: "",
            payoutTiming: "",
            isCompletionNotice: false,
            completedCampaignHint: "",
            confidence: 0.95,
            reason: "现金立减券",
            domainRaw: "bank",
            issuerRaw: "招商银行",
            title: "领20元立减金",
            benefitSummary: "点击链接领取20元立减金",
            conditions: [],
            startTimeRaw: "",
            expireTimeRaw: "",
            rawTimeText: "",
            codes: [],
            links: [], // Model omitted the verbatim URL!
            participationGuide: "",
            detectedQRCodes: [],
            sender: "95555",
            text: "【招商银行】您获赠20元微信立减金，请前往 https://cmbchina.com/coupon20 领取。",
            imageFilePaths: [],
            receivedAt: now,
            sourceKind: .messages,
            sourceMessageID: nil,
            userHint: nil,
            ocrText: "",
            providerName: "TestModel"
        )
        let withBackfill = analyzer.replayFinalize(snapshot: urlSnap, policy: .allEnabled)
        #expect(withBackfill.actionEntries.contains { $0.kind == .link && $0.value == "https://cmbchina.com/coupon20" })

        let withoutBackfill = analyzer.replayFinalize(snapshot: urlSnap, policy: .disabling(.verbatimActionBackfill))
        #expect(withoutBackfill.actionEntries.filter { $0.kind == .link }.isEmpty)
    }

    @Test("Multi-model ablation runner classifies keep_universal, edge_3b_only, redundant, and harmful_overfiltering")
    func multiModelAblationClassifiesVerdictsAccurately() throws {
        let now = makeDate()

        // Case 1: Positive deal where Apple 3B omitted verbatim URL, but Qwen4-35B extracted it cleanly -> verbatimActionBackfill = edge_3b_only
        let case1 = ExtractionEvalCase(
            id: "c_url_backfill",
            sender: "95555",
            text: "【招商银行】您获赠20元立减金，点击 https://cmbchina.com/c1 领取。",
            receivedAt: now,
            expected: ExpectedOffer(
                isDeal: true,
                offerKind: .reward,
                domain: .bank,
                canonicalIssuerName: "招商银行",
                requiredLinks: ["https://cmbchina.com/c1"]
            )
        )

        // Case 2: Negative routine points-burn SMS where BOTH models wrongly said isDeal=true -> routinePointsBurnReject = keep_universal
        let case2 = ExtractionEvalCase(
            id: "c_points_neg",
            sender: "95555",
            text: "【招商银行】招行信用卡支持积分抵现，结账可用积分抵扣现金。",
            receivedAt: now,
            expected: ExpectedOffer(isDeal: false)
        )

        // Case 3: Genuine positive deal whose title accidentally contains "已领取" brag cue -> personalCreditedBragReject = harmful_overfiltering
        let case3 = ExtractionEvalCase(
            id: "c_overfilter_brag",
            sender: "95555",
            text: "【招商银行】您有20元立减金，打开掌上生活领券。",
            receivedAt: now,
            expected: ExpectedOffer(
                isDeal: true,
                offerKind: .reward,
                domain: .bank,
                canonicalIssuerName: "招商银行"
            )
        )

        func makeSnap(caseItem: ExtractionEvalCase, title: String, links: [String]) -> RawExtractionSnapshot {
            RawExtractionSnapshot(
                isDeal: true,
                offerKindRaw: "reward",
                recurrenceRaw: "",
                recurrenceNote: "",
                progressUnitRaw: "",
                targetValue: 0,
                tiersSummary: [],
                rewardDescription: "",
                payoutTiming: "",
                isCompletionNotice: false,
                completedCampaignHint: "",
                confidence: 0.92,
                reason: "ok",
                domainRaw: "bank",
                issuerRaw: "招商银行",
                title: title,
                benefitSummary: title,
                conditions: [],
                startTimeRaw: "",
                expireTimeRaw: "",
                rawTimeText: "",
                codes: [],
                links: links,
                participationGuide: "",
                detectedQRCodes: [],
                sender: caseItem.sender,
                text: caseItem.text,
                imageFilePaths: [],
                receivedAt: now,
                sourceKind: .messages,
                sourceMessageID: nil,
                userHint: nil,
                ocrText: "",
                providerName: "test"
            )
        }

        let apple3BRecording = RawExtractionRecordingFile(
            backend: "appleOnDevice",
            fixtureName: "synthetic.jsonl",
            recordedAt: now,
            entries: [
                RecordedExtractionCase(caseID: case1.id, latencyMs: 100, snapshot: makeSnap(caseItem: case1, title: "20元立减金", links: [])),
                RecordedExtractionCase(caseID: case2.id, latencyMs: 100, snapshot: makeSnap(caseItem: case2, title: "积分抵现", links: [])),
                RecordedExtractionCase(caseID: case3.id, latencyMs: 100, snapshot: makeSnap(caseItem: case3, title: "20元立减金已领取", links: []))
            ]
        )

        let qwen35BRecording = RawExtractionRecordingFile(
            backend: "cloudAPI:Qwen4-35B-A3B",
            fixtureName: "synthetic.jsonl",
            entries: [
                RecordedExtractionCase(caseID: case1.id, latencyMs: 200, snapshot: makeSnap(caseItem: case1, title: "20元立减金", links: ["https://cmbchina.com/c1"])),
                RecordedExtractionCase(caseID: case2.id, latencyMs: 200, snapshot: makeSnap(caseItem: case2, title: "积分抵现", links: [])),
                RecordedExtractionCase(caseID: case3.id, latencyMs: 200, snapshot: makeSnap(caseItem: case3, title: "20元立减金已领取", links: []))
            ]
        )

        let report = EvalAblationRunner.runMultiModelAblation(
            fixtureName: "synthetic.jsonl",
            cases: [case1, case2, case3],
            recordings: [apple3BRecording, qwen35BRecording]
        )

        let verdictByRule = Dictionary(uniqueKeysWithValues: report.ruleVerdicts.map { ($0.rule, $0.verdict) })
        #expect(verdictByRule[.verbatimActionBackfill] == .edge3BOnly)
        #expect(verdictByRule[.routinePointsBurnReject] == .keepUniversal)
        #expect(verdictByRule[.personalCreditedBragReject] == .harmfulOverfiltering)
        #expect(verdictByRule[.coBrandCardNetworkToBank] == .redundant)

        // Verify JSON serialization round-trip of recording file
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("ablation-rec-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tmp) }
        try EvalAblationRunner.writeRecording(apple3BRecording, to: tmp)
        let loaded = try EvalAblationRunner.loadRecording(from: tmp)
        #expect(loaded == apple3BRecording)
    }
}
