import CoreGraphics
import DealRadarAI
import DealRadarCore
import DealRadarMacEngine
import Foundation
import ImageIO
import os
import Testing
import UniformTypeIdentifiers

@Suite("Trivial WeChat Group Noise Filter")
struct TrivialGroupNoiseFilterTests {
    private final class CountingTransport: AIInferenceTransport, AIDecisionTransport, @unchecked Sendable {
        let calls = OSAllocatedUnfairLock(initialState: 0)
        func probeHealth() async -> OMLXHealthStatus { .ready(loadedModels: ["test"]) }
        func send(_ request: AIChatRequest) async throws -> AIChatResponse {
            calls.withLock { $0 += 1 }
            return AIChatResponse(content: #"{"offers":[]}"#, finishReason: "stop")
        }
        func decide(_ request: AIDecisionRequest) async throws -> AIDecisionResponse {
            calls.withLock { $0 += 1 }
            return AIDecisionResponse(answers: [
                "hasOffer": .predicate(name: "hasOffer", probability: 0.01),
                "hasFact": .predicate(name: "hasFact", probability: 0.01),
            ])
        }
    }

    private func makeSource(
        kind: SourceKind = .wxGroup,
        text: String,
        assets: [String] = []
    ) -> SourceRecord {
        SourceRecord(
            id: UUID().uuidString,
            kind: kind,
            streamKey: kind == .wxGroup ? "wxdb:room:grp1" : "messages:default",
            upstreamId: UUID().uuidString,
            receivedAt: "2026-12-18T00:00:00Z",
            rawText: text,
            blocks: text.isEmpty ? [] : [SourceBlock(id: "B1", author: "群友", quoted: false, text: text)],
            assetHashes: assets
        )
    }

    @Test("skips pure placeholders, emojis, and <=15-char signal-free WeChat group chit-chat")
    func skipsPureNoiseInWeChatGroup() {
        #expect(TrivialGroupNoiseFilter.shouldSkip(makeSource(text: "[表情]")) == true)
        #expect(TrivialGroupNoiseFilter.shouldSkip(makeSource(text: "[动画表情][微笑]😂😂")) == true)
        #expect(TrivialGroupNoiseFilter.shouldSkip(makeSource(text: "哈哈哈哈太真实了")) == true)
        #expect(TrivialGroupNoiseFilter.shouldSkip(makeSource(text: "收到谢谢大佬")) == true)
        #expect(TrivialGroupNoiseFilter.shouldSkip(makeSource(text: "")) == true)
        #expect(TrivialGroupNoiseFilter.shouldSkip(makeSource(text: "张三 拍了拍 李四 的肩膀")) == true)
        #expect(TrivialGroupNoiseFilter.shouldSkip(makeSource(text: "今天微信摇优惠摇到一个20元立减金")) == true)
        #expect(TrivialGroupNoiseFilter.shouldSkip(makeSource(text: "拼多多助力一下，帮我点一下砍一刀")) == true)
        #expect(TrivialGroupNoiseFilter.shouldSkip(makeSource(text: "低价出一个闲鱼电影票代拍")) == true)
        #expect(TrivialGroupNoiseFilter.shouldSkip(makeSource(text: "https://github.com/example/repo")) == true)
    }

    @Test("never skips messages with posters, digits, URLs, deal signals, longer text, or non-group channels")
    func preservesAllPotentialOfferOrFeedbackSignals() {
        // Poster attachment always kept even if text is empty or emoji.
        #expect(TrivialGroupNoiseFilter.shouldSkip(makeSource(text: "[表情]", assets: ["abc.png"])) == false)
        // Digits, URLs, bank/deal/feedback signals always kept even when ultra-short.
        #expect(TrivialGroupNoiseFilter.shouldSkip(makeSource(text: "满100减20")) == false)
        #expect(TrivialGroupNoiseFilter.shouldSkip(makeSource(text: "招行到账了")) == false)
        #expect(TrivialGroupNoiseFilter.shouldSkip(makeSource(text: "这个活动已黄")) == false)
        #expect(TrivialGroupNoiseFilter.shouldSkip(makeSource(text: "https://a.cn")) == false)
        // Longer numberless chit-chat (16...60 chars) is pre-skipped; messages >60 chars or with numbers/deal words pass.
        #expect(TrivialGroupNoiseFilter.shouldSkip(makeSource(text: "大家觉得今天下午的咖啡厅排队的人多不多呀")) == true)
        #expect(TrivialGroupNoiseFilter.shouldSkip(makeSource(text: "中行绑定ApplePay，充值八达通五折，有需要的自测")) == false)
        #expect(TrivialGroupNoiseFilter.shouldSkip(makeSource(text: String(repeating: "今天下午大家聊了一下最近信用卡权益变化以及各家银行的活动规则", count: 2))) == false)
        // SMS and official accounts are never pre-skipped by wx_group rule.
        #expect(TrivialGroupNoiseFilter.shouldSkip(makeSource(kind: .messages, text: "已退订")) == false)
        #expect(TrivialGroupNoiseFilter.shouldSkip(makeSource(kind: .wxOfficial, text: "[表情]")) == false)
    }

