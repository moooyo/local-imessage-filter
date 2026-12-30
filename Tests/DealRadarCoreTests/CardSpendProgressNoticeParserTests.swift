import Foundation
import Testing
@testable import DealRadarCore

@Suite("Zero-AI bank spend/refund notice parsing and auto progress sync (1A/2A/3A/4A)")
struct CardSpendProgressNoticeParserTests {
    private func makeSource(
        id: String,
        kind: SourceKind,
        sender: String,
        receivedAt: String,
        text: String
    ) -> SourceRecord {
        SourceRecord(
            id: id,
            kind: kind,
            streamKey: kind == .messages ? "messages:default" : "wxdb:official",
            upstreamId: id,
            senderId: sender,
            receivedAt: receivedAt,
            rawText: text
        )
    }

    @Test("Parses real spend and refund templates across major banks")
    func testParseMajorBankSpendAndRefundNotices() throws {
        // 1. CIB official account spend (7031, ¥5,995.00)
        let cibOfficial = makeSource(
            id: "s-cib-off",
            kind: .wxOfficial,
            sender: "兴业银行信用卡",
            receivedAt: "2026-12-26T12:56:26.000Z",
            text: """
            [链接] 交易提醒 — 交易时间：12月26日20点56分24秒成功交易
            交易类型：消费(尾号7031信用卡)
            交易金额：5995.00人民币
            可用额度：12846.20元
            交易说明：财付通快捷--悦刻攀岩
            https://wm.cib.com.cn/foo
            """
        )
        let pCib = try #require(CardSpendProgressNoticeParser.parse(cibOfficial))
        #expect(pCib.last4 == "7031")
        #expect(pCib.issuerKey == "cib")
        #expect(pCib.direction == .spend)
        #expect(pCib.amountMinorUnits == 599_500)
        #expect(pCib.currency == .cny)
        #expect(pCib.occurredDay == CivilDate(year: 2026, month: 12, day: 26))
        #expect(pCib.merchantLabel == "财付通快捷--悦刻攀岩")
        #expect(pCib.hasExactTimeOfDay)

        // 2. CIB SMS spend
        let cibSMS = makeSource(
            id: "s-cib-sms",
            kind: .messages,
            sender: "95561",
            receivedAt: "2026-12-05T13:36:34.249Z",
            text: "【兴业银行】您信用卡6504北京时间05日21:36消费5500.00人民币。点击t.cib.com.cn/aqieAj 申请分期还"
        )
        let pCibSMS = try #require(CardSpendProgressNoticeParser.parse(cibSMS))
        #expect(pCibSMS.last4 == "6504")
        #expect(pCibSMS.amountMinorUnits == 550_000)
        #expect(pCibSMS.currency == .cny)
        #expect(pCibSMS.direction == .spend)

        // 3. CGB official spend & refund
        let cgbSpend = makeSource(
            id: "s-cgb-spend",
            kind: .wxOfficial,
            sender: "广发信用卡",
            receivedAt: "2026-12-24T01:46:48.000Z",
            text: "[链接] 交易成功提醒 — 交易时间：尾号7641广发卡12月24日09:46\n交易类型：消费\n交易金额：人民币16.70元\n交易商户：美团支付-美团北京三快在线科技有限公司\n可用额度：人民币12014.24元。首签还款宝享20元还款券"
        )
        let pCgbSpend = try #require(CardSpendProgressNoticeParser.parse(cgbSpend))
        #expect(pCgbSpend.last4 == "7641")
        #expect(pCgbSpend.issuerKey == "cgb")
        #expect(pCgbSpend.amountMinorUnits == 1_670)
        #expect(pCgbSpend.direction == .spend)

        let cgbRefund = makeSource(
            id: "s-cgb-refund",
            kind: .wxOfficial,
            sender: "广发信用卡",
            receivedAt: "2026-12-04T21:33:13.000Z",
            text: "[链接] 交易结果提醒 — 交易金额：人民币10.00元\n交易时间：尾号7641卡12月05日05:33\n交易类型：退款。广发银行股份有限公司"
        )
        let pCgbRefund = try #require(CardSpendProgressNoticeParser.parse(cgbRefund))
        #expect(pCgbRefund.last4 == "7641")
        #expect(pCgbRefund.direction == .refund)
        #expect(pCgbRefund.signedAmountMinorUnits == -1_000)

        let cgbUsdRev = makeSource(
            id: "s-cgb-usd",
            kind: .messages,
            sender: "106980095508",
            receivedAt: "2026-11-18T21:24:35.677Z",
            text: "【广发银行】您尾号3573信用卡18日08:01消费撤销美元1.00元。点 n.95508.com/Z5 关注官微轻松用卡"
        )
        let pCgbUsd = try #require(CardSpendProgressNoticeParser.parse(cgbUsdRev))
        #expect(pCgbUsd.last4 == "3573")
        #expect(pCgbUsd.direction == .refund)
        #expect(pCgbUsd.currency == .usd)
        #expect(pCgbUsd.signedAmountMinorUnits == -100)

        // 4. ABC SMS CNY spend, USD spend, and refund
        let abcCNY = makeSource(
            id: "s-abc-cny",
            kind: .messages,
            sender: "+861069095599",
            receivedAt: "2026-12-22T13:12:31.120Z",
            text: "【中国农业银行】您尾号8773信用卡12月22日21:12消费8346.00元，现人民币可用余额为8899.48元。"
        )
        let pAbcCNY = try #require(CardSpendProgressNoticeParser.parse(abcCNY))
        #expect(pAbcCNY.last4 == "8773")
        #expect(pAbcCNY.amountMinorUnits == 834_600)
        #expect(pAbcCNY.currency == .cny)

        let abcUSD = makeSource(
            id: "s-abc-usd",
            kind: .messages,
            sender: "+861069095599",
            receivedAt: "2026-12-26T12:27:26.463Z",
            text: "【中国农业银行】您8773的信用卡12月26日20:27消费200.00美元，可用余额1600.72美元，如有外币欠款以入账为准。"
        )
        let pAbcUSD = try #require(CardSpendProgressNoticeParser.parse(abcUSD))
        #expect(pAbcUSD.last4 == "8773")
        #expect(pAbcUSD.currency == .usd)
        #expect(pAbcUSD.amountMinorUnits == 20_000)

        let abcRefund = makeSource(
            id: "s-abc-ref",
            kind: .messages,
            sender: "+861069095599",
            receivedAt: "2026-10-31T16:10:29.016Z",
            text: "【中国农业银行】您6688的信用卡11月1日0:10退货698.99元，可用余额11968.82元，如有外币欠款以入账为准。"
        )
        let pAbcRef = try #require(CardSpendProgressNoticeParser.parse(abcRefund))
        #expect(pAbcRef.last4 == "6688")
        #expect(pAbcRef.direction == .refund)
        #expect(pAbcRef.signedAmountMinorUnits == -69_899)
        #expect(pAbcRef.occurredDay == CivilDate(year: 2026, month: 11, day: 1))

        // 5. CITIC, ICBC, CCB, HSBC formats
        let citicSMS = makeSource(
            id: "s-citic",
            kind: .messages,
            sender: "106980095558",
            receivedAt: "2026-12-22T13:06:46.010Z",
            text: "【中信银行信用卡】3446卡片26年12月22日21:06财付通消费人民币89.00元。详询>> zxcard.cn/5C2Bf"
        )
        let pCitic = try #require(CardSpendProgressNoticeParser.parse(citicSMS))
        #expect(pCitic.last4 == "3446")
        #expect(pCitic.amountMinorUnits == 8_900)
        #expect(pCitic.merchantLabel == "财付通")

        let icbcSMS = makeSource(
            id: "s-icbc",
            kind: .messages,
            sender: "95588",
            receivedAt: "2026-11-21T04:38:52.504Z",
            text: "您尾号2861信用卡11月21日12:38支出(消费财付通-砂之船苏州奥莱)462元。【工商银行】"
        )
        let pIcbc = try #require(CardSpendProgressNoticeParser.parse(icbcSMS))
        #expect(pIcbc.last4 == "2861")
        #expect(pIcbc.amountMinorUnits == 46_200)
        #expect(pIcbc.merchantLabel == "财付通-砂之船苏州奥莱")

        let ccbRefundSMS = makeSource(
            id: "s-ccb-ref-sms",
            kind: .messages,
            sender: "106980095533",
            receivedAt: "2026-12-10T09:21:01.819Z",
            text: "【建设银行】您尾号9043的龙卡信用卡12月10日在抖音支付-同程消费退货/退税849.99元，当前可用额度71387.06元。"
        )
        let pCcbRefSMS = try #require(CardSpendProgressNoticeParser.parse(ccbRefundSMS))
        #expect(pCcbRefSMS.last4 == "9043")
        #expect(pCcbRefSMS.direction == .refund)
        #expect(pCcbRefSMS.signedAmountMinorUnits == -84_999)
        #expect(!pCcbRefSMS.hasExactTimeOfDay)

        let ccbRefundOff = makeSource(
            id: "s-ccb-ref-off",
            kind: .wxOfficial,
            sender: "中国建设银行",
            receivedAt: "2026-12-12T00:52:06.000Z",
            text: "[链接] 实时交易提醒 — 交易时间：2026年12月10日17时20分\n交易类型：尾号9043信用卡消费退款/退税\n交易金额：849.99（人民币）"
        )
        let pCcbRefOff = try #require(CardSpendProgressNoticeParser.parse(ccbRefundOff))
        #expect(pCcbRefOff.last4 == "9043")
        #expect(pCcbRefOff.direction == .refund)
        #expect(pCcbRefOff.signedAmountMinorUnits == -84_999)
        #expect(pCcbRefOff.occurredDay == CivilDate(year: 2026, month: 12, day: 10))
        #expect(pCcbRefOff.hasExactTimeOfDay)

        let hsbc1 = makeSource(
            id: "s-hsbc-1",
            kind: .messages,
            sender: "10691390722164071",
            receivedAt: "2026-09-13T05:50:14.396Z",
            text: "【汇丰】滙豐：9月13日信用卡結尾7583有CNY1,541.00交易(CTRIP)。如懷疑電(852) 2233 3000"
        )
        let pHsbc1 = try #require(CardSpendProgressNoticeParser.parse(hsbc1))
        #expect(pHsbc1.last4 == "7583")
        #expect(pHsbc1.issuerKey == "hsbc")
        #expect(pHsbc1.amountMinorUnits == 154_100)
        #expect(pHsbc1.currency == .cny)

        let hsbc2 = makeSource(
            id: "s-hsbc-2",
            kind: .messages,
            sender: "106904575603431",
            receivedAt: "2026-05-13T10:50:00.773Z",
            text: "【滙豐】滙豐：我們收到您信用卡結尾號碼 7583 的一項卡付款交易:CNY100.0於2026年05月13號18:49:13HKT UNIONPAY MERCHANT。如懷疑電+852 22882519。"
        )
        let pHsbc2 = try #require(CardSpendProgressNoticeParser.parse(hsbc2))
        #expect(pHsbc2.last4 == "7583")
        #expect(pHsbc2.amountMinorUnits == 10_000)
        #expect(pHsbc2.currency == .cny)
    }

