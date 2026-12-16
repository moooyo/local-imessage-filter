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

    @Test func staleSkipAndConcurrentStopDoNotEraseEnrollment() throws {
        let mac = try DatabaseContainer(inMemory: true), phone = try DatabaseContainer(inMemory: true)
        let repo = OfferRepository(container: mac), mw = WalletRepository(container: mac), pw = WalletRepository(container: phone)
        let ms = SyncApplier(container: mac), ps = SyncApplier(container: phone)
        let offer = try repo.insertOffer(campaign())
        let base = try mw.enableTrackingAndReminders(offerId: offer.id, periodKey: "2026-12", now: t0)
        try ps.applyCloudKitBatch(.init(offers: [try #require(try repo.fetchOffer(id: offer.id))], participations: [base]))
        let id = OccurrenceIdentity(participationID: base.id, offerID: offer.id, periodKey: base.periodKey,
                                    kind: .enrollmentWindow, slotKey: "2026-12-20")
        try mw.stopTracking(offerId: offer.id, now: t1)
        let official = try pw.confirmEnrollment(offerId: offer.id, periodKey: base.periodKey, isUserAction: false, sourceId: "s", now: t2)
        #expect(throws: WriteConflict.stale(id.stateKey)) {
            try pw.changeOccurrence(id, to: .skipped, basedOn: base, now: t3)
        }
        #expect(throws: WriteConflict.stale(id.stateKey)) {
            try pw.changeOccurrence(id, to: .skipped, basedOn: official, now: t3)
        }
        let stopped = try #require(try repo.fetchOffer(id: offer.id))
        try ps.applyCloudKitBatch(.init(offers: [stopped]))
        try ms.applyCloudKitBatch(.init(participations: [official]))
        for wallet in [pw, mw] {
            let row = try #require(try wallet.fetchParticipations().first)
            #expect(!row.trackingEnabled && row.enrollmentState == .enrolled)
            #expect(row.sourceIds == ["s"])
        }
    }

    @Test(arguments: [true, false])
    func rejoiningSurvivesEitherParentChildDeliveryOrder(childFirst: Bool) throws {
        let mac = try DatabaseContainer(inMemory: true), mobile = try DatabaseContainer(inMemory: true)
        let wallet = WalletRepository(container: mac), repo = OfferRepository(container: mac)
        let receiver = SyncApplier(container: mobile)
        let offer = try repo.insertOffer(campaign())
        try wallet.enableTrackingAndReminders(offerId: offer.id, periodKey: "2026-12", now: t0)
        try wallet.stopTracking(offerId: offer.id, now: t1)
        let stopped = CloudKitInboundBatch(offers: try repo.fetchActiveOffers(), participations: try wallet.fetchParticipations())
        try receiver.applyCloudKitBatch(stopped)
        try wallet.enableTrackingAndReminders(offerId: offer.id, periodKey: "2026-12", reminderLevel: .normal, now: t2)
        let parent = CloudKitInboundBatch(offers: try repo.fetchActiveOffers())
        let child = CloudKitInboundBatch(participations: try wallet.fetchParticipations())
        for batch in childFirst ? [child, parent, stopped] : [parent, child, stopped] {
            try receiver.applyCloudKitBatch(batch)
        }
        let received = try #require(try WalletRepository(container: mobile).fetchParticipations().first)
        #expect(received.trackingEnabled && received.reminderLevel == .normal)
        #expect(try OfferRepository(container: mobile).fetchOffer(id: offer.id)?.trackedAt == t2)
    }

    @Test func oneVoucherOneEffectEvenWhenBothDevicesUndo() throws {
        let a = try DatabaseContainer(inMemory: true), b = try DatabaseContainer(inMemory: true)
        let wa = WalletRepository(container: a), wb = WalletRepository(container: b)
        let sa = SyncApplier(container: a), sb = SyncApplier(container: b)
        let voucher = EntitlementRecord(id: "v", family: .voucherInstance, issuer: "Sample", title: "Voucher", valueDisplay: "1",
            logs: [.init(id: "credit", kind: .grant, deltaMinorUnits: 100, unit: .count, effectiveAt: t0, origin: .official)])
        for s in [sa, sb] { try s.applyCloudKitBatch(.init(entitlements: [voucher])) }
        func use(_ id: String, _ wallet: WalletRepository) throws -> EntitlementRecord {
            try wallet.recordEntitlementUse(entitlementId: voucher.id, entry: .init(id: id, kind: .use, deltaMinorUnits: 100,
                unit: .count, effectiveAt: t1, origin: .manualMac), now: t1)
        }
        func wire(_ row: EntitlementRecord) throws -> EntitlementRecord {
            try #require(CloudKitRecordCodec.decodeEntitlement(from: CloudKitRecordCodec.encode(row)))
        }
        let left = try use("A", wa), right = try use("B", wb)
        try sa.applyCloudKitBatch(.init(entitlements: [right]))
        let both = try wire(try #require(try wa.fetchEntitlement(id: "v")))
        #expect(both.state == .used && BalanceCalculator.remainingBalance(from: both.logs)?.minorUnits == 0)
        try sb.applyCloudKitBatch(.init(entitlements: [both]))
        let undoA = try wa.softDeleteEntitlementLog(entitlementId: "v", logId: "A", now: t2)
        let undoB = try wb.softDeleteEntitlementLog(entitlementId: "v", logId: "B", now: t2)
        #expect(undoA.state == .used && undoB.state == .used)
        for s in [sa, sb] {
            try s.applyCloudKitBatch(.init(entitlements: [try wire(undoA), try wire(undoB), left, right, both]))
        }
        for w in [wa, wb] {
            let restored = try #require(try w.fetchEntitlement(id: "v"))
            #expect(restored.state == .available && BalanceCalculator.remainingBalance(from: restored.logs)?.minorUnits == 100)
        }
        let reused = try use("C", wa)
        #expect(reused.state == .used && BalanceCalculator.remainingBalance(from: reused.logs)?.minorUnits == 0)
    }

    @Test func calibratingMilesDoesNotPublishOldQualificationOrValidity() throws {
        let a = WalletRepository(container: try DatabaseContainer(inMemory: true))
        let b = WalletRepository(container: try DatabaseContainer(inMemory: true))
        let base = EntitlementRecord(family: .pointsMilesAccount, issuer: "Sample", title: "Miles", valueDisplay: "400",
            airlineMetadata: .init(qualifyingSegments: .init(minorUnits: 800, unit: .count), lastRefreshedAt: t0))
        for w in [a, b] { try w.grantEntitlements([base]) }
        var meta = base.airlineMetadata
        meta.qualifyingSegments = .init(minorUnits: 1200, unit: .count)
        let fresh = try a.recordAirlineRefresh(basedOn: base, verifiedMetadata: meta, now: t1)
        let stale = try a.recordAirlineRefresh(basedOn: fresh, verifiedMetadata: nil, now: t2)
        let phone = try b.recordBalanceCheckpoint(entitlementId: base.id,
            checkpoint: .init(kind: .calibration, deltaMinorUnits: 38000, unit: .miles, origin: .manualIphone), basedOn: base, now: t3)
        for (x, y) in [(stale, phone), (phone, stale)] {
            let merged = SyncMergeRules.mergeEntitlement(local: x, remote: y)
            #expect(merged.airlineMetadata.sessionNeedsReauth && merged.airlineMetadata.redeemableBatchesPendingVerification)
            #expect(merged.airlineMetadata.qualifyingSegments?.minorUnits == 1200)
            #expect(merged.airlineMetadata.lastRefreshedAt == t1)
            #expect(BalanceCalculator.remainingBalance(from: merged.logs)?.minorUnits == 38000)
        }
    }

    @Test func deletingHoldingUnlinksButDoesNotDeleteBenefits() throws {
        let db = try DatabaseContainer(inMemory: true)
        let w = WalletRepository(container: db), sync = SyncApplier(container: db)
        let card = try w.saveHolding(.init(kind: .card, institution: "Sample", name: "Card"))
        let pool = EntitlementRecord(family: .allowancePool, issuer: "Sample", title: "Shared", valueDisplay: "2", linkedHoldingIds: [card.id, "other"])
        try w.grantEntitlements([pool])
        try w.deleteHolding(id: card.id, now: t1)
        try sync.applyCloudKitBatch(.init(entitlements: [pool]))
        let after = try #require(try w.fetchEntitlement(id: pool.id))
        #expect(after.linkedHoldingIds == ["other"] && after.syncDirty)
        #expect(try sync.fetchDirtyRecords().pendingDeletes == [.init(recordType: "Holding", recordID: card.id)])
    }
}
