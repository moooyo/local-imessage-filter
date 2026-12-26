import DealRadarAI
import DealRadarCore
import DealRadarMacEngine
import Foundation
import Testing

@Suite("Pipeline E2E for Audit #18 delayed poster reanalysis and Audit #19 issuer correction")
struct DiscoverySplitRevisionPipelineTests {
    private final class ScriptedTransport: AIInferenceTransport, @unchecked Sendable {
        private let lock = NSLock()
        private var handlers: [String: [String]] = [:]

        func enqueue(schema: String, json: String) {
            lock.withLock { handlers[schema, default: []].append(json) }
        }

        func probeHealth() async -> OMLXHealthStatus { .ready(loadedModels: ["synthetic-4b"]) }

        func send(_ request: AIChatRequest) async throws -> AIChatResponse {
            let reply: String = lock.withLock {
                guard var list = handlers[request.schemaName], !list.isEmpty else {
                    if request.schemaName == "fact_gate" { return #"{"hasFact":false}"# }
                    return "{}"
                }
                let next = list.removeFirst()
                handlers[request.schemaName] = list
                return next
            }
            return AIChatResponse(content: reply, finishReason: "stop")
        }
    }

    private func makeMinimalPNG() -> Data {
        Data([
            0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
            0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
            0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
            0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4,
            0x89, 0x00, 0x00, 0x00, 0x0A, 0x49, 0x44, 0x41,
            0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
            0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00,
            0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE,
            0x42, 0x60, 0x82,
        ])
    }

    @Test("#18 E2E: PipelineOrchestrator rerun after delayed .icloud poster updates unlocked terms and stricter fit")
    func pipelineRerunAfterDelayedPosterUpdatesTermsAndFit() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let container = try DatabaseContainer(databaseURL: dir.appendingPathComponent("library.sqlite"))
        let offerRepo = OfferRepository(container: container)
        let sourceRepo = SourceRepository(container: container)
        let attachStore = try AttachmentStore(libraryRoot: dir.appendingPathComponent("attachments", isDirectory: true))
        let transport = ScriptedTransport()
        let pipeline = PipelineOrchestrator(
            offerRepository: offerRepo,
            sourceRepository: sourceRepo,
            attachmentStore: attachStore,
            transport: transport
        )

        let t1 = "2026-12-10T10:00:00.000Z"
        let t2 = "2026-12-10T10:05:00.000Z"
        let d1 = try #require(ISO8601Timestamp.date(from: t1))
        let d2 = try #require(ISO8601Timestamp.date(from: t2))
        let cmbDebit = HoldingRecord(
            id: "hold-cmb-debit", kind: .card, institution: "招商银行",
            name: "招行银联储蓄卡", network: .unionpay, tier: .classic, cardType: .debit
        )

        let savedSrc1 = try sourceRepo.captureSource(
            SourceRecord(
                id: "src-sms-1", kind: .messages, streamKey: "messages:default", upstreamId: "msg-1",
                senderId: "95555", revision: 1, receivedAt: t1, discoverStatus: .pending, factStatus: .done,
                attachmentRetryAttempts: 1, rawText: "【招商银行】年底消费返现活动开启，详见海报细则"
            ),
            now: t1
        )

        transport.enqueue(schema: "discover_offers", json: """
        [{
          "issuer": "招商银行",
          "title": "年底消费返现",
          "benefit": "消费返现",
          "category": "task_campaign",
          "audience": "all",
          "cadence": "限1次",
          "deadline": "2026-12-20",
          "path": "掌上生活App"
        }]
        """)
        transport.enqueue(schema: "fit_predicate", json: """
        {
          "clauses": [{"bank":"招商银行","cardType":null,"network":null,"minTier":null,"specificProduct":null,"region":null,"audience":null}],
          "exclusions": [],
          "hasUnmodeledCondition": false
        }
        """)

        let out1 = try await pipeline.processSource(savedSrc1, now: d1)
        let offerId = try #require(out1.discoveredOfferIds.first)
        let initial = try #require(try offerRepo.fetchOffer(id: offerId))
        #expect(FitEvaluator.evaluate(offer: initial, holdings: [cmbDebit], catalogInitialized: true) == .eligible)

        // Materialize delayed poster -> bumps revision to 2
        let posterRef = try attachStore.store(data: makeMinimalPNG(), ext: "png", role: .poster, sourceId: savedSrc1.id)
        let refreshed = try sourceRepo.updateAttachmentRetry(
            sourceId: savedSrc1.id, materializedHashes: [posterRef.filename], stillMissing: false, now: t2
        )
        #expect(refreshed.revision == 2)