    @Test("Rejects non-spend messages: articles, bills, repayments, cash credits, transfers, merchant orders")
    func testRejectsNoiseAndNonSpendNotices() {
        let nonSpendCases: [SourceRecord] = [
            makeSource(id: "n1", kind: .wxOfficial, sender: "兴业银行信用卡", receivedAt: "2026-12-25T10:00:00Z",
                       text: "[链接] 车主出行推荐\nhttps://mp.weixin.qq.com/s?__biz=abc"),
            makeSource(id: "n2", kind: .messages, sender: "95561", receivedAt: "2026-12-24T07:46:33Z",
                       text: "【兴业银行】您信用卡7031本期账单人民币663.60元，到期还款日01月12日，已还清请忽略。"),
            makeSource(id: "n3", kind: .messages, sender: "+861069095599", receivedAt: "2026-12-23T08:59:58Z",
                       text: "【中国农业银行】您6688的信用卡12月23日16:59刷卡金转入50.00元，可用余额15615.00元。"),
            makeSource(id: "n4", kind: .messages, sender: "95555", receivedAt: "2026-12-26T02:00:14Z",
                       text: "【招商银行】您尾号0108的账户于2026年12月26日00:50:05发起朝朝宝自动转入，交易金额：人民币7500元。"),
            makeSource(id: "n5", kind: .messages, sender: "10688160156550", receivedAt: "2026-11-08T14:36:17Z",
                       text: "【小象超市】已为您尾号3879的订单办理0.07元退款，无需退货，退款原路返还。"),
            makeSource(id: "n6", kind: .messages, sender: "1068776710878825", receivedAt: "2026-12-10T09:21:41Z",
                       text: "【抖音】您购买的[同程旅行]999元新加坡直飞经济舱单…已退款到账。"),
            makeSource(id: "n7", kind: .messages, sender: "10655020695558", receivedAt: "2026-12-03T04:09:38Z",
                       text: "【中信银行信用卡】限时优惠！您近期消费可办理账单分期，分期利息最低4.0折。拒收请回复R"),
            makeSource(id: "n8", kind: .messages, sender: "+861069095599", receivedAt: "2026-12-22T13:11:48Z",
                       text: "【中国农业银行】您尾号5781的信用卡12月22日21:11存款11885.20元,入账后可用余额17237.78元，12月账单已还清。"),
            makeSource(id: "n9", kind: .messages, sender: "+861069095599", receivedAt: "2026-12-26T12:27:26Z",
                       text: "【中国农业银行】您8773的信用卡12月26日20:27消费100.00欧元，可用余额1600.00欧元。"),
        ]
        for src in nonSpendCases {
            #expect(CardSpendProgressNoticeParser.parse(src) == nil, "Should reject \(src.id)")
        }
    }

