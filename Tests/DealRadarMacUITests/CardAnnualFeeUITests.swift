import AppKit
import DealRadarCore
@testable import DealRadarMacUI
import SwiftUI
import XCTest

@MainActor
final class CardAnnualFeeUITests: XCTestCase {

    func testCardProfilePreservesObservedBillAndRejectsStaleOverwrites() throws {
        let db = try DatabaseContainer(inMemory: true)
        let wallet = WalletRepository(container: db)
        let today = CivilDate(year: 2026, month: 12, day: 30)
        let due = CivilDate(year: 2027, month: 1, day: 4)
        var card = HoldingRecord(kind: .card, institution: "农业银行", name: "测试卡", last4: "1234")
        card.billingCycle = .init(dueRule: .fixedDay(5), observedDueDate: due, lastSyncedSourceAt: "2026-12-18T01:00:00Z")
        let original = try wallet.saveHolding(card)
        let store = WorkspaceStore(container: db, fixedReferenceDate: today)
        var form = CardBillingCycleFormState(from: original.billingCycle)
        form.note = "备注"
        let edited = try form.build().get()
        try store.updateHolding(id: card.id, name: card.name, last4: card.last4, region: nil,
                                billingCycle: .some(edited), isPrimaryCard: true, basedOn: original)
        let saved = try XCTUnwrap(store.holdings.first)
        XCTAssertEqual(saved.holdingMetadata.isPrimaryCard, true)
        XCTAssertEqual(saved.billingCycle?.currentDueDate(asOf: today), due)
        XCTAssertEqual(saved.billingCycle?.lastSyncedSourceAt, original.billingCycle?.lastSyncedSourceAt)
        try store.toggleCardRepaymentPaid(holdingId: card.id)
        XCTAssertThrowsError(try store.updateHolding(id: card.id, name: card.name, last4: card.last4, region: nil,
                                                    isPrimaryCard: false, basedOn: saved))
        XCTAssertEqual(try wallet.fetchHoldings().first?.billingCycle?.paidForDueDate, due)
        form.dueValueText = "10"
        XCTAssertNil(try form.build().get()?.observedDueDate)
    }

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

