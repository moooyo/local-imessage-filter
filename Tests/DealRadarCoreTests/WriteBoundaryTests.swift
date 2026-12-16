import Foundation
import Testing
@testable import DealRadarCore

@Suite("Offline edit and merge boundaries")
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
        let use = EntitlementLogEntry(kind: .use, deltaMinorUnits: -100, unit: .count, effectiveAt: t1, origin: .manualIphone)
        try wallet.recordEntitlementUse(entitlementId: pool.id, entry: use)
        let correction = EntitlementLogEntry(kind: .calibration, deltaMinorUnits: 350, unit: .count, effectiveAt: t2, origin: .manualMac)
        #expect(throws: (any Error).self) {
            try wallet.recordBalanceCheckpoint(entitlementId: pool.id, checkpoint: correction, isUserCalibration: true)
        }
        let current = try #require(try wallet.fetchEntitlement(id: pool.id))
        #expect(BalanceCalculator.remainingBalance(from: current.logs)?.minorUnits == 300)
    }

    @Test func staleSplitAndLockAreNotReplayed() throws {
        let db = try DatabaseContainer(inMemory: true)
        let offers = OfferRepository(container: db)
        let evidence = ["a", "b"].map { OfferEvidence(sourceId: $0, kind: .official, note: "Terms", observedAt: t0) }
        let base = try offers.insertOffer(OfferRecord(issuer: "Sample", title: "A", benefit: "B", category: .taskCampaign,
            entries: [OfferEntry(label: "B", kind: .passphrase, value: "CODE", purpose: .lookup, sourceId: "b")],
            attachments: [AttachmentRef(sha256: "abc", ext: "png", role: .poster, sourceId: "b")],
            evidence: evidence, sourceIds: ["a", "b"]))
        let split = try offers.splitEvidence(from: base.id, sourceIds: ["b"], now: t1)
        var old = base
        old.userNotes = "independent"
        old.userFieldTimestamps = ["user_notes": t2]
        for (a, b) in [(split.remaining, old), (old, split.remaining)] {
            let merged = SyncMergeRules.mergeOffer(local: a, remote: b)
            #expect(merged.userNotes == "independent")
            #expect(merged.evidence.map(\.sourceId) == ["a"])
            #expect(merged.sourceIds == ["a"])
            #expect(merged.attachments.isEmpty && merged.entries.isEmpty)
        }
        let locked = try offers.updateOfferFields(offerId: base.id, patch: .init(title: "Manual"), basedOn: base, now: t1)
        let unlocked = try offers.unlockOfferField(offerId: base.id, fieldKey: "title", basedOn: locked)
        for (a, b) in [(locked, unlocked), (unlocked, locked)] {
            let merged = SyncMergeRules.mergeOffer(local: a, remote: b)
            #expect(!merged.isFieldProtected("title"))
            #expect(!SyncMergeRules.mergeOffer(local: merged, remote: locked).isFieldProtected("title"))
        }
    }

    @Test func tieConvergesOnBothPeers() {
        var mac = OfferRecord(issuer: "Sample", title: "A", benefit: "B", category: .taskCampaign,
                              userNotes: "Mac", userFieldTs: ["user_notes": t1])
        var phone = mac
        phone.userNotes = "Phone"
        mac.isFavorite = true
        mac.userFieldTimestamps["is_favorite"] = t2
        let left = SyncMergeRules.mergeOffer(local: mac, remote: phone)
        let right = SyncMergeRules.mergeOffer(local: phone, remote: mac)
        #expect(left == right)
        #expect(right.isFavorite)
        #expect(SyncMergeRules.mergeOffer(local: left, remote: phone) == left)
    }

    @Test func inboundEditsInvalidateOnlyConflictingDraftFields() throws {
        let db = try DatabaseContainer(inMemory: true)
        let repo = OfferRepository(container: db)
        let base = try repo.insertOffer(OfferRecord(issuer: "Sample", title: "First", benefit: "Old", category: .taskCampaign))
        var peer = base
        peer.title = "Second"
        peer.userFieldTimestamps = ["title": t1]
        let sync = SyncApplier(container: db)
        try sync.markSyncedIfRevisionMatches(acks: [.init(tableName: "offers", id: base.id, sentLocalRevision: base.localRevision, ckSystemFields: nil)])
        try sync.applyCloudKitBatch(.init(offers: [peer]))
        let refreshed = try #require(try repo.fetchOffer(id: base.id))
        #expect(refreshed.localRevision == base.localRevision)
        #expect(throws: WriteConflict.stale("title")) {
            try repo.updateOfferFields(offerId: base.id, patch: .init(title: "Third"), basedOn: base)
        }
        let edited = try repo.updateOfferFields(offerId: base.id, patch: .init(benefit: "New"), basedOn: base)
        #expect(edited.title == "Second" && edited.benefit == "New")
        #expect(edited.syncDirty && edited.localRevision == base.localRevision + 1)
    }

    @Test func cardFieldsRoundTripAndUnlinkSurvivesStaleReplay() throws {
        let db = try DatabaseContainer(inMemory: true)
        let wallet = WalletRepository(container: db)
        let peer = WalletRepository(container: try DatabaseContainer(inMemory: true))
        let base = try wallet.saveHolding(HoldingRecord(kind: .card, institution: "Sample", name: "A", last4: "1111"), now: t0)
        try peer.saveHolding(base, now: t0)
        var a = base, b = base
        a.last4 = "2222"
        b.name = "B"
        let edited = try wallet.saveHolding(a, basedOn: base, now: t1)
        let remote = try peer.saveHolding(b, basedOn: base, now: t1)
        let roundTrip = try #require(CloudKitRecordCodec.decodeHolding(from: CloudKitRecordCodec.encode(remote)))
        for (x, y) in [(edited, roundTrip), (roundTrip, edited)] {
            let merged = SyncMergeRules.mergeHolding(local: x, remote: y)
            #expect(merged.last4 == "2222" && merged.name == "B")
        }
        let saved = try wallet.saveHolding(b, basedOn: base, now: t2)
        #expect(saved.name == "B" && saved.last4 == "2222")
        var conflicting = base
        conflicting.last4 = "3333"
        #expect(throws: WriteConflict.stale("last4")) { try wallet.saveHolding(conflicting, basedOn: base) }
        let pool = EntitlementRecord(family: .allowancePool, issuer: "Sample", title: "Shared", valueDisplay: "4", linkedHoldingIds: [base.id, "other"])
        try wallet.grantEntitlements([pool])
        let unlink = try wallet.setHoldingLink(entitlementId: pool.id, holdingId: base.id, linked: false, now: t1)
        for (x, y) in [(unlink, pool), (pool, unlink)] {
            let merged = SyncMergeRules.mergeEntitlement(local: x, remote: y)
            #expect(merged.linkedHoldingIds == ["other"])
            #expect(SyncMergeRules.mergeEntitlement(local: pool, remote: merged).linkedHoldingIds == ["other"])
        }
        let relink = try wallet.setHoldingLink(entitlementId: pool.id, holdingId: base.id, linked: true, now: t2)
        #expect(SyncMergeRules.mergeEntitlement(local: unlink, remote: relink).linkedHoldingIds.contains(base.id))
    }

    @Test func voucherUndoIsScopedAndSurvivesReplay() throws {
        let wallet = WalletRepository(container: try DatabaseContainer(inMemory: true))
        let vouchers = ["a", "b"].map { EntitlementRecord(id: $0, family: .voucherInstance, issuer: "Sample", title: "Voucher", valueDisplay: "1") }
        try wallet.grantEntitlements(vouchers)
        let use = EntitlementLogEntry(kind: .use, deltaMinorUnits: -100, unit: .count, origin: .manualIphone)
        let used = try wallet.recordEntitlementUse(entitlementId: "a", entry: use, now: t1)
        let second = EntitlementLogEntry(kind: .use, deltaMinorUnits: -100, unit: .count, origin: .manualMac)
        #expect(throws: WriteConflict.inactive) { try wallet.recordEntitlementUse(entitlementId: "a", entry: second) }
        try wallet.recordEntitlementUse(entitlementId: "b", entry: second)
        let undone = try wallet.softDeleteEntitlementLog(entitlementId: "a", logId: use.id, now: t2)
        for (x, y) in [(used, undone), (undone, used)] {
            let merged = SyncMergeRules.mergeEntitlement(local: x, remote: y)
            #expect(merged.logs.count == 1 && merged.logs.first?.deletedAt == t2 && merged.state == .available)
        }
        #expect(try wallet.fetchEntitlement(id: "b")?.state == .used)
    }

    @Test func staleUndoCannotRestoreALaterDeletion() throws {
        let db = try DatabaseContainer(inMemory: true)
        let repo = OfferRepository(container: db)
        let offer = try repo.insertOffer(OfferRecord(issuer: "Sample", title: "A", benefit: "B", category: .taskCampaign))
        let old = try repo.softDeleteOffer(offerId: offer.id, now: t0)
        let first = try #require(try repo.fetchOffer(id: offer.id))
        let restored = try repo.restoreOffer(offerId: offer.id, now: t1)
        let current = try repo.softDeleteOffer(offerId: offer.id, now: t2)
        #expect(throws: WriteConflict.stale("deleted_at")) { try repo.performUndo(old) }
        let last = try #require(try repo.fetchOffer(id: offer.id))
        for replay in [[first, restored, last], [last, restored, first], [restored, last, first, last]] {
            let sync = SyncApplier(container: db)
            try sync.applyCloudKitBatch(.init(offers: replay))
            #expect(try repo.fetchOffer(id: offer.id)?.deletedAt == t2)
        }
        try repo.performUndo(current)
        #expect(try repo.fetchOffer(id: offer.id)?.deletedAt == nil)
    }

    @Test func queuedPurgeWinsAgainstDelayedChangesUntilAcknowledged() throws {
        let db = try DatabaseContainer(inMemory: true)
        let repo = OfferRepository(container: db)
        let sync = SyncApplier(container: db)
        let offer = try repo.insertOffer(OfferRecord(issuer: "Sample", title: "Old", benefit: "10", category: .taskCampaign))
        let part = try WalletRepository(container: db).enableTrackingAndReminders(offerId: offer.id, periodKey: "2026-12")
        _ = try repo.softDeleteOffer(offerId: offer.id, now: t0)
        _ = try repo.purgeExpiredTrash(olderThan: try #require(ISO8601Timestamp.date(from: t2)))
        let batch = CloudKitInboundBatch(offers: [offer], participations: [part])
        try sync.applyCloudKitBatch(batch)
        #expect(try repo.fetchOffer(id: offer.id) == nil)
        #expect(try WalletRepository(container: db).fetchParticipations().isEmpty)
        let queued = try sync.fetchDirtyRecords().pendingDeletes
        #expect(queued.count == 2)
        try sync.markSyncedIfRevisionMatches(acks: [], acknowledgedDeletes: queued)
        #expect(try sync.fetchDirtyRecords().pendingDeletes.isEmpty)
    }

    @Test func oversizedHistoryIsNotSilentlyTruncated() throws {
        let db = try DatabaseContainer(inMemory: true)
        let repo = OfferRepository(container: db)
        let text = String(repeating: "a", count: 2048)
        var offer = OfferRecord(issuer: "Sample", title: "A", benefit: "B", category: .taskCampaign)
        offer.evidence = (0..<500).map { OfferEvidence(sourceId: "s-\($0)", kind: .official, note: text, observedAt: t0) }
        try repo.insertOffer(offer)
        #expect(throws: CloudKitRecordCodec.PayloadTooLarge.self) {
            try CloudKitRecordCodec.checkPayloadBudget(CloudKitRecordCodec.encode(offer))
        }
        let queued = try #require(try SyncApplier(container: db).fetchDirtyRecords().offers.first)
        #expect(queued.evidence.count == 500)
        offer.evidence = Array(offer.evidence.prefix(200))
        try CloudKitRecordCodec.checkPayloadBudget(CloudKitRecordCodec.encode(offer))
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
