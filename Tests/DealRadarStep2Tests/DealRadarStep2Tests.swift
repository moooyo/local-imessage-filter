import CoreGraphics
import DealRadarAI
import DealRadarCore
import DealRadarMacEngine
import Foundation
import ImageIO
import SQLite3
import Testing
import UniformTypeIdentifiers

// MARK: - Mock AI Transport

private final class MockAITransport: AIInferenceTransport, @unchecked Sendable {
    private let lock = NSLock()
    private let handler: @Sendable (AIChatRequest, Int) throws -> AIChatResponse
    private var callCount = 0
    private var recordedRequests: [AIChatRequest] = []

    init(handler: @escaping @Sendable (AIChatRequest, Int) throws -> AIChatResponse) {
        self.handler = handler
    }

    var calls: [AIChatRequest] { lock.withLock { recordedRequests } }

    func probeHealth() async -> OMLXHealthStatus {
        .ready(loadedModels: ["Qwen3.5-4B-8bit"])
    }

    func send(_ request: AIChatRequest) async throws -> AIChatResponse {
        let idx = lock.withLock { () -> Int in
            let current = callCount
            callCount += 1
            recordedRequests.append(request)
            return current
        }
        return try handler(request, idx)
    }
}

private struct MockAirlineClient: AirlineMileageDirectClient {
    let outcome: AirlineDirectAPIRefreshOutcome
    func refresh(
        credential: AirlineAuthSessionCredential,
        timeoutSeconds: TimeInterval
    ) async -> (outcome: AirlineDirectAPIRefreshOutcome, updatedCredential: AirlineAuthSessionCredential) {
        (outcome, credential)
    }
}

@Suite("Step 2 — DealRadarAI & DealRadarMacEngine")
struct DealRadarStep2Tests {

    // MARK: - 1. OMLXClient <think> Stripping & b512 -> off Fallback

    @Test("OMLXClient strips <think> blocks and automatically falls back from truncated b512 to strict off schema")
    func testOMLXThinkingFallbackAndExtraction() async throws {
        let rawWithThink = "<think>analyze careful</think>\n```json\n[{\"issuer\":\"招行\"}]\n```"
        let extracted = try OMLXClient.extractJSONData(from: rawWithThink)
        #expect(String(data: extracted, encoding: .utf8) == "[{\"issuer\":\"招行\"}]")

        let mock = MockAITransport { req, idx in
            if idx == 0 {
                // First call must be thinking lane (b512, nil schema) -> simulate truncation
                #expect(req.thinkingBudget == 512)
                #expect(req.jsonSchema == nil)
                return AIChatResponse(content: "<think>running out of budget...", finishReason: "length")
            }
            // Second call must be strict off fallback!
            #expect(req.thinkingBudget == nil)
            #expect(req.jsonSchema != nil)
            return AIChatResponse(
                content: """
                [{"src":"B1","category":"enrollment","polarity":"confirmed","issuer":"招商银行","campaignName":"十元风暴","summary":"已报名十元风暴","quantity":null,"amount":null,"unit":null,"progressKind":null,"cutoffDate":null,"credentialCode":null,"expiresAt":null,"period":"2026-12","cardLast4":null}]
                """,
                finishReason: "stop"
            )
        }

        let source = SourceRecord(
            kind: .messages,
            streamKey: "messages",
            rawText: "【招商银行】您已成功报名十元风暴",
            blocks: [SourceBlock(id: "B1", author: "95555", text: "【招商银行】您已成功报名十元风暴")]
        )
        let facts = try await FactAndExtractCodec.runFactRead(source: source, transport: mock)
        #expect(mock.calls.count == 2)
        #expect(facts.count == 1)
        #expect(facts[0].issuer == "招商银行")
        #expect(facts[0].campaignName == "十元风暴")
    }

    // MARK: - 2. LinkMetadataAdapter Deterministic Token/SSRF/wx-db Guard & OpenGraph Parser