    func testWalletIncompleteTasksFilterCoversSpendAndEnrollment() throws {
        let container = try DatabaseContainer(inMemory: true)
        let refDay = CivilDate(year: 2026, month: 12, day: 26)
        let offerRepo = OfferRepository(container: container)
        let walletRepo = WalletRepository(container: container)
        let store = WorkspaceStore(container: container, fixedReferenceDate: refDay)

        let spendPendingCard = try store.createManualHolding(
            kind: .card, institution: "广发银行", name: "多利白金卡",
            network: .unionpay, tier: .platinum, cardType: .credit, last4: "7641", region: nil
        )
        let spendDoneCard = try store.createManualHolding(
            kind: .card, institution: "中国农业银行", name: "精粹白金卡",
            network: .visa, tier: .platinum, cardType: .credit, last4: "8773", region: nil
        )
        let enrollAndSpendCard = try store.createManualHolding(
            kind: .card, institution: "汇丰银行", name: "Pulse 钻石卡",
            network: .unionpay, tier: .infinite, cardType: .credit, last4: "7583", region: nil
        )
        let enrollOnlyCard = try store.createManualHolding(
            kind: .card, institution: "招商银行", name: "经典白金卡",
            network: .unionpay, tier: .platinum, cardType: .credit, last4: "2849", region: nil
        )
        let claimOnlyCard = try store.createManualHolding(
            kind: .card, institution: "中国工商银行", name: "无界白金卡",
            network: .unionpay, tier: .platinum, cardType: .credit, last4: "2861", region: nil
        )

        func seedTrackedOffer(
            id: String,
            issuer: String,
            title: String,
            holdingId: String,
            periodKey: String,
            deadline: String,
            planning: OfferPlanningRules,
            enrolled: Bool,
            progressMinorUnits: Int64? = nil
        ) throws {
            var offer = OfferRecord(
                id: id,
                issuer: issuer,
                title: title,
                benefit: "测试权益",
                category: .taskCampaign,
                deadline: deadline,
                trackingState: .explicitTracked,
                publishedAt: "2026-12-01T00:00:00Z"
            )
            offer.planningRules = planning
            _ = try offerRepo.insertOffer(offer)
            _ = try walletRepo.enableTrackingAndReminders(
                offerId: id,
                periodKey: periodKey,
                subjectHoldingId: holdingId,
                reminderLevel: .off,
                now: "2026-12-01T00:00:00Z"
            )
            if enrolled {
                _ = try walletRepo.confirmEnrollment(
                    offerId: id,
                    periodKey: periodKey,
                    subjectHoldingId: holdingId,
                    state: .enrolled,
                    now: "2026-12-02T00:00:00Z"
                )
            }
            store.reload()
            if let minor = progressMinorUnits {
                try store.recordProgress(
                    offerId: id,
                    label: "本月消费",
                    value: ScaledQuantity(minorUnits: minor, unit: .cny),
                    cutoffDate: refDay
                )
            }
        }

        // 1. Partial spend (72%) -> included in 待完成
        try seedTrackedOffer(
            id: "offer-cgb-spend",
            issuer: "广发银行",
            title: "广发多利每月返现",
            holdingId: spendPendingCard.id,
            periodKey: "2026-12",
            deadline: "2026-12-31",
            planning: OfferPlanningRules(
                enrollmentMode: EnrollmentMode.none,
                enrollmentCycle: .monthly,
                tiers: [SpendTier(threshold: ScaledQuantity(minorUnits: 1_000_000, unit: .cny), reward: "返¥100")]
            ),
            enrolled: true,
            progressMinorUnits: 720_000
        )

        // 2. Achieved spend (¥33,339 / ¥10,000) -> excluded from 待完成, still in 本月待办
        try seedTrackedOffer(
            id: "offer-abc-done",
            issuer: "中国农业银行",
            title: "农行精粹白5倍积分",
            holdingId: spendDoneCard.id,
            periodKey: "2026-12",
            deadline: "2026-12-31",
            planning: OfferPlanningRules(
                enrollmentMode: EnrollmentMode.none,
                enrollmentCycle: .monthly,
                tiers: [SpendTier(threshold: ScaledQuantity(minorUnits: 1_000_000, unit: .cny), reward: "4万积分")]
            ),
            enrolled: true,
            progressMinorUnits: 3_333_900
        )

        // 3. Manual enrollment + spend target (not yet enrolled, current period 2026-12 without enrollmentDeadline) -> included in 待完成
        try seedTrackedOffer(
            id: "offer-hsbc-enroll-spend",
            issuer: "汇丰银行",
            title: "汇丰 Pulse 5% 奖赏钱",
            holdingId: enrollAndSpendCard.id,
            periodKey: "2026-12",
            deadline: "2026-12-31",
            planning: OfferPlanningRules(
                enrollmentMode: .manual,
                enrollmentCycle: .monthly,
                tiers: [SpendTier(threshold: ScaledQuantity(minorUnits: 684_600, unit: .cny), reward: "$100 RC")]
            ),
            enrolled: false
        )

        // 4. Enrollment-only manual task (no spend tiers) -> included in 待完成 until enrolled
        try seedTrackedOffer(
            id: "offer-cmb-enroll-only",
            issuer: "招商银行",
            title: "生日10倍积分先报名",
            holdingId: enrollOnlyCard.id,
            periodKey: "2026-12",
            deadline: "2026-12-31",
            planning: OfferPlanningRules(
                enrollmentMode: .manual,
                enrollmentCycle: .monthly,
                enrollmentDeadline: "2026-12-31"
            ),
            enrolled: false
        )

        // 5. Claimable-only entitlement card -> in 本月待办, NOT in 待完成
        let claimEnt = EntitlementRecord(
            family: .recurringClaimRight,
            issuer: "中国工商银行",
            title: "银联无界卡季礼",
            valueDisplay: "云闪付领季卡",
            linkedHoldingIds: [claimOnlyCard.id],
            state: .claimable
        )
        try container.writer.write { db in
            try claimEnt.insert(db)
        }

        store.reload()

        XCTAssertEqual(store.walletTodoCardCount(), 5)
        XCTAssertEqual(store.walletIncompleteTaskCardCount(), 3)
        XCTAssertEqual(
            store.walletIncompleteTaskCardCount(institutionKey: IssuerRegistry.canonicalKey(for: "汇丰银行")),
            1
        )

        // Enable `待完成` filter: needs-enrollment cards float ahead of spend-only cards; done & claim-only excluded
        store.walletIncompleteTasksOnly = true
        let filteredIDs = store.filteredWalletCardGroups().map(\.id)
        XCTAssertEqual(filteredIDs.count, 3)
        XCTAssertEqual(Set(filteredIDs.prefix(2)), Set([enrollAndSpendCard.id, enrollOnlyCard.id]))
        XCTAssertEqual(filteredIDs.last, spendPendingCard.id)

        // Badge verification
        let hsbcSummary = store.walletCardTodoSummary(for: enrollAndSpendCard.id)
        XCTAssertEqual(hsbcSummary.incompleteBadges.map(\.text), ["待报名", "月刷 ¥6,846"])
        XCTAssertEqual(hsbcSummary.incompleteBadges.map(\.tone), [.enroll, .spend])

        let cgbSummary = store.walletCardTodoSummary(for: spendPendingCard.id)
        XCTAssertEqual(cgbSummary.incompleteBadges.map(\.text), ["刷 72%"])

        let abcSummary = store.walletCardTodoSummary(for: spendDoneCard.id)
        XCTAssertFalse(abcSummary.hasIncompleteTask)
        XCTAssertEqual(abcSummary.badges.map(\.text), ["本月达标"])

        // Confirming enrollment on enrollment-only card removes it from 待完成 immediately
        let cmbTask = try XCTUnwrap(store.walletCardTodoSummary(for: enrollOnlyCard.id).needsEnrollmentTasks.first)
        try store.confirmTaskEnrollment(for: cmbTask)
        XCTAssertEqual(store.walletIncompleteTaskCardCount(), 2)
        XCTAssertFalse(store.walletCardTodoSummary(for: enrollOnlyCard.id).hasIncompleteTask)

        // Confirming enrollment on enroll+spend card clears `待报名` while keeping its spend target in 待完成
        let hsbcTask = try XCTUnwrap(store.walletCardTodoSummary(for: enrollAndSpendCard.id).needsEnrollmentTasks.first)
        try store.confirmTaskEnrollment(for: hsbcTask)
        let hsbcAfterEnroll = store.walletCardTodoSummary(for: enrollAndSpendCard.id)
        XCTAssertTrue(hsbcAfterEnroll.needsEnrollmentTasks.isEmpty)
        XCTAssertEqual(hsbcAfterEnroll.incompleteBadges.map(\.text), ["月刷 ¥6,846"])
        XCTAssertEqual(store.walletIncompleteTaskCardCount(), 2)

        // Completing spend removes card from 待完成
        try store.recordProgress(
            offerId: "offer-cgb-spend",
            label: "本月消费",
            value: ScaledQuantity(minorUnits: 1_000_000, unit: .cny),
            cutoffDate: refDay
        )
        XCTAssertEqual(store.walletIncompleteTaskCardCount(), 1)
        XCTAssertEqual(store.filteredWalletCardGroups().map(\.id), [enrollAndSpendCard.id])
    }