    @Test("CIB 7031 end-to-end: baseline + ¥5,995 auto spend reaches ¥6,058.60, syncs 3 rolling points, handles refund rollback and opt-out")
    func testCIB7031AutoProgressAndRollingPointsSync() throws {
        let container = try DatabaseContainer(inMemory: true)
        let offerRepo = OfferRepository(container: container)
        let walletRepo = WalletRepository(container: container)
        let sourceRepo = SourceRepository(container: container)

        let card = HoldingRecord(
            id: "card-cib-7031",
            kind: .card,
            institution: "兴业银行",
            name: "兴青年白金信用卡",
            network: .mastercard,
            tier: .platinum,
            cardType: .credit,
            last4: "7031"
        )
        _ = try walletRepo.saveHolding(card)

        let offer = OfferRecord(
            id: "offer-cib-7031",
            issuer: "兴业银行",
            title: "兴业兴青年E人版(7031) · 每月兴选生活礼",
            benefit: "线上/境外每满¥2,000得1点 · 月满¥6,000拿满3点",
            category: .taskCampaign,
            planningRules: OfferPlanningRules(
                enrollmentMode: EnrollmentMode.none,
                enrollmentCycle: .monthly,
                tiers: [
                    SpendTier(threshold: ScaledQuantity(minorUnits: 200_000, unit: .cny), reward: "1点", highestOnly: true, rewardQuantity: ScaledQuantity(minorUnits: 100, unit: .points)),
                    SpendTier(threshold: ScaledQuantity(minorUnits: 400_000, unit: .cny), reward: "2点", highestOnly: true, rewardQuantity: ScaledQuantity(minorUnits: 200, unit: .points)),
                    SpendTier(threshold: ScaledQuantity(minorUnits: 600_000, unit: .cny), reward: "3点", highestOnly: true, rewardQuantity: ScaledQuantity(minorUnits: 300, unit: .points)),
                ]
            ),
            trackingState: .explicitTracked,
            publishedAt: "2026-12-20T14:00:00Z",
            createdAt: "2026-12-20T14:00:00Z"
        )
        _ = try offerRepo.insertOffer(offer)

        var part = try walletRepo.enableTrackingAndReminders(
            offerId: offer.id,
            periodKey: "2026-12",
            subjectHoldingId: card.id,
            reminderLevel: .off,
            now: "2026-12-20T14:20:00Z"
        )
        part = try walletRepo.recordManualProgress(
            ProgressSnapshot(
                originKey: "prog-202612-cib",
                label: "12月兴选生活礼累计达标消费",
                value: ScaledQuantity(minorUnits: 6_360, unit: .cny),
                progressKind: .total,
                cutoffDate: CivilDate(year: 2026, month: 12, day: 20),
                origin: .manualMac,
                createdAt: "2026-12-20T18:00:00Z"
            ),
            basedOn: part,
            now: "2026-12-20T18:00:00Z"
        )

        var pool = EntitlementRecord(
            id: "ent-cib-points",
            family: .allowancePool,
            issuer: "兴业银行",
            title: "兴选生活礼",
            valueDisplay: "每满2000得1点",
            linkedHoldingIds: [card.id],
            linkedOfferId: offer.id,
            state: .available
        )
        pool.rewardMetadata = RewardMetadata(
            allowanceEligibility: .limitedToLinkedHoldings,
            rollingExpiryRule: RollingExpiryRule(
                grantSchedule: .nextMonthOnDay(3),
                expirySchedule: .daysAfterGrant(60),
                unit: .points
            )
        )
        _ = try walletRepo.grantEntitlements([pool])

        let dec16 = makeSource(
            id: "src-cib-dec16",
            kind: .wxOfficial,
            sender: "兴业银行信用卡",
            receivedAt: "2026-12-16T15:23:21.000Z",
            text: "[链接] 交易提醒 — 交易时间：12月16日23点23分19秒成功交易\n交易类型：消费(尾号7031信用卡)\n交易金额：63.60人民币\n可用额度：19499.57元\n交易说明：财付通快捷--美团平台商户"
        )
        let dec26 = makeSource(
            id: "src-cib-dec26",
            kind: .wxOfficial,
            sender: "兴业银行信用卡",
            receivedAt: "2026-12-26T12:56:26.000Z",
            text: "[链接] 交易提醒 — 交易时间：12月26日20点56分24秒成功交易\n交易类型：消费(尾号7031信用卡)\n交易金额：5995.00人民币\n可用额度：12846.20元\n交易说明：财付通快捷--悦刻攀岩"
        )
        _ = try sourceRepo.captureSource(dec16)
        _ = try sourceRepo.captureSource(dec26)

        let refDay = CivilDate(year: 2026, month: 12, day: 26)
        let synced = try CardSpendProgressNoticeParser.rescanStoredBankNotices(
            sourceRepository: sourceRepo,
            walletRepository: walletRepo,
            referenceDate: refDay,
            now: "2026-12-26T13:00:00Z"
        )
        #expect(synced.count == 1)
        #expect(synced[0].updatedRollingEntitlementIds == ["ent-cib-points"])

        let updatedPart = try #require(try walletRepo.fetchParticipations(offerId: offer.id).first { $0.id == part.id })
        let summary = BalanceCalculator.progressSummary(from: updatedPart.logs)
        // Dec 16 ¥63.60 is superseded by Dec 20 manual total ¥63.60; Dec 26 ¥5,995.00 adds once -> ¥6,058.60.
        #expect(summary.effectiveTotal?.minorUnits == 605_860)
        #expect(summary.headline?.value?.minorUnits == 605_860)
        #expect(summary.includesAutoSpendEstimate)

        // January 3 is day one of the 60-day batch.
        let updatedPool = try #require(try walletRepo.fetchEntitlement(id: pool.id))
        let batch = try #require(updatedPool.buckets.first { $0.batchID == "spend:offer-cib-7031:2026-12:card-cib-7031" })
        #expect(batch.quantity.minorUnits == 300)
        #expect(batch.availableFrom == CivilDate(year: 2027, month: 1, day: 3))
        #expect(batch.expiresAt == CivilDate(year: 2027, month: 3, day: 3))

        // Idempotent rescan adds nothing twice.
        let rescanAgain = try CardSpendProgressNoticeParser.rescanStoredBankNotices(
            sourceRepository: sourceRepo,
            walletRepository: walletRepo,
            referenceDate: refDay,
            now: "2026-12-26T13:05:00Z"
        )
        #expect(rescanAgain.isEmpty)

        // Refund of ¥1,000 reduces total to ¥5,058.60 and rolls points batch down from 3 pts -> 2 pts.
        let refund = makeSource(
            id: "src-cib-refund",
            kind: .wxOfficial,
            sender: "兴业银行信用卡",
            receivedAt: "2026-12-27T04:00:00.000Z",
            text: "[链接] 交易提醒 — 交易时间：12月27日12点00分00秒\n交易类型：消费退款(尾号7031信用卡)\n交易金额：1000.00人民币"
        )
        _ = try CardSpendProgressNoticeParser.syncParticipations(
            from: [refund],
            walletRepository: walletRepo,
            referenceDate: CivilDate(year: 2026, month: 12, day: 27),
            now: "2026-12-27T04:01:00Z"
        )
        let afterRefund = try #require(try walletRepo.fetchParticipations(offerId: offer.id).first { $0.id == part.id })
        #expect(BalanceCalculator.progressSummary(from: afterRefund.logs).effectiveTotal?.minorUnits == 505_860)
        let poolAfterRefund = try #require(try walletRepo.fetchEntitlement(id: pool.id))
        #expect(poolAfterRefund.buckets.first { $0.batchID == "spend:offer-cib-7031:2026-12:card-cib-7031" }?.quantity.minorUnits == 200)

        // Clearing auto-spend on per-task opt-out restores manual ¥63.60 baseline and removes unearned rolling points.
        let cleared = try walletRepo.clearAutoSpendProgressSnapshots(
            participationId: part.id,
            asOf: CivilDate(year: 2026, month: 12, day: 27),
            now: "2026-12-27T04:05:00Z"
        )
        let summaryAfterClear = BalanceCalculator.progressSummary(from: cleared.participation.logs)
        #expect(summaryAfterClear.effectiveTotal?.minorUnits == 6_360)
        #expect(!summaryAfterClear.includesAutoSpendEstimate)
        let poolAfterClear = try #require(try walletRepo.fetchEntitlement(id: pool.id))
        #expect(poolAfterClear.buckets.isEmpty)
    }

