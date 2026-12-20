import DealRadarCore
@testable import DealRadarMacUI
import XCTest

@MainActor
final class CardAnnualFeeUITests: XCTestCase {

    func testCardAnnualFeeFormStateRoundTripValidationAndLeapDayPreservation() throws {
        let refDay = CivilDate(year: 2026, month: 3, day: 1)

        // 1. Leap-day anchor preserved when user edits other fields without changing billing date
        let leapFee = CardAnnualFee(
            policy: .charged,
            amountMinorUnits: 48_000,
            currency: .cny,
            waiver: AnnualFeeWaiverRule(kind: .spendCount, targetMinorUnits: 600, note: "不限金额"),
            billingDate: CivilDate(year: 2024, month: 2, day: 29)
        )
        var form = CardAnnualFeeFormState(from: leapFee, referenceDate: refDay)
        XCTAssertEqual(form.mode, .charged)
        XCTAssertEqual(form.amountText, "480")
        XCTAssertEqual(form.waiverOption, .spendCount)
        XCTAssertEqual(form.waiverTargetText, "6")
        XCTAssertEqual(form.waiverNote, "不限金额")
        XCTAssertEqual(form.previewNextBillingDate(asOf: refDay), CivilDate(year: 2027, month: 2, day: 28))

        form.isWaivedForCurrentCycle = true
        let rebuilt = try XCTUnwrap(form.build(asOf: refDay).get())
        // Original Feb-29 anchor stays intact while waiver binds to effective 2027-02-28 cycle
        XCTAssertEqual(rebuilt.billingDate, CivilDate(year: 2024, month: 2, day: 29))
        XCTAssertEqual(rebuilt.waivedForBillingDate, CivilDate(year: 2027, month: 2, day: 28))
        XCTAssertTrue(rebuilt.isWaivedForCurrentCycle(asOf: refDay))
        XCTAssertEqual(rebuilt.nextBillingDate(asOf: CivilDate(year: 2027, month: 3, day: 1)), CivilDate(year: 2028, month: 2, day: 29))
        XCTAssertFalse(rebuilt.isWaivedForCurrentCycle(asOf: CivilDate(year: 2027, month: 3, day: 1)))

        // 2. Validation catches missing amount or custom waiver text
        var invalidForm = CardAnnualFeeFormState(referenceDate: refDay)
        invalidForm.mode = .charged
        invalidForm.amountText = "0"
        if case .success = invalidForm.build(asOf: refDay) {
            XCTFail("Expected non-positive amount to fail validation")
        }

        invalidForm.amountText = "3600"
        invalidForm.waiverOption = .custom
        invalidForm.waiverNote = "   "
        if case .success = invalidForm.build(asOf: refDay) {
            XCTFail("Expected empty custom waiver note to fail validation")
        }
    }

    func testWorkspaceStoreAnnualFeeCRUDExpiryRowsPendingAndAutoRollover() throws {
        let container = try DatabaseContainer(inMemory: true)
        let dec20 = CivilDate(year: 2026, month: 12, day: 20)
        let dec25 = CivilDate(year: 2026, month: 12, day: 25)
        let store = WorkspaceStore(container: container, fixedReferenceDate: dec20)

        let fee = CardAnnualFee(
            policy: .charged,
            amountMinorUnits: 360_000,
            currency: .cny,
            waiver: AnnualFeeWaiverRule(kind: .points, targetMinorUnits: 10_000_000),
            billingDate: dec25
        )
        let created = try store.createManualHolding(
            kind: .card,
            institution: "招商银行",
            name: "经典白金卡",
            network: .unionpay,
            tier: .platinum,
            cardType: .credit,
            last4: "8821",
            region: "中国内地",
            annualFee: fee
        )

        // Appears in Wallet 按到期 & Pending 7-day projection while unwaived
        XCTAssertEqual(store.walletExpiryRows().count, 1)
        if case .cardAnnualFee(let rowCard, let rowDue) = store.walletExpiryRows().first?.source {
            XCTAssertEqual(rowCard.id, created.id)
            XCTAssertEqual(rowDue, dec25)
        } else {
            XCTFail("Expected .cardAnnualFee expiry row")
        }
        XCTAssertEqual(store.pendingProjection().expiryItems.count, 1)

        // Notification route opens the card detail cleanly
        store.handleNotificationRoute(targetRecordID: created.id)
        XCTAssertEqual(store.selectedSpace, .wallet)
        XCTAssertEqual(store.selectedWalletRowId, "card::\(created.id)")

        // One-click toggle marks current cycle waived -> disappears from 按到期 & Pending
        try store.toggleCardAnnualFeeWaived(holdingId: created.id)
        let updatedCard = try XCTUnwrap(store.holdings.first(where: { $0.id == created.id }))
        XCTAssertTrue(updatedCard.annualFee?.isWaivedForCurrentCycle(asOf: dec20) == true)
        XCTAssertTrue(store.walletExpiryRows().isEmpty)
        XCTAssertTrue(store.pendingProjection().expiryItems.isEmpty)

        // Toggle reminder mute preserves waived status
        try store.toggleCardAnnualFeeReminderMute(holdingId: created.id)
        XCTAssertEqual(store.holdings.first(where: { $0.id == created.id })?.annualFee?.reminderMuted, true)

        // Opening store on Dec 26 (day after billing date) automatically rolls to 2027-12-25 & resets waiver!
        let dec26Store = WorkspaceStore(container: container, fixedReferenceDate: CivilDate(year: 2026, month: 12, day: 26))
        let rolledRow = try XCTUnwrap(dec26Store.walletExpiryRows().first)
        if case .cardAnnualFee(_, let rolledDue) = rolledRow.source {
            XCTAssertEqual(rolledDue, CivilDate(year: 2027, month: 12, day: 25))
        } else {
            XCTFail("Expected rolled .cardAnnualFee expiry row on Dec 26")
        }
        // Cross-year expiry bucket heading includes explicit year (`2027年12月25日 ...`)
        let rolledBucket = try XCTUnwrap(dec26Store.walletExpiryBuckets().first)
        XCTAssertTrue(rolledBucket.title.hasPrefix("2027年12月25日"))
        // Same-year expiry bucket heading omits year prefix
        _ = try dec26Store.createManualEntitlement(
            issuer: "招商银行", title: "当年立减券", valueDisplay: "¥10",
            family: .voucherInstance, holdingId: nil, expiresAt: "2026-12-30",
            credentialCode: nil, initialPoints: nil
        )
        let sameYearBucket = try XCTUnwrap(dec26Store.walletExpiryBuckets().first)
        XCTAssertTrue(sameYearBucket.title.hasPrefix("12月30日"))
        XCTAssertFalse(sameYearBucket.title.contains("2026年"))
        let reloadedCard = try XCTUnwrap(dec26Store.holdings.first(where: { $0.id == created.id }))
        XCTAssertFalse(reloadedCard.annualFee?.isWaivedForCurrentCycle(asOf: CivilDate(year: 2026, month: 12, day: 26)) ?? true)
    }

