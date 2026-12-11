import Foundation
import Testing
@testable import DealRadarCore

@Suite("Transaction Auto-Progress Engine Tests")
struct DealRadarTransactionAutoProgressTests {

    private func makeDate(year: Int = 2026, month: Int = 4, day: Int = 12, hour: Int = 14, minute: Int = 23) -> Date {
        var comps = DateComponents()
        comps.year = year
        comps.month = month
        comps.day = day
        comps.hour = hour
        comps.minute = minute
        return Calendar.current.date(from: comps)!
    }

    // MARK: - 1. Bank & Payment SMS Parsing (10+ Realistic Fixtures)

    @Test("Parses major Chinese bank and payment SMS formats deterministically")
    func parsesMajorBankAndPaymentSMS() {
        let receivedAt = makeDate(year: 2026, month: 4, day: 12, hour: 14, minute: 24)

        // 1. CMB (招商银行) CNY Alipay spend with balance
        let cmbCNY = TransactionExtractorService.extract(
            sender: "95555",
            text: "您账户8848于04月12日14:23在支付宝-星巴克消费人民币42.50元，余额12,345.67元。",
            receivedAt: receivedAt,
            sourceMessageID: "msg:cmb-cny"
        )
        #expect(cmbCNY != nil)
        #expect(cmbCNY?.issuerName == "招商银行")
        #expect(cmbCNY?.cardLast4 == "8848")
        #expect(cmbCNY?.amount == 42.50)
        #expect(cmbCNY?.currency == "CNY")
        #expect(cmbCNY?.direction == .debit)
        #expect(cmbCNY?.channel == .alipay)
        #expect(cmbCNY?.merchantName == "星巴克")
        #expect(cmbCNY?.extractionMethod == .deterministic)

        // 2. CMB (招商银行) USD credit card spend with available credit limit
        let cmbUSD = TransactionExtractorService.extract(
            sender: "95555",
            text: "您尾号8848的招行信用卡04月12日14:23消费USD 19.99，可用额度48500.00元。",
            receivedAt: receivedAt,
            sourceMessageID: "msg:cmb-usd"
        )
        #expect(cmbUSD != nil)
        #expect(cmbUSD?.issuerName == "招商银行")
        #expect(cmbUSD?.cardLast4 == "8848")
        #expect(cmbUSD?.cardKind == .credit)
        #expect(cmbUSD?.amount == 19.99)
        #expect(cmbUSD?.currency == "USD")
        #expect(cmbUSD?.direction == .debit)

        // 3. ICBC (中国工商银行) Tenpay / WeChat Pay debit spend
        let icbc = TransactionExtractorService.extract(
            sender: "95588",
            text: "您尾号5678借记卡4月12日14:23工商银行支出(财付通-美团)128.00元，余额9876.54元。【工商银行】",
            receivedAt: receivedAt,
            sourceMessageID: "msg:icbc"
        )
        #expect(icbc != nil)
        #expect(icbc?.issuerName == "中国工商银行")
        #expect(icbc?.cardLast4 == "5678")
        #expect(icbc?.cardKind == .debit)
        #expect(icbc?.amount == 128.00)
        #expect(icbc?.currency == "CNY")
        #expect(icbc?.channel == .wechatPay)
        #expect(icbc?.merchantName == "美团")

        // 4. CCB (中国建设银行) Long Card credit spend
        let ccb = TransactionExtractorService.extract(
            sender: "95533",
            text: "您尾号1234的龙卡信用卡04月12日14时23分消费人民币356.00元，商户：京东商城，可用额度30000.00元。",
            receivedAt: receivedAt,
            sourceMessageID: "msg:ccb"
        )
        #expect(ccb != nil)
        #expect(ccb?.issuerName == "中国建设银行")
        #expect(ccb?.cardLast4 == "1234")
        #expect(ccb?.cardKind == .credit)
        #expect(ccb?.amount == 356.00)
        #expect(ccb?.merchantName == "京东商城")

        // 5. ABC (中国农业银行) WeChat Pay credit spend
        let abc = TransactionExtractorService.extract(
            sender: "95599",
            text: "【中国农业银行】您尾号4321信用卡于04月12日14:23在微信支付消费人民币88.80元。",
            receivedAt: receivedAt,
            sourceMessageID: "msg:abc"
        )
        #expect(abc != nil)
        #expect(abc?.issuerName == "中国农业银行")
        #expect(abc?.cardLast4 == "4321")
        #expect(abc?.cardKind == .credit)
        #expect(abc?.amount == 88.80)
        #expect(abc?.channel == .wechatPay)

        // 6. BOC (中国银行) UnionPay online credit spend
        let boc = TransactionExtractorService.extract(
            sender: "95566",
            text: "您的中行信用卡尾号6789于04月12日消费人民币200.00元（银联在线），可用额度18000.00元。",
            receivedAt: receivedAt,
            sourceMessageID: "msg:boc"
        )
        #expect(boc != nil)
        #expect(boc?.issuerName == "中国银行")
        #expect(boc?.cardLast4 == "6789")
        #expect(boc?.cardKind == .credit)
        #expect(boc?.amount == 200.00)
        #expect(boc?.channel == .unionPay)

        // 7. CIB (兴业银行) credit spend
        let cib = TransactionExtractorService.extract(
            sender: "95561",
            text: "您尾号2468信用卡04月12日14:23消费人民币199.00元，商户名称：盒马鲜生。【兴业银行】",
            receivedAt: receivedAt,
            sourceMessageID: "msg:cib"
        )
        #expect(cib != nil)
        #expect(cib?.issuerName == "兴业银行")
        #expect(cib?.cardLast4 == "2468")
        #expect(cib?.amount == 199.00)
        #expect(cib?.merchantName == "盒马鲜生")

        // 8. CITIC (中信银行) RMB credit spend
        let citic = TransactionExtractorService.extract(
            sender: "95558",
            text: "【中信银行】您尾号1357信用卡04月12日消费RMB 66.00元，商户：麦当劳",
            receivedAt: receivedAt,
            sourceMessageID: "msg:citic"
        )
        #expect(citic != nil)
        #expect(citic?.issuerName == "中信银行")
        #expect(citic?.cardLast4 == "1357")
        #expect(citic?.amount == 66.00)
        #expect(citic?.currency == "CNY")
        #expect(citic?.merchantName == "麦当劳")

        // 9. SPDB (浦发银行) full-year timestamp Alipay credit spend
        let spdb = TransactionExtractorService.extract(
            sender: "95528",
            text: "【浦发银行】您尾号9012信用卡于2026年04月12日14:23发生消费人民币520.00元（支付宝），可用额度25000元",
            receivedAt: receivedAt,
            sourceMessageID: "msg:spdb"
        )
        #expect(spdb != nil)
        #expect(spdb?.issuerName == "浦发银行")
        #expect(spdb?.cardLast4 == "9012")
        #expect(spdb?.amount == 520.00)
        #expect(spdb?.channel == .alipay)

        // 10. BOCOM (交通银行) POS credit spend
        let bocom = TransactionExtractorService.extract(
            sender: "95559",
            text: "【交通银行】您尾号3456的信用卡04月12日14:23POS消费人民币180.00元，商户：山姆会员店",
            receivedAt: receivedAt,
            sourceMessageID: "msg:bocom"
        )
        #expect(bocom != nil)
        #expect(bocom?.issuerName == "交通银行")
        #expect(bocom?.cardLast4 == "3456")
        #expect(bocom?.amount == 180.00)
        #expect(bocom?.channel == .pos)
        #expect(bocom?.merchantName == "山姆会员店")

        // 11. CGB (广发银行) credit spend
        let cgb = TransactionExtractorService.extract(
            sender: "95508",
            text: "【广发银行】您尾号7890广发信用卡04月12日消费人民币150.00元，交易商户：瑞幸咖啡，可用信用额度40000.00元",
            receivedAt: receivedAt,
            sourceMessageID: "msg:cgb"
        )
        #expect(cgb != nil)
        #expect(cgb?.issuerName == "广发银行")
        #expect(cgb?.cardLast4 == "7890")
        #expect(cgb?.amount == 150.00)
        #expect(cgb?.merchantName == "瑞幸咖啡")

        // 12. WeChat Pay standalone payment alert
        let wechat = TransactionExtractorService.extract(
            sender: "106900001234",
            text: "【微信支付】您于04月12日14:23向瑞幸咖啡付款19.90元。",
            receivedAt: receivedAt,
            sourceMessageID: "msg:wx"
        )
        #expect(wechat != nil)
        #expect(wechat?.issuerName == "微信支付")
        #expect(wechat?.channel == .wechatPay)
        #expect(wechat?.amount == 19.90)
        #expect(wechat?.merchantName == "瑞幸咖啡")

        // 13. UnionPay + Apple Pay alert referencing BOCOM card
        let unionApplePay = TransactionExtractorService.extract(
            sender: "95516",
            text: "【云闪付】您尾号6688的交通银行信用卡于04月12日14:23在Apple Pay消费人民币88.00元。",
            receivedAt: receivedAt,
            sourceMessageID: "msg:up-ap"
        )
        #expect(unionApplePay != nil)
        #expect(unionApplePay?.issuerName == "交通银行")
        #expect(unionApplePay?.cardLast4 == "6688")
        #expect(unionApplePay?.channel == .applePay)
        #expect(unionApplePay?.amount == 88.00)
    }

