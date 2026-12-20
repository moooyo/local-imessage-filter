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
}
