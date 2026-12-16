import Foundation
import Testing
@testable import DealRadarCore

@Suite("Local edit and optimistic concurrency boundaries")
struct WriteBoundaryTests {
    let t0 = "2026-12-01T00:00:00.000Z"
    let t1 = "2026-12-01T00:01:00.000Z"
    let t2 = "2026-12-01T00:02:00.000Z"

    @Test func staleHoldingCannotOverwriteNewValue() throws {
        let db = try DatabaseContainer(inMemory: true)
        let wallet = WalletRepository(container: db)
        let original = try wallet.saveHolding(HoldingRecord(kind: .card, institution: "Sample", name: "A", last4: "1111"), now: t0)
        var newer = original
        newer.last4 = "2222"
        try wallet.saveHolding(newer, basedOn: original, now: t1)
        var stale = original
        stale.name = "B"
        #expect(throws: (any Error).self) { try wallet.saveHolding(stale, now: t2) }
        #expect(try wallet.fetchHoldings().first?.last4 == "2222")
    }

    @Test func calibrationRequiresAnEditorBaseline() throws {
        let wallet = WalletRepository(container: try DatabaseContainer(inMemory: true))
        let pool = EntitlementRecord(id: "pool", family: .allowancePool, issuer: "Sample", title: "Pool", valueDisplay: "4", logs: [
            EntitlementLogEntry(kind: .grant, deltaMinorUnits: 400, unit: .count, effectiveAt: t0, origin: .manualMac)
        ])
        try wallet.grantEntitlements([pool])
        let use = EntitlementLogEntry(kind: .use, deltaMinorUnits: -100, unit: .count, effectiveAt: t1, origin: .manualMac)
        try wallet.recordEntitlementUse(entitlementId: pool.id, entry: use)
        let correction = EntitlementLogEntry(kind: .calibration, deltaMinorUnits: 350, unit: .count, effectiveAt: t2, origin: .manualMac)
        #expect(throws: (any Error).self) {
            try wallet.recordBalanceCheckpoint(entitlementId: pool.id, checkpoint: correction, basedOn: pool)
        }
        let current = try #require(try wallet.fetchEntitlement(id: pool.id))
        #expect(BalanceCalculator.remainingBalance(from: current.logs)?.minorUnits == 300)
    }

    @Test func splitPrunesSourceArtifactsAndUnlockClearsFieldProtection() throws {
        let db = try DatabaseContainer(inMemory: true)
        let offers = OfferRepository(container: db)
        let evidence = ["a", "b"].map { OfferEvidence(sourceId: $0, kind: .official, note: "Terms", observedAt: t0) }
        let base = try offers.insertOffer(OfferRecord(issuer: "Sample", title: "A", benefit: "B", category: .taskCampaign,
            entries: [OfferEntry(label: "B", kind: .passphrase, value: "CODE", purpose: .lookup, sourceId: "b")],
            attachments: [AttachmentRef(sha256: "abc", ext: "png", role: .poster, sourceId: "b")],
            evidence: evidence, sourceIds: ["a", "b"]))
        let split = try offers.splitEvidence(from: base.id, sourceIds: ["b"], now: t1)
        #expect(split.remaining.evidence.map(\.sourceId) == ["a"])
        #expect(split.remaining.sourceIds == ["a"])
        #expect(split.remaining.attachments.isEmpty && split.remaining.entries.isEmpty)

        let locked = try offers.updateOfferFields(offerId: base.id, patch: .init(title: "Manual"), basedOn: base, now: t1)
        #expect(locked.isFieldProtected("title"))
        let unlocked = try offers.unlockOfferField(offerId: base.id, fieldKey: "title", basedOn: locked, now: t2)
        #expect(!unlocked.isFieldProtected("title"))
    }

    @Test func concurrentEditsInvalidateOnlyConflictingDraftFields() throws {
        let db = try DatabaseContainer(inMemory: true)
        let repo = OfferRepository(container: db)
        let base = try repo.insertOffer(OfferRecord(issuer: "Sample", title: "First", benefit: "Old", category: .taskCampaign))
        _ = try repo.updateOfferFields(offerId: base.id, patch: .init(title: "Second"), basedOn: base, now: t1)
        #expect(throws: WriteConflict.stale("title")) {
            try repo.updateOfferFields(offerId: base.id, patch: .init(title: "Third"), basedOn: base)
        }
        let edited = try repo.updateOfferFields(offerId: base.id, patch: .init(benefit: "New"), basedOn: base)
        #expect(edited.title == "Second" && edited.benefit == "New")
    }

    @Test func cardFieldConcurrencyAndHoldingLinkLifecycle() throws {
        let db = try DatabaseContainer(inMemory: true)
        let wallet = WalletRepository(container: db)
        let base = try wallet.saveHolding(HoldingRecord(kind: .card, institution: "Sample", name: "A", last4: "1111"), now: t0)
        var a = base, b = base
        a.last4 = "2222"
        b.name = "B"
        _ = try wallet.saveHolding(a, basedOn: base, now: t1)
        let saved = try wallet.saveHolding(b, basedOn: base, now: t2)
        #expect(saved.name == "B" && saved.last4 == "2222")
        var conflicting = base
        conflicting.last4 = "3333"
        #expect(throws: WriteConflict.stale("last4")) { try wallet.saveHolding(conflicting, basedOn: base) }

        let pool = EntitlementRecord(family: .allowancePool, issuer: "Sample", title: "Shared", valueDisplay: "4", linkedHoldingIds: [base.id, "other"])
        try wallet.grantEntitlements([pool])
        let unlink = try wallet.setHoldingLink(entitlementId: pool.id, holdingId: base.id, linked: false, now: t1)
        #expect(unlink.linkedHoldingIds == ["other"])
        let relink = try wallet.setHoldingLink(entitlementId: pool.id, holdingId: base.id, linked: true, now: t2)
        #expect(relink.linkedHoldingIds.contains(base.id))
    }

    @Test func voucherUndoIsScoped() throws {
        let wallet = WalletRepository(container: try DatabaseContainer(inMemory: true))
        let vouchers = ["a", "b"].map { EntitlementRecord(id: $0, family: .voucherInstance, issuer: "Sample", title: "Voucher", valueDisplay: "1") }
        try wallet.grantEntitlements(vouchers)
        let use = EntitlementLogEntry(kind: .use, deltaMinorUnits: -100, unit: .count, origin: .manualMac)
        _ = try wallet.recordEntitlementUse(entitlementId: "a", entry: use, now: t1)
        let second = EntitlementLogEntry(kind: .use, deltaMinorUnits: -100, unit: .count, origin: .manualMac)
        #expect(throws: WriteConflict.inactive) { try wallet.recordEntitlementUse(entitlementId: "a", entry: second) }
        try wallet.recordEntitlementUse(entitlementId: "b", entry: second)
        let undone = try wallet.softDeleteEntitlementLog(entitlementId: "a", logId: use.id, now: t2)
        #expect(undone.logs.count == 1 && undone.logs.first?.deletedAt == t2 && undone.state == .available)
        #expect(try wallet.fetchEntitlement(id: "b")?.state == .used)
    }

    @Test func staleUndoCannotRestoreALaterDeletion() throws {
        let db = try DatabaseContainer(inMemory: true)
        let repo = OfferRepository(container: db)
        let offer = try repo.insertOffer(OfferRecord(issuer: "Sample", title: "A", benefit: "B", category: .taskCampaign))
        let old = try repo.softDeleteOffer(offerId: offer.id, now: t0)
        _ = try repo.restoreOffer(offerId: offer.id, now: t1)
        let current = try repo.softDeleteOffer(offerId: offer.id, now: t2)
        #expect(throws: WriteConflict.stale("deleted_at")) { try repo.performUndo(old) }
        #expect(try repo.fetchOffer(id: offer.id)?.deletedAt == t2)
        try repo.performUndo(current)
        #expect(try repo.fetchOffer(id: offer.id)?.deletedAt == nil)
    }

    @Test func noEnrollmentAfterTrash() throws {
        let db = try DatabaseContainer(inMemory: true)
        let repo = OfferRepository(container: db)
        let offer = try repo.insertOffer(OfferRecord(issuer: "Sample", title: "A", benefit: "B", category: .taskCampaign))
        let wallet = WalletRepository(container: db)
        let joined = try wallet.enableTrackingAndReminders(offerId: offer.id, periodKey: "2026-12")
        #expect(joined.reminderLevel == .off)
        _ = try repo.softDeleteOffer(offerId: offer.id)
        #expect(throws: (any Error).self) { try wallet.confirmEnrollment(offerId: offer.id, periodKey: "2026-12") }
    }
}