    @Test("Cross-channel dedup suppresses duplicate SMS + WeChat official alerts while preserving same-channel back-to-back txns and currency filtering")
    func testCrossChannelDedupSameChannelBackToBackAndCurrencyFilter() throws {
        let container = try DatabaseContainer(inMemory: true)
        let offerRepo = OfferRepository(container: container)
        let walletRepo = WalletRepository(container: container)

        let ccbCard = HoldingRecord(id: "card-ccb-9043", kind: .card, institution: "中国建设银行", name: "大山白", last4: "9043")
        let abcCard = HoldingRecord(id: "card-abc-8773", kind: .card, institution: "中国农业银行", name: "精粹白", last4: "8773")
        _ = try walletRepo.saveHolding(ccbCard)
        _ = try walletRepo.saveHolding(abcCard)

        let ccbOffer = OfferRecord(
            id: "offer-ccb-9043",
            issuer: "中国建设银行",
            title: "建行月刷卡任务",
            benefit: "满 ¥5,000 达标",
            category: .taskCampaign,
            planningRules: OfferPlanningRules(
                enrollmentMode: EnrollmentMode.none,
                enrollmentCycle: .monthly,
                tiers: [SpendTier(threshold: ScaledQuantity(minorUnits: 500_000, unit: .cny), reward: "达标")]
            ),
            trackingState: .explicitTracked,
            publishedAt: "2026-12-01T00:00:00Z",
            createdAt: "2026-12-01T00:00:00Z"
        )
        let abcOffer = OfferRecord(
            id: "offer-abc-8773",
            issuer: "中国农业银行",
            title: "农行精粹白 5 倍积分",
            benefit: "满 ¥10,000",
            category: .taskCampaign,
            planningRules: OfferPlanningRules(
                enrollmentMode: EnrollmentMode.none,
                enrollmentCycle: .monthly,
                tiers: [SpendTier(threshold: ScaledQuantity(minorUnits: 1_000_000, unit: .cny), reward: "拿满4万分")]
            ),
            trackingState: .explicitTracked,
            publishedAt: "2026-12-01T00:00:00Z",
            createdAt: "2026-12-01T00:00:00Z"
        )
        _ = try offerRepo.insertOffer(ccbOffer)
        _ = try offerRepo.insertOffer(abcOffer)

        let ccbPart = try walletRepo.enableTrackingAndReminders(
            offerId: ccbOffer.id, periodKey: "2026-12", subjectHoldingId: ccbCard.id, reminderLevel: .off, now: "2026-12-01T00:00:00Z"
        )
        let abcPart = try walletRepo.enableTrackingAndReminders(
            offerId: abcOffer.id, periodKey: "2026-12", subjectHoldingId: abcCard.id, reminderLevel: .off, now: "2026-12-01T00:00:00Z"
        )

        // Same ¥200 spend arrives on both SMS and WeChat official 2s apart -> counted ONCE.
        let ccbSMS = makeSource(
            id: "ccb-sms-200", kind: .messages, sender: "106980095533",
            receivedAt: "2026-12-23T07:09:19.000Z",
            text: "【建设银行】您尾号9043的龙卡信用卡12月23日15:09在支付宝-超市消费200.00元，当前可用额度68763.64元。"
        )
        let ccbOff = makeSource(
            id: "ccb-off-200", kind: .wxOfficial, sender: "中国建设银行",
            receivedAt: "2026-12-23T07:09:17.000Z",
            text: "[链接] 交易结果通知 — 交易时间：12月23日 15时9分\n交易类型：尾号9043信用卡人民币消费\n交易金额：200.00元\n可用额度：68763.64元"
        )
        // Same ¥50 refund arrives Dec 10 via date-only SMS and Dec 12 via delayed official notice -> deducted ONCE.
        let ccbRefSMS = makeSource(
            id: "ccb-sms-ref", kind: .messages, sender: "106980095533",
            receivedAt: "2026-12-10T09:21:01.000Z",
            text: "【建设银行】您尾号9043的龙卡信用卡12月10日在抖音支付-同程消费退货/退税50.00元，当前可用额度71387.06元。"
        )
        let ccbRefOff = makeSource(
            id: "ccb-off-ref", kind: .wxOfficial, sender: "中国建设银行",
            receivedAt: "2026-12-12T00:52:06.000Z",
            text: "[链接] 实时交易提醒 — 交易时间：2026年12月10日17时20分\n交易类型：尾号9043信用卡消费退款/退税\n交易金额：50.00（人民币）"
        )

        // Two distinct back-to-back same-channel ABC spends of ¥500 + one USD $200 spend (skipped by CNY task).
        let abc1 = makeSource(
            id: "abc-sms-1", kind: .messages, sender: "+861069095599",
            receivedAt: "2026-12-16T14:21:10.000Z",
            text: "【中国农业银行】您尾号8773信用卡12月16日22:21消费500.00元，现人民币可用余额为23873.75元。"
        )
        let abc2 = makeSource(
            id: "abc-sms-2", kind: .messages, sender: "+861069095599",
            receivedAt: "2026-12-16T14:21:13.000Z",
            text: "【中国农业银行】您尾号8773信用卡12月16日22:21消费500.00元，现人民币可用余额为23373.75元。"
        )
        let abcUSD = makeSource(
            id: "abc-sms-usd", kind: .messages, sender: "+861069095599",
            receivedAt: "2026-12-26T12:27:26.000Z",
            text: "【中国农业银行】您8773的信用卡12月26日20:27消费200.00美元，可用余额1600.72美元。"
        )

        _ = try CardSpendProgressNoticeParser.syncParticipations(
            from: [ccbSMS, ccbOff, ccbRefSMS, ccbRefOff, abc1, abc2, abcUSD],
            walletRepository: walletRepo,
            referenceDate: CivilDate(year: 2026, month: 12, day: 26),
            now: "2026-12-26T13:00:00Z"
        )

        // Baseline-less CCB task accumulates +200 - 50 = ¥150 (deduped across channels).
        let finalCCB = try #require(try walletRepo.fetchParticipations(offerId: ccbOffer.id).first { $0.id == ccbPart.id })
        let ccbSummary = BalanceCalculator.progressSummary(from: finalCCB.logs)
        #expect(ccbSummary.appliedDeltas.count == 2)
        #expect(ccbSummary.effectiveTotal?.minorUnits == 15_000)
        #expect(ccbSummary.headline?.value?.minorUnits == 15_000)
        #expect(ccbSummary.includesAutoSpendEstimate)

        // Baseline-less ABC task keeps both same-channel ¥500 spends (= ¥1,000) and ignores $200 USD.
        let finalABC = try #require(try walletRepo.fetchParticipations(offerId: abcOffer.id).first { $0.id == abcPart.id })
        let abcSummary = BalanceCalculator.progressSummary(from: finalABC.logs)
        #expect(abcSummary.appliedDeltas.count == 2)
        #expect(abcSummary.effectiveTotal?.minorUnits == 100_000)
    }

