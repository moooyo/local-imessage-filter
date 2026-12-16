import Foundation
import Testing
@testable import DealRadarCore

@Suite("Local media, trash, deletion undo and discovery previews")
struct LocalWritePolicyTests {
    private let now = "2026-12-01T08:00:00.000Z"
    private let photo = AttachmentRef(sha256: "local", ext: "jpg", role: .manualPhoto)

    private func offer(_ id: String) -> OfferRecord {
        OfferRecord(id: id, issuer: "Bank", title: "Original", benefit: "10", category: .taskCampaign)
    }

    @Test func localPhotosAreDurableAcrossReopen() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("test.sqlite")
        let other = AttachmentRef(sha256: "other", ext: "png", role: .manualPhoto)
        do {
            let db = try DatabaseContainer(databaseURL: url)
            let repo = OfferRepository(container: db), wallet = WalletRepository(container: db)
            try repo.insertOffer(offer("a"))
            try wallet.grantEntitlements([.init(id: "p", family: .allowancePool, issuer: "Bank", title: "Pool", valueDisplay: "1")])
            let local = try repo.attachMedia(offerId: "a", attachment: photo)
            let pool = try wallet.attachEntitlementMedia(entitlementId: "p", attachment: other)
            #expect(try repo.attachMedia(offerId: "a", attachment: photo) == local)
            #expect(try wallet.attachEntitlementMedia(entitlementId: "p", attachment: other) == pool)
        }
        let reopened = try DatabaseContainer(databaseURL: url)
        #expect(try OfferRepository(container: reopened).fetchOffer(id: "a")?.attachments == [photo])
        #expect(try WalletRepository(container: reopened).fetchEntitlement(id: "p")?.attachments == [other])
    }

    @Test func trashRejectsStaleScreensAndOnlyMatchingDeletionCanBeUndone() throws {
        let db = try DatabaseContainer(inMemory: true)
        let repo = OfferRepository(container: db), other = OfferRepository(container: try DatabaseContainer(inMemory: true))
        let initial = try repo.insertOffer(offer("a"))
        try other.insertOffer(initial)
        _ = try other.softDeleteOffer(offerId: "a", now: now)
        let token = try repo.softDeleteOffer(offerId: "a", now: now)
        let deleted = try repo.fetchOffer(id: "a")
        #expect(throws: WriteConflict.inactive) { try repo.setFavorite(offerId: "a", isFavorite: true) }
        #expect(throws: WriteConflict.inactive) { try repo.setFitOverride(offerId: "a", override: .ineligible) }
        #expect(throws: WriteConflict.inactive) { try repo.attachMedia(offerId: "a", attachment: photo) }
        #expect(throws: WriteConflict.inactive) { try repo.setDismissed(offerId: "a", dismissed: true) }
        #expect(throws: WriteConflict.inactive) { try repo.applyAIEnrichment(offerId: "a", updatedTitle: "Outdated") }
        #expect(throws: WriteConflict.inactive) { try repo.splitEvidence(from: "a", sourceIds: ["test"]) }
        #expect(try repo.fetchOffer(id: "a") == deleted)
        #expect(throws: OfferRepositoryError.undoExpiredOrUnknown) { try other.performUndo(token) }
        try OfferRepository(container: db).performUndo(token)
        #expect(throws: WriteConflict.stale("deleted_at")) { try repo.performUndo(token) }
        let expired = try repo.softDeleteOffer(offerId: "a", now: now, undoTTLSeconds: 0)
        #expect(throws: OfferRepositoryError.undoExpiredOrUnknown) { try repo.performUndo(expired) }
        #expect(try repo.restoreOffer(offerId: "a").deletedAt == nil)
    }

    @Test func timeZoneOffsetsDoNotChangeTrashRetention() throws {
        let repo = OfferRepository(container: try DatabaseContainer(inMemory: true))
        try repo.insertOffer(offer("before"))
        try repo.insertOffer(offer("after"))
        try repo.softDeleteOffer(offerId: "before", now: "2026-12-01T15:59:59+08:00")
        try repo.softDeleteOffer(offerId: "after", now: "2026-12-01T00:00:01-08:00")
        let cutoff = try #require(ISO8601Timestamp.date(from: now))
        #expect(try repo.purgeExpiredTrash(olderThan: cutoff) == 1)
        #expect(try repo.fetchTrashOffers().map(\.id) == ["after"])
    }

    @Test func lockChangeInvalidatesPreviewEvenWhenValueIsUnchanged() throws {
        let db = try DatabaseContainer(inMemory: true), repo = OfferRepository(container: db)
        let source = try SourceRepository(container: db).captureSource(
            .init(id: "s", kind: .messages, streamKey: "fixture", receivedAt: now, rawText: "Official terms")
        )
        let base = try repo.insertOffer(offer("x"))
        let card = DiscoverCard(issuer: "Bank", title: "New", benefit: "20", category: .taskCampaign, audience: .all)
        let plan = OfferRepository.DiscoveryPlan(card: card, target: base, fit: nil)
        let preview = try repo.previewDiscovery([plan], source: source, entries: [], attachments: [])
        #expect(preview.first?.proposed.benefit == "20")
        try repo.updateOfferFields(offerId: "x", patch: .init(benefit: base.benefit), basedOn: base)
        #expect(throws: WriteConflict.stale("match")) {
            try repo.commitDiscovery([plan], source: source, entries: [], attachments: [])
        }
    }

    @Test func previewUsesFinalAbsorptionPolicyWithoutWriting() throws {
        let db = try DatabaseContainer(inMemory: true), repo = OfferRepository(container: db)
        let source = try SourceRepository(container: db).captureSource(
            .init(id: "s", kind: .messages, streamKey: "fixture", receivedAt: now, rawText: "Official terms")
        )
        let initial = try repo.insertOffer(offer("x"))
        let target = try repo.updateOfferFields(offerId: "x", patch: .init(benefit: "My correction"), basedOn: initial)
        func plan(_ title: String, _ path: String?) -> OfferRepository.DiscoveryPlan {
            .init(card: .init(issuer: "Bank", title: title, benefit: "20", category: .taskCampaign,
                              audience: .all, deadline: "2027-01-01", path: path), target: target, fit: nil)
        }
        let plans = [plan("First", nil), plan("Second", "More terms")]
        let changes = try repo.previewDiscovery(plans, source: source, entries: [], attachments: [photo], now: now)
        #expect(changes.count == 1)
        let change = try #require(changes.first)
        #expect(change.previous == target)
        #expect(change.proposed.title == "Original" && change.proposed.benefit == "My correction")
        #expect(change.proposed.deadline == "2027-01-01" && change.proposed.path == "More terms")
        #expect(try repo.fetchOffer(id: "x") == target)
        let result = try repo.commitDiscovery(plans, source: source, entries: [], attachments: [photo], now: now)
        #expect(result.merged == ["x"])
        #expect(try repo.fetchOffer(id: "x") == change.proposed)
        #expect(try repo.fetchOffer(id: "x")?.attachments == [photo])
        #expect(try repo.previewDiscovery(plans, source: source, entries: [], attachments: []).isEmpty)
    }
}