    @Test("LinkMetadataAdapter deterministically blocks personal tokens, JWTs, SSRF & mp.weixin.qq.com while allowing clean public URLs")
    func testLinkMetadataSafetyGuardsAndOGParser() async {
        let blockedURLs = [
            "https://promo.bank-demo.invalid/act?actId=1201&token=user_secret_99812",
            "https://promo.bank-demo.invalid/rules?openid=oX9kL2pQ7&uid=882190",
            "https://promo.bank-demo.invalid/info?phone=13800000000&sig=9f8a7b6c5d",
            "https://promo.pay-demo.invalid/event?invite_code=VIP888&share_uid=99102",
            "https://promo.bank-demo.invalid/page?p=a8F9k2L0mN4qR7tV9wX2yZ5bC8dE1f",
            "https://promo.pay-demo.invalid/s/eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJ1aWQiOjEyM30.sig",
            "http://127.0.0.1:8000/v1/models",
            "http://192.168.1.1/admin",
            "https://mp.weixin.qq.com/s/demo-article-202612",
            "javascript:alert(1)",
        ]
        for u in blockedURLs {
            #expect(LinkMetadataAdapter.evaluateDeterministicURLGuard(u) != .allowed, "Should block: \(u)")
        }

        let allowedURLs = [
            "https://promo.bank-demo.invalid/2026/fuel-rules",
            "https://promo.bank-demo.invalid/detail?actId=202612&city=beijing",
            "https://hotel-demo.invalid/offers/stay2get1?utm_source=newsletter",
        ]
        for u in allowedURLs {
            #expect(LinkMetadataAdapter.evaluateDeterministicURLGuard(u) == .allowed, "Should allow Stage 1: \(u)")
        }

        // Stage-2 fail-closed check when AI fails or flags one-time link
        let failingAI = MockAITransport { _, _ in
            throw OMLXClientError.networkError("offline")
        }
        let safeWhenOffline = await LinkSafetyCodec.isSafeForOpenGraphPreview(
            url: "https://u.bank-demo.invalid/k8M2p",
            surroundingText: "此链接为一次性专属链接",
            sourceKind: .messages,
            sender: "95500",
            transport: failingAI
        )
        #expect(safeWhenOffline == false)

        // OpenGraph parser
        let html = """
        <html><head>
        <title>Fallback Title</title>
        <meta property="og:title" content="招行12月境外返现细则" />
        <meta content="最高返现5%，附适用商户列表" property="og:description" />
        <meta property="og:image" content="https://cdn.bank-demo.invalid/banner.png" />
        </head></html>
        """
        let og = LinkMetadataAdapter.parseOpenGraph(fromHTML: html)
        #expect(og.title == "招行12月境外返现细则")
        #expect(og.description == "最高返现5%，附适用商户列表")
        #expect(og.imageURL == "https://cdn.bank-demo.invalid/banner.png")
    }

    // MARK: - 3. HardCandidateFilter Co-Brand Recall, Exclusions & 5-Signal Top-8

