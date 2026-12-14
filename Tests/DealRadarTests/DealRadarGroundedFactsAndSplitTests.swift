@testable import DealRadarAI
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
        let result = OfferValidationPipeline.finalizeResult(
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

    @Test("finalizeResult preserves verified verbatim URL even when model emits a longer unverified link with trailing characters")
    func finalizeResultPreservesVerbatimLinkOverLongerUnverifiedModelLink() {
        let anchor = ISO8601DateFormatter().date(from: "2026-12-10T11:00:00+08:00")!
        let input = DealAnalysisInput(
            sender: "wx_group",
            text: "【中国银行】信用卡微信立减金满50减10元，领券入口 https://example.invalid/r/boc5010 ，有效期至2026年12月31日。",
            receivedAt: anchor,
            sourceKind: .wechat
        )
        let facts = GroundedMessageFacts.extract(input: input, ocrText: "")
        let result = OfferValidationPipeline.finalizeResult(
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
            confidence: 0.9,
            reason: "deal",
            domainRaw: "银行",
            issuerRaw: "中国银行",
            title: "微信立减金满50减10元",
            benefitSummary: "满50减10元",
            conditions: [],
            startTimeRaw: "",
            expireTimeRaw: "2026-12-31",
            rawTimeText: "2026年12月31日",
            codes: [],
            links: ["https://example.invalid/r/boc5010/extra"],
            participationGuide: "",
            detectedQRCodes: [],
            input: input,
            ocrText: "",
            settings: AppSettings(),
            providerName: "test",
            precomputedFacts: facts
        )
        let keptLinks = result.actionEntries.filter { $0.kind == .link }.map(\.value)
        #expect(keptLinks == ["https://example.invalid/r/boc5010"])

        // Also verify URL extraction stops cleanly before CJK punctuation/text with no intervening space
        let noSpaceHints = IssuerRegistry.extractGroundingHints(
            sender: "wx_group",
            text: "领券入口https://example.invalid/r/boc5010，有效期至2026年12月31日。",
            ocrText: ""
        )
        #expect(noSpaceHints.extractedURLs == ["https://example.invalid/r/boc5010"])
    }

    @Test("OfferPolicySpec aligns Edge/Cloud canonical intent taxonomy and generates slim Stage-2B on-device instructions")
    func offerPolicySpecAlignmentAndSlimStage2B() {
        #expect(AFMMessageIntent.actionableDeal.canonicalIntent == .actionableDeal)
        #expect(AFMMessageIntent.cardLimitOrPaidInstallment.canonicalIntent == .cardOrLimitAd)
        #expect(AFMMessageIntent.enrollmentReceipt.canonicalIntent == .enrollmentReceipt)
        #expect(AFMMessageIntent.autoCreditedNotice.canonicalIntent == .autoCreditedNotice)
        #expect(AFMMessageIntent.insuranceOrWealth.canonicalIntent == .insuranceOrWealth)
        #expect(AFMMessageIntent.nonTargetBrandPromo.canonicalIntent == .otherNoise)
        #expect(AFMMessageIntent.routinePointsOrAccountNoise.canonicalIntent == .otherNoise)

        #expect(CanonicalMessageIntent.fromCloudMessageType("actionable_deal")?.isActionable == true)
        #expect(CanonicalMessageIntent.fromCloudMessageType("card_or_limit_ad")?.isActionable == false)
        #expect(CanonicalMessageIntent.fromCloudMessageType("auto_credited_notice")?.isActionable == false)

        let anchor = ISO8601DateFormatter().date(from: "2026-12-10T10:00:00+08:00")!
        let fullStatic = OfferPromptBuilder.buildStaticSystemInstructions(settings: AppSettings())
        let slimCampaign = OfferPolicySpec.buildOnDeviceStage2BInstructions(
            offerKind: .campaign,
            lockedIssuer: "招商银行",
            lockedDomain: .bank,
            anchorDate: anchor,
            userHint: nil
        )
        let slimReward = OfferPolicySpec.buildOnDeviceStage2BInstructions(
            offerKind: .reward,
            lockedIssuer: "中国国航",
            lockedDomain: .airline,
            anchorDate: anchor,
            userHint: nil
        )
        #expect(slimCampaign.count < fullStatic.count / 2)
        #expect(slimReward.count < fullStatic.count / 2)
        #expect(slimCampaign.contains("招商银行"))
        #expect(slimReward.contains("中国国航"))
        #expect(slimReward.contains("isCompletionNotice"))
    }

    @Test("Campaign target normalization handles English cumulative USD spend, bonus mileage rewards, and reward-only checklist tasks")
    func testCampaignTargetNormalizationEdgeCases() {
        let anchor = ISO8601DateFormatter().date(from: "2026-08-10T12:00:00+08:00")!
        let settings = AppSettings()

        // 1. "spend a cumulative $500 USD" extracts (.usd, 500) and overrides mistaken .cny
        let usdTarget = OfferCampaignParser.extractDeterministicCampaignTarget(
            from: "Visa Overseas Cashback Offer: Register and spend a cumulative $500 USD at overseas merchants to earn $25 USD statement credit."
        )
        #expect(usdTarget?.unit == .usd)
        #expect(usdTarget?.targetValue == 500)

        // 2. "满2次，额外赠送2000凤凰知音奖励里程" overrides mistaken (.cny, 2000) -> (.count, 2)
        let airChinaInput = DealAnalysisInput(
            sender: "95583",
            text: "【中国国航】凤凰知音暑期飞享礼：报名并实际乘坐国航国内航班满2次，额外赠送2000凤凰知音奖励里程，活动结束后15个工作日内入账。",
            receivedAt: anchor,
            sourceKind: .messages
        )
        let airChinaResult = OfferValidationPipeline.finalizeResult(
            isDeal: true,
            offerKindRaw: "campaign",
            recurrenceRaw: "one_time",
            recurrenceNote: "",
            progressUnitRaw: "cny",
            targetValue: 2000,
            tiersSummary: [],
            rewardDescription: "2000凤凰知音奖励里程",
            payoutTiming: "15个工作日内入账",
            isCompletionNotice: false,
            completedCampaignHint: "",
            confidence: 0.9,
            reason: "test",
            domainRaw: "airline",
            issuerRaw: "中国国航",
            title: "凤凰知音暑期飞享礼",
            benefitSummary: "额外赠送2000里程",
            conditions: [],
            startTimeRaw: "",
            expireTimeRaw: "2026-09-30",
            rawTimeText: "2026年9月30日",
            codes: [],
            links: [],
            participationGuide: "",
            detectedQRCodes: [],
            input: airChinaInput,
            ocrText: "",
            settings: settings,
            providerName: "test"
        )
        #expect(airChinaResult.campaignDetails?.progressUnit == .count)
        #expect(airChinaResult.campaignDetails?.targetValue == 2)

        // 3. Checklist task with "最高88元还款金" overrides mistaken (.cny, 88) -> (.checklist, 0)
        let checklistInput = DealAnalysisInput(
            sender: "95568",
            text: "【中国民生银行】8月全民生活打卡礼：2026年8月31日前在全民生活App完成报名并查看本期电子账单，即可参与抽取最高88元还款金。",
            receivedAt: anchor,
            sourceKind: .messages
        )
        let checklistResult = OfferValidationPipeline.finalizeResult(
            isDeal: true,
            offerKindRaw: "campaign",
            recurrenceRaw: "one_time",
            recurrenceNote: "",
            progressUnitRaw: "cny",
            targetValue: 88,
            tiersSummary: [],
            rewardDescription: "最高88元还款金",
            payoutTiming: "",
            isCompletionNotice: false,
            completedCampaignHint: "",
            confidence: 0.9,
            reason: "test",
            domainRaw: "bank",
            issuerRaw: "中国民生银行",
            title: "8月全民生活打卡礼",
            benefitSummary: "抽取最高88元还款金",
            conditions: [],
            startTimeRaw: "",
            expireTimeRaw: "2026-08-31",
            rawTimeText: "2026年8月31日",
            codes: [],
            links: [],
            participationGuide: "",
            detectedQRCodes: [],
            input: checklistInput,
            ocrText: "",
            settings: settings,
            providerName: "test"
        )
        #expect(checklistResult.campaignDetails?.progressUnit == .checklist)
        #expect(checklistResult.campaignDetails?.targetValue == 0)

        // 4. Checklist task where small model emits progressUnit="checklist" with reward amount 88 still clears to (checklist, 0)
        let checklistUnitResult = OfferValidationPipeline.finalizeResult(
            isDeal: true,
            offerKindRaw: "campaign",
            recurrenceRaw: "one_time",
            recurrenceNote: "",
            progressUnitRaw: "checklist",
            targetValue: 88,
            tiersSummary: [],
            rewardDescription: "最高88元还款金",
            payoutTiming: "",
            isCompletionNotice: false,
            completedCampaignHint: "",
            confidence: 0.9,
            reason: "test",
            domainRaw: "bank",
            issuerRaw: "中国民生银行",
            title: "8月全民生活打卡礼",
            benefitSummary: "抽取最高88元还款金",
            conditions: [],
            startTimeRaw: "",
            expireTimeRaw: "2026-08-31",
            rawTimeText: "2026年8月31日",
            codes: [],
            links: [],
            participationGuide: "",
            detectedQRCodes: [],
            input: checklistInput,
            ocrText: "",
            settings: settings,
            providerName: "test"
        )
        #expect(checklistUnitResult.campaignDetails?.progressUnit == .checklist)
        #expect(checklistUnitResult.campaignDetails?.targetValue == 0)

        // 5. Truncated/hallucinated single-tier target (e.g. 8.0 instead of 800.0) and reward-amount confusion (20.0 vs 5000.0, 150 vs 3000 HKD)
        let amexInput = DealAnalysisInput(
            sender: "manual",
            text: "American Express Travel Offer: Enroll and spend $800 USD on airlines or hotels by 2026-11-30 to receive a $40 USD statement credit.",
            receivedAt: anchor,
            sourceKind: .manualPaste
        )
        let amexResult = OfferValidationPipeline.finalizeResult(
            isDeal: true,
            offerKindRaw: "campaign",
            recurrenceRaw: "one_time",
            recurrenceNote: "",
            progressUnitRaw: "usd",
            targetValue: 8,
            tiersSummary: [],
            rewardDescription: "$40 USD statement credit",
            payoutTiming: "",
            isCompletionNotice: false,
            completedCampaignHint: "",
            confidence: 0.9,
            reason: "test",
            domainRaw: "cardNetwork",
            issuerRaw: "美国运通",
            title: "Amex Travel Offer",
            benefitSummary: "Spend $800 earn $40",
            conditions: [],
            startTimeRaw: "",
            expireTimeRaw: "2026-11-30",
            rawTimeText: "2026-11-30",
            codes: [],
            links: [],
            participationGuide: "",
            detectedQRCodes: [],
            input: amexInput,
            ocrText: "",
            settings: settings,
            providerName: "test"
        )
        #expect(amexResult.campaignDetails?.progressUnit == .usd)
        #expect(amexResult.campaignDetails?.targetValue == 800)

        let hkdTarget = OfferCampaignParser.extractDeterministicCampaignTarget(
            from: "WeLab Bank 12月消费返现活动：2026年12月31日前用汇立卡累计消费满3000港币返150港币现金回赠。"
        )
        #expect(hkdTarget?.unit == .cny)
        #expect(hkdTarget?.targetValue == 3000)

        let welabInput = DealAnalysisInput(
            sender: "港卡交流群",
            text: "【微信群：港卡交流群】\nWeLab Bank 12月消费返现活动：2026年12月31日前用汇立卡累计消费满3000港币返150港币现金回赠。",
            receivedAt: anchor,
            sourceKind: .wechat
        )
        let welabResult = OfferValidationPipeline.finalizeResult(
            isDeal: true,
            offerKindRaw: "campaign",
            recurrenceRaw: "one_time",
            recurrenceNote: "",
            progressUnitRaw: "cny",
            targetValue: 150,
            tiersSummary: [],
            rewardDescription: "返150港币现金回赠",
            payoutTiming: "",
            isCompletionNotice: false,
            completedCampaignHint: "",
            confidence: 0.9,
            reason: "test",
            domainRaw: "bank",
            issuerRaw: "汇立银行",
            title: "WeLab Bank 12月消费返现",
            benefitSummary: "满3000港币返150港币",
            conditions: [],
            startTimeRaw: "",
            expireTimeRaw: "2026-12-31",
            rawTimeText: "2026年12月31日",
            codes: [],
            links: [],
            participationGuide: "",
            detectedQRCodes: [],
            input: welabInput,
            ocrText: "",
            settings: settings,
            providerName: "test"
        )
        #expect(welabResult.campaignDetails?.progressUnit == .cny)
        #expect(welabResult.campaignDetails?.targetValue == 3000)

        // 6. Explicit deadline parsing covers "零点到期清零" and "即日起至月底"
        let septAnchor = ISO8601DateFormatter().date(from: "2026-09-05T10:00:00+08:00")!
        let zeroHourExpiry = OfferTemporalParser.extractExplicitDeadlineDate(
            from: "【中国国航】里程到期提醒：您的凤凰知音账户有3200里程将于2026年9月30日零点到期清零，请及时登录中国国航App兑换。",
            anchorDate: septAnchor
        )
        let monthEndExpiry = OfferTemporalParser.extractExplicitDeadlineDate(
            from: "【中国农业银行】即日起至月底，农行信用卡持卡人点击链接即可领取6元无门槛立减券。",
            anchorDate: septAnchor
        )
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone.current
        #expect(zeroHourExpiry.map { cal.dateComponents([.year, .month, .day, .hour, .minute], from: $0) } == DateComponents(year: 2026, month: 9, day: 30, hour: 23, minute: 59))
        #expect(monthEndExpiry.map { cal.dateComponents([.year, .month, .day, .hour, .minute], from: $0) } == DateComponents(year: 2026, month: 9, day: 30, hour: 23, minute: 59))
    }
}
