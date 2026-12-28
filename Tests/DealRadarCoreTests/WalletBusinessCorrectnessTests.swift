import Foundation
import GRDB
import Testing
@testable import DealRadarCore

@Suite("Wallet Business Correctness — Pool Attribution, Calibration Undo & Available Totals")
struct WalletBusinessCorrectnessTests {
    private let shanghaiTZ = TimeZone(identifier: "Asia/Shanghai")!

    // MARK: - Group 4: Explicit Non-Matching Service Never Auto-Debits Unrelated Pool

    @Test("Explicit untracked service name never falls back to bank-only or card-only auto-debit or overwrite")
    func testExplicitUntrackedServiceDoesNotDebitUnrelatedPool() throws {
        let db = try DatabaseContainer(inMemory: true)
        let wallet = WalletRepository(container: db)
        let sources = SourceRepository(container: db)
        let t0 = "2026-12-01T08:00:00.000Z"
        let t1 = "2026-12-16T10:00:00.000Z"
        let t2 = "2026-12-16T10:05:00.000Z"
        let t3 = "2026-12-16T10:10:00.000Z"

        let card = HoldingRecord(
            id: "card-ns-1234",
            kind: .card,
            institution: "Northstar Bank",
            name: "Northstar Platinum",
            network: .unionpay,
            tier: .platinum,
            cardType: .credit,
            last4: "1234"
        )
        _ = try wallet.saveHolding(card, now: t0)

        let loungePool = EntitlementRecord(
            id: "pool-ns-lounge",
            family: .allowancePool,
            issuer: "Northstar Bank",
            title: "Lounge Access",
            valueDisplay: "6次",
            linkedHoldingIds: [card.id],
            logs: [
                EntitlementLogEntry(
                    id: "grant-ns-lounge",
                    kind: .grant,
                    deltaMinorUnits: 600,
                    unit: .count,
                    effectiveAt: t0,
                    origin: .manualMac,
                    createdAt: t0
                )
            ],
            state: .available,
            createdAt: t0
        )
        _ = try wallet.grantEntitlements([loungePool], now: t0)

        // 1. Usage receipt naming an untracked service ("Dental Care") with matching cardLast4 -> rejected.
        let dentalSrc = try sources.captureSource(
            SourceRecord(
                id: "src-ns-dental",
                kind: .messages,
                streamKey: "sms:ns",
                receivedAt: t1,
                rawText: "Northstar Bank: card 1234 Dental Care redeemed 1 visit. Also explore Lounge Access.",
                blocks: [SourceBlock(id: "B1", author: "10001", text: "Northstar Bank: card 1234 Dental Care redeemed 1 visit. Also explore Lounge Access.")]
            ),
            now: t1
        )
        let dentalFact = FactReadItem(
            src: "B1",
            category: .usage,
            polarity: .confirmed,
            issuer: "Northstar Bank",
            campaignName: "Dental Care",
            summary: "Dental Care used 1",
            amount: 1,
            unit: .count,
            cardLast4: "1234"
        )
        let dentalOutcome = try sources.receipts.ingestEntitlementReceipt(dentalFact, sourceId: dentalSrc.id, now: t1)
        #expect(dentalOutcome == .rejected(reason: "no_matching_allowance_pool"))

        // 2. Balance checkpoint naming another untracked service ("Airport Shuttle") -> rejected.
        let shuttleSrc = try sources.captureSource(
            SourceRecord(
                id: "src-ns-shuttle",
                kind: .messages,
                streamKey: "sms:ns",
                receivedAt: t2,
                rawText: "Northstar Bank: Airport Shuttle remaining 1 visit.",
                blocks: [SourceBlock(id: "B1", author: "10001", text: "Northstar Bank: Airport Shuttle remaining 1 visit.")]
            ),
            now: t2
        )
        let shuttleFact = FactReadItem(
            src: "B1",
            category: .balanceCheckpoint,
            polarity: .confirmed,
            issuer: "Northstar Bank",
            campaignName: "Airport Shuttle",
            summary: "Airport Shuttle remaining 1",
            amount: 1,
            unit: .count
        )
        let shuttleOutcome = try sources.receipts.ingestEntitlementReceipt(shuttleFact, sourceId: shuttleSrc.id, now: t2)
        #expect(shuttleOutcome == .rejected(reason: "no_matching_allowance_pool"))

        let unchanged = try #require(try wallet.fetchEntitlement(id: loungePool.id))
        #expect(BalanceCalculator.remainingBalance(from: unchanged.logs)?.minorUnits == 600)

        // 3. Matching service name still applies cleanly via the shared internal transaction entry point.
        let matchSrc = try sources.captureSource(
            SourceRecord(
                id: "src-ns-lounge",
                kind: .messages,
                streamKey: "sms:ns",
                receivedAt: t3,
                rawText: "Northstar Bank: card 1234 Lounge Access redeemed 1 visit.",
                blocks: [SourceBlock(id: "B1", author: "10001", text: "Northstar Bank: card 1234 Lounge Access redeemed 1 visit.")]
            ),
            now: t3
        )
        let matchFact = FactReadItem(
            src: "B1",
            category: .usage,
            polarity: .confirmed,
            issuer: "Northstar Bank",
            campaignName: "Lounge Access",
            summary: "Lounge Access used 1",
            amount: 1,
            unit: .count,
            cardLast4: "1234"
        )
        let matchOutcome = try db.writer.write { rawDB in
            try ReceiptConfirmationService.ingestEntitlementReceipt(
                matchFact, sourceId: matchSrc.id, now: t3, undoScope: db.undoScope, in: rawDB
            )
        }
        guard case .applied(let applied) = matchOutcome else {
            Issue.record("Expected matching service receipt to apply, got \(matchOutcome)")
            return
        }
        #expect(applied.entitlement.id == loungePool.id)
        #expect(applied.remainingBalance?.minorUnits == 500)
    }