    @Test("HardCandidateFilter bridges co-brand entity_keys, enforces exclusions, widens factAttribution to 120d & ranks >8 pools")
    func testHardCandidateFilter() {
        let bobFuel = OfferRecord(
            id: "o-bob-fuel",
            issuer: "北京银行",
            entityKeys: IssuerRegistry.extractEntityKeys(issuer: "北京银行", title: "周五中石化加油返20", text: "信用卡"),
            title: "周五中石化加油返20",
            benefit: "满200返20",
            category: .directDiscount,
            publishedAt: "2026-12-01T10:00:00Z"
        )
        let bobDebit = OfferRecord(
            id: "o-bob-debit",
            issuer: "北京银行",
            entityKeys: ["bob", "sinopec"],
            title: "北京银行借记卡中石化加油",
            benefit: "借记卡满200减10",
            category: .directDiscount,
            publishedAt: "2026-12-01T10:00:00Z"
        )
        let bobShanghai = OfferRecord(
            id: "o-bob-sh",
            issuer: "北京银行",
            entityKeys: ["bob", "sinopec"],
            title: "上海地区中石化加油返20",
            benefit: "信用卡满200返20",
            category: .directDiscount,
            publishedAt: "2026-12-01T10:00:00Z"
        )
        let oldDecCampaign = OfferRecord(
            id: "o-dec-old",
            issuer: "招商银行",
            entityKeys: ["cmb"],
            title: "招行12月消费达标礼",
            benefit: "满5000送50",
            category: .taskCampaign,
            publishedAt: "2026-10-05T10:00:00Z" // 85 days before Jan 1 -> outside 60d offerDedup, inside 120d factAttribution!
        )

        // Co-brand target led by merchant "中石化" still recalls "北京银行" offer via `sinopec` key!
        let coBrandTarget = CandidateTarget(
            issuer: "中石化",
            title: "中石化易捷周五刷北京银行信用卡加油",
            text: "北京地区信用卡满200返20",
            category: .directDiscount,
            receivedAt: "2026-12-15T10:00:00Z"
        )
        let coBrandPool = HardCandidateFilter.selectCandidates(
            for: coBrandTarget,
            from: [bobFuel, bobDebit, bobShanghai],
            mode: .offerDedup
        )
        // Debit card and Shanghai branch both excluded cleanly!
        #expect(coBrandPool.map(\.id) == ["o-bob-fuel"])

        // 120-day factAttribution recall vs 60-day offerDedup
        let janPayout = CandidateTarget(
            issuer: "招商银行",
            title: "12月消费达标礼",
            text: "奖励已发放",
            receivedAt: "2027-01-01T10:00:00Z"
        )
        #expect(HardCandidateFilter.selectCandidates(for: janPayout, from: [oldDecCampaign], mode: .offerDedup).isEmpty)
        #expect(HardCandidateFilter.selectCandidates(for: janPayout, from: [oldDecCampaign], mode: .factAttribution).map(\.id) == ["o-dec-old"])

        // Large-pool (>8) 5-signal ranking puts exact URL + numeric fingerprint candidate #1 within Top 8
        var largePool: [OfferRecord] = []
        for i in 0..<12 {
            largePool.append(
                OfferRecord(
                    id: "cmb-\(i)",
                    issuer: "招商银行",
                    entityKeys: ["cmb"],
                    title: "招行普通活动\(i)",
                    benefit: "随机立减",
                    category: .directDiscount,
                    entries: i == 9 ? [OfferEntry(label: "链接", kind: .url, value: "https://cmb.invalid/exact", purpose: .enrollment)] : [],
                    publishedAt: "2026-12-01T10:00:00Z"
                )
            )
        }
        let ranked = HardCandidateFilter.selectCandidates(
            for: CandidateTarget(issuer: "招行", title: "十元风暴", text: "满5000", urls: ["https://cmb.invalid/exact/"], receivedAt: "2026-12-10T10:00:00Z"),
            from: largePool,
            mode: .offerDedup
        )
        #expect(ranked.count == 8)
        #expect(ranked.first?.id == "cmb-9")
    }

    @Test("Audit #29 & #34: HardCandidateFilter recalls corrected current issuer and active long-term campaigns older than 120 days")
    func testHardCandidateFilterIssuerCorrectionAndLongTermRecall() throws {
        // Audit #29: Correcting issuer from 招行 to 建行 must recall 建行 receipts
        let db = try DatabaseContainer(inMemory: true)
        let repo = OfferRepository(container: db)
        let initial = try repo.insertOffer(
            OfferRecord(
                id: "offer-corrected",
                issuer: "招行",
                title: "Coffee",
                benefit: "10",
                category: .directDiscount,
                publishedAt: "2026-12-01T10:00:00Z"
            )
        )
        let corrected = try repo.updateOfferFields(
            offerId: initial.id,
            patch: .init(issuer: "建行"),
            basedOn: initial,
            now: "2026-12-02T10:00:00Z"
        )
        let ccbReceipt = CandidateTarget(
            issuer: "建行",
            title: "Coffee",
            text: "建行Coffee报名成功",
            receivedAt: "2026-12-10T10:00:00Z"
        )
        #expect(HardCandidateFilter.selectCandidates(for: ccbReceipt, from: [corrected], mode: .factAttribution).map(\.id) == ["offer-corrected"])
        #expect(HardCandidateFilter.selectCandidates(for: ccbReceipt, from: [corrected], mode: .offerDedup).map(\.id) == ["offer-corrected"])

        // Even an in-memory record with stale entityKeys recalls its current issuer
        let staleKeysOffer = OfferRecord(
            id: "offer-stale-keys",
            issuer: "中国建设银行",
            entityKeys: ["cmb"],
            title: "Coffee",
            benefit: "10",
            category: .directDiscount,
            publishedAt: "2026-12-01T10:00:00Z"
        )
        #expect(HardCandidateFilter.selectCandidates(for: ccbReceipt, from: [staleKeysOffer], mode: .factAttribution).map(\.id) == ["offer-stale-keys"])

        // Audit #34: Long-term campaign published > 120 days ago remains recallable alongside far-future deadline
        let longTermOffer = OfferRecord(
            id: "offer-long",
            issuer: "招商银行",
            entityKeys: ["cmb"],
            title: "长期咖啡礼",
            benefit: "满20减10",
            category: .directDiscount,
            deadline: "长期",
            publishedAt: "2026-01-01T10:00:00Z"
        )
        let farDeadlineOffer = OfferRecord(
            id: "offer-far",
            issuer: "招商银行",
            entityKeys: ["cmb"],
            title: "长期咖啡礼",
            benefit: "满20减10",
            category: .directDiscount,
            deadline: "2027-12-31",
            publishedAt: "2026-01-01T10:00:00Z"
        )
        let undatedOldOffer = OfferRecord(
            id: "offer-old-nil",
            issuer: "招商银行",
            entityKeys: ["cmb"],
            title: "长期咖啡礼",
            benefit: "满20减10",
            category: .directDiscount,
            deadline: nil,
            publishedAt: "2026-01-01T10:00:00Z"
        )
        let receipt = CandidateTarget(
            issuer: "招行",
            title: "长期咖啡礼",
            text: "长期咖啡礼报名成功",
            receivedAt: "2026-12-15T10:00:00Z"
        )
        let recalledFact = HardCandidateFilter.selectCandidates(
            for: receipt,
            from: [longTermOffer, farDeadlineOffer, undatedOldOffer],
            mode: .factAttribution
        )
        #expect(Set(recalledFact.map(\.id)) == ["offer-long", "offer-far"])

        let recalledDedup = HardCandidateFilter.selectCandidates(
            for: receipt,
            from: [longTermOffer, farDeadlineOffer, undatedOldOffer],
            mode: .offerDedup
        )
        #expect(Set(recalledDedup.map(\.id)) == ["offer-long", "offer-far"])
    }