    func testFuturePeriodTasksSeparateIntoUpcomingPlanAndActivateOnPeriodStart() throws {
        let container = try DatabaseContainer(inMemory: true)
        let decDay = CivilDate(year: 2026, month: 12, day: 26)
        let offerRepo = OfferRepository(container: container)
        let walletRepo = WalletRepository(container: container)
        let decStore = WorkspaceStore(container: container, fixedReferenceDate: decDay)

        let ccbCard = try decStore.createManualHolding(
            kind: .card, institution: "中国建设银行", name: "龙卡尊享白金信用卡（大山白）",
            network: .unionpay, tier: .platinum, cardType: .credit, last4: "9043", region: nil
        )
        let cmbCard = try decStore.createManualHolding(
            kind: .card, institution: "招商银行", name: "经典版白金信用卡",
            network: .unionpay, tier: .platinum, cardType: .credit, last4: "2849", region: nil
        )
        let hsbcCard = try decStore.createManualHolding(
            kind: .card, institution: "汇丰银行", name: "Pulse 银联双币钻石信用卡",
            network: .unionpay, tier: .infinite, cardType: .credit, last4: "7583", region: "HK"
        )

        func seedFutureOffer(
            id: String,
            issuer: String,
            title: String,
            holdingId: String,
            periodKey: String,
            planning: OfferPlanningRules,
            enrolled: Bool
        ) throws {
            var offer = OfferRecord(
                id: id,
                issuer: issuer,
                title: title,
                benefit: "测试未来周期任务",
                category: .taskCampaign,
                deadline: "2027-01-31",
                trackingState: .explicitTracked,
                publishedAt: "2026-12-26T00:00:00Z"
            )
            offer.planningRules = planning
            _ = try offerRepo.insertOffer(offer)
            _ = try walletRepo.enableTrackingAndReminders(
                offerId: id,
                periodKey: periodKey,
                subjectHoldingId: holdingId,
                reminderLevel: .off,
                now: "2026-12-26T00:00:00Z"
            )
            if enrolled {
                _ = try walletRepo.confirmEnrollment(
                    offerId: id,
                    periodKey: periodKey,
                    subjectHoldingId: holdingId,
                    state: .enrolled,
                    now: "2026-12-26T00:01:00Z"
                )
            }
        }

        try seedFutureOffer(
            id: "offer-ccb-shuashuale-202701",
            issuer: "中国建设银行",
            title: "建行大山白(9043) · 积分刷刷乐 5 倍积分（2027-01）",
            holdingId: ccbCard.id,
            periodKey: "2027-01",
            planning: OfferPlanningRules(
                enrollmentMode: .manual,
                enrollmentCycle: .monthly,
                tiers: [SpendTier(threshold: ScaledQuantity(minorUnits: 1_000_000, unit: .cny), reward: "5万龙积分")]
            ),
            enrolled: true
        )
        try seedFutureOffer(
            id: "offer-cmb-bday-202701",
            issuer: "招商银行",
            title: "招行经典白(2849) · 2027-01-18 生日当天10倍积分",
            holdingId: cmbCard.id,
            periodKey: "2027-01",
            planning: OfferPlanningRules(
                enrollmentMode: .manual,
                enrollmentCycle: .yearly,
                tiers: [SpendTier(threshold: ScaledQuantity(minorUnits: 2_224_000, unit: .cny), reward: "1万永久积分")]
            ),
            enrolled: false
        )
        try seedFutureOffer(
            id: "offer-hsbc-pulse-202701",
            issuer: "汇丰银行",
            title: "汇丰 Pulse(7583) · 2027 每月 ¥6,846 拿满 5% 奖赏钱",
            holdingId: hsbcCard.id,
            periodKey: "2027-01",
            planning: OfferPlanningRules(
                enrollmentMode: .manual,
                enrollmentCycle: .monthly,
                tiers: [
                    SpendTier(threshold: ScaledQuantity(minorUnits: 300_000, unit: .cny), reward: "解锁 +2.6%"),
                    SpendTier(threshold: ScaledQuantity(minorUnits: 684_600, unit: .cny), reward: "$100 RC")
                ]
            ),
            enrolled: false
        )
        try seedFutureOffer(
            id: "offer-hsbc-guru-202701",
            issuer: "汇丰银行",
            title: "汇丰 Pulse(7583) · 2027 Travel Guru 开放登记",
            holdingId: hsbcCard.id,
            periodKey: "2027-01",
            planning: OfferPlanningRules(enrollmentMode: .manual, enrollmentCycle: .yearly),
            enrolled: false
        )

        decStore.reload()

        // In 2026-12, none of the 2027-01 tasks pollute 本月待办 or 待完成; all appear in upcomingTasks.
        XCTAssertEqual(decStore.walletTodoCardCount(), 0)
        XCTAssertEqual(decStore.walletIncompleteTaskCardCount(), 0)

        let ccbDec = decStore.walletCardTodoSummary(for: ccbCard.id)
        XCTAssertTrue(ccbDec.monthlyTasks.isEmpty)
        XCTAssertEqual(ccbDec.upcomingTasks.map(\.id), ["offer-ccb-shuashuale-202701"])
        XCTAssertFalse(ccbDec.hasTodo)
        XCTAssertFalse(ccbDec.hasIncompleteTask)

        let cmbDec = decStore.walletCardTodoSummary(for: cmbCard.id)
        XCTAssertTrue(cmbDec.monthlyTasks.isEmpty)
        XCTAssertEqual(cmbDec.upcomingTasks.map(\.id), ["offer-cmb-bday-202701"])
        XCTAssertTrue(cmbDec.badges.isEmpty)

        let hsbcDec = decStore.walletCardTodoSummary(for: hsbcCard.id)
        XCTAssertTrue(hsbcDec.monthlyTasks.isEmpty)
        XCTAssertEqual(hsbcDec.upcomingTasks.map(\.id), ["offer-hsbc-guru-202701", "offer-hsbc-pulse-202701"])
        XCTAssertFalse(hsbcDec.hasIncompleteTask)

        // Early enrollment confirmation on an upcoming task succeeds and stays in upcomingTasks until 2027-01.
        let hsbcUpcoming = try XCTUnwrap(hsbcDec.upcomingTasks.first { $0.id == "offer-hsbc-pulse-202701" })
        try decStore.confirmTaskEnrollment(for: hsbcUpcoming)
        let hsbcDecAfter = decStore.walletCardTodoSummary(for: hsbcCard.id)
        XCTAssertEqual(
            hsbcDecAfter.upcomingTasks.first(where: { $0.id == "offer-hsbc-pulse-202701" })?.currentParticipation.enrollmentState,
            .enrolled
        )
        XCTAssertTrue(hsbcDecAfter.monthlyTasks.isEmpty)

        // On 2027-01-01, all 2027-01 tasks promote automatically into monthlyTasks and 待完成.
        let janStore = WorkspaceStore(container: container, fixedReferenceDate: CivilDate(year: 2027, month: 1, day: 1))
        XCTAssertEqual(janStore.walletTodoCardCount(), 3)
        XCTAssertEqual(janStore.walletIncompleteTaskCardCount(), 3)

        let ccbJan = janStore.walletCardTodoSummary(for: ccbCard.id)
        XCTAssertTrue(ccbJan.upcomingTasks.isEmpty)
        XCTAssertEqual(ccbJan.monthlyTasks.map(\.id), ["offer-ccb-shuashuale-202701"])
        XCTAssertEqual(ccbJan.incompleteBadges.map(\.text), ["月刷 ¥1万"])

        let cmbJan = janStore.walletCardTodoSummary(for: cmbCard.id)
        XCTAssertTrue(cmbJan.upcomingTasks.isEmpty)
        XCTAssertEqual(cmbJan.incompleteBadges.map(\.text), ["待报名", "刷 ¥22,240"])

        let hsbcJan = janStore.walletCardTodoSummary(for: hsbcCard.id)
        XCTAssertTrue(hsbcJan.upcomingTasks.isEmpty)
        XCTAssertEqual(hsbcJan.monthlyTasks.count, 2)
        XCTAssertEqual(hsbcJan.incompleteBadges.map(\.text), ["待报名", "月刷 ¥6,846"])
    }

