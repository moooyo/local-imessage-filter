import CoreGraphics
import DealRadarAI
import DealRadarCore
import DealRadarMacEngine
import Foundation
import ImageIO
import os
import Testing
import UniformTypeIdentifiers

@Suite("Trivial WeChat Group Noise Filter")
struct TrivialGroupNoiseFilterTests {
    private final class CountingTransport: AIInferenceTransport, AIDecisionTransport, @unchecked Sendable {
        let calls = OSAllocatedUnfairLock(initialState: 0)
        func probeHealth() async -> OMLXHealthStatus { .ready(loadedModels: ["test"]) }
        func send(_ request: AIChatRequest) async throws -> AIChatResponse {
            calls.withLock { $0 += 1 }
            return AIChatResponse(content: #"{"offers":[]}"#, finishReason: "stop")
        }
        func decide(_ request: AIDecisionRequest) async throws -> AIDecisionResponse {
            calls.withLock { $0 += 1 }
            return AIDecisionResponse(answers: [
                "hasOffer": .predicate(name: "hasOffer", probability: 0.01),
                "hasFact": .predicate(name: "hasFact", probability: 0.01),
            ])
        }
    }

    private func makeSource(
        kind: SourceKind = .wxGroup,
        text: String,
        assets: [String] = []
    ) -> SourceRecord {
        SourceRecord(
            id: UUID().uuidString,
            kind: kind,
            streamKey: kind == .wxGroup ? "wxdb:room:grp1" : "messages:default",
            upstreamId: UUID().uuidString,
            receivedAt: "2026-12-18T00:00:00Z",
            rawText: text,
            blocks: text.isEmpty ? [] : [SourceBlock(id: "B1", author: "群友", quoted: false, text: text)],
            assetHashes: assets
        )
    }

    @Test("skips pure placeholders, emojis, and <=15-char signal-free WeChat group chit-chat")
    func skipsPureNoiseInWeChatGroup() {
        #expect(TrivialGroupNoiseFilter.shouldSkip(makeSource(text: "[表情]")) == true)
        #expect(TrivialGroupNoiseFilter.shouldSkip(makeSource(text: "[动画表情][微笑]😂😂")) == true)
        #expect(TrivialGroupNoiseFilter.shouldSkip(makeSource(text: "哈哈哈哈太真实了")) == true)
        #expect(TrivialGroupNoiseFilter.shouldSkip(makeSource(text: "收到谢谢大佬")) == true)
        #expect(TrivialGroupNoiseFilter.shouldSkip(makeSource(text: "")) == true)
        #expect(TrivialGroupNoiseFilter.shouldSkip(makeSource(text: "张三 拍了拍 李四 的肩膀")) == true)
        #expect(TrivialGroupNoiseFilter.shouldSkip(makeSource(text: "今天微信摇优惠摇到一个20元立减金")) == true)
        #expect(TrivialGroupNoiseFilter.shouldSkip(makeSource(text: "拼多多助力一下，帮我点一下砍一刀")) == true)
        #expect(TrivialGroupNoiseFilter.shouldSkip(makeSource(text: "低价出一个闲鱼电影票代拍")) == true)
        #expect(TrivialGroupNoiseFilter.shouldSkip(makeSource(text: "https://github.com/example/repo")) == true)
    }

    @Test("never skips messages with posters, digits, URLs, deal signals, longer text, or non-group channels")
    func preservesAllPotentialOfferOrFeedbackSignals() {
        // Poster attachment always kept even if text is empty or emoji.
        #expect(TrivialGroupNoiseFilter.shouldSkip(makeSource(text: "[表情]", assets: ["abc.png"])) == false)
        // Digits, URLs, bank/deal/feedback signals always kept even when ultra-short.
        #expect(TrivialGroupNoiseFilter.shouldSkip(makeSource(text: "满100减20")) == false)
        #expect(TrivialGroupNoiseFilter.shouldSkip(makeSource(text: "招行到账了")) == false)
        #expect(TrivialGroupNoiseFilter.shouldSkip(makeSource(text: "这个活动已黄")) == false)
        #expect(TrivialGroupNoiseFilter.shouldSkip(makeSource(text: "https://a.cn")) == false)
        // Longer chat (>15 chars) always goes to AI decision gate.
        #expect(TrivialGroupNoiseFilter.shouldSkip(makeSource(text: "大家觉得今天下午的咖啡厅排队的人多不多呀")) == false)
        // SMS and official accounts are never pre-skipped by wx_group rule.
        #expect(TrivialGroupNoiseFilter.shouldSkip(makeSource(kind: .messages, text: "已退订")) == false)
        #expect(TrivialGroupNoiseFilter.shouldSkip(makeSource(kind: .wxOfficial, text: "[表情]")) == false)
    }

