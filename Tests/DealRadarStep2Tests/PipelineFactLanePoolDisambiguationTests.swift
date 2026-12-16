import DealRadarAI
import DealRadarCore
import DealRadarMacEngine
import Foundation
import GRDB
import Synchronization
import Testing

private final class ScriptedFactTransport: AIInferenceTransport, @unchecked Sendable {
    private let handler: @Sendable (AIChatRequest) throws -> AIChatResponse

    init(handler: @escaping @Sendable (AIChatRequest) throws -> AIChatResponse) {
        self.handler = handler
    }

    func probeHealth() async -> OMLXHealthStatus {
        .ready(loadedModels: ["Qwen3.5-4B-8bit"])
    }

    func send(_ request: AIChatRequest) async throws -> AIChatResponse {
        try handler(request)
    }
}

@Suite("B Step 2 — PipelineOrchestrator Fact Lane Multi-Pool Disambiguation & Stop-Loss")
struct PipelineFactLanePoolDisambiguationTests {

    @Test("Fact lane routes same-issuer multi-pool ambiguous usage receipt to pending only under both DB orders, then confirms, replays cleanly & syncs")
    func testFactLaneAmbiguousMultiPoolReversedOrderAndConfirmReplay() async throws {
        for reverseOrder in [false, true] {
            let tmpRoot = FileManager.default.temporaryDirectory.appendingPathComponent("dealradar-pipe-pool-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: tmpRoot, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: tmpRoot) }

            let dbURL = tmpRoot.appendingPathComponent("mac.sqlite")
            let db = try DatabaseContainer(databaseURL: dbURL)
            let offerRepo = OfferRepository(container: db)
            let walletRepo = WalletRepository(container: db)
            let sourceRepo = SourceRepository(container: db)
            let attachStore = try AttachmentStore(libraryRoot: tmpRoot)

            // Vary expiresAt so fetchActiveEntitlements() returns pools in opposite orders!
            let poolLounge = EntitlementRecord(
                id: "pool-lounge",
                family: .allowancePool,
                issuer: "中国工商银行",
                title: "机场贵宾厅",
                valueDisplay: "6次",
                expiresAt: reverseOrder ? "2027-06-30" : "2027-01-31",
                logs: [EntitlementLogEntry(id: "g-lounge", kind: .grant, deltaMinorUnits: 600, unit: .count, effectiveAt: "2026-01-01T00:00:00Z", origin: .official)]
            )
            let poolTransfer = EntitlementRecord(
                id: "pool-transfer",
                family: .allowancePool,
                issuer: "中国工商银行",
                title: "机场接送机",
                valueDisplay: "2次",
                expiresAt: reverseOrder ? "2027-01-31" : "2027-06-30",
                logs: [EntitlementLogEntry(id: "g-transfer", kind: .grant, deltaMinorUnits: 200, unit: .count, effectiveAt: "2026-01-01T00:00:00Z", origin: .official)]
            )
            _ = try walletRepo.grantEntitlements(reverseOrder ? [poolTransfer, poolLounge] : [poolLounge, poolTransfer])

            let factJSON = """
            [
              {"src":"B1","category":"usage","polarity":"confirmed","issuer":"工商银行","campaignName":null,"summary":"已核销使用1次白金卡权益","quantity":null,"amount":1,"unit":"count","progressKind":null,"cutoffDate":null,"credentialCode":null,"expiresAt":null,"period":null,"cardLast4":null},
              {"src":"B1","category":"balance_checkpoint","polarity":"confirmed","issuer":"工商银行","campaignName":null,"summary":"白金卡权益剩余5次","quantity":null,"amount":5,"unit":"count","progressKind":null,"cutoffDate":null,"credentialCode":null,"expiresAt":null,"period":null,"cardLast4":null}
            ]
            """
            let reversedFactJSON = """
            [
              {"src":"B1","category":"balance_checkpoint","polarity":"confirmed","issuer":"工商银行","campaignName":null,"summary":"白金卡权益剩余5次","quantity":null,"amount":5,"unit":"count","progressKind":null,"cutoffDate":null,"credentialCode":null,"expiresAt":null,"period":null,"cardLast4":null},
              {"src":"B1","category":"usage","polarity":"confirmed","issuer":"工商银行","campaignName":null,"summary":"已核销使用1次白金卡权益","quantity":null,"amount":1,"unit":"count","progressKind":null,"cutoffDate":null,"credentialCode":null,"expiresAt":null,"period":null,"cardLast4":null}
            ]
            """

            let transport = ScriptedFactTransport { req in
                switch req.schemaName {
                case "fact_gate":
                    return AIChatResponse(content: "{\"hasFact\":true}")
                case "fact_read":
                    return AIChatResponse(content: reverseOrder ? reversedFactJSON : factJSON)
                default:
                    return AIChatResponse(content: "[]")
                }
            }

            let orchestrator = PipelineOrchestrator(
                offerRepository: offerRepo,
                walletRepository: walletRepo,
                sourceRepository: sourceRepo,
                attachmentStore: attachStore,
                transport: transport
            )

            let src = try sourceRepo.captureSource(
                SourceRecord(
                    id: "sms-icbc-1",
                    kind: .messages,
                    streamKey: "messages",
                    upstreamId: "guid-icbc-1",
                    senderId: "95588",
                    receivedAt: "2026-12-15T10:00:00Z",
                    discoverStatus: .done, // Focus strictly on fact lane
                    factStatus: .pending,
                    rawText: "【工商银行】您已成功核销使用1次白金卡权益，剩余5次。",
                    blocks: [SourceBlock(id: "B1", author: "95588", text: "【工商银行】您已成功核销使用1次白金卡权益，剩余5次。")]
                )
            )

            let outcome = try await orchestrator.processSource(src, priority: .live)
            #expect(outcome.factsApplied == 0)
            #expect(outcome.pendingFactsQueued == 2)

            // Neither pool mutated!
            #expect(BalanceCalculator.remainingBalance(from: try #require(try walletRepo.fetchEntitlement(id: "pool-lounge")).logs)?.minorUnits == 600)
            #expect(BalanceCalculator.remainingBalance(from: try #require(try walletRepo.fetchEntitlement(id: "pool-transfer")).logs)?.minorUnits == 200)

            let pending = try sourceRepo.receipts.fetchPendingEntitlementReceipts()
            #expect(pending.count == 2)
            #expect(pending.allSatisfy { $0.item.candidateOfferIds.isEmpty })
            #expect(pending.allSatisfy { $0.candidateEntitlementIds == ["pool-lounge", "pool-transfer"] })

            // Confirm BOTH usage and checkpoint onto pool-lounge -> same-source dominance keeps balance at 5!
            for item in pending {
                _ = try sourceRepo.receipts.confirmEntitlementReceipt(
                    sourceId: item.sourceId,
                    pendingFactId: item.pendingFactId,
                    targetEntitlementId: "pool-lounge",
                    now: "2026-12-15T10:05:00Z"
                )
            }
            #expect(try sourceRepo.receipts.fetchPendingEntitlementReceipts().isEmpty)
            #expect(BalanceCalculator.remainingBalance(from: try #require(try walletRepo.fetchEntitlement(id: "pool-lounge")).logs)?.minorUnits == 500)
            #expect(BalanceCalculator.remainingBalance(from: try #require(try walletRepo.fetchEntitlement(id: "pool-transfer")).logs)?.minorUnits == 200)

            // Replay fact lane on the same source -> must NOT re-queue already-confirmed receipts or double-debit!
            try sourceRepo.markSourceLaneStatus(sourceId: src.id, factStatus: .pending)
            var replaySrc = src
            replaySrc.factStatus = .pending
            let replayOutcome = try await orchestrator.processSource(replaySrc, priority: .live)
            #expect(replayOutcome.factsApplied == 0)
            #expect(replayOutcome.pendingFactsQueued == 0)
            #expect(try sourceRepo.receipts.fetchPendingEntitlementReceipts().isEmpty)
            #expect(BalanceCalculator.remainingBalance(from: try #require(try walletRepo.fetchEntitlement(id: "pool-lounge")).logs)?.minorUnits == 500)
        }
    }

    @Test("Fact lane blocks expectedFuture achievement from marking participation achieved")
    func testFactLaneBlocksExpectedFutureAchievement() async throws {
        let tmpRoot = FileManager.default.temporaryDirectory.appendingPathComponent("dealradar-pipe-fut-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpRoot) }

        let db = try DatabaseContainer(inMemory: true)
        let offerRepo = OfferRepository(container: db)
        let walletRepo = WalletRepository(container: db)
        let sourceRepo = SourceRepository(container: db)
        let attachStore = try AttachmentStore(libraryRoot: tmpRoot)

        let offer = try offerRepo.insertOffer(
            OfferRecord(
                id: "o-dec-spend",
                issuer: "招商银行",
                entityKeys: ["cmb"],
                title: "12月消费达标礼",
                benefit: "满3000送50",
                category: .taskCampaign,
                publishedAt: "2026-12-01T00:00:00Z"
            )
        )
        let tracked = try walletRepo.enableTrackingAndReminders(offerId: offer.id, periodKey: "2026-12")
        _ = try walletRepo.recordManualProgress(
            ProgressSnapshot(
                label: "已消费 ¥2,400",
                value: ScaledQuantity(minorUnits: 240_000, unit: .cny),
                cutoffDate: CivilDate(year: 2026, month: 12, day: 14),
                origin: .manualIphone,
                createdAt: "2026-12-14T10:00:00Z"
            ),
            basedOn: tracked
        )

        let transport = ScriptedFactTransport { req in
            switch req.schemaName {
            case "fact_gate":
                return AIChatResponse(content: "{\"hasFact\":true}")
            case "fact_read":
                return AIChatResponse(content: """
                [{"src":"B1","category":"achievement","polarity":"expected_future","issuer":"招商银行","campaignName":"12月消费达标礼","summary":"预计月底可达成3000元目标","quantity":null,"amount":3000,"unit":"cny","progressKind":"achieved","cutoffDate":null,"credentialCode":null,"expiresAt":null,"period":"2026-12","cardLast4":null}]
                """)
            case "match_enum":
                return AIChatResponse(content: "{\"match\":\"A\"}")
            default:
                return AIChatResponse(content: "[]")
            }
        }

        let orchestrator = PipelineOrchestrator(
            offerRepository: offerRepo,
            walletRepository: walletRepo,
            sourceRepository: sourceRepo,
            attachmentStore: attachStore,
            transport: transport
        )

        let src = try sourceRepo.captureSource(
            SourceRecord(
                id: "sms-cmb-fut",
                kind: .messages,
                streamKey: "messages",
                upstreamId: "guid-cmb-fut",
                senderId: "95555",
                receivedAt: "2026-12-15T10:00:00Z",
                discoverStatus: .done,
                factStatus: .pending,
                rawText: "【招商银行】您的12月消费达标礼预计月底即可达标。",
                blocks: [SourceBlock(id: "B1", author: "95555", text: "【招商银行】您的12月消费达标礼预计月底即可达标。")]
            )
        )

        let outcome = try await orchestrator.processSource(src, priority: .live)
        #expect(outcome.factsApplied == 0)
        #expect(outcome.pendingFactsQueued == 0)

        let part = try #require(try walletRepo.fetchParticipation(offerId: offer.id, periodKey: "2026-12"))
        #expect(BalanceCalculator.isGoalAchieved(from: part.logs) == false)
        #expect(BalanceCalculator.headlineProgressSnapshot(from: part.logs)?.value?.minorUnits == 240_000)
    }

    @Test("Fact lane auto-debits uniquely matched pool regardless of DB order and recovers cleanly after transient AI failure")
    func testFactLaneUniqueMatchAndTransientFailureRetry() async throws {
        final class AttemptBox: @unchecked Sendable {
            private let lock = NSLock()
            private var attempts = 0
            func next() -> Int { lock.withLock { attempts += 1; return attempts } }
        }

        let tmpRoot = FileManager.default.temporaryDirectory.appendingPathComponent("dealradar-pipe-retry-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpRoot) }

        let db = try DatabaseContainer(inMemory: true)
        let offerRepo = OfferRepository(container: db)
        let walletRepo = WalletRepository(container: db)
        let sourceRepo = SourceRepository(container: db)
        let attachStore = try AttachmentStore(libraryRoot: tmpRoot)

        let poolLounge = EntitlementRecord(
            id: "pool-lounge",
            family: .allowancePool,
            issuer: "中国工商银行",
            title: "机场贵宾厅",
            valueDisplay: "6次",
            expiresAt: "2027-01-31",
            logs: [EntitlementLogEntry(id: "g-l", kind: .grant, deltaMinorUnits: 600, unit: .count, effectiveAt: "2026-01-01T00:00:00Z", origin: .official)]
        )
        let poolTransfer = EntitlementRecord(
            id: "pool-transfer",
            family: .allowancePool,
            issuer: "中国工商银行",
            title: "机场接送机",
            valueDisplay: "2次",
            expiresAt: "2027-06-30",
            logs: [EntitlementLogEntry(id: "g-t", kind: .grant, deltaMinorUnits: 200, unit: .count, effectiveAt: "2026-01-01T00:00:00Z", origin: .official)]
        )
        _ = try walletRepo.grantEntitlements([poolLounge, poolTransfer])

        let box = AttemptBox()
        let transport = ScriptedFactTransport { req in
            switch req.schemaName {
            case "fact_gate":
                return AIChatResponse(content: "{\"hasFact\":true}")
            case "fact_read":
                // Fail both b512 and its off fallback on the first processSource attempt so the lane fails transiently
                if box.next() <= 2 {
                    throw OMLXClientError.networkError("simulated transient failure")
                }
                return AIChatResponse(content: """
                [{"src":"B1","category":"usage","polarity":"confirmed","issuer":"工行","campaignName":"机场接送机","summary":"机场接送机已核销1次","quantity":null,"amount":1,"unit":"count","progressKind":null,"cutoffDate":null,"credentialCode":null,"expiresAt":null,"period":null,"cardLast4":null}]
                """)
            default:
                return AIChatResponse(content: "[]")
            }
        }

        let orchestrator = PipelineOrchestrator(
            offerRepository: offerRepo,
            walletRepository: walletRepo,
            sourceRepository: sourceRepo,
            attachmentStore: attachStore,
            transport: transport
        )

        let src = try sourceRepo.captureSource(
            SourceRecord(
                id: "sms-icbc-unique",
                kind: .messages,
                streamKey: "messages",
                upstreamId: "guid-icbc-unique",
                senderId: "95588",
                receivedAt: "2026-12-15T11:00:00Z",
                discoverStatus: .done,
                factStatus: .pending,
                rawText: "【工商银行】您的机场接送机已核销1次。",
                blocks: [SourceBlock(id: "B1", author: "95588", text: "【工商银行】您的机场接送机已核销1次。")]
            )
        )

        // First attempt fails transiently -> neither pool mutated, no pending queued
        await #expect(throws: OMLXClientError.self) {
            _ = try await orchestrator.processSource(src, priority: .live)
        }
        #expect(BalanceCalculator.remainingBalance(from: try #require(try walletRepo.fetchEntitlement(id: "pool-transfer")).logs)?.minorUnits == 200)
        #expect(BalanceCalculator.remainingBalance(from: try #require(try walletRepo.fetchEntitlement(id: "pool-lounge")).logs)?.minorUnits == 600)

        // Retry after marking factStatus back to .pending -> succeeds once & debits ONLY pool-transfer!
        try sourceRepo.markSourceLaneStatus(sourceId: src.id, factStatus: .pending)
        let scannedOffers = Mutex(false)
        try await db.writer.write { db in
            db.trace { event in
                let sql = String(describing: event).lowercased().replacingOccurrences(of: "\"", with: "")
                if sql.contains("from offers") { scannedOffers.withLock { $0 = true } }
            }
        }
        let retryOutcome = try await orchestrator.processSource(src, priority: .live)
        #expect(!scannedOffers.withLock { $0 })
        _ = try offerRepo.fetchActiveOffers()
        #expect(scannedOffers.withLock { $0 }, "Control: the trace must observe a real offer query")
        try await db.writer.write { $0.trace(options: []) }
        #expect(retryOutcome.factsApplied == 1)
        #expect(retryOutcome.pendingFactsQueued == 0)
        #expect(BalanceCalculator.remainingBalance(from: try #require(try walletRepo.fetchEntitlement(id: "pool-transfer")).logs)?.minorUnits == 100)
        #expect(BalanceCalculator.remainingBalance(from: try #require(try walletRepo.fetchEntitlement(id: "pool-lounge")).logs)?.minorUnits == 600)
    }
}