        transport.enqueue(schema: "discover_offers", json: """
        [{
          "issuer": "招商银行",
          "title": "年底消费返现",
          "benefit": "满3000元返100元（仅限Visa白金卡）",
          "category": "task_campaign",
          "audience": "existing_customer",
          "cadence": "每月1次",
          "deadline": "2026-12-31",
          "path": "掌上生活App搜索年底返现报名"
        }]
        """)
        transport.enqueue(schema: "match_enum", json: #"{"match":"A"}"#)
        transport.enqueue(schema: "fit_predicate", json: """
        {
          "clauses": [{"bank":"招商银行","cardType":"credit","network":"visa","minTier":"platinum","specificProduct":null,"region":null,"audience":null}],
          "exclusions": [],
          "hasUnmodeledCondition": false
        }
        """)

        let out2 = try await pipeline.processSource(refreshed, now: d2)
        #expect(out2.mergedIntoOfferIds == [offerId])

        let enriched = try #require(try offerRepo.fetchOffer(id: offerId))
        #expect(enriched.attachments.count == 1)
        #expect(enriched.benefit == "满3000元返100元（仅限Visa白金卡）")
        #expect(enriched.deadline == "2026-12-31")
        #expect(enriched.cadence == "每月1次")
        #expect(enriched.audience == .existingCustomer)
        #expect(enriched.path == "掌上生活App搜索年底返现报名")
        #expect(FitEvaluator.evaluate(offer: enriched, holdings: [cmbDebit], catalogInitialized: true) == .pending)
    }

    @Test("#23 E2E: PipelineOrchestrator delayed poster updates arbitrary draft title and category without placeholder heuristics")
    func pipelineDelayedPosterUpdatesDraftTitleAndCategory() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let container = try DatabaseContainer(databaseURL: dir.appendingPathComponent("library.sqlite"))
        let offerRepo = OfferRepository(container: container)
        let sourceRepo = SourceRepository(container: container)
        let attachStore = try AttachmentStore(libraryRoot: dir.appendingPathComponent("attachments", isDirectory: true))
        let transport = ScriptedTransport()
        let pipeline = PipelineOrchestrator(
            offerRepository: offerRepo,
            sourceRepository: sourceRepo,
            attachmentStore: attachStore,
            transport: transport
        )

        let t1 = "2026-12-10T10:00:00.000Z"
        let t2 = "2026-12-10T10:05:00.000Z"
        let d1 = try #require(ISO8601Timestamp.date(from: t1))
        let d2 = try #require(ISO8601Timestamp.date(from: t2))

        let savedSrc1 = try sourceRepo.captureSource(
            SourceRecord(
                id: "src-wx-23", kind: .wxGroup, streamKey: "wx:g1", upstreamId: "wx-23",
                senderId: "alice", revision: 1, receivedAt: t1, discoverStatus: .pending, factStatus: .done,
                attachmentRetryAttempts: 1, rawText: "转发招行活动海报"
            ),
            now: t1
        )
        transport.enqueue(schema: "discover_offers", json: """
        [{
          "issuer": "招商银行",
          "title": "招行活动海报",
          "benefit": "详见附件海报图片，具体金额待加载",
          "category": "task_campaign",
          "audience": "all"
        }]
        """)
        transport.enqueue(schema: "fit_predicate", json: #"{"clauses":[],"exclusions":[],"hasUnmodeledCondition":false}"#)

        let out1 = try await pipeline.processSource(savedSrc1, now: d1)
        let offerId = try #require(out1.discoveredOfferIds.first)

        let posterRef = try attachStore.store(data: makeMinimalPNG(), ext: "png", role: .poster, sourceId: savedSrc1.id)
        let refreshed = try sourceRepo.updateAttachmentRetry(
            sourceId: savedSrc1.id, materializedHashes: [posterRef.filename], stillMissing: false, now: t2
        )

        transport.enqueue(schema: "discover_offers", json: """
        [{
          "issuer": "招商银行",
          "title": "招商银行周五满100返20",
          "benefit": "每周五消费满100返20元刷卡金",
          "category": "direct_discount",
          "audience": "all"
        }]
        """)
        transport.enqueue(schema: "match_enum", json: #"{"match":"A"}"#)
        transport.enqueue(schema: "fit_predicate", json: #"{"clauses":[],"exclusions":[],"hasUnmodeledCondition":false}"#)

        let out2 = try await pipeline.processSource(refreshed, now: d2)
        #expect(out2.mergedIntoOfferIds == [offerId])

        let updated = try #require(try offerRepo.fetchOffer(id: offerId))
        #expect(updated.title == "招商银行周五满100返20")
        #expect(updated.benefit == "每周五消费满100返20元刷卡金")
        #expect(updated.category == .directDiscount)
        #expect(updated.attachments.count == 1)
    }
}