    @Test("skips routine bank transaction, bill, limit, refund, and paid installment SMS while preserving reward signals")
    func skipsRoutineBankSMSOnlyWithoutBenefitSignals() {
        #expect(TrivialGroupNoiseFilter.shouldSkipRoutineBankSMS(makeSource(
            kind: .messages,
            text: "【广发银行】您尾号7641广发卡23日11:39消费人民币13.60元。快速查账"
        )) == true)
        #expect(TrivialGroupNoiseFilter.shouldSkipRoutineBankSMS(makeSource(
            kind: .messages,
            text: "【中国农业银行】截至2月1日，您尾号5312信用卡1月人民币账单剩余应还款1008.29元"
        )) == true)
        #expect(TrivialGroupNoiseFilter.shouldSkipRoutineBankSMS(makeSource(
            kind: .messages,
            text: "【招商银行】您个人信用卡账户临额调整成功，额度临时变更为165000元"
        )) == true)
        #expect(TrivialGroupNoiseFilter.shouldSkipRoutineBankSMS(makeSource(
            kind: .messages,
            text: "【招商银行】您本月办理分期还款可享限时2.5折优惠！"
        )) == true)
        #expect(TrivialGroupNoiseFilter.shouldSkipRoutineBankSMS(makeSource(
            kind: .messages,
            text: "【南航】您的本月里程账单已出炉，戳 https://m.csair.com"
        )) == true)

        // Never skip if any reward, milestone, voucher, or benefit keyword appears.
        #expect(TrivialGroupNoiseFilter.shouldSkipRoutineBankSMS(makeSource(
            kind: .messages,
            text: "【广发银行】您尾号7641消费人民币100元，已在数字生活礼遇活动中达标并获赠20元立减金"
        )) == false)
        #expect(TrivialGroupNoiseFilter.shouldSkipRoutineBankSMS(makeSource(
            kind: .messages,
            text: "【招商银行】2月28日前查分期还款资格，抽免息券！"
        )) == false)
        // Non-SMS channels never hit the SMS filter.
        #expect(TrivialGroupNoiseFilter.shouldSkipRoutineBankSMS(makeSource(
            kind: .wxGroup,
            text: "【广发银行】消费人民币13.60元"
        )) == false)
    }

    @Test("PipelineOrchestrator marks trivial wx_group noise done with zero AI calls")
    func orchestratorBypassesAIForTrivialNoise() async throws {
        let container = try DatabaseContainer(inMemory: true)
        let offerRepo = OfferRepository(container: container)
        let sourceRepo = SourceRepository(container: container)
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("noise-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let attachments = try AttachmentStore(libraryRoot: tempDir)
        let mock = CountingTransport()

        let orchestrator = PipelineOrchestrator(
            offerRepository: offerRepo,
            sourceRepository: sourceRepo,
            attachmentStore: attachments,
            transport: mock,
            decisionTransport: mock
        )

        let saved = try sourceRepo.captureSource(makeSource(text: "[表情]"))
        let outcome = try await orchestrator.processSource(saved, priority: .backfill)
        #expect(outcome.discoveredOfferIds.isEmpty)
        #expect(outcome.factsApplied == 0)
        #expect(mock.calls.withLock { $0 } == 0)

        let reloaded = try sourceRepo.fetchSource(id: saved.id)
        #expect(reloaded?.discoverStatus == .done)
        #expect(reloaded?.factStatus == .done)
    }

    @Test("IssuerRegistry normalizes 最红星期五, 邮政信用卡, and bilingual parenthetical airline names")
    func issuerAliasesAndBilingualAirlines() {
        #expect(IssuerRegistry.canonicalKey(for: "最红星期五") == "bocom")
        #expect(IssuerRegistry.canonicalName(for: "最红星期五") == "交通银行")
        #expect(IssuerRegistry.canonicalKey(for: "邮政信用卡") == "psbc")
        #expect(IssuerRegistry.canonicalName(for: "邮政信用卡") == "中国邮政储蓄银行")
        #expect(IssuerRegistry.canonicalKey(for: "建设银行社保卡福利日") == "ccb")
        #expect(IssuerRegistry.canonicalName(for: "建设银行社保卡福利日") == "中国建设银行")
        #expect(IssuerRegistry.canonicalKey(for: "Cathay Pacific (国泰航空)") == "cathaypacific")
        #expect(IssuerRegistry.canonicalName(for: "Cathay Pacific (国泰航空)") == "国泰航空")
        #expect(IssuerRegistry.canonicalKey(for: "CX (国泰航空)") == "cathaypacific")
    }

    @Test("DiscoverCodec deterministically drops sold-out, WeChat shake-deal, and Xianyu proxy-booking cards while keeping real promos")
    func dropsTerminalSoldOutCards() async throws {
        final class SoldOutMock: AIInferenceTransport {
            func probeHealth() async -> OMLXHealthStatus { .ready(loadedModels: ["test"]) }
            func send(_ request: AIChatRequest) async throws -> AIChatResponse {
                let json = """
                {"offers":[
                  {"issuer":"廊坊特价奶站","title":"奶站零食折扣券","benefit":"50元代金券售价25元（5折），目前已售罄","category":"timed_drop","audience":"all","cadence":null,"deadline":null,"path":"最红星期五活动页面抢购"},
                  {"issuer":"微信支付","title":"微信摇一摇立减优惠","benefit":"可选中国银行立减金6.18元","category":"timed_drop","audience":"all","cadence":null,"deadline":null,"path":"在微信支付摇一摇页面选择优惠领取"},
                  {"issuer":"招商银行","title":"白金卡酒店贵宾价","benefit":"300精选酒店贵宾价+服务费55元/间/晚","category":"direct_discount","audience":"all","cadence":null,"deadline":null,"path":"建议至少提前3天由卖家代订"},
                  {"issuer":"交通银行","title":"最红星期五半价券","benefit":"每周五上午10点抢5折券（本期已抢完）","category":"timed_drop","audience":"all","cadence":"每周五","deadline":null,"path":"买单吧App"}
                ]}
                """
                return AIChatResponse(content: json, finishReason: "stop")
            }
        }
        let cards = try await DiscoverCodec.discover(
            source: makeSource(text: "测试抢购页"),
            transport: SoldOutMock()
        )
        #expect(cards.count == 1)
        #expect(cards[0].issuer == "交通银行")
    }

    @Test("PipelineOrchestrator skips unreadable tiny WeChat thumbnails without invoking VLM")
    func skipsUnreadableWeChatThumbnails() async throws {
        // Build a real 84x180 PNG simulating an un-downloaded WeChat preview thumbnail.
        let cs = CGColorSpaceCreateDeviceRGB()
        let ctx = try #require(CGContext(
            data: nil, width: 84, height: 180, bitsPerComponent: 8, bytesPerRow: 0,
            space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        let cgImage = try #require(ctx.makeImage())
        let out = NSMutableData()
        let dest = try #require(CGImageDestinationCreateWithData(out as CFMutableData, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, cgImage, nil)
        #expect(CGImageDestinationFinalize(dest))
        let thumbData = out as Data
        #expect(VisionPosterAnalyzer.isUnreadableThumbnail(thumbData) == true)

        let container = try DatabaseContainer(inMemory: true)
        let offerRepo = OfferRepository(container: container)
        let sourceRepo = SourceRepository(container: container)
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("thumb-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let attachments = try AttachmentStore(libraryRoot: tempDir)
        let ref = try attachments.store(data: thumbData, ext: "png", role: .poster)
        let mock = CountingTransport()

        let orchestrator = PipelineOrchestrator(
            offerRepository: offerRepo,
            sourceRepository: sourceRepo,
            attachmentStore: attachments,
            transport: mock,
            decisionTransport: mock
        )

        let saved = try sourceRepo.captureSource(makeSource(text: "", assets: [ref.filename]))
        let outcome = try await orchestrator.processSource(saved, priority: .backfill)
        #expect(outcome.discoveredOfferIds.isEmpty)
        #expect(mock.calls.withLock { $0 } == 0)

        let reloaded = try sourceRepo.fetchSource(id: saved.id)
        #expect(reloaded?.discoverStatus == .done)
        #expect(reloaded?.factStatus == .done)
    }

    @Test("PipelineOrchestrator never runs FactGate or FactRead on wx_group messages")
    func wxGroupNeverRunsFactLane() async throws {
        final class SchemaRecordingMock: AIInferenceTransport, @unchecked Sendable {
            let schemas = OSAllocatedUnfairLock(initialState: [String]())
            func probeHealth() async -> OMLXHealthStatus { .ready(loadedModels: ["test"]) }
            func send(_ request: AIChatRequest) async throws -> AIChatResponse {
                schemas.withLock { $0.append(request.schemaName) }
                return AIChatResponse(content: #"{"offers":[]}"#, finishReason: "stop")
            }
        }

        let container = try DatabaseContainer(inMemory: true)
        let offerRepo = OfferRepository(container: container)
        let sourceRepo = SourceRepository(container: container)
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("wx-nofact-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let attachments = try AttachmentStore(libraryRoot: tempDir)
        let mock = SchemaRecordingMock()

        let orchestrator = PipelineOrchestrator(
            offerRepository: offerRepo,
            sourceRepository: sourceRepo,
            attachmentStore: attachments,
            transport: mock
        )

        let saved = try sourceRepo.captureSource(makeSource(
            kind: .wxGroup,
            text: "群友实测：招商银行12月消费满8000达标，今天刚收到50元立减金到账通知"
        ))
        let outcome = try await orchestrator.processSource(saved, priority: .live)
        #expect(outcome.factsApplied == 0)
        #expect(outcome.pendingFactsQueued == 0)

        let called = mock.schemas.withLock { $0 }
        #expect(called.contains("discover_offers"))
        #expect(!called.contains("fact_gate"))
        #expect(!called.contains("fact_read"))

        let reloaded = try sourceRepo.fetchSource(id: saved.id)
        #expect(reloaded?.discoverStatus == .done)
        #expect(reloaded?.factStatus == .done)
    }

    @Test("fetchPendingSources prioritizes personal SMS and official accounts ahead of high-volume wx_group")
    func fetchPendingPrioritizesSMSOverWeChatGroups() throws {
        let container = try DatabaseContainer(inMemory: true)
        let repo = SourceRepository(container: container)

        _ = try repo.captureSource(SourceRecord(
            id: "wx-newest", kind: .wxGroup, streamKey: "wxdb:g1", upstreamId: "1",
            receivedAt: "2026-12-18T12:00:00Z", rawText: "最新群聊"
        ))
        _ = try repo.captureSource(SourceRecord(
            id: "biz-mid", kind: .wxOfficial, streamKey: "wxdb:b1", upstreamId: "2",
            receivedAt: "2026-12-17T12:00:00Z", rawText: "公众号消息"
        ))
        _ = try repo.captureSource(SourceRecord(
            id: "sms-older", kind: .messages, streamKey: "messages:default", upstreamId: "3",
            receivedAt: "2026-12-10T12:00:00Z", rawText: "历史银行短信"
        ))

        let ordered = try repo.fetchPendingSources(limit: 10).map(\.id)
        #expect(ordered == ["sms-older", "biz-mid", "wx-newest"])
    }

    @Test("fetchSourceContext returns chronological before/after window scoped to same group or SMS sender")
    func fetchSourceContextWindow() throws {
        let container = try DatabaseContainer(inMemory: true)
        let repo = SourceRepository(container: container)

        for i in 1...5 {
            _ = try repo.captureSource(SourceRecord(
                id: "g-\(i)", kind: .wxGroup, streamKey: "wxdb:roomA", upstreamId: "\(i)",
                senderId: "群友\(i)", receivedAt: "2026-12-18T10:0\(i):00Z", rawText: "消息\(i)"
            ))
        }
        _ = try repo.captureSource(SourceRecord(
            id: "other-room", kind: .wxGroup, streamKey: "wxdb:roomB", upstreamId: "99",
            senderId: "别群", receivedAt: "2026-12-18T10:03:30Z", rawText: "别群消息"
        ))

        let window = try #require(try repo.fetchSourceContext(sourceId: "g-3", beforeCount: 1, afterCount: 1))
        #expect(window.target.id == "g-3")
        #expect(window.messages.map(\.id) == ["g-2", "g-3", "g-4"])
        #expect(window.hasEarlier == true)
        #expect(window.hasLater == true)
    }
}
