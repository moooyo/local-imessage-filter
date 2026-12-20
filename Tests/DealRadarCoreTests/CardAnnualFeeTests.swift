import Foundation
import Testing
@testable import DealRadarCore

@Suite("Structured Card Annual Fee, Automatic Yearly Rollover & Reminders")
struct CardAnnualFeeTests {

    @Test("Structured CardAnnualFee & waiver rules persist round-trip via WalletRepository")
    func persistenceAndFormattingRoundTrip() throws {
        let container = try DatabaseContainer(inMemory: true)
        let repo = WalletRepository(container: container)
        let now = "2026-12-20T02:00:00Z"

        var fee = CardAnnualFee(
            policy: .charged,
            amountMinorUnits: 360_000,
            currency: .cny,
            waiver: AnnualFeeWaiverRule(
                kind: .points,
                targetMinorUnits: 10_000_000,
                note: "永久积分"
            ),
            billingDate: CivilDate(year: 2027, month: 3, day: 15),
            reminderMuted: false
        )
        fee.setWaivedForCurrentCycle(true, asOf: CivilDate(year: 2026, month: 12, day: 20))

        let card = HoldingRecord(
            id: "cmb-classic",
            kind: .card,
            institution: "招商银行",
            name: "经典白金卡",
            network: .unionpay,
            tier: .platinum,
            cardType: .credit,
            last4: "8821",
            region: "中国内地",
            annualFee: fee,
            createdAt: now,
            updatedAt: now
        )
        _ = try repo.saveHolding(card, now: now)

        let fetched = try #require(try repo.fetchHoldings().first(where: { $0.id == "cmb-classic" }))
        let storedFee = try #require(fetched.annualFee)
        #expect(storedFee == fee)
        #expect(storedFee.formattedAmount == "¥3,600")
        #expect(storedFee.formattedWaiverSummary == "100,000 积分抵扣 · 永久积分")
        #expect(storedFee.waivedForBillingDate == CivilDate(year: 2027, month: 3, day: 15))
        #expect(storedFee.isWaivedForCurrentCycle(asOf: CivilDate(year: 2026, month: 12, day: 20)))

        // Verify all waiver kinds & currencies format cleanly
        let spendCount = AnnualFeeWaiverRule(kind: .spendCount, targetMinorUnits: 600)
        #expect(spendCount.formattedSummary() == "消费满 6 笔免")

        let spendAmount = AnnualFeeWaiverRule(kind: .spendAmount, targetMinorUnits: 18_000_000, currency: .cny)
        #expect(spendAmount.formattedSummary() == "消费满 ¥180,000 免")

        let usdAmount = AnnualFeeWaiverRule(kind: .spendAmount, targetMinorUnits: 500_000, currency: .usd)
        #expect(usdAmount.formattedSummary(defaultCurrency: .usd) == "消费满 $5,000 免")

        let asset = AnnualFeeWaiverRule(kind: .assetBalance, targetMinorUnits: 50_000_000, currency: .cny, note: "日均")
        #expect(asset.formattedSummary() == "资产达 ¥500,000 免 · 日均")

        let rigid = AnnualFeeWaiverRule(kind: .rigid)
        #expect(rigid.formattedSummary() == "刚性年费")

        let custom = AnnualFeeWaiverRule(kind: .custom, note: "首年免，次年刷满 6 笔免")
        #expect(custom.formattedSummary() == "首年免，次年刷满 6 笔免")
    }