    @Test("Parses refund, reversal, and hybrid spend+promo SMS without capturing promo thresholds")
    func parsesRefundReversalAndHybridSMS() {
        let receivedAt = makeDate()

        let refund = TransactionExtractorService.extract(
            sender: "95555",
            text: "您尾号8848的招行信用卡04月12日16:10在星巴克退货人民币42.50元。",
            receivedAt: receivedAt,
            sourceMessageID: "msg:refund"
        )
        #expect(refund?.direction == .refund)
        #expect(refund?.amount == 42.50)
        #expect(refund?.merchantName == "星巴克")

        let reversal = TransactionExtractorService.extract(
            sender: "95555",
            text: "【招商银行】您尾号8848信用卡04月12日16:15冲正人民币42.50元。",
            receivedAt: receivedAt,
            sourceMessageID: "msg:reversal"
        )
        #expect(reversal?.direction == .reversal)
        #expect(reversal?.amount == 42.50)

        let hybrid = TransactionExtractorService.extract(
            sender: "95555",
            text: "您尾号8848的招行信用卡04月12日14:23消费人民币128.00元，可用额度48000元。【活动】本月消费满3000元领50元刷卡金",
            receivedAt: receivedAt,
            sourceMessageID: "msg:hybrid"
        )
        #expect(hybrid != nil)
        #expect(hybrid?.amount == 128.00)
        #expect(hybrid?.currency == "CNY")
    }

