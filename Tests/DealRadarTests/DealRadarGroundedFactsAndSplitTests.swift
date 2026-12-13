@testable import DealRadarCore
import Foundation
import Testing

@Suite("GroundedMessageFacts & Multi-Offer Action Preservation Tests")
struct DealRadarGroundedFactsAndSplitTests {

    @Test("GroundedMessageFacts extracts issuer, URLs, codes, explicit deadline, tiers, and target in one deterministic pass")
    func groundedFactsSinglePassExtraction() {
        let anchor = ISO8601DateFormatter().date(from: "2026-08-03T09:00:00+08:00")!
        let input = DealAnalysisInput(
            sender: "95555",
            text: "【招商银行】尾号0000持卡人，即日起至2026年8月31日，累计消费满5000元赠20元刷卡金，满20000元赠88元刷卡金，兑换码 CMB-AUG-2026，入口 https://example.invalid/r/cmb88",
            receivedAt: anchor,
            sourceKind: .messages
        )

        let facts = GroundedMessageFacts.extract(input: input, ocrText: "")
        #expect(!facts.isPureTransaction)
        #expect(facts.issuerHints.senderIssuer?.canonicalName == "招商银行")
        #expect(facts.extractedURLs == ["https://example.invalid/r/cmb88"])
        #expect(facts.urlAnchors.count == 1)
        #expect(facts.codeAnchors.map(\.value) == ["CMB-AUG-2026"])
        #expect(facts.hasExplicitTimeExpression)
        #expect(facts.hasExplicitDeadlineOrMonthCue)
        #expect(facts.explicitDeadlineDate != nil)
        #expect(facts.deterministicTiers.count == 2)
        #expect(facts.deterministicTarget?.unit == .cny)
        #expect(facts.deterministicTarget?.targetValue == 20000)
        #expect(facts.formattedForPrompt().contains("CMB-AUG-2026"))
        #expect(facts.formattedForPrompt().contains("https://example.invalid/r/cmb88"))
    }

    @Test("reattachDroppedActions restores every distinct URL onto its exact 1-to-1 matched split segment even when reordered")
    func multiOfferMultiURLReattachmentHandlesReordering() {
        let anchor = ISO8601DateFormatter().date(from: "2026-12-05T09:30:00+08:00")!
        let text = """
        12月羊毛合集：
        1. 工商银行信用卡12月累计消费满10000元返50元立减金，需先报名 https://example.invalid/r/icbc10k ，2026年12月31日截止。
        2. 浦发银行信用卡抖音还款满3000减20元立减券，直接去抢 https://example.invalid/r/spdb3k20 ，2026年12月25日截止。
        3. 云闪付62会员领10元回本立减券，链接 https://example.invalid/r/ysf6210 ，2026年12月31日截止。
        """
        let input = DealAnalysisInput(sender: "wx_group", text: text, receivedAt: anchor, sourceKind: .wechat)
        let facts = GroundedMessageFacts.extract(input: input, ocrText: "")
        #expect(facts.urlAnchors.count == 3)

        // Simulate LLM `offer_split` paraphrasing all 3 segments in reverse order and dropping all 3 URLs
        let droppedSegments = [
            "【云闪付】62会员领10元回本立减券。2026年12月31日截止。",
            "【中国工商银行】12月累计消费满10000元返50元立减金。需先报名，2026年12月31日截止。",
            "【浦发银行】抖音还款满3000减20元立减券。2026年12月25日截止。"
        ]

        let enriched = facts.reattachDroppedActions(to: droppedSegments)
        #expect(enriched.count == 3)
        #expect(enriched[0].contains("https://example.invalid/r/ysf6210"))
        #expect(!enriched[0].contains("icbc10k") && !enriched[0].contains("spdb3k20"))

        #expect(enriched[1].contains("https://example.invalid/r/icbc10k"))
        #expect(!enriched[1].contains("ysf6210") && !enriched[1].contains("spdb3k20"))

        #expect(enriched[2].contains("https://example.invalid/r/spdb3k20"))
        #expect(!enriched[2].contains("icbc10k") && !enriched[2].contains("ysf6210"))

        // Also recover when `offer_split` emits truncated/placeholder URLs like "https://example.invalid/..."
        let corruptedSegments = [
            "【云闪付】62会员领10元回本立减券，链接 https://example.invalid/...",
            "【中国工商银行】12月累计消费满10000元返50元立减金，入口 https://...",
            "【浦发银行】抖音还款满3000减20元立减券，链接 https://example.invalid/r/..."
        ]
        let recovered = facts.reattachDroppedActions(to: corruptedSegments)
        #expect(recovered[0].contains("https://example.invalid/r/ysf6210"))
        #expect(recovered[1].contains("https://example.invalid/r/icbc10k"))
        #expect(recovered[2].contains("https://example.invalid/r/spdb3k20"))
    }