    @Test("Next billing date automatically rolls forward year-by-year and resets waiver status")
    func automaticYearlyRolloverAndWaiverReset() {
        var fee = CardAnnualFee(
            policy: .charged,
            amountMinorUnits: 360_000,
            currency: .cny,
            waiver: AnnualFeeWaiverRule(kind: .spendCount, targetMinorUnits: 600),
            billingDate: CivilDate(year: 2026, month: 3, day: 15)
        )

        // Before billing day: active cycle is 2026-03-15
        let mar14 = CivilDate(year: 2026, month: 3, day: 14)
        #expect(fee.nextBillingDate(asOf: mar14) == CivilDate(year: 2026, month: 3, day: 15))
        #expect(!fee.isWaivedForCurrentCycle(asOf: mar14))

        // Mark 2026 cycle waived
        fee.setWaivedForCurrentCycle(true, asOf: mar14)
        #expect(fee.waivedForBillingDate == CivilDate(year: 2026, month: 3, day: 15))
        #expect(fee.isWaivedForCurrentCycle(asOf: mar14))

        // On billing day itself: still same cycle and still waived
        let mar15 = CivilDate(year: 2026, month: 3, day: 15)
        #expect(fee.nextBillingDate(asOf: mar15) == CivilDate(year: 2026, month: 3, day: 15))
        #expect(fee.isWaivedForCurrentCycle(asOf: mar15))

        // Day after billing day: auto-rolls to 2027-03-15 and resets waiver status to false
        let mar16 = CivilDate(year: 2026, month: 3, day: 16)
        #expect(fee.nextBillingDate(asOf: mar16) == CivilDate(year: 2027, month: 3, day: 15))
        #expect(!fee.isWaivedForCurrentCycle(asOf: mar16))

        // Mark 2027 cycle waived; crossing 2027-03-15 resets again for 2028
        fee.setWaivedForCurrentCycle(true, asOf: mar16)
        #expect(fee.isWaivedForCurrentCycle(asOf: CivilDate(year: 2027, month: 3, day: 15)))
        #expect(fee.nextBillingDate(asOf: CivilDate(year: 2027, month: 3, day: 16)) == CivilDate(year: 2028, month: 3, day: 15))
        #expect(!fee.isWaivedForCurrentCycle(asOf: CivilDate(year: 2027, month: 3, day: 16)))
    }

    @Test("Leap-day anchor clamps to Feb 28 in non-leap years and restores Feb 29 in leap years")
    func leapDayAnchorRollover() {
        let fee = CardAnnualFee(
            policy: .charged,
            amountMinorUnits: 48_000,
            currency: .cny,
            billingDate: CivilDate(year: 2024, month: 2, day: 29)
        )

        #expect(fee.nextBillingDate(asOf: CivilDate(year: 2026, month: 3, day: 1)) == CivilDate(year: 2027, month: 2, day: 28))
        #expect(fee.nextBillingDate(asOf: CivilDate(year: 2027, month: 3, day: 1)) == CivilDate(year: 2028, month: 2, day: 29))
    }

    @Test("Multi-year future anchor (e.g. first-year free) stays at future date until passed")
    func futureMultiYearAnchorStaysPut() {
        let fee = CardAnnualFee(
            policy: .charged,
            amountMinorUnits: 200_000,
            currency: .cny,
            billingDate: CivilDate(year: 2028, month: 5, day: 1)
        )
        let today = CivilDate(year: 2026, month: 12, day: 20)
        #expect(fee.nextBillingDate(asOf: today) == CivilDate(year: 2028, month: 5, day: 1))
        #expect(fee.nextBillingDate(asOf: CivilDate(year: 2028, month: 5, day: 2)) == CivilDate(year: 2029, month: 5, day: 1))
    }