    @Test("Cross-source bank SMS and Alipay SMS within 2-minute window produce identical dedupHash")
    func crossSourceDedupHashCollapsesDuplicates() {
        let bankTime = makeDate(year: 2026, month: 4, day: 12, hour: 14, minute: 22)
        let alipayTime = makeDate(year: 2026, month: 4, day: 12, hour: 14, minute: 23)

        let bankEvent = TransactionExtractorService.extract(
            sender: "95555",
            text: "您账户8848于04月12日14:22在支付宝-星巴克消费人民币42.50元，余额12345.67元。",
            receivedAt: bankTime,
            sourceMessageID: "msg:bank-dup"
        )
        let alipayEvent = TransactionExtractorService.extract(
            sender: "95188",
            text: "【支付宝】您于04月12日14:23向星巴克付款42.50元（招商银行信用卡8848）",
            receivedAt: alipayTime,
            sourceMessageID: "msg:alipay-dup"
        )

        #expect(bankEvent != nil)
        #expect(alipayEvent != nil)
        #expect(bankEvent?.issuerName == "招商银行")
        #expect(alipayEvent?.issuerName == "招商银行")
        #expect(bankEvent?.cardLast4 == "8848")
        #expect(alipayEvent?.cardLast4 == "8848")
        #expect(bankEvent?.dedupHash == alipayEvent?.dedupHash)
    }

