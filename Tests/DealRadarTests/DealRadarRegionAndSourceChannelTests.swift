@testable import DealRadarAI
@testable import DealRadarCore
@testable import DealRadarMacIngestion
import Foundation
import Testing

@Suite("Region Extractor, Source Channel Attribution & SQL Scan Log Separation")
struct DealRadarRegionAndSourceChannelTests {

    private func makeTempRepo() throws -> (DealRepository, URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("dealradar-region-ui-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dbURL = dir.appendingPathComponent("dealradar.sqlite")
        let repo = try DealRepository(databaseURL: dbURL)
        return (repo, dir)
    }

    @Test("RegionExtractor defaults unspecified and national-brand deals to 全国")
    func regionExtractorNationalDefaults() {
        #expect(RegionExtractor.extract(
            issuerName: "广发银行",
            title: "广发信用卡云闪付满3000减30",
            benefitSummary: "每月各享1次机会"
        ) == "全国")

        #expect(RegionExtractor.extract(
            issuerName: "上海银行",
            title: "上海银行12月信用卡消费满6000元领券包",
            benefitSummary: "最高累计可领24张"
        ) == "全国")

        #expect(RegionExtractor.extract(
            issuerName: "中国建设银行",
            title: "建行信用卡消费达标抽刘德华巡回演唱会上海站购票名额"
        ) == "全国")

        #expect(RegionExtractor.extract(
            issuerName: "四川航空",
            title: "川航付费机上餐食预定权益"
        ) == "全国")

        #expect(RegionExtractor.extract(
            issuerName: "招商银行",
            title: "招行掌上生活消费达标领立减金",
            conditions: ["全国通用，不限地区持卡人参与"],
            rawText: "北京分行转发提醒"
        ) == "全国")

        // WeChat group header containing "港卡" must NOT tag a mainland national campaign as 香港
        #expect(RegionExtractor.extract(
            issuerName: "招商银行",
            title: "招商银行「十元风暴」年度活动",
            rawText: "【微信群：和宇哥一起薅港卡羊毛】\n标题：年度大戏！招行十元风暴来了"
        ) == "全国")

        // Bank employee referral footer ("建行廊坊分行...为您推荐了一款热门活动") must NOT tag a national promo as 廊坊
        #expect(RegionExtractor.extract(
            issuerName: "中国建设银行",
            title: "建行惠省钱10元小券包",
            rawText: "【微信群：VIP群】\n标题：惠省钱10元小券包2026\n摘要：建行廊坊分行个人金融部张倩为您推荐了一款热门活动"
        ) == "全国")

        // Multi-message WeChat bundle must NOT leak another deal's regional tag into a national deal
        #expect(RegionExtractor.extract(
            issuerName: "浦发银行",
            title: "浦发借记卡盒马满50减5（每月1次）",
            rawText: "【微信群：VIP群】（同发送者连续消息：用户A，共 3 条）\n[1] 山东工行转账活动\n[2] 浦发借记卡盒马满50减5"
        ) == "全国")
    }

    @Test("RegionExtractor detects provinces, cities, branches, districts, HK, and overseas")
    func regionExtractorRegionalHits() {
        #expect(RegionExtractor.extract(issuerName: "中国工商银行", title: "苏州工行：支付宝收款满10000减20") == "苏州")
        #expect(RegionExtractor.extract(issuerName: "中国工商银行", title: "工商银行上海分行微信转账活动") == "上海")
        #expect(RegionExtractor.extract(issuerName: "中信银行", title: "中信银行信用卡支付宝还款满减优惠（苏州）") == "苏州")
        #expect(RegionExtractor.extract(
            issuerName: "中国农业银行",
            title: "农行信用卡云闪付京东E卡满减优惠",
            benefitSummary: "限北京地区信用卡用户"
        ) == "北京")
        #expect(RegionExtractor.extract(issuerName: "中国农业银行", title: "安徽农行银联信用卡线上消费满18减3") == "安徽")
        #expect(RegionExtractor.extract(issuerName: "交通银行", title: "交通银行买单吧12月宁波分行消费礼遇季") == "宁波")
        #expect(RegionExtractor.extract(issuerName: "四川银行", title: "四川银行成都分行「悦享有礼」") == "成都")
        #expect(RegionExtractor.extract(issuerName: "中国农业银行", title: "黑龙江农行信用卡「哇宝日日返」") == "黑龙江")
        #expect(RegionExtractor.extract(issuerName: "中国工商银行", title: "工行信用卡爱购广西消费达标领3+5立减金") == "广西")
        #expect(RegionExtractor.extract(issuerName: "AlipayHK", title: "AlipayHK 消费立减 HK$20") == "香港")
        #expect(RegionExtractor.extract(issuerName: "中国农业银行", title: "农行Visa卡境外消费三重汇率补贴至高10%") == "境外")
        #expect(RegionExtractor.extract(issuerName: "微信支付", title: "第三期南山区入境消费券") == "深圳")
        #expect(RegionExtractor.extract(issuerName: "中国建设银行", title: "建设银行湘江支行「尊享有礼」") == "湖南")
    }

    @Test("RegionExtractor hierarchical matching connects cities and parent provinces")
    func regionHierarchicalMatching() {
        let szWithNat = RegionExtractor.matchingRegionValues(for: "深圳", includeNational: true)
        #expect(szWithNat.contains("深圳"))
        #expect(szWithNat.contains("广东"))
        #expect(szWithNat.contains("全国"))
        #expect(!szWithNat.contains("广州"))

        let gdOnly = RegionExtractor.matchingRegionValues(for: "广东", includeNational: false)
        #expect(gdOnly.contains("广东"))
        #expect(gdOnly.contains("深圳"))
        #expect(gdOnly.contains("广州"))
        #expect(!gdOnly.contains("全国"))
    }

    @Test("SourceChannelKind separates WeChat groups from WeChat official accounts and SMS")
    func sourceChannelResolution() {
        #expect(SourceChannelKind.resolve(sourceKind: .wechat, sourceMessageID: "wx:12345@chatroom:99") == .wechatGroup)
        #expect(SourceChannelKind.resolve(sourceKind: .wechat, sourceMessageID: "wx:gh_abcdef:99") == .wechatSubscription)
        #expect(SourceChannelKind.resolve(sourceKind: .wechat, sourceMessageID: "wx:jinsuiqqcard:3318674") == .wechatSubscription)
        #expect(SourceChannelKind.resolve(sourceKind: .messages, sourceMessageID: "msg-1") == .messages)
        #expect(SourceChannelKind.resolve(sourceKind: .manualImage, sourceMessageID: nil) == .manualImage)
    }

    @Test("DealItem decodes legacy JSON without regionScope as 全国")
    func dealItemDecodesMissingRegionScope() throws {
        let deal = DealItem(issuerName: "招商银行", title: "十元风暴")
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(deal)
        var json = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        json.removeValue(forKey: "regionScope")
        let stripped = try JSONSerialization.data(withJSONObject: json)

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(DealItem.self, from: stripped)
        #expect(decoded.regionScope == "全国")
    }

    @Test("SQL-pushed DealListQuery filters by source channel and region hierarchy and projects metadata")
    func sqlPushedSourceAndRegionFiltering() async throws {
        let (repo, dir) = try makeTempRepo()
        defer { try? FileManager.default.removeItem(at: dir) }

        let now = Date()
        let groupDeal = DealItem(
            offerKind: .reward,
            issuerName: "中国农业银行",
            title: "深圳农行云闪付立减",
            benefitSummary: "满100减20",
            regionScope: "深圳",
            sourceKind: .wechat,
            sender: "羊毛交流群",
            sourceMessageID: "wx:998877@chatroom:101",
            discoveredAt: now,
            associatedSources: [
                AssociatedSource(sourceKind: .wechat, sender: "羊毛二群", sourceMessageID: "wx:112233@chatroom:102", rawText: "转发", receivedAt: now)
            ]
        )
        let subDeal = DealItem(
            offerKind: .reward,
            issuerName: "中国农业银行",
            title: "广东农行全省消费券",
            benefitSummary: "满200减30",
            regionScope: "广东",
            sourceKind: .wechat,
            sender: "农业银行信用卡",
            sourceMessageID: "wx:jinsuiqqcard:201",
            discoveredAt: now
        )
        let smsNationalDeal = DealItem(
            offerKind: .reward,
            issuerName: "招商银行",
            title: "招行全国立减金",
            benefitSummary: "10元立减金",
            regionScope: "全国",
            sourceKind: .messages,
            sender: "95555",
            sourceMessageID: "sms-301",
            discoveredAt: now
        )
        let hkDeal = DealItem(
            offerKind: .reward,
            issuerName: "AlipayHK",
            title: "AlipayHK 消费券",
            benefitSummary: "满50减10",
            regionScope: "香港",
            sourceKind: .wechat,
            sender: "港卡群",
            sourceMessageID: "wx:hk@chatroom:401",
            discoveredAt: now
        )

        for d in [groupDeal, subDeal, smsNationalDeal, hkDeal] {
            _ = try await repo.upsertLocalDeal(d)
        }

        // Source channel separation: group vs subscription vs messages
        let groupRows = try await repo.queryDealSummaries(query: DealListQuery(destination: .pendingRewards, sourceFilter: .wechatGroup), now: now)
        #expect(groupRows.count == 2)
        let szRow = try #require(groupRows.first(where: { $0.id == groupDeal.id }))
        #expect(szRow.sender == "羊毛交流群")
        #expect(szRow.sourceChannelKind == .wechatGroup)
        #expect(szRow.regionScope == "深圳")
        #expect(szRow.associatedSourceCount == 1)

        let subRows = try await repo.queryDealSummaries(query: DealListQuery(destination: .pendingRewards, sourceFilter: .wechatSubscription), now: now)
        #expect(subRows.map(\.id) == [subDeal.id])
        #expect(subRows.first?.sourceChannelKind == .wechatSubscription)

        let smsRows = try await repo.queryDealSummaries(query: DealListQuery(destination: .pendingRewards, sourceFilter: .messages), now: now)
        #expect(smsRows.map(\.id) == [smsNationalDeal.id])

        // Hierarchical region filter: 深圳 + 全国 -> matches 深圳 + 广东 + 全国 (excludes 香港)
        let szWithNat = try await repo.queryDealSummaries(
            query: DealListQuery(destination: .pendingRewards, regionFilter: .region(name: "深圳", includeNational: true)),
            now: now
        )
        #expect(Set(szWithNat.map(\.id)) == Set([groupDeal.id, subDeal.id, smsNationalDeal.id]))

        // Province filter without national: 广东 -> matches 广东 + 深圳 (excludes 全国 & 香港)
        let gdOnly = try await repo.queryDealSummaries(
            query: DealListQuery(destination: .pendingRewards, regionFilter: .region(name: "广东", includeNational: false)),
            now: now
        )
        #expect(Set(gdOnly.map(\.id)) == Set([groupDeal.id, subDeal.id]))

        // National only
        let natOnly = try await repo.queryDealSummaries(
            query: DealListQuery(destination: .pendingRewards, regionFilter: .nationalOnly),
            now: now
        )
        #expect(natOnly.map(\.id) == [smsNationalDeal.id])

        // Available non-national region counts
        let regionCounts = try await repo.fetchAvailableRegionCounts(now: now)
        #expect(Set(regionCounts.map(\.regionScope)) == Set(["深圳", "广东", "香港"]))
    }

    @Test("SQL-pushed Scan Log channel filter keeps SMS logs visible behind 550+ WeChat logs")
    func sqlPushedScanLogChannelSeparation() async throws {
        let (repo, dir) = try makeTempRepo()
        defer { try? FileManager.default.removeItem(at: dir) }

        let base = Date()
        var entries: [ScanLogEntry] = []
        // 5 older SMS logs
        for i in 0..<5 {
            entries.append(ScanLogEntry(
                timestamp: base.addingTimeInterval(Double(-2000 - i)),
                messageDate: base.addingTimeInterval(Double(-2000 - i)),
                sourceKind: .messages,
                sender: "95588",
                snippet: "工行短信 \(i)",
                rawText: "工行短信原文 \(i)",
                outcome: .notDeal
            ))
        }
        // 550 newer WeChat logs (would completely crowd out SMS in a global LIMIT 500 query)
        for i in 0..<550 {
            entries.append(ScanLogEntry(
                timestamp: base.addingTimeInterval(Double(i)),
                messageDate: base.addingTimeInterval(Double(i)),
                sourceKind: .wechat,
                sender: "羊毛群",
                sourceMessageID: "wx:1@chatroom:\(i)",
                snippet: "群聊消息 \(i)",
                rawText: "群聊原文 \(i)",
                outcome: .notDeal
            ))
        }
        try await repo.upsertScanLogs(entries)

        let counts = try await repo.loadScanLogChannelCounts(failedOnly: false)
        #expect(counts.all == 555)
        #expect(counts.wechat == 550)
        #expect(counts.messages == 5)
        #expect(counts.manual == 0)

        let smsLogs = try await repo.loadScanLogs(channel: .messages, limit: 500)
        #expect(smsLogs.count == 5)
        #expect(smsLogs.allSatisfy { $0.sourceKind == .messages })

        let smsSenders = try await repo.loadScanLogSenders(channel: .messages)
        #expect(smsSenders == ["95588"])
    }

    @Test("Traditional Chinese issuers and official airline/UnionPay URLs ground without phishing false positives")
    func traditionalChineseAndAirlineURLGrounding() {
        #expect(IssuerRegistry.findFirstKnownIssuer(in: "滙豐卡享美食優惠，綁卡即減 HK$50")?.canonicalName == "汇丰银行")
        #expect(IssuerRegistry.findFirstKnownIssuer(in: "恒生銀行Just Pay立減")?.canonicalName == "恒生银行")
        #expect(IssuerRegistry.matchOfficialURLHost(in: "https://m.csair.com/b/?LaM8biV75r")?.canonicalName == "中国南方航空")
        #expect(IssuerRegistry.matchOfficialURLHost(in: "https://dw.cup.com.cn/SjLaafpb")?.canonicalName == "中国银联")
        #expect(IssuerRegistry.matchOfficialURLHost(in: "https://n.95508.com/u/IO0SC12O0")?.canonicalName == "广发银行")
        #expect(IssuerRegistry.matchOfficialURLHost(in: "https://s.ccb.cn/s/a/7Dt")?.canonicalName == "中国建设银行")
    }

    @Test("Routine points-burn guard preserves mixed cash-rebate promos while still rejecting pure points offsets")
    func pointsBurnGuardPreservesCashRebates() {
        let mixedCoffee = "【农行信用卡咖啡福利上新】星巴克周一专属满40返10元；瑞幸云闪付积分抵现最高抵扣5元"
        #expect(OfferGuardPredicates.isRoutinePointsBurnPromo(sourceText: mixedCoffee) == false)

        let pureOffset = "【中国农业银行】农行积分抵现金！12月31日前单笔最高抵扣10%，最高抵扣10元"
        #expect(OfferGuardPredicates.isRoutinePointsBurnPromo(sourceText: pureOffset) == true)
    }

    @Test("CloudExtractionPayload throws on empty/missing-isDeal JSON so retry triggers instead of silent notDeal")
    func cloudExtractionPayloadRejectsMalformedEmptyJSON() throws {
        let decoder = JSONDecoder()

        #expect(throws: Error.self) {
            _ = try decoder.decode(CloudExtractionPayload.self, from: Data("{}".utf8))
        }
        #expect(throws: Error.self) {
            _ = try decoder.decode(CloudExtractionPayload.self, from: Data(#"{"deals":[]}"#.utf8))
        }
        #expect(throws: Error.self) {
            _ = try decoder.decode(CloudExtractionPayload.self, from: Data(#"{"isDeal":false}"#.utf8))
        }

        let validNegative = try decoder.decode(
            CloudExtractionPayload.self,
            from: Data(#"{"isDeal":false,"messageType":"other_noise","reason":"普通闲聊"}"#.utf8)
        )
        #expect(validNegative.isDeal == false)
        #expect(validNegative.reason == "普通闲聊")

        #expect(CloudAPIBackend.isActionableCloudVerdict(isDeal: true, messageType: "actionable_deal") == true)
        #expect(CloudAPIBackend.isActionableCloudVerdict(isDeal: true, messageType: "reward") == true)
        #expect(CloudAPIBackend.isActionableCloudVerdict(isDeal: true, messageType: "campaign") == true)
        #expect(CloudAPIBackend.isActionableCloudVerdict(isDeal: true, messageType: "card_or_limit_ad") == false)
        #expect(CloudAPIBackend.isActionableCloudVerdict(isDeal: true, messageType: "other_noise") == false)
        #expect(CloudAPIBackend.isActionableCloudVerdict(isDeal: false, messageType: "actionable_deal") == false)
    }

    @Test("shouldAttemptOfferSplit skips single SMS/WeChat cards and runs on bundles, multi-URL, or posters")
    func offerSplitGatingSkipsSingleMessages() {
        let singleCard = DealAnalysisInput(
            sender: "招商银行信用卡",
            text: "【微信订阅号：招商银行信用卡】\n标题：招行12月消费满2万返50元立减金\n链接：https://cmbt.cn/abc123",
            sourceKind: .wechat
        )
        #expect(OfferIntelligenceEngine.shouldAttemptOfferSplit(input: singleCard, ocrText: "") == false)

        let multiBundle = DealAnalysisInput(
            sender: "羊毛群",
            text: "【微信群：羊毛群】（同发送者连续消息：用户A，共 2 条）\n[1] 建行满100减20\n[2] 农行满200返30",
            sourceKind: .wechat
        )
        #expect(OfferIntelligenceEngine.shouldAttemptOfferSplit(input: multiBundle, ocrText: "") == true)

        let multiURL = DealAnalysisInput(
            sender: "手动录入",
            text: "活动1 https://ccb.com/a\n活动2 https://abchina.com/b",
            sourceKind: .manualPaste
        )
        #expect(OfferIntelligenceEngine.shouldAttemptOfferSplit(input: multiURL, ocrText: "") == true)

        let posterWithOCR = DealAnalysisInput(
            sender: "手动录入",
            text: "",
            imageURLs: [URL(fileURLWithPath: "/tmp/poster.jpg")],
            sourceKind: .manualImage
        )
        #expect(OfferIntelligenceEngine.shouldAttemptOfferSplit(
            input: posterWithOCR,
            ocrText: String(repeating: "农行信用卡满减活动规则说明与参与方式详情内容", count: 5)
        ) == true)

        // Single WeChat structured card whose only numbered lines (`1. / 2. / 3.`) are inside `♦提示：`
        // must NOT trigger offer splitting (otherwise paraphrasing drops the card URL and QR code).
        let singleCardWithNumberedTips = DealAnalysisInput(
            sender: "玩卡交流群",
            text: """
            【微信群：玩卡交流群】
            标题：2026河北农行加油满230减30（12月）
            摘要：12月活动分批投放优惠券，如暂未领到，可尝试领取“狂欢消费节-加油满减活动”满230元减30元加油优惠券。
            ♦成功领券后在省内指定中石油中石化加油站享满230元立减30元优惠。
            ♦提示：
            1.净消费金额为剔除退货交易后的消费金额。
            2.单客户每月限领取1张优惠券，有效期7天且最长不超过当月。
            3.活动细则及门店查看：农行掌银-城市专区-信用卡专区。
            链接：https://wx.abchina.com.invalid/webank/main-view/openTagForZHSes?id=DEMO01
            """,
            sourceKind: .wechat
        )
        #expect(OfferIntelligenceEngine.shouldAttemptOfferSplit(input: singleCardWithNumberedTips, ocrText: "") == false)

        // Genuine numbered multi-offer roundup BEFORE a trailing `温馨提示：` still splits.
        let roundupBeforeTips = DealAnalysisInput(
            sender: "玩卡交流群",
            text: """
            【微信群：玩卡交流群】
            1. 招商银行12月消费满20000元返88元刷卡金，名额有限先到先得
            2. 交通银行周五最红星期五加油满200元立减20元，需提前在买单吧领取资格
            温馨提示：
            1. 退货交易不计入达标金额
            """,
            sourceKind: .wechat
        )
        #expect(OfferIntelligenceEngine.shouldAttemptOfferSplit(input: roundupBeforeTips, ocrText: "") == true)
    }

    @Test("backfillSingleParentURLIfNeeded restores dropped parent URL for single-issuer or URL-less splits")
    func backfillSingleParentURLRestoresLinkAndQRSource() {
        let parentURL = "https://wx.abchina.com.invalid/webank/main-view/openTagForZHSes?id=DEMO01"

        var singleIssuerEntries: [ActionEntry] = [
            ActionEntry(kind: .steps, label: "参与步骤", value: "农行掌银领券")
        ]
        OfferIntelligenceEngine.backfillSingleParentURLIfNeeded(
            into: &singleIssuerEntries,
            parentURLs: [parentURL],
            parentDistinctPrimaryIssuerCount: 1,
            anySegmentContainedParentURL: false
        )
        #expect(singleIssuerEntries.contains { $0.kind == .link && $0.value == parentURL })

        // Multi-issuer split where another segment already kept the URL must NOT copy that URL onto a different bank's card.
        var otherBankEntries: [ActionEntry] = [
            ActionEntry(kind: .steps, label: "参与步骤", value: "建行App报名")
        ]
        OfferIntelligenceEngine.backfillSingleParentURLIfNeeded(
            into: &otherBankEntries,
            parentURLs: [parentURL],
            parentDistinctPrimaryIssuerCount: 2,
            anySegmentContainedParentURL: true
        )
        #expect(otherBankEntries.contains { $0.kind == .link } == false)
    }

    @Test("MessageGroundingHints exposes verified official URL domain issuer in prompt")
    func groundingHintsIncludeOfficialURLDomain() {
        let hints = IssuerRegistry.extractGroundingHints(
            sender: "通天马牌VIP服务群",
            text: "标题：赢大疆运动相机 链接：https://n.95508.com/u/IO0SC12O0",
            ocrText: ""
        )
        #expect(hints.urlHostIssuer?.canonicalName == "广发银行")
        #expect(hints.formattedForPrompt().contains("链接官方域名归属：广发银行（银行）"))
    }

    @Test("Near-identical title merges across 31-day enrollment vs. voucher expiry gap")
    func identicalTitleMergesAcrossEnrollmentAndVoucherExpiryGap() {
        let base = Date()
        let dec31 = Calendar.current.date(byAdding: .day, value: 19, to: base)!
        let jan31 = Calendar.current.date(byAdding: .day, value: 50, to: base)!

        let existing = DealItem(
            offerKind: .campaign,
            issuerName: "中国农业银行",
            title: "农行信用卡12月消费满2万返30元刷卡金",
            benefitSummary: "报名后12月累计消费满2万元获30元刷卡金券",
            expireTime: jan31,
            discoveredAt: base
        )
        let incoming = DealItem(
            offerKind: .reward,
            issuerName: "中国农业银行",
            title: "农行信用卡12月消费满2万返30元刷卡金",
            benefitSummary: "12月消费满2万元得30元刷卡金",
            expireTime: dec31,
            discoveredAt: base.addingTimeInterval(3600)
        )
        if case .similarDeal(let matched) = DeduplicationService.findDuplicate(for: incoming, in: [existing], now: base) {
            #expect(matched.id == existing.id)
        } else {
            Issue.record("Expected identical-title 12/31 vs 01/31 campaign pair to merge")
        }
    }

    @Test("Funding-issuer attribution promotes transit cards and payment-channel bank offers to true issuing bank and blocks carriers/group names")
    func fundingIssuerAttributionHardening() {
        _ = OfferIntelligenceEngine()
        let settings = AppSettings()

        // 1. BOC Octopus/Suica top-up mistakenly emitted as 八达通 -> recovers to 中国银行
        let transitInput = DealAnalysisInput(
            sender: "羊毛群",
            text: "中国银行信用卡 Apple Pay 充值八达通/西瓜卡无门槛立减40元",
            sourceKind: .wechat,
            sourceMessageID: "wx:123@chatroom:1"
        )
        let transitResult = OfferValidationPipeline.finalizeResult(
            isDeal: true,
            offerKindRaw: "reward",
            recurrenceRaw: "one_time",
            recurrenceNote: "",
            progressUnitRaw: "checklist",
            targetValue: 0,
            tiersSummary: [],
            rewardDescription: "",
            payoutTiming: "",
            isCompletionNotice: false,
            completedCampaignHint: "",
            confidence: 0.9,
            reason: "",
            domainRaw: "支付平台",
            issuerRaw: "八达通",
            title: "中行充值八达通/西瓜卡立减40元",
            benefitSummary: "满40减40",
            conditions: [],
            startTimeRaw: "",
            expireTimeRaw: "",
            rawTimeText: "",
            codes: [],
            links: [],
            participationGuide: "",
            detectedQRCodes: [],
            input: transitInput,
            ocrText: "",
            settings: settings,
            providerName: "test"
        )
        #expect(transitResult.isDeal == true)
        #expect(transitResult.issuerName == "中国银行")
        #expect(transitResult.domain == .bank)

        // 2. ICBC Alipay offer mistakenly emitted as 支付宝 -> promotes to 中国工商银行
        let icbcInput = DealAnalysisInput(
            sender: "羊毛群",
            text: "工商信用卡支付宝消费满20000随机减30-128元",
            sourceKind: .wechat,
            sourceMessageID: "wx:123@chatroom:2"
        )
        let icbcResult = OfferValidationPipeline.finalizeResult(
            isDeal: true,
            offerKindRaw: "campaign",
            recurrenceRaw: "one_time",
            recurrenceNote: "",
            progressUnitRaw: "cny",
            targetValue: 20000,
            tiersSummary: [],
            rewardDescription: "随机减30-128元",
            payoutTiming: "",
            isCompletionNotice: false,
            completedCampaignHint: "",
            confidence: 0.9,
            reason: "",
            domainRaw: "支付平台",
            issuerRaw: "支付宝",
            title: "工商信用卡支付宝消费满20000随机减30-128元",
            benefitSummary: "随机减30-128元",
            conditions: [],
            startTimeRaw: "",
            expireTimeRaw: "",
            rawTimeText: "",
            codes: [],
            links: [],
            participationGuide: "",
            detectedQRCodes: [],
            input: icbcInput,
            ocrText: "",
            settings: settings,
            providerName: "test"
        )
        #expect(icbcResult.isDeal == true)
        #expect(icbcResult.issuerName == "中国工商银行")
        #expect(icbcResult.domain == .bank)

        // 3. AlipayHK mistakenly emitted as 支付宝 -> normalizes to AlipayHK
        let hkInput = DealAnalysisInput(
            sender: "羊毛群",
            text: "AlipayHK 旅行+ 组队5折刷内地码",
            sourceKind: .wechat,
            sourceMessageID: "wx:123@chatroom:3"
        )
        let hkResult = OfferValidationPipeline.finalizeResult(
            isDeal: true,
            offerKindRaw: "reward",
            recurrenceRaw: "one_time",
            recurrenceNote: "",
            progressUnitRaw: "checklist",
            targetValue: 0,
            tiersSummary: [],
            rewardDescription: "",
            payoutTiming: "",
            isCompletionNotice: false,
            completedCampaignHint: "",
            confidence: 0.9,
            reason: "",
            domainRaw: "支付平台",
            issuerRaw: "支付宝",
            title: "AlipayHK 旅行+ 组队5折",
            benefitSummary: "5折刷内地码",
            conditions: [],
            startTimeRaw: "",
            expireTimeRaw: "",
            rawTimeText: "",
            codes: [],
            links: [],
            participationGuide: "",
            detectedQRCodes: [],
            input: hkInput,
            ocrText: "",
            settings: settings,
            providerName: "test"
        )
        #expect(hkResult.isDeal == true)
        #expect(hkResult.issuerName == "AlipayHK")
        #expect(hkResult.regionScope == "香港")

        // 4. Unbranded bank ranking screenshot emitted as 支付宝 -> rejected instead of misfiled under payment
        let unbrandedBankInput = DealAnalysisInput(
            sender: "羊毛群",
            text: "[附图片]",
            imageURLs: [URL(fileURLWithPath: "/tmp/rank.jpg")],
            sourceKind: .wechat,
            sourceMessageID: "wx:123@chatroom:4"
        )
        let unbrandedResult = OfferValidationPipeline.finalizeResult(
            isDeal: true,
            offerKindRaw: "campaign",
            recurrenceRaw: "one_time",
            recurrenceNote: "",
            progressUnitRaw: "checklist",
            targetValue: 0,
            tiersSummary: [],
            rewardDescription: "",
            payoutTiming: "",
            isCompletionNotice: false,
            completedCampaignHint: "",
            confidence: 0.85,
            reason: "",
            domainRaw: "支付平台",
            issuerRaw: "支付宝",
            title: "消费排名竞赛——前12000名获500元刷卡金",
            benefitSummary: "500元线上刷卡金，支付宝微信消费可抵扣",
            conditions: [],
            startTimeRaw: "",
            expireTimeRaw: "",
            rawTimeText: "",
            codes: [],
            links: [],
            participationGuide: "",
            detectedQRCodes: [],
            input: unbrandedBankInput,
            ocrText: "岁末享豪礼 500元线上刷卡金 支付宝微信消费可抵扣",
            settings: settings,
            providerName: "test"
        )
        #expect(unbrandedResult.isDeal == false)

        // 5. Telecom carrier (中国联通) -> rejected
        let carrierInput = DealAnalysisInput(
            sender: "10010",
            text: "【中国联通】年终限时漫游特惠，15.9元/天起",
            sourceKind: .messages
        )
        let carrierResult = OfferValidationPipeline.finalizeResult(
            isDeal: true,
            offerKindRaw: "reward",
            recurrenceRaw: "one_time",
            recurrenceNote: "",
            progressUnitRaw: "checklist",
            targetValue: 0,
            tiersSummary: [],
            rewardDescription: "",
            payoutTiming: "",
            isCompletionNotice: false,
            completedCampaignHint: "",
            confidence: 0.85,
            reason: "",
            domainRaw: "卡组织",
            issuerRaw: "中国联通",
            title: "中国联通境外漫游特惠",
            benefitSummary: "15.9元/天",
            conditions: [],
            startTimeRaw: "",
            expireTimeRaw: "",
            rawTimeText: "",
            codes: [],
            links: [],
            participationGuide: "",
            detectedQRCodes: [],
            input: carrierInput,
            ocrText: "",
            settings: settings,
            providerName: "test"
        )
        #expect(carrierResult.isDeal == false)
    }

    @Test("Wallet bank filter restricts bank deals while keeping payment deals visible, and markAllRead works in batch")
    func walletBankFilterAndMarkAllRead() async throws {
        let (repo, dir) = try makeTempRepo()
        defer { try? FileManager.default.removeItem(at: dir) }

        let now = Date()
        let cmb = DealItem(offerKind: .reward, issuerName: "招商银行", domain: .bank, title: "招行立减", isRead: false, discoveredAt: now)
        let csb = DealItem(offerKind: .reward, issuerName: "长沙银行", domain: .bank, title: "长沙立减", isRead: false, discoveredAt: now)
        let wx = DealItem(offerKind: .reward, issuerName: "微信支付", domain: .payment, title: "微信摇优惠", isRead: false, discoveredAt: now)
        for d in [cmb, csb, wx] {
            _ = try await repo.upsertLocalDeal(d)
        }

        let filtered = try await repo.queryDealSummaries(
            query: DealListQuery(destination: .pendingRewards, allowedBankIssuers: ["招商银行"]),
            now: now
        )
        #expect(Set(filtered.map(\.id)) == Set([cmb.id, wx.id]))

        let changed = try await repo.markAllRead(ids: [cmb.id, csb.id, wx.id])
        #expect(changed == 3)
        let afterRead = try await repo.queryDealSummaries(query: DealListQuery(destination: .pendingRewards), now: now)
        #expect(afterRead.allSatisfy { $0.isRead })
    }

    @Test("Gray-market cashout/social-boost spam, cross-year expiry rollover, 5 new aliases, and future spend campaign promotion")
    func spamGuardrailsYearRolloverAliasesAndCampaignPromotion() {
        // 1. Gray-market cashout / scalper / social-boost spam
        #expect(OfferGuardPredicates.isGrayMarketOrSocialSpam(title: "万30收支付宝不分期", sourceText: "万30收支付宝不分期") == true)
        #expect(OfferGuardPredicates.isGrayMarketOrSocialSpam(title: "邮储208立减礼包", sourceText: "85出208致富宝邮政信用卡立减金，我会私发给你一个链接") == true)
        #expect(OfferGuardPredicates.isGrayMarketOrSocialSpam(title: "找搭子，抽至高333元红包", sourceText: "邀好友助力，点击助力同享奖励") == true)
        #expect(OfferGuardPredicates.isGrayMarketOrSocialSpam(title: "招行12月消费满2万返50", sourceText: "报名后12月消费满2万元返50元立减金") == false)

        // 2. Cross-year month rollover (Dec 2026 anchor + "1月份活动" parsed as Jan 2026 -> rolls to Jan 2027)
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone.current
        let dec2026 = cal.date(from: DateComponents(year: 2026, month: 12, day: 10, hour: 12))!
        let jan2026 = cal.date(from: DateComponents(year: 2026, month: 1, day: 31, hour: 23, minute: 59))!
        let rolled = OfferTemporalParser.rollOverCrossYearExpiryIfNeeded(jan2026, anchorDate: dec2026, sourceText: "安徽建行私行客户1月份活动")
        #expect(cal.component(.year, from: rolled) == 2027)
        #expect(cal.component(.month, from: rolled) == 1)
        // Explicit past year stays untouched
        let pinned = OfferTemporalParser.rollOverCrossYearExpiryIfNeeded(jan2026, anchorDate: dec2026, sourceText: "有效期至2026年1月31日")
        #expect(cal.component(.year, from: pinned) == 2026)

        // End-to-end finalizeResult rolls BOTH startTime and expireTime forward on undated Q4->Q1 ranges (e.g. "2月1日至2月28日")
        _ = OfferIntelligenceEngine()
        let crossYearResult = OfferValidationPipeline.finalizeResult(
            isDeal: true, offerKindRaw: "campaign", recurrenceRaw: "one_time", recurrenceNote: "",
            progressUnitRaw: "cny", targetValue: 8000, tiersSummary: [], rewardDescription: "88元刷卡金",
            payoutTiming: "", isCompletionNotice: false, completedCampaignHint: "",
            confidence: 0.92, reason: "", domainRaw: "银行", issuerRaw: "交通银行",
            title: "交行2月消费达标礼", benefitSummary: "累计消费满8000元赠88元刷卡金", conditions: [],
            startTimeRaw: "2026-02-01", expireTimeRaw: "2026-02-28", rawTimeText: "2月1日至2月28日",
            codes: [], links: [], participationGuide: "", detectedQRCodes: [],
            input: DealAnalysisInput(
                sender: "玩卡交流群",
                text: "交通银行信用卡2月份活动：2月1日至2月28日累计消费满8000元赠88元刷卡金，买单吧App报名参与。",
                receivedAt: dec2026,
                sourceKind: .wechat
            ),
            ocrText: "", settings: AppSettings(), providerName: "test"
        )
        #expect(crossYearResult.startTime.map { cal.component(.year, from: $0) } == 2027)
        #expect(crossYearResult.startTime.map { cal.component(.month, from: $0) } == 2)
        #expect(crossYearResult.expireTime.map { cal.component(.year, from: $0) } == 2027)
        #expect(crossYearResult.expireTime.map { cal.component(.month, from: $0) } == 2)

        // Explicit past 4-digit year in start date stays untouched
        let explicitYearResult = OfferValidationPipeline.finalizeResult(
            isDeal: true, offerKindRaw: "campaign", recurrenceRaw: "one_time", recurrenceNote: "",
            progressUnitRaw: "cny", targetValue: 8000, tiersSummary: [], rewardDescription: "88元刷卡金",
            payoutTiming: "", isCompletionNotice: false, completedCampaignHint: "",
            confidence: 0.92, reason: "", domainRaw: "银行", issuerRaw: "交通银行",
            title: "交行2026全年活动", benefitSummary: "2026年2月1日至2026年12月31日消费满8000元赠88元刷卡金", conditions: [],
            startTimeRaw: "2026-02-01", expireTimeRaw: "2026-12-31", rawTimeText: "2026年2月1日至2026年12月31日",
            codes: [], links: [], participationGuide: "", detectedQRCodes: [],
            input: DealAnalysisInput(
                sender: "玩卡交流群",
                text: "交通银行2026年2月1日至2026年12月31日累计消费满8000元赠88元刷卡金。",
                receivedAt: dec2026,
                sourceKind: .wechat
            ),
            ocrText: "", settings: AppSettings(), providerName: "test"
        )
        #expect(explicitYearResult.startTime.map { cal.component(.year, from: $0) } == 2026)

        // 3. New aliases & region-only placeholder guard
        #expect(IssuerRegistry.canonicalName(for: "中国浦发银行") == "浦发银行")
        #expect(IssuerRegistry.canonicalName(for: "中国平安银行") == "平安银行")
        #expect(IssuerRegistry.canonicalName(for: "财付通") == "微信支付")
        #expect(IssuerRegistry.canonicalName(for: "WeLab Bank") == "汇立银行")
        #expect(IssuerRegistry.canonicalName(for: "武汉工商信用卡") == "中国工商银行")
        #expect(OfferGuardPredicates.isGenericOrSuspiciousIssuer("湖南信用卡") == true)

        // 4. Policy A: cumulative/enrollment/recurring spend task promotes reward -> campaign,
        //    while one-shot instant checkout/recharge discounts without enrollment/accumulation/recurrence normalize to reward.
        _ = OfferIntelligenceEngine()
        let settings = AppSettings()
        let futureTask = OfferValidationPipeline.finalizeResult(
            isDeal: true, offerKindRaw: "reward", recurrenceRaw: "one_time", recurrenceNote: "",
            progressUnitRaw: "cny", targetValue: 5000, tiersSummary: [], rewardDescription: "返20元刷卡金",
            payoutTiming: "", isCompletionNotice: false, completedCampaignHint: "",
            confidence: 0.9, reason: "", domainRaw: "银行", issuerRaw: "中国农业银行",
            title: "农行信用卡支付宝累计消费满5000元返20元刷卡金",
            benefitSummary: "累计消费满5000元返20元刷卡金", conditions: [],
            startTimeRaw: "", expireTimeRaw: "", rawTimeText: "", codes: [], links: [],
            participationGuide: "", detectedQRCodes: [],
            input: DealAnalysisInput(sender: "羊毛群", text: "农行信用卡支付宝累计消费满5000元返20元刷卡金", sourceKind: .wechat),
            ocrText: "", settings: settings, providerName: "test"
        )
        #expect(futureTask.offerKind == .campaign)

        let oneShotInstantRebate = OfferValidationPipeline.finalizeResult(
            isDeal: true, offerKindRaw: "campaign", recurrenceRaw: "one_time", recurrenceNote: "",
            progressUnitRaw: "cny", targetValue: 1000, tiersSummary: [], rewardDescription: "返30元刷卡金",
            payoutTiming: "", isCompletionNotice: false, completedCampaignHint: "",
            confidence: 0.9, reason: "", domainRaw: "银行", issuerRaw: "兴业银行",
            title: "兴业银行单笔消费满1000元返30元刷卡金",
            benefitSummary: "单笔消费满1000元返30元刷卡金", conditions: [],
            startTimeRaw: "", expireTimeRaw: "", rawTimeText: "", codes: [], links: [],
            participationGuide: "", detectedQRCodes: [],
            input: DealAnalysisInput(sender: "羊毛群", text: "【兴业银行】2026年12月31日前单笔消费满1000元返30元刷卡金，同时支持积分抵现", sourceKind: .wechat),
            ocrText: "", settings: settings, providerName: "test"
        )
        #expect(oneShotInstantRebate.offerKind == .reward)

        let oneShotRechargeDiscount = OfferValidationPipeline.finalizeResult(
            isDeal: true, offerKindRaw: "campaign", recurrenceRaw: "one_time", recurrenceNote: "",
            progressUnitRaw: "cny", targetValue: 100, tiersSummary: [], rewardDescription: "随机立减5-20元",
            payoutTiming: "", isCompletionNotice: false, completedCampaignHint: "",
            confidence: 0.9, reason: "", domainRaw: "银行", issuerRaw: "招商银行",
            title: "招行西瓜卡充值满100随机立减",
            benefitSummary: "充值满100元随机立减5-20元", conditions: [],
            startTimeRaw: "", expireTimeRaw: "", rawTimeText: "", codes: [], links: [],
            participationGuide: "", detectedQRCodes: [],
            input: DealAnalysisInput(sender: "旅游羊毛群", text: "招商银行信用卡绑定Apple Pay给西瓜卡Suica充值满100元随机立减5-20元", sourceKind: .wechat),
            ocrText: "", settings: settings, providerName: "test"
        )
        #expect(oneShotRechargeDiscount.offerKind == .reward)

        let hkInstantDiscount = OfferValidationPipeline.finalizeResult(
            isDeal: true, offerKindRaw: "campaign", recurrenceRaw: "one_time", recurrenceNote: "",
            progressUnitRaw: "cny", targetValue: 300, tiersSummary: [], rewardDescription: "即減 HK$30",
            payoutTiming: "", isCompletionNotice: false, completedCampaignHint: "",
            confidence: 0.9, reason: "", domainRaw: "银行", issuerRaw: "恒生银行",
            title: "恒生餐饮签账满300即减30",
            benefitSummary: "本地餐飲簽賬滿 HK$300 即減 HK$30", conditions: [],
            startTimeRaw: "", expireTimeRaw: "", rawTimeText: "", codes: [], links: [],
            participationGuide: "", detectedQRCodes: [],
            input: DealAnalysisInput(sender: "港卡交流群", text: "恒生銀行信用卡於本地餐飲簽賬滿 HK$300 即減 HK$30，有效期至2026年12月25日。", sourceKind: .wechat),
            ocrText: "", settings: settings, providerName: "test"
        )
        #expect(hkInstantDiscount.offerKind == .reward)

        // Small-model cumulative & recurring source-text rescue: even when 3B omits "累计"/"每月" in its short title
        // and routes to reward with empty recurrenceRaw, finalizeResult promotes to campaign and backfills recurrence.
        let rescuedCumulative = OfferValidationPipeline.finalizeResult(
            isDeal: true, offerKindRaw: "reward", recurrenceRaw: "", recurrenceNote: "",
            progressUnitRaw: "", targetValue: 0, tiersSummary: [], rewardDescription: "",
            payoutTiming: "", isCompletionNotice: false, completedCampaignHint: "",
            confidence: 0.9, reason: "", domainRaw: "银行", issuerRaw: "兴业银行",
            title: "深圳兴业加油返50元", benefitSummary: "加油满1000返50元刷卡金", conditions: [],
            startTimeRaw: "", expireTimeRaw: "2026-08-31", rawTimeText: "", codes: [], links: [],
            participationGuide: "", detectedQRCodes: [],
            input: DealAnalysisInput(sender: "95561", text: "【深圳兴业】深圳分行专享加油返现！2026年8月1日至2026年8月31日，累计加油消费满1000元返50元刷卡金，次月10日前入账。", sourceKind: .messages),
            ocrText: "", settings: settings, providerName: "test"
        )
        #expect(rescuedCumulative.offerKind == .campaign)
        #expect(rescuedCumulative.campaignDetails?.targetValue == 1000)

        let rescuedWeeklyCount = OfferValidationPipeline.finalizeResult(
            isDeal: true, offerKindRaw: "reward", recurrenceRaw: "", recurrenceNote: "",
            progressUnitRaw: "", targetValue: 0, tiersSummary: [], rewardDescription: "",
            payoutTiming: "", isCompletionNotice: false, completedCampaignHint: "",
            confidence: 0.9, reason: "", domainRaw: "支付平台", issuerRaw: "微信支付",
            title: "微信支付惠支付立减金", benefitSummary: "领6元立减金", conditions: [],
            startTimeRaw: "", expireTimeRaw: "2026-10-31", rawTimeText: "", codes: [], links: [],
            participationGuide: "", detectedQRCodes: [],
            input: DealAnalysisInput(sender: "玩卡交流群", text: "【微信支付】每周四惠支付：即日起至2026年10月31日，每周四使用微信支付累计满3笔（单笔满10元）即可领取6元立减金。", sourceKind: .wechat),
            ocrText: "", settings: settings, providerName: "test"
        )
        #expect(rescuedWeeklyCount.offerKind == .campaign)
        #expect(rescuedWeeklyCount.campaignDetails?.recurrence == .weekly)
        #expect(rescuedWeeklyCount.campaignDetails?.progressUnit == .count)
        #expect(rescuedWeeklyCount.campaignDetails?.targetValue == 3)

        // "次月月底" contains substring "月月" but is a payout timing phrase, NOT a monthly recurring campaign.
        let oneTimeWithNextMonthEndPayout = OfferValidationPipeline.finalizeResult(
            isDeal: true, offerKindRaw: "campaign", recurrenceRaw: "one_time", recurrenceNote: "",
            progressUnitRaw: "points", targetValue: 1500, tiersSummary: [], rewardDescription: "加赠500奖励里程",
            payoutTiming: "次月月底前到账", isCompletionNotice: false, completedCampaignHint: "",
            confidence: 0.95, reason: "", domainRaw: "航司", issuerRaw: "中国南方航空",
            title: "南航明珠联名卡里程加赠",
            benefitSummary: "刷卡累计1500里程额外加赠500奖励里程", conditions: [],
            startTimeRaw: "2026-08-01", expireTimeRaw: "2026-10-31", rawTimeText: "2026年8月1日至2026年10月31日",
            codes: [], links: [], participationGuide: "", detectedQRCodes: [],
            input: DealAnalysisInput(
                sender: "95539",
                text: "【中国南方航空】明珠联名卡里程加赠：2026年8月1日至2026年10月31日，刷卡累计1500里程额外加赠500奖励里程，次月月底前到账。",
                sourceKind: .messages
            ),
            ocrText: "", settings: settings, providerName: "test"
        )
        #expect(oneTimeWithNextMonthEndPayout.campaignDetails?.recurrence == .oneTime)

        let alreadyEarned = OfferValidationPipeline.finalizeResult(
            isDeal: true, offerKindRaw: "reward", recurrenceRaw: "one_time", recurrenceNote: "",
            progressUnitRaw: "checklist", targetValue: 0, tiersSummary: [], rewardDescription: "",
            payoutTiming: "", isCompletionNotice: false, completedCampaignHint: "",
            confidence: 0.9, reason: "", domainRaw: "银行", issuerRaw: "中国银行",
            title: "中国银行投资进阶11月达标礼立减金已发放",
            benefitSummary: "11月达标礼已发放至账户，请尽快领取", conditions: [],
            startTimeRaw: "", expireTimeRaw: "", rawTimeText: "", codes: [], links: [],
            participationGuide: "", detectedQRCodes: [],
            input: DealAnalysisInput(sender: "羊毛群", text: "中国银行投资进阶11月达标礼立减金已发放", sourceKind: .wechat),
            ocrText: "", settings: settings, providerName: "test"
        )
        #expect(alreadyEarned.offerKind == .reward)
    }

    @Test("Ultra-short fragment guard blocks 2-char hallucination triggers and bill-statement guard blocks credit card bills")
    func ultraShortTextAndBillStatementGuards() {
        #expect(OfferGuardPredicates.isUltraShortTextWithoutOfferDetail("【微信群：VIP群】\n浦发") == true)
        #expect(OfferGuardPredicates.isUltraShortTextWithoutOfferDetail("【微信群：VIP群】\n工银微信信用卡") == true)
        #expect(OfferGuardPredicates.isUltraShortTextWithoutOfferDetail("【微信群：VIP群】\n上海建行新活动") == true)
        // Concrete compact shorthand with discount math still passes
        #expect(OfferGuardPredicates.isUltraShortTextWithoutOfferDetail("【微信群：VIP群】\n中行50-10") == false)
        #expect(OfferGuardPredicates.isUltraShortTextWithoutOfferDetail("【微信群：VIP群】\n抖音建行还款1000-5") == false)

        // Credit card monthly bill statement must be deterministically rejected
        let billSMS = "【中国农业银行】您尾号8773的信用卡12月账单人民币应还款额20509.61元，最低还款额2050.97元，到期还款日1月4日。"
        #expect(OfferGuardPredicates.isPureTransactionNotification(sender: "95599", text: billSMS) == true)
    }

    @Test("WeChatMessageBundler attaches prior text to structured cards & QR images, absorbs duplicate standalone text, and preserves cross-poll context without ID collision")
    func weChatStructuredCardAndCrossPollBundling() {
        let base = Date()
        let talker = "123456@chatroom"
        let textMsg = WeChatDecodedMessage(
            sourceMessageID: "wx:\(talker):101",
            talker: talker,
            talkerDisplayName: "羊毛群",
            talkerCategory: .group,
            senderUsername: "wxid_alice",
            senderDisplayName: "Alice",
            sortSeq: 101,
            serverID: 101,
            createTime: base,
            msgType: 1,
            textContent: "建行12月消费满5000领50元立减金，下面小程序报名"
        )
        let cardMsg = WeChatDecodedMessage(
            sourceMessageID: "wx:\(talker):102",
            talker: talker,
            talkerDisplayName: "羊毛群",
            talkerCategory: .group,
            senderUsername: "wxid_alice",
            senderDisplayName: "Alice",
            sortSeq: 102,
            serverID: 102,
            createTime: base.addingTimeInterval(12),
            msgType: 49,
            subType: 5,
            title: "点击立即参与",
            summary: "专题活动",
            cardURL: "https://mobile.ccb.com/act/123"
        )

        // 1. Same-batch on-device bundling: text + structured card merge into ONE bundle (no duplicate naked text bundle!)
        let sameBatchOnDevice = WeChatMessageBundler.bundleForOnDeviceAI([textMsg, cardMsg])
        #expect(sameBatchOnDevice.count == 1)
        #expect(sameBatchOnDevice[0].allSourceMessageIDs == ["wx:\(talker):101", "wx:\(talker):102"])
        #expect(sameBatchOnDevice[0].formattedForAI.contains("满5000领50元立减金"))
        #expect(sameBatchOnDevice[0].formattedForAI.contains("https://mobile.ccb.com/act/123"))

        // 2. Cross-poll memory: Tick 1 delivered textMsg; Tick 2 (45s later) delivers a bare QR image
        var memory: [String: [WeChatDecodedMessage]] = [:]
        WeChatMessageBundler.updatePriorTextMemory(&memory, with: [textMsg], now: base.addingTimeInterval(5))

        let qrImageMsg = WeChatDecodedMessage(
            sourceMessageID: "wx:\(talker):103",
            talker: talker,
            talkerDisplayName: "羊毛群",
            talkerCategory: .group,
            senderUsername: "wxid_alice",
            senderDisplayName: "Alice",
            sortSeq: 103,
            serverID: 103,
            createTime: base.addingTimeInterval(45),
            msgType: 3,
            imageMD5: "abcdef0123456789"
        )

        let tick2Cloud = WeChatMessageBundler.bundle([qrImageMsg], priorTextBySender: memory)
        #expect(tick2Cloud.count == 1)
        #expect(tick2Cloud[0].primaryMessageID == "wx:\(talker):103")
        #expect(tick2Cloud[0].allSourceMessageIDs == ["wx:\(talker):103"])
        #expect(tick2Cloud[0].contextMessages.count == 1)
        #expect(tick2Cloud[0].formattedForAI.contains("满5000领50元立减金"))
        #expect(tick2Cloud[0].formattedForAI.contains("[附图片]"))

        let tick2OnDevice = WeChatMessageBundler.bundleForOnDeviceAI([qrImageMsg], priorTextBySender: memory)
        #expect(tick2OnDevice.count == 1)
        #expect(tick2OnDevice[0].primaryMessageID == "wx:\(talker):103")
        #expect(tick2OnDevice[0].allSourceMessageIDs == ["wx:\(talker):103"])
        #expect(tick2OnDevice[0].contextMessages.count == 1)
        #expect(tick2OnDevice[0].formattedForAI.contains("满5000领50元立减金"))

        // 3. Merging a follow-up structured card into an existing text-only deal upgrades vague benefit summary and attaches URL/QR
        let textDeal = DealItem(
            offerKind: .campaign,
            issuerName: "中国建设银行",
            title: "建行12月消费满5000领50元立减金",
            benefitSummary: "具体权益内容需点击链接查看",
            sourceKind: .wechat,
            sender: "羊毛群",
            sourceMessageID: "wx:\(talker):101",
            discoveredAt: base
        )
        let cardDeal = DealItem(
            offerKind: .campaign,
            issuerName: "中国建设银行",
            title: "建行12月消费满5000领50元立减金",
            benefitSummary: "报名后12月累计消费满5000元可领取50元微信立减金",
            actionEntries: [ActionEntry(kind: .link, label: "报名入口", value: "https://mobile.ccb.com/act/123")],
            sourceKind: .wechat,
            sender: "羊毛群",
            sourceMessageID: "wx:\(talker):102",
            imageFilePaths: ["/tmp/qr.jpg"],
            discoveredAt: base.addingTimeInterval(45)
        )
        let merged = DeduplicationService.merge(incoming: cardDeal, into: textDeal)
        #expect(merged.benefitSummary == cardDeal.benefitSummary)
        #expect(merged.actionEntries.contains(where: { $0.value == "https://mobile.ccb.com/act/123" }))
        #expect(merged.imageFilePaths == ["/tmp/qr.jpg"])
        #expect(merged.associatedSources.count == 1)
    }

    @Test("Bare QR code URL payloads ground official bank domain for Apple On-Device AI prompts and finalizeResult")
    func qrPayloadGroundsOfficialBankHost() {
        let qr = DetectedQRCode(payload: "https://mobile.ccb.com/e_report/outlink/index.html?id=1", imagePath: "/tmp/qr.jpg")
        let enrichedOCR = OfferIntelligenceEngine.combineOCRWithQRPayloads(ocrText: "", detectedQRCodes: [qr])
        #expect(enrichedOCR.contains("https://mobile.ccb.com/e_report/outlink/index.html?id=1"))

        let hints = IssuerRegistry.extractGroundingHints(sender: "羊毛群", text: "[附图片]", ocrText: enrichedOCR)
        #expect(hints.urlHostIssuer?.canonicalName == "中国建设银行")
        #expect(hints.formattedForPrompt().contains("链接官方域名归属：中国建设银行（银行）"))
        #expect(!hints.bracketSignatures.contains("海报二维码识别结果"))

        // Synthetic WeChat group wrapper headers must never pollute bracketSignatures as official institution names,
        // while known official subscription accounts unwrap cleanly to the canonical issuer signature.
        let groupHints = IssuerRegistry.extractGroundingHints(
            sender: "港卡交流群",
            text: "【微信群：港卡交流群】\nWeLab Bank 12月消费返现活动：满3000港币返150港币。",
            ocrText: ""
        )
        #expect(groupHints.bracketSignatures.isEmpty)

        let officialSubHints = IssuerRegistry.extractGroundingHints(
            sender: "中国南方航空",
            text: "【微信订阅号：中国南方航空】\n12月会员日机票立减券开抢",
            ocrText: ""
        )
        #expect(officialSubHints.bracketSignatures == ["中国南方航空"])

        let genericSubHints = IssuerRegistry.extractGroundingHints(
            sender: "羊毛精选",
            text: "【微信订阅号：羊毛精选】\n【招商银行】满100减20",
            ocrText: ""
        )
        #expect(genericSubHints.bracketSignatures == ["招商银行"])

        // Even if Apple AI emitted generic "银行" on a bare QR image with empty printed OCR, finalizeResult grounds it to 中国建设银行.
        _ = OfferIntelligenceEngine()
        let result = OfferValidationPipeline.finalizeResult(
            isDeal: true, offerKindRaw: "reward", recurrenceRaw: "one_time", recurrenceNote: "",
            progressUnitRaw: "checklist", targetValue: 0, tiersSummary: [], rewardDescription: "",
            payoutTiming: "", isCompletionNotice: false, completedCampaignHint: "",
            confidence: 0.85, reason: "", domainRaw: "银行", issuerRaw: "银行",
            title: "建行扫码领立减金", benefitSummary: "扫码可领10元立减金", conditions: [],
            startTimeRaw: "", expireTimeRaw: "", rawTimeText: "", codes: [], links: [],
            participationGuide: "", detectedQRCodes: [qr],
            input: DealAnalysisInput(
                sender: "羊毛群",
                text: "扫码领10元立减金",
                imageURLs: [URL(fileURLWithPath: "/tmp/qr.jpg")],
                sourceKind: .wechat,
                sourceMessageID: "wx:1@chatroom:200"
            ),
            ocrText: "", settings: AppSettings(), providerName: "apple"
        )
        #expect(result.isDeal == true)
        #expect(result.issuerName == "中国建设银行")
        #expect(result.domain == .bank)
    }
}
