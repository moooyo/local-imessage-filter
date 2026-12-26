import CoreGraphics
import DealRadarAI
import DealRadarCore
import DealRadarMacEngine
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers

private final class RecordingChatTransport: AIInferenceTransport, @unchecked Sendable {
    private let lock = NSLock()
    private let handler: @Sendable (AIChatRequest, Int) throws -> AIChatResponse
    private var recorded: [AIChatRequest] = []

    init(handler: @escaping @Sendable (AIChatRequest, Int) throws -> AIChatResponse) {
        self.handler = handler
    }

    var calls: [AIChatRequest] { lock.withLock { recorded } }

    func probeHealth() async -> OMLXHealthStatus {
        .ready(loadedModels: ["Qwen3.5-4B-8bit", "d3-flash-oQ4e"])
    }

    func send(_ request: AIChatRequest) async throws -> AIChatResponse {
        let idx = lock.withLock { () -> Int in
            let current = recorded.count
            recorded.append(request)
            return current
        }
        return try handler(request, idx)
    }
}

private final class RecordingDecisionTransport: AIDecisionTransport, @unchecked Sendable {
    private let lock = NSLock()
    private let handler: @Sendable (AIDecisionRequest, Int) throws -> AIDecisionResponse
    private var recorded: [AIDecisionRequest] = []

    init(handler: @escaping @Sendable (AIDecisionRequest, Int) throws -> AIDecisionResponse) {
        self.handler = handler
    }

    var calls: [AIDecisionRequest] { lock.withLock { recorded } }

    func decide(_ request: AIDecisionRequest) async throws -> AIDecisionResponse {
        let idx = lock.withLock { () -> Int in
            let current = recorded.count
            recorded.append(request)
            return current
        }
        return try handler(request, idx)
    }
}

@Suite("Decision API Hybrid Pipeline (d3-flash-oQ4e + Qwen3.5-4B)")
struct DecisionHybridPipelineTests {

    private func makeTestStack() throws -> (
        db: DatabaseContainer,
        offerRepo: OfferRepository,
        sourceRepo: SourceRepository,
        attachments: AttachmentStore,
        tempDir: URL
    ) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("dealradar-decision-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let db = try DatabaseContainer(inMemory: true)
        let offerRepo = OfferRepository(container: db)
        let sourceRepo = SourceRepository(container: db)
        let attachments = try AttachmentStore(libraryRoot: dir)
        return (db, offerRepo, sourceRepo, attachments, dir)
    }

    @Test("JointGate bypasses 4B Discover and FactGate completely on pure text noise")
    func testJointGateSkips4BOnPureNoise() async throws {
        let stack = try makeTestStack()
        defer { try? FileManager.default.removeItem(at: stack.tempDir) }

        let source = try stack.sourceRepo.captureSource(
            SourceRecord(
                id: "src-noise-1",
                kind: .messages,
                streamKey: "messages",
                upstreamId: "noise-promo-1",
                senderId: "95500",
                rawText: "【某餐厅】周末新品上市，欢迎到店品尝招牌菜，回T退订。",
                blocks: [SourceBlock(id: "B1", author: "95500", text: "【某餐厅】周末新品上市，欢迎到店品尝招牌菜，回T退订。")]
            )
        )

        let chat = RecordingChatTransport { _, _ in
            Issue.record("4B Chat transport must not be called for gated-out pure noise")
            return AIChatResponse(content: "[]")
        }
        let decision = RecordingDecisionTransport { req, _ in
            #expect(req.questions.map(\.name) == ["hasOffer", "hasFact", "isSpam", "isGimmick"])
            return AIDecisionResponse(answers: [
                "hasOffer": .predicate(name: "hasOffer", probability: 0.01),
                "hasFact": .predicate(name: "hasFact", probability: 0.02),
            ])
        }

        let orchestrator = PipelineOrchestrator(
            offerRepository: stack.offerRepo,
            sourceRepository: stack.sourceRepo,
            attachmentStore: stack.attachments,
            transport: chat,
            decisionTransport: decision
        )
        let outcome = try await orchestrator.processSource(source)

        #expect(decision.calls.count == 1)
        #expect(chat.calls.isEmpty)
        #expect(outcome.discoveredOfferIds.isEmpty)
        #expect(outcome.factsApplied == 0)
        #expect(outcome.pendingFactsQueued == 0)

        let pending = try stack.sourceRepo.fetchPendingSources()
        #expect(!pending.contains { $0.id == source.id })
    }