    // MARK: - Group 5: Card-Network & Third-Party Pools Linked to Bank Cards

    @Test("Card-network and third-party pools match linked bank cards by last4 and queue pending when ambiguous")
    func testCardNetworkAndThirdPartyPoolCardAssociation() throws {
        let db = try DatabaseContainer(inMemory: true)
        let wallet = WalletRepository(container: db)
        let sources = SourceRepository(container: db)
        let t0 = "2026-12-01T08:00:00.000Z"
        let t1 = "2026-12-16T11:00:00.000Z"
        let t2 = "2026-12-16T11:05:00.000Z"
        let t3 = "2026-12-16T11:10:00.000Z"
        let t4 = "2026-12-16T11:15:00.000Z"

        let unionpayCard = HoldingRecord(
            id: "card-meridian-6666",
            kind: .card,
            institution: "Meridian Bank",
            name: "Meridian Diamond",
            network: .unionpay,
            tier: .infinite,
            cardType: .credit,
            last4: "6666"
        )
        let visaCard = HoldingRecord(
            id: "card-meridian-visa-6666",
            kind: .card,
            institution: "Meridian Bank",
            name: "Meridian Visa",
            network: .visa,
            tier: .platinum,
            cardType: .credit,
            last4: "6666"
        )
        _ = try wallet.saveHolding(unionpayCard, now: t0)
        _ = try wallet.saveHolding(visaCard, now: t0)

        let networkShuttle = EntitlementRecord(
            id: "pool-net-shuttle",
            family: .allowancePool,
            issuer: "unionpay",
            title: "Network Shuttle",
            valueDisplay: "4次",
            linkedHoldingIds: [unionpayCard.id],
            logs: [
                EntitlementLogEntry(
                    id: "grant-net-shuttle",
                    kind: .grant,
                    deltaMinorUnits: 400,
                    unit: .count,
                    effectiveAt: t0,
                    origin: .manualMac,
                    createdAt: t0
                )
            ],
            state: .available,
            createdAt: t0
        )
        _ = try wallet.grantEntitlements([networkShuttle], now: t0)

        // 1. Exact service title + linked bank card last4 -> applies to networkShuttle (4 -> 3).
        let src1 = try sources.captureSource(
            SourceRecord(
                id: "src-net-1",
                kind: .messages,
                streamKey: "sms:net",
                receivedAt: t1,
                rawText: "Card 6666 redeemed 1 Network Shuttle visit.",
                blocks: [SourceBlock(id: "B1", author: "10002", text: "Card 6666 redeemed 1 Network Shuttle visit.")]
            ),
            now: t1
        )
        let fact1 = FactReadItem(
            src: "B1",
            category: .usage,
            polarity: .confirmed,
            issuer: "unionpay",
            campaignName: "Network Shuttle",
            summary: "Network Shuttle used 1",
            amount: 1,
            unit: .count,
            cardLast4: "6666"
        )
        let outcome1 = try sources.receipts.ingestEntitlementReceipt(fact1, sourceId: src1.id, now: t1)
        guard case .applied(let applied1) = outcome1 else {
            Issue.record("Expected card-network pool linked to bank card 6666 to match, got \(outcome1)")
            return
        }
        #expect(applied1.entitlement.id == networkShuttle.id)
        #expect(applied1.remainingBalance?.minorUnits == 300)

        // 2. Add an unlinked network pool; generic cardLast4 receipt must queue pending across BOTH pools.
        let networkLounge = EntitlementRecord(
            id: "pool-net-lounge",
            family: .allowancePool,
            issuer: "unionpay",
            title: "Network Lounge",
            valueDisplay: "2次",
            linkedHoldingIds: [],
            logs: [
                EntitlementLogEntry(
                    id: "grant-net-lounge",
                    kind: .grant,
                    deltaMinorUnits: 200,
                    unit: .count,
                    effectiveAt: t0,
                    origin: .manualMac,
                    createdAt: t0
                )
            ],
            state: .available,
            createdAt: t0
        )
        _ = try wallet.grantEntitlements([networkLounge], now: t0)

        let src2 = try sources.captureSource(
            SourceRecord(
                id: "src-net-2",
                kind: .messages,
                streamKey: "sms:net",
                receivedAt: t2,
                rawText: "Card 6666 redeemed 1 benefit visit.",
                blocks: [SourceBlock(id: "B1", author: "10002", text: "Card 6666 redeemed 1 benefit visit.")]
            ),
            now: t2
        )
        let fact2 = FactReadItem(
            src: "B1",
            category: .usage,
            polarity: .confirmed,
            issuer: "unionpay",
            campaignName: nil,
            summary: "Card 6666 used 1 benefit",
            amount: 1,
            unit: .count,
            cardLast4: "6666"
        )
        let outcome2 = try sources.receipts.ingestEntitlementReceipt(fact2, sourceId: src2.id, now: t2)
        guard case .queuedPending(let pending2) = outcome2 else {
            Issue.record("Expected generic network receipt to queue ambiguous pending, got \(outcome2)")
            return
        }
        #expect(pending2.candidateEntitlementIds == ["pool-net-lounge", "pool-net-shuttle"])
        #expect(BalanceCalculator.remainingBalance(from: try #require(try wallet.fetchEntitlement(id: networkLounge.id)).logs)?.minorUnits == 200)
        #expect(BalanceCalculator.remainingBalance(from: try #require(try wallet.fetchEntitlement(id: networkShuttle.id)).logs)?.minorUnits == 300)

        // 3. Conflicting network card (Visa 6666) must not match a UnionPay receipt directly.
        let wrongNetworkPool = EntitlementRecord(
            id: "pool-net-wrong-card",
            family: .allowancePool,
            issuer: "unionpay",
            title: "Network Dining",
            valueDisplay: "2次",
            linkedHoldingIds: [visaCard.id],
            logs: [EntitlementLogEntry(id: "g-wrong", kind: .grant, deltaMinorUnits: 200, unit: .count, effectiveAt: t0, origin: .manualMac, createdAt: t0)]
        )
        let wrongMatch = EvidenceGuard.resolveAllowancePoolCandidates(
            for: FactReadItem(src: "B1", category: .usage, polarity: .confirmed, issuer: "unionpay", campaignName: "Network Dining", summary: "used 1", amount: 1, unit: .count, cardLast4: "6666"),
            source: src1,
            anchor: "B1",
            candidateEntitlements: [wrongNetworkPool],
            holdings: [visaCard]
        )
        #expect(wrongMatch.isEmpty)

        // 4. Third-party provider pool ("AeroPass") linked to Meridian Bank card 6666 matches via explicit link.
        let thirdPartyPool = EntitlementRecord(
            id: "pool-aeropass",
            family: .allowancePool,
            issuer: "AeroPass",
            title: "Terminal Lounge",
            valueDisplay: "3次",
            linkedHoldingIds: [unionpayCard.id],
            logs: [EntitlementLogEntry(id: "g-ap", kind: .grant, deltaMinorUnits: 300, unit: .count, effectiveAt: t0, origin: .manualMac, createdAt: t0)]
        )
        _ = try wallet.grantEntitlements([thirdPartyPool], now: t0)
        let src3 = try sources.captureSource(
            SourceRecord(
                id: "src-ap-1",
                kind: .messages,
                streamKey: "sms:ap",
                receivedAt: t3,
                rawText: "AeroPass: card 6666 Terminal Lounge used 1 visit.",
                blocks: [SourceBlock(id: "B1", author: "10003", text: "AeroPass: card 6666 Terminal Lounge used 1 visit.")]
            ),
            now: t3
        )
        let outcome3 = try sources.receipts.ingestEntitlementReceipt(
            FactReadItem(src: "B1", category: .usage, polarity: .confirmed, issuer: "AeroPass", campaignName: "Terminal Lounge", summary: "Terminal Lounge used 1", amount: 1, unit: .count, cardLast4: "6666"),
            sourceId: src3.id,
            now: t4
        )
        guard case .applied(let applied3) = outcome3 else {
            Issue.record("Expected third-party pool linked to bank card 6666 to match, got \(outcome3)")
            return
        }
        #expect(applied3.entitlement.id == thirdPartyPool.id)
        #expect(applied3.remainingBalance?.minorUnits == 200)
    }