    @Test("skips quoted trivial replies, extended SMS noise, and official transaction notices while force-passing bank receipt SMS")
    func extendedPreFiltersAndDeterministicFactPass() {
        // Quoted short reply should be skipped even though the quoted parent carries an offer.
        let quotedReply = SourceRecord(
            id: UUID().uuidString,
            kind: .wxGroup,
            streamKey: "wxdb:room:grp1",
            upstreamId: UUID().uuidString,
            receivedAt: "2026-12-18T00:00:00Z",
            rawText: "兴业中石油300-20，每天凌晨\n\n收到",
            blocks: [
                SourceBlock(id: "B1", author: "群友A", quoted: true, text: "兴业中石油300-20，每天凌晨"),
                SourceBlock(id: "B2", author: "群友B", quoted: false, text: "收到"),
            ]
        )
        #expect(TrivialGroupNoiseFilter.shouldSkip(quotedReply) == true)

        // Quoted reply introducing a new concrete offer with digits must NOT be skipped.
        let quotedWithNewDeal = SourceRecord(
            id: UUID().uuidString,
            kind: .wxGroup,
            streamKey: "wxdb:room:grp1",
            upstreamId: UUID().uuidString,
            receivedAt: "2026-12-18T00:00:00Z",
            rawText: "兴业中石油300-20\n\n顺便还有满500减30",
            blocks: [
                SourceBlock(id: "B1", author: "群友A", quoted: true, text: "兴业中石油300-20"),
                SourceBlock(id: "B2", author: "群友B", quoted: false, text: "顺便还有满500减30"),
            ]
        )
        #expect(TrivialGroupNoiseFilter.shouldSkip(quotedWithNewDeal) == false)

        // Pure [视频号] share without deal cues
        #expect(TrivialGroupNoiseFilter.shouldSkip(makeSource(text: "[视频号] 搞笑宠物日常分享")) == true)

        // Extended SMS zero-AI rules: ops alerts, OTP, parcel, extended bank txn, carrier
        #expect(TrivialGroupNoiseFilter.shouldSkipRoutineBankSMS(makeSource(
            kind: .messages, text: "【Tencent】Dear user, a CM alarm under your account has been triggered."
        )) == true)
        #expect(TrivialGroupNoiseFilter.shouldSkipRoutineBankSMS(makeSource(
            kind: .messages, text: "【京东】您的验证码是：048342，五分钟内有效。"
        )) == true)
        #expect(TrivialGroupNoiseFilter.shouldSkipRoutineBankSMS(makeSource(
            kind: .messages, text: "【建设银行】您尾号9043的龙卡信用卡12月17日10:47消费3.50元，当前可用额度69756.14元。"
        )) == true)
        #expect(TrivialGroupNoiseFilter.shouldSkipRoutineBankSMS(makeSource(
            kind: .messages, text: "【滙豐銀行】您在01/08/2024透過結尾號碼8781的扣賬卡支付了CNY22.6。"
        )) == true)

        // Official account routine transaction notice skipped; promo article kept
        #expect(TrivialGroupNoiseFilter.shouldSkipRoutineOfficialNotice(makeSource(
            kind: .wxOfficial, text: "[链接] 交易结果通知 — 交易类型：尾号9043信用卡人民币消费\n交易金额：136.12元\n可用额度：69620.02元"
        )) == true)
        #expect(TrivialGroupNoiseFilter.shouldSkipRoutineOfficialNotice(makeSource(
            kind: .wxOfficial, text: "[链接] 12月支付立减金来啦\nhttps://mp.weixin.qq.com/s?__biz=123"
        )) == false)

        // Deterministic FactGate bypass for ABC 刷卡金转入 and explicit milestone confirmations
        #expect(TrivialGroupNoiseFilter.shouldForceFactGatePass(makeSource(
            kind: .messages, text: "【中国农业银行】您6688的信用卡11月21日11:13刷卡金转入50.00元，可用余额1987.87元。"
        )) == true)
        #expect(TrivialGroupNoiseFilter.shouldForceFactGatePass(makeSource(
            kind: .messages, text: "【中国银行】您本月已达标，戳https://e.boc.cn报名后，次月可抽5-1988元微信立减金"
        )) == true)
        #expect(TrivialGroupNoiseFilter.shouldForceFactGatePass(makeSource(
            kind: .messages, text: "【中信银行信用卡】您有白金卡升级资格，一键查看可提额度"
        )) == false)
    }

    @Test("DiscoverCodec post-filter drops vague issuers, POS spam, unguaranteed lotteries, pure zero-interest installments, and reconciles categories/deadlines")
    func discoverPostFilterAndNormalization() {
        // Vague issuer dropped
        #expect(DiscoverCodec.normalizeAndFilterCard(DiscoverCard(
            issuer: "未明确银行", title: "10月刷卡大挑战", benefit: "消费排名领100元立减金",
            category: .taskCampaign, audience: .all
        )) == nil)
        // POS hardware spam dropped, normal POS payment channel kept
        #expect(DiscoverCodec.normalizeAndFilterCard(DiscoverCard(
            issuer: "星驿付", title: "买断版电签神机", benefit: "无流量费189/台包邮",
            category: .directDiscount, audience: .all
        )) == nil)
        #expect(DiscoverCodec.normalizeAndFilterCard(DiscoverCard(
            issuer: "中国农业银行", title: "万事达线下刷卡返30", benefit: "POS刷卡单笔满3000元领30元支付宝立减金",
            category: .taskCampaign, audience: .all
        )) != nil)
        // Unguaranteed lottery dropped; >=5 CNY guaranteed floor kept
        #expect(DiscoverCodec.normalizeAndFilterCard(DiscoverCard(
            issuer: "中信银行", title: "基金专区抽红包", benefit: "至高抽5元红包",
            category: .taskCampaign, audience: .all
        )) == nil)
        #expect(DiscoverCodec.normalizeAndFilterCard(DiscoverCard(
            issuer: "中国建设银行", title: "受邀体验抽立减金", benefit: "0.01元报名抽5-20元微信立减金",
            category: .taskCampaign, audience: .invited
        )) != nil)
        // Pure zero-interest installment dropped; installment + cash discount kept
        #expect(DiscoverCodec.normalizeAndFilterCard(DiscoverCard(
            issuer: "中国农业银行", title: "苹果官网分期免息", benefit: "享至高24期0利息",
            category: .directDiscount, audience: .all
        )) == nil)
        #expect(DiscoverCodec.normalizeAndFilterCard(DiscoverCard(
            issuer: "中国农业银行", title: "淘宝分期免息及满减", benefit: "享24期0分期利息，叠加满1500元立减60元",
            category: .directDiscount, audience: .all
        )) != nil)
        // Non-financial mall ad dropped; bank-sponsored mall ad kept
        #expect(DiscoverCodec.normalizeAndFilterCard(DiscoverCard(
            issuer: "武汉光谷万象天地", title: "开业服装代金券", benefit: "75元购100元服装代金券",
            category: .timedDrop, audience: .all
        )) == nil)
        #expect(DiscoverCodec.normalizeAndFilterCard(DiscoverCard(
            issuer: "中国工商银行", title: "万象天地工行满减", benefit: "满750元减100元",
            category: .directDiscount, audience: .all
        )) != nil)
        // Category reconciliation: points_bonus precedence + card_apply strict scope + non-ISO deadline normalization
        let pts = DiscoverCodec.normalizeAndFilterCard(DiscoverCard(
            issuer: "中国农业银行", title: "京东周三双倍积分", benefit: "报名后每周三京东支付享2倍积分，上限1万分",
            category: .taskCampaign, audience: .all, deadline: "2026-12月"
        ), receivedAt: "2026-12-10T00:00:00Z")
        #expect(pts?.category == .pointsBonus)
        #expect(pts?.deadline == "2026-12-31")

        let depositOpen = DiscoverCodec.normalizeAndFilterCard(DiscoverCard(
            issuer: "东亚银行", title: "新户50万定存开户礼", benefit: "新开一类户资产达标50万送立减金",
            category: .cardApply, audience: .newCustomer, deadline: "当月底"
        ), receivedAt: "2026-12-10T00:00:00Z")
        #expect(depositOpen?.category == .taskCampaign)
        #expect(depositOpen?.deadline == "2026-12-31")

        let firstBind = DiscoverCodec.normalizeAndFilterCard(DiscoverCard(
            issuer: "中国银联", title: "云闪付首绑立减券包", benefit: "首次绑定云闪付即得15元立减券包",
            category: .cardApply, audience: .newCustomer
        ))
        #expect(firstBind?.category == .directDiscount)

        // Standing card-benefit descriptions dropped; enrollment-based cashback moved out of card_apply
        #expect(DiscoverCodec.normalizeAndFilterCard(DiscoverCard(
            issuer: "广发银行", title: "银联臻萃白金卡权益", benefit: "10大知名咖啡茶饮10%返现、携程消费2%返现、800元/年达标免年费",
            category: .cardApply, audience: .all
        )) == nil)
        #expect(DiscoverCodec.normalizeAndFilterCard(DiscoverCard(
            issuer: "中国建设银行", title: "尊享白金卡商旅健康权益", benefit: "3次境内机场/高铁接送服务、6次代驾服务",
            category: .cardApply, audience: .newCustomer
        )) == nil)
        let enrollCashback = DiscoverCodec.normalizeAndFilterCard(DiscoverCard(
            issuer: "中国农业银行", title: "Visa全球支付卡跨境返现", benefit: "报名后跨境线上商务场景笔笔返1.5%，奖池有限；有效期内免年费",
            category: .cardApply, audience: .all
        ))
        #expect(enrollCashback?.category == .taskCampaign)
    }

    @Test("HardCandidateFilter deterministicOfferMatch merges exact duplicate titles even when >=2 copies exist")
    func deterministicOfferDedupStopsSnowball() {
        let existing1 = OfferRecord(
            id: "o1", issuer: "兴业银行", title: "中石油充值满300减20",
            benefit: "中油好客e站充值300元满300减20", category: .directDiscount,
            publishedAt: "2026-12-01T00:00:00Z"
        )
        let existing2 = OfferRecord(
            id: "o2", issuer: "兴业银行", title: "中石油充值满300减20",
            benefit: "中油好客e站充值满300元，云闪付满300减20", category: .directDiscount,
            publishedAt: "2026-12-09T00:00:00Z"
        )
        let target = CandidateTarget(
            issuer: "兴业银行", title: "中石油充值满300减20",
            text: "中油好客e站充值300元满300减20", receivedAt: "2026-12-12T00:00:00Z"
        )
        let matched = HardCandidateFilter.deterministicOfferMatch(
            for: target,
            benefit: "中油好客e站充值300元满300减20",
            from: [existing1, existing2]
        )
        #expect(matched?.id == "o2")

        // Distinct numeric tiers under same title stay separate (e.g. 满1000减2 vs 满3000减9)
        let distinctTier = HardCandidateFilter.deterministicOfferMatch(
            for: CandidateTarget(issuer: "兴业银行", title: "中石油充值满300减20", text: "满1000减50"),
            benefit: "满1000元立减50元",
            from: [existing1]
        )
        #expect(distinctTier == nil)

        // Invitation annotations & Chinese numerals normalize cleanly (满万 == 满10000; （受邀） stripped)
        let psbc1 = OfferRecord(
            id: "psbc1", issuer: "中国邮政储蓄银行", title: "支付宝扫码满10000减66",
            benefit: "支付宝扫码消费满10000元立减66元", category: .timedDrop, publishedAt: "2026-12-10T00:00:00Z"
        )
        let psbcMatch = HardCandidateFilter.deterministicOfferMatch(
            for: CandidateTarget(issuer: "中国邮政储蓄银行", title: "支付宝扫码满万减66", text: "满10000减66"),
            benefit: "支付宝扫码消费满10000元立减66元",
            from: [psbc1]
        )
        #expect(psbcMatch?.id == "psbc1")

        // High-confidence fuzzy match merges phrasing variants while protecting distinct card products
        let spdb1 = OfferRecord(
            id: "spdb1", issuer: "浦发银行", title: "盒马礼品卡满50减5",
            benefit: "浦发银行信用卡购买盒马礼品卡满50元立减5元", category: .directDiscount, publishedAt: "2026-12-10T00:00:00Z"
        )
        let spdbMatch = HardCandidateFilter.deterministicOfferMatch(
            for: CandidateTarget(issuer: "浦发银行", title: "盒马购卡满50减5", text: "浦发银行信用卡购买盒马礼品卡满50元立减5元"),
            benefit: "浦发银行信用卡购买盒马礼品卡满50元立减5元",
            from: [spdb1]
        )
        #expect(spdbMatch?.id == "spdb1")

        let cibYouth = OfferRecord(
            id: "cib-youth", issuer: "兴业银行", title: "兴青年白金卡开卡礼",
            benefit: "新户核卡60天内消费满2000元送200元微信立减金", category: .cardApply, publishedAt: "2026-12-10T00:00:00Z"
        )
        let cibCar = HardCandidateFilter.deterministicOfferMatch(
            for: CandidateTarget(issuer: "兴业银行", title: "车主白金卡开卡礼", text: "新户核卡60天内消费满2000元送200元微信立减金"),
            benefit: "新户核卡60天内消费满2000元送200元微信立减金",
            from: [cibYouth]
        )
        #expect(cibCar == nil)

        // Single-bank payment-channel offers re-attribute to the sponsoring bank; multi-bank promos stay on payment platform
        let ccbViaAlipay = DiscoverCodec.normalizeAndFilterCard(DiscoverCard(
            issuer: "支付宝", title: "建行缴费积分翻倍", benefit: "使用建设银行信用卡支付生活缴费享多得1倍积分",
            category: .pointsBonus, audience: .all
        ))
        #expect(ccbViaAlipay?.issuer == "中国建设银行")

        let genericAlipay = DiscoverCodec.normalizeAndFilterCard(DiscoverCard(
            issuer: "支付宝", title: "多行信用卡还款满减", benefit: "不限银行使用支付宝还款满2000元随机立减",
            category: .directDiscount, audience: .all
        ))
        #expect(genericAlipay?.issuer == "支付宝")
    }

    @Test("LibraryMaintenanceService soft-deletes noise, normalizes categories/deadlines, merges duplicates, and cleans upgrade spam entitlements")
    func libraryMaintenanceServiceEndToEnd() throws {
        let db = try DatabaseContainer(inMemory: true)
        let offerRepo = OfferRepository(container: db)

        // 1. Noise offer (vague issuer) -> soft-deleted
        let noise = try offerRepo.insertOffer(OfferRecord(
            issuer: "未明确银行", title: "刷卡挑战", benefit: "领50元立减金", category: .taskCampaign
        ))
        // 2. Duplicate offers -> merged into newest
        let dupOld = try offerRepo.insertOffer(OfferRecord(
            issuer: "兴业银行", title: "中石油充值满300减20", benefit: "云闪付充值300元满300减20",
            category: .directDiscount, publishedAt: "2026-12-01T00:00:00Z"
        ))
        let dupNew = try offerRepo.insertOffer(OfferRecord(
            issuer: "兴业银行", title: "中石油充值满300减20", benefit: "中油好客e站充值满300元满300减20",
            category: .directDiscount, publishedAt: "2026-12-10T00:00:00Z"
        ))
        // 3. Miscategorized points offer + non-ISO deadline -> normalized
        let pts = try offerRepo.insertOffer(OfferRecord(
            issuer: "农行", title: "京东周三双倍积分", benefit: "每周三京东支付享2倍积分",
            category: .taskCampaign, deadline: "2026-12月", publishedAt: "2026-12-05T00:00:00Z"
        ))
        // 4. False claimable entitlement (upgrade marketing) -> soft-deleted
        let walletRepo = WalletRepository(container: db)
        let spamEnt = try #require(try walletRepo.grantEntitlements([EntitlementRecord(
            originKey: "test:upgrade-spam",
            family: .recurringClaimRight,
            issuer: "中信银行",
            title: "中信银行通知持卡人拥有白金卡升级资格，可查看可提额度",
            valueDisplay: "可提额度",
            state: .claimable
        )]).first)

        let report = try LibraryMaintenanceService.cleanupExistingLibrary(container: db)
        #expect(report.initialActiveOffers == 4)
        #expect(report.softDeletedNoiseOffers == 1)
        #expect(report.normalizedCategories == 1)
        #expect(report.normalizedDeadlines == 1)
        #expect(report.mergedDuplicateOffers == 1)
        #expect(report.softDeletedFalseClaimEntitlements == 1)
        #expect(report.finalActiveOffers == 2)

        #expect(try offerRepo.fetchOffer(id: noise.id)?.deletedAt != nil)
        #expect(try offerRepo.fetchOffer(id: dupOld.id) == nil)
        #expect(try offerRepo.fetchOffer(id: dupNew.id) != nil)
        let fixedPts = try #require(try offerRepo.fetchOffer(id: pts.id))
        #expect(fixedPts.category == .pointsBonus)
        #expect(fixedPts.deadline == "2026-12-31")
        #expect(try walletRepo.fetchActiveEntitlements().contains(where: { $0.id == spamEnt.id }) == false)
    }

    @Test("EvidenceGuard records confirmed cash-credit reversals with deterministic negative amount while rejecting other negations")
    func cashCreditReversalAndSecondPassDiscoverGuards() throws {
        let reversalText = "【中国农业银行】您6688的信用卡9月15日16:03刷卡金撤销10.00元，可用余额40641.42元。"
        let revSource = makeSource(kind: .messages, text: reversalText)
        #expect(TrivialGroupNoiseFilter.shouldForceFactGatePass(revSource) == true)

        let revItem = FactReadItem(
            src: "B1",
            category: .awardDelivered,
            polarity: .negatedOrFailed,
            issuer: "中国农业银行",
            summary: "农行尾号6688信用卡刷卡金撤销10.00元",
            quantity: 1,
            amount: 10.0,
            unit: .cny,
            cardLast4: "6688",
            rewardKind: .cashCredit,
            evidenceQuote: "刷卡金撤销10.00元"
        )
        let decision = EvidenceGuard.validateFact(revItem, source: revSource)
        guard case .grantEntitlements(let records) = decision else {
            Issue.record("Expected negative cash-credit reversal grant, got \(decision)")
            return
        }
        #expect(records.count == 1)
        #expect(records[0].state == .credited)
        #expect(records[0].valueDisplay == "-¥10")
        #expect(records[0].rewardMetadata.amountMinorUnits == -1000)

        // Ordinary failed enrollment/achievement remains strictly rejected.
        let failItem = FactReadItem(
            src: "B1", category: .enrollment, polarity: .negatedOrFailed,
            issuer: "中国农业银行", campaignName: "月月返现", summary: "报名失败"
        )
        if case .rejected(let reason) = EvidenceGuard.validateFact(failItem, source: revSource) {
            #expect(reason == "negated_or_failed_no_positive_mutation")
        } else {
            Issue.record("Non-reversal negation must stay rejected")
        }

        // Second-pass DiscoverCodec guards: reseller, orphan branch, social-security card, WeChat normalization
        #expect(DiscoverCodec.normalizeAndFilterCard(DiscoverCard(
            issuer: "银河权益", title: "屈臣氏30元浦发券", benefit: "¥26.5购买屈臣氏30元代金券，必须浦发渠道，其他不要",
            category: .directDiscount, audience: .all
        )) == nil)
        #expect(DiscoverCodec.normalizeAndFilterCard(DiscoverCard(
            issuer: "湘江支行", title: "尊享白金卡领立减金", benefit: "消费满2000元领微信立减金",
            category: .taskCampaign, audience: .all
        )) == nil)
        let wxNorm = DiscoverCodec.normalizeAndFilterCard(DiscoverCard(
            issuer: "微信", title: "10元微信立减金任务", benefit: "完成指定任务得10元微信立减金",
            category: .taskCampaign, audience: .all
        ))
        #expect(wxNorm?.issuer == "微信支付")
        let ssCard = DiscoverCodec.normalizeAndFilterCard(DiscoverCard(
            issuer: "中国银行", title: "激活社保保障随行", benefit: "开通社保卡至高得200元立减金券包",
            category: .cardApply, audience: .all
        ))
        #expect(ssCard?.category == .taskCampaign)

        // End-to-end commitFacts persistence check (verifies ReceiptObservation does not drop cash-credit reversals)
        let db = try DatabaseContainer(inMemory: true)
        let sourceRepo = SourceRepository(container: db)
        let walletRepo = WalletRepository(container: db)
        let savedSrc = try sourceRepo.captureSource(revSource)
        let res = try sourceRepo.commitFacts([SourceRepository.FactPlan(fact: revItem, unresolved: [])], source: savedSrc)
        #expect(res.applied == 1)
        let activeEnts = try walletRepo.fetchActiveEntitlements()
        #expect(activeEnts.count == 1)
        #expect(activeEnts[0].state == .credited)
        #expect(activeEnts[0].valueDisplay == "-¥10")
        #expect(activeEnts[0].rewardMetadata.amountMinorUnits == -1000)
    }

    @Test("skips routine bank transaction, bill, limit, refund, and paid installment SMS while preserving reward signals")
    func skipsRoutineBankSMSOnlyWithoutBenefitSignals() {
        #expect(TrivialGroupNoiseFilter.shouldSkipRoutineBankSMS(makeSource(
            kind: .messages,
            text: "【广发银行】您尾号7641广发卡23日11:39消费人民币13.60元。快速查账"
        )) == true)
        #expect(TrivialGroupNoiseFilter.shouldSkipRoutineBankSMS(makeSource(
            kind: .messages,
            text: "【中国农业银行】截至2月1日，您尾号5312信用卡1月人民币账单剩余应还款1008.29元"
        )) == true)
        #expect(TrivialGroupNoiseFilter.shouldSkipRoutineBankSMS(makeSource(
            kind: .messages,
            text: "【招商银行】您个人信用卡账户临额调整成功，额度临时变更为165000元"
        )) == true)
        #expect(TrivialGroupNoiseFilter.shouldSkipRoutineBankSMS(makeSource(
            kind: .messages,
            text: "【招商银行】您本月办理分期还款可享限时2.5折优惠！"
        )) == true)
        #expect(TrivialGroupNoiseFilter.shouldSkipRoutineBankSMS(makeSource(
            kind: .messages,
            text: "【南航】您的本月里程账单已出炉，戳 https://m.csair.com"
        )) == true)

        // Never skip if any reward, milestone, voucher, or benefit keyword appears.
        #expect(TrivialGroupNoiseFilter.shouldSkipRoutineBankSMS(makeSource(
            kind: .messages,
            text: "【广发银行】您尾号7641消费人民币100元，已在数字生活礼遇活动中达标并获赠20元立减金"
        )) == false)
        #expect(TrivialGroupNoiseFilter.shouldSkipRoutineBankSMS(makeSource(
            kind: .messages,
            text: "【招商银行】2月28日前查分期还款资格，抽免息券！"
        )) == false)
        // Non-SMS channels never hit the SMS filter.
        #expect(TrivialGroupNoiseFilter.shouldSkipRoutineBankSMS(makeSource(
            kind: .wxGroup,
            text: "【广发银行】消费人民币13.60元"
        )) == false)
    }

    @Test("PipelineOrchestrator marks trivial wx_group noise done with zero AI calls")
    func orchestratorBypassesAIForTrivialNoise() async throws {
        let container = try DatabaseContainer(inMemory: true)
        let offerRepo = OfferRepository(container: container)
        let sourceRepo = SourceRepository(container: container)
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("noise-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let attachments = try AttachmentStore(libraryRoot: tempDir)
        let mock = CountingTransport()

        let orchestrator = PipelineOrchestrator(
            offerRepository: offerRepo,
            sourceRepository: sourceRepo,
            attachmentStore: attachments,
            transport: mock,
            decisionTransport: mock
        )

        let saved = try sourceRepo.captureSource(makeSource(text: "[表情]"))
        let outcome = try await orchestrator.processSource(saved, priority: .live)
        #expect(outcome.discoveredOfferIds.isEmpty)
        #expect(outcome.factsApplied == 0)
        #expect(mock.calls.withLock { $0 } == 0)

        let reloaded = try sourceRepo.fetchSource(id: saved.id)
        #expect(reloaded?.discoverStatus == .done)
        #expect(reloaded?.factStatus == .done)
    }

    @Test("IssuerRegistry normalizes 最红星期五, 邮政信用卡, and bilingual parenthetical airline names")
    func issuerAliasesAndBilingualAirlines() {
        #expect(IssuerRegistry.canonicalKey(for: "最红星期五") == "bocom")
        #expect(IssuerRegistry.canonicalName(for: "最红星期五") == "交通银行")
        #expect(IssuerRegistry.canonicalKey(for: "邮政信用卡") == "psbc")
        #expect(IssuerRegistry.canonicalName(for: "邮政信用卡") == "中国邮政储蓄银行")
        #expect(IssuerRegistry.canonicalKey(for: "建设银行社保卡福利日") == "ccb")
        #expect(IssuerRegistry.canonicalName(for: "建设银行社保卡福利日") == "中国建设银行")
        #expect(IssuerRegistry.canonicalKey(for: "Cathay Pacific (国泰航空)") == "cathaypacific")
        #expect(IssuerRegistry.canonicalName(for: "Cathay Pacific (国泰航空)") == "国泰航空")
        #expect(IssuerRegistry.canonicalKey(for: "CX (国泰航空)") == "cathaypacific")
    }

    @Test("DiscoverCodec deterministically drops sold-out, WeChat shake-deal, and Xianyu proxy-booking cards while keeping real promos")
    func dropsTerminalSoldOutCards() async throws {
        final class SoldOutMock: AIInferenceTransport {
            func probeHealth() async -> OMLXHealthStatus { .ready(loadedModels: ["test"]) }
            func send(_ request: AIChatRequest) async throws -> AIChatResponse {
                let json = """
                {"offers":[
                  {"issuer":"廊坊特价奶站","title":"奶站零食折扣券","benefit":"50元代金券售价25元（5折），目前已售罄","category":"timed_drop","audience":"all","cadence":null,"deadline":null,"path":"最红星期五活动页面抢购"},
                  {"issuer":"微信支付","title":"微信摇一摇立减优惠","benefit":"可选中国银行立减金6.18元","category":"timed_drop","audience":"all","cadence":null,"deadline":null,"path":"在微信支付摇一摇页面选择优惠领取"},
                  {"issuer":"招商银行","title":"白金卡酒店贵宾价","benefit":"300精选酒店贵宾价+服务费55元/间/晚","category":"direct_discount","audience":"all","cadence":null,"deadline":null,"path":"建议至少提前3天由卖家代订"},
                  {"issuer":"交通银行","title":"最红星期五半价券","benefit":"每周五上午10点抢5折券（本期已抢完）","category":"timed_drop","audience":"all","cadence":"每周五","deadline":null,"path":"买单吧App"}
                ]}
                """
                return AIChatResponse(content: json, finishReason: "stop")
            }
        }
        let cards = try await DiscoverCodec.discover(
            source: makeSource(text: "测试抢购页"),
            transport: SoldOutMock()
        )
        #expect(cards.count == 1)
        #expect(cards[0].issuer == "交通银行")
    }

    @Test("PipelineOrchestrator skips unreadable tiny WeChat thumbnails without invoking VLM")
    func skipsUnreadableWeChatThumbnails() async throws {
        // Build a real 84x180 PNG simulating an un-downloaded WeChat preview thumbnail.
        let cs = CGColorSpaceCreateDeviceRGB()
        let ctx = try #require(CGContext(
            data: nil, width: 84, height: 180, bitsPerComponent: 8, bytesPerRow: 0,
            space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        let cgImage = try #require(ctx.makeImage())
        let out = NSMutableData()
        let dest = try #require(CGImageDestinationCreateWithData(out as CFMutableData, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, cgImage, nil)
        #expect(CGImageDestinationFinalize(dest))
        let thumbData = out as Data
        #expect(VisionPosterAnalyzer.isUnreadableThumbnail(thumbData) == true)

        let container = try DatabaseContainer(inMemory: true)
        let offerRepo = OfferRepository(container: container)
        let sourceRepo = SourceRepository(container: container)
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("thumb-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let attachments = try AttachmentStore(libraryRoot: tempDir)
        let ref = try attachments.store(data: thumbData, ext: "png", role: .poster)
        let mock = CountingTransport()

        let orchestrator = PipelineOrchestrator(
            offerRepository: offerRepo,
            sourceRepository: sourceRepo,
            attachmentStore: attachments,
            transport: mock,
            decisionTransport: mock
        )

        let saved = try sourceRepo.captureSource(makeSource(text: "", assets: [ref.filename]))
        let outcome = try await orchestrator.processSource(saved, priority: .live)
        #expect(outcome.discoveredOfferIds.isEmpty)
        #expect(mock.calls.withLock { $0 } == 0)

        let reloaded = try sourceRepo.fetchSource(id: saved.id)
        #expect(reloaded?.discoverStatus == .done)
        #expect(reloaded?.factStatus == .done)
    }

    @Test("PipelineOrchestrator never runs FactGate or FactRead on wx_group messages")
    func wxGroupNeverRunsFactLane() async throws {
        final class SchemaRecordingMock: AIInferenceTransport, @unchecked Sendable {
            let schemas = OSAllocatedUnfairLock(initialState: [String]())
            func probeHealth() async -> OMLXHealthStatus { .ready(loadedModels: ["test"]) }
            func send(_ request: AIChatRequest) async throws -> AIChatResponse {
                schemas.withLock { $0.append(request.schemaName) }
                return AIChatResponse(content: #"{"offers":[]}"#, finishReason: "stop")
            }
        }

        let container = try DatabaseContainer(inMemory: true)
        let offerRepo = OfferRepository(container: container)
        let sourceRepo = SourceRepository(container: container)
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("wx-nofact-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let attachments = try AttachmentStore(libraryRoot: tempDir)
        let mock = SchemaRecordingMock()

        let orchestrator = PipelineOrchestrator(
            offerRepository: offerRepo,
            sourceRepository: sourceRepo,
            attachmentStore: attachments,
            transport: mock
        )

        let saved = try sourceRepo.captureSource(makeSource(
            kind: .wxGroup,
            text: "群友实测：招商银行12月消费满8000达标，今天刚收到50元立减金到账通知"
        ))
        let outcome = try await orchestrator.processSource(saved, priority: .live)
        #expect(outcome.factsApplied == 0)
        #expect(outcome.pendingFactsQueued == 0)

        let called = mock.schemas.withLock { $0 }
        #expect(called.contains("discover_offers"))
        #expect(!called.contains("fact_gate"))
        #expect(!called.contains("fact_read"))

        let reloaded = try sourceRepo.fetchSource(id: saved.id)
        #expect(reloaded?.discoverStatus == .done)
        #expect(reloaded?.factStatus == .done)
    }

    @Test("fetchPendingSources prioritizes personal SMS and official accounts ahead of high-volume wx_group")
    func fetchPendingPrioritizesSMSOverWeChatGroups() throws {
        let container = try DatabaseContainer(inMemory: true)
        let repo = SourceRepository(container: container)

        _ = try repo.captureSource(SourceRecord(
            id: "wx-newest", kind: .wxGroup, streamKey: "wxdb:g1", upstreamId: "1",
            receivedAt: "2026-12-18T12:00:00Z", rawText: "最新群聊"
        ))
        _ = try repo.captureSource(SourceRecord(
            id: "biz-mid", kind: .wxOfficial, streamKey: "wxdb:b1", upstreamId: "2",
            receivedAt: "2026-12-17T12:00:00Z", rawText: "公众号消息"
        ))
        _ = try repo.captureSource(SourceRecord(
            id: "sms-older", kind: .messages, streamKey: "messages:default", upstreamId: "3",
            receivedAt: "2026-12-10T12:00:00Z", rawText: "历史银行短信"
        ))

        let ordered = try repo.fetchPendingSources(limit: 10).map(\.id)
        #expect(ordered == ["sms-older", "biz-mid", "wx-newest"])
    }

    @Test("fetchSourceContext returns chronological before/after window scoped to same group or SMS sender")
    func fetchSourceContextWindow() throws {
        let container = try DatabaseContainer(inMemory: true)
        let repo = SourceRepository(container: container)

        for i in 1...5 {
            _ = try repo.captureSource(SourceRecord(
                id: "g-\(i)", kind: .wxGroup, streamKey: "wxdb:roomA", upstreamId: "\(i)",
                senderId: "群友\(i)", receivedAt: "2026-12-18T10:0\(i):00Z", rawText: "消息\(i)"
            ))
        }
        _ = try repo.captureSource(SourceRecord(
            id: "other-room", kind: .wxGroup, streamKey: "wxdb:roomB", upstreamId: "99",
            senderId: "别群", receivedAt: "2026-12-18T10:03:30Z", rawText: "别群消息"
        ))

        let window = try #require(try repo.fetchSourceContext(sourceId: "g-3", beforeCount: 1, afterCount: 1))
        #expect(window.target.id == "g-3")
        #expect(window.messages.map(\.id) == ["g-2", "g-3", "g-4"])
        #expect(window.hasEarlier == true)
        #expect(window.hasLater == true)
    }

    @Test("DiscoverCodec deterministic guards fix 4B audience/issuer/category hallucinations and honor official bank URLs (4A/5A)")
    func discoverCodecDeterministicGuards4A5A() {
        // 1. Hallucinated wrong bank issuer ("中国建设银行" on unambiguous "中行APP" text) + hallucinated new_customer -> invited
        let bocText = "中行APP--生活--惠聚安徽--信用卡优惠--感恩回馈，特邀专享--安徽专属--领盒马礼品卡30"
        let bocFixed = DiscoverCodec.normalizeAndFilterCard(
            DiscoverCard(
                issuer: "中国建设银行",
                title: "中行APP领盒马礼品卡30元",
                benefit: "领盒马礼品卡30元",
                category: .directDiscount,
                audience: .newCustomer
            ),
            receivedAt: "2026-12-20T11:35:00Z",
            sourceText: bocText,
            hasPosterImages: false
        )
        #expect(bocFixed?.issuer == "中国银行")
        #expect(bocFixed?.audience == .invited)

        // 2. Hallucinated card_apply + new_customer on plain deposit transfer promo -> task_campaign + all
        let cmbText = "广州招行去20大毛 符合的先报名，转8000放24小时就可以领20🧧 https://actship-activityui.paas.cmbchina.com/Main?activityId=1"
        let cmbFixed = DiscoverCodec.normalizeAndFilterCard(
            DiscoverCard(
                issuer: "招商银行",
                title: "招行信用卡新户转存领红包",
                benefit: "转8000元放24小时领20元红包",
                category: .cardApply,
                audience: .newCustomer
            ),
            receivedAt: "2026-12-26T07:02:00Z",
            sourceText: cmbText,
            hasPosterImages: false
        )
        #expect(cmbFixed?.category == .taskCampaign)
        #expect(cmbFixed?.audience == .all)

        // 3. Official bank campaign URL exempts bare discount summary from checkout-fragment rejection
        let ccbURLText = "https://syx6.dmsp.ccb.com/ccbact/m3958/DP21142612161547GG5A-act.html#/ 建行信用卡14元立减金"
        #expect(IssuerRegistry.extractOfficialURLIssuers(from: ccbURLText).map(\.key) == ["ccb"])
        let ccbKept = DiscoverCodec.normalizeAndFilterCard(
            DiscoverCard(
                issuer: "中国建设银行",
                title: "建行信用卡14元立减金",
                benefit: "建行信用卡立减14元",
                category: .directDiscount,
                audience: .all
            ),
            receivedAt: "2026-12-24T01:34:00Z",
            sourceText: ccbURLText,
            hasPosterImages: false
        )
        #expect(ccbKept != nil)

        // 4. Merchant acquiring fee spam rejected
        #expect(DiscoverCodec.normalizeAndFilterCard(
            DiscoverCard(
                issuer: "长沙银行",
                title: "长沙银行收单手续费减免活动",
                benefit: "商户收单绑定长沙银行对私账户，扫码交易手续费减免",
                category: .taskCampaign,
                audience: .unknown
            ),
            receivedAt: "2026-12-21T06:44:00Z"
        ) == nil)

        // 5. Undecodable raw HEVC bytes rejected by VisionPosterAnalyzer.isDecodableImage
        let rawHEVC = Data([0x00, 0x00, 0x00, 0x01, 0x40, 0x01, 0x0C, 0x01])
        #expect(VisionPosterAnalyzer.isDecodableImage(rawHEVC) == false)
    }
}
