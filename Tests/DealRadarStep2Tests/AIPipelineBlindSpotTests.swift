import CoreGraphics
import DealRadarAI
import DealRadarCore
@testable import DealRadarMacEngine
import Foundation
import ImageIO
import os
import Testing
import UniformTypeIdentifiers

@Suite("AI Pipeline Automation Blind Spots (Slice 1)")
struct AIPipelineBlindSpotTests {
    // MARK: - Helpers

    private final class StubTransport: AIInferenceTransport, @unchecked Sendable {
        private let handler: @Sendable (AIChatRequest) async throws -> AIChatResponse
        init(_ handler: @escaping @Sendable (AIChatRequest) async throws -> AIChatResponse) {
            self.handler = handler
        }
        func probeHealth() async -> OMLXHealthStatus { .ready(loadedModels: ["Qwen3.5-4B-8bit"]) }
        func send(_ request: AIChatRequest) async throws -> AIChatResponse {
            try await handler(request)
        }
    }

    private func makeSMSSource(_ text: String, id: String = UUID().uuidString) -> SourceRecord {
        SourceRecord(
            id: id,
            kind: .messages,
            streamKey: "messages:default",
            upstreamId: id,
            receivedAt: "2026-12-18T10:00:00Z",
            rawText: text,
            blocks: [SourceBlock(id: "B1", author: "95555", text: text)]
        )
    }

    private func makePNG(from cgImage: CGImage) throws -> Data {
        let out = NSMutableData()
        let dest = try #require(CGImageDestinationCreateWithData(out as CFMutableData, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, cgImage, nil)
        #expect(CGImageDestinationFinalize(dest))
        return out as Data
    }

