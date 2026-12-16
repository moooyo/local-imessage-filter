import Foundation
import GRDB
import Testing
import DealRadarAI
import DealRadarCore
import DealRadarMacEngine

@Suite("Discovery transaction")
struct DiscoveryTransactionTests {
    private struct Transport: AIInferenceTransport {
        func probeHealth() async -> OMLXHealthStatus { .ready(loadedModels: []) }
        func send(_ request: AIChatRequest) async throws -> AIChatResponse {
            switch request.schemaName {
            case "discover_offers": return AIChatResponse(content: """
                [{"issuer":"Sample","title":"Offer A","benefit":"10","category":"direct_discount","audience":"all","cadence":null,"deadline":null,"path":null},
                 {"issuer":"Sample","title":"Offer B","benefit":"20","category":"direct_discount","audience":"all","cadence":null,"deadline":null,"path":null}]
                """)
            case "fit_predicate": return AIChatResponse(content: #"{"clauses":[],"exclusions":[],"hasUnmodeledCondition":false}"#)
            case "match_enum": return AIChatResponse(content: #"{"match":"NONE"}"#)
            default: throw NSError(domain: "fixture", code: 1)
            }
        }
    }

    @Test func oldPlanCannotCommitAgainstNewAttachmentRevisionOrEditedMatch() throws {
        let db = try DatabaseContainer(inMemory: true)
        let sources = SourceRepository(container: db)
        let repo = OfferRepository(container: db)
        let source = try sources.captureSource(SourceRecord(id: "s", kind: .messages, streamKey: "sample",
            receivedAt: "2026-12-15T09:00:00.000Z", factStatus: .done, rawText: "Offer A"))
        let draft = DiscoverCard(issuer: "Sample", title: "Offer A", benefit: "10", category: .directDiscount, audience: .all)
        let plan = OfferRepository.DiscoveryPlan(card: draft, target: nil, fit: nil)
        let next = try sources.updateAttachmentRetry(sourceId: source.id, materializedHashes: ["a.jpg"])
        #expect(throws: WriteConflict.stale("source")) {
            try repo.commitDiscovery([plan], source: source, entries: [], attachments: [])
        }
        try sources.markSourceLaneStatus(sourceId: source.id, discoverStatus: .failed, expectedRevision: source.revision)
        #expect(try sources.fetchPendingSources().first?.revision == next.revision)
        let target = try repo.insertOffer(OfferRecord(issuer: "Sample", title: "Original", benefit: "10", category: .directDiscount))
        let match = OfferRepository.DiscoveryPlan(card: draft, target: target, fit: nil)
        try repo.updateOfferFields(offerId: target.id, patch: .init(title: "Corrected"), basedOn: target)
        #expect(throws: WriteConflict.stale("match")) {
            try repo.commitDiscovery([match], source: next, entries: [], attachments: [])
        }
        let created = try repo.commitDiscovery([plan, plan], source: next, entries: [], attachments: [])
        #expect(created.created.count == 1)
        let latest = try sources.updateAttachmentRetry(sourceId: source.id, materializedHashes: ["b.jpg"])
        let photo = AttachmentRef(sha256: "b", ext: "jpg", role: .poster, sourceId: source.id)
        let result = try repo.commitDiscovery([plan], source: latest, entries: [], attachments: [photo])
        #expect(result.merged == created.created && result.created.isEmpty)
        #expect(try repo.fetchOffer(id: created.created[0])?.attachments == [photo])
    }

    @Test func failureAtCompletionRollsBackAllCandidates() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("test.sqlite")
        let source = SourceRecord(id: "s", kind: .messages, streamKey: "test", upstreamId: "a",
                                  receivedAt: "2026-12-15T09:00:00.000Z", factStatus: .done, rawText: "Offer A 10, Offer B 20")
        for interrupt in [true, false] {
            let db = try DatabaseContainer(databaseURL: url)
            let repo = OfferRepository(container: db)
            let sources = SourceRepository(container: db)
            let pipeline = PipelineOrchestrator(offerRepository: repo, walletRepository: WalletRepository(container: db),
                                                sourceRepository: sources, attachmentStore: try AttachmentStore(libraryRoot: root), transport: Transport())
            if interrupt {
                _ = try sources.captureSource(source)
                try await db.writer.write { db in
                    try db.execute(sql: """
                        CREATE TRIGGER fail_finish BEFORE UPDATE OF discover_status ON sources
                        WHEN NEW.discover_status='done' BEGIN SELECT RAISE(ABORT,'fixture: completion interrupted'); END;
                        """)
                }
                do {
                    _ = try await pipeline.processSource(source)
                    Issue.record("The completion trigger did not fire")
                } catch {
                    #expect(String(describing: error).contains("fixture: completion interrupted"))
                }
                #expect(try repo.fetchActiveOffers().isEmpty)
            } else {
                try await db.writer.write { try $0.execute(sql: "DROP TRIGGER fail_finish") }
                try sources.markSourceLaneStatus(sourceId: source.id, discoverStatus: .pending)
                _ = try await pipeline.processSource(source)
                _ = try await pipeline.processSource(source)
            }
        }
        let reopened = try DatabaseContainer(databaseURL: url)
        let offers = try OfferRepository(container: reopened).fetchActiveOffers()
        #expect(offers.map(\.title).sorted() == ["Offer A", "Offer B"])
        #expect(try SourceRepository(container: reopened).fetchPendingSources().isEmpty)
    }
}
