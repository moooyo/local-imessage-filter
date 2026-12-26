import DealRadarAI
import DealRadarCore
@testable import DealRadarMacEngine
import Foundation
import Testing

@Suite("Checkout Screenshot Guard — Blocks Checkout UI While Preserving First-Bind Posters")
struct CheckoutScreenshotFilterTests {

    @Test("Identifies genuine payment checkout / card-selection screens accurately")
    func blocksCheckoutScreens() {
        let douyinCheckout = """
        ¥3000
        选择支付方式
        抖音支付
        最近使用过
        农业银行储蓄卡 （1671）
        +
        使用银行卡支付
        最高减5元
        浙江农商联合银行储蓄卡
        银联62卡首绑立减5元
        """
        #expect(VisionPosterAnalyzer.isCheckoutScreenText(douyinCheckout))

        let douyinRepayCheckout = """
        信用卡还款-浦发银行 ¥3001.00
        抖音支付随机立减最高10元
        付款方式 浦发银行储蓄卡 （9072）
        """
        #expect(VisionPosterAnalyzer.isCheckoutScreenText(douyinRepayCheckout))

        let yijieStackedCheckout = """
        易捷加油 中国石化深圳石油分公司（线上充值）
        ¥81.66 原价 ￥300.00
        优惠合计 共3个优惠，优惠218.34元
        付款方式 建设银行信用卡
        """
        #expect(VisionPosterAnalyzer.isCheckoutScreenText(yijieStackedCheckout))

        let jdInstallmentCheckout = """
        合计： ¥1494.00 京东支付 国家贴息
        农业银行信用卡（5079） 6期免息+分期立减6.39元
        浦发银行信用卡（0072） 免息+减10.89元
        """
        #expect(VisionPosterAnalyzer.isCheckoutScreenText(jdInstallmentCheckout))

        let cncbiCheckout = """
        金额 ¥4180.00 密码支付 订单信息
        满2随机立减每日1次，每月最多15次
        付款方式 信銀國際信用卡［7413］ 确认付款
        """
        #expect(VisionPosterAnalyzer.isCheckoutScreenText(cncbiCheckout))

        let douyinRepaySuccessReceipt = """
        支付成功 ¥99.16 银行处理中 还款已到账 立减优惠 -¥0.84 还款金额 ¥100.00
        支付方式 农业银行储蓄卡（1472） 办卡得160元券 卡片免年费 光大银行信用卡新客户可享
        """
        #expect(VisionPosterAnalyzer.isCheckoutScreenText(douyinRepaySuccessReceipt))

        let alipayHKReceipt = """
        支付成功 HKD 53.59 HKD 103.59（CNY 87.22）
        AlipayHK Overseas Payment Discounts -HKD 50.00
        付款方式 UNIONPAY CARD 6770
        """
        #expect(VisionPosterAnalyzer.isCheckoutScreenText(alipayHKReceipt))

        let unionPaySuccessReceipt = """
        支付成功 延长壳牌石油加油站 ¥1,950.00 原价 ¥2,000.00
        优惠 农行云闪付收银台立减-¥50.00 付款方式 农业银行银联信用卡［6172］
        """
        #expect(VisionPosterAnalyzer.isCheckoutScreenText(unionPaySuccessReceipt))

        let jdOrderReceipt = """
        ¥52.50 收款方 廊坊市津美生活 付款方式 兴业银行（3197）
        订单编号 123456 订单金额 ¥52.50 交易时间 2026-11-08 22:42
        """
        #expect(VisionPosterAnalyzer.isCheckoutScreenText(jdOrderReceipt))

        let icbcCashbackWalletList = """
        刷卡金 刷卡金使用指南 这样消费后刷卡金即可到账
        便民38元刷卡金 38.00元 定向商户 满200.00元可用 有效期: 2026.12.16 - 2026.12.23
        电影18元刷卡金 18.00元 定向商户 满90.00元可用
        """
        #expect(VisionPosterAnalyzer.isCheckoutScreenText(icbcCashbackWalletList))

        let bocPersonalBenefitsList = """
        我的专属权益 历史权益 全部 立减金 待使用 即将过期
        您有5份权益尚未使用，快去使用吧~
        """
        #expect(VisionPosterAnalyzer.isCheckoutScreenText(bocPersonalBenefitsList))

        let alipaySavingsSummary = """
        支付宝立减金 我的权益> 2388.15元 银行卡支付累计已省 省钱明细 本月已省155.67元
        """
        #expect(VisionPosterAnalyzer.isCheckoutScreenText(alipaySavingsSummary))

        let wechatPostPaySavings = """
        微信支付 多次优惠已使用，本次节省¥0.70 本次可领取1个优惠
        ¥6.66立减金满¥1000可用 交通银行信用卡 选这个
        """
        #expect(VisionPosterAnalyzer.isCheckoutScreenText(wechatPostPaySavings))

        let kfcConfirmOrder = """
        确认订单 价格明细 商品小计 ¥52.9 【广发银行】肯德基47.5元购50 -¥50
        卡券优惠 已使用1张> 共优惠 ¥50.6 合计¥2.9
        """
        #expect(VisionPosterAnalyzer.isCheckoutScreenText(kfcConfirmOrder))

        let wechatVoucherWalletList = """
        14:59 优惠券 建设银行信用卡 ¥25 银行立减金 满¥25.01可用 有效期至2026/12/30 23:59
        建设银行信用卡 ¥6 银行立减金 满¥20可用 有效期至2027/01/06 23:59
        交通银行 3笔 剩余可用 多笔立减优惠 共3笔，满指定金额可用 有效期至2026/12/27 23:59
        中信银行 ¥3.5 满¥1000可用 使用 使用 使用 使用
        """
        #expect(VisionPosterAnalyzer.isCheckoutScreenText(wechatVoucherWalletList))

        let cmbOwnedVoucherDetail = """
        劵详情 3元携程支付返现券（满3.1元可用，储蓄卡专享）
        有效日期 2026-12-16 至 2026-12-31 使用说明 仅限携程（程支付）绑定招行储蓄卡支付使用
        立即使用 【使用细则】 登录招商银行APP-我的卡券栏目查询
        """
        #expect(VisionPosterAnalyzer.isCheckoutScreenText(cmbOwnedVoucherDetail))

        let ctripPersonalWalletHome = """
        升级为程支付账户 0.00 返现（元） 0.00 现金金额（元） 0.00 礼品卡（元）
        银行卡（张）4 拿去花 9,500.00 可用额度（元） 先享后付
        银行卡优惠 农业银行信用卡 最高减99元 中国银行信用卡 最高减60元
        """
        #expect(VisionPosterAnalyzer.isCheckoutScreenText(ctripPersonalWalletHome))

        // Bare "最高减99元" teaser without threshold/scene/path is also dropped by DiscoverCodec.
        #expect(DiscoverCodec.normalizeAndFilterCard(DiscoverCard(
            issuer: "中国农业银行",
            title: "农行信用卡最高减99元",
            benefit: "最高减99元",
            category: .directDiscount,
            audience: .all
        )) == nil)
    }

    @Test("Preserves legitimate first-bind campaign posters, official coupon pages, and roundup guides")
    func preservesLegitimateFirstBindAndCampaignPosters() {
        let claimableCouponDetail = """
        中国农业银行 刷卡达标享好礼 优惠券详情
        刷卡达标享好礼-消费1万返50元刷卡金（12月） 免费领取
        活动内容 名额限1.5万份，先领先得，领完即止。
        """
        #expect(!VisionPosterAnalyzer.isCheckoutScreenText(claimableCouponDetail))

        let firstBindPoster = """
        中国农业银行储蓄卡首绑抖音支付立减5元
        活动时间：2026年12月1日-12月31日
        参与方式：首次绑定农行62开头储蓄卡至抖音支付，消费满5.01元立减5元
        每人限享1次，名额有限先到先得
        """
        #expect(!VisionPosterAnalyzer.isCheckoutScreenText(firstBindPoster))

        let shortFirstBindPoster = """
        银联62卡首绑微信支付立减5元
        农行借记卡新绑卡专享
        """
        #expect(!VisionPosterAnalyzer.isCheckoutScreenText(shortFirstBindPoster))

        let officialUnionPayCoupon = """
        农业银行 农行云闪付收银台立减 满2000元减50元
        适用于：全场景 今日剩余51% 出示付款码
        使用方式 云闪付APP付款码支付 使用须知 票券有效期 适用银行卡 使用限制
        """
        #expect(!VisionPosterAnalyzer.isCheckoutScreenText(officialUnionPayCoupon))

        let pinganCouponDetail = """
        抖音支付满300元立减15元 有效日期 2026-12-18 至 2026-12-20
        使用说明 1、【使用方式】：使用抖音支付选择平安银行信用卡，实际使用范围以收银台展示为准
        """
        #expect(!VisionPosterAnalyzer.isCheckoutScreenText(pinganCouponDetail))

        let roundupGuide = """
        12月信用卡还款薅羊毛全清单 一图速览（先看这张）
        邮储借记卡x支付宝 满1500减5 兴业信用卡 需收银台显示
        """
        #expect(!VisionPosterAnalyzer.isCheckoutScreenText(roundupGuide))

        let jdPromoWithEndDate = """
        京东金融 信用卡还款 浦发银行（0072）
        还款优惠 满2500减0.75元 2026.12.31结束 满3500减1.05元 2026.12.31结束
        """
        #expect(!VisionPosterAnalyzer.isCheckoutScreenText(jdPromoWithEndDate))

        // Legitimate ICBC spend-campaign page that happens to show a "我的刷卡金" card section
        let icbcSpendCampaignPage = """
        ICBC 工银信用卡 消费达标礼 最高领40元刷卡金
        我的刷卡金 暂未达标 5元刷卡金 消费累计满10000元可领
        消费统计时间: 2026年12月1日00:00:00-2026年12月
        """
        #expect(!VisionPosterAnalyzer.isCheckoutScreenText(icbcSpendCampaignPage))

        // Verify DiscoverCodec itself still preserves genuine first-bind offers
        let genuineFirstBind = DiscoverCard(
            issuer: "中国农业银行",
            title: "农行储蓄卡首绑抖音支付立减5元",
            benefit: "首绑立减5元",
            category: .directDiscount,
            audience: .newCustomer,
            cadence: "每人限1次",
            deadline: "2026-12-31",
            path: "抖音支付绑定农行储蓄卡支付"
        )
        #expect(DiscoverCodec.normalizeAndFilterCard(genuineFirstBind, receivedAt: "2026-12-20T00:00:00Z") != nil)
    }

    @Test("LibraryMaintenanceService soft-deletes untouched offers backed exclusively by checkout-screen sources")
    func maintenanceSoftDeletesPureCheckoutOffersOnly() throws {
        let container = try DatabaseContainer(inMemory: true)
        let sourceRepo = SourceRepository(container: container)
        let offerRepo = OfferRepository(container: container)
        let now = "2026-12-20T02:00:00Z"

        let checkoutSource = SourceRecord(
            id: "src-checkout-1",
            kind: .wxGroup,
            streamKey: "wxdb:room:1",
            senderId: "群友A",
            receivedAt: now,
            rawText: "¥3000 选择支付方式 抖音支付 最近使用过 农业银行储蓄卡 （1671） 银联62卡首绑立减5元"
        )
        let genuineSource = SourceRecord(
            id: "src-genuine-1",
            kind: .wxGroup,
            streamKey: "wxdb:room:1",
            senderId: "群友B",
            receivedAt: now,
            rawText: "农行储蓄卡首绑微信支付立减5元，活动时间：12月1日-12月31日，每人限1次"
        )
        _ = try sourceRepo.captureSource(checkoutSource, now: now)
        _ = try sourceRepo.captureSource(genuineSource, now: now)

        let checkoutOffer = OfferRecord(
            id: "offer-checkout",
            issuer: "中国农业银行",
            title: "农行储蓄卡首绑立减5元",
            benefit: "首绑立减5元",
            category: .directDiscount,
            audience: .newCustomer,
            path: "选择农行储蓄卡支付",
            sourceIds: [checkoutSource.id],
            publishedAt: now,
            createdAt: now
        )
        let genuineOffer = OfferRecord(
            id: "offer-genuine",
            issuer: "中国农业银行",
            title: "农行储蓄卡首绑微信支付立减5元",
            benefit: "首绑立减5元",
            category: .directDiscount,
            audience: .newCustomer,
            cadence: "每人限1次",
            deadline: "2026-12-31",
            path: "微信支付绑定农行储蓄卡",
            sourceIds: [genuineSource.id],
            publishedAt: now,
            createdAt: now
        )
        _ = try offerRepo.insertOffer(checkoutOffer)
        _ = try offerRepo.insertOffer(genuineOffer)

        let report = try LibraryMaintenanceService.cleanupExistingLibrary(container: container, now: now)
        #expect(report.softDeletedNoiseOffers == 1)
        let survivors = try offerRepo.fetchActiveOffers()
        #expect(survivors.map(\.id) == ["offer-genuine"])
    }
}