    func testUnwaivedAnnualFeeCardFilterOrderingCountsAndLiveToggle() throws {
        let container = try DatabaseContainer(inMemory: true)
        let refDay = CivilDate(year: 2026, month: 12, day: 20)
        let store = WorkspaceStore(container: container, fixedReferenceDate: refDay)

        let laterCard = try store.createManualHolding(
            kind: .card, institution: "交通银行", name: "白麒麟", network: .unionpay, tier: .platinum, cardType: .credit, last4: "1111", region: nil,
            annualFee: CardAnnualFee(
                policy: .charged, amountMinorUnits: 100_000, currency: .cny,
                waiver: AnnualFeeWaiverRule(kind: .points, targetMinorUnits: 25_000_000),
                billingDate: CivilDate(year: 2027, month: 4, day: 10)
            )
        )
        let soonerCard = try store.createManualHolding(
            kind: .card, institution: "招商银行", name: "经典白金卡", network: .unionpay, tier: .platinum, cardType: .credit, last4: "2222", region: nil,
            annualFee: CardAnnualFee(
                policy: .charged, amountMinorUnits: 360_000, currency: .cny,
                waiver: AnnualFeeWaiverRule(kind: .points, targetMinorUnits: 10_000_000),
                billingDate: CivilDate(year: 2027, month: 1, day: 15)
            )
        )
        let undatedCard = try store.createManualHolding(
            kind: .card, institution: "中国银行", name: "长城白金卡", network: .unionpay, tier: .platinum, cardType: .credit, last4: "3333", region: nil,
            annualFee: CardAnnualFee(policy: .charged, amountMinorUnits: 80_000, currency: .cny)
        )
        var waivedFee = CardAnnualFee(
            policy: .charged, amountMinorUnits: 180_000, currency: .cny,
            billingDate: CivilDate(year: 2027, month: 2, day: 1)
        )
        waivedFee.setWaivedForCurrentCycle(true, asOf: refDay)
        _ = try store.createManualHolding(
            kind: .card, institution: "中国建设银行", name: "龙卡白金", network: .unionpay, tier: .platinum, cardType: .credit, last4: "4444", region: nil,
            annualFee: waivedFee
        )
        _ = try store.createManualHolding(
            kind: .card, institution: "中国工商银行", name: "免年费卡", network: .unionpay, tier: .gold, cardType: .credit, last4: "5555", region: nil,
            annualFee: CardAnnualFee(policy: .free)
        )
        _ = try store.createManualHolding(
            kind: .account, institution: "中国国航", name: "凤凰知音", network: nil, tier: nil, cardType: nil, last4: "8888", region: nil
        )
        _ = try store.createManualEntitlement(
            issuer: "星巴克", title: "独立咖啡券", valueDisplay: "¥30",
            family: .voucherInstance, holdingId: nil, expiresAt: "2026-12-31",
            credentialCode: nil, initialPoints: nil
        )

        XCTAssertEqual(store.unwaivedAnnualFeeCardCount(), 3)
        XCTAssertEqual(store.unwaivedAnnualFeeCardCount(institutionKey: IssuerRegistry.canonicalKey(for: "招商银行")), 1)

        // Filter ON: strictly unwaived charged cards, ordered by soonest billing date first, undated last, no accounts/independent
        store.walletUnwaivedAnnualFeeOnly = true
        let filtered = store.filteredWalletCardGroups()
        XCTAssertEqual(filtered.map(\.id), [soonerCard.id, laterCard.id, undatedCard.id])

        // Toggling soonerCard to waived immediately removes it from filtered list and updates live count
        try store.toggleCardAnnualFeeWaived(holdingId: soonerCard.id)
        XCTAssertEqual(store.unwaivedAnnualFeeCardCount(), 2)
        XCTAssertEqual(store.filteredWalletCardGroups().map(\.id), [laterCard.id, undatedCard.id])
    }
}
