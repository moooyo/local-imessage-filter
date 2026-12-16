import Foundation
import Testing
@testable import DealRadarCore

@Suite("Concurrent actions and stale editor guards")
struct ReplicaIntegrityTests {
    let t0 = "2026-12-01T00:00:00.000Z"
    let t1 = "2026-12-02T00:00:00.000Z"
    let t2 = "2026-12-03T00:00:00.000Z"
    let t3 = "2026-12-04T00:00:00.000Z"

    func campaign() -> OfferRecord {
        OfferRecord(id: "evt", issuer: "Sample", title: "A", benefit: "10", category: .taskCampaign,
                    planningRules: .init(enrollmentMode: .manual, enrollmentDeadline: "2026-12-20"))
    }

    @Test func lockedFieldRequiresOriginalDecisionNotJustMatchingValue() throws {
        let repo = OfferRepository(container: try DatabaseContainer(inMemory: true))
        let base = try repo.insertOffer(campaign())
        let locked = try repo.updateOfferFields(offerId: base.id, patch: .init(title: "Protected"), basedOn: base, now: t0)
        let unlocked = try repo.unlockOfferField(offerId: base.id, fieldKey: "title", basedOn: locked, now: t1)
        #expect(throws: WriteConflict.stale("title")) {
            try repo.updateOfferFields(offerId: base.id, patch: .init(title: "Old draft"), basedOn: locked, now: t2)
        }
        try repo.updateOfferFields(offerId: base.id, patch: .init(title: "Protected"), basedOn: unlocked, now: t2)
        #expect(throws: WriteConflict.stale("title")) {
            try repo.unlockOfferField(offerId: base.id, fieldKey: "title", basedOn: locked, now: t3)
        }
    }

    @Test func staleSkipAndStopDoNotEraseEnrollment() throws {
        let db = try DatabaseContainer(inMemory: true)
        let repo = OfferRepository(container: db)
        let wallet = WalletRepository(container: db)
        let offer = try repo.insertOffer(campaign())
        let base = try wallet.enableTrackingAndReminders(offerId: offer.id, periodKey: "2026-12", now: t0)
        let id = OccurrenceIdentity(participationID: base.id, offerID: offer.id, periodKey: base.periodKey,
                                    kind: .enrollmentWindow, slotKey: "2026-12-20")
        let official = try seedEnrollment(db, offer, sourceId: "s", now: t1)
        #expect(throws: WriteConflict.stale(id.stateKey)) {
            try wallet.changeOccurrence(id, to: .skipped, basedOn: base, now: t2)
        }
        #expect(throws: WriteConflict.stale(id.stateKey)) {
            try wallet.changeOccurrence(id, to: .skipped, basedOn: official, now: t2)
        }
        try wallet.stopTracking(offerId: offer.id, now: t3)
        let row = try #require(try wallet.fetchParticipations().first)
        #expect(!row.trackingEnabled && row.enrollmentState == .enrolled)
        #expect(row.sourceIds == ["s"])
    }

    @Test func calibratingMilesPreservesQualificationAndRefreshState() throws {
        let wallet = WalletRepository(container: try DatabaseContainer(inMemory: true))
        let base = EntitlementRecord(family: .pointsMilesAccount, issuer: "Sample", title: "Miles", valueDisplay: "400",
            airlineMetadata: .init(qualifyingSegments: .init(minorUnits: 800, unit: .count), lastRefreshedAt: t0))
        try wallet.grantEntitlements([base])
        var meta = base.airlineMetadata
        meta.qualifyingSegments = .init(minorUnits: 1200, unit: .count)
        let fresh = try wallet.recordAirlineRefresh(basedOn: base, verifiedMetadata: meta, now: t1)
        let stale = try wallet.recordAirlineRefresh(basedOn: fresh, verifiedMetadata: nil, now: t2)
        let calibrated = try wallet.recordBalanceCheckpoint(
            entitlementId: base.id,
            checkpoint: .init(kind: .calibration, deltaMinorUnits: 38000, unit: .miles, origin: .manualMac),
            basedOn: stale,
            now: t3
        )
        #expect(calibrated.airlineMetadata.sessionNeedsReauth && calibrated.airlineMetadata.redeemableBatchesPendingVerification)
        #expect(calibrated.airlineMetadata.qualifyingSegments?.minorUnits == 1200)
        #expect(calibrated.airlineMetadata.lastRefreshedAt == t1)
        #expect(BalanceCalculator.remainingBalance(from: calibrated.logs)?.minorUnits == 38000)
    }

    @Test func deletingHoldingUnlinksButDoesNotDeleteBenefits() throws {
        let db = try DatabaseContainer(inMemory: true)
        let w = WalletRepository(container: db)
        let card = try w.saveHolding(.init(kind: .card, institution: "Sample", name: "Card"))
        let pool = EntitlementRecord(family: .allowancePool, issuer: "Sample", title: "Shared", valueDisplay: "2", linkedHoldingIds: [card.id, "other"])
        try w.grantEntitlements([pool])
        try w.deleteHolding(id: card.id, now: t1)
        let after = try #require(try w.fetchEntitlement(id: pool.id))
        #expect(after.linkedHoldingIds == ["other"])
        #expect(try w.fetchHoldings(activeOnly: false).isEmpty)
    }
}