    @Test("JointGate refusal fails open so high-recall messages still reach 4B extraction")
    func testJointGateRefusalFailsOpen() async throws {
        let source = SourceRecord(
            kind: .messages,
            streamKey: "messages",
            rawText: "【北银信用卡】您已报名活动",
            blocks: [SourceBlock(id: "B1", author: "95500", text: "【北银信用卡】您已报名活动")]
        )
        let decision = RecordingDecisionTransport { _, _ in
            AIDecisionResponse(answers: [
                "hasOffer": .refusal(name: "hasOffer"),
                "hasFact": .refusal(name: "hasFact"),
            ])
        }
        let gate = try await JointGateCodec.evaluate(source: source, decisionTransport: decision)
        #expect(gate.hasOffer == true)
        #expect(gate.hasFact == true)
        #expect(gate.offerProbability == 1.0)
        #expect(gate.factProbability == 1.0)
    }

    @Test("JointGate suppresses high-confidence spam or gimmick (>=0.85) on offers while protecting personal facts")
    func testJointGateSpamAndGimmickSuppression() async throws {
        let source = SourceRecord(
            kind: .messages,
            streamKey: "messages",
            receivedAt: "2026-12-18T10:00:00+08:00",
            rawText: "您已达标，另可参与1分购盲盒抽至高8888元红包",
            blocks: [SourceBlock(id: "B1", author: "95555", text: "您已达标，另可参与1分购盲盒抽至高8888元红包")]
        )

        // 1. Extreme gimmick (>= 0.85) blocks hasOffer, preserves hasFact!
        let gimmickDecision = RecordingDecisionTransport { _, _ in
            AIDecisionResponse(answers: [
                "hasOffer": .predicate(name: "hasOffer", probability: 0.92),
                "hasFact": .predicate(name: "hasFact", probability: 0.91),
                "isSpam": .predicate(name: "isSpam", probability: 0.05),
                "isGimmick": .predicate(name: "isGimmick", probability: 0.95),
            ])
        }
        let g1 = try await JointGateCodec.evaluate(source: source, decisionTransport: gimmickDecision)
        #expect(g1.isGimmick == true)
        #expect(g1.hasOffer == false)
        #expect(g1.hasFact == true)

        // 2. Moderate gimmick (0.72 < 0.85 threshold) keeps hasOffer intact!
        let moderateDecision = RecordingDecisionTransport { _, _ in
            AIDecisionResponse(answers: [
                "hasOffer": .predicate(name: "hasOffer", probability: 0.88),
                "hasFact": .predicate(name: "hasFact", probability: 0.05),
                "isSpam": .predicate(name: "isSpam", probability: 0.10),
                "isGimmick": .predicate(name: "isGimmick", probability: 0.72),
            ])
        }
        let g2 = try await JointGateCodec.evaluate(source: source, decisionTransport: moderateDecision)
        #expect(g2.isGimmick == false)
        #expect(g2.hasOffer == true)

        // 3. High-confidence spam (>= 0.85) blocks hasOffer, preserves hasFact!
        let spamDecision = RecordingDecisionTransport { _, _ in
            AIDecisionResponse(answers: [
                "hasOffer": .predicate(name: "hasOffer", probability: 0.80),
                "hasFact": .predicate(name: "hasFact", probability: 0.85),
                "isSpam": .predicate(name: "isSpam", probability: 0.93),
                "isGimmick": .predicate(name: "isGimmick", probability: 0.10),
            ])
        }
        let g3 = try await JointGateCodec.evaluate(source: source, decisionTransport: spamDecision)
        #expect(g3.isSpam == true)
        #expect(g3.hasOffer == false)
        #expect(g3.hasFact == true)
    }

