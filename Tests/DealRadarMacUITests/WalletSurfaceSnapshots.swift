import DealRadarCore
@testable import DealRadarMacUI
import SwiftUI
import XCTest

extension OffscreenSnapshotTests {
    func makeWalletSurfaceSnapshots(_ fixtures: WorkspaceSnapshotFixtures) throws -> [Snapshot] {
        let container = try DatabaseContainer(inMemory: true)
        let repository = WalletRepository(container: container)
        let day = fixtures.store.referenceDate
        let timestamp = fixtures.timestamp
        _ = try OfferRepository(container: container).insertOffer(fixtures.offer)
        let card = try repository.saveHolding(HoldingRecord(
            id: "snapshot-wallet-card", kind: .card, institution: "招商银行", name: "经典白金卡",
            network: .visa, tier: .platinum, cardType: .credit, last4: "1234", region: "中国大陆",
            createdAt: timestamp, updatedAt: timestamp
        ), now: timestamp)
        let secondCard = try repository.saveHolding(HoldingRecord(
            id: "snapshot-wallet-card-two", kind: .card, institution: "招商银行", name: "航旅联名卡",
            network: .unionpay, cardType: .credit, last4: "5678", createdAt: timestamp, updatedAt: timestamp
        ), now: timestamp)
        let account = try repository.saveHolding(HoldingRecord(
            id: "snapshot-wallet-member", kind: .account, institution: "中国国航", name: "凤凰知音",
            last4: "5678", createdAt: timestamp, updatedAt: timestamp
        ), now: timestamp)
        let code = "DEMO-CAFE-2026"
        let voucher = EntitlementRecord(
            id: "snapshot-wallet-code", family: .voucherInstance, issuer: "招商银行", title: "餐饮立减券",
            valueDisplay: "¥20", credentialCode: code, linkedHoldingIds: [card.id],
            linkedOfferId: fixtures.offer.id, expiresAt: day.addingDays(4).isoString, createdAt: timestamp
        )
        let pool = EntitlementRecord(
            id: "snapshot-wallet-pool", family: .allowancePool, issuer: "招商银行", title: "机场贵宾厅共享权益",
            valueDisplay: "6 点", linkedHoldingIds: [card.id, secondCard.id], expiresAt: day.addingDays(13).isoString,
            logs: [
                EntitlementLogEntry(id: "snapshot-pool-checkpoint", kind: .balanceCheckpoint, deltaMinorUnits: 600,
                                    unit: .points, effectiveAt: "2026-12-01T02:00:00Z", origin: .official, createdAt: timestamp),
                EntitlementLogEntry(id: "snapshot-pool-use", kind: .use, deltaMinorUnits: -50,
                                    unit: .points, effectiveAt: timestamp, origin: .manualMac, createdAt: timestamp),
            ], createdAt: timestamp
        )
        let promised = EntitlementRecord(
            id: "snapshot-wallet-promised", family: .voucherInstance, issuer: "招商银行", title: "待发放餐饮券",
            valueDisplay: "¥30", linkedOfferId: fixtures.offer.id, expectedPayoutDeadline: day.addingDays(8).isoString,
            state: .promised, createdAt: timestamp
        )
        let miles = EntitlementRecord(
            id: "snapshot-wallet-miles", family: .pointsMilesAccount, issuer: "中国国航", title: "凤凰知音会员账户",
            valueDisplay: "32500 里程", linkedHoldingIds: [account.id],
            buckets: [
                EntitlementBucket(label: "本月到期批次", quantity: ScaledQuantity(minorUnits: 120_000, unit: .miles),
                                  expiresAt: day.addingDays(6), batchID: "snapshot-miles-december"),
                EntitlementBucket(label: "次月到期批次", quantity: ScaledQuantity(minorUnits: 250_000, unit: .miles),
                                  expiresAt: day.addingDays(25), batchID: "snapshot-miles-january"),
            ],
            airlineMetadata: AirlineMetadata(
                programName: "凤凰知音", memberNumber: "CA0012345678", eliteTier: "金卡",
                qualifyingMiles: ScaledQuantity(minorUnits: 1_800_000, unit: .miles),
                qualifyingSegments: ScaledQuantity(minorUnits: 1_250, unit: .count), lastRefreshedAt: timestamp,
                qualifyingEvaluationCutoff: day.addingDays(13), tierExpiresAt: day.addingDays(105),
                accountTimeZone: "Asia/Shanghai"
            ),
            logs: [EntitlementLogEntry(id: "snapshot-miles-balance", kind: .balanceCheckpoint, deltaMinorUnits: 3_250_000,
                                       unit: .miles, effectiveAt: timestamp, origin: .airlineAPI, createdAt: timestamp)],
            createdAt: timestamp
        )
        let staleMiles = EntitlementRecord(
            id: "snapshot-wallet-stale-miles", family: .pointsMilesAccount, issuer: "中国南方航空", title: "明珠俱乐部会员账户",
            valueDisplay: "8600 里程",
            airlineMetadata: AirlineMetadata(programName: "明珠俱乐部", eliteTier: "银卡", lastRefreshedAt: timestamp,
                                              sessionNeedsReauth: true, tierExpiresAt: day.addingDays(60)),
            logs: [EntitlementLogEntry(id: "snapshot-stale-miles-balance", kind: .balanceCheckpoint, deltaMinorUnits: 860_000,
                                       unit: .miles, effectiveAt: timestamp, origin: .airlineAPI, createdAt: timestamp)],
            createdAt: timestamp
        )
        _ = try repository.grantEntitlements([voucher, pool, promised, miles, staleMiles], now: timestamp)
        let store = WorkspaceStore(container: container, fixedReferenceDate: day)
        let poolDetail = try XCTUnwrap(store.entitlementDetail(entitlementId: pool.id, contextHoldingId: card.id))
        let milesDetail = try XCTUnwrap(store.entitlementDetail(entitlementId: miles.id, contextHoldingId: account.id))
        let voucherDetail = try XCTUnwrap(store.entitlementDetail(entitlementId: voucher.id, contextHoldingId: card.id))
        let promisedDetail = try XCTUnwrap(store.entitlementDetail(entitlementId: promised.id, contextHoldingId: nil))
        let expiryRows = store.walletExpiryRows()
        let voucherExpiry = try XCTUnwrap(expiryRows.first { $0.entitlementID == voucher.id })
        let airlineKey = IssuerRegistry.canonicalKey(for: miles.issuer)
        let staleAirlineKey = IssuerRegistry.canonicalKey(for: staleMiles.issuer)
        let airline = try XCTUnwrap(store.airlineAccounts(forInstitutionKey: airlineKey).first)
        let qualification = try XCTUnwrap(airline.validityEvents.first { $0.kind == .qualification })
        let airlineExpiry = try XCTUnwrap(expiryRows.first { $0.entitlementID == miles.id })
        let staleAirline = try XCTUnwrap(store.airlineAccounts(forInstitutionKey: staleAirlineKey).first)
        XCTAssertEqual(poolDetail.linkedHoldings.count, 2)
        XCTAssertEqual(poolDetail.remainingBalance?.minorUnits, 550)
        XCTAssertEqual(voucherDetail.entitlement.credentialCode, code)
        XCTAssertEqual(promisedDetail.entitlement.state, .promised)
        XCTAssertEqual(airline.validityEvents.count, 3)
        XCTAssertTrue(staleAirline.entitlement.airlineMetadata.sessionNeedsReauth)
        XCTAssertTrue(staleAirline.validityEvents.isEmpty)

        let feeContainer = try DatabaseContainer(inMemory: true)
        let feeRepo = WalletRepository(container: feeContainer)
        let chargedFee = CardAnnualFee(
            policy: .charged,
            amountMinorUnits: 360_000,
            currency: .cny,
            waiver: AnnualFeeWaiverRule(kind: .points, targetMinorUnits: 10_000_000, note: "永久积分"),
            billingDate: day.addingDays(12)
        )
        var waivedFee = CardAnnualFee(
            policy: .charged,
            amountMinorUnits: 200_000,
            currency: .cny,
            waiver: AnnualFeeWaiverRule(kind: .spendAmount, targetMinorUnits: 18_000_000, currency: .cny),
            billingDate: day.addingDays(95)
        )
        waivedFee.setWaivedForCurrentCycle(true, asOf: day)
        let unwaivedCard = try feeRepo.saveHolding(HoldingRecord(
            id: "snapshot-fee-unwaived", kind: .card, institution: "招商银行", name: "经典白金卡",
            network: .unionpay, tier: .platinum, cardType: .credit, last4: "8821", region: "中国内地",
            annualFee: chargedFee, createdAt: timestamp, updatedAt: timestamp
        ), now: timestamp)
        let waivedCard = try feeRepo.saveHolding(HoldingRecord(
            id: "snapshot-fee-waived", kind: .card, institution: "中国工商银行", name: "牡丹香格里拉白金卡",
            network: .visa, tier: .platinum, cardType: .credit, last4: "4096", region: "中国内地",
            annualFee: waivedFee, createdAt: timestamp, updatedAt: timestamp
        ), now: timestamp)
        let longPrivilege = EntitlementRecord(
            id: "snapshot-fee-long-privilege",
            family: .standingPrivilege,
            issuer: "招商银行",
            title: "境外机场贵宾厅（龙腾 · 高端通道）",
            valueDisplay: "2026年8-12月免费享境外龙腾 · 单季境外满$5,000享四选一（境外接送1/境内接送2/携伴3/代驾4）",
            linkedHoldingIds: [unwaivedCard.id],
            expiresAt: "2026-12-31",
            state: .available,
            createdAt: timestamp
        )
        let poolBenefit = EntitlementRecord(
            id: "snapshot-fee-lounge-pool",
            family: .allowancePool,
            issuer: "招商银行",
            title: "机场贵宾厅（次数池）",
            valueDisplay: "5 次",
            linkedHoldingIds: [unwaivedCard.id],
            expiresAt: "2026-12-31",
            logs: [
                EntitlementLogEntry(
                    id: "snapshot-fee-lounge-grant",
                    kind: .balanceCheckpoint,
                    deltaMinorUnits: 500,
                    unit: .count,
                    effectiveAt: timestamp,
                    origin: .official,
                    createdAt: timestamp
                )
            ],
            state: .available,
            createdAt: timestamp
        )
        _ = try feeRepo.grantEntitlements([longPrivilege, poolBenefit], now: timestamp)
        let feeStore = WorkspaceStore(container: feeContainer, fixedReferenceDate: day)

        let noticeCard = try feeRepo.saveHolding(.init(
            id: "snapshot-spend-card", kind: .card, institution: "中国农业银行", name: "航旅联名白金卡",
            network: .unionpay, tier: .platinum, cardType: .credit, last4: "1234"
        ), now: timestamp)
        let notice = CardSpendNotice(items: [
            .init(label: "每月上限", text: "仅指定商户每月合计最多 3,000 分，每笔最多 300 分。"),
            .init(label: "适用范围", text: "机票、超市等 13 类商户，主附卡同一账户合计，不是全卡上限。"),
            .init(label: "兑换规则", text: "每 12 分兑 1 公里，每月 5 日、20 日自动转入，余分滚存。"),
            .init(label: "支付渠道", text: "微信、支付宝等按活动规则报名，活动不提高上述限额。")
        ], calculation: "按每元积 1 分，积满 3,000 分至少需要 ¥3,000 合格消费、至少 10 笔，折合 250 公里（3,000 ÷ 12）。",
        references: [
            OfferEntry(label: "积分细则", kind: .url, value: "https://example.invalid/terms", purpose: .reference),
            OfferEntry(label: "航司卡常见问题", kind: .url, value: "https://example.invalid/faq", purpose: .reference)
        ])
        _ = try feeRepo.grantEntitlements([
            .init(id: "snapshot-spend-rule", family: .standingPrivilege, issuer: noticeCard.institution,
                  title: "消费自动累积里程（12:1）", valueDisplay: "折算至少 ¥3,000，详见完整规则",
                  linkedHoldingIds: [noticeCard.id], rewardMetadata: .init(cardSpendNotice: notice), createdAt: timestamp),
            .init(id: "snapshot-spend-claim", family: .recurringClaimRight, issuer: noticeCard.institution,
                  title: "机场咖啡券", valueDisplay: "每月 1 次", linkedHoldingIds: [noticeCard.id],
                  state: .claimable, createdAt: timestamp)
        ], now: timestamp)
        let noticeStore = WorkspaceStore(container: feeContainer, fixedReferenceDate: day)
        let group = try XCTUnwrap(noticeStore.walletCardGroups().first { $0.id == noticeCard.id })
        XCTAssertEqual(group.spendNotices.map(\.notice), [notice])

        return [
            Snapshot("wallet-card-spend-notice", width: 610, height: 585) {
                WalletCardDetailView(store: noticeStore, holdingId: noticeCard.id,
                                     onEditHolding: { _ in }, onSelectEntitlement: { _, _ in })
            },
            Snapshot("compact-card-spend-notice-expanded", width: 310, height: 580) {
                CardSpendNoticeView(sections: group.spendNotices, onCopied: { _, _ in }, isExpanded: true)
                    .environment(\.isCompactDetail, true)
                    .padding(16)
                    .frame(maxHeight: .infinity, alignment: .top)
                    .background(DRColor.paper)
            },
            Snapshot("manual-create-spend-notice", width: 450, height: 500) {
                ManualCreateSheetView(store: noticeStore, kind: .entitlement, tracksExistingOffer: false,
                                      entitlementFamily: .standingPrivilege)
            },
            Snapshot("wallet-card-annual-fee-strip", width: 380, height: 144) {
                VStack(spacing: 4) {
                    CardAnnualFeeStripView(
                        holding: unwaivedCard, fee: chargedFee, store: feeStore,
                        isSelected: true, onSelect: {}, onEditHolding: { _ in }
                    )
                    CardAnnualFeeStripView(
                        holding: waivedCard, fee: waivedFee, store: feeStore,
                        isSelected: false, onSelect: {}, onEditHolding: { _ in }
                    )
                }
                .padding(8)
                .background(DRColor.listBackground)
            },
            Snapshot("wallet-card-annual-fee-detail", width: 610, height: 520) {
                WalletCardDetailView(
                    store: feeStore, holdingId: unwaivedCard.id,
                    onEditHolding: { _ in }, onSelectEntitlement: { _, _ in }
                )
            },
            Snapshot("wallet-card-profile-annual-fee", width: 450, height: 620) {
                HoldingProfileEditorSheet(store: feeStore, holding: unwaivedCard)
            },
            Snapshot("wallet-expiry-rows", width: 400, height: 140) {
                VStack(spacing: 4) {
                    WalletExpiryRowView(row: voucherExpiry, store: store, isSelected: true)
                    WalletExpiryRowView(row: airlineExpiry, store: store, onOpenAirlineMember: { _ in })
                }
                .padding(8)
                .background(DRColor.listBackground)
            },
            Snapshot("wallet-voucher-detail", width: 610, height: 560) {
                WalletDetailView(store: store, entitlementId: voucher.id, contextHoldingId: card.id)
            },
            Snapshot("wallet-pool-detail", width: 610, height: 650) {
                WalletDetailView(store: store, entitlementId: pool.id, contextHoldingId: card.id)
            },
            Snapshot("compact-wallet-detail", width: 260, height: 680) {
                WalletDetailView(store: store, entitlementId: pool.id, contextHoldingId: card.id)
                    .adaptiveDetailLayout()
            },
            Snapshot("wallet-miles-detail", width: 610, height: 720) {
                WalletDetailView(store: store, entitlementId: miles.id, contextHoldingId: account.id)
            },
            Snapshot("wallet-airlines-list", width: 380, height: 500) {
                AirlineMembershipsListColumnView(
                    store: store,
                    scrollbarGutter: 8,
                    onStartOnboarding: { _ in },
                    onOpenConnectPicker: {},
                    onOpenManualCreate: {}
                )
                .background(DRColor.listBackground)
            },
            Snapshot("wallet-airlines-empty", width: 380, height: 560) {
                AirlineMembershipsListColumnView(
                    store: feeStore,
                    scrollbarGutter: 8,
                    onStartOnboarding: { _ in },
                    onOpenConnectPicker: {},
                    onOpenManualCreate: {}
                )
                .background(DRColor.listBackground)
            },
            Snapshot("wallet-promised-detail", width: 610, height: 560) {
                WalletDetailView(store: store, entitlementId: promised.id, contextHoldingId: nil)
            },
            Snapshot("wallet-stale-miles-detail", width: 610, height: 560) {
                WalletDetailView(store: store, entitlementId: staleMiles.id, contextHoldingId: nil)
            },
            Snapshot("wallet-card-profile", width: 450, height: 380) {
                HoldingProfileEditorSheet(store: store, holding: card)
            },
            Snapshot("wallet-account-profile", width: 420, height: 310) {
                HoldingProfileEditorSheet(store: store, holding: account)
            },
            Snapshot("wallet-pool-deduction", width: 390, height: 240) {
                PoolDeductionSheet(store: store, detail: poolDetail)
            },
            Snapshot("wallet-pool-calibration", width: 380, height: 180) {
                BalanceCalibrationSheet(store: store, detail: poolDetail)
            },
            Snapshot("wallet-miles-calibration", width: 380, height: 180) {
                BalanceCalibrationSheet(store: store, detail: milesDetail)
            },
            Snapshot("wallet-pool-ledger", width: 420, height: 240) {
                PoolLedgerSheet(detail: poolDetail)
            },
            Snapshot("wallet-voucher-credential", width: 400, height: 540) {
                VoucherCredentialSheet(store: store, entitlement: voucherDetail.entitlement, code: code)
            },
            Snapshot("wallet-manual-delivery", width: 380, height: 250) {
                ManualDeliverySheet(store: store, entitlement: promisedDetail.entitlement)
            },
            Snapshot("airline-member-summary", width: 380, height: 370) {
                AirlineMemberPopoverView(store: store, institutionKey: airlineKey, accountId: miles.id,
                                         onOpenInWallet: { _ in }, onEditHolding: { _ in })
                    .background(DRColor.sheetBackground)
            },
            Snapshot("airline-member-validity", width: 380, height: 516) {
                AirlineMemberPopoverView(store: store, institutionKey: airlineKey, accountId: miles.id,
                                         initialFocus: qualification.identity, onOpenInWallet: { _ in })
                    .background(DRColor.sheetBackground)
            },
            Snapshot("airline-member-stale", width: 380, height: 460) {
                AirlineMemberPopoverView(store: store, institutionKey: staleAirlineKey, accountId: staleMiles.id,
                                         onOpenInWallet: { _ in })
                    .background(DRColor.sheetBackground)
            },
        ]
    }
}