    @Test("Same-day live manual baseline adds only strictly later auto-spend transactions")
    func testSameDayLiveBaselineOrdering() throws {
        let baseline = ProgressSnapshot(
            originKey: "manual-dec20",
            label: "12月未出账消费",
            value: ScaledQuantity(minorUnits: 717_156, unit: .cny),
            progressKind: .total,
            cutoffDate: CivilDate(year: 2026, month: 12, day: 20),
            origin: .manualMac,
            createdAt: "2026-12-20T14:20:00Z" // 22:20 CST
        )
        let earlierSameDay = ProgressSnapshot(
            originKey: "auto-spend:wx_official:cgb:2026-12:s1",
            label: "美团 +¥17",
            value: ScaledQuantity(minorUnits: 1_700, unit: .cny),
            progressKind: .delta,
            cutoffDate: CivilDate(year: 2026, month: 12, day: 20),
            origin: .official,
            sourceId: "s1",
            createdAt: "2026-12-20T08:53:00Z" // 16:53 CST (before manual baseline)
        )
        let laterSameDay = ProgressSnapshot(
            originKey: "auto-spend:wx_official:cgb:2026-12:s2",
            label: "财付通 +¥996.5",
            value: ScaledQuantity(minorUnits: 99_650, unit: .cny),
            progressKind: .delta,
            cutoffDate: CivilDate(year: 2026, month: 12, day: 20),
            origin: .official,
            sourceId: "s2",
            createdAt: "2026-12-20T15:56:00Z" // 23:56 CST (after manual baseline)
        )
        let nextDay = ProgressSnapshot(
            originKey: "auto-spend:wx_official:cgb:2026-12:s3",
            label: "美团 +¥17",
            value: ScaledQuantity(minorUnits: 1_700, unit: .cny),
            progressKind: .delta,
            cutoffDate: CivilDate(year: 2026, month: 12, day: 21),
            origin: .official,
            sourceId: "s3",
            createdAt: "2026-12-21T01:44:00Z"
        )

        let summary = BalanceCalculator.progressSummary(from: [baseline, earlierSameDay, laterSameDay, nextDay])
        #expect(summary.appliedDeltas.map(\.id) == [laterSameDay.id, nextDay.id])
        let expected: Int64 = 717_156 + 99_650 + 1_700
        let total = try #require(summary.effectiveTotal)
        #expect(total.unit == .cny)
        #expect(total.minorUnits == expected)
        #expect(summary.includesAutoSpendEstimate)

        // Newer manual calibration on Dec 22 supersedes all prior auto-spend deltas.
        let recalibrated = ProgressSnapshot(
            originKey: "manual-dec22",
            label: "手动校准",
            value: ScaledQuantity(minorUnits: 815_000, unit: .cny),
            progressKind: .total,
            cutoffDate: CivilDate(year: 2026, month: 12, day: 22),
            origin: .manualMac,
            createdAt: "2026-12-22T10:00:00Z"
        )
        let afterCal = BalanceCalculator.progressSummary(from: [baseline, earlierSameDay, laterSameDay, nextDay, recalibrated])
        #expect(afterCal.effectiveTotal?.minorUnits == 815_000)
        #expect(afterCal.appliedDeltas.isEmpty)
        #expect(!afterCal.includesAutoSpendEstimate)
    }