    // MARK: - 4. InferenceQueue Priority (Live Jumps Ahead of Backfill) & Concurrency Cap

    @Test("InferenceQueue prioritizes live & interactive ahead of backfill while honoring maxConcurrency")
    func testInferenceQueuePriority() async throws {
        final class OrderBox: @unchecked Sendable {
            private let lock = NSLock()
            private var items: [String] = []
            func append(_ s: String) { lock.withLock { items.append(s) } }
            var snapshot: [String] { lock.withLock { items } }
        }
        let queue = InferenceQueue(maxConcurrency: 1)
        let box = OrderBox()

        // Hold the single slot briefly while enqueueing backfill, live, and interactive tasks
        let blocker = Task {
            try await queue.enqueue(priority: .live) {
                box.append("slot-holder")
                try await Task.sleep(for: .milliseconds(80))
            }
        }
        try await Task.sleep(for: .milliseconds(15))

        let tBackfill = Task {
            try await queue.enqueue(priority: .backfill) { box.append("backfill") }
        }
        let tLive = Task {
            try await queue.enqueue(priority: .live) { box.append("live") }
        }
        let tInteractive = Task {
            try await queue.enqueue(priority: .interactive) { box.append("interactive") }
        }

        _ = try await (blocker.value, tBackfill.value, tLive.value, tInteractive.value)
        #expect(box.snapshot == ["slot-holder", "interactive", "live", "backfill"])
    }

    // MARK: - 5. PipelineOrchestrator Same-Source Ordering (Mixed Receipt + New Offer) & Summary Sanitization

