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
        let updated = try sources.updateAttachmentRetry(sourceId: input.id, materializedHashes: ["image.png"])
        let reopened = try DatabaseContainer(databaseURL: url)
        let latest = OfferRepository(container: reopened)
        let photo = AttachmentRef(sha256: "image", ext: "png", role: .poster, sourceId: input.id)
        let applied = try latest.commitDiscovery([plan("B"), plan("A"), plan("C")], source: updated, entries: [], attachments: [photo])
        #expect(applied.merged == [target.id])
        #expect(applied.created.count == 1)
        #expect(try latest.fetchActiveOffers().map(\.title).sorted() == ["C", "Target"])
        #expect(try latest.fetchOffer(id: target.id)?.attachments == [photo])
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
            let count = try OfferRecord.fetchCount(db)
            #expect(outputs == 0 && count == 0)
        }
    }

    @Test func v2MigrationRepairsOrphanedDiscoveryResultsAndRetiresOrphanedReceiptFacts() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("library.sqlite")

        // Create a v1-only database with out-of-band orphaned offer references (foreign_keys=OFF).
        do {
            var config = Configuration()
            config.foreignKeysEnabled = false
            let v1Queue = try DatabaseQueue(path: url.path, configuration: config)
            try DatabaseContainer.migrator.migrate(v1Queue, upTo: "v1_mac_local")

            try v1Queue.write { db in
                let src = source("src-1")
                try src.insert(db)
                let keptOffer = OfferRecord(
                    id: "offer-kept",
                    issuer: "Bank",
                    title: "Kept",
                    benefit: "10",
                    category: .directDiscount
                )
                try keptOffer.insert(db)

                try db.execute(
                    sql: "INSERT INTO discovery_results(result_id, source_id, offer_id) VALUES (?, ?, ?)",
                    arguments: ["res-kept", src.id, keptOffer.id]
                )
                try db.execute(
                    sql: "INSERT INTO discovery_results(result_id, source_id, offer_id) VALUES (?, ?, ?)",
                    arguments: ["res-orphaned", src.id, "offer-deleted-externally"]
                )

                let reviewJSON = """
                {"candidateEntitlementIds":[],"candidateHoldingIds":[],"candidateOfferIds":["offer-deleted-externally"],"candidatePeriodKeys":[],"candidateSlots":[],"createdAt":"\(t0)","fact":{"campaignName":"Old","category":"community_report","evidenceQuote":"ok","issuer":"Bank","polarity":"confirmed","src":"B1","summary":"ok"},"id":"fact-orphaned","selections":[]}
                """
                let keptReviewJSON = """
                {"candidateEntitlementIds":[],"candidateHoldingIds":[],"candidateOfferIds":[],"candidatePeriodKeys":[],"candidateSlots":[],"createdAt":"\(t0)","fact":{"campaignName":"Kept","category":"community_report","evidenceQuote":"ok","issuer":"Bank","polarity":"confirmed","src":"B1","summary":"ok"},"id":"fact-kept","selections":[]}
                """
                try db.execute(
                    sql: """
                    INSERT INTO receipt_facts(
                        id, source_id, source_revision, anchor, category, evidence_offset,
                        decision, version, review_json, offer_id, entitlement_ids
                    ) VALUES (?, ?, 1, 'B1', 'community_report', NULL, 'applied', 1, ?, ?, '[]')
                    """,
                    arguments: ["fact-orphaned", src.id, reviewJSON, "offer-deleted-externally"]
                )
                try db.execute(
                    sql: """
                    INSERT INTO receipt_facts(
                        id, source_id, source_revision, anchor, category, evidence_offset,
                        decision, version, review_json, offer_id, entitlement_ids
                    ) VALUES (?, ?, 1, 'B1', 'community_report', NULL, 'applied', 1, ?, ?, '[]')
                    """,
                    arguments: ["fact-kept", src.id, keptReviewJSON, keptOffer.id]
                )
            }
        }

        // Opening with DatabaseContainer runs v2_performance_indexes and passes GRDB's PRAGMA foreign_key_check.
        let migrated = try DatabaseContainer(databaseURL: url)
        try migrated.writer.read { db in
            let keptOwner = try String.fetchOne(db, sql: "SELECT offer_id FROM discovery_results WHERE result_id = 'res-kept'")
            let orphanedOwner = try String.fetchOne(db, sql: "SELECT offer_id FROM discovery_results WHERE result_id = 'res-orphaned'")
            #expect(keptOwner == "offer-kept")
            #expect(orphanedOwner == nil)

            let orphanedFact = try #require(try ReceiptFact.fetchOne(db, key: "fact-orphaned"))
            #expect(orphanedFact.decision == .retired)
            #expect(orphanedFact.offerID == nil)
            #expect(orphanedFact.review.candidateOfferIds.isEmpty)

            let keptFact = try #require(try ReceiptFact.fetchOne(db, key: "fact-kept"))
            #expect(keptFact.decision == .applied)
            #expect(keptFact.offerID == "offer-kept")
        }
    }

    @Test("v5_repair_invalid_offer_tracking_state normalizes invalid tracking_state values for reload snapshots")
    func v5MigrationRepairsInvalidOfferTrackingState() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("dealradar-v5-migration-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("library.sqlite")

        do {
            let v4Queue = try DatabaseQueue(path: url.path)
            try DatabaseContainer.migrator.migrate(v4Queue, upTo: "v4_p1_expression_and_partial_indexes")
            try v4Queue.write { db in
                let trashed = OfferRecord(
                    id: "offer-legacy-none",
                    issuer: "Bank",
                    title: "Legacy Trashed",
                    benefit: "10",
                    category: .directDiscount,
                    deletedAt: t0
                )
                try trashed.insert(db)
                let activeTracked = OfferRecord(
                    id: "offer-legacy-tracked",
                    issuer: "Bank",
                    title: "Legacy Tracked",
                    benefit: "20",
                    category: .taskCampaign,
                    trackedAt: t0
                )
                try activeTracked.insert(db)
                try db.execute(
                    sql: "UPDATE offers SET tracking_state = 'none' WHERE id IN ('offer-legacy-none', 'offer-legacy-tracked')"
                )
            }
        }

        let migrated = try DatabaseContainer(databaseURL: url)
        let walletRepo = WalletRepository(container: migrated)
        let snap = try walletRepo.fetchWorkspaceReloadSnapshot(
            includeSourceStats: true,
            todayRange: SourceRepository.localDayUTCRange()
        )
        #expect(snap.offers.count == 1)
        #expect(snap.offers.first?.trackingState == .explicitTracked)
        #expect(snap.trashedOffers.count == 1)
        #expect(snap.trashedOffers.first?.trackingState == .untracked)
    }
}