    func testCustomParticipationIDSupportsProgressAndEnrollmentWrites() throws {
        let container = try DatabaseContainer(inMemory: true)
        let refDay = CivilDate(year: 2026, month: 12, day: 26)
        let offerRepo = OfferRepository(container: container)
        let walletRepo = WalletRepository(container: container)
        let store = WorkspaceStore(container: container, fixedReferenceDate: refDay)

        let card = try store.createManualHolding(
            kind: .card, institution: "中国农业银行", name: "悦卡·悦享生活信用卡",
            network: .unionpay, tier: .platinum, cardType: .credit, last4: "5781", region: nil
        )
        var offer = OfferRecord(
            id: "track-monthly-abc-yueka-5781",
            issuer: "中国农业银行",
            title: "农行悦卡·悦享生活(5781) · 每月消费达标月月兑",
            benefit: "¥888 / ¥1,888 / ¥8,888 三档",
            category: .taskCampaign,
            deadline: "2026-12-31",
            trackingState: .explicitTracked,
            publishedAt: "2026-12-01T00:00:00Z"
        )
        offer.planningRules = OfferPlanningRules(
            enrollmentMode: .manual,
            enrollmentCycle: .monthly,
            tiers: [
                SpendTier(threshold: ScaledQuantity(minorUnits: 888_800, unit: .cny), reward: "三档全满")
            ]
        )
        _ = try offerRepo.insertOffer(offer)

        // Seed a participation using a human-readable primary key (not DeterministicUUID) matching live data.
        let customPart = ParticipationRecord(
            id: "part-2026-12-abc-yueka-5781",
            offerId: offer.id,
            periodKey: "2026-12",
            subjectHoldingId: card.id,
            enrollmentState: .notEnrolled,
            trackingEnabled: true,
            trackingSource: .explicit,
            createdAt: "2026-12-01T00:00:00Z"
        )
        try container.writer.write { db in
            try customPart.insert(db)
        }
        store.reload()

        let fetched = try walletRepo.fetchParticipation(
            offerId: offer.id,
            periodKey: "2026-12",
            subjectHoldingId: card.id
        )
        XCTAssertEqual(fetched?.id, "part-2026-12-abc-yueka-5781")

        // Confirm enrollment updates the existing custom-ID row instead of failing unique scope constraint.
        let task = try XCTUnwrap(store.walletCardTodoSummary(for: card.id).needsEnrollmentTasks.first)
        try store.confirmTaskEnrollment(for: task)
        XCTAssertTrue(store.walletCardTodoSummary(for: card.id).needsEnrollmentTasks.isEmpty)

        // Recording progress updates the existing custom-ID row instead of throwing WriteConflict.inactive.
        try store.recordProgress(
            offerId: offer.id,
            label: "已累计 ¥8,890",
            value: ScaledQuantity(minorUnits: 889_000, unit: .cny),
            cutoffDate: refDay
        )
        let summaryAfter = store.walletCardTodoSummary(for: card.id)
        XCTAssertFalse(summaryAfter.hasIncompleteTask)
        XCTAssertEqual(summaryAfter.badges.map(\.text), ["本月达标"])
    }