    @Test("PipelineOrchestrator commits same-source Discover before FactRead and sanitizes SummarizeCodec Markdown")
    func testPipelineOrchestratorSameSourceOrdering() async throws {
        let db = try DatabaseContainer(inMemory: true)
        let tmpRoot = FileManager.default.temporaryDirectory.appendingPathComponent("dealradar-step2-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmpRoot) }

        let offerRepo = OfferRepository(container: db)
        let walletRepo = WalletRepository(container: db)
        let sourceRepo = SourceRepository(container: db)
        let attachStore = try AttachmentStore(libraryRoot: tmpRoot)

        // Seed existing Dec offer that the receipt binds to
        let existingOffer = try offerRepo.insertOffer(
            OfferRecord(
                id: "o-dec-enrolled",
                issuer: "北京银行",
                entityKeys: ["bob"],
                title: "12月刷卡达标礼",
                benefit: "满5000返50",
                category: .taskCampaign,
                publishedAt: "2026-12-01T00:00:00Z"
            )
        )

        let mock = MockAITransport { req, _ in
            switch req.schemaName {
            case "discover_offers":
                return AIChatResponse(content: """
                [{"issuer":"北京银行","title":"周五中石化加油返20","benefit":"每周五加油满200返20","category":"direct_discount","audience":"all","cadence":"每周五","deadline":"2026-12-31","path":"北银App报名"}]
                """)
            case "match_enum":
                if case .text(let s) = req.userContent, s.contains("enrollment") {
                    // Find whichever candidate label corresponds to "12月刷卡达标礼"
                    for line in s.components(separatedBy: "\n") where line.contains("12月刷卡达标礼") {
                        if line.hasPrefix("[A]") { return AIChatResponse(content: "{\"match\":\"A\"}") }
                        if line.hasPrefix("[B]") { return AIChatResponse(content: "{\"match\":\"B\"}") }
                    }
                }
                return AIChatResponse(content: "{\"match\":\"NONE\"}")
            case "fit_predicate":
                return AIChatResponse(content: "{\"clauses\":[{\"bank\":\"北京银行\",\"cardType\":\"credit\",\"network\":null,\"minTier\":null,\"specificProduct\":null,\"region\":null,\"audience\":null}],\"exclusions\":[],\"hasUnmodeledCondition\":false}")
            case "fact_gate":
                return AIChatResponse(content: "{\"hasFact\":true}")
            case "fact_read":
                return AIChatResponse(content: """
                [{"src":"B1","category":"enrollment","polarity":"confirmed","issuer":"北京银行","campaignName":"12月刷卡达标礼","summary":"已成功报名12月刷卡达标礼","quantity":null,"amount":null,"unit":null,"progressKind":null,"cutoffDate":null,"credentialCode":null,"expiresAt":null,"period":"2026-12","cardLast4":null}]
                """)
            case "offer_summary":
                return AIChatResponse(content: "<think>ok</think>- **官方**：满200返20 <script>alert(1)</script> [bad](javascript:alert(1))")
            default:
                return AIChatResponse(content: "{}")
            }
        }

        let orchestrator = PipelineOrchestrator(
            offerRepository: offerRepo,
            sourceRepository: sourceRepo,
            attachmentStore: attachStore,
            transport: mock
        )

        let mixedSource = try sourceRepo.captureSource(
            SourceRecord(
                id: "src-mixed",
                kind: .messages,
                streamKey: "messages",
                upstreamId: "guid-mixed",
                senderId: "95526",
                receivedAt: "2026-12-10T10:00:00Z",
                rawText: "【北京银行】您已成功报名12月刷卡达标礼。另周五中石化加油满200返20元。",
                blocks: [SourceBlock(id: "B1", author: "95526", text: "【北京银行】您已成功报名12月刷卡达标礼。另周五中石化加油满200返20元。")]
            )
        )

        let outcome = try await orchestrator.processSource(mixedSource, priority: .live)
        #expect(outcome.discoveredOfferIds.count == 1)
        #expect(outcome.factsApplied == 1)

        let part = try walletRepo.fetchParticipation(offerId: existingOffer.id, periodKey: "2026-12")
        #expect(part?.enrollmentState == .enrolled)

        let newOffer = try #require(try offerRepo.fetchOffer(id: outcome.discoveredOfferIds[0]))
        #expect(newOffer.fitPredicate?.clauses.first?.bank == "北京银行")

        // On-demand summary sanitizes raw HTML & javascript: scheme
        let summarized = try await orchestrator.generateOnDemandSummary(for: newOffer.id)
        let md = try #require(summarized.aiSummaryMarkdown)
        #expect(md.contains("满200返20"))
        #expect(!md.contains("<script>"))
        #expect(!md.contains("javascript:"))
    }

    // MARK: - 6. MessagesAdapter Dual-Cursor Synthetic chat.db & Delayed .icloud Attachment Retry

    @Test("MessagesAdapter pages live & backfill dual cursors, decodes typedstream & retries delayed attachments")
    func testMessagesAdapterSyntheticChatDB() async throws {
        let tmpRoot = FileManager.default.temporaryDirectory.appendingPathComponent("dealradar-chatdb-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpRoot) }

        let chatDBURL = tmpRoot.appendingPathComponent("chat.db")
        let delayedPosterURL = tmpRoot.appendingPathComponent("poster.png")

        // Create synthetic chat.db with 2 historical rows (one with delayed missing attachment)
        var rawDB: OpaquePointer?
        #expect(sqlite3_open(chatDBURL.path, &rawDB) == SQLITE_OK)
        let sql = """
        CREATE TABLE handle (ROWID INTEGER PRIMARY KEY, id TEXT);
        CREATE TABLE message (ROWID INTEGER PRIMARY KEY, guid TEXT, handle_id INTEGER, text TEXT, attributedBody BLOB, date INTEGER, is_from_me INTEGER);
        CREATE TABLE attachment (ROWID INTEGER PRIMARY KEY, filename TEXT, mime_type TEXT);
        CREATE TABLE message_attachment_join (message_id INTEGER, attachment_id INTEGER);
        INSERT INTO handle VALUES (1, '95555');
        INSERT INTO message VALUES (10, 'guid-old-1', 1, '【招商银行】历史活动满200返20', NULL, 787000000000000000, 0);
        INSERT INTO message VALUES (20, 'guid-old-2', 1, '【招商银行】含海报活动', NULL, 787100000000000000, 0);
        INSERT INTO attachment VALUES (1, '\(delayedPosterURL.path)', 'image/png');
        INSERT INTO message_attachment_join VALUES (20, 1);
        """
        #expect(sqlite3_exec(rawDB, sql, nil, nil, nil) == SQLITE_OK)
        sqlite3_close(rawDB)

        let db = try DatabaseContainer(inMemory: true)
        let sourceRepo = SourceRepository(container: db)
        let attachStore = try AttachmentStore(libraryRoot: tmpRoot)
        let adapter = MessagesAdapter(chatDBURL: chatDBURL, sourceRepository: sourceRepo, attachmentStore: attachStore)

        #expect(adapter.checkPermission() == .authorized)

        // Backfill captures both historical rows; row 20 flags attachmentRetryAttempts = 1 because poster.png isn't on disk yet
        let page1 = try await adapter.stepBackfill(pageSize: 10)
        #expect(page1.capturedSources.count == 2)
        #expect(page1.reachedEnd == true)
        #expect(try sourceRepo.listAttachmentRetrySources().count == 1)

        // Insert a brand-new live SMS row (ROWID 25) and materialize delayed poster.png
        #expect(sqlite3_open(chatDBURL.path, &rawDB) == SQLITE_OK)
        #expect(sqlite3_exec(rawDB, "INSERT INTO message VALUES (25, 'guid-live-3', 1, '【招商银行】新到实时活动', NULL, 787200000000000000, 0);", nil, nil, nil) == SQLITE_OK)
        sqlite3_close(rawDB)
        try Data("fake-png-bytes".utf8).write(to: delayedPosterURL)

        let livePage = try await adapter.pollLive(limit: 10)
        #expect(livePage.capturedSources.count == 1)
        #expect(livePage.capturedSources[0].upstreamId == "guid-live-3")

        // Deferred retry materializes delayed poster, bumps sources.revision to 2, and clears retry queue
        let recovered = try adapter.retryPendingAttachments()
        #expect(recovered == 1)
        #expect(try sourceRepo.listAttachmentRetrySources().isEmpty)

        // Typedstream extraction smoke test
        let sample = "你好世界"
        let utf8 = Array(sample.utf8)
        let blob = Data(Array("NSString".utf8) + [0x01, 0x2B, UInt8(utf8.count)] + utf8)
        #expect(MessagesAdapter.extractText(fromAttributedBody: blob) == sample)
    }

    // MARK: - 7. AirlineMileageRefreshService Mac-Only API Bridge

    @Test("AirlineMileageRefreshService writes API balance, expiry buckets & AirlineMetadata into WalletRepository")
    func testAirlineMileageRefreshBridge() async throws {
        let db = try DatabaseContainer(inMemory: true)
        let wallet = WalletRepository(container: db)

        let ent = EntitlementRecord(
            id: "air-csair",
            family: .pointsMilesAccount,
            issuer: "中国南方航空",
            title: "明珠俱乐部里程",
            valueDisplay: "0 里程"
        )
        _ = try wallet.grantEntitlements([ent])

        let expDate = try #require(CivilDate(year: 2027, month: 3, day: 31).date(hour: 12, minute: 0))
        let snapshot = ParsedMileageSnapshot(
            issuerName: "中国南方航空",
            programName: "明珠俱乐部",
            tierName: "明珠金卡",
            memberNumberMasked: "****8899",
            availableBalance: 52_000,
            qualifyingSegments: 12.5,
            qualifyingMiles: 41_200,
            expiringBatches: [ParsedMileageExpiryBatch(expireDate: expDate, milesAmount: 4_500, note: "2027-03 到期里程")]
        )
        let svc = AirlineMileageRefreshService(
            walletRepository: wallet,
            client: MockAirlineClient(outcome: .success(snapshot: snapshot, endpointCount: 2, elapsedMs: 180))
        )
        let cred = AirlineAuthSessionCredential(issuerName: "中国南方航空")
        _ = try await svc.refreshAccount(entitlementId: "air-csair", credential: cred)

        let updated = try #require(try wallet.fetchEntitlement(id: "air-csair"))
        #expect(BalanceCalculator.remainingBalance(from: updated.logs)?.minorUnits == 5_200_000) // 52,000 * 100
        #expect(updated.buckets.count == 1)
        #expect(updated.buckets[0].quantity.minorUnits == 450_000)
        #expect(updated.airlineMetadata.eliteTier == "明珠金卡")
        #expect(updated.airlineMetadata.qualifyingSegments?.minorUnits == 1250) // 12.5 segments!
        #expect(updated.airlineMetadata.sessionNeedsReauth == false)
    }

    // MARK: - 8. Native Apple Vision QR Decoding

    @Test("VisionPosterAnalyzer decodes a real square QR code PNG via VNDetectBarcodesRequest")
    func testVisionPosterAnalyzerRealQR() throws {
        let payload = "https://promo.bank-demo.invalid/enroll?act=202612"
        let cgImg = try #require(QRCodeRenderer.generateCGImage(from: payload, dimension: 240))
        let out = NSMutableData()
        let dest = try #require(CGImageDestinationCreateWithData(out as CFMutableData, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, cgImg, nil)
        #expect(CGImageDestinationFinalize(dest))

        let regions = try VisionPosterAnalyzer.detectSquareQRCodes(in: out as Data, assetHash: "sha-demo")
        #expect(regions.count == 1)
        #expect(regions[0].id == "QR1")
        #expect(regions[0].payload == payload)
        #expect(regions[0].bbox.count == 4)
    }

    // MARK: - 9. Live Local oMLX Smoke Check (Runs Automatically When oMLX Is Online)

    @Test("Live local oMLX Qwen3.5-4B-8bit health probe, Discover, FactGate & LinkSafety round-trip")
    func testLiveOMLXSmokeIfRunning() async throws {
        let client = OMLXClient(config: .defaultLocalOMLX)
        let health = await client.probeHealth()
        guard health.isReady else {
            // Skip cleanly on headless machines where local oMLX is not running
            return
        }

        let promoSrc = SourceRecord(
            kind: .messages,
            streamKey: "messages",
            receivedAt: "2026-12-15T10:00:00+08:00",
            rawText: "【北京银行】12月每周五在中石化加油满200元返20元，先在北银App报名，截至2026-12-31。",
            blocks: [SourceBlock(id: "B1", author: "95526", text: "【北京银行】12月每周五在中石化加油满200元返20元，先在北银App报名，截至2026-12-31。")]
        )
        let cards = try await DiscoverCodec.discover(source: promoSrc, transport: client)
        #expect(cards.count == 1)
        #expect(cards[0].deadline == "2026-12-31")

        let hasFactPromo = try await FactAndExtractCodec.runFactGate(source: promoSrc, transport: client)
        #expect(hasFactPromo == false)

        let unsafeOneTime = await LinkSafetyCodec.isSafeForOpenGraphPreview(
            url: "https://u.bank-demo.invalid/k8M2p",
            surroundingText: "【北银信用卡】此链接为一次性专属领券链接，打开一次即失效：https://u.bank-demo.invalid/k8M2p",
            sourceKind: .messages,
            sender: "95526",
            transport: client
        )
        #expect(unsafeOneTime == false)
    }
}