    @Test("reattachDroppedActions restores dropped coupon codes & Chinese passphrases and forbids cross-issuer URL pollution")
    func multiOfferCodeReattachmentAndAntiPollutionGuard() {
        let anchor = ISO8601DateFormatter().date(from: "2026-12-10T20:00:00+08:00")!
        let text = """
        晚上顺手把这两个领了：
        ① 建设银行领20元商超代金券，兑换码 CCB-MALL-2026，2026年12月20日前有效。
        ② 支付宝搜口令：支付宝冬日领8元红包 直接领8元通用立减红包，2026年12月18日前有效。
        """
        let input = DealAnalysisInput(sender: "wx_group", text: text, receivedAt: anchor, sourceKind: .wechat)
        let facts = GroundedMessageFacts.extract(input: input, ocrText: "")
        #expect(facts.codeAnchors.count == 2)

        let droppedSegments = [
            "【中国建设银行】领20元商超代金券。2026年12月20日前有效。",
            "【支付宝】直接领8元通用立减红包。2026年12月18日前有效。"
        ]
        let enriched = facts.reattachDroppedActions(to: droppedSegments)
        #expect(enriched[0].contains("CCB-MALL-2026"))
        #expect(!enriched[0].contains("支付宝冬日领8元红包"))
        #expect(enriched[1].contains("支付宝冬日领8元红包"))
        #expect(!enriched[1].contains("CCB-MALL-2026"))

        // Anti-pollution: BOC URL must never attach onto a CMB-only segment
        let twoBankText = """
        1、中国银行立减金 https://example.invalid/r/boconly
        2、招商银行话费券 https://example.invalid/r/cmbonly
        """
        let twoBankFacts = GroundedMessageFacts.extract(
            input: DealAnalysisInput(sender: "wx_group", text: twoBankText, receivedAt: anchor, sourceKind: .wechat),
            ocrText: ""
        )
        let onlyCMBSegment = ["【招商银行】话费券活动。"]
        let guarded = twoBankFacts.reattachDroppedActions(to: onlyCMBSegment)
        #expect(guarded[0].contains("https://example.invalid/r/cmbonly"))
        #expect(!guarded[0].contains("boconly"))
    }

    @Test("finalizeResult rescues flight-count campaign target when model confuses reward bonus miles for threshold")
    func finalizeResultRescuesFlightCountOverRewardMiles() {
        let anchor = ISO8601DateFormatter().date(from: "2026-12-08T10:00:00+08:00")!
        let input = DealAnalysisInput(
            sender: "wx_group",
            text: "【中国国航】凤凰知音12月乘机满2次额外赠2000里程，报名入口 https://example.invalid/r/ca2000m ，2026年12月31日前有效。",
            receivedAt: anchor,
            sourceKind: .wechat
        )
        let facts = GroundedMessageFacts.extract(input: input, ocrText: "")
        let analyzer = AIAnalyzerService()
        let result = analyzer.finalizeResult(
            isDeal: true,
            offerKindRaw: "campaign",
            recurrenceRaw: "one_time",
            recurrenceNote: "",
            progressUnitRaw: "points",
            targetValue: 2000,
            tiersSummary: [],
            rewardDescription: "2000里程",
            payoutTiming: "",
            isCompletionNotice: false,
            completedCampaignHint: "",
            confidence: 0.92,
            reason: "flight challenge",
            domainRaw: "airline",
            issuerRaw: "中国国航",
            title: "凤凰知音12月乘机满2次赠2000里程",
            benefitSummary: "赠2000里程",
            conditions: [],
            startTimeRaw: "",
            expireTimeRaw: "2026-12-31",
            rawTimeText: "2026年12月31日前",
            codes: [],
            links: ["https://example.invalid/r/ca2000m"],
            participationGuide: "",
            detectedQRCodes: [],
            input: input,
            ocrText: "",
            settings: AppSettings(),
            providerName: "test",
            precomputedFacts: facts
        )
        #expect(result.isDeal)
        #expect(result.offerKind == .campaign)
        #expect(result.campaignDetails?.progressUnit == .count)
        #expect(result.campaignDetails?.targetValue == 2)
    }
}