    func testManualProgressEditorSheetPresentationDoesNotClip() throws {
        struct SheetHost: View {
            let store: WorkspaceStore
            let offerId: String
            let title: String
            @State private var shown = true
            var body: some View {
                Color.clear
                    .frame(width: 1262, height: 798)
                    .sheet(isPresented: $shown) {
                        ManualProgressEditorSheet(store: store, offerId: offerId, offerTitle: title)
                    }
            }
        }

        let container = try DatabaseContainer(inMemory: true)
        let refDay = CivilDate(year: 2026, month: 12, day: 26)
        let offerRepo = OfferRepository(container: container)
        let walletRepo = WalletRepository(container: container)
        let store = WorkspaceStore(container: container, fixedReferenceDate: refDay)

        let card = try store.createManualHolding(
            kind: .card, institution: "中国农业银行", name: "悦卡·悦享生活信用卡",
            network: .unionpay, tier: .platinum, cardType: .credit, last4: "5781", region: nil
        )
        var offer = OfferRecord(
            id: "track-monthly-abc-yueka-5781",
            issuer: "中国农业银行",
            title: "农行悦卡·悦享生活(5781) · 每月消费达标月月兑",
            benefit: "¥888 / ¥1,888 / ¥8,888 三档",
            category: .taskCampaign,
            deadline: "2026-12-31",
            trackingState: .explicitTracked,
            publishedAt: "2026-12-01T00:00:00Z"
        )
        offer.planningRules = OfferPlanningRules(
            enrollmentMode: EnrollmentMode.none,
            enrollmentCycle: .monthly,
            tiers: [SpendTier(threshold: ScaledQuantity(minorUnits: 888_800, unit: .cny), reward: "8888档")]
        )
        _ = try offerRepo.insertOffer(offer)
        _ = try walletRepo.enableTrackingAndReminders(
            offerId: offer.id, periodKey: "2026-12", subjectHoldingId: card.id,
            reminderLevel: .off, now: "2026-12-01T00:00:00Z"
        )
        store.reload()

        NSApplication.shared.setActivationPolicy(.prohibited)
        let win = NSWindow(
            contentRect: NSRect(x: -5000, y: -5000, width: 1262, height: 798),
            styleMask: [.titled, .resizable],
            backing: .buffered,
            defer: false
        )
        win.appearance = NSAppearance(named: .darkAqua)
        win.contentView = NSHostingView(rootView: SheetHost(store: store, offerId: offer.id, title: offer.title))
        win.orderBack(nil)
        RunLoop.main.run(until: Date().addingTimeInterval(0.6))
        defer { win.close() }

        let sheet = try XCTUnwrap(win.sheets.first)
        XCTAssertEqual(sheet.frame.width, 410, accuracy: 1)
        XCTAssertGreaterThanOrEqual(sheet.frame.height, 400)
        XCTAssertLessThan(sheet.frame.height, 500)

        let root = try XCTUnwrap(sheet.contentView?.superview)
        let rep = try XCTUnwrap(root.bitmapImageRepForCachingDisplay(in: root.bounds))
        root.cacheDisplay(in: root.bounds, to: rep)
        var opaqueRows = 0
        for y in 0..<rep.pixelsHigh {
            if (rep.colorAt(x: rep.pixelsWide / 2, y: y)?.alphaComponent ?? 0) > 0.5 {
                opaqueRows += 1
            }
        }
        XCTAssertEqual(opaqueRows, rep.pixelsHigh)
    }

