import Foundation
import Testing
@testable import DealRadarCore

@Suite("Card Monthly Statement & Repayment Cycle")
struct CardBillingCycleTests {
    @Test("Fixed repayment day rolls to next month and clamps safely on short months")
    func fixedDayRolloverAndClamping() {
        let ccb = CardBillingCycle(statementDay: nil, dueRule: .fixedDay(10))
        #expect(ccb.currentDueDate(asOf: CivilDate(year: 2026, month: 12, day: 5)) == CivilDate(year: 2026, month: 12, day: 10))
        #expect(ccb.currentDueDate(asOf: CivilDate(year: 2026, month: 12, day: 10)) == CivilDate(year: 2026, month: 12, day: 10))
        #expect(ccb.currentDueDate(asOf: CivilDate(year: 2026, month: 12, day: 11)) == CivilDate(year: 2027, month: 1, day: 10))

        let monthEnd = CardBillingCycle(statementDay: 31, dueRule: .fixedDay(31))
        #expect(monthEnd.currentDueDate(asOf: CivilDate(year: 2027, month: 2, day: 1)) == CivilDate(year: 2027, month: 2, day: 28))
        #expect(monthEnd.nextStatementDate(asOf: CivilDate(year: 2027, month: 2, day: 1)) == CivilDate(year: 2027, month: 2, day: 28))
    }

    @Test("Days-after-statement rule handles 30/31-day months and year boundaries accurately")
    func daysAfterStatementRule() {
        // CITIC: statement 26th + 19 days (Nov 26 + 19 = Dec 15; Dec 26 + 19 = Jan 14)
        let citic = CardBillingCycle(statementDay: 26, dueRule: .daysAfterStatement(19))
        #expect(citic.currentDueDate(asOf: CivilDate(year: 2026, month: 12, day: 10)) == CivilDate(year: 2026, month: 12, day: 15))
        #expect(citic.currentDueDate(asOf: CivilDate(year: 2026, month: 12, day: 21)) == CivilDate(year: 2027, month: 1, day: 14))

        // CIB: statement 26th + 20 days (Nov 26 + 20 = Dec 16; Dec 26 + 20 = Jan 15)
        let cib = CardBillingCycle(statementDay: 26, dueRule: .daysAfterStatement(20))
        #expect(cib.currentDueDate(asOf: CivilDate(year: 2026, month: 12, day: 10)) == CivilDate(year: 2026, month: 12, day: 16))
        #expect(cib.currentDueDate(asOf: CivilDate(year: 2026, month: 12, day: 21)) == CivilDate(year: 2027, month: 1, day: 15))
    }

    @Test("Marking current cycle paid resets automatically in the following month")
    func paidStatusAutoResetsNextMonth() {
        var cycle = CardBillingCycle(statementDay: 4, dueRule: .fixedDay(17))
        let dec12 = CivilDate(year: 2026, month: 12, day: 12)
        #expect(cycle.isPaidForCurrentCycle(asOf: dec12) == false)

        cycle.setPaidForCurrentCycle(true, asOf: dec12)
        #expect(cycle.paidForDueDate == CivilDate(year: 2026, month: 12, day: 17))
        #expect(cycle.isPaidForCurrentCycle(asOf: dec12) == true)

        // Next cycle (after Dec 17) automatically starts unpaid again.
        let dec20 = CivilDate(year: 2026, month: 12, day: 20)
        #expect(cycle.currentDueDate(asOf: dec20) == CivilDate(year: 2027, month: 1, day: 17))
        #expect(cycle.isPaidForCurrentCycle(asOf: dec20) == false)
    }