    private func makeJPEG(from cgImage: CGImage, orientation: CGImagePropertyOrientation? = nil) throws -> Data {
        let out = NSMutableData()
        let dest = try #require(CGImageDestinationCreateWithData(out as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil))
        var props: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.92]
        if let orientation {
            props[kCGImagePropertyOrientation] = orientation.rawValue
        }
        CGImageDestinationAddImage(dest, cgImage, props as CFDictionary)
        #expect(CGImageDestinationFinalize(dest))
        return out as Data
    }

    // MARK: - 1. TrivialGroupNoiseFilter

    @Test("TrivialGroupNoiseFilter never skips force-fact-pass SMS, keeps expiring mileage statements, and honors expanded benefit guard keywords")
    func trivialNoiseFilterSMSGuards() {
        // Force-fact-pass always bypasses shouldSkipRoutineBankSMS even when routine txn phrasing appears.
        let reversalWithRoutinePhrase = makeSMSSource(
            "【中国农业银行】您尾号6688信用卡消费人民币100元退款后立返金撤销10.00元"
        )
        #expect(TrivialGroupNoiseFilter.shouldForceFactGatePass(reversalWithRoutinePhrase) == true)
        #expect(TrivialGroupNoiseFilter.shouldSkipRoutineBankSMS(reversalWithRoutinePhrase) == false)

        // Routine monthly mileage statement without expiry cue stays skipped.
        #expect(TrivialGroupNoiseFilter.shouldSkipRoutineBankSMS(makeSMSSource(
            "【南航】您的本月里程账单已出炉，戳 https://m.csair.com"
        )) == true)

        // Monthly mileage statement mentioning expiry/forfeiture must NOT be skipped.
        for cue in ["即将到期", "部分过期", "即将作废", "年底清零", "即将失效"] {
            let sms = makeSMSSource("【南航】您的本月里程账单已出炉，有302\(cue)，请及时查看")
            #expect(TrivialGroupNoiseFilter.shouldSkipRoutineBankSMS(sms) == false, "Expected keep for cue: \(cue)")
        }

        // Expanded benefit/fact SMS guard keywords protect real benefit/progress/usage notifications.
        let preservedSMS = [
            "【工商银行】您的机场贵宾厅权益扣减1次，当前剩余5次，消费人民币0元",
            "【招商银行】您的龙腾出行点数已发放，消费人民币100元累计进度还差2000元",
            "【中国银行】您获赠50元京东E卡礼券，券码为ABC123456，消费券已到账卡券包",
            "【中信银行】您尾号1234信用卡已达标免年费，立返金20元已到账，消费人民币200元",
            "【浦发银行】您的接送机服务已发放，3000里程将于2027-01-01到期",
        ]
        for text in preservedSMS {
            #expect(TrivialGroupNoiseFilter.shouldSkipRoutineBankSMS(makeSMSSource(text)) == false, "Should keep: \(text)")
        }

        // Routine bank bill/txn SMS (including 剩余应还款 and 到期还款日) must STILL be skipped.
        let skippedSMS = [
            "【中国农业银行】截至2月1日，您尾号5312信用卡1月人民币账单剩余应还款1008.29元，到期还款日2月25日",
            "【广发银行】您尾号7641广发卡23日11:39消费人民币13.60元。快速查账",
            "【建设银行】您尾号9043的龙卡信用卡12月17日10:47消费3.50元，当前可用额度69756.14元。",
        ]
        for text in skippedSMS {
            #expect(TrivialGroupNoiseFilter.shouldSkipRoutineBankSMS(makeSMSSource(text)) == true, "Should skip: \(text)")
        }
    }

    // MARK: - 2. IssuerRegistry

    @Test("IssuerRegistry removes ambiguous 2-char Chinese words from free-text automaton while preserving exact lookup and unambiguous aliases")
    func issuerRegistryAmbiguousFreeTextAndOpenWorldNormalization() {
        // Free-text common phrases must NOT spuriously extract bosc / pab / cmbc / hxb / bea / juneyaoair / springair.
        let noiseKeys = IssuerRegistry.extractEntityKeys(
            issuer: "",
            title: "发送上行短信享平安夜立减",
            text: "水电燃气民生缴费 华夏文化节 东亚风光 吉祥如意 春秋旅游季"
        )
        for badKey in ["bosc", "pab", "cmbc", "hxb", "bea", "juneyaoair", "springair"] {
            #expect(!noiseKeys.contains(badKey), "Ambiguous free text should not extract \(badKey)")
        }

        // Exact issuer lookup still resolves 2-char explicit names.
        #expect(IssuerRegistry.matchKnownIssuer(rawIssuer: "平安")?.key == "pab")
        #expect(IssuerRegistry.matchKnownIssuer(rawIssuer: "民生")?.key == "cmbc")
        #expect(IssuerRegistry.matchKnownIssuer(rawIssuer: "上行")?.key == "bosc")
        #expect(IssuerRegistry.matchKnownIssuer(rawIssuer: "华夏")?.key == "hxb")
        #expect(IssuerRegistry.matchKnownIssuer(rawIssuer: "东亚")?.key == "bea")
        #expect(IssuerRegistry.matchKnownIssuer(rawIssuer: "吉祥")?.key == "juneyaoair")
        #expect(IssuerRegistry.matchKnownIssuer(rawIssuer: "春秋")?.key == "springair")

        // Unambiguous bank/airline aliases ARE indexed in free text.
        let cleanKeys = IssuerRegistry.extractEntityKeys(
            issuer: "",
            title: "上行信用卡 平安银行 民生信用卡 华夏银行",
            text: "东亚银行 上海银行 平安信用卡 民生银行 吉祥航空 春秋航空"
        )
        for goodKey in ["bosc", "pab", "cmbc", "hxb", "bea", "juneyaoair", "springair"] {
            #expect(cleanKeys.contains(goodKey), "Unambiguous alias should extract \(goodKey)")
        }

        // Open-world regional banks normalize parenthetical annotations & channel/card suffixes.
        let openWorldVariants = [
            "杭州银行信用卡",
            "杭州银行信用卡中心",
            "杭州银行手机银行",
            "杭州银行网上银行",
            "杭州银行官方APP",
            "杭州银行官方App",
            "杭州银行APP",
            "杭州银行App",
            "杭州银行借记卡",
            "杭州银行储蓄卡",
            "杭州银行（官方App）",
            "杭州银行信用卡（浙江）",
        ]
        for variant in openWorldVariants {
            #expect(IssuerRegistry.canonicalName(for: variant) == "杭州银行", "Variant: \(variant)")
            #expect(IssuerRegistry.canonicalKey(for: variant) == "杭州银行", "Key variant: \(variant)")
        }
    }

    @Test("IssuerRegistry matches 106... gateway sub-port senders without 1069 false positives and cleans bracketed SMS URLs")
    func issuerRegistryShortcodesAndBracketedURLs() {
        #expect(IssuerRegistry.matchSenderShortcode("1069800955551234")?.key == "cmb")
        #expect(IssuerRegistry.matchSenderShortcode("+861069095599")?.key == "abc")
        #expect(IssuerRegistry.matchSenderShortcode("+861069800955551234")?.key == "cmb")
        #expect(IssuerRegistry.matchSenderShortcode("106550206955581234")?.key == "citic")
        // Must not steal the '9' from '1069' prefix to false-match 95555 / 95588.
        #expect(IssuerRegistry.matchSenderShortcode("106955551234") == nil)
        #expect(IssuerRegistry.matchSenderShortcode("10695588") == nil)
        #expect(IssuerRegistry.matchSenderShortcode("13895555123") == nil)

        // Bracketed / quoted SMS URLs must not retain trailing ']', '\'', '"', or '>'.
        let sms = "【中国银行】戳[https://e.boc.cn/abc?id=1]报名，另见'https://e.boc.cn/def'和<https://e.boc.cn/ghi>"
        #expect(IssuerRegistry.extractOrderedURLs(from: sms) == [
            "https://e.boc.cn/abc?id=1",
            "https://e.boc.cn/def",
            "https://e.boc.cn/ghi",
        ])
    }

    // MARK: - 3. DiscoverCodec

    @Test("DiscoverCodec fixes BOC Pay+ resolution, calendar deadline validation/Q1 rollover, partial blank-card dropping, path fallback, installment exclusions, and lottery floor checks")
    func discoverCodecBlindSpots() async throws {
        // 1. "BOC Pay+" resolves to bochk ("中银香港") instead of splitting on "+" to "中国银行".
        let bocPayPlus = DiscoverCodec.normalizeAndFilterCard(DiscoverCard(
            issuer: "BOC Pay+",
            title: "BOC Pay+餐饮消费立减",
            benefit: "使用BOC Pay+扫码消费满100港币立减20港币",
            category: .directDiscount,
            audience: .all,
            deadline: "2026年12月31日"
        ), receivedAt: "2026-12-10T00:00:00Z")
        #expect(bocPayPlus?.issuer == "中银香港")
        #expect(bocPayPlus?.deadline == "2026-12-31")

        // 2. Full Chinese/dot/slash dates, invalid calendar day rejection, and late-year Q1 rollover (mo <= 3).
        #expect(DiscoverCodec.normalizeDeadline("2026年12月31日", receivedAt: "2026-12-01T00:00:00Z") == "2026-12-31")
        #expect(DiscoverCodec.normalizeDeadline("2026.12.31", receivedAt: "2026-12-01T00:00:00Z") == "2026-12-31")
        #expect(DiscoverCodec.normalizeDeadline("2026/12/31", receivedAt: "2026-12-01T00:00:00Z") == "2026-12-31")
        #expect(DiscoverCodec.normalizeDeadline("2月30日", receivedAt: "2026-12-01T00:00:00Z") == nil)
        #expect(DiscoverCodec.normalizeDeadline("2026-02-29", receivedAt: "2026-12-01T00:00:00Z") == nil)
        #expect(DiscoverCodec.normalizeDeadline("4月31日", receivedAt: "2026-04-01T00:00:00Z") == nil)
        #expect(DiscoverCodec.normalizeDeadline("2026年4月31日", receivedAt: "2026-04-01T00:00:00Z") == nil)
        #expect(DiscoverCodec.normalizeDeadline("3月31日", receivedAt: "2026-12-10T00:00:00Z") == "2027-03-31")
        #expect(DiscoverCodec.normalizeDeadline("2026-03-31", receivedAt: "2026-12-10T00:00:00Z") == "2027-03-31")

        // 3. Multi-card response drops only blank-field junk while keeping valid siblings; all-blank still throws.
        let mixedTransport = StubTransport { _ in
            AIChatResponse(content: """
            {"offers":[
              {"issuer":"","title":"垃圾条目","benefit":"","category":"direct_discount","audience":"all","cadence":null,"deadline":null,"path":null},
              {"issuer":"招商银行","title":"周五加油满200返20","benefit":"每周五中石化加油满200元返20元","category":"direct_discount","audience":"all","cadence":"每周五","deadline":"2026-12-31","path":"掌上生活App"}
            ]}
            """)
        }
        let surviving = try await DiscoverCodec.discover(source: makeSMSSource("招行周五加油满200返20"), transport: mixedTransport)
        #expect(surviving.count == 1)
        #expect(surviving[0].title == "周五加油满200返20")

        let allBlankTransport = StubTransport { _ in
            AIChatResponse(content: """
            {"offers":[{"issuer":"","title":" ","benefit":"","category":"direct_discount","audience":"all","cadence":null,"deadline":null,"path":null}]}
            """)
        }
        await #expect(throws: OMLXClientError.decodeFailed("blank_required_discover_field")) {
            _ = try await DiscoverCodec.discover(source: makeSMSSource("测试"), transport: allBlankTransport)
        }

        // 4. card_apply fallback inspects card.path for new-card events and active campaign markers.
        let cardApplyFromPath = DiscoverCodec.normalizeAndFilterCard(DiscoverCard(
            issuer: "招商银行",
            title: "自由人生白金卡专享礼",
            benefit: "送200元微信立减金",
            category: .cardApply,
            audience: .newCustomer,
            path: "通过官方链接网申办卡并完成首刷"
        ))
        #expect(cardApplyFromPath?.category == .cardApply)

        let cardApplyEnrollPath = DiscoverCodec.normalizeAndFilterCard(DiscoverCard(
            issuer: "中国工商银行",
            title: "工银白金卡跨境消费礼",
            benefit: "消费满5000元返100元刷卡金",
            category: .cardApply,
            audience: .all,
            path: "先在工银e生活App内报名参加"
        ))
        #expect(cardApplyEnrollPath?.category == .taskCampaign)

        // 5. Installment exclusion phrases & deposit promo 年化利率 are kept; true installment/loan ads still rejected.
        #expect(DiscoverCodec.normalizeAndFilterCard(DiscoverCard(
            issuer: "招商银行",
            title: "12月消费达标返现",
            benefit: "累计消费满10000元返100元刷卡金（不含账单分期、现金分期，仅限非分期交易）",
            category: .taskCampaign,
            audience: .all
        )) != nil)
        #expect(DiscoverCodec.normalizeAndFilterCard(DiscoverCard(
            issuer: "交通银行",
            title: "年末刷卡礼",
            benefit: "满5000元送50元立减金，账单分期不计入达标金额，除现金分期外均可累计",
            category: .taskCampaign,
            audience: .all
        )) != nil)
        #expect(DiscoverCodec.normalizeAndFilterCard(DiscoverCard(
            issuer: "中国建设银行",
            title: "定期存款达标礼",
            benefit: "定期存款年化利率2.1%，新增存款达标10万元送100元微信立减金",
            category: .taskCampaign,
            audience: .all
        )) != nil)
        #expect(DiscoverCodec.normalizeAndFilterCard(DiscoverCard(
            issuer: "招商银行",
            title: "账单分期手续费折扣",
            benefit: "办理账单分期享手续费5折优惠",
            category: .directDiscount,
            audience: .all
        )) == nil)
        #expect(DiscoverCodec.normalizeAndFilterCard(DiscoverCard(
            issuer: "中国工商银行",
            title: "融e借消费贷利率优惠",
            benefit: "消费贷年化利率低至3.0%，首借返50元红包",
            category: .taskCampaign,
            audience: .all
        )) == nil)

        // 6. Lottery >= 5 CNY floor: accepts "5元-20元" & "保底得10元"; rejects spend thresholds & "保底得1元".
        #expect(DiscoverCodec.normalizeAndFilterCard(DiscoverCard(
            issuer: "中国建设银行",
            title: "消费达标抽立减金",
            benefit: "达标可抽5元-20元微信立减金",
            category: .taskCampaign,
            audience: .all
        )) != nil)
        #expect(DiscoverCodec.normalizeAndFilterCard(DiscoverCard(
            issuer: "中国银行",
            title: "消费抽奖赢红包",
            benefit: "消费满100-500元参与抽奖，至高抽88元微信立减金",
            category: .taskCampaign,
            audience: .all
        )) == nil)
        #expect(DiscoverCodec.normalizeAndFilterCard(DiscoverCard(
            issuer: "中国银行",
            title: "消费抽奖赢好礼",
            benefit: "至少消费100元即可抽奖，至高抽88元",
            category: .taskCampaign,
            audience: .all
        )) == nil)
        #expect(DiscoverCodec.normalizeAndFilterCard(DiscoverCard(
            issuer: "中国银行",
            title: "盲盒抽奖活动",
            benefit: "抽盲盒保底得1元，最高抽88元红包",
            category: .taskCampaign,
            audience: .all
        )) == nil)
    }

    // MARK: - 4. FactAndExtractCodec

    @Test("FactAndExtractCodec snaps whitespace-only to nil, snaps identical repeated slices, and normalizes non-ISO fact dates")
    func factAndExtractCodecBlindSpots() async throws {
        let block = "【工商银行】您的机场贵宾厅已核销1次；提示：已核销1次，剩余5次。"
        #expect(FactAndExtractCodec.snapEvidenceQuote("   \n\t ", in: block) == nil)
        #expect(FactAndExtractCodec.snapEvidenceQuote("", in: block) == nil)
        #expect(FactAndExtractCodec.snapEvidenceQuote("已核销 1 次", in: block) == "已核销1次")

        let conflictingBlock = "已核销1次，另备注已核销 1次"
        #expect(FactAndExtractCodec.snapEvidenceQuote("已核销  1  次", in: conflictingBlock) == "已核销  1  次")

        let transport = StubTransport { _ in
            AIChatResponse(content: """
            {"facts":[
              {
                "src":"B1","category":"award_delivered","polarity":"confirmed","issuer":"中国南方航空",
                "campaignName":null,"summary":"302里程将于2027年1月1日到期","quantity":1,"amount":302,"unit":"miles",
                "progressKind":null,"cutoffDate":"2026/12/18","credentialCode":null,"expiresAt":"2027年1月1日",
                "period":"2026-12","cardLast4":null,"rewardKind":"voucher","payoutDeadline":"2027.01.31",
                "evidenceQuote":"   "
              },
              {
                "src":"B1","category":"award_promised","polarity":"expected_future","issuer":"招商银行",
                "campaignName":"12月达标礼","summary":"测试非法日期与时间戳保留","quantity":1,"amount":50,"unit":"cny",
                "progressKind":null,"cutoffDate":"2026-02-29","credentialCode":null,"expiresAt":"2027-01-31T23:59:59+08:00",
                "period":"2026-12","cardLast4":null,"rewardKind":"voucher","payoutDeadline":"2027年4月31日",
                "evidenceQuote":"已核销 1 次"
              }
            ]}
            """)
        }
        let facts = try await FactAndExtractCodec.runFactRead(source: makeSMSSource(block), transport: transport)
        #expect(facts.count == 2)
        #expect(facts[0].cutoffDate == "2026-12-18")
        #expect(facts[0].expiresAt == "2027-01-01")
        #expect(facts[0].payoutDeadline == "2027-01-31")
        #expect(facts[0].evidenceQuote == nil)

        #expect(facts[1].cutoffDate == nil)
        #expect(facts[1].expiresAt == "2027-01-31T23:59:59+08:00")
        #expect(facts[1].payoutDeadline == nil)
        #expect(facts[1].evidenceQuote == "已核销1次")
    }

    // MARK: - 5. HardCandidateFilter

    @Test("HardCandidateFilter isolates banks in factAttribution, extends post-deadline/standing recall, hardens deterministicOfferMatch & numerals, and strips city-named banks in region inference")
    func hardCandidateFilterBlindSpots() {
        // 1. factAttribution Stage 1 excludes unrelated bank sharing payment rail even when issuerProtected == false.
        let icbcOffer = OfferRecord(
            id: "icbc-wx",
            issuer: "中国工商银行",
            title: "微信支付满100减20",
            benefit: "工行卡微信支付立减20元",
            category: .directDiscount,
            publishedAt: "2026-12-01T00:00:00Z"
        )
        let cmbOffer = OfferRecord(
            id: "cmb-wx",
            issuer: "招商银行",
            title: "微信支付满100减20",
            benefit: "招行卡微信支付立减20元",
            category: .directDiscount,
            publishedAt: "2026-12-01T00:00:00Z"
        )
        let wxPlatformOffer = OfferRecord(
            id: "wx-platform",
            issuer: "微信支付",
            title: "微信支付通用立减",
            benefit: "微信支付立减金",
            category: .directDiscount,
            publishedAt: "2026-12-01T00:00:00Z"
        )
        let cmbReceipt = CandidateTarget(
            issuer: "招商银行",
            title: "微信支付活动",
            text: "您的微信立减金已到账",
            receivedAt: "2026-12-15T00:00:00Z"
        )
        let factPool = HardCandidateFilter.selectCandidates(
            for: cmbReceipt,
            from: [icbcOffer, cmbOffer, wxPlatformOffer],
            mode: .factAttribution
        )
        #expect(Set(factPool.map(\.id)) == ["cmb-wx", "wx-platform"])

        // 2. factAttribution recalls undated recurring/standing offers past 120d AND delayed payouts >35d after timed ISO deadline.
        let recurringOld = OfferRecord(
            id: "cmb-weekly-standing",
            issuer: "招商银行",
            title: "周五餐饮返现",
            benefit: "每周五消费满100返10",
            category: .directDiscount,
            cadence: "每周五",
            deadline: nil,
            publishedAt: "2026-01-01T00:00:00Z"
        )
        let delayedPayoutTimed = OfferRecord(
            id: "cmb-oct-timed",
            issuer: "招商银行",
            title: "10月达标礼",
            benefit: "10月消费满5000返50",
            category: .taskCampaign,
            deadline: "2026-10-31T23:59:59+08:00",
            publishedAt: "2026-07-01T00:00:00Z"
        )
        let decReceipt = CandidateTarget(
            issuer: "招商银行",
            title: "达标礼返现",
            text: "返现已到账",
            receivedAt: "2026-12-20T10:00:00Z" // 50d after Oct 31 (>35d, <=120d), >350d after Jan 1
        )
        let recalled = HardCandidateFilter.selectCandidates(
            for: decReceipt,
            from: [recurringOld, delayedPayoutTimed],
            mode: .factAttribution
        )
        #expect(Set(recalled.map(\.id)) == ["cmb-weekly-standing", "cmb-oct-timed"])

        // 3. deterministicOfferMatch scans benefit for card products, retains single-digit reward tiers,
        //    requires benefit/merchant similarity in Path 1, and blocks distinct sibling hub-URL tasks in Path 2.
        let centurion = OfferRecord(
            id: "cmb-centurion",
            issuer: "招商银行",
            title: "境外消费返现",
            benefit: "仅限招商银行百夫长白金卡境外消费满5000返500",
            category: .taskCampaign,
            publishedAt: "2026-12-01T00:00:00Z"
        )
        #expect(HardCandidateFilter.deterministicOfferMatch(
            for: CandidateTarget(issuer: "招商银行", title: "境外消费返现", text: "仅限经典白金卡境外消费满5000返500"),
            benefit: "仅限招商银行经典白金卡境外消费满5000返500",
            from: [centurion]
        ) == nil)

        let tier5 = OfferRecord(
            id: "tier-5",
            issuer: "招商银行",
            title: "周末消费返现",
            benefit: "单笔消费满50元返5元刷卡金",
            category: .directDiscount,
            publishedAt: "2026-12-01T00:00:00Z"
        )
        #expect(HardCandidateFilter.deterministicOfferMatch(
            for: CandidateTarget(issuer: "招商银行", title: "周末消费返现", text: "单笔消费满50元返8元刷卡金"),
            benefit: "单笔消费满50元返8元刷卡金",
            from: [tier5]
        ) == nil)

        let meituanOffer = OfferRecord(
            id: "merchant-meituan",
            issuer: "招商银行",
            title: "周五消费返现",
            benefit: "美团外卖消费满200元返20元",
            category: .directDiscount,
            publishedAt: "2026-12-01T00:00:00Z"
        )
        #expect(HardCandidateFilter.deterministicOfferMatch(
            for: CandidateTarget(issuer: "招商银行", title: "周五消费返现", text: "中石化加油消费满200元返20元"),
            benefit: "中石化加油消费满200元返20元",
            from: [meituanOffer]
        ) == nil)

        let hubURL = "https://promo.cmbchina.com/december-hub?actId=202612"
        let hubFuel = OfferRecord(
            id: "hub-fuel",
            issuer: "招商银行",
            title: "12月加油消费返现",
            benefit: "加油消费满200元返20元，与外卖任务共享60元上限",
            category: .taskCampaign,
            deadline: "2026-12-31",
            entries: [OfferEntry(label: "活动页", kind: .url, value: hubURL, purpose: .enrollment)],
            publishedAt: "2026-12-01T00:00:00Z"
        )
        #expect(HardCandidateFilter.deterministicOfferMatch(
            for: CandidateTarget(
                issuer: "招商银行",
                title: "12月外卖消费返现",
                text: "外卖消费满200元返20元，与加油任务共享60元上限",
                deadline: "2026-12-31",
                urls: [hubURL]
            ),
            benefit: "外卖消费满200元返20元，与加油任务共享60元上限",
            from: [hubFuel]
        ) == nil)

        // 4. normalizeChineseNumerals compound handling (including thousands commas before CJK units).
        #expect(HardCandidateFilter.normalizeChineseNumerals("资产达标五十万") == "资产达标500000")
        #expect(HardCandidateFilter.normalizeChineseNumerals("资产达标50万") == "资产达标500000")
        #expect(HardCandidateFilter.normalizeChineseNumerals("满二十八减五折") == "满28减5折")
        #expect(HardCandidateFilter.normalizeChineseNumerals("消费满三十五元") == "消费满35元")
        #expect(HardCandidateFilter.normalizeChineseNumerals("单笔满5,000元") == "单笔满5000元")
        #expect(HardCandidateFilter.normalizeChineseNumerals("一万五千积分与1.5万分") == "15000积分与15000分")
        #expect(HardCandidateFilter.normalizeChineseNumerals("万事达百夫长万豪联名卡") == "万事达百夫长万豪联名卡")

        // 5. inferExplicitRegion ignores city-named banks/airlines and scans offer.benefit.
        #expect(HardCandidateFilter.inferExplicitRegion(from: "上海银行信用卡满100减20") == nil)
        #expect(HardCandidateFilter.inferExplicitRegion(from: "北京银行宁波银行南京银行广州银行四川银行") == nil)
        #expect(HardCandidateFilter.inferExplicitRegion(from: "深圳航空厦门航空四川航空杭州银行成都银行江苏银行") == nil)
        #expect(HardCandidateFilter.inferExplicitRegion(from: "上海银行深圳分行消费满100减20") == "深圳")

        let benefitRegionOffer = OfferRecord(
            id: "cmb-sh-benefit",
            issuer: "招商银行",
            title: "周末消费满200减20",
            benefit: "仅限上海地区招商银行信用卡持卡人参与",
            category: .directDiscount,
            publishedAt: "2026-12-01T00:00:00Z"
        )
        let beijingTarget = CandidateTarget(
            issuer: "招商银行",
            title: "周末消费满200减20",
            text: "仅限北京地区招商银行信用卡持卡人参与",
            receivedAt: "2026-12-10T00:00:00Z"
        )
        #expect(HardCandidateFilter.selectCandidates(for: beijingTarget, from: [benefitRegionOffer], mode: .offerDedup).isEmpty)
    }

    // MARK: - 6. OMLXClient, SummarizeCodec & InferenceQueue

    private final class StubURLProtocol: URLProtocol, @unchecked Sendable {
        nonisolated(unsafe) static var handler: (@Sendable (URLRequest) throws -> (HTTPURLResponse, Data))?
        static let lock = NSLock()

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        override func startLoading() {
            let currentHandler = Self.lock.withLock { Self.handler }
            guard let currentHandler else {
                client?.urlProtocol(self, didFailWithError: URLError(.badURL))
                return
            }
            do {
                let (response, data) = try currentHandler(request)
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: data)
                client?.urlProtocolDidFinishLoading(self)
            } catch {
                client?.urlProtocol(self, didFailWithError: error)
            }
        }

        override func stopLoading() {}
    }

    private func makeMockSession() -> URLSession {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [StubURLProtocol.self]
        return URLSession(configuration: cfg)
    }

    @Test("OMLXClient strips all think variants, extracts outer JSON objects before inner arrays, decodes split-UTF8 errors, and validates /v1/models JSON")
    func omlxClientBlindSpots() async throws {
        // stripThinkingBlocks: paired, prefix-injected, and trailing unclosed.
        #expect(OMLXClient.stripThinkingBlocks("<think>step 1</think>{\"ok\":true}") == "{\"ok\":true}")
        #expect(OMLXClient.stripThinkingBlocks("prefix reasoning\nline2</think>\n{\"ok\":true}").trimmingCharacters(in: .whitespacesAndNewlines) == "{\"ok\":true}")
        #expect(OMLXClient.stripThinkingBlocks("{\"ok\":true}<think>truncated reasoning") == "{\"ok\":true}")

        // extractJSONData prefers earliest outer delimiter so inner arrays never truncate outer objects.
        let wrappedObj = "Result:\n{\"enrollmentMode\":\"manual\",\"validWeekdays\":[5]}\nDone."
        let objData = try OMLXClient.extractJSONData(from: wrappedObj)
        let objParsed = try #require(try JSONSerialization.jsonObject(with: objData) as? [String: Any])
        #expect(objParsed["enrollmentMode"] as? String == "manual")
        #expect(objParsed["validWeekdays"] as? [Int] == [5])

        // probeHealth & probeDecisionHealth reject HTML / empty data lists.
        let session = makeMockSession()
        let client = OMLXClient(
            config: AIEndpointConfig(
                baseURL: URL(string: "http://mock.omlx.local/v1")!,
                model: "Qwen3.5-4B-8bit",
                decisionModel: "d3-flash-oQ4e"
            ),
            session: session,
            maxRetries: 0
        )

        StubURLProtocol.lock.withLock {
            StubURLProtocol.handler = { req in
                let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
                return (resp, Data("<html><body>Not oMLX</body></html>".utf8))
            }
        }
        let htmlHealth = await client.probeHealth()
        #expect(!htmlHealth.isReady)
        let htmlDecisionHealth = await client.probeDecisionHealth()
        #expect(!htmlDecisionHealth.isReady)

        StubURLProtocol.lock.withLock {
            StubURLProtocol.handler = { req in
                let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
                return (resp, Data(#"{"object":"list","data":[]}"#.utf8))
            }
        }
        #expect(!(await client.probeHealth()).isReady)
        #expect(!(await client.probeDecisionHealth()).isReady)

        // postJSON UTF-8 error snippet survives a 3-byte CJK character split right at byte 512.
        let prefixASCII = String(repeating: "a", count: 511)
        let splitBody = Data((prefixASCII + "中文错误信息").utf8)
        #expect(splitBody.count > 512)
        #expect(String(data: splitBody.prefix(512), encoding: .utf8) == nil)
        StubURLProtocol.lock.withLock {
            StubURLProtocol.handler = { req in
                let resp = HTTPURLResponse(url: req.url!, statusCode: 400, httpVersion: "HTTP/1.1", headerFields: nil)!
                return (resp, splitBody)
            }
        }
        do {
            _ = try await client.send(AIChatRequest(systemPrompt: "sys", userContent: .text("hi")))
            Issue.record("Expected HTTP 400 error")
        } catch OMLXClientError.httpError(let code, let body) {
            #expect(code == 400)
            #expect(body.hasPrefix(prefixASCII))
            #expect(!body.isEmpty)
        }
    }

    @Test("SummarizeCodec preserves angle-bracket numeric comparisons while stripping HTML tags and unsafe schemes")
    func summarizeCodecPreservesComparisons() {
        let md = SummarizeCodec.sanitizeMarkdown(
            "prefix</think>- 消费<100元不返现，单笔>500元返现50元 <script>alert(1)</script> <a href=\"x\">link</a> [bad](javascript:alert(1))<br/>"
        )
        #expect(md.contains("<100元不返现，单笔>500元"))
        #expect(!md.contains("<script>"))
        #expect(!md.contains("<a "))
        #expect(!md.contains("<br/>"))
        #expect(!md.contains("javascript:"))
    }

    @Test("InferenceQueue honors cancellation on both fast path and queued continuation path without leaking slots")
    func inferenceQueueCancellationSafety() async throws {
        let queue = InferenceQueue(maxConcurrency: 1)

        // Fast path: already-cancelled task must throw CancellationError without running operation or holding a slot.
        let ranFast = OSAllocatedUnfairLock(initialState: false)
        let cancelledFast = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try await queue.enqueue(priority: .live) {
                ranFast.withLock { $0 = true }
            }
        }
        await #expect(throws: CancellationError.self) {
            try await cancelledFast.value
        }
        #expect(ranFast.withLock { $0 } == false)
        #expect(await queue.status().active == 0)

        // Continuation path: task cancelled while waiting in queue throws CancellationError without leaking slot.
        let holderStarted = OSAllocatedUnfairLock(initialState: false)
        let holder = Task {
            try await queue.enqueue(priority: .live) {
                holderStarted.withLock { $0 = true }
                try await Task.sleep(for: .milliseconds(120))
            }
        }
        while !holderStarted.withLock({ $0 }) {
            try await Task.sleep(for: .milliseconds(5))
        }

        let ranQueued = OSAllocatedUnfairLock(initialState: false)
        let waiter = Task {
            try await queue.enqueue(priority: .live) {
                ranQueued.withLock { $0 = true }
            }
        }
        while await queue.status().queued == 0 {
            try await Task.sleep(for: .milliseconds(5))
        }
        waiter.cancel()
        await #expect(throws: CancellationError.self) {
            try await waiter.value
        }
        try await holder.value
        #expect(ranQueued.withLock { $0 } == false)
        let finalStatus = await queue.status()
        #expect(finalStatus.active == 0 && finalStatus.queued == 0)
    }

    // MARK: - 7. LinkMetadataAdapter & EntryNormalizer

    private final class LinkMockURLProtocol: URLProtocol, @unchecked Sendable {
        nonisolated(unsafe) static var handler: (@Sendable (URLRequest, URLProtocol, any URLProtocolClient) -> Void)?
        static let lock = NSLock()

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        override func startLoading() {
            let h = Self.lock.withLock { Self.handler }
            guard let h, let client else { return }
            h(request, self, client)
        }

        override func stopLoading() {}
    }

    @Test("LinkMetadataAdapter blocks SSRF redirects, non-public IPv4/IPv6 variants, matrix session params, survives 64KB UTF-8 truncation, avoids negative-cache poisoning, strips web extensions, and matches paired OG quotes")
    func linkMetadataAdapterBlindSpots() async {
        // 1. Non-public IPv4/IPv6 obfuscations & matrix session params.
        let blockedURLs = [
            "http://[::ffff:127.0.0.1]/v1/models",
            "http://[::ffff:169.254.169.254]/latest/meta-data",
            "http://[0:0:0:0:0:0:0:1]:8000/v1/models",
            "http://127.1/admin",
            "http://2130706433/admin",
            "http://0x7f000001/admin",
            "https://promo.bank-demo.invalid/index.html;jsessionid=SECRET12345",
            "https://promo.bank-demo.invalid/act;token=xyz/rules",
        ]
        for u in blockedURLs {
            #expect(LinkMetadataAdapter.evaluateDeterministicURLGuard(u) != .allowed, "Must block: \(u)")
        }

        // 2. Web extensions stripped before checking hasUpper && hasLower in high-entropy check.
        // Without stripping `.html`/`.aspx`, an all-caps bank campaign ID >= 24 chars with digits fails `hasUpper && hasLower`.
        #expect(LinkMetadataAdapter.evaluateDeterministicURLGuard(
            "https://promo.bank-demo.invalid/ccbact/DP21142612161547GG5A0001.html"
        ) == .allowed)
        #expect(LinkMetadataAdapter.evaluateDeterministicURLGuard(
            "https://promo.bank-demo.invalid/ccbact/DP21142612161547GG5A0001.aspx"
        ) == .allowed)
        #expect(LinkMetadataAdapter.evaluateDeterministicURLGuard(
            "https://promo.bank-demo.invalid/ccbact/a8F9k2L0mN4qR7tV9wX2yZ5bC8dE1f.html"
        ) != .allowed)

        // 3. OpenGraph paired quotes preserve apostrophes like McDonald's.
        let ogHTML = """
        <html><head>
        <meta property="og:title" content="McDonald's Friday 50% Off" />
        <meta content='Use "CMB" card for McDonald'\''s deals' property='og:description' />
        </head></html>
        """
        let og = LinkMetadataAdapter.parseOpenGraph(fromHTML: ogHTML)
        #expect(og.title == "McDonald's Friday 50% Off")

        // 4. Redirect to loopback IP is blocked BEFORE following (private URL never requested).
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [LinkMockURLProtocol.self]
        let session = URLSession(configuration: cfg)
        let adapter = LinkMetadataAdapter(session: session)
        let safeAI = StubTransport { _ in
            AIChatResponse(content: #"{"isOneTimeOrPersonal":false}"#)
        }

        let requestedURLs = OSAllocatedUnfairLock(initialState: [String]())
        LinkMockURLProtocol.lock.withLock {
            LinkMockURLProtocol.handler = { req, proto, client in
                let urlStr = req.url?.absoluteString ?? ""
                requestedURLs.withLock { $0.append(urlStr) }
                if urlStr.contains("redirect-ssrf") {
                    let target = URL(string: "http://127.0.0.1:8000/v1/models")!
                    let redirectResp = HTTPURLResponse(
                        url: req.url!,
                        statusCode: 302,
                        httpVersion: "HTTP/1.1",
                        headerFields: ["Location": target.absoluteString]
                    )!
                    client.urlProtocol(proto, wasRedirectedTo: URLRequest(url: target), redirectResponse: redirectResp)
                    return
                }
                let ok = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
                client.urlProtocol(proto, didReceive: ok, cacheStoragePolicy: .notAllowed)
                client.urlProtocol(proto, didLoad: Data("<html><head><title>Secret</title></head></html>".utf8))
                client.urlProtocolDidFinishLoading(proto)
            }
        }
        let ssrfResult = await adapter.fetchPreviewIfSafe(
            url: "https://promo.bank-demo.invalid/redirect-ssrf",
            surroundingText: "活动细则",
            sourceKind: .messages,
            sender: "95555",
            transport: safeAI
        )
        #expect(ssrfResult == nil)
        #expect(!requestedURLs.withLock { $0 }.contains { $0.contains("127.0.0.1") })

        // 5. >64KB Chinese UTF-8 page split mid-character decodes cleanly as UTF-8 (no ISO-Latin-1 mojibake).
        let header = "<html><head><meta property=\"og:title\" content=\"招商银行12月加油返现\" /></head><body>"
        let headerBytes = Data(header.utf8)
        // Choose filler so a 3-byte CJK character crosses the exact 64 KB (65536) boundary.
        let padCount = (LinkMetadataAdapter.maxHTMLBytes - headerBytes.count - 1)
        let chinesePage = Data((header + String(repeating: "x", count: padCount) + "招商银行活动细则" + String(repeating: "中", count: 500)).utf8)
        #expect(chinesePage.count > LinkMetadataAdapter.maxHTMLBytes)
        #expect(String(data: chinesePage.prefix(LinkMetadataAdapter.maxHTMLBytes), encoding: .utf8) == nil)

        LinkMockURLProtocol.lock.withLock {
            LinkMockURLProtocol.handler = { req, proto, client in
                let ok = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
                client.urlProtocol(proto, didReceive: ok, cacheStoragePolicy: .notAllowed)
                client.urlProtocol(proto, didLoad: chinesePage)
                client.urlProtocolDidFinishLoading(proto)
            }
        }
        let chinesePreview = await adapter.fetchPreviewIfSafe(
            url: "https://promo.bank-demo.invalid/chinese-long-page",
            surroundingText: "招商银行加油返现细则",
            sourceKind: .messages,
            sender: "95555",
            transport: safeAI
        )
        #expect(chinesePreview?.title == "招商银行12月加油返现")

        // 6. Transient offline AI / network errors do NOT poison negative cache.
        let retryURL = "https://promo.bank-demo.invalid/transient-recovery"
        let offlineAI = StubTransport { _ in throw OMLXClientError.networkError("offline") }
        let failedOnOfflineAI = await adapter.fetchPreviewIfSafe(
            url: retryURL,
            surroundingText: "活动细则",
            sourceKind: .messages,
            sender: "95555",
            transport: offlineAI
        )
        #expect(failedOnOfflineAI == nil)

        let failNetwork = OSAllocatedUnfairLock(initialState: true)
        LinkMockURLProtocol.lock.withLock {
            LinkMockURLProtocol.handler = { req, proto, client in
                if failNetwork.withLock({ $0 }) {
                    client.urlProtocol(proto, didFailWithError: URLError(.timedOut))
                    return
                }
                let ok = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
                client.urlProtocol(proto, didReceive: ok, cacheStoragePolicy: .notAllowed)
                client.urlProtocol(proto, didLoad: Data("<title>Recovered Offer</title>".utf8))
                client.urlProtocolDidFinishLoading(proto)
            }
        }
        let failedOnNetwork = await adapter.fetchPreviewIfSafe(
            url: retryURL,
            surroundingText: "活动细则",
            sourceKind: .messages,
            sender: "95555",
            transport: safeAI
        )
        #expect(failedOnNetwork == nil)

        failNetwork.withLock { $0 = false }
        let recovered = await adapter.fetchPreviewIfSafe(
            url: retryURL,
            surroundingText: "活动细则",
            sourceKind: .messages,
            sender: "95555",
            transport: safeAI
        )
        #expect(recovered?.title == "Recovered Offer")

        // 7. EntryNormalizer.normalizeURL preserves percent-encoded %2F while trimming literal trailing '/'.
        #expect(EntryNormalizer.normalizeURL("https://BANK.CN/promo/foo%2F") == "https://bank.cn/promo/foo%2F")
        #expect(EntryNormalizer.normalizeURL("https://BANK.CN/promo/foo%2Fbar///") == "https://bank.cn/promo/foo%2Fbar")
        #expect(EntryNormalizer.normalizeURL("https://BANK.CN/") == "https://bank.cn")
    }

    // MARK: - 8. VisionPosterAnalyzer & PipelineOrchestrator Poster QR Order

    @Test("VisionPosterAnalyzer applies EXIF orientation on non-downscaled images and fixes checkout Pattern I1 guards")
    func visionPosterEXIFAndCheckoutI1Guards() throws {
        // 1. Construct a visually 400x200 landscape image with a QR code in the top-left corner,
        //    stored as rotated raw 200x400 JPEG with EXIF orientation `.right` (6, 90° CW to display upright).
        //    Raw pixel (x=20..160, y_from_top=20..160) rotated 90° CW lands at visual top-right,
        //    while raw bottom-left (x=20..160, y_from_top=240..380) rotated 90° CW lands at visual top-left!
        let payload = "https://promo.bank-demo.invalid/exif-qr"
        let qrCG = try #require(QRCodeRenderer.generateCGImage(from: payload, dimension: 140))
        let rawW = 200
        let rawH = 400
        let cs = CGColorSpaceCreateDeviceRGB()
        let ctx = try #require(CGContext(
            data: nil, width: rawW, height: rawH, bitsPerComponent: 8, bytesPerRow: 0,
            space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: rawW, height: rawH))
        // CoreGraphics origin is bottom-left: y=20..160 is raw bottom-left -> after 90° CW (.right), becomes visual top-left!
        ctx.draw(qrCG, in: CGRect(x: 30, y: 20, width: 140, height: 140))
        let rotatedRawCG = try #require(ctx.makeImage())
        let exifJPEG = try makeJPEG(from: rotatedRawCG, orientation: .right)

        // vlmEncodedImage must bake the EXIF rotation into upright 400x200 pixels before stripping EXIF.
        let encoded = VisionPosterAnalyzer.vlmEncodedImage(from: exifJPEG)
        let encodedDims = try #require(VisionPosterAnalyzer.pixelDimensions(of: encoded.data))
        #expect(encodedDims.width == 400 && encodedDims.height == 200)

        // detectSquareQRCodes must decode with upright top-left bbox matching visual top-left (x < 0.45, y < 0.45).
        let regions = try VisionPosterAnalyzer.detectSquareQRCodes(in: exifJPEG, assetHash: "exif-right-test")
        #expect(regions.count == 1)
        #expect(regions[0].payload == payload)
        #expect(regions[0].bbox[0] < 0.45)
        #expect(regions[0].bbox[1] < 0.45)

        // 2. isCheckoutScreenText Pattern I1 respects official guards, new acquisition markers, and prose "使用...".
        for acquireCue in ["扫码领券", "立即领券", "点击领券", "抢券"] {
            let poster = "中国建设银行 优惠券 银行立减金 有效期至2026/12/30 有效期至2027/01/06 \(acquireCue)"
            #expect(!VisionPosterAnalyzer.isCheckoutScreenText(poster), "Must preserve poster with \(acquireCue)")
        }
        let prosePoster = """
        招商银行优惠券 微信立减金满100减20
        使用说明：使用微信支付绑定招行卡付款即可抵扣，使用范围限指定门店，使用条件为单笔满100元。
        """
        #expect(!VisionPosterAnalyzer.isCheckoutScreenText(prosePoster))

        let proseWithoutRuleHeader = """
        招商银行优惠券 微信立减金满100减20
        使用微信支付绑定招行卡付款，使用范围限指定门店，使用条件为单笔满100元，有效期至2026/12/31。
        """
        #expect(!VisionPosterAnalyzer.isCheckoutScreenText(proseWithoutRuleHeader))
    }

    @Test("PipelineOrchestrator detects QR codes on raw tall posters (1080x8000) before vlmEncodedImage downscales them")
    func orchestratorScansQROnRawUncrushedTallPoster() async throws {
        // Build a tall 1080x8000 WeChat-style long poster with a realistic 180x180 bank campaign QR code.
        // At full 1080px width the 180px QR code is crisp and readable; after vlmEncodedImage crushes
        // 1080x8000 -> 276x2048, the QR shrinks to ~46x46 JPEG-compressed px and becomes unreadable.
        let qrPayload = "https://promo.bank-demo.invalid/tall-poster-enroll?campaign=202612&channel=wechat_poster&scene=credit_card_cashback"
        let qrCG = try #require(QRCodeRenderer.generateCGImage(from: qrPayload, dimension: 180))
        let width = 1080
        let height = 8000
        let cs = CGColorSpaceCreateDeviceRGB()
        let ctx = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.draw(qrCG, in: CGRect(x: 450, y: 400, width: 180, height: 180))
        let tallCG = try #require(ctx.makeImage())
        let tallPNG = try makePNG(from: tallCG)

        // Prove that scanning the post-vlmEncodedImage crushed JPEG loses the QR code completely.
        let crushed = VisionPosterAnalyzer.vlmEncodedImage(from: tallPNG)
        let crushedDims = try #require(VisionPosterAnalyzer.pixelDimensions(of: crushed.data))
        #expect(crushedDims.width <= 300 && crushedDims.height == VisionPosterAnalyzer.maxVLMPosterLongEdge)
        #expect(try VisionPosterAnalyzer.detectSquareQRCodes(in: crushed.data).isEmpty)

        let tmpRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("dealradar-tall-qr-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpRoot) }

        let db = try DatabaseContainer(inMemory: true)
        let offerRepo = OfferRepository(container: db)
        let sourceRepo = SourceRepository(container: db)
        let store = try AttachmentStore(libraryRoot: tmpRoot)
        let ref = try store.store(data: tallPNG, ext: "png", role: .poster, sourceId: "src-tall-poster")

        let sawQRPrompt = OSAllocatedUnfairLock(initialState: false)
        let transport = StubTransport { req in
            switch req.schemaName {
            case "discover_poster_with_qr":
                if case .multimodalImageAndText(_, let text, _) = req.userContent, text.contains("QR1") {
                    sawQRPrompt.withLock { $0 = true }
                }
                let offersJSON = CoreJSON.encode([
                    DiscoverCard(
                        issuer: "招商银行",
                        title: "长海报消费返现",
                        benefit: "消费满1000元返50元立减金",
                        category: .taskCampaign,
                        audience: .all,
                        deadline: "2026-12-31"
                    )
                ])
                return AIChatResponse(content: """
                {"offers":\(offersJSON),"qrEntries":[{"qrId":"QR1","captionText":"扫码报名","purpose":"enrollment","ownerOffer":"长海报消费返现","isPrimaryAction":true}]}
                """)
            case "fit_predicate":
                return AIChatResponse(content: CoreJSON.encode(FitPredicate()))
            default:
                return AIChatResponse(content: #"{"offers":[]}"#)
            }
        }

        let orchestrator = PipelineOrchestrator(
            offerRepository: offerRepo,
            sourceRepository: sourceRepo,
            attachmentStore: store,
            transport: transport
        )
        let source = try sourceRepo.captureSource(SourceRecord(
            id: "src-tall-poster",
            kind: .manual,
            streamKey: "manual",
            receivedAt: "2026-12-18T10:00:00Z",
            factStatus: .done,
            rawText: "",
            visionCodes: [], // deliberately empty so PipelineOrchestrator must detect on raw bytes
            assetHashes: [ref.filename]
        ))

        let outcome = try await orchestrator.processSource(source, priority: .live)
        #expect(sawQRPrompt.withLock { $0 } == true)
        let createdID = try #require(outcome.discoveredOfferIds.first)
        let saved = try #require(try offerRepo.fetchOffer(id: createdID))
        #expect(saved.entries.map(\.value).contains(qrPayload))
    }
}