    @Test("Parses CITIC, ABC jinsuiqqcard, CMB cmb4008205555, and WeChat Pay official notices and rejects failed notices")
    func testParseCiticAbcCmbAndWeChatPayOfficialNotices() throws {
        // 1. CITIC official account (gh_7288643f1fe1)
        let citicOff = makeSource(
            id: "s-citic-off",
            kind: .wxOfficial,
            sender: "中信银行信用卡",
            receivedAt: "2026-12-26T13:09:35.000Z",
            text: "[链接] 交易提醒 — 银行卡尾号：3446（银联） 交易时间：12月26日21:09 交易类型：消费，财付通－悦刻攀岩 交易金额：人民币3018.70元 可用余额：人民币67640.44元，点击查看账单和积分余额"
        )
        let pCitic = try #require(CardSpendProgressNoticeParser.parse(citicOff))
        #expect(pCitic.last4 == "3446")
        #expect(pCitic.issuerKey == "citic")
        #expect(pCitic.direction == .spend)
        #expect(pCitic.amountMinorUnits == 301_870)
        #expect(pCitic.currency == .cny)
        #expect(pCitic.occurredDay == CivilDate(year: 2026, month: 12, day: 26))

        // 2. ABC legacy official account (jinsuiqqcard) with fullwidth parens + ISO datetime + 交易地址
        let abcOffCNY = makeSource(
            id: "s-abc-off-cny",
            kind: .wxOfficial,
            sender: "农业银行信用卡",
            receivedAt: "2026-12-26T08:45:26.000Z",
            text: "[链接] 交易成功通知 — 交易时间：2026-12-26 16:45:25 交易类型：卡号尾号（6688），消费 交易金额：9.61元 可用余额：11704.71元 交易地址：京东商城平台商户"
        )
        let pAbcCNY = try #require(CardSpendProgressNoticeParser.parse(abcOffCNY))
        #expect(pAbcCNY.last4 == "6688")
        #expect(pAbcCNY.issuerKey == "abc")
        #expect(pAbcCNY.direction == .spend)
        #expect(pAbcCNY.amountMinorUnits == 961)
        #expect(pAbcCNY.currency == .cny)
        #expect(pAbcCNY.merchantLabel == "京东商城平台商户")

        let abcOffPreauth = makeSource(
            id: "s-abc-off-usd",
            kind: .wxOfficial,
            sender: "农业银行信用卡",
            receivedAt: "2026-12-24T02:31:30.000Z",
            text: "[链接] 交易成功通知 — 交易时间：2026-12-24 10:31:29 交易类型：卡号尾号（6688），预授权完成 交易金额：20.00美元 可用余额：11714.32元 交易地址：APPLE.COM/US"
        )
        let pAbcUSD = try #require(CardSpendProgressNoticeParser.parse(abcOffPreauth))
        #expect(pAbcUSD.last4 == "6688")
        #expect(pAbcUSD.currency == .usd)
        #expect(pAbcUSD.amountMinorUnits == 2_000)

        let abcCashback = makeSource(
            id: "s-abc-off-cb",
            kind: .wxOfficial,
            sender: "农业银行信用卡",
            receivedAt: "2026-12-26T08:45:28.000Z",
            text: "[链接] 交易成功通知 — 交易时间：2026-12-26 16:45:28 交易类型：卡号尾号（6688），刷卡金转入 交易金额：0.60元"
        )
        #expect(CardSpendProgressNoticeParser.parse(abcCashback) == nil)

        // 3. CMB legacy official account (cmb4008205555): spend, online HKD, refund, and excluded failure notice
        let cmbSpend = makeSource(
            id: "s-cmb-spend",
            kind: .wxOfficial,
            sender: "招商银行信用卡",
            receivedAt: "2026-09-22T05:29:05.000Z",
            text: "[链接] 交易成功提醒 — 交易时间：尾号2849信用卡09月22日13:29 交易类型：消费-个人消费卡 交易金额：66.00人民币，点击查看详情 交易商户：掌上生活商圈-雨花虹悦城100元 可用额度：￥64517.95"
        )
        let pCmbSpend = try #require(CardSpendProgressNoticeParser.parse(cmbSpend))
        #expect(pCmbSpend.last4 == "2849")
        #expect(pCmbSpend.issuerKey == "cmb")
        #expect(pCmbSpend.amountMinorUnits == 6_600)
        #expect(pCmbSpend.merchantLabel == "掌上生活商圈-雨花虹悦城100元")

        let cmbOnlineHKD = makeSource(
            id: "s-cmb-hkd",
            kind: .wxOfficial,
            sender: "招商银行信用卡",
            receivedAt: "2026-01-05T21:33:10.000Z",
            text: "[链接] 交易成功提醒 — 交易时间：尾号4812信用卡01月06日05:33 交易类型：网上交易 交易金额：7.75港币 交易商户：ORACLE HONG KONG 可用额度：￥65938.96"
        )
        let pCmbHKD = try #require(CardSpendProgressNoticeParser.parse(cmbOnlineHKD))
        #expect(pCmbHKD.last4 == "4812")
        #expect(pCmbHKD.currency == .hkd)
        #expect(pCmbHKD.amountMinorUnits == 775)

        let cmbFailed = makeSource(
            id: "s-cmb-fail",
            kind: .wxOfficial,
            sender: "招商银行信用卡",
            receivedAt: "2026-01-05T21:33:15.000Z",
            text: "[链接] 交易失败提醒 — 交易时间：尾号4812信用卡01月06日05:33 交易商户：ORACLE HONG KONG 交易金额：7.75港币 失败类型：网上交易未成功，如有需要可重新支付"
        )
        #expect(CardSpendProgressNoticeParser.parse(cmbFailed) == nil)

        // 4. WeChat Pay official account (gh_3dfda90e39d6): spend parsed with bank issuer; coupon-used ignored
        let wxPaySpend = makeSource(
            id: "s-wxpay-spend",
            kind: .wxOfficial,
            sender: "微信支付",
            receivedAt: "2026-12-26T12:56:28.000Z",
            text: "[链接] 已支付¥5995.00 — 使用兴业银行信用卡(7031)支付¥5995.00 优惠兴业信用卡新户礼优惠5.00元"
        )
        let pWxPay = try #require(CardSpendProgressNoticeParser.parse(wxPaySpend))
        #expect(pWxPay.last4 == "7031")
        #expect(pWxPay.issuerKey == "cib")
        #expect(pWxPay.direction == .spend)
        #expect(pWxPay.amountMinorUnits == 599_500)
        #expect(pWxPay.currency == .cny)

        let wxPayCoupon = makeSource(
            id: "s-wxpay-coupon",
            kind: .wxOfficial,
            sender: "微信支付",
            receivedAt: "2026-12-26T12:56:30.000Z",
            text: "[链接] 优惠已使用，本次节省¥5 — 优惠银行卡兴业银行信用卡 优惠名称兴业信用卡新户礼"
        )
        #expect(CardSpendProgressNoticeParser.parse(wxPayCoupon) == nil)
    }