    // MARK: - Group 15: Undoing Mileage Calibration Restores Verified Expiry Batches

    @Test("Undoing manual mileage calibration restores verified expiry batches without overriding stale sessions or newer refreshes")
    func testUndoAirlineCalibrationRestoresVerifiedExpiryState() throws {
        let db = try DatabaseContainer(inMemory: true)
        let wallet = WalletRepository(container: db)

        let t1 = "2026-12-10T01:00:00.000Z"
        let t2 = "2026-12-10T01:05:00.000Z"
        let t3 = "2026-12-10T01:06:00.000Z"
        let t4 = "2026-12-10T01:07:00.000Z"
        let t5 = "2026-12-10T01:08:00.000Z"
        let checkNow = ISO8601Timestamp.date(from: "2026-12-16T02:00:00.000Z")!
        let reminderNow = ISO8601Timestamp.date(from: "2026-12-11T01:00:00.000Z")!

        let baseAccount = EntitlementRecord(
            id: "air-synth-1",
            family: .pointsMilesAccount,
            issuer: "Skyward Miles",
            title: "Skyward Rewards",
            valueDisplay: "50000里程",
            airlineMetadata: AirlineMetadata(programName: "Skyward Rewards", accountTimeZone: "Asia/Shanghai"),
            state: .available,
            createdAt: t1
        )
        _ = try wallet.grantEntitlements([baseAccount], now: t1)

        let batch = EntitlementBucket(
            label: "2026-12-20 Expiry Batch",
            quantity: ScaledQuantity(minorUnits: 500_000, unit: .miles),
            expiresAt: CivilDate(year: 2026, month: 12, day: 20),
            kind: .redeemableExpiry,
            batchID: "b-2026-12"
        )
        let refreshed = try wallet.recordAirlineRefresh(
            basedOn: baseAccount,
            verifiedMetadata: AirlineMetadata(programName: "Skyward Rewards", accountTimeZone: "Asia/Shanghai"),
            redeemableBatches: [batch],
            availableMiles: ScaledQuantity(minorUnits: 5_000_000, unit: .miles),
            now: t1
        )

        // 1. Calibrate and undo the sole calibration -> balance & expiry events/reminders fully restored.
        let cal1 = EntitlementLogEntry(
            id: "cal-1",
            kind: .calibration,
            deltaMinorUnits: 4_800_000,
            unit: .miles,
            effectiveAt: t2,
            origin: .manualMac,
            createdAt: t2
        )
        let calibrated = try wallet.recordBalanceCheckpoint(
            entitlementId: refreshed.id,
            checkpoint: cal1,
            basedOn: refreshed,
            now: t2
        )
        #expect(calibrated.airlineMetadata.redeemableBatchesPendingVerification == true)
        #expect(CalendarPlanner.planAirlineValidityEvents(entitlements: [calibrated], localTimeZone: shanghaiTZ).isEmpty)

        let restored = try wallet.softDeleteEntitlementLog(entitlementId: calibrated.id, logId: cal1.id, now: t3)
        #expect(BalanceCalculator.remainingBalance(from: restored.logs)?.minorUnits == 5_000_000)
        #expect(restored.airlineMetadata.calibratedAt == nil)
        #expect(restored.airlineMetadata.redeemableBatchesPendingVerification == false)
        #expect(restored.airlineMetadata.lastRefreshedAt == t1)
        #expect(restored.airlineMetadata.redeemableVerifiedAt == t1)
        #expect(CalendarPlanner.planAirlineValidityEvents(entitlements: [restored], localTimeZone: shanghaiTZ).count == 1)
        #expect(PendingActionPlanner.plan(
            offers: [], participations: [], entitlements: [restored],
            now: checkNow, localTimeZone: shanghaiTZ
        ).badgeCount == 1)
        #expect(CalendarPlanner.planReminders(
            offers: [], participations: [], entitlements: [restored],
            profile: UserProfileRecord(),
            now: reminderNow, localTimeZone: shanghaiTZ
        ).count == 2)

        // 2. Multiple calibrations: undoing only the newer one keeps pendingVerification true until all post-refresh calibrations are undone.
        let calA = EntitlementLogEntry(id: "cal-a", kind: .calibration, deltaMinorUnits: 4_700_000, unit: .miles, effectiveAt: t3, origin: .manualMac, createdAt: t3)
        let withA = try wallet.recordBalanceCheckpoint(entitlementId: restored.id, checkpoint: calA, basedOn: restored, now: t3)
        let calB = EntitlementLogEntry(id: "cal-b", kind: .calibration, deltaMinorUnits: 4_600_000, unit: .miles, effectiveAt: t4, origin: .manualMac, createdAt: t4)
        let withB = try wallet.recordBalanceCheckpoint(entitlementId: withA.id, checkpoint: calB, basedOn: withA, now: t4)

        let afterUndoB = try wallet.softDeleteEntitlementLog(entitlementId: withB.id, logId: calB.id, now: t5)
        #expect(afterUndoB.airlineMetadata.calibratedAt == t3)
        #expect(afterUndoB.airlineMetadata.redeemableBatchesPendingVerification == true)
        #expect(CalendarPlanner.planAirlineValidityEvents(entitlements: [afterUndoB], localTimeZone: shanghaiTZ).isEmpty)

        // 3. Stale session control: undoing calibration on a sessionNeedsReauth snapshot still suppresses events.
        let stale = try wallet.recordAirlineRefresh(basedOn: afterUndoB, verifiedMetadata: nil, now: "2026-12-10T01:09:00.000Z")
        let staleAfterUndoA = try wallet.softDeleteEntitlementLog(entitlementId: stale.id, logId: calA.id, now: "2026-12-10T01:10:00.000Z")
        #expect(staleAfterUndoA.airlineMetadata.calibratedAt == nil)
        #expect(staleAfterUndoA.airlineMetadata.redeemableBatchesPendingVerification == false)
        #expect(staleAfterUndoA.airlineMetadata.sessionNeedsReauth == true)
        #expect(CalendarPlanner.planAirlineValidityEvents(entitlements: [staleAfterUndoA], localTimeZone: shanghaiTZ).isEmpty)

        // 4. Local reconciliation helper clears stale calibratedAt once merged ledger tombstones the calibration.
        var simulatedMerged = calibrated
        simulatedMerged.ledger = LocalMerge.mergeEntitlementLogs(calibrated.ledger, restored.ledger)
        WalletRepository.reconcileAirlineCalibrationMetadata(&simulatedMerged)
        #expect(simulatedMerged.airlineMetadata.calibratedAt == nil)
        #expect(simulatedMerged.airlineMetadata.redeemableBatchesPendingVerification == false)
    }

    // MARK: - Group 35: deduplicatedTotalBalance Filters by Family and Available State

    @Test("deduplicatedTotalBalance counts only available balance-bearing families and ignores redeemed vouchers or expired pools")
    func testDeduplicatedTotalBalanceExcludesVouchersAndInactivePools() throws {
        let db = try DatabaseContainer(inMemory: true)
        let wallet = WalletRepository(container: db)
        let t0 = "2026-12-01T08:00:00.000Z"
        let t1 = "2026-12-10T09:00:00.000Z"

        let activePool = EntitlementRecord(
            id: "pool-avail",
            family: .allowancePool,
            issuer: "Northstar Bank",
            title: "Lounge Access",
            valueDisplay: "6次",
            logs: [EntitlementLogEntry(id: "g-avail", kind: .grant, deltaMinorUnits: 600, unit: .count, effectiveAt: t0, origin: .manualMac, createdAt: t0)],
            state: .available,
            createdAt: t0
        )
        let expiredPool = EntitlementRecord(
            id: "pool-expired",
            family: .allowancePool,
            issuer: "Northstar Bank",
            title: "Old Lounge Access",
            valueDisplay: "3次",
            expiresAt: "2025-12-31",
            logs: [EntitlementLogEntry(id: "g-exp", kind: .grant, deltaMinorUnits: 300, unit: .count, effectiveAt: "2025-01-01T00:00:00.000Z", origin: .manualMac, createdAt: "2025-01-01T00:00:00.000Z")],
            state: .expired,
            createdAt: "2025-01-01T00:00:00.000Z"
        )
        let promisedPool = EntitlementRecord(
            id: "pool-promised",
            family: .allowancePool,
            issuer: "Northstar Bank",
            title: "Pending Bonus Visits",
            valueDisplay: "2次",
            logs: [EntitlementLogEntry(id: "g-prom", kind: .grant, deltaMinorUnits: 200, unit: .count, effectiveAt: t0, origin: .official, createdAt: t0)],
            state: .promised,
            createdAt: t0
        )
        let voucher1 = EntitlementRecord(
            id: "voucher-1",
            originKey: "synth:v1",
            family: .voucherInstance,
            issuer: "Northstar Bank",
            title: "25 Voucher #1",
            valueDisplay: "¥25",
            state: .available,
            createdAt: t0
        )
        let voucher2 = EntitlementRecord(
            id: "voucher-2",
            originKey: "synth:v2",
            family: .voucherInstance,
            issuer: "Northstar Bank",
            title: "25 Voucher #2",
            valueDisplay: "¥25",
            state: .available,
            createdAt: t0
        )
        let milesAccount = EntitlementRecord(
            id: "miles-1",
            family: .pointsMilesAccount,
            issuer: "Skyward Miles",
            title: "Skyward Rewards",
            valueDisplay: "50000里程",
            logs: [EntitlementLogEntry(id: "ckpt-m", kind: .balanceCheckpoint, deltaMinorUnits: 5_000_000, unit: .miles, effectiveAt: t0, origin: .airlineAPI, createdAt: t0)],
            state: .available,
            createdAt: t0
        )

        let granted = try wallet.grantEntitlements([activePool, expiredPool, promisedPool, voucher1, voucher2, milesAccount], now: t0)
        let v1ID = granted[3].id
        let v2ID = granted[4].id

        _ = try wallet.recordEntitlementUse(
            entitlementId: v1ID,
            entry: EntitlementLogEntry(id: "use-v1", kind: .use, deltaMinorUnits: -100, unit: .count, effectiveAt: t1, origin: .manualMac, createdAt: t1),
            now: t1
        )
        _ = try wallet.recordEntitlementUse(
            entitlementId: v2ID,
            entry: EntitlementLogEntry(id: "use-v2", kind: .use, deltaMinorUnits: -100, unit: .count, effectiveAt: t1, origin: .manualMac, createdAt: t1),
            now: t1
        )

        let active = try wallet.fetchActiveEntitlements()
        #expect(BalanceCalculator.deduplicatedTotalBalance(for: active, unit: .count).minorUnits == 600)
        #expect(BalanceCalculator.deduplicatedTotalBalance(for: active + [activePool, activePool], unit: .count).minorUnits == 600)
        #expect(BalanceCalculator.deduplicatedTotalBalance(for: active, unit: .miles).minorUnits == 5_000_000)
        #expect(BalanceCalculator.deduplicatedTotalBalance(for: active, unit: .miles, families: [.allowancePool]).minorUnits == 0)
    }

    @Test("D6: PendingActionPlanner deduplicates SMS mileage expiry alerts once official airline account is verified while keeping real flight coupons")
    func verifiedOfficialAirlineAccountSupersedesSMSMileageExpiryAlertsInPendingActions() {
        let tz = TimeZone(identifier: "Asia/Shanghai")!
        let now = ISO8601Timestamp.date(from: "2026-12-28T06:00:00.000Z")!

        let smsMileageExpiry = EntitlementRecord(
            id: "sms-csair-302",
            family: .voucherInstance,
            issuer: "南航",
            title: "南航会员卡尾号 7382 有 302 里程即将到期",
            valueDisplay: "302里程",
            expiresAt: "2026-12-31",
            state: .available,
            createdAt: "2026-12-20T00:00:00.000Z"
        )
        let realFlightCoupon = EntitlementRecord(
            id: "sms-csair-coupon",
            family: .voucherInstance,
            issuer: "中国南方航空",
            title: "中国南方航空 50 元机票优惠券",
            valueDisplay: "¥50",
            expiresAt: "2026-12-31",
            state: .available,
            createdAt: "2026-12-20T00:00:00.000Z"
        )

        // Before official verification: both SMS expiry alert and flight coupon appear in Pending Actions.
        let before = PendingActionPlanner.plan(
            offers: [],
            participations: [],
            entitlements: [smsMileageExpiry, realFlightCoupon],
            now: now,
            localTimeZone: tz
        )
        let beforeIDs = Set(before.items.map(\.targetRecordID))
        #expect(beforeIDs.contains(smsMileageExpiry.id))
        #expect(beforeIDs.contains(realFlightCoupon.id))

        // After official direct-API verification: SMS mileage expiry alert is suppressed while official batch + flight coupon stay.
        var officialMeta = AirlineMetadata(
            programName: "明珠俱乐部",
            lastRefreshedAt: "2026-12-28T05:00:00.000Z",
            sessionNeedsReauth: false,
            accountTimeZone: "Asia/Shanghai"
        )
        officialMeta.redeemableVerifiedAt = "2026-12-28T05:00:00.000Z"
        let officialAccount = EntitlementRecord(
            id: "official-csair",
            family: .pointsMilesAccount,
            issuer: "中国南方航空",
            title: "明珠俱乐部会员账户",
            valueDisplay: "42850里程",
            buckets: [
                EntitlementBucket(
                    label: "2026-12-31 到期里程",
                    quantity: ScaledQuantity(minorUnits: 30_200, unit: .miles),
                    expiresAt: CivilDate(year: 2026, month: 12, day: 31),
                    kind: .redeemableExpiry
                )
            ],
            airlineMetadata: officialMeta,
            logs: [
                EntitlementLogEntry(
                    id: "ckpt-csair",
                    kind: .balanceCheckpoint,
                    deltaMinorUnits: 4_285_000,
                    unit: .miles,
                    effectiveAt: "2026-12-28T05:00:00.000Z",
                    origin: .airlineAPI,
                    createdAt: "2026-12-28T05:00:00.000Z"
                )
            ],
            state: .available,
            createdAt: "2026-12-28T05:00:00.000Z"
        )

        let after = PendingActionPlanner.plan(
            offers: [],
            participations: [],
            entitlements: [smsMileageExpiry, realFlightCoupon, officialAccount],
            now: now,
            localTimeZone: tz
        )
        let afterIDs = Set(after.items.map(\.targetRecordID))
        #expect(!afterIDs.contains(smsMileageExpiry.id))
        #expect(afterIDs.contains(realFlightCoupon.id))
        #expect(afterIDs.contains(officialAccount.id))
    }
}