    @Test("CalendarPlanner, PendingActionPlanner, and Reminders project unpaid repayments with 3d and 1d leads")
    func calendarPendingAndReminderProjection() {
        var card = HoldingRecord(
            id: "card-repay-test",
            kind: .card,
            institution: "中国农业银行",
            name: "尊然白金卡",
            last4: "8773"
        )
        card.billingCycle = CardBillingCycle(
            statementDay: 18,
            dueRule: .fixedDay(4),
            autoRepayEnabled: false,
            reminderMuted: false
        )

        let jan1 = CivilDate(year: 2027, month: 1, day: 1).date(in: "Asia/Shanghai", hour: 8, minute: 0)!
        let pending = PendingActionPlanner.plan(
            offers: [],
            participations: [],
            entitlements: [],
            holdings: [card],
            now: jan1,
            localTimeZone: ISO8601Timestamp.shanghaiTimeZone
        )
        #expect(pending.badgeCount == 1)
        #expect(pending.items.first?.identity == .cardRepayment(holdingID: card.id, dueDate: CivilDate(year: 2027, month: 1, day: 4)))

        let reminders = CalendarPlanner.planReminders(
            offers: [],
            participations: [],
            entitlements: [],
            holdings: [card],
            now: jan1,
            horizonDays: 10,
            localTimeZone: ISO8601Timestamp.shanghaiTimeZone
        )
        let repayReminders = reminders.filter {
            $0.eventIdentity == .cardRepayment(holdingID: card.id, dueDate: CivilDate(year: 2027, month: 1, day: 4))
        }
        #expect(repayReminders.count == 2) // 3d lead (Jan 1 09:00) + 1d lead (Jan 3 09:00)

        // Marking paid suppresses pending & reminders immediately.
        card.billingCycle?.setPaidForCurrentCycle(true, asOf: CivilDate(year: 2027, month: 1, day: 1))
        let pendingAfterPaid = PendingActionPlanner.plan(
            offers: [],
            participations: [],
            entitlements: [],
            holdings: [card],
            now: jan1,
            localTimeZone: ISO8601Timestamp.shanghaiTimeZone
        )
        #expect(pendingAfterPaid.badgeCount == 0)
    }