    @Test("Cross-stream official dedup suppresses bank-official + WeChat Pay duplicates while keeping same-stream back-to-back swipes")
    func testCrossOfficialStreamDedupPreservesSameStreamBackToBack() throws {
        let container = try DatabaseContainer(inMemory: true)
        let sourceRepo = SourceRepository(container: container)
        let offerRepo = OfferRepository(container: container)
        let walletRepo = WalletRepository(container: container)

        let citicCard = HoldingRecord(id: "card-citic-3446", kind: .card, institution: "中信银行", name: "i吃版", last4: "3446")
        _ = try walletRepo.saveHolding(citicCard)

        let offer = OfferRecord(
            id: "offer-citic-3446",
            issuer: "中信银行",
            title: "中信 i吃版月刷 ¥10,000",
            benefit: "返 ¥100 立减金",
            category: .taskCampaign,
            planningRules: OfferPlanningRules(
                enrollmentMode: EnrollmentMode.none,
                enrollmentCycle: .monthly,
                tiers: [SpendTier(threshold: ScaledQuantity(minorUnits: 1_000_000, unit: .cny), reward: "¥100")]
            ),
            trackingState: .explicitTracked,
            publishedAt: "2026-12-01T00:00:00Z",
            createdAt: "2026-12-01T00:00:00Z"
        )
        _ = try offerRepo.insertOffer(offer)
        let part = try walletRepo.enableTrackingAndReminders(
            offerId: offer.id, periodKey: "2026-12", subjectHoldingId: citicCard.id, reminderLevel: .off, now: "2026-12-01T00:00:00Z"
        )

        // Same ¥3,018.70 swipe arrives via both 中信银行信用卡 and 微信支付 8s apart -> counted ONCE.
        let citicSwipe = SourceRecord(
            id: "src-citic-3018",
            kind: .wxOfficial,
            streamKey: "wxdb:gh_7288643f1fe1",
            upstreamId: "src-citic-3018",
            senderId: "中信银行信用卡",
            receivedAt: "2026-12-26T13:09:35.000Z",
            rawText: "[链接] 交易提醒 — 银行卡尾号：3446（银联） 交易时间：12月26日21:09 交易类型：消费，财付通－悦刻攀岩 交易金额：人民币3018.70元 可用余额：人民币67640.44元"
        )
        let wxPayDuplicate = SourceRecord(
            id: "src-wxpay-3018",
            kind: .wxOfficial,
            streamKey: "wxdb:gh_3dfda90e39d6",
            upstreamId: "src-wxpay-3018",
            senderId: "微信支付",
            receivedAt: "2026-12-26T13:09:43.000Z",
            rawText: "[链接] 已支付¥3018.70 — 使用中信银行信用卡(3446)支付¥3018.70"
        )
        // Two separate back-to-back ¥90.00 swipes from the SAME bank official stream 2 min apart -> BOTH kept.
        let sameStream1 = SourceRecord(
            id: "src-citic-90a",
            kind: .wxOfficial,
            streamKey: "wxdb:gh_7288643f1fe1",
            upstreamId: "src-citic-90a",
            senderId: "中信银行信用卡",
            receivedAt: "2026-12-08T13:36:47.000Z",
            rawText: "[链接] 交易提醒 — 银行卡尾号：3446（银联） 交易时间：12月08日21:36 交易类型：消费，财付通 交易金额：人民币90.00元"
        )
        let sameStream2 = SourceRecord(
            id: "src-citic-90b",
            kind: .wxOfficial,
            streamKey: "wxdb:gh_7288643f1fe1",
            upstreamId: "src-citic-90b",
            senderId: "中信银行信用卡",
            receivedAt: "2026-12-08T13:38:10.000Z",
            rawText: "[链接] 交易提醒 — 银行卡尾号：3446（银联） 交易时间：12月08日21:38 交易类型：消费，财付通 交易金额：人民币90.00元"
        )
        for src in [citicSwipe, wxPayDuplicate, sameStream1, sameStream2] {
            _ = try sourceRepo.captureSource(src)
        }

        // First sync bank notices, then sync WeChat Pay duplicate in a subsequent poll to verify DB-backed stream lookup too.
        _ = try CardSpendProgressNoticeParser.syncParticipations(
            from: [sameStream1, sameStream2, citicSwipe],
            walletRepository: walletRepo,
            referenceDate: CivilDate(year: 2026, month: 12, day: 26),
            now: "2026-12-26T13:10:00Z"
        )
        let secondPass = try CardSpendProgressNoticeParser.syncParticipations(
            from: [wxPayDuplicate],
            walletRepository: walletRepo,
            referenceDate: CivilDate(year: 2026, month: 12, day: 26),
            now: "2026-12-26T13:10:05Z"
        )
        #expect(secondPass.isEmpty)

        let updated = try #require(try walletRepo.fetchParticipations(offerId: offer.id).first { $0.id == part.id })
        let summary = BalanceCalculator.progressSummary(from: updated.logs)
        // 90 + 90 + 3018.70 = 3198.70 (wxPayDuplicate suppressed; both ¥90 swipes preserved).
        #expect(summary.appliedDeltas.count == 3)
        #expect(summary.effectiveTotal?.minorUnits == 319_870)
    }
}