    @Test("TransactionExtractorService does not capture years or amounts as cardLast4, scrubs colon balances, and avoids NUCC->UnionPay misattribution")
    func transactionExtractorHardeningRegressions() {
        let receivedAt = makeDate(year: 2026, month: 4, day: 12, hour: 15, minute: 0)

        let noLast4Event = TransactionExtractorService.extract(
            sender: "95555",
            text: "【招商银行】您账户于2026年04月12日信用卡消费1000元，余额：12,345.67元，可用额度: 48,500.00元。",
            receivedAt: receivedAt,
            sourceMessageID: "msg:no-last4"
        )
        #expect(noLast4Event != nil)
        #expect(noLast4Event?.cardLast4 == nil) // Must NOT capture "2026" or "1000"!
        #expect(noLast4Event?.amount == 1000.0)
        #expect(noLast4Event?.sanitizedSnippet.contains("12,345.67") == false)
        #expect(noLast4Event?.sanitizedSnippet.contains("48,500.00") == false)

        let nuccEvent = TransactionExtractorService.extract(
            sender: "95555",
            text: "【招商银行】您尾号8848信用卡通过网联快捷支付消费人民币68.00元。",
            receivedAt: receivedAt,
            sourceMessageID: "msg:nucc"
        )
        #expect(nuccEvent != nil)
        #expect(nuccEvent?.channel != .unionPay)
    }

    // MARK: - 2. Hard Negative Rejection

