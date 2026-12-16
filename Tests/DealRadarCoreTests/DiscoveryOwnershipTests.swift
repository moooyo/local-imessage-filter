import Foundation
import GRDB
import Testing
@testable import DealRadarCore

@Suite("Source result ownership and delayed media")
struct DiscoveryOwnershipTests {
    let t0 = "2026-12-01T00:00:00.000Z"
    let t1 = "2026-12-02T00:00:00.000Z"
    let t2 = "2026-12-03T00:00:00.000Z"

    func source(_ id: String) -> SourceRecord {
        SourceRecord(id: id, kind: .messages, streamKey: "fixture", receivedAt: t0, factStatus: .done, rawText: "Sample")
    }

    func plan(_ name: String, _ target: OfferRecord? = nil) -> OfferRepository.DiscoveryPlan {
        let card = DiscoverCard(issuer: "Bank", title: name, benefit: "10", category: .directDiscount, audience: .all)
        return .init(card: card, target: target, fit: nil)
    }

    @Test func purgeAndMergeOfSiblingsAreIndependentAcrossReopen() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("library.sqlite")
        let db = try DatabaseContainer(databaseURL: url)
        let repo = OfferRepository(container: db), sources = SourceRepository(container: db)
        let input = try sources.captureSource(source("s"))
        let first = try repo.commitDiscovery([plan("A"), plan("B")], source: input, entries: [], attachments: [])
        let target = try repo.insertOffer(.init(id: "owner", issuer: "Bank", title: "Target", benefit: "10", category: .directDiscount))
        try repo.mergeOffers(sourceOfferId: first.created[0], into: target.id)
        _ = try repo.softDeleteOffer(offerId: first.created[1], now: t0)
        _ = try repo.purgeExpiredTrash(olderThan: try #require(ISO8601Timestamp.date(from: t1)))
        let sync = SyncApplier(container: db)
        try sync.markSyncedIfRevisionMatches(acks: [], acknowledgedDeletes: sync.fetchDirtyRecords().pendingDeletes)
        let updated = try sources.updateAttachmentRetry(sourceId: input.id, materializedHashes: ["image.png"])
        let reopened = try DatabaseContainer(databaseURL: url)
        let latest = OfferRepository(container: reopened)
        let photo = AttachmentRef(sha256: "image", ext: "png", role: .poster, sourceId: input.id)
        let applied = try latest.commitDiscovery([plan("B"), plan("A"), plan("C")], source: updated, entries: [], attachments: [photo])
        #expect(applied.merged == [target.id])
        #expect(applied.created.count == 1)
        #expect(try latest.fetchActiveOffers().map(\.title).sorted() == ["C", "Target"])
        #expect(try latest.fetchOffer(id: target.id)?.attachments == [photo])
        let uploads = try reopened.writer.read { db in
            try LocalKVStore.readCodable([String].self, key: LocalKVKey.pendingAssetUploads, in: db)
        }
        #expect(uploads == [photo.filename])
    }

    @Test func splitRedirectsDelayedMaterialAndPreservesSharedPoster() throws {
        let db = try DatabaseContainer(inMemory: true)
        let repo = OfferRepository(container: db), sources = SourceRepository(container: db)
        let a = try sources.captureSource(source("a")), b = try sources.captureSource(source("b"))
        let photoA = AttachmentRef(sha256: "shared", ext: "png", role: .poster, sourceId: a.id)
        let photoB = AttachmentRef(sha256: "shared", ext: "png", role: .poster, sourceId: b.id)
        let id = try repo.commitDiscovery([plan("A")], source: a, entries: [], attachments: [photoA]).created[0]
        let target = try #require(try repo.fetchOffer(id: id))
        try repo.setFavorite(offerId: id, isFavorite: true)
        _ = try repo.commitDiscovery([plan("B", target)], source: b, entries: [], attachments: [photoB])
        let before = try #require(try repo.fetchOffer(id: id))
        #expect(before.attachments.count == 1 && before.isFavorite)
        let split = try repo.splitEvidence(from: id, sourceIds: [b.id])
        #expect(split.remaining.attachments == [photoA])
        #expect(split.splitOff.attachments == [photoB])
        let updated = try sources.updateAttachmentRetry(sourceId: b.id, materializedHashes: ["late.jpg"])
        let photo = AttachmentRef(sha256: "late", ext: "jpg", role: .poster, sourceId: b.id)
        let result = try repo.commitDiscovery([plan("B", before)], source: updated, entries: [], attachments: [photo])
        #expect(result.merged == [split.splitOff.id])
        try SyncApplier(container: db).applyCloudKitBatch(.init(offers: [before]))
        #expect(try repo.fetchOffer(id: id)?.attachments == [photoA])
        #expect(try repo.fetchOffer(id: split.splitOff.id)?.attachments.contains(photo) == true)
    }

    @Test func failureRollsBackOwnershipAndMediaTogether() throws {
        let db = try DatabaseContainer(inMemory: true)
        let input = try SourceRepository(container: db).captureSource(source("s"))
        let repo = OfferRepository(container: db)
        let photo = AttachmentRef(sha256: "poster", ext: "png", role: .poster, sourceId: input.id)
        try db.writer.write { db in
            try db.execute(sql: """
                CREATE TRIGGER interrupt BEFORE UPDATE OF discover_status ON sources
                WHEN NEW.discover_status='done' BEGIN SELECT RAISE(ABORT,'fixture'); END;
                """)
        }
        #expect(throws: DatabaseError.self) {
            try repo.commitDiscovery([plan("A")], source: input, entries: [], attachments: [photo])
        }
        try db.writer.read { db in
            let outputs = try Int.fetchOne(db, sql: "SELECT count(*) FROM discovery_results")
            let assets = try LocalKVRecord.fetchOne(db, key: LocalKVKey.pendingAssetUploads)
            let count = try OfferRecord.fetchCount(db)
            #expect(outputs == 0 && assets == nil && count == 0)
        }
    }
}
