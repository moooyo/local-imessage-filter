import Foundation
import GRDB
import Testing
@testable import DealRadarCore

@Suite("Slice 2 — Bank SMS Parsers, Eligibility, Rolling Pools, Lifecycle, Merge/Reanalysis & Attachment Cleanup")
struct BankSMSAndStorageBlindSpotTests {
    private func makeSource(
        id: String = UUID().uuidString,
        kind: SourceKind,
        streamKey: String? = nil,
        sender: String,
        receivedAt: String,
        text: String,
        assetHashes: [String] = []
    ) -> SourceRecord {
        SourceRecord(
            id: id,
            kind: kind,
            streamKey: streamKey ?? (kind == .messages ? "sms:\(sender)" : "wxdb:\(sender)"),
            upstreamId: id,
            senderId: sender,
            receivedAt: receivedAt,
            rawText: text,
            blocks: [SourceBlock(id: "B1", author: sender, text: text)],
            assetHashes: assetHashes
        )
    }

    // MARK: - 1. CardBillingCycleSMSParser

    @Test("Billing SMS delegates shortcodes to IssuerRegistry (95511 -> pab + newly covered banks), filters credit vs debit, blocks installments, prevents observedDueDate regression, and parses extended date/tail formats")
    func billingCycleSMSBlindSpots() throws {
        // 1a. Shortcode delegation: 95511 -> pab (not "pingan"), plus 95594 / 95526 / 95366 / 95574 / 956083 and +86106...
        let shortcodeCases: [(sender: String, expectedKey: String)] = [
            ("95511", "pab"),
            ("+86106980095511", "pab"),
            ("95594", "bosc"),
            ("95526", "bob"),
            ("95366", "hsbc"),
            ("95574", "nbcb"),
            ("956083", "scb"),
        ]
        for item in shortcodeCases {
            let parsed = CardBillingCycleSMSParser.parse(makeSource(
                kind: .messages,
                sender: item.sender,
                receivedAt: "2026-11-05T02:00:00Z",
                text: "您尾号6688的信用卡本期账单，到期还款日11月19日。"
            ))
            #expect(parsed?.issuerKey == item.expectedKey, "Sender \(item.sender) should map to \(item.expectedKey)")
        }

        // 1b. Extended punctuation, ISO/slash/dot dates, fullwidth parens around last4, and year guard
        let colonAndParens = try #require(CardBillingCycleSMSParser.parse(makeSource(
            kind: .messages,
            sender: "95599",
            receivedAt: "2026-11-01T02:00:00Z",
            text: "您卡号尾号（6688）信用卡账单日：15日，到期还款日：11月15日。"
        )))
        #expect(colonAndParens.last4 == "6688")
        #expect(colonAndParens.statementDay == 15)
        #expect(colonAndParens.resolvedDueDate == CivilDate(year: 2026, month: 11, day: 15))

        let isoDate = try #require(CardBillingCycleSMSParser.parse(makeSource(
            kind: .messages,
            sender: "95555",
            receivedAt: "2026-11-01T02:00:00Z",
            text: "您尾号2849信用卡本期账单最后还款日为2026-11-19。"
        )))
        #expect(isoDate.resolvedDueDate == CivilDate(year: 2026, month: 11, day: 19))

        let slashDate = try #require(CardBillingCycleSMSParser.parse(makeSource(
            kind: .messages,
            sender: "95558",
            receivedAt: "2026-11-01T02:00:00Z",
            text: "您尾号5616信用卡本期账单到期还款日11/19。"
        )))
        #expect(slashDate.resolvedDueDate == CivilDate(year: 2026, month: 11, day: 19))

        // Calendar year after `信用卡` must NEVER be parsed as card last4.
        #expect(CardBillingCycleSMSParser.parse(makeSource(
            kind: .messages,
            sender: "95555",
            receivedAt: "2026-12-01T02:00:00Z",
            text: "您的信用卡2026年12月账单已出，到期还款日为2027-01-15。"
        )) == nil)

        // 1c. Installment exclusions never overwrite dueRule
        for kw in ["账单分期", "现金分期", "消费分期", "分期还款", "首期到期还款日"] {
            let sms = makeSource(
                kind: .messages,
                sender: "95511",
                receivedAt: "2026-12-10T02:00:00Z",
                text: "您尾号5511信用卡\(kw)办理成功，到期还款日为每月20日。"
            )
            #expect(CardBillingCycleSMSParser.parse(sms) == nil, "Should exclude installment keyword \(kw)")
        }

        // 1d. Credit vs debit matching + observedDueDate non-regression + silent confirmation report & no stale user toggle
        let db = try DatabaseContainer(inMemory: true)
        let wallet = WalletRepository(container: db)
        let pabDebit = try wallet.saveHolding(HoldingRecord(
            id: "pab-debit-5511", kind: .card, institution: "平安银行", name: "平安借记卡", cardType: .debit, last4: "5511"
        ))
        var pabCredit = HoldingRecord(
            id: "pab-credit-5511", kind: .card, institution: "平安银行", name: "平安好车主卡", cardType: .credit, last4: "5511"
        )
        pabCredit.billingCycle = CardBillingCycle(statementDay: 5, dueRule: .fixedDay(25))
        pabCredit.annualFee = CardAnnualFee(
            policy: .charged,
            amountMinorUnits: 30_000,
            billingDate: CivilDate(year: 2027, month: 3, day: 1)
        )
        pabCredit = try wallet.saveHolding(pabCredit)

        let decBill = makeSource(
            id: "pab-dec",
            kind: .messages,
            sender: "95511",
            receivedAt: "2026-12-06T02:00:00Z",
            text: "您尾号5511的信用卡本期账单，到期还款日为2027-01-25。"
        )
        let report1 = try CardBillingCycleSMSParser.syncHoldingsReport(from: [decBill], walletRepository: wallet)
        #expect(report1.didPersistAnyHolding)
        #expect(report1.persistedHoldingIds == [pabCredit.id])
        #expect(report1.visibleChanges.isEmpty) // matches existing fixedDay(25)
        // Debit card remained untouched.
        let reloadedDebit = try #require(try wallet.fetchHoldings().first { $0.id == pabDebit.id })
        #expect(reloadedDebit.billingCycle == nil)

        // User still holding stale `pabCredit` snapshot (before silent confirmation bumped lastSyncedSourceAt)
        // can toggle repayment paid without WriteConflict.stale("metadata_json"), while a real concurrent
        // user metadata change from an outdated base still rejects stale overwrites.
        var paidDraft = pabCredit
        paidDraft.billingCycle?.setPaidForCurrentCycle(true, asOf: CivilDate(year: 2027, month: 1, day: 10))
        let afterPaid = try wallet.saveHolding(paidDraft, basedOn: pabCredit, now: "2027-01-10T02:00:00Z")
        #expect(afterPaid.billingCycle?.paidForDueDate == CivilDate(year: 2027, month: 1, day: 25))
        #expect(afterPaid.billingCycle?.lastSyncedSourceAt == decBill.receivedAt)

        // Another silent confirmation SMS bumps `lastSyncedSourceAt` again; toggling annualFee based on `afterPaid` succeeds.
        let secondSilent = makeSource(
            id: "sms-pab-bill-2",
            kind: .messages,
            sender: "95511",
            receivedAt: "2027-01-10T02:03:00Z",
            text: "[平安银行]您尾号5511信用卡账单已出，到期还款日：1月25日。"
        )
        _ = try CardBillingCycleSMSParser.syncHoldingsReport(from: [secondSilent], walletRepository: wallet)
        var feeDraft = afterPaid
        feeDraft.annualFee?.setWaivedForCurrentCycle(true, asOf: CivilDate(year: 2027, month: 1, day: 10))
        let afterFee = try wallet.saveHolding(feeDraft, basedOn: afterPaid, now: "2027-01-10T02:05:00Z")
        #expect(afterFee.annualFee?.waivedForBillingDate == CivilDate(year: 2027, month: 3, day: 1))
        #expect(afterFee.billingCycle?.paidForDueDate == CivilDate(year: 2027, month: 1, day: 25))
        #expect(afterFee.billingCycle?.lastSyncedSourceAt == secondSilent.receivedAt)

        // Late-arriving older bill SMS (2026-12-25) must NOT regress observedDueDate backward from 2027-01-25.
        let olderBillLateArrival = makeSource(
            id: "pab-nov-late",
            kind: .messages,
            sender: "95511",
            receivedAt: "2026-12-20T02:00:00Z",
            text: "您尾号5511的信用卡上期账单，到期还款日为2026-12-25。"
        )
        _ = try CardBillingCycleSMSParser.syncHoldings(from: [olderBillLateArrival], walletRepository: wallet)
        let afterLate = try #require(try wallet.fetchHoldings().first { $0.id == pabCredit.id })
        #expect(afterLate.billingCycle?.observedDueDate == CivilDate(year: 2027, month: 1, day: 25))
    }

    // MARK: - 2. CardSpendProgressNoticeParser

    @Test("Spend parser fixes shortcode delegation, debit rejection, HSBC last4 leak, HK$/prefixed-$/merchant ISO currencies, non-spend exclusions, reversals/negative amounts, WeChat Pay channel, time boundaries, and footer slicing")
    func spendProgressNoticeParserBlindSpots() throws {
        // 2a. Shortcode delegation: 95511 -> pab, 95594 -> bosc, 95574 -> nbcb
        let pabSMS = try #require(CardSpendProgressNoticeParser.parse(makeSource(
            kind: .messages,
            sender: "95511",
            receivedAt: "2026-12-20T04:00:00Z",
            text: "您尾号5511信用卡12月20日12:00消费300.00元。"
        )))
        #expect(pabSMS.issuerKey == "pab")
        #expect(pabSMS.amountMinorUnits == 30_000)

        let boscSMS = try #require(CardSpendProgressNoticeParser.parse(makeSource(
            kind: .messages,
            sender: "95594",
            receivedAt: "2026-12-20T04:00:00Z",
            text: "您尾号8811信用卡12月20日12:00消费120.00元。"
        )))
        #expect(boscSMS.issuerKey == "bosc")

        // 2b. Debit card SMS rejected & matchHolding excludes debit cards on same-last4 collision
        #expect(CardSpendProgressNoticeParser.parse(makeSource(
            kind: .messages,
            sender: "95555",
            receivedAt: "2026-12-20T04:00:00Z",
            text: "【招商银行】您尾号2849的借记卡12月20日12:00消费200.00元。"
        )) == nil)
        #expect(CardSpendProgressNoticeParser.parse(makeSource(
            kind: .messages,
            sender: "95533",
            receivedAt: "2026-12-20T04:00:00Z",
            text: "【建设银行】您尾号9043储蓄卡12月20日12:00消费200.00元。"
        )) == nil)
        let debitCard = HoldingRecord(id: "d1", kind: .card, institution: "平安银行", name: "平安借记卡", cardType: .debit, last4: "5511")
        let creditCard = HoldingRecord(id: "c1", kind: .card, institution: "平安银行", name: "平安信用卡", cardType: .credit, last4: "5511")
        #expect(CardSpendProgressNoticeParser.matchHolding(for: pabSMS, in: [debitCard, creditCard])?.id == "c1")
        #expect(CardSpendProgressNoticeParser.matchHolding(for: pabSMS, in: [debitCard]) == nil)

        // 2c. HSBC fallback never parses card last4 (`7583`) as amount and supports HK$
        let hsbcFallback = try #require(CardSpendProgressNoticeParser.parse(makeSource(
            kind: .messages,
            sender: "95366",
            receivedAt: "2026-09-13T05:50:14Z",
            text: "滙豐：9月13日卡結尾7583HKD500.00交易(CTRIP)。"
        )))
        #expect(hsbcFallback.last4 == "7583")
        #expect(hsbcFallback.currency == .hkd)
        #expect(hsbcFallback.amountMinorUnits == 50_000)

        let hsbcHKDollar = try #require(CardSpendProgressNoticeParser.parse(makeSource(
            kind: .messages,
            sender: "95366",
            receivedAt: "2026-09-13T05:50:14Z",
            text: "滙豐：9月13日卡結尾7583之HK$1,234.50交易(CAFE)。"
        )))
        #expect(hsbcHKDollar.currency == .hkd)
        #expect(hsbcHKDollar.amountMinorUnits == 123_450)

        // 2d. Currency parsing: HK$ -> .hkd, prefixed unsupported $ rejected, merchant ISO substrings preserved
        let hkdSMS = try #require(CardSpendProgressNoticeParser.parse(makeSource(
            kind: .messages,
            sender: "95555",
            receivedAt: "2026-12-20T04:00:00Z",
            text: "【招商银行】您尾号2849信用卡12月20日12:00消费HK$250.50。"
        )))
        #expect(hkdSMS.currency == .hkd)
        #expect(hkdSMS.amountMinorUnits == 25_050)

        for unsupportedPrefix in ["S$", "SG$", "NT$", "TW$", "AU$", "A$", "CA$", "C$", "NZ$", "MX$"] {
            let rejected = CardSpendProgressNoticeParser.parse(makeSource(
                kind: .messages,
                sender: "95555",
                receivedAt: "2026-12-20T04:00:00Z",
                text: "【招商银行】您尾号2849信用卡12月20日12:00消费\(unsupportedPrefix)100.00。"
            ))
            #expect(rejected == nil, "Prefixed currency \(unsupportedPrefix) must be rejected instead of matching bare $")
        }

        // Merchant names containing ISO currency substrings MUST NOT be rejected.
        for merchant in ["AUDI 4S", "BOSE AUDIO", "ACADEMY", "ARCADE", "EUROPE CAFE"] {
            let parsed = CardSpendProgressNoticeParser.parse(makeSource(
                kind: .messages,
                sender: "95533",
                receivedAt: "2026-12-20T04:00:00Z",
                text: "【建设银行】您尾号9043的龙卡信用卡12月20日12:00在\(merchant)消费150.00元。"
            ))
            #expect(parsed?.amountMinorUnits == 15_000, "Merchant \(merchant) must not trigger unsupported ISO currency exclusion")
            #expect(parsed?.currency == .cny)
        }
        // Genuine word-boundary unsupported ISO currency adjacent to amount MUST be rejected.
        #expect(CardSpendProgressNoticeParser.parse(makeSource(
            kind: .messages,
            sender: "95555",
            receivedAt: "2026-12-20T04:00:00Z",
            text: "【招商银行】您尾号2849信用卡12月20日12:00消费AUD 100.00。"
        )) == nil)

        // 2e. Non-spend exclusions vs preauth completion; reversals & negative signs never flip positive
        for nonSpend in [
            "交易类型：尾号7031信用卡预授权\n交易金额：500.00人民币",
            "交易类型：尾号7031信用卡预授权撤销\n交易金额：500.00人民币",
            "【招商银行】您尾号2849信用卡12月20日取现1000.00元。",
            "【招商银行】您尾号2849信用卡12月20日提现500.00元。",
            "【招商银行】您尾号2849信用卡12月20日扣除年费3600.00元。",
            "交易类型：自动还款(尾号7031信用卡)\n交易金额：2000.00人民币",
            "【工商银行】您尾号2861信用卡12月20日溢缴款转出500.00元。",
        ] {
            #expect(CardSpendProgressNoticeParser.parse(makeSource(
                kind: .wxOfficial, sender: "招商银行信用卡", receivedAt: "2026-12-20T04:00:00Z", text: nonSpend
            )) == nil, "Non-spend notice must be rejected: \(nonSpend)")
        }

        let negStructured = try #require(CardSpendProgressNoticeParser.parse(makeSource(
            kind: .wxOfficial,
            sender: "兴业银行信用卡",
            receivedAt: "2026-12-20T04:00:00Z",
            text: "交易时间：12月20日12点00分00秒\n交易类型：消费(尾号7031信用卡)\n交易金额：-500.00人民币"
        )))
        #expect(negStructured.direction == .refund)
        #expect(negStructured.signedAmountMinorUnits == -50_000)

        for reversalVerb in ["冲正", "退回", "撤消", "撤销"] {
            let rev = try #require(CardSpendProgressNoticeParser.parse(makeSource(
                kind: .messages,
                sender: "95555",
                receivedAt: "2026-12-20T04:00:00Z",
                text: "【招商银行】您尾号2849信用卡12月20日12:00\(reversalVerb)200.00元。"
            )))
            #expect(rev.direction == .refund, "\(reversalVerb) must resolve to .refund")
            #expect(rev.signedAmountMinorUnits == -20_000)
        }

        // 2f. WeChat Pay official notice resolves channel.method == .weChat
        let wxPayNotice = try #require(CardSpendProgressNoticeParser.parse(makeSource(
            kind: .wxOfficial,
            streamKey: "wxdb:gh_3dfda90e39d6",
            sender: "微信支付",
            receivedAt: "2026-12-26T12:56:28.000Z",
            text: "[链接] 已支付¥500.00 — 使用兴业银行信用卡(7031)支付¥500.00"
        )))
        #expect(wxPayNotice.channel.method == .weChat)
        #expect(wxPayNotice.channel.matches("微信支付", card: creditCard))
        #expect(wxPayNotice.channel.matches("线上", card: creditCard))
        #expect(!wxPayNotice.channel.matches("支付宝", card: creditCard))

        // 2g. Reverse month-boundary dayOnlyTimeRegex (Dec 31 receiving `01日00:00` -> Jan 1 next year)
        //     and midnight rollback in timeOnlyRegex (`00:00:10` receiving `23:59` -> previous civil day)
        let reverseMonth = try #require(CardSpendProgressNoticeParser.parse(makeSource(
            kind: .messages,
            sender: "95561",
            receivedAt: "2026-12-31T15:59:55.000Z", // 2026-12-31 23:59:55 CST
            text: "【兴业银行】您信用卡6504北京时间01日00:00消费100.00人民币。"
        )))
        #expect(reverseMonth.occurredDay == CivilDate(year: 2027, month: 1, day: 1))

        let midnightRollback = try #require(CardSpendProgressNoticeParser.parse(makeSource(
            kind: .messages,
            sender: "95555",
            receivedAt: "2026-12-22T16:00:10.000Z", // 2026-12-23 00:00:10 CST
            text: "【招商银行】您尾号2849信用卡23:59消费188.00元。"
        )))
        #expect(midnightRollback.occurredDay == CivilDate(year: 2026, month: 12, day: 22))

        // 2h. Promotional footer AFTER `可用额度`/`点击` must NOT drop a genuine large spend notice
        let withPromoFooter = try #require(CardSpendProgressNoticeParser.parse(makeSource(
            kind: .messages,
            sender: "95561",
            receivedAt: "2026-12-20T04:00:00Z",
            text: "【兴业银行】您信用卡6504 20日12:00消费8800.00人民币，可用额度21200.00元。点击t.cib.com.cn可申请办理账单分期、分期还款，消费满5000笔笔返，消费达标领好礼，拒收请回复R"
        )))
        #expect(withPromoFooter.direction == .spend)
        #expect(withPromoFooter.amountMinorUnits == 880_000)
    }

    // MARK: - 3. CardSpendEligibility, Enrollment Backfill & ParticipationModels

    @Test("SpendChannelEvidence handles 网上交易 and POS word boundaries; nil enrollmentMode enforces signup; v9 backfills enrollment_confirmed_at")
    func eligibilityAndEnrollmentConfirmationBackfill() throws {
        let card = HoldingRecord(id: "c1", kind: .card, institution: "招商银行", name: "测试卡", cardType: .credit, last4: "2849")
        #expect(SpendChannelEvidence(transaction: "交易类型：网上交易", merchant: "ORACLE HK").method == .online)
        #expect(SpendChannelEvidence(transaction: "交易类型：网上交易", merchant: "ORACLE HK").matches("线上", card: card))
        #expect(SpendChannelEvidence(transaction: "消费", merchant: "支付宝-POST COFFEE").method == .alipay)
        #expect(SpendChannelEvidence(transaction: "消费", merchant: "HOTEL DEPOSIT").method == .unknown)
        #expect(SpendChannelEvidence(transaction: "境内POS刷卡", merchant: "商场").method == .offline)

        // enrollmentMode == nil must behave like .unknown (require confirmed signup), NOT bypass validation.
        let offerNilMode = OfferRecord(
            id: "offer-nil-mode",
            issuer: "招商银行",
            title: "消费达标",
            benefit: "奖励",
            category: .taskCampaign,
            planningRules: OfferPlanningRules(
                enrollmentMode: nil,
                enrollmentCycle: .monthly,
                tiers: [SpendTier(threshold: ScaledQuantity(minorUnits: 100_000, unit: .cny), reward: "奖")]
            ),
            trackingState: .explicitTracked,
            publishedAt: "2026-12-01T00:00:00Z"
        )
        let notice = ParsedCardSpendNotice(
            last4: "2849",
            issuerKey: "cmb",
            direction: .spend,
            amountMinorUnits: 50_000,
            currency: .cny,
            merchantLabel: "示例商户",
            occurredDay: CivilDate(year: 2026, month: 12, day: 20),
            occurredTimestamp: "2026-12-20T10:00:00Z",
            hasExactTimeOfDay: true
        )
        let unenrolledPart = ParticipationRecord(
            offerId: offerNilMode.id,
            periodKey: "2026-12",
            subjectHoldingId: card.id,
            enrollmentState: .notEnrolled,
            trackingEnabled: true,
            createdAt: "2026-12-01T00:00:00Z"
        )
        #expect(!unenrolledPart.acceptsAutoSpend(notice, offer: offerNilMode, card: card, asOf: CivilDate(year: 2026, month: 12, day: 20)))

        // ParticipationRecord.init with .enrolled defaults enrollmentConfirmedAt to createdAt
        var enrolledPart = ParticipationRecord(
            offerId: offerNilMode.id,
            periodKey: "2026-12",
            subjectHoldingId: card.id,
            enrollmentState: .enrolled,
            trackingEnabled: true,
            createdAt: "2026-12-05T00:00:00Z"
        )
        #expect(enrolledPart.enrollmentConfirmedAt == "2026-12-05T00:00:00Z")
        #expect(enrolledPart.acceptsAutoSpend(notice, offer: offerNilMode, card: card, asOf: CivilDate(year: 2026, month: 12, day: 20)))

        // setPeriodEnrollment(.enrolled) fills nil enrollmentConfirmedAt even when already .enrolled
        enrolledPart.enrollmentConfirmedAt = nil
        enrolledPart.setPeriodEnrollment(.enrolled, at: "2026-12-10T00:00:00Z")
        #expect(enrolledPart.enrollmentConfirmedAt == "2026-12-10T00:00:00Z")

        // v9 migration backfills pre-existing v8 DB rows where enrollment_state = 'enrolled' and enrollment_confirmed_at IS NULL
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("v9-backfill-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        let dbURL = tmpDir.appendingPathComponent("legacy.sqlite")

        do {
            let db = try DatabaseContainer(databaseURL: dbURL)
            // Simulate a DB that had already run v8 (so v9 hasn't run yet) with a legacy NULL enrollment_confirmed_at row.
            try db.writer.write { rawDB in
                try rawDB.execute(sql: "DELETE FROM grdb_migrations WHERE identifier = 'v9_backfill_enrollment_confirmation_time'")
                try rawDB.execute(sql: """
                    INSERT INTO participations (
                        id, offer_id, period_key, subject_holding_id, enrollment_state, enrollment_confirmed_at,
                        enrollment_locked, tracking_enabled, tracking_source, tracking_generation, reminder_level,
                        occurrence_states_json, personal_reminders_json, quota_use_ids_json, logs_json, source_ids_json, created_at
                    ) VALUES (
                        'legacy-enrolled', 'offer-x', '2026-12', 'c1', 'enrolled', NULL,
                        1, 1, 'explicit', 1, 'off', '{}', '[]', '[]', '[]', '[]', '2026-12-03T08:00:00.000Z'
                    )
                """)
            }
        }
        let reopened = try DatabaseContainer(databaseURL: dbURL)
        let backfilled = try reopened.writer.read { rawDB in
            try ParticipationRecord.fetchOne(rawDB, key: "legacy-enrolled")
        }
        #expect(backfilled?.enrollmentConfirmedAt == "2026-12-03T08:00:00.000Z")
    }

    // MARK: - 4. AutoSpendMatching

    @Test("AutoSpendMatching bounds date-only matching by time window, rejects conflicting wallets, and honors soft-deleted tombstones")
    func autoSpendMatchingBlindSpots() throws {
        let day = CivilDate(year: 2026, month: 12, day: 23)
        let db = try DatabaseContainer(inMemory: true)
        let wallet = WalletRepository(container: db)
        let offers = OfferRepository(container: db)
        let sources = SourceRepository(container: db)

        let card = try wallet.saveHolding(HoldingRecord(
            id: "card-ccb", kind: .card, institution: "中国建设银行", name: "大山白", cardType: .credit, last4: "9043"
        ))
        let offer = try offers.insertOffer(OfferRecord(
            id: "offer-ccb",
            issuer: "中国建设银行",
            title: "建行消费任务",
            benefit: "奖励",
            category: .taskCampaign,
            planningRules: OfferPlanningRules(
                enrollmentMode: EnrollmentMode.none,
                enrollmentCycle: .monthly,
                tiers: [SpendTier(threshold: ScaledQuantity(minorUnits: 500_000, unit: .cny), reward: "奖")]
            ),
            trackingState: .explicitTracked,
            publishedAt: "2026-12-01T00:00:00Z"
        ))
        let part = try wallet.enableTrackingAndReminders(
            offerId: offer.id, periodKey: "2026-12", subjectHoldingId: card.id, now: "2026-12-01T00:00:00Z"
        )

        // 4a. Morning date-only SMS (09:00 CST) vs afternoon WeChat notice (14:00 CST) for same ¥20 -> BOTH counted (NOT merged).
        let morningSMS = makeSource(
            id: "morning-sms", kind: .messages, streamKey: "sms:95533", sender: "95533",
            receivedAt: "2026-12-23T01:00:00.000Z", // 09:00 CST
            text: "【建设银行】您尾号9043的龙卡信用卡12月23日消费20.00元。"
        )
        let afternoonWX = makeSource(
            id: "afternoon-wx", kind: .wxOfficial, streamKey: "wxdb:ccb", sender: "中国建设银行",
            receivedAt: "2026-12-23T06:00:00.000Z", // 14:00 CST
            text: "交易时间：12月23日 14:00\n交易类型：尾号9043信用卡消费\n交易金额：20.00元"
        )
        // 4b. Same-minute conflicting wallets: Alipay SMS vs WeChat Pay official notice for ¥50 -> BOTH counted!
        let alipaySMS = makeSource(
            id: "alipay-sms", kind: .messages, streamKey: "sms:95533", sender: "95533",
            receivedAt: "2026-12-23T07:10:00.000Z", // 15:10 CST
            text: "【建设银行】您尾号9043的龙卡信用卡12月23日在支付宝-便利店消费50.00元。"
        )
        let wechatPayNotice = makeSource(
            id: "wxpay-50", kind: .wxOfficial, streamKey: "wxdb:gh_3dfda90e39d6", sender: "微信支付",
            receivedAt: "2026-12-23T07:10:05.000Z", // 15:10:05 CST
            text: "[链接] 已支付¥50.00 — 使用中国建设银行信用卡(9043)支付¥50.00"
        )
        for src in [morningSMS, afternoonWX, alipaySMS, wechatPayNotice] {
            _ = try sources.captureSource(src)
        }
        _ = try CardSpendProgressNoticeParser.syncParticipations(
            from: [morningSMS, afternoonWX, alipaySMS, wechatPayNotice],
            walletRepository: wallet,
            referenceDate: day,
            now: "2026-12-23T08:00:00Z"
        )
        let afterFour = try #require(try wallet.fetchParticipation(offerId: offer.id, periodKey: "2026-12", subjectHoldingId: card.id))
        let summaryFour = BalanceCalculator.progressSummary(from: afterFour.logs)
        #expect(summaryFour.appliedDeltas.count == 4)
        #expect(summaryFour.effectiveTotal?.minorUnits == 14_000) // 20 + 20 + 50 + 50 = 140

        // 4c. Soft-deleted auto-spend tombstone prevents delayed second-channel notice from resurrecting the swipe!
        let swipeSMS = makeSource(
            id: "del-sms", kind: .messages, streamKey: "sms:95533", sender: "95533",
            receivedAt: "2026-12-23T09:00:02.000Z",
            text: "【建设银行】您尾号9043的龙卡信用卡12月23日17:00在商户A消费300.00元。"
        )
        let swipeWX = makeSource(
            id: "del-wx", kind: .wxOfficial, streamKey: "wxdb:ccb", sender: "中国建设银行",
            receivedAt: "2026-12-23T09:00:05.000Z",
            text: "交易时间：12月23日 17:00\n交易类型：尾号9043信用卡消费\n交易金额：300.00元\n交易商户：商户A"
        )
        _ = try sources.captureSource(swipeSMS)
        _ = try sources.captureSource(swipeWX)
        let firstCommit = try CardSpendProgressNoticeParser.syncParticipations(
            from: [swipeSMS], walletRepository: wallet, referenceDate: day, now: "2026-12-23T09:01:00Z"
        )
        let snapID = try #require(firstCommit.first?.appliedSnapshots.first?.id)
        _ = try wallet.softDeleteProgressSnapshot(
            participationId: part.id, snapshotId: snapID, asOf: day, now: "2026-12-23T09:02:00Z"
        )
        // Second-channel notice arrives after user deleted the swipe -> MUST NOT resurrect!
        let secondCommit = try CardSpendProgressNoticeParser.syncParticipations(
            from: [swipeWX], walletRepository: wallet, referenceDate: day, now: "2026-12-23T09:03:00Z"
        )
        #expect(secondCommit.isEmpty)
        let afterTombstone = try #require(try wallet.fetchParticipation(offerId: offer.id, periodKey: "2026-12", subjectHoldingId: card.id))
        let finalSummary = BalanceCalculator.progressSummary(from: afterTombstone.logs)
        #expect(finalSummary.effectiveTotal?.minorUnits == 14_000) // Still 140, NOT 440!
        let tomb = try #require(afterTombstone.logs.first { $0.id == snapID })
        #expect(tomb.deletedAt != nil)
        #expect(Set((tomb.spendEvidence ?? []).map(\.sourceId)) == ["del-sms", "del-wx"])
    }

    // MARK: - 5. Rolling Pools, Backdated Uses, Airline Pruning, Monthly Rollover, FieldEdits & Holding Lifecycle

    @Test("Multi-card shared rolling pools isolate per-card batches, migrate legacy single-card batches, reject orphaned pools, and handle backdated FIFO redemptions")
    func multiCardRollingPoolsAndBackdatedFIFO() throws {
        let db = try DatabaseContainer(inMemory: true)
        let wallet = WalletRepository(container: db)
        let offers = OfferRepository(container: db)

        let cardA = try wallet.saveHolding(HoldingRecord(id: "card-a", kind: .card, institution: "中信银行", name: "卡A", cardType: .credit, last4: "1111"))
        let cardB = try wallet.saveHolding(HoldingRecord(id: "card-b", kind: .card, institution: "中信银行", name: "卡B", cardType: .credit, last4: "2222"))
        let tiers = [
            SpendTier(threshold: ScaledQuantity(minorUnits: 200_000, unit: .cny), reward: "1点", highestOnly: true, rewardQuantity: ScaledQuantity(minorUnits: 100, unit: .points)),
            SpendTier(threshold: ScaledQuantity(minorUnits: 600_000, unit: .cny), reward: "3点", highestOnly: true, rewardQuantity: ScaledQuantity(minorUnits: 300, unit: .points)),
        ]
        let offer = try offers.insertOffer(OfferRecord(
            id: "offer-shared", issuer: "中信银行", title: "36+1", benefit: "点数", category: .taskCampaign,
            planningRules: OfferPlanningRules(enrollmentMode: EnrollmentMode.none, enrollmentCycle: .monthly, tiers: tiers),
            trackingState: .explicitTracked, publishedAt: "2026-12-01T00:00:00Z"
        ))

        let rule = RollingExpiryRule(grantSchedule: .nextMonthOnDay(1), expirySchedule: .nextMonthDay(5), unit: .points)
        let sharedPool = EntitlementRecord(
            id: "pool-shared", family: .allowancePool, issuer: "中信银行", title: "共享36+1", valueDisplay: "0点",
            linkedHoldingIds: [cardA.id, cardB.id], linkedOfferId: offer.id,
            rewardMetadata: RewardMetadata(rollingExpiryRule: rule)
        )
        // Formerly limited orphaned pool must NEVER absorb points.
        let orphanedPool = EntitlementRecord(
            id: "pool-orphan", family: .allowancePool, issuer: "中信银行", title: "已解绑池", valueDisplay: "0点",
            linkedHoldingIds: [], allowanceEligibility: .limitedToLinkedHoldings, linkedOfferId: offer.id,
            rewardMetadata: RewardMetadata(allowanceEligibility: .limitedToLinkedHoldings, rollingExpiryRule: rule),
            unlinkedHoldingIds: ["card-old"]
        )
        // Legacy single-card pool with old unscoped batchID must migrate seamlessly.
        let legacyPool = EntitlementRecord(
            id: "pool-legacy", family: .allowancePool, issuer: "中信银行", title: "旧单卡池", valueDisplay: "1点",
            linkedHoldingIds: [cardA.id], linkedOfferId: offer.id,
            buckets: [EntitlementBucket(
                label: "12月达标", quantity: ScaledQuantity(minorUnits: 100, unit: .points),
                availableFrom: CivilDate(year: 2027, month: 1, day: 1), expiresAt: CivilDate(year: 2027, month: 2, day: 5),
                kind: .redeemableExpiry, batchID: "spend:\(offer.id):2026-12"
            )],
            rewardMetadata: RewardMetadata(rollingExpiryRule: rule),
            logs: [EntitlementLogEntry(
                originKey: "rolling-grant:spend:\(offer.id):2026-12", kind: .grant, deltaMinorUnits: 100, unit: .points,
                effectiveAt: "2027-01-01T00:00:00Z", origin: .official, createdAt: "2026-12-10T00:00:00Z"
            )]
        )
        _ = try wallet.grantEntitlements([sharedPool, orphanedPool, legacyPool])

        let pA = try wallet.enableTrackingAndReminders(offerId: offer.id, periodKey: "2026-12", subjectHoldingId: cardA.id, now: "2026-12-01T00:00:00Z")
        let pB = try wallet.enableTrackingAndReminders(offerId: offer.id, periodKey: "2026-12", subjectHoldingId: cardB.id, now: "2026-12-01T00:00:00Z")

        _ = try wallet.recordManualProgressWithRewards(
            ProgressSnapshot(label: "A", value: ScaledQuantity(minorUnits: 600_000, unit: .cny), progressKind: .total, cutoffDate: CivilDate(year: 2026, month: 12, day: 15), origin: .manualMac, createdAt: "2026-12-15T10:00:00Z"),
            basedOn: pA, asOf: CivilDate(year: 2026, month: 12, day: 15), now: "2026-12-15T10:00:00Z"
        )
        _ = try wallet.recordManualProgressWithRewards(
            ProgressSnapshot(label: "B", value: ScaledQuantity(minorUnits: 200_000, unit: .cny), progressKind: .total, cutoffDate: CivilDate(year: 2026, month: 12, day: 16), origin: .manualMac, createdAt: "2026-12-16T10:00:00Z"),
            basedOn: pB, asOf: CivilDate(year: 2026, month: 12, day: 16), now: "2026-12-16T10:00:00Z"
        )

        let updatedShared = try #require(try wallet.fetchEntitlement(id: sharedPool.id))
        #expect(Set(updatedShared.buckets.compactMap(\.batchID)) == [
            "spend:\(offer.id):2026-12:card-a",
            "spend:\(offer.id):2026-12:card-b",
        ])
        #expect(updatedShared.resolvedRollingBatches(asOf: CivilDate(year: 2027, month: 1, day: 2)).activeTotalMinorUnits == 400)

        let updatedOrphan = try #require(try wallet.fetchEntitlement(id: orphanedPool.id))
        #expect(updatedOrphan.buckets.isEmpty)

        let updatedLegacy = try #require(try wallet.fetchEntitlement(id: legacyPool.id))
        #expect(updatedLegacy.buckets.map(\.batchID) == ["spend:\(offer.id):2026-12:card-a"])
        #expect(updatedLegacy.buckets.first?.quantity.minorUnits == 300)

        // Backdated FIFO validation + syncRollingPoolExpiry uses `today` (from `now`), NOT `effectiveDay`!
        let fifoPool = EntitlementRecord(
            id: "pool-fifo", family: .allowancePool, issuer: "中信银行", title: "补录测试", valueDisplay: "6点",
            buckets: [
                EntitlementBucket(label: "11月", quantity: ScaledQuantity(minorUnits: 300, unit: .points),
                                  availableFrom: CivilDate(year: 2026, month: 12, day: 1), expiresAt: CivilDate(year: 2027, month: 1, day: 5),
                                  kind: .redeemableExpiry, batchID: "b-nov"),
                EntitlementBucket(label: "12月", quantity: ScaledQuantity(minorUnits: 300, unit: .points),
                                  availableFrom: CivilDate(year: 2027, month: 1, day: 1), expiresAt: CivilDate(year: 2027, month: 2, day: 5),
                                  kind: .redeemableExpiry, batchID: "b-dec"),
            ],
            rewardMetadata: RewardMetadata(rollingExpiryRule: rule)
        )
        _ = try wallet.grantEntitlements([fifoPool])

        // Step 1: On Jan 2, record 3 pts use (consumes all of Nov batch under FIFO).
        _ = try wallet.recordEntitlementUse(
            entitlementId: fifoPool.id,
            entry: EntitlementLogEntry(id: "u-jan2", kind: .use, deltaMinorUnits: -300, unit: .points, effectiveAt: "2027-01-02T10:00:00Z", origin: .manualMac, createdAt: "2027-01-02T10:00:00Z"),
            now: "2027-01-02T10:00:00Z"
        )
        // Step 2: On Jan 15 (Nov batch already expired!), backdate a 2-pt use to Dec 20.
        // Chronological FIFO: Dec 20 eats 2 from Nov (rem 1), Jan 2 eats 1 from Nov + 2 from Dec (rem 1 in Dec) -> VALID!
        let afterBackdate = try wallet.recordEntitlementUse(
            entitlementId: fifoPool.id,
            entry: EntitlementLogEntry(id: "u-dec20", kind: .use, deltaMinorUnits: -200, unit: .points, effectiveAt: "2026-12-20T10:00:00Z", origin: .manualMac, createdAt: "2027-01-15T10:00:00Z"),
            now: "2027-01-15T10:00:00Z"
        )
        #expect(afterBackdate.effectivePoolBalance(asOf: CivilDate(year: 2027, month: 1, day: 15))?.minorUnits == 100)
        // expiresAt must reflect today (2027-02-05), NOT the already-expired 2027-01-05!
        #expect(afterBackdate.expiresAt == "2027-02-05")

        // Step 3: Backdating another 2 pts to Dec 21 would overdraft Jan 2 (only 1 pt left in Dec) -> MUST throw!
        #expect(throws: WriteConflict.invalidQuantity) {
            try wallet.recordEntitlementUse(
                entitlementId: fifoPool.id,
                entry: EntitlementLogEntry(id: "u-dec21-over", kind: .use, deltaMinorUnits: -200, unit: .points, effectiveAt: "2026-12-21T10:00:00Z", origin: .manualMac, createdAt: "2027-01-15T10:05:00Z"),
                now: "2027-01-15T10:05:00Z"
            )
        }
    }

    @Test("Airline refresh prunes past qualifying buckets & cutoff; monthly rollover evaluates per-card fit and ignores quarterly keys; FieldEdits preserves earliest enrollment & unions spendEvidence")
    func airlinePruningMonthlyRolloverAndFieldEdits() throws {
        let db = try DatabaseContainer(inMemory: true)
        let wallet = WalletRepository(container: db)
        let offers = OfferRepository(container: db)

        // 5a. Airline refresh prunes past qualifying buckets & cutoff in account timezone
        let pastDay = CivilDate(year: 2026, month: 5, day: 31)
        let futureDay = CivilDate(year: 2026, month: 12, day: 31)
        let air = EntitlementRecord(
            id: "air-prune", family: .pointsMilesAccount, issuer: "中国国航", title: "凤凰知音", valueDisplay: "10000里程",
            buckets: [
                EntitlementBucket(label: "旧定级里程", quantity: ScaledQuantity(minorUnits: 50_000, unit: .miles), expiresAt: pastDay, kind: .qualifyingMilesRolloff),
                EntitlementBucket(label: "旧定级航段", quantity: ScaledQuantity(minorUnits: 200, unit: .count), expiresAt: pastDay, kind: .qualifyingSegmentsRolloff),
                EntitlementBucket.evaluationCutoff(label: "旧考核日", expiresAt: pastDay),
                EntitlementBucket(label: "未来定级里程", quantity: ScaledQuantity(minorUnits: 80_000, unit: .miles), expiresAt: futureDay, kind: .qualifyingMilesRolloff),
            ],
            airlineMetadata: AirlineMetadata(programName: "凤凰知音", qualifyingEvaluationCutoff: pastDay, accountTimeZone: "Asia/Shanghai"),
            createdAt: "2026-05-01T00:00:00Z"
        )
        _ = try wallet.grantEntitlements([air], now: "2026-05-01T00:00:00Z")
        let refreshedAir = try wallet.recordAirlineRefresh(
            basedOn: try #require(try wallet.fetchEntitlement(id: air.id)),
            verifiedMetadata: AirlineMetadata(programName: "凤凰知音", qualifyingEvaluationCutoff: pastDay, accountTimeZone: "Asia/Shanghai"),
            availableMiles: ScaledQuantity(minorUnits: 1_000_000, unit: .miles),
            now: "2026-06-05T02:00:00Z"
        )
        #expect(refreshedAir.airlineMetadata.qualifyingEvaluationCutoff == nil)
        #expect(refreshedAir.buckets.map(\.label) == ["未来定级里程"])

        // 5b. Monthly spend rollover: per-card fit check + reject quarterly `YYYY-Q#` keys
        _ = try wallet.updateUserProfile(catalogInitialized: true)
        let mcCard = try wallet.saveHolding(HoldingRecord(
            id: "mc-card", kind: .card, institution: "兴业银行", name: "兴青年万事达", network: .mastercard, cardType: .credit, last4: "7031"
        ))
        let visaCard = try wallet.saveHolding(HoldingRecord(
            id: "visa-card", kind: .card, institution: "兴业银行", name: "兴业Visa", network: .visa, cardType: .credit, last4: "7032"
        ))
        let mcOffer = try offers.insertOffer(OfferRecord(
            id: "offer-mc-monthly", issuer: "兴业银行", title: "万事达月刷", benefit: "点数",
            category: .taskCampaign, deadline: "2027-06-30",
            fitPredicate: FitPredicate(
                clauses: [SingleCardClause(bank: "兴业银行", cardType: .credit, network: .mastercard)],
                exclusions: ["Visa"]
            ),
            planningRules: OfferPlanningRules(
                enrollmentMode: EnrollmentMode.none, enrollmentCycle: .monthly,
                tiers: [SpendTier(threshold: ScaledQuantity(minorUnits: 200_000, unit: .cny), reward: "1点")],
                resetsSpendMonthly: true
            ),
            trackingState: .explicitTracked, publishedAt: "2026-12-01T00:00:00Z"
        ))
        let otherBankCard = try wallet.saveHolding(HoldingRecord(
            id: "cmb-card", kind: .card, institution: "招商银行", name: "招行白金", network: .mastercard, cardType: .credit, last4: "7034"
        ))
        // Seed Dec monthly on mcCard, excluded visaCard, and otherBankCard, plus a stopped quarterly `2026-Q4` on mcCard (which sorts > "2026-12" in ASCII!)
        _ = try wallet.enableTrackingAndReminders(offerId: mcOffer.id, periodKey: "2026-12", subjectHoldingId: mcCard.id, now: "2026-12-01T00:00:00Z")
        _ = try wallet.enableTrackingAndReminders(offerId: mcOffer.id, periodKey: "2026-12", subjectHoldingId: visaCard.id, now: "2026-12-01T00:00:00Z")
        _ = try wallet.enableTrackingAndReminders(offerId: mcOffer.id, periodKey: "2026-12", subjectHoldingId: otherBankCard.id, now: "2026-12-01T00:00:00Z")
        try db.writer.write { rawDB in
            try ParticipationRecord(
                offerId: mcOffer.id, periodKey: "2026-Q4", subjectHoldingId: mcCard.id,
                trackingEnabled: false, trackingSource: .stopped, createdAt: "2026-10-01T00:00:00Z"
            ).insert(rawDB)
        }
        // Quarterly-only card must NOT seed a monthly plan
        let qOnlyCard = try wallet.saveHolding(HoldingRecord(
            id: "mc-q-only", kind: .card, institution: "兴业银行", name: "季卡万事达", network: .mastercard, cardType: .credit, last4: "7033"
        ))
        _ = try wallet.enableTrackingAndReminders(offerId: mcOffer.id, periodKey: "2026-Q4", subjectHoldingId: qOnlyCard.id, now: "2026-10-01T00:00:00Z")

        let jan2027 = try #require(ISO8601Timestamp.date(from: "2027-01-02T04:00:00Z"))
        let seededCount = try wallet.prepareMonthlyCardPeriods(at: jan2027)
        #expect(seededCount == 1)
        let janParts = try wallet.fetchParticipations(offerId: mcOffer.id).filter { $0.periodKey == "2027-01" }
        #expect(janParts.map(\.subjectHoldingId) == [mcCard.id]) // visaCard rejected by per-card fit; qOnlyCard rejected as quarterly!

        // 5c. FieldEdits: consolidateParticipation earliest enrollmentConfirmedAt & mergeProgressLogs spendEvidence union
        var p1 = ParticipationRecord(offerId: "o", periodKey: "2026-12", enrollmentState: .enrolled, enrollmentConfirmedAt: "2026-12-10T00:00:00Z", createdAt: "2026-12-01T00:00:00Z")
        let p2 = ParticipationRecord(offerId: "o", periodKey: "2026-12", enrollmentState: .enrolled, enrollmentConfirmedAt: "2026-12-02T00:00:00Z", createdAt: "2026-12-01T00:00:00Z")
        #expect(LocalMerge.consolidateParticipation(p1, p2).enrollmentConfirmedAt == "2026-12-02T00:00:00Z")
        p1.enrollmentConfirmedAt = nil
        #expect(LocalMerge.consolidateParticipation(p1, p2).enrollmentConfirmedAt == "2026-12-02T00:00:00Z")

        var snapA = ProgressSnapshot(originKey: "auto-spend:messages:c:2026-12:s1", label: "A", value: ScaledQuantity(minorUnits: 10_000, unit: .cny), progressKind: .delta, cutoffDate: CivilDate(year: 2026, month: 12, day: 10), origin: .official, sourceId: "s1", createdAt: "2026-12-10T04:00:00Z")
        snapA.spendEvidence = [AutoSpendEvidence(sourceId: "s1", kind: .messages, stream: nil, snapshot: snapA, notice: nil)]
        var snapB = snapA
        snapB.spendEvidence = [AutoSpendEvidence(sourceId: "s2", kind: .wxOfficial, stream: "bank", snapshot: snapA, notice: nil)]
        let mergedLogs = LocalMerge.mergeProgressLogs([snapA], [snapB])
        #expect(mergedLogs.count == 1)
        #expect(Set((mergedLogs[0].spendEvidence ?? []).map(\.sourceId)) == ["s1", "s2"])
    }

    @Test("Holding deactivation/deletion disables card participations, prunes travel programs, guards allowance pools & notification snapshot; entitlement deletion prunes travel programs")
    func holdingAndEntitlementLifecycleGuards() throws {
        let db = try DatabaseContainer(inMemory: true)
        let wallet = WalletRepository(container: db)
        let offers = OfferRepository(container: db)
        let travelRepo = TravelBenefitRepository(container: db)

        let card1 = try wallet.saveHolding(HoldingRecord(id: "h-deact", kind: .card, institution: "招商银行", name: "停用卡", cardType: .credit, last4: "1111"))
        let card2 = try wallet.saveHolding(HoldingRecord(id: "h-del", kind: .card, institution: "招商银行", name: "删除卡", cardType: .credit, last4: "2222"))
        let activeCard = try wallet.saveHolding(HoldingRecord(id: "h-keep", kind: .card, institution: "招商银行", name: "保留卡", cardType: .credit, last4: "3333"))

        let offer = try offers.insertOffer(OfferRecord(
            id: "o-life", issuer: "招商银行", title: "活动", benefit: "奖", category: .taskCampaign,
            planningRules: OfferPlanningRules(enrollmentMode: .manual, enrollmentDeadline: "2026-12-31"),
            trackingState: .explicitTracked, publishedAt: "2026-12-01T00:00:00Z"
        ))
        _ = try wallet.enableTrackingAndReminders(offerId: offer.id, periodKey: "2026-12", subjectHoldingId: card1.id, reminderLevel: .normal, now: "2026-12-01T00:00:00Z")
        _ = try wallet.enableTrackingAndReminders(offerId: offer.id, periodKey: "2026-12", subjectHoldingId: card2.id, reminderLevel: .normal, now: "2026-12-01T00:00:00Z")
        _ = try wallet.enableTrackingAndReminders(offerId: offer.id, periodKey: "2026-12", subjectHoldingId: activeCard.id, reminderLevel: .normal, now: "2026-12-01T00:00:00Z")

        let pool1 = EntitlementRecord(
            id: "pool-deact", family: .allowancePool, issuer: "招商银行", title: "停用卡贵宾厅", valueDisplay: "6次",
            linkedHoldingIds: [card1.id],
            logs: [EntitlementLogEntry(kind: .grant, deltaMinorUnits: 600, unit: .count, effectiveAt: "2026-12-01T00:00:00Z", origin: .manualMac)]
        )
        let poolTravel = EntitlementRecord(
            id: "pool-travel-ent", family: .allowancePool, issuer: "招商银行", title: "接送机池", valueDisplay: "4次",
            linkedHoldingIds: [activeCard.id]
        )
        _ = try wallet.grantEntitlements([pool1, poolTravel])

        let prog = try travelRepo.importProgram(
            program: TravelProgramRecord(
                id: "tp-1", kind: .lounge, issuer: "招商银行", programName: "招行贵宾厅",
                linkedHoldingIds: [card1.id, card2.id, activeCard.id],
                linkedEntitlementIds: [pool1.id, poolTravel.id]
            ),
            mode: .replaceProgram
        ).program

        // Deactivate card1 (`active: true -> false`)
        var deactDraft = card1
        deactDraft.active = false
        _ = try wallet.saveHolding(deactDraft, basedOn: card1, now: "2026-12-10T00:00:00Z")

        let part1After = try #require(try wallet.fetchParticipation(offerId: offer.id, periodKey: "2026-12", subjectHoldingId: card1.id))
        #expect(!part1After.trackingEnabled)
        #expect(part1After.reminderLevel == .off)
        let pool1After = try #require(try wallet.fetchEntitlement(id: pool1.id))
        #expect(pool1After.linkedHoldingIds.isEmpty)
        #expect(pool1After.isFormerlyLimitedAllowancePool)

        // EvidenceGuard also rejects a pool whose linkedHoldingIds are all inactive even if still linked in memory
        let inactiveHolding = HoldingRecord(id: "ghost-inactive", kind: .card, institution: "招商银行", name: "旧卡", active: false)
        let staleLinkedPool = EntitlementRecord(
            id: "pool-stale-link", family: .allowancePool, issuer: "招商银行", title: "旧池", valueDisplay: "2次",
            linkedHoldingIds: [inactiveHolding.id]
        )
        let sms = makeSource(kind: .messages, sender: "95555", receivedAt: "2026-12-11T00:00:00Z", text: "【招商银行】已核销1次贵宾厅。")
        let resolved = EvidenceGuard.resolveAllowancePoolCandidates(
            for: FactReadItem(src: "B1", category: .usage, polarity: .confirmed, issuer: "招商银行", summary: "已核销1次", amount: 1, unit: .count),
            source: sms,
            anchor: "B1",
            candidateEntitlements: [staleLinkedPool],
            holdings: [inactiveHolding]
        )
        #expect(resolved.isEmpty)

        // Delete card2
        try wallet.deleteHolding(id: card2.id, now: "2026-12-11T00:00:00Z")
        let part2After = try #require(try wallet.fetchParticipation(offerId: offer.id, periodKey: "2026-12", subjectHoldingId: card2.id))
        #expect(!part2After.trackingEnabled)

        // Travel program pruned both card1 and card2, retaining activeCard
        let progAfterCards = try #require(try travelRepo.fetchSnapshot().programs.first { $0.id == prog.id })
        #expect(progAfterCards.linkedHoldingIds == [activeCard.id])

        // Notification snapshot also filters out any raw participation pointing to an inactive/deleted holding
        try db.writer.write { rawDB in
            try ParticipationRecord(
                offerId: offer.id, periodKey: "2026-11", subjectHoldingId: "deleted-holding-id",
                trackingEnabled: true, trackingSource: .explicit, createdAt: "2026-11-01T00:00:00Z"
            ).insert(rawDB)
        }
        let notifSnap = try wallet.fetchNotificationSnapshot()
        #expect(notifSnap.participations.allSatisfy { $0.subjectHoldingId == nil || $0.subjectHoldingId == activeCard.id })

        // Deleting & purging entitlements prunes travel_programs.linked_entitlement_ids_json
        _ = try wallet.softDeleteEntitlement(id: pool1.id, now: "2026-12-12T00:00:00Z")
        let progAfterSoft = try #require(try travelRepo.fetchSnapshot().programs.first { $0.id == prog.id })
        #expect(progAfterSoft.linkedEntitlementIds == [poolTravel.id])

        try wallet.purgeEntitlement(id: poolTravel.id, now: "2026-12-13T00:00:00Z")
        let progAfterPurge = try #require(try travelRepo.fetchSnapshot().programs.first { $0.id == prog.id })
        #expect(progAfterPurge.linkedEntitlementIds.isEmpty)
    }

    // MARK: - 6. Reanalysis Revision Bump, Merge Dedup / Locked Nil, Issuer Lock, and Orphan Attachment Cleanup

    @Test("requeueSourcesForReanalysis bumps revision & syncs pending receipt_facts; mergeOffers deduplicates cross-channel auto-spend & respects locked nil planningRules; canStillAbsorb checks issuer lock")
    func reanalysisRevisionMergeDedupAndLocks() throws {
        let db = try DatabaseContainer(inMemory: true)
        let sources = SourceRepository(container: db)
        let offers = OfferRepository(container: db)
        let wallet = WalletRepository(container: db)

        // 6a. Reanalysis revision bump enables corrected discovery fields + keeps pending receipt_facts synced
        let src = try sources.captureSource(makeSource(
            id: "src-reanalyze", kind: .messages, sender: "95555",
            receivedAt: "2026-12-01T08:00:00Z", text: "【招商银行】12月消费满5000返100"
        ))
        let createdID = try #require(try offers.commitDiscovery(
            [.init(
                card: DiscoverCard(issuer: "招商银行", title: "旧标题", benefit: "满5000返50", category: .directDiscount, audience: .all, deadline: "2026-12-20"),
                target: nil, fit: nil
            )],
            source: src, entries: [], attachments: [], now: "2026-12-01T08:01:00Z"
        ).created.first)
        let offerBefore = try #require(try offers.fetchOffer(id: createdID))

        // Insert a pending ReceiptFact for `src` at revision 1
        try db.writer.write { rawDB in
            var rf = ReceiptFact(
                source: src,
                review: PendingFactItem(
                    id: "rf-pending-rev",
                    fact: FactReadItem(src: "B1", category: .enrollment, polarity: .confirmed, issuer: "招商银行", campaignName: "旧标题", summary: "已报名"),
                    candidateOfferIds: [createdID],
                    createdAt: "2026-12-01T08:02:00Z"
                )
            )
            rf.decision = .pending
            try rf.insert(rawDB)
        }

        // Fact-only requeue must NOT bump revision
        _ = try sources.requeueSourcesForReanalysis(ids: [src.id], resetDiscover: false, resetFact: true, now: "2026-12-01T08:03:00Z")
        #expect(try sources.fetchSource(id: src.id)?.revision == 1)

        // Discover requeue MUST bump revision and sync pending receipt_facts.source_revision
        _ = try sources.requeueSourcesForReanalysis(ids: [src.id], resetDiscover: true, resetFact: false, now: "2026-12-01T08:04:00Z")
        let bumpedSrc = try #require(try sources.fetchSource(id: src.id))
        #expect(bumpedSrc.revision == 2)
        #expect(bumpedSrc.discoveredRevision == 1)
        let syncedFact = try db.writer.read { try ReceiptFact.fetchOne($0, key: "rf-pending-rev") }
        #expect(syncedFact?.sourceRevision == 2)

        _ = try offers.commitDiscovery(
            [.init(
                card: DiscoverCard(issuer: "招商银行", title: "招行12月达标返100", benefit: "满5000返100", category: .taskCampaign, audience: .existingCustomer, deadline: "2026-12-31"),
                target: offerBefore, fit: nil
            )],
            source: bumpedSrc, entries: [], attachments: [], now: "2026-12-01T08:05:00Z"
        )
        let offerAfter = try #require(try offers.fetchOffer(id: createdID))
        #expect(offerAfter.benefit == "满5000返100")
        #expect(offerAfter.deadline == "2026-12-31")
        #expect(offerAfter.title == "招行12月达标返100")

        // 6b. canStillAbsorb detects issuer lock timestamp changes even when issuer value is unchanged
        let lockedIssuer = try offers.updateOfferFields(
            offerId: offerAfter.id,
            patch: .init(issuer: offerAfter.issuer),
            basedOn: offerAfter,
            now: "2026-12-01T08:06:00Z"
        )
        #expect(lockedIssuer.issuer == offerAfter.issuer)
        #expect(!lockedIssuer.canStillAbsorb(matched: offerAfter))

        // 6c. mergeOffers deduplicates cross-channel auto-spend across merged offers AND respects user-locked nil planningRules
        let card = try wallet.saveHolding(HoldingRecord(id: "c-merge", kind: .card, institution: "中国建设银行", name: "大山白", cardType: .credit, last4: "9043"))
        let planRules = OfferPlanningRules(
            enrollmentMode: EnrollmentMode.none, enrollmentCycle: .monthly,
            tiers: [SpendTier(threshold: ScaledQuantity(minorUnits: 500_000, unit: .cny), reward: "奖")]
        )
        var offerA = try offers.insertOffer(OfferRecord(
            id: "merge-a", issuer: "中国建设银行", title: "活动A", benefit: "奖", category: .taskCampaign,
            planningRules: planRules, trackingState: .explicitTracked, publishedAt: "2026-12-01T00:00:00Z"
        ))
        let offerB = try offers.insertOffer(OfferRecord(
            id: "merge-b", issuer: "中国建设银行", title: "活动B", benefit: "奖", category: .taskCampaign,
            planningRules: planRules, trackingState: .explicitTracked, publishedAt: "2026-12-01T00:00:00Z"
        ))
        _ = try wallet.enableTrackingAndReminders(offerId: offerA.id, periodKey: "2026-12", subjectHoldingId: card.id, now: "2026-12-01T00:00:00Z")
        _ = try wallet.enableTrackingAndReminders(offerId: offerB.id, periodKey: "2026-12", subjectHoldingId: card.id, now: "2026-12-01T00:00:00Z")

        // Same ¥200 swipe arrives via SMS on offerA and via WeChat official on offerB!
        let sms200 = makeSource(
            id: "m-sms-200", kind: .messages, streamKey: "sms:95533", sender: "95533",
            receivedAt: "2026-12-23T07:09:19.000Z",
            text: "【建设银行】您尾号9043的龙卡信用卡12月23日15:09在支付宝-超市消费200.00元，当前可用额度68763.64元。"
        )
        let wx200 = makeSource(
            id: "m-wx-200", kind: .wxOfficial, streamKey: "wxdb:ccb", sender: "中国建设银行",
            receivedAt: "2026-12-23T07:09:17.000Z",
            text: "交易时间：12月23日 15时9分\n交易类型：尾号9043信用卡人民币消费\n交易金额：200.00元\n可用额度：68763.64元"
        )
        _ = try sources.captureSource(sms200)
        _ = try sources.captureSource(wx200)
        _ = try CardSpendProgressNoticeParser.syncParticipations(
            from: [sms200], walletRepository: wallet, filterOfferIds: [offerA.id],
            referenceDate: CivilDate(year: 2026, month: 12, day: 23), now: "2026-12-23T08:00:00Z"
        )
        _ = try CardSpendProgressNoticeParser.syncParticipations(
            from: [wx200], walletRepository: wallet, filterOfferIds: [offerB.id],
            referenceDate: CivilDate(year: 2026, month: 12, day: 23), now: "2026-12-23T08:00:00Z"
        )

        // User explicitly clears & locks `planningRules = nil` on offerA (while offerB's planningRules is unlocked non-nil).
        offerA = try offers.updateOfferFields(
            offerId: offerA.id, patch: .init(planningRules: .some(nil)), basedOn: offerA, now: "2026-12-23T08:05:00Z"
        )
        #expect(offerA.planningRules == nil)
        #expect(offerA.userFieldTimestamps["planning_json"] != nil)

        let merged = try offers.mergeOffers(sourceOfferId: offerB.id, into: offerA.id, now: "2026-12-23T08:10:00Z")
        // Locked nil planningRules was respected instead of overwritten by unlocked offerB!
        #expect(merged.planningRules == nil)
        #expect(merged.userFieldTimestamps["planning_json"] != nil)

        // Consolidated participation counted the ¥200 swipe ONCE (not ¥400)!
        let mergedPart = try #require(try wallet.fetchParticipation(offerId: offerA.id, periodKey: "2026-12", subjectHoldingId: card.id))
        let mergedSummary = BalanceCalculator.progressSummary(from: mergedPart.logs)
        #expect(mergedSummary.appliedDeltas.count == 1)
        #expect(mergedSummary.effectiveTotal?.minorUnits == 20_000)
    }

    @Test("AttachmentStore reclaims orphaned files and stale .tmp-* files on purgeOffer, purgeEntitlement, emptyTrash, and purgeExpiredTrash while preserving referenced media")
    func orphanAttachmentReclaimOnPurge() throws {
        let tmpRoot = FileManager.default.temporaryDirectory.appendingPathComponent("attach-reclaim-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmpRoot) }
        try FileManager.default.createDirectory(at: tmpRoot, withIntermediateDirectories: true)

        let store = try AttachmentStore(libraryRoot: tmpRoot)
        let db = try DatabaseContainer(inMemory: true)
        let offers = OfferRepository(container: db)
        let wallet = WalletRepository(container: db)
        let sources = SourceRepository(container: db)

        let refOnlyOffer = try store.store(data: Data("offer-only-poster".utf8), ext: "png", role: .poster)
        let refShared = try store.store(data: Data("shared-poster".utf8), ext: "jpg", role: .poster)
        let refOnlyEnt = try store.store(data: Data("ent-only-photo".utf8), ext: "jpg", role: .manualPhoto)
        let refPreview = try store.store(data: Data("link-preview-thumb".utf8), ext: "png", role: .document)
        let refSourceOnly = try store.store(data: Data("source-only-img".utf8), ext: "jpg", role: .poster)
        let refExpiredOffer = try store.store(data: Data("expired-trash-poster".utf8), ext: "png", role: .poster)

        // Create one stale .tmp-* (2h old) and one fresh .tmp-* (now)
        let staleTmp = store.directoryURL.appendingPathComponent(".tmp-stale-old")
        let freshTmp = store.directoryURL.appendingPathComponent(".tmp-fresh-now")
        try Data("stale".utf8).write(to: staleTmp)
        try Data("fresh".utf8).write(to: freshTmp)
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(-7200)],
            ofItemAtPath: staleTmp.path
        )

        _ = try sources.captureSource(makeSource(
            id: "src-keep", kind: .poster, sender: "me", receivedAt: "2026-12-01T00:00:00Z",
            text: "海报", assetHashes: [refSourceOnly.sha256]
        ))
        let keepOffer = try offers.insertOffer(OfferRecord(
            id: "offer-keep", issuer: "招商银行", title: "保留", benefit: "奖", category: .taskCampaign,
            entries: [OfferEntry(label: "入口", kind: .url, value: "https://example.com", purpose: .enrollment, previewImageHash: refPreview.sha256)],
            attachments: [refShared]
        ))
        let purgeTarget = try offers.insertOffer(OfferRecord(
            id: "offer-purge", issuer: "招商银行", title: "待清理", benefit: "奖", category: .taskCampaign,
            attachments: [refOnlyOffer, refShared]
        ))
        let expOffer = try offers.insertOffer(OfferRecord(
            id: "offer-exp", issuer: "招商银行", title: "过期回收站", benefit: "奖", category: .taskCampaign,
            attachments: [refExpiredOffer]
        ))
        let entTarget = EntitlementRecord(
            id: "ent-purge", family: .voucherInstance, issuer: "招商银行", title: "旧券", valueDisplay: "10元",
            attachments: [refOnlyEnt]
        )
        _ = try wallet.grantEntitlements([entTarget])

        // 1. purgeOffer reclaims refOnlyOffer + stale .tmp-*, preserves refShared, refPreview, refSourceOnly, refOnlyEnt, refExpiredOffer, and fresh .tmp-*
        try offers.purgeOffer(offerId: purgeTarget.id, attachmentStore: store)
        #expect(!store.exists(sha256: refOnlyOffer.sha256, ext: refOnlyOffer.ext))
        #expect(store.exists(sha256: refShared.sha256, ext: refShared.ext))
        #expect(store.exists(sha256: refPreview.sha256, ext: refPreview.ext))
        #expect(store.exists(sha256: refSourceOnly.sha256, ext: refSourceOnly.ext))
        #expect(store.exists(sha256: refOnlyEnt.sha256, ext: refOnlyEnt.ext))
        #expect(!FileManager.default.fileExists(atPath: staleTmp.path))
        #expect(FileManager.default.fileExists(atPath: freshTmp.path))

        // 2. purgeEntitlement reclaims refOnlyEnt
        try wallet.purgeEntitlement(id: entTarget.id, now: "2026-12-02T00:00:00Z", attachmentStore: store)
        #expect(!store.exists(sha256: refOnlyEnt.sha256, ext: refOnlyEnt.ext))
        #expect(store.exists(sha256: refShared.sha256, ext: refShared.ext))

        // 3. purgeExpiredTrash reclaims refExpiredOffer
        _ = try offers.softDeleteOffer(offerId: expOffer.id, now: "2026-10-01T00:00:00Z")
        let cutoff = try #require(ISO8601Timestamp.date(from: "2026-11-15T00:00:00Z"))
        #expect(try offers.purgeExpiredTrash(olderThan: cutoff, now: "2026-12-01T00:00:00Z", attachmentStore: store) == 1)
        #expect(!store.exists(sha256: refExpiredOffer.sha256, ext: refExpiredOffer.ext))

        // 4. emptyTrash reclaims keepOffer's shared & preview attachments once keepOffer is trashed & emptied
        _ = try offers.softDeleteOffer(offerId: keepOffer.id, now: "2026-12-03T00:00:00Z")
        let emptied = try offers.emptyTrash(now: "2026-12-04T00:00:00Z", attachmentStore: store)
        #expect(emptied.offersPurged == 1)
        #expect(!store.exists(sha256: refShared.sha256, ext: refShared.ext))
        #expect(!store.exists(sha256: refPreview.sha256, ext: refPreview.ext))
        #expect(store.exists(sha256: refSourceOnly.sha256, ext: refSourceOnly.ext))
    }
}