    @Test("Rejects OTPs, pickup codes, billing statements, repayment notices, and pure promos")
    func rejectsHardNegatives() {
        let receivedAt = makeDate()
        let negativeCases: [(sender: String, text: String)] = [
            ("95555", "【招商银行】您尾号8848卡正在进行消费100.00元，验证码123456，切勿告知他人。"),
            ("10690001", "【菜鸟驿站】您的快递已到达，取件码8-2-3041，请及时领取。"),
            ("95555", "【招商银行】您04月账单已出，本期账单金额5200.00元，最低还款520.00元。"),
            ("95533", "【建设银行】您尾号1234信用卡已自动还款人民币3000.00元，还款成功。"),
            ("95558", "【中信银行】您的信用卡临时额度调整申请已通过，可用额度提升至50000元。"),
            ("95555", "【招商银行】4月信用卡消费满5000元返50元刷卡金！点击报名 https://cmb.cn/demo"),
            ("13800138000", "今天中午吃饭花了50元，一会儿转给你。"),
            ("95555", "【招商银行】您尾号8848信用卡消费人民币500.00元失败，可用额度不足。"),
            ("95588", "【中国工商银行】您尾号5678借记卡04月12日跨行交易转入人民币5000.00元。"),
            ("95533", "【中国建设银行】您尾号1234储蓄卡ATM交易取款1000.00元。"),
            ("95555", "【招商银行】您尾号8848信用卡在酒店预授权人民币2000.00元。")
        ]

        for (index, testCase) in negativeCases.enumerated() {
            #expect(
                TransactionExtractorService.isCandidateTransactionMessage(sender: testCase.sender, text: testCase.text) == false,
                "Expected negative case #\(index) to be rejected by fast gate"
            )
            #expect(
                TransactionExtractorService.extract(
                    sender: testCase.sender,
                    text: testCase.text,
                    receivedAt: receivedAt,
                    sourceMessageID: "msg:neg-\(index)"
                ) == nil
            )
        }
    }

    // MARK: - 3. Privacy Sanitization

    @Test("Sanitizes account balances and credit limits from stored snippets")
    func sanitizesBalancesAndCreditLimits() {
        let rawBalance = "您尾号5678卡4月12日14:23工商银行支出(财付通-美团)128.00元，活期余额98,765.43元。"
        let scrubbedBalance = TransactionExtractorService.sanitizeBalanceAndLimits(in: rawBalance)
        #expect(!scrubbedBalance.contains("98,765.43"))
        #expect(!scrubbedBalance.contains("余额"))
        #expect(scrubbedBalance.contains("128.00元"))

        let rawLimit = "您尾号8848的招行信用卡04月12日消费USD 19.99，可用信用额度48,500.00元。"
        let scrubbedLimit = TransactionExtractorService.sanitizeBalanceAndLimits(in: rawLimit)
        #expect(!scrubbedLimit.contains("48,500.00"))
        #expect(!scrubbedLimit.contains("可用信用额度"))
        #expect(scrubbedLimit.contains("USD 19.99"))

        let event = TransactionExtractorService.extract(
            sender: "95555",
            text: rawLimit,
            receivedAt: makeDate(),
            sourceMessageID: "msg:sanitize"
        )
        #expect(event != nil)
        #expect(event?.sanitizedSnippet.contains("48,500.00") == false)
    }

    // MARK: - 4. Multi-Campaign Fan-Out with UserCard Wallet Resolution

    @Test("Fans out a single transaction to Bank, WeChat Pay, and Card Network campaigns simultaneously")
    func multiCampaignFanOutWithWalletResolution() {
        let txnDate = makeDate(year: 2026, month: 4, day: 12, hour: 14, minute: 23)
        let monthPeriodKey = CampaignRecurrence.monthly.currentPeriodKey(date: txnDate)
        let weekPeriodKey = CampaignRecurrence.weekly.currentPeriodKey(date: txnDate)

        let cmbVisaCard = UserCard(
            issuerName: "招商银行",
            cardLast4: "8848",
            cardKind: .credit,
            network: "Visa",
            productName: "招商银行 Visa 经典白",
            isActive: true
        )

        let event = TransactionExtractorService.extract(
            sender: "95555",
            text: "您账户8848于04月12日14:23在微信支付-星巴克消费人民币68.00元。",
            receivedAt: txnDate,
            sourceMessageID: "msg:fanout"
        )!

        let cmbDeal = DealItem(
            offerKind: .campaign,
            campaign: CampaignDetails(
                recurrence: .monthly,
                progressUnit: .cny,
                currentValue: 1000,
                targetValue: 5000,
                periodKey: monthPeriodKey
            ),
            issuerName: "招商银行",
            domain: .bank,
            title: "4月消费满5000返50"
        )

        let wechatDeal = DealItem(
            offerKind: .campaign,
            campaign: CampaignDetails(
                recurrence: .weekly,
                progressUnit: .count,
                currentValue: 2,
                targetValue: 5,
                periodKey: weekPeriodKey
            ),
            issuerName: "微信支付",
            domain: .payment,
            title: "每周微信支付满5笔"
        )

        let visaCNYDeal = DealItem(
            offerKind: .campaign,
            campaign: CampaignDetails(
                recurrence: .monthly,
                progressUnit: .count,
                currentValue: 0,
                targetValue: 3,
                periodKey: monthPeriodKey
            ),
            issuerName: "Visa",
            domain: .cardNetwork,
            title: "Visa 卡本月消费满3笔"
        )

        let visaUSDOnlyDeal = DealItem(
            offerKind: .campaign,
            campaign: CampaignDetails(
                recurrence: .monthly,
                progressUnit: .usd,
                currentValue: 0,
                targetValue: 500,
                periodKey: monthPeriodKey
            ),
            issuerName: "Visa",
            domain: .cardNetwork,
            title: "Visa 境外美元消费满500美元"
        )

        let rules: [UUID: CampaignAutoMatchRules] = [
            wechatDeal.id: CampaignAutoMatchRules(
                allowedChannels: [.wechatPay],
                minSingleAmount: 20
            )
        ]

        let proposals = TransactionCampaignMatcher.match(
            transaction: event,
            against: [cmbDeal, wechatDeal, visaCNYDeal, visaUSDOnlyDeal],
            userCards: [cmbVisaCard],
            existingMatches: [],
            rulesByDealID: rules,
            mode: .autoApply
        )

        #expect(proposals.count == 3)

        let byDealID = Dictionary(uniqueKeysWithValues: proposals.map { ($0.dealID, $0) })
        #expect(byDealID[cmbDeal.id]?.deltaValue == 68.0)
        #expect(byDealID[cmbDeal.id]?.unit == .cny)
        #expect(byDealID[cmbDeal.id]?.recommendedStatus == .applied)

        #expect(byDealID[wechatDeal.id]?.deltaValue == 1.0)
        #expect(byDealID[wechatDeal.id]?.unit == .count)

        #expect(byDealID[visaCNYDeal.id]?.deltaValue == 1.0)
        #expect(byDealID[visaCNYDeal.id]?.resolvedCard?.id == cmbVisaCard.id)

        // USD-only Visa campaign must NOT match a CNY transaction.
        #expect(byDealID[visaUSDOnlyDeal.id] == nil)
    }

    // MARK: - 5. Refund Negative Delta & Stage Rollback

    @Test("Advances stage to awaitingPayout on target reached and rolls back to inProgress on refund")
    func refundNegativeDeltaAndStageRollback() {
        let txnDate = makeDate(year: 2026, month: 4, day: 12, hour: 15, minute: 0)
        let periodKey = CampaignRecurrence.monthly.currentPeriodKey(date: txnDate)

        let dealID = UUID()
        let seedEvent = CampaignProgressEvent.checkpoint(
            dealID: dealID,
            periodKey: periodKey,
            authoritativeValue: 4950,
            asOf: txnDate.addingTimeInterval(-3600),
            origin: .manualCheckpoint,
            hlcTimestamp: "0000000001-0000-mac"
        )
        var deal = DealItem(
            id: dealID,
            offerKind: .campaign,
            campaign: CampaignDetails(
                recurrence: .monthly,
                progressUnit: .cny,
                targetValue: 5000,
                periodKey: periodKey,
                progressEvents: [seedEvent]
            ),
            issuerName: "招商银行",
            domain: .bank,
            title: "4月消费满5000返50"
        )

        let debitEvent = TransactionExtractorService.extract(
            sender: "95555",
            text: "您尾号8848的招行信用卡04月12日15:00在星巴克消费人民币100.00元。",
            receivedAt: txnDate,
            sourceMessageID: "msg:debit-100"
        )!

        let debitProposals = TransactionCampaignMatcher.match(
            transaction: debitEvent,
            against: [deal],
            mode: .autoApply
        )
        #expect(debitProposals.count == 1)

        let debitEntry = TransactionCampaignMatcher.applyMatch(debitProposals[0], to: &deal)
        #expect(deal.campaign?.currentValue == 5050)
        #expect(deal.campaignLifecycle == .awaitingPayout)
        #expect(debitEntry.signedDelta == 100.0)
        #expect(deal.campaign?.progressEvents.first?.id == debitEntry.id)

        // Now a ¥100 refund arrives, dropping currentValue back to 4950 (< 5000).
        let refundDate = makeDate(year: 2026, month: 4, day: 12, hour: 16, minute: 30)
        let refundEvent = TransactionExtractorService.extract(
            sender: "95555",
            text: "您尾号8848的招行信用卡04月12日16:30在星巴克退款人民币100.00元。",
            receivedAt: refundDate,
            sourceMessageID: "msg:refund-100"
        )!

        let appliedDebitRecord = debitProposals[0].makeRecord(status: .applied, matchedAt: txnDate)
        let refundProposals = TransactionCampaignMatcher.match(
            transaction: refundEvent,
            against: [deal],
            existingMatches: [appliedDebitRecord],
            mode: .autoApply
        )
        #expect(refundProposals.count == 1)
        #expect(refundProposals[0].deltaValue == -100.0)
        #expect(refundProposals[0].recommendedStatus == .applied)

        let refundEntry = TransactionCampaignMatcher.applyMatch(refundProposals[0], to: &deal)
        #expect(deal.campaign?.currentValue == 4950)
        #expect(deal.campaignLifecycle == .inProgress)
        #expect(refundEntry.signedDelta == -100.0)
        #expect(deal.campaign?.progressEvents.count == 3)
        #expect(deal.campaign?.progressEvents.first?.id == refundEntry.id)

        // Completed campaigns must never be rolled back automatically by refunds.
        deal.lifecycle = .campaign(.completed)
        let postCompleteProposals = TransactionCampaignMatcher.match(
            transaction: refundEvent,
            against: [deal],
            existingMatches: [appliedDebitRecord],
            mode: .autoApply
        )
        #expect(postCompleteProposals.isEmpty)
    }

    // MARK: - 6. Idempotency, Daily Cap & Rule Filters

    @Test("Enforces idempotency by transactionID and dedupHash, maxCountPerDay, min/max amount, and excluded merchants")
    func enforcesIdempotencyDailyCapAndRuleFilters() {
        let txnDate = makeDate(year: 2026, month: 4, day: 12, hour: 10, minute: 0)
        let periodKey = CampaignRecurrence.monthly.currentPeriodKey(date: txnDate)

        let deal = DealItem(
            offerKind: .campaign,
            campaign: CampaignDetails(
                recurrence: .monthly,
                progressUnit: .count,
                currentValue: 0,
                targetValue: 10,
                periodKey: periodKey
            ),
            issuerName: "招商银行",
            domain: .bank,
            title: "招行每日消费笔数活动"
        )

        let rules: [UUID: CampaignAutoMatchRules] = [
            deal.id: CampaignAutoMatchRules(
                enabled: true,
                allowedCardLast4s: ["8848"],
                allowedCardKinds: [.credit],
                minSingleAmount: 50,
                maxSingleAmount: 500,
                excludedMerchantKeywords: ["物业", "水电"],
                maxCountPerDay: 1
            )
        ]

        // Too small (< 50) -> rejected
        let smallTxn = TransactionExtractorService.extract(
            sender: "95555",
            text: "您尾号8848的招行信用卡04月12日10:00在星巴克消费人民币30.00元。",
            receivedAt: txnDate,
            sourceMessageID: "msg:small"
        )!
        #expect(TransactionCampaignMatcher.match(transaction: smallTxn, against: [deal], rulesByDealID: rules).isEmpty)

        // Too large (> 500) -> rejected
        let largeTxn = TransactionExtractorService.extract(
            sender: "95555",
            text: "您尾号8848的招行信用卡04月12日10:00在京东商城消费人民币800.00元。",
            receivedAt: txnDate,
            sourceMessageID: "msg:large"
        )!
        #expect(TransactionCampaignMatcher.match(transaction: largeTxn, against: [deal], rulesByDealID: rules).isEmpty)

        // Excluded merchant keyword -> rejected
        let excludedMerchantTxn = TransactionExtractorService.extract(
            sender: "95555",
            text: "您尾号8848的招行信用卡04月12日10:00在万科物业消费人民币120.00元。",
            receivedAt: txnDate,
            sourceMessageID: "msg:excluded"
        )!
        #expect(TransactionCampaignMatcher.match(transaction: excludedMerchantTxn, against: [deal], rulesByDealID: rules).isEmpty)

        // Qualifying transaction -> matches
        let validTxn = TransactionExtractorService.extract(
            sender: "95555",
            text: "您尾号8848的招行信用卡04月12日10:00在星巴克消费人民币80.00元。",
            receivedAt: txnDate,
            sourceMessageID: "msg:valid-1"
        )!
        let firstProposals = TransactionCampaignMatcher.match(
            transaction: validTxn,
            against: [deal],
            rulesByDealID: rules,
            mode: .pendingConfirm
        )
        #expect(firstProposals.count == 1)
        #expect(firstProposals[0].recommendedStatus == .pendingConfirm)

        let existingRecord = firstProposals[0].makeRecord(status: .applied, matchedAt: txnDate)

        // Idempotency by transactionID -> rejected
        #expect(
            TransactionCampaignMatcher.match(
                transaction: validTxn,
                against: [deal],
                existingMatches: [existingRecord],
                rulesByDealID: rules
            ).isEmpty
        )

        // Idempotency by dedupHash (different transaction UUID, same dedupHash) -> rejected
        let duplicateHashTxn = TransactionEvent(
            issuerName: validTxn.issuerName,
            cardLast4: validTxn.cardLast4,
            cardKind: validTxn.cardKind,
            transactionTime: validTxn.transactionTime,
            amount: validTxn.amount,
            currency: validTxn.currency,
            direction: validTxn.direction,
            channel: validTxn.channel,
            merchantName: validTxn.merchantName,
            sourceMessageID: "msg:valid-1-alipay-copy",
            dedupHash: validTxn.dedupHash,
            sanitizedSnippet: validTxn.sanitizedSnippet
        )
        #expect(
            TransactionCampaignMatcher.match(
                transaction: duplicateHashTxn,
                against: [deal],
                existingMatches: [existingRecord],
                rulesByDealID: rules
            ).isEmpty
        )

        // Daily count cap (maxCountPerDay == 1): second distinct spend on same day -> rejected
        let secondSameDayTxn = TransactionExtractorService.extract(
            sender: "95555",
            text: "您尾号8848的招行信用卡04月12日18:00在麦当劳消费人民币90.00元。",
            receivedAt: makeDate(year: 2026, month: 4, day: 12, hour: 18, minute: 0),
            sourceMessageID: "msg:valid-2"
        )!
        #expect(
            TransactionCampaignMatcher.match(
                transaction: secondSameDayTxn,
                against: [deal],
                existingMatches: [existingRecord],
                rulesByDealID: rules
            ).isEmpty
        )

        // Next day -> allowed again
        let nextDayDate = makeDate(year: 2026, month: 4, day: 13, hour: 10, minute: 0)
        let nextDayTxn = TransactionExtractorService.extract(
            sender: "95555",
            text: "您尾号8848的招行信用卡04月13日10:00在麦当劳消费人民币90.00元。",
            receivedAt: nextDayDate,
            sourceMessageID: "msg:valid-3"
        )!
        let nextDayProposals = TransactionCampaignMatcher.match(
            transaction: nextDayTxn,
            against: [deal],
            existingMatches: [existingRecord],
            rulesByDealID: rules
        )
        #expect(nextDayProposals.count == 1)
    }

    @Test("Infers default CampaignAutoMatchRules and enforces weekday & restricted-merchant manual-confirm guards")
    func inferredRulesWeekdayAndManualConfirmGuard() {
        // 1. Friday + restricted merchant supermarket promo -> allowedWeekdays=[6], minSingleAmount=100, requiresManualConfirm=true.
        let fridayRules = TransactionCampaignMatcher.inferDefaultRules(
            from: "【交通银行】最红星期五每周福利！每周五在指定超市加油单笔消费满100元享5%返现，每日限1笔。",
            progressUnit: .cny
        )
        #expect(fridayRules.allowedWeekdays == [6])
        #expect(fridayRules.minSingleAmount == 100)
        #expect(fridayRules.maxCountPerDay == 1)
        #expect(fridayRules.requiresManualConfirm == true)
        #expect(fridayRules.autoApply == false)

        // 2. WeChat Pay credit card spend-count promo without restricted merchant -> requiresManualConfirm=false.
        let icbcRules = TransactionCampaignMatcher.inferDefaultRules(
            from: "【中国工商银行】每月使用工行信用卡微信支付满5笔（单笔满18元），即可领取30元微信立减金。",
            progressUnit: .count
        )
        #expect(icbcRules.allowedChannels == [.wechatPay])
        #expect(icbcRules.allowedCardKinds == [.credit])
        #expect(icbcRules.minSingleAmount == 18)
        #expect(icbcRules.requiresManualConfirm == false)

        // 3. Enforce allowedWeekdays + requiresManualConfirm even under `.autoApply` mode.
        let fridayDate = makeDate(year: 2026, month: 4, day: 10, hour: 15, minute: 0) // 2026-04-10 is Friday
        let thursdayDate = makeDate(year: 2026, month: 4, day: 9, hour: 15, minute: 0) // 2026-04-09 is Thursday
        let periodKey = CampaignRecurrence.weekly.currentPeriodKey(date: fridayDate)

        let fridayDeal = DealItem(
            offerKind: .campaign,
            campaign: CampaignDetails(
                recurrence: .weekly,
                progressUnit: .cny,
                currentValue: 0,
                targetValue: 100,
                periodKey: periodKey,
                autoMatchRules: fridayRules
            ),
            issuerName: "交通银行",
            domain: .bank,
            title: "交行最红星期五",
            discoveredAt: thursdayDate
        )

        let thursdayTxn = TransactionExtractorService.extract(
            sender: "95559",
            text: "【交通银行】您尾号3344信用卡04月09日15:00在沃尔玛消费120.00元。",
            receivedAt: thursdayDate,
            sourceMessageID: "msg:thu-1"
        )!
        // Thursday transaction rejected by Friday weekday rule.
        #expect(TransactionCampaignMatcher.match(
            transaction: thursdayTxn,
            against: [fridayDeal],
            mode: .autoApply
        ).isEmpty)

        let fridayTxn = TransactionExtractorService.extract(
            sender: "95559",
            text: "【交通银行】您尾号3344信用卡04月10日15:00在沃尔玛消费120.00元。",
            receivedAt: fridayDate,
            sourceMessageID: "msg:fri-1"
        )!
        // Friday transaction matches, but restricted-merchant guard forces `.pendingConfirm` even in `.autoApply` mode!
        let fridayProposals = TransactionCampaignMatcher.match(
            transaction: fridayTxn,
            against: [fridayDeal],
            mode: .autoApply
        )
        #expect(fridayProposals.count == 1)
        #expect(fridayProposals[0].recommendedStatus == .pendingConfirm)
    }
}