    func testTierlessMonthlyTaskShowsRecordedSpendAllowsManualTargetAndAchievedUndo() throws {
        let container = try DatabaseContainer(inMemory: true)
        let refDay = CivilDate(year: 2026, month: 12, day: 31)
        let offerRepo = OfferRepository(container: container)
        let walletRepo = WalletRepository(container: container)
        let store = WorkspaceStore(container: container, fixedReferenceDate: refDay)

        let card = try store.createManualHolding(
            kind: .card, institution: "中国农业银行", name: "悦卡·悦享生活信用卡",
            network: .unionpay, tier: .platinum, cardType: .credit, last4: "5781", region: nil
        )
        var offer = OfferRecord(
            id: "track-monthly-abc-yueka-5781",
            issuer: "中国农业银行",
            title: "农行悦卡·悦享生活(5781) · 悦享生活 · 核对 12 月消费次年领奖资格",
            benefit: "12 月消费次年领奖资格待核对",
            category: .taskCampaign,
            deadline: "2026-12-31",
            trackingState: .explicitTracked,
            publishedAt: "2026-12-01T00:00:00Z"
        )
        offer.planningRules = OfferPlanningRules(
            enrollmentMode: EnrollmentMode.none,
            enrollmentCycle: .monthly
        )
        _ = try offerRepo.insertOffer(offer)
        let part = try walletRepo.enableTrackingAndReminders(
            offerId: offer.id, periodKey: "2026-12", subjectHoldingId: card.id,
            reminderLevel: .off, now: "2026-12-01T00:00:00Z"
        )
        _ = try walletRepo.recordManualProgress(
            ProgressSnapshot(
                label: "已累计 ¥11,892",
                value: ScaledQuantity(minorUnits: 1_189_200, unit: .cny),
                progressKind: .total,
                cutoffDate: CivilDate(year: 2026, month: 12, day: 26),
                origin: .manualMac,
                createdAt: "2026-12-18T01:00:00Z"
            ),
            basedOn: part,
            now: "2026-12-18T01:00:00Z"
        )
        store.reload()

        // 1. Tier-less task with recorded spend surfaces the actual spent amount in its card badge.
        let initialSummary = store.walletCardTodoSummary(for: card.id)
        XCTAssertTrue(initialSummary.hasIncompleteTask)
        XCTAssertEqual(initialSummary.incompleteBadges.map(\.text), ["已刷 ¥11,892"])
        let initialRow = try XCTUnwrap(store.trackedCampaign(offerId: offer.id))
        XCTAssertFalse(initialRow.isSpendAchieved)

        // 2. Setting a personal target evaluates completion immediately without silently enabling auto-spend.
        try store.setManualSpendTarget(
            offerId: offer.id,
            target: ScaledQuantity(minorUnits: 888_800, unit: .cny)
        )
        let afterTargetRow = try XCTUnwrap(store.trackedCampaign(offerId: offer.id))
        XCTAssertEqual(afterTargetRow.offer.planningRules?.tiers?.first?.threshold.minorUnits, 888_800)
        XCTAssertEqual(afterTargetRow.offer.planningRules?.autoTrackSpendProgress, false)
        let afterTargetSummary = store.walletCardTodoSummary(for: card.id)
        XCTAssertFalse(afterTargetSummary.hasIncompleteTask)
        XCTAssertEqual(afterTargetSummary.badges.map(\.text), ["本月达标"])
        XCTAssertTrue(afterTargetRow.isSpendAchieved)
        XCTAssertEqual(afterTargetRow.listStatus(fitStatus: .eligible, currentAwards: []), "已达标")

        // 3. Clearing the personal target returns to un-tiered state cleanly.
        try store.setManualSpendTarget(offerId: offer.id, target: nil)
        XCTAssertTrue(store.walletCardTodoSummary(for: card.id).hasIncompleteTask)
        XCTAssertEqual(store.walletCardTodoSummary(for: card.id).incompleteBadges.map(\.text), ["已刷 ¥11,892"])

        // 4. Marking achieved directly clears incomplete status; unmarking clears it even on an earlier cutoff and undo restores it.
        try store.recordProgress(
            offerId: offer.id,
            label: "已达标 · ¥11,892",
            value: ScaledQuantity(minorUnits: 1_189_200, unit: .cny),
            cutoffDate: CivilDate(year: 2026, month: 12, day: 31),
            progressKind: .achieved
        )
        XCTAssertFalse(store.walletCardTodoSummary(for: card.id).hasIncompleteTask)
        XCTAssertEqual(store.walletCardTodoSummary(for: card.id).badges.map(\.text), ["本月达标"])

        try store.recordProgress(
            offerId: offer.id,
            label: "重新核对 ¥5,000",
            value: ScaledQuantity(minorUnits: 500_000, unit: .cny),
            cutoffDate: CivilDate(year: 2026, month: 12, day: 27),
            progressKind: .total,
            clearManualAchievements: true
        )
        XCTAssertTrue(store.walletCardTodoSummary(for: card.id).hasIncompleteTask)
        XCTAssertEqual(store.walletCardTodoSummary(for: card.id).incompleteBadges.map(\.text), ["已刷 ¥5,000"])

        store.undoActiveToastIfAvailable()
        XCTAssertFalse(store.walletCardTodoSummary(for: card.id).hasIncompleteTask)
        XCTAssertEqual(store.walletCardTodoSummary(for: card.id).badges.map(\.text), ["本月达标"])

        // 5. Multi-tier official schedules reject single-target overwrite.
        var multiTierOffer = OfferRecord(
            id: "offer-multi-tier-guard",
            issuer: "中信银行",
            title: "36+1 新生活",
            benefit: "三档点数",
            category: .taskCampaign,
            deadline: "2026-12-31",
            trackingState: .explicitTracked,
            publishedAt: "2026-12-01T00:00:00Z"
        )
        multiTierOffer.planningRules = OfferPlanningRules(
            enrollmentMode: EnrollmentMode.none,
            enrollmentCycle: .monthly,
            tiers: [
                SpendTier(threshold: ScaledQuantity(minorUnits: 200_000, unit: .cny), reward: "1 点"),
                SpendTier(threshold: ScaledQuantity(minorUnits: 600_000, unit: .cny), reward: "3 点")
            ]
        )
        _ = try offerRepo.insertOffer(multiTierOffer)
        store.reload()
        XCTAssertThrowsError(try store.setManualSpendTarget(
            offerId: multiTierOffer.id,
            target: ScaledQuantity(minorUnits: 500_000, unit: .cny)
        ))
    }