    @Test("Unwaived annual fees emit 7-day pending actions, calendar events, and 7d/1d reminders; waiving suppresses all three")
    func pendingCalendarAndRemindersIntegration() throws {
        let tz = try #require(TimeZone(identifier: "Asia/Shanghai"))
        let now = try #require(ISO8601Timestamp.date(from: "2026-12-20T01:00:00Z")) // 2026-12-20 09:00 CST
        let due = CivilDate(year: 2026, month: 12, day: 25) // 5 days away

        var fee = CardAnnualFee(
            policy: .charged,
            amountMinorUnits: 360_000,
            currency: .cny,
            waiver: AnnualFeeWaiverRule(kind: .spendAmount, targetMinorUnits: 18_000_000, currency: .cny),
            billingDate: due,
            reminderMuted: false
        )
        let card = HoldingRecord(
            id: "card-annual-due",
            kind: .card,
            institution: "招商银行",
            name: "经典白金卡",
            network: .unionpay,
            tier: .platinum,
            cardType: .credit,
            last4: "8821",
            annualFee: fee
        )
        let freeCard = HoldingRecord(
            id: "card-free",
            kind: .card,
            institution: "建设银行",
            name: "龙卡",
            annualFee: CardAnnualFee(policy: .free)
        )

        // 1. Unwaived & unmuted -> appears in Pending, Calendar, and Reminders
        let pending = PendingActionPlanner.plan(
            offers: [], participations: [], entitlements: [], holdings: [card, freeCard],
            now: now, localTimeZone: tz
        )
        #expect(pending.items.count == 1)
        #expect(pending.items.first?.identity == .cardAnnualFee(holdingID: card.id, billingDate: due))
        #expect(pending.badgeCount == 1)

        let calStart = CivilDate(year: 2026, month: 12, day: 1)
        let calEnd = CivilDate(year: 2026, month: 12, day: 31)
        let calEvents = CalendarPlanner.planCalendarEvents(
            offers: [], participations: [], entitlements: [], holdings: [card, freeCard],
            from: calStart, to: calEnd, localTimeZone: tz
        )
        #expect(calEvents.contains(where: { $0.identity == .cardAnnualFee(holdingID: card.id, billingDate: due) }))

        let reminders = CalendarPlanner.planReminders(
            offers: [], participations: [], entitlements: [], holdings: [card, freeCard],
            now: now, horizonDays: 30, localTimeZone: tz
        )
        // 5 days away: 7d lead is already in the past, 1d lead (Dec 24 10:00 CST) is scheduled
        #expect(reminders.count == 1)
        #expect(reminders.first?.eventIdentity == .cardAnnualFee(holdingID: card.id, billingDate: due))
        #expect(reminders.first?.offsetLabel == "1d")

        // 2. Muting silences OS notifications while keeping 7-day Pending action visible
        var mutedCard = card
        fee.reminderMuted = true
        mutedCard.annualFee = fee
        let mutedReminders = CalendarPlanner.planReminders(
            offers: [], participations: [], entitlements: [], holdings: [mutedCard],
            now: now, horizonDays: 30, localTimeZone: tz
        )
        #expect(mutedReminders.isEmpty)
        let mutedPending = PendingActionPlanner.plan(
            offers: [], participations: [], entitlements: [], holdings: [mutedCard],
            now: now, localTimeZone: tz
        )
        #expect(mutedPending.items.count == 1)
        #expect(mutedPending.items.first?.isMuted == true)

        // 3. Marking waived for current cycle removes it from Pending, Calendar, and Reminders
        var waivedCard = card
        var waivedFee = fee
        waivedFee.reminderMuted = false
        waivedFee.setWaivedForCurrentCycle(true, asOf: CivilDate(year: 2026, month: 12, day: 20))
        waivedCard.annualFee = waivedFee

        let waivedPending = PendingActionPlanner.plan(
            offers: [], participations: [], entitlements: [], holdings: [waivedCard],
            now: now, localTimeZone: tz
        )
        #expect(waivedPending.items.isEmpty)
        let waivedReminders = CalendarPlanner.planReminders(
            offers: [], participations: [], entitlements: [], holdings: [waivedCard],
            now: now, horizonDays: 30, localTimeZone: tz
        )
        #expect(waivedReminders.isEmpty)

        // 4. Next year (2027-12-20, 5 days before 2027-12-25): auto-rolled & auto-reset -> reappears!
        let nextYearNow = try #require(ISO8601Timestamp.date(from: "2027-12-20T01:00:00Z"))
        let nextYearPending = PendingActionPlanner.plan(
            offers: [], participations: [], entitlements: [], holdings: [waivedCard],
            now: nextYearNow, localTimeZone: tz
        )
        #expect(nextYearPending.items.count == 1)
        #expect(nextYearPending.items.first?.identity == .cardAnnualFee(holdingID: card.id, billingDate: CivilDate(year: 2027, month: 12, day: 25)))
    }

    @Test("LocalSearchEngine indexes structured annual fee fields for holdings")
    func localSearchIndexesAnnualFee() {
        let engine = LocalSearchEngine()
        let chargedCard = HoldingRecord(
            id: "search-card-1",
            kind: .card,
            institution: "招商银行",
            name: "经典白金卡",
            network: .unionpay,
            cardType: .credit,
            annualFee: CardAnnualFee(
                policy: .charged,
                amountMinorUnits: 360_000,
                currency: .cny,
                waiver: AnnualFeeWaiverRule(kind: .points, targetMinorUnits: 10_000_000),
                billingDate: CivilDate(year: 2027, month: 3, day: 15)
            )
        )
        let freeCard = HoldingRecord(
            id: "search-card-2",
            kind: .card,
            institution: "中信银行",
            name: "颜卡",
            network: .unionpay,
            cardType: .credit,
            annualFee: CardAnnualFee(policy: .free)
        )
        engine.rebuildWorkspace(offers: [], participations: [], entitlements: [], holdings: [chargedCard, freeCard])

        let byAmount = engine.searchWorkspace(query: "3,600")
        #expect(byAmount.holdings.map(\.holding.id) == ["search-card-1"])

        let byWaiver = engine.searchWorkspace(query: "积分抵扣")
        #expect(byWaiver.holdings.map(\.holding.id) == ["search-card-1"])

        let byFree = engine.searchWorkspace(query: "终身免年费")
        #expect(byFree.holdings.map(\.holding.id) == ["search-card-2"])
    }
}