    @Test("SMS parser extracts exact statement and repayment dates across major banks and rejects loans/installments/group chat")
    func smsParserFormatsAndRejectionGuards() {
        func makeSMS(_ text: String, sender: String, receivedAt: String = "2026-12-18T09:00:00Z", kind: SourceKind = .messages) -> SourceRecord {
            SourceRecord(
                kind: kind,
                streamKey: "sms:\(sender)",
                upstreamId: UUID().uuidString,
                senderId: sender,
                receivedAt: receivedAt,
                rawText: text
            )
        }

        // ICBC: statement range + due date
        let icbc = CardBillingCycleSMSParser.parse(makeSMS(
            "短信账单：您尾号2861的信用卡本期账单（9月5日—10月4日）：人民币账户应还款额47.82元，到期还款日为10月17日。【工商银行】",
            sender: "95588",
            receivedAt: "2026-10-06T08:00:00Z"
        ))
        #expect(icbc?.last4 == "2861")
        #expect(icbc?.issuerKey == "icbc")
        #expect(icbc?.statementDay == 4)
        #expect(icbc?.dueDay == 17)
        #expect(icbc?.resolvedDueDate == CivilDate(year: 2026, month: 10, day: 17))

        // ABC: Dec statement -> Jan 4 next year cross-year resolution
        let abc = CardBillingCycleSMSParser.parse(makeSMS(
            "【中国农业银行】您尾号6688的信用卡12月账单人民币应还款额16647.52元，到期还款日1月4日。",
            sender: "+861069095599",
            receivedAt: "2026-12-18T08:00:00Z"
        ))
        #expect(abc?.last4 == "6688")
        #expect(abc?.issuerKey == "abc")
        #expect(abc?.dueDay == 4)
        #expect(abc?.resolvedDueDate == CivilDate(year: 2027, month: 1, day: 4))

        // ABC leading date phrasing
        let abcLead = CardBillingCycleSMSParser.parse(makeSMS(
            "【中国农业银行】12月15日是您尾号9234信用卡到期还款日，截至12日本期人民币您还需还款13466.50元",
            sender: "+861069095599",
            receivedAt: "2026-12-12T08:00:00Z"
        ))
        #expect(abcLead?.last4 == "9234")
        #expect(abcLead?.dueDay == 15)

        // CITIC + CIB + CGB + CMB Wing Lung HK
        let citic = CardBillingCycleSMSParser.parse(makeSMS(
            "【中信银行信用卡】您卡末5616本期账单人民币8857.00元，最后还款日12月15日。",
            sender: "10655020095558",
            receivedAt: "2026-11-27T08:00:00Z"
        ))
        #expect(citic?.last4 == "5616")
        #expect(citic?.issuerKey == "citic")
        #expect(citic?.dueDay == 15)

        let cib = CardBillingCycleSMSParser.parse(makeSMS(
            "【兴业银行】您信用卡6504本期账单￥2283.24，还款日12月16日。",
            sender: "95561",
            receivedAt: "2026-11-27T08:00:00Z"
        ))
        #expect(cib?.last4 == "6504")
        #expect(cib?.issuerKey == "cib")
        #expect(cib?.dueDay == 16)

        let wlb = CardBillingCycleSMSParser.parse(makeSMS(
            "招商永隆銀行：多謝使用本行信用卡服務。<提示>:您的信用卡帳戶(尾號1132)每月還款將會於7天後到期",
            sender: "+85269789782",
            receivedAt: "2026-12-01T03:00:00Z"
        ))
        #expect(wlb?.last4 == "1132")
        #expect(wlb?.issuerKey == "cmbwlb")
        #expect(wlb?.resolvedDueDate == CivilDate(year: 2026, month: 12, day: 8))

        // Strict rejections: loan, installment first payment, WeChat group
        #expect(CardBillingCycleSMSParser.parse(makeSMS(
            "【招商银行】温馨提示：您在招商银行的贷款于2027年01月02日需归还本金，当期本息金额共计15775.00元",
            sender: "95555"
        )) == nil)
        #expect(CardBillingCycleSMSParser.parse(makeSMS(
            "您尾号2861的信用卡于4月27日分期付款成功。首期还款日为5月17日。【工商银行】",
            sender: "95588"
        )) == nil)
        #expect(CardBillingCycleSMSParser.parse(makeSMS(
            "【中国农业银行】您尾号6688的信用卡12月账单到期还款日1月4日。",
            sender: "群友转发",
            kind: .wxGroup
        )) == nil)
    }

    @Test("syncHoldings populates new dates, updates changed dates, preserves user flags, and ignores older SMS")
    func smsAutoSyncAndChangeDetection() throws {
        let db = try DatabaseContainer(inMemory: true)
        let repo = WalletRepository(container: db)

        var cmb = HoldingRecord(
            id: "card-cmb-2849",
            kind: .card,
            institution: "招商银行",
            name: "经典白金卡",
            last4: "2849"
        )
        cmb.billingCycle = CardBillingCycle(autoRepayEnabled: true, note: "绑定招行一卡通")
        _ = try repo.saveHolding(cmb)

        var citic = HoldingRecord(
            id: "card-citic-5616",
            kind: .card,
            institution: "中信银行",
            name: "南航大白金",
            last4: "5616"
        )
        citic.billingCycle = CardBillingCycle(statementDay: 26, dueRule: .daysAfterStatement(19), autoRepayEnabled: true)
        _ = try repo.saveHolding(citic)

        // 1. First CMB SMS populates both statement day and repayment day while preserving autoRepayEnabled & note.
        let cmbSMS1 = SourceRecord(
            kind: .messages,
            streamKey: "sms:95555",
            upstreamId: "u1",
            senderId: "95555",
            receivedAt: "2026-12-20T09:00:00Z",
            rawText: "【招商银行】您尾号2849的信用卡12月账单日为15日，到期还款日为1月3日。"
        )
        let firstSync = try CardBillingCycleSMSParser.syncHoldings(from: [cmbSMS1], walletRepository: repo)
        #expect(firstSync.count == 1)
        #expect(firstSync.first?.updatedCycle.statementDay == 15)
        let firstBill = try #require(firstSync.first?.updatedCycle)
        let jan3 = CivilDate(year: 2027, month: 1, day: 3)
        #expect(firstBill.observedDueDate == jan3)
        #expect(firstBill.currentDueDate(asOf: jan3) == jan3)
        #expect(firstBill.currentDueDate(asOf: jan3.addingDays(1)) == nil)
        #expect(firstBill.dueRule == nil)
        #expect(firstSync.first?.updatedCycle.autoRepayEnabled == true)
        #expect(firstSync.first?.updatedCycle.note == "绑定招行一卡通")

        // 2. Newer CMB SMS reflects a changed statement/repayment day -> updates automatically!
        let cmbSMS2 = SourceRecord(
            kind: .messages,
            streamKey: "sms:95555",
            upstreamId: "u2",
            senderId: "95555",
            receivedAt: "2027-01-25T09:00:00Z",
            rawText: "【招商银行】您尾号2849的信用卡账单日已调整为每月25日，到期还款日为次月13日。"
        )
        let secondSync = try CardBillingCycleSMSParser.syncHoldings(from: [cmbSMS2], walletRepository: repo)
        #expect(secondSync.count == 1)
        #expect(secondSync.first?.updatedCycle.statementDay == 25)
        #expect(secondSync.first?.updatedCycle.dueRule == .fixedDay(13))
        #expect(secondSync.first?.updatedCycle.autoRepayEnabled == true)

        // 3. Replaying an older SMS must NOT regress the newer dates.
        let olderReplay = try CardBillingCycleSMSParser.syncHoldings(from: [cmbSMS1], walletRepository: repo)
        #expect(olderReplay.isEmpty)
        let storedCMB = try #require(try repo.fetchHoldings(activeOnly: true).first(where: { $0.id == "card-cmb-2849" }))
        #expect(storedCMB.billingCycle?.statementDay == 25)
        #expect(storedCMB.billingCycle?.dueRule == .fixedDay(13))

        // 4. Neither confirmation nor a different dated bill changes the configured statement offset.
        let citicNormal = SourceRecord(
            kind: .messages,
            streamKey: "sms:95558",
            upstreamId: "u3",
            senderId: "95558",
            receivedAt: "2026-11-27T08:00:00Z",
            rawText: "【中信银行信用卡】您卡末5616本期账单人民币8857.00元，最后还款日12月15日。"
        )
        #expect(try CardBillingCycleSMSParser.syncHoldings(from: [citicNormal], walletRepository: repo).isEmpty)

        let citicChanged = SourceRecord(
            kind: .messages,
            streamKey: "sms:95558",
            upstreamId: "u4",
            senderId: "95558",
            receivedAt: "2027-01-27T08:00:00Z",
            rawText: "【中信银行信用卡】您卡末5616本期账单人民币8857.00元，最后还款日2月20日。"
        )
        let citicSync = try CardBillingCycleSMSParser.syncHoldings(from: [citicChanged], walletRepository: repo)
        #expect(citicSync.count == 1)
        let changed = try #require(citicSync.first?.updatedCycle)
        #expect(changed.dueRule == .daysAfterStatement(19))
        #expect(changed.currentDueDate(asOf: CivilDate(year: 2027, month: 2, day: 13)) == CivilDate(year: 2027, month: 2, day: 20))
        #expect(changed.currentDueDate(asOf: CivilDate(year: 2027, month: 2, day: 21)) == CivilDate(year: 2027, month: 3, day: 17))
    }

    private func bill(_ clause: String, received: String) -> SourceRecord {
        SourceRecord(kind: .messages, streamKey: "sms:95599", upstreamId: received, senderId: "95599",
                     receivedAt: received, rawText: "【中国农业银行】您尾号1234的信用卡\(clause)。")
    }

    @Test("Unchanged confirmations advance the watermark without generating a visible update")
    func confirmationProtectsAgainstLateReplay() throws {
        let repo = WalletRepository(container: try DatabaseContainer(inMemory: true))
        var card = HoldingRecord(kind: .card, institution: "农业银行", name: "测试卡", last4: "1234")
        card.billingCycle = CardBillingCycle(dueRule: .fixedDay(3))
        try repo.saveHolding(card)
        let first = bill("到期还款日1月3日", received: "2026-12-15T03:00:00Z")
        let later = bill("到期还款日1月3日", received: "2026-12-25T03:00:00Z")
        let stale = bill("到期还款日已调整为每月12日", received: "2026-12-20T03:00:00Z")
        let tie = bill("到期还款日1月12日", received: "2026-12-25T11:00:00+08:00")
        for batch in [[first], [later], [stale, later, tie]] {
            #expect(try CardBillingCycleSMSParser.syncHoldings(from: batch, walletRepository: repo).isEmpty)
        }
        let saved = try #require(try repo.fetchHoldings().first?.billingCycle)
        #expect(saved.lastSyncedSourceAt == later.receivedAt)
        #expect(saved.observedDueDate == CivilDate(year: 2027, month: 1, day: 3))
        #expect(saved.dueRule == .fixedDay(3))
    }

    @Test("One bank-confirmed date moves both reminders, not the following month's repayment")
    func oneBillMovesOnlyItsOwnReminders() throws {
        let repo = WalletRepository(container: try DatabaseContainer(inMemory: true))
        var card = HoldingRecord(kind: .card, institution: "农业银行", name: "测试卡", last4: "1234")
        card.billingCycle = CardBillingCycle(dueRule: .fixedDay(5))
        try repo.saveHolding(card)
        let sms = bill("到期还款日1月4日", received: "2026-12-18T03:00:00Z")
        #expect(try CardBillingCycleSMSParser.syncHoldings(from: [sms, sms], walletRepository: repo).count == 1)
        let stored = try #require(try repo.fetchHoldings().first)
        let cycle = try #require(stored.billingCycle)
        let jan4 = CivilDate(year: 2027, month: 1, day: 4)
        #expect(cycle.dueRule == .fixedDay(5))
        #expect(cycle.currentDueDate(asOf: jan4) == jan4)
        #expect(cycle.currentDueDate(asOf: jan4.addingDays(1)) == CivilDate(year: 2027, month: 2, day: 5))
        let reminders = CalendarPlanner.planReminders(
            offers: [], participations: [], entitlements: [], holdings: [stored],
            now: try #require(jan4.addingDays(-6).date()), horizonDays: 10, localTimeZone: ISO8601Timestamp.shanghaiTimeZone
        )
        #expect(reminders.map { ISO8601Timestamp.civilDate(from: $0.fireDate) }.sorted() == [jan4.addingDays(-3), jan4.addingDays(-1)])
    }

    @Test("A shifted month-end bill remains paid without silencing the next cycle")
    func correctedPaymentCrossesShortMonth() throws {
        let feb29 = CivilDate(year: 2028, month: 2, day: 29)
        let original = CardBillingCycle(statementDay: 31, dueRule: .fixedDay(31), autoRepayEnabled: true,
                                        note: "测试", reminderMuted: true, paidForDueDate: feb29)
        let sms = bill("本期账单日为2月29日，到期还款日已调整为3月1日", received: "2028-02-28T03:00:00Z")
        let observation = try #require(CardBillingCycleSMSParser.parse(sms))
        let updated = try #require(CardBillingCycleSMSParser.mergedBillingCycle(
            existing: original, observation: observation, sourceReceivedAt: sms.receivedAt
        ))
        #expect(updated.statementDay == 31)
        #expect(updated.dueRule == .fixedDay(31))
        #expect(updated.currentDueDate(asOf: feb29) == feb29.addingDays(1))
        #expect(updated.isPaidForCurrentCycle(asOf: feb29))
        #expect(!updated.isPaidForCurrentCycle(asOf: feb29.addingDays(2)))
        #expect(updated.currentDueDate(asOf: feb29.addingDays(2)) == CivilDate(year: 2028, month: 3, day: 31))
        #expect(updated.autoRepayEnabled && updated.reminderMuted && updated.note == original.note)
        let nextSMS = bill("到期还款日已调整为每月15日", received: "2028-03-05T03:00:00Z")
        let nextObservation = try #require(CardBillingCycleSMSParser.parse(nextSMS))
        let next = try #require(CardBillingCycleSMSParser.mergedBillingCycle(
            existing: updated, observation: nextObservation, sourceReceivedAt: nextSMS.receivedAt
        ))
        #expect(next.dueRule == .fixedDay(15))
        #expect(next.observedDueDate == nil)
    }
}