    func testDepletedAllowancePoolSuppressesExpiryDisplayAndAlerts() throws {
        let container = try DatabaseContainer(inMemory: true)
        let refDay = CivilDate(year: 2026, month: 12, day: 31)
        let walletRepo = WalletRepository(container: container)
        let store = WorkspaceStore(container: container, fixedReferenceDate: refDay)
        let ts = "2026-12-20T10:00:00Z"

        let card = try store.createManualHolding(
            kind: .card, institution: "中国建设银行", name: "龙卡尊享白金信用卡（大山白）",
            network: .unionpay, tier: .platinum, cardType: .credit, last4: "9043", region: nil
        )
        let depletedTransfer = EntitlementRecord(
            id: "ent-depleted-transfer",
            family: .allowancePool,
            issuer: "中国建设银行",
            title: "境内机场接送机",
            valueDisplay: "3次/年",
            linkedHoldingIds: [card.id],
            expiresAt: "2026-12-31",
            logs: [
                EntitlementLogEntry(kind: .grant, deltaMinorUnits: 300, unit: .count, effectiveAt: ts, origin: .manualMac, createdAt: ts),
                EntitlementLogEntry(kind: .use, deltaMinorUnits: -300, unit: .count, effectiveAt: "2026-12-22T03:27:40Z", origin: .manualMac, createdAt: "2026-12-22T03:27:40Z")
            ],
            state: .available,
            createdAt: ts
        )
        let activeMedical = EntitlementRecord(
            id: "ent-active-medical",
            family: .allowancePool,
            issuer: "中国建设银行",
            title: "三甲医院专家挂号 & 陪同",
            valueDisplay: "3次/年",
            linkedHoldingIds: [card.id],
            expiresAt: "2026-12-31",
            logs: [
                EntitlementLogEntry(kind: .grant, deltaMinorUnits: 300, unit: .count, effectiveAt: ts, origin: .manualMac, createdAt: ts)
            ],
            state: .available,
            createdAt: ts
        )
        _ = try walletRepo.grantEntitlements([depletedTransfer, activeMedical], now: ts)
        store.reload()

        let group = try XCTUnwrap(store.walletCardGroups(statusFilter: .current, institutionKey: nil).first(where: { $0.holding?.id == card.id }))
        let transferRow = try XCTUnwrap(group.rows.first(where: { $0.entitlement.id == depletedTransfer.id }))
        let medicalRow = try XCTUnwrap(group.rows.first(where: { $0.entitlement.id == activeMedical.id }))

        XCTAssertEqual(transferRow.balance?.minorUnits, 0)
        XCTAssertNil(transferRow.expiryDisplay)
        XCTAssertTrue(isDepletedAllowancePool(transferRow.entitlement, balance: transferRow.balance))

        XCTAssertEqual(medicalRow.balance?.minorUnits, 300)
        XCTAssertEqual(medicalRow.expiryDisplay, "12月31日 到期")
        XCTAssertFalse(isDepletedAllowancePool(medicalRow.entitlement, balance: medicalRow.balance))

        let todo = store.walletCardTodoSummary(for: card.id, linkedRows: group.rows)
        XCTAssertEqual(todo.expiringSoonRows.map(\.entitlement.id), [activeMedical.id])
        XCTAssertEqual(store.walletExpiryRows().map(\.entitlementID), [activeMedical.id])
    }
}