    @Test("JointGate never skips Discover when a source carries a poster attachment")
    func testJointGatePreservesPosterDiscovery() async throws {
        let stack = try makeTestStack()
        defer { try? FileManager.default.removeItem(at: stack.tempDir) }

        // Minimal 1x1 PNG header bytes stored as poster attachment
        let tinyPNG = Data([
            0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
            0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
            0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
            0x08, 0x02, 0x00, 0x00, 0x00, 0x90, 0x77, 0x53,
            0xDE, 0x00, 0x00, 0x00, 0x0C, 0x49, 0x44, 0x41,
            0x54, 0x08, 0xD7, 0x63, 0xF8, 0xCF, 0xC0, 0x00,
            0x00, 0x03, 0x01, 0x01, 0x00, 0x18, 0xDD, 0x8D,
            0xB0, 0x00, 0x00, 0x00, 0x00, 0x49, 0x45, 0x4E,
            0x44, 0xAE, 0x42, 0x60, 0x82,
        ])
        let ref = try stack.attachments.store(data: tinyPNG, ext: "png", role: .poster, sourceId: "src-poster-1")
        let source = try stack.sourceRepo.captureSource(
            SourceRecord(
                id: "src-poster-1",
                kind: .messages,
                streamKey: "messages",
                upstreamId: "poster-msg-1",
                senderId: "95500",
                rawText: "活动详情见附图",
                blocks: [SourceBlock(id: "B1", author: "95500", text: "活动详情见附图")],
                assetHashes: [ref.filename]
            )
        )

        let decision = RecordingDecisionTransport { _, _ in
            AIDecisionResponse(answers: [
                "hasOffer": .predicate(name: "hasOffer", probability: 0.05),
                "hasFact": .predicate(name: "hasFact", probability: 0.02),
            ])
        }
        let chat = RecordingChatTransport { req, _ in
            if req.schemaName == "discover_offers" {
                return AIChatResponse(
                    content: """
                    [{"issuer":"北京银行","title":"周五加油返20元","benefit":"满200返20元","category":"direct_discount","audience":"all","cadence":"每周五","deadline":"2026-12-31","path":"北银App报名"}]
                    """
                )
            }
            if req.schemaName == "fit_predicate" {
                return AIChatResponse(
                    content: """
                    {"clauses":[{"bank":"北京银行","cardType":null,"network":null,"minTier":null,"specificProduct":null,"region":null,"audience":null}],"exclusions":[],"hasUnmodeledCondition":false}
                    """
                )
            }
            Issue.record("Unexpected chat request: \(req.schemaName)")
            return AIChatResponse(content: "[]")
        }

        let orchestrator = PipelineOrchestrator(
            offerRepository: stack.offerRepo,
            sourceRepository: stack.sourceRepo,
            attachmentStore: stack.attachments,
            transport: chat,
            decisionTransport: decision
        )
        let outcome = try await orchestrator.processSource(source)

        #expect(outcome.discoveredOfferIds.count == 1)
        #expect(chat.calls.contains { $0.schemaName == "discover_offers" })
        // FactGate was still reused from JointGate (`hasFact == false`), so no chat fact_gate call occurred
        #expect(!chat.calls.contains { $0.schemaName == "fact_gate" })
    }

