import Foundation
import Testing
@testable import DealRadarCore

private actor WalletNotificationCenter: NotificationCenterClient {
    private var requests: [String: PendingNotificationSnapshot] = [
        "system:unrelated": .init(identifier: "system:unrelated", title: "Other", body: "Keep", fireDate: nil)
    ]

    func pendingRequests() -> [PendingNotificationSnapshot] { Array(requests.values) }

    func removePendingRequests(withIdentifiers identifiers: [String]) {
        for id in identifiers { requests[id] = nil }
    }

    func schedule(_ reminder: ScheduledReminder) {
        requests[reminder.stableID] = .init(
            identifier: reminder.stableID, title: reminder.title, body: reminder.body,
            fireDate: reminder.fireDate, isMustGrab: reminder.isMustGrab
        )
    }
}

@Suite("Wallet notification reconciliation")
struct WalletNotificationReconciliationTests {
    @Test("Card, batch and voucher alerts are stable, replaced on date changes and removed on completion or mute")
    func reconcileWalletChanges() async throws {
        let repo = WalletRepository(container: try DatabaseContainer(inMemory: true))
        let center = WalletNotificationCenter()
        let reconciler = NotificationReconciler(walletRepository: repo, client: center)
        let today = CivilDate(year: 2026, month: 12, day: 26)
        let zone = ISO8601Timestamp.shanghaiTimeZone
        let now = try #require(today.date(in: zone.identifier, hour: 7, minute: 0))
        let due = CivilDate(year: 2027, month: 1, day: 3)
        func reconcile() async throws -> NotificationReconcileSummary {
            try await reconciler.reconcile(now: now, horizonDays: 12, localTimeZone: zone)
        }

        var card = HoldingRecord(
            id: "card", kind: .card, institution: "Bank", name: "Card",
            annualFee: CardAnnualFee(policy: .charged, amountMinorUnits: 5000, billingDate: due)
        )
        card.billingCycle = CardBillingCycle(dueRule: .fixedDay(5))
        let original = try repo.saveHolding(card)
        _ = try repo.grantEntitlements([
            EntitlementRecord(id: "pool", family: .allowancePool, issuer: "Bank", title: "Points", valueDisplay: "1"),
            EntitlementRecord(id: "voucher", family: .voucherInstance, issuer: "Bank", title: "Voucher", valueDisplay: "1", expiresAt: due.isoString)
        ])
        func setBatchExpiry(_ day: CivilDate) throws {
            _ = try repo.recordRollingBatchGrant(
                entitlementId: "pool", label: "Reward", quantity: .init(minorUnits: 100, unit: .points),
                availableFrom: today, expiresAt: day, batchID: "batch", asOf: today
            )
        }
        try setBatchExpiry(due.addingDays(1))
        let initial = try await reconcile()
        #expect(initial == .init(desiredCount: 8, addedCount: 8, removedCount: 0, unchangedCount: 0))
        let unchanged = try await reconcile()
        #expect(unchanged == .init(desiredCount: 8, addedCount: 0, removedCount: 0, unchangedCount: 8))

        card.billingCycle?.dueRule = .fixedDay(4)
        let corrected = try repo.saveHolding(card, basedOn: original)
        try setBatchExpiry(due)
        let changed = try await reconcile()
        #expect(changed == .init(desiredCount: 8, addedCount: 4, removedCount: 4, unchangedCount: 4))
        let pending = await center.pendingRequests()
        let repayments = pending.filter { $0.identifier.hasPrefix("repayment:") }
        #expect(Set(repayments.compactMap(\.fireDate).map { CalendarPlanner.civilDate(of: $0, in: zone) }) == [due.addingDays(-2), due])
        #expect(Set(pending.filter { $0.identifier.hasPrefix("wallet_batch:") }.map(\.identifier)) == [
            "wallet_batch:pool:2027-01-03:7d", "wallet_batch:pool:2027-01-03:1d"
        ])

        await reconciler.clearAllManagedReminders()
        #expect(await center.pendingRequests().map(\.identifier) == ["system:unrelated"])
        _ = try await reconcile()
        card.billingCycle?.setPaidForCurrentCycle(true, asOf: today)
        card.annualFee?.setWaivedForCurrentCycle(true, asOf: today)
        try repo.saveHolding(card, basedOn: corrected)
        for id in ["pool", "voucher"] { _ = try repo.setEntitlementMuted(entitlementId: id, muted: true) }
        let completed = try await reconcile()
        #expect(completed == .init(desiredCount: 0, addedCount: 0, removedCount: 8, unchangedCount: 0))
        #expect(await center.pendingRequests().map(\.identifier) == ["system:unrelated"])
    }
}