    @Test("MatchCodec enforces calibrated probability gate (>= 0.50) and falls back cleanly without decision transport")
    func testMatchCodecProbabilityGateAndFallback() async throws {
        let candidates = [
            MatchCandidate(id: "offer-1", summary: "北银信用卡 2026年12月线上消费达标礼：2张25元立减金"),
            MatchCandidate(id: "offer-2", summary: "北银信用卡 2026年12月邀请好友迎新礼：2张25元立减金"),
        ]
        let unusedChat = RecordingChatTransport { _, _ in
            AIChatResponse(content: #"{"match":"B"}"#)
        }

        // 1. Ambiguous low-probability choice (0.42 < 0.50) must abstain -> nil
        let lowConfDecision = RecordingDecisionTransport { _, _ in
            AIDecisionResponse(answers: [
                "match": .choice(
                    name: "match",
                    choice: "A",
                    confidence: 0.42,
                    probabilities: ["A": 0.42, "B": 0.31, "NONE": 0.27]
                ),
            ])
        }
        let abstained = try await MatchCodec.match(
            targetKind: "personal_fact",
            sourceKind: .messages,
            receivedAt: "2027-01-05T09:15:00+08:00",
            targetText: "您获赠的2张25元微信立减金已发放",
            candidates: candidates,
            transport: unusedChat,
            decisionTransport: lowConfDecision
        )
        #expect(abstained == nil)
        #expect(unusedChat.calls.isEmpty)

        // 2. High-probability choice (0.91 >= 0.65) selects candidate
        let highConfDecision = RecordingDecisionTransport { _, _ in
            AIDecisionResponse(answers: [
                "match": .choice(
                    name: "match",
                    choice: "B",
                    confidence: 0.91,
                    probabilities: ["A": 0.05, "B": 0.91, "NONE": 0.04]
                ),
            ])
        }
        let matched = try await MatchCodec.match(
            targetKind: "personal_fact",
            sourceKind: .messages,
            receivedAt: "2027-01-05T09:15:00+08:00",
            targetText: "邀请好友迎新礼2张25元微信立减金已发放",
            candidates: candidates,
            transport: unusedChat,
            decisionTransport: highConfDecision
        )
        #expect(matched == "offer-2")
        #expect(unusedChat.calls.isEmpty)

        // 3. Remote backfill fallback (`decisionTransport == nil`) uses Chat JSON enum
        let fallback = try await MatchCodec.match(
            targetKind: "personal_fact",
            sourceKind: .messages,
            receivedAt: "2027-01-05T09:15:00+08:00",
            targetText: "邀请好友迎新礼2张25元微信立减金已发放",
            candidates: candidates,
            transport: unusedChat,
            decisionTransport: nil
        )
        #expect(fallback == "offer-2")
        #expect(unusedChat.calls.count == 1)
    }

    @Test("LinkSafetyCodec uses Decision API predicate and fails closed on refusal or error")
    func testLinkSafetyDecisionFailClosed() async {
        let unusedChat = RecordingChatTransport { _, _ in
            Issue.record("Chat fallback must not run when decision transport is configured")
            return AIChatResponse(content: #"{"isOneTimeOrPersonal":false}"#)
        }

        let safeDecision = RecordingDecisionTransport { _, _ in
            AIDecisionResponse(answers: ["isOneTimeOrPersonal": .predicate(name: "isOneTimeOrPersonal", probability: 0.08)])
        }
        let unsafeDecision = RecordingDecisionTransport { _, _ in
            AIDecisionResponse(answers: ["isOneTimeOrPersonal": .predicate(name: "isOneTimeOrPersonal", probability: 0.87)])
        }
        let refusalDecision = RecordingDecisionTransport { _, _ in
            AIDecisionResponse(answers: ["isOneTimeOrPersonal": .refusal(name: "isOneTimeOrPersonal")])
        }
        let failingDecision = RecordingDecisionTransport { _, _ in
            throw OMLXClientError.networkError("offline")
        }

        let isSafe = await LinkSafetyCodec.isSafeForOpenGraphPreview(
            url: "https://promo.bank-demo.invalid/rules",
            surroundingText: "活动细则详见官网",
            sourceKind: .messages,
            sender: "95500",
            transport: unusedChat,
            decisionTransport: safeDecision
        )
        let isUnsafe = await LinkSafetyCodec.isSafeForOpenGraphPreview(
            url: "https://u.bank-demo.invalid/k8M2p",
            surroundingText: "一次性专属链接打开失效",
            sourceKind: .messages,
            sender: "95500",
            transport: unusedChat,
            decisionTransport: unsafeDecision
        )
        let onRefusal = await LinkSafetyCodec.isSafeForOpenGraphPreview(
            url: "https://promo.bank-demo.invalid/rules",
            surroundingText: "活动细则详见官网",
            sourceKind: .messages,
            sender: "95500",
            transport: unusedChat,
            decisionTransport: refusalDecision
        )
        let onError = await LinkSafetyCodec.isSafeForOpenGraphPreview(
            url: "https://promo.bank-demo.invalid/rules",
            surroundingText: "活动细则详见官网",
            sourceKind: .messages,
            sender: "95500",
            transport: unusedChat,
            decisionTransport: failingDecision
        )

        #expect(isSafe == true)
        #expect(isUnsafe == false)
        #expect(onRefusal == false)
        #expect(onError == false)
        #expect(unusedChat.calls.isEmpty)
    }

    @Test("AIEndpointConfig defaults to local hybrid models and guards remote endpoints without decisionModel")
    func testEndpointConfigHybridDefaults() async {
        let local = AIEndpointConfig.defaultLocalOMLX
        #expect(local.model == "Qwen3.5-4B-8bit")
        #expect(local.decisionModel == "d3-flash-oQ4e")

        let remote = AIEndpointConfig(
            baseURL: URL(string: "https://api.example.invalid/v1")!,
            model: "fast-remote-model",
            decisionModel: nil,
            apiKey: "test-key",
            concurrency: 8
        )
        let client = OMLXClient(config: remote)
        do {
            _ = try await client.decide(
                AIDecisionRequest(
                    input: "test",
                    questions: [.predicate(name: "q", instructions: "test")]
                )
            )
            Issue.record("Expected decisionModelUnconfigured error")
        } catch let err as OMLXClientError {
            #expect(err == .decisionModelUnconfigured)
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    @Test("Live local oMLX d3-flash-oQ4e Decision API round-trip (JointGate, Match & LinkSafety)")
    func testLiveOMLXDecisionRoundTripIfRunning() async throws {
        let client = OMLXClient(config: .defaultLocalOMLX)
        let health = await client.probeHealth()
        guard health.isReady else { return }

        // 1. JointGate on pure OTP noise -> both false
        let noiseSrc = SourceRecord(
            kind: .messages,
            streamKey: "messages",
            receivedAt: "2026-12-15T10:00:00+08:00",
            rawText: "【北银信用卡】您的短信验证码为000012，5分钟内有效，请勿向他人泄露。",
            blocks: [SourceBlock(id: "B1", author: "95500", text: "【北银信用卡】您的短信验证码为000012，5分钟内有效，请勿向他人泄露。")]
        )
        let noiseGate = try await JointGateCodec.evaluate(source: noiseSrc, decisionTransport: client)
        #expect(noiseGate.hasOffer == false)
        #expect(noiseGate.hasFact == false)

        // 2. JointGate on mixed receipt + promo -> both true
        let mixedSrc = SourceRecord(
            kind: .messages,
            streamKey: "messages",
            receivedAt: "2026-12-10T10:15:00+08:00",
            rawText: "【北银信用卡】您已成功报名“12月消费达标礼”活动。另每周五中石化加油满200元返5%刷卡金（月上限60元）。",
            blocks: [
                SourceBlock(id: "B1", author: "95500", text: "【北银信用卡】您已成功报名“12月消费达标礼”活动。"),
                SourceBlock(id: "B2", author: "95500", text: "另每周五中石化加油满200元返5%刷卡金（月上限60元）。"),
            ]
        )
        let mixedGate = try await JointGateCodec.evaluate(source: mixedSrc, decisionTransport: client)
        #expect(mixedGate.hasOffer == true)
        #expect(mixedGate.hasFact == true)

        // 3. Match with calibrated probability gate: exact delayed Dec payout binds to C2, ambiguous pair abstains
        let exactMatch = try await MatchCodec.match(
            targetKind: "personal_fact",
            sourceKind: .messages,
            receivedAt: "2027-01-08T10:12:00+08:00",
            targetText: "【北银信用卡】恭喜您在“12月消费达标礼”中达成满5000元目标，2张25元微信立减金已发放。",
            candidates: [
                MatchCandidate(id: "C1", summary: "北银信用卡 2027年1月消费达标礼（2027-01-01 至 2027-01-31）：累计消费满5000元赠2张25元立减金。"),
                MatchCandidate(id: "C2", summary: "北银信用卡 2026年12月消费达标礼（2026-12-01 至 2026-12-31）：累计消费满5000元赠2张25元立减金，已报名待结算。"),
            ],
            transport: client,
            decisionTransport: client
        )
        #expect(exactMatch == "C2")

        let ambiguousMatch = try await MatchCodec.match(
            targetKind: "personal_fact",
            sourceKind: .messages,
            receivedAt: "2027-01-05T09:15:00+08:00",
            targetText: "【北银信用卡】您获赠的2张25元微信立减金已发放至您的卡包，请于2027年1月31日前使用。",
            candidates: [
                MatchCandidate(id: "C1", summary: "北银信用卡 2026年12月线上消费达标礼（已达标待发奖）：奖励2张25元微信立减金。"),
                MatchCandidate(id: "C2", summary: "北银信用卡 2026年12月邀请好友迎新礼（已达标待发奖）：奖励2张25元微信立减金。"),
            ],
            transport: client,
            decisionTransport: client
        )
        #expect(ambiguousMatch == nil)

        // 4. LinkSafety via Decision API
        let unsafeLink = await LinkSafetyCodec.isSafeForOpenGraphPreview(
            url: "https://u.bank-demo.invalid/k8M2p",
            surroundingText: "【北银信用卡】此链接为一次性专属链接，打开一次即失效：https://u.bank-demo.invalid/k8M2p",
            sourceKind: .messages,
            sender: "95500",
            transport: client,
            decisionTransport: client
        )
        let safeLink = await LinkSafetyCodec.isSafeForOpenGraphPreview(
            url: "https://promo.bank-demo.invalid/2026/fuel-rules",
            surroundingText: "【北银信用卡】12月每周五中石化加油满200返20元，活动细则及适用门店名单详见官网：https://promo.bank-demo.invalid/2026/fuel-rules",
            sourceKind: .messages,
            sender: "95500",
            transport: client,
            decisionTransport: client
        )
        #expect(unsafeLink == false)
        #expect(safeLink == true)
    }

    @Test("FactAndExtractCodec snaps CJK/ASCII spacing drift in evidenceQuote back to exact source slice without accepting rewrites")
    func testSnapEvidenceQuotePreservesVerbatimFidelity() {
        let block = "【北银信用卡】您尾号0000卡片已成功报名“12月消费达标礼”活动，满200元返5%。"
        let spaced = "您尾号 0000 卡片已成功报名“12 月消费达标礼”活动，满 200 元返 5%"
        let snapped = FactAndExtractCodec.snapEvidenceQuote(spaced, in: block)
        #expect(snapped == "您尾号0000卡片已成功报名“12月消费达标礼”活动，满200元返5%")
        #expect(block.contains(snapped ?? ""))

        // Rewritten or fabricated text must never be snapped
        let fabricated = "您已报名12月消费达标礼满200返50"
        let unchanged = FactAndExtractCodec.snapEvidenceQuote(fabricated, in: block)
        #expect(unchanged == fabricated)
        #expect(!block.contains(unchanged ?? ""))
    }

    @Test("PipelineOrchestrator resolves OMLXClient decisionModel dynamically when switching to a remote backfill endpoint")
    func testDynamicRemoteBackfillConfigSkipsDecisionAPI() async throws {
        final class DynamicConfigStubURLProtocol: URLProtocol, @unchecked Sendable {
            nonisolated(unsafe) static var requestedPaths: [String] = []
            static let lock = NSLock()

            override class func canInit(with request: URLRequest) -> Bool { true }
            override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

            override func startLoading() {
                let path = request.url?.path ?? ""
                Self.lock.withLock { Self.requestedPaths.append(path) }
                let json: String
                if path.hasSuffix("/chat/completions") {
                    let bodyData: Data = {
                        if let b = request.httpBody { return b }
                        guard let stream = request.httpBodyStream else { return Data() }
                        stream.open()
                        defer { stream.close() }
                        var out = Data()
                        var buf = [UInt8](repeating: 0, count: 4096)
                        while stream.hasBytesAvailable {
                            let n = stream.read(&buf, maxLength: buf.count)
                            if n <= 0 { break }
                            out.append(buf, count: n)
                        }
                        return out
                    }()
                    let bodyStr = String(data: bodyData, encoding: .utf8) ?? ""
                    let content = bodyStr.contains("fact_gate") ? #"{"hasFact":false}"# : "[]"
                    json = """
                    {"choices":[{"message":{"content":\(CoreJSON.encode(content))},"finish_reason":"stop"}],"usage":{"prompt_tokens":10,"completion_tokens":5}}
                    """
                } else {
                    json = #"{"error":"decisions should not be called when decisionModel is nil"}"#
                }
                let statusCode = path.hasSuffix("/chat/completions") ? 200 : 500
                let resp = HTTPURLResponse(url: request.url!, statusCode: statusCode, httpVersion: nil, headerFields: nil)!
                client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: Data(json.utf8))
                client?.urlProtocolDidFinishLoading(self)
            }

            override func stopLoading() {}
        }

        DynamicConfigStubURLProtocol.lock.withLock { DynamicConfigStubURLProtocol.requestedPaths = [] }
        let sessionConfig = URLSessionConfiguration.ephemeral
        sessionConfig.protocolClasses = [DynamicConfigStubURLProtocol.self]
        let session = URLSession(configuration: sessionConfig)

        // Start with local hybrid oMLX config (`decisionModel != nil`)
        let client = OMLXClient(
            config: AIEndpointConfig(
                baseURL: URL(string: "http://127.0.0.1:8000/v1")!,
                model: "Qwen3.5-4B-8bit",
                decisionModel: "d3-flash-oQ4e"
            ),
            session: session,
            maxRetries: 0
        )

        let stack = try makeTestStack()
        defer { try? FileManager.default.removeItem(at: stack.tempDir) }
        let orchestrator = PipelineOrchestrator(
            offerRepository: stack.offerRepo,
            sourceRepository: stack.sourceRepo,
            attachmentStore: stack.attachments,
            transport: client
        )

        // Dynamically switch to a remote OpenAI-compatible backfill API without `/v1/decisions`
        client.config = AIEndpointConfig(
            baseURL: URL(string: "https://remote-backfill.invalid/v1")!,
            model: "fast-remote-model",
            decisionModel: nil,
            apiKey: "test-key"
        )

        let src = try stack.sourceRepo.captureSource(SourceRecord(
            id: "src-dynamic-backfill",
            kind: .messages,
            streamKey: "messages:chat",
            upstreamId: "dyn-1",
            receivedAt: "2026-12-17T10:00:00Z",
            rawText: "【某门店】新品到店欢迎品鉴，详询门店前台。"
        ))

        let outcome = try await orchestrator.processSource(src, priority: .live)
        #expect(outcome.discoveredOfferIds.isEmpty)
        #expect(outcome.factsApplied == 0)

        let paths = DynamicConfigStubURLProtocol.lock.withLock { DynamicConfigStubURLProtocol.requestedPaths }
        #expect(!paths.isEmpty)
        #expect(paths.allSatisfy { $0.hasSuffix("/chat/completions") })
        #expect(!paths.contains { $0.hasSuffix("/decisions") })
    }

    @Test("WeChat group prunes JointGate predicates and skips LinkSafety when Discover yields zero offers")
    func testWxGroupJointGatePruningAndZeroOfferLinkPreviewSkip() async throws {
        let stack = try makeTestStack()
        defer { try? FileManager.default.removeItem(at: stack.tempDir) }

        // 1. Pure-text wx_group omits `hasFact`, and when Discover returns [], LinkSafety is skipped completely.
        let textGroupSrc = try stack.sourceRepo.captureSource(SourceRecord(
            id: "wx-group-text-link",
            kind: .wxGroup,
            streamKey: "wxdb:g1",
            receivedAt: "2026-12-19T08:00:00Z",
            rawText: "招行活动链接 https://promo.cmbchina.example/campaign 看看还有没有名额",
            blocks: [SourceBlock(id: "B1", author: "member1", text: "招行活动链接 https://promo.cmbchina.example/campaign 看看还有没有名额")]
        ))

        let decision1 = RecordingDecisionTransport { req, _ in
            #expect(req.questions.map(\.name) == ["hasOffer", "isSpam", "isGimmick"])
            return AIDecisionResponse(answers: [
                "hasOffer": .predicate(name: "hasOffer", probability: 0.90),
                "isSpam": .predicate(name: "isSpam", probability: 0.05),
                "isGimmick": .predicate(name: "isGimmick", probability: 0.05),
            ])
        }
        let chat1 = RecordingChatTransport { req, _ in
            if req.schemaName == "discover_offers" {
                return AIChatResponse(content: "[]")
            }
            Issue.record("Unexpected chat call after zero-card Discover: \(req.schemaName)")
            return AIChatResponse(content: "{}")
        }
        let orchestrator1 = PipelineOrchestrator(
            offerRepository: stack.offerRepo,
            sourceRepository: stack.sourceRepo,
            attachmentStore: stack.attachments,
            transport: chat1,
            decisionTransport: decision1
        )
        let out1 = try await orchestrator1.processSource(textGroupSrc)
        #expect(out1.discoveredOfferIds.isEmpty)
        #expect(decision1.calls.count == 1)

        // 2. wx_group with a readable poster skips JointGate completely (0 decision calls).
        let cs = CGColorSpaceCreateDeviceRGB()
        let ctx = try #require(CGContext(
            data: nil, width: 300, height: 300, bitsPerComponent: 8, bytesPerRow: 0,
            space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        let cgImg = try #require(ctx.makeImage())
        let pngBuf = NSMutableData()
        let pngDest = try #require(CGImageDestinationCreateWithData(pngBuf as CFMutableData, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(pngDest, cgImg, nil)
        #expect(CGImageDestinationFinalize(pngDest))
        let readablePNG = pngBuf as Data
        let posterRef = try stack.attachments.store(data: readablePNG, ext: "png", role: .poster, sourceId: "wx-group-poster")
        let posterGroupSrc = try stack.sourceRepo.captureSource(SourceRecord(
            id: "wx-group-poster",
            kind: .wxGroup,
            streamKey: "wxdb:g1",
            receivedAt: "2026-12-19T08:05:00Z",
            rawText: "OCR 文本：招行周五满100减20",
            blocks: [SourceBlock(id: "B1", author: "member2", text: "OCR 文本：招行周五满100减20")],
            assetHashes: [posterRef.filename]
        ))
        let decision2 = RecordingDecisionTransport { req, _ in
            Issue.record("JointGate must be skipped for wx_group with readable poster: \(req.questions.map(\.name))")
            return AIDecisionResponse(answers: [:])
        }
        let chat2 = RecordingChatTransport { req, _ in
            if req.schemaName == "discover_offers" {
                return AIChatResponse(content: "[]")
            }
            return AIChatResponse(content: "{}")
        }
        let orchestrator2 = PipelineOrchestrator(
            offerRepository: stack.offerRepo,
            sourceRepository: stack.sourceRepo,
            attachmentStore: stack.attachments,
            transport: chat2,
            decisionTransport: decision2
        )
        _ = try await orchestrator2.processSource(posterGroupSrc)
        #expect(decision2.calls.isEmpty)
    }

    @Test("SourceRepository.listConsumedSources pages derived outcomes accurately with limit")
    func testConsumedSourcesPagedOutcomeFiltering() throws {
        let stack = try makeTestStack()
        defer { try? FileManager.default.removeItem(at: stack.tempDir) }

        for i in 1...6 {
            let src = try stack.sourceRepo.captureSource(SourceRecord(
                id: "s-page-\(i)",
                kind: .messages,
                streamKey: "messages:default",
                receivedAt: String(format: "2026-12-19T08:%02d:00Z", i),
                discoverStatus: .done,
                factStatus: .done,
                rawText: "msg \(i)"
            ))
            if i % 2 == 0 {
                _ = try stack.offerRepo.insertOffer(OfferRecord(
                    id: "offer-page-\(i)",
                    issuer: "招商银行",
                    title: "活动 \(i)",
                    benefit: "满100减20",
                    category: .directDiscount,
                    sourceIds: [src.id],
                    publishedAt: src.receivedAt
                ))
            }
        }

        let ingestedLimited = try stack.sourceRepo.fetchConsumedSources(channel: .sms, outcome: .ingested, limit: 2)
        #expect(ingestedLimited.map(\.source.id) == ["s-page-6", "s-page-4"])

        let filteredLimited = try stack.sourceRepo.fetchConsumedSources(channel: .sms, outcome: .filteredOut, limit: 2)
        #expect(filteredLimited.map(\.source.id) == ["s-page-5", "s-page-3"])
    }
}
