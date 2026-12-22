import DealRadarAI
import DealRadarCore
import DealRadarMacEngine
import Foundation
import Testing

@Suite("Offer Deduplication & Recall Hardening")
struct OfferDeduplicationRegressionTests {

    private final class StubChatTransport: AIInferenceTransport, @unchecked Sendable {
        let handler: @Sendable (AIChatRequest) throws -> AIChatResponse
        init(_ handler: @escaping @Sendable (AIChatRequest) throws -> AIChatResponse) {
            self.handler = handler
        }
        func probeHealth() async -> OMLXHealthStatus { .ready(loadedModels: ["test"]) }
        func send(_ request: AIChatRequest) async throws -> AIChatResponse { try handler(request) }
    }

    private final class StubDecisionTransport: AIDecisionTransport, @unchecked Sendable {
        let handler: @Sendable (AIDecisionRequest) throws -> AIDecisionResponse
        init(_ handler: @escaping @Sendable (AIDecisionRequest) throws -> AIDecisionResponse) {
            self.handler = handler
        }
        func decide(_ request: AIDecisionRequest) async throws -> AIDecisionResponse { try handler(request) }
    }

    @Test("Stage-1 excludes unrelated banks sharing payment rails and Stage-2 ranks exact-title same-bank candidate #1 despite category mismatch")
    func paymentRailPollutionDoesNotEvictSameBankDuplicate() {
        let pingAnExisting = OfferRecord(
            id: "pab-master",
            issuer: "平安银行",
            title: "微信支付升级礼",
            benefit: "微信支付满减券包，含80元（单笔满25000元可用）、40元（单笔满20000元可用）、20元（单笔满15000元可用）、10元（单笔满10000元可用）微信立减金",
            category: .timedDrop,
            deadline: "2026-12-20",
            publishedAt: "2026-12-01T02:34:40Z"
        )

        // Flood pool with 12 unrelated banks that all share `wechatpay`, `task_campaign`, and common numbers (10/20/80).
        let competingBanks = [
            "中国农业银行", "中国建设银行", "中国银行", "中国工商银行", "招商银行", "交通银行",
            "兴业银行", "中信银行", "浦发银行", "广发银行", "中国光大银行", "中国民生银行",
        ]
        var pool: [OfferRecord] = [pingAnExisting]
        for (idx, bank) in competingBanks.enumerated() {
            pool.append(OfferRecord(
                id: "other-\(idx)",
                issuer: bank,
                title: "微信支付达标领立减金",
                benefit: "微信支付消费达标可领80元、40元、20元、10元微信立减金",
                category: .taskCampaign,
                deadline: "2026-12-20",
                publishedAt: "2026-12-02T06:00:00Z"
            ))
        }
        // Also include a payment-platform candidate (not a conflicting bank) so cross-channel recall still works.
        let wechatPlatformOffer = OfferRecord(
            id: "wxpay-platform",
            issuer: "微信支付",
            title: "微信支付通用立减金",
            benefit: "使用微信支付领80元、40元、20元、10元立减金",
            category: .taskCampaign,
            deadline: "2026-12-20",
            publishedAt: "2026-12-02T06:00:00Z"
        )
        pool.append(wechatPlatformOffer)

        let target = CandidateTarget(
            issuer: "平安信用卡",
            title: "微信支付升级礼",
            text: "微信支付达标可获80元、40元、20元、10元微信立减金",
            category: .taskCampaign,
            deadline: "2026-12-20",
            receivedAt: "2026-12-02T06:29:36Z"
        )

        let selected = HardCandidateFilter.selectCandidates(for: target, from: pool, mode: .offerDedup)
        #expect(selected.contains { $0.id == "pab-master" })
        #expect(selected.contains { $0.id == "wxpay-platform" })
        #expect(!selected.contains { $0.id.hasPrefix("other-") })

        // Short group-chat paraphrase matches detailed official offer via deterministic subset + containment.
        let fast = HardCandidateFilter.deterministicOfferMatch(
            for: target,
            benefit: "微信支付达标可获80元、40元、20元、10元微信立减金",
            from: selected
        )
        #expect(fast?.id == "pab-master")
    }

    @Test("Enhanced deterministicOfferMatch merges issuer-prefixed titles, Chinese numerals, and specific campaign URLs while keeping distinct tiers separate")
    func deterministicMatchHandlesPrefixesNumeralsAndCampaignURLs() {
        // 1. Issuer prefix & suffix normalization ("农行云闪付满2000减50" == "云闪付满2000减50")
        let abcExisting = OfferRecord(
            id: "abc-ysf",
            issuer: "中国农业银行",
            title: "云闪付满2000减50",
            benefit: "使用云闪付APP付款码支付，满2000元立减50元，单月限享1次",
            category: .directDiscount,
            deadline: "2026-12-31",
            publishedAt: "2026-12-01T00:00:00Z"
        )
        let abcMatch = HardCandidateFilter.deterministicOfferMatch(
            for: CandidateTarget(
                issuer: "农业银行",
                title: "农行云闪付满2000减50活动",
                text: "使用云闪付APP付款码支付，满2000元立减50元",
                deadline: "2026-12-31"
            ),
            benefit: "使用云闪付APP付款码支付，满2000元立减50元",
            from: [abcExisting]
        )
        #expect(abcMatch?.id == "abc-ysf")

        // 2. Expanded Chinese numerals & comma normalization ("满五千返二十五" == "满5,000返25")
        let zfbExisting = OfferRecord(
            id: "abc-zfb2",
            issuer: "中国农业银行",
            title: "支付宝消费满5000返25",
            benefit: "单笔消费满5,000元返25元刷卡金，名额限4千份",
            category: .taskCampaign,
            publishedAt: "2026-12-01T00:00:00Z"
        )
        let zfbMatch = HardCandidateFilter.deterministicOfferMatch(
            for: CandidateTarget(
                issuer: "中国农业银行",
                title: "支付宝消费满五千返二十五",
                text: "单笔消费满5000元返25元刷卡金，名额限4000份"
            ),
            benefit: "单笔消费满5000元返25元刷卡金，名额限4000份",
            from: [zfbExisting]
        )
        #expect(zfbMatch?.id == "abc-zfb2")

        // 3. Specific campaign landing URL merges phrasing variants with compatible amounts
        let campaignURL = "https://wx.abchina.com/webank/main-view/openTagForZHSes?id=Oid7Eqt&dynamicData=YL2TOKEN"
        let yl2Existing = OfferRecord(
            id: "abc-yl2",
            issuer: "中国农业银行",
            title: "消费满5万返100刷卡金",
            benefit: "收到短信邀约（含YL2活动码）的银联标识农行信用卡主卡持卡人，报名后12月累计消费满5万元，可获1张100元刷卡金券",
            category: .taskCampaign,
            deadline: "2026-12-31",
            entries: [OfferEntry(label: "活动链接", kind: .url, value: campaignURL, purpose: .lookup)],
            publishedAt: "2026-12-01T00:00:00Z"
        )
        let yl2Match = HardCandidateFilter.deterministicOfferMatch(
            for: CandidateTarget(
                issuer: "农业银行",
                title: "银联信用卡消费满5万返100",
                text: "收到短信邀约且含[YL2]活动码的银联标识农行信用卡主卡持卡人，12月累计消费满5万元，可获1张100元刷卡金券",
                deadline: "2026-12-31",
                urls: [campaignURL]
            ),
            benefit: "收到短信邀约且含[YL2]活动码的银联标识农行信用卡主卡持卡人，12月累计消费满5万元，可获1张100元刷卡金券",
            from: [yl2Existing]
        )
        #expect(yl2Match?.id == "abc-yl2")

        // 4. Distinct tiers sharing the same URL (e.g. 3000->30 vs 10000->50) must NOT merge
        let tier3k = OfferRecord(
            id: "abc-mc-3k",
            issuer: "中国农业银行",
            title: "万事达线下消费达标礼",
            benefit: "使用万事达芯片信用卡线下单笔消费满3000元，有机会领取30元支付宝立减金",
            category: .taskCampaign,
            deadline: "2027-01-31",
            entries: [OfferEntry(label: "活动链接", kind: .url, value: campaignURL, purpose: .lookup)],
            publishedAt: "2026-12-05T00:00:00Z"
        )
        let tier10kAttempt = HardCandidateFilter.deterministicOfferMatch(
            for: CandidateTarget(
                issuer: "中国农业银行",
                title: "万事达线下消费达标礼",
                text: "使用万事达芯片信用卡线下累计消费满1万元，有机会领取50元支付宝立减金",
                deadline: "2027-01-31",
                urls: [campaignURL]
            ),
            benefit: "使用万事达芯片信用卡线下累计消费满1万元，有机会领取50元支付宝立减金",
            from: [tier3k]
        )
        #expect(tier10kAttempt == nil)

        // 5. WeChat official roundup article URL is NOT treated as a specific campaign landing URL
        #expect(!HardCandidateFilter.isSpecificCampaignURL("https://mp.weixin.qq.com/s?__biz=123&mid=456&idx=1&sn=abc"))
        #expect(HardCandidateFilter.isSpecificCampaignURL(campaignURL))
    }

    @Test("MatchCodec offerDedup merges when probability mass splits across duplicate copies, while personal_fact keeps strict abstention")
    func matchCodecOfferDedupProbabilitySplit() async throws {
        let unusedChat = StubChatTransport { _ in
            Issue.record("Chat fallback must not run when Decision API is active")
            return AIChatResponse(content: #"{"match":"NONE"}"#)
        }
        let candidates = [
            MatchCandidate(id: "copy-1", summary: "[平安银行] 微信支付升级礼 | 满25000减80/满20000减40/满15000减20/满10000减10"),
            MatchCandidate(id: "copy-2", summary: "[平安银行] 微信支付升级礼券包 | 共150元微信立减金"),
            MatchCandidate(id: "copy-3", summary: "[平安银行] 领券中心多档立减金 | 满20000减40/满15000减20/满10000减10"),
        ]

        // Case 1: Probability split across 3 existing copies (A=0.34, B=0.22, C=0.17, NONE=0.24 => total match 0.76)
        let splitChosen = StubDecisionTransport { _ in
            AIDecisionResponse(answers: [
                "match": .choice(
                    name: "match",
                    choice: "A",
                    confidence: 0.34,
                    probabilities: ["A": 0.34, "B": 0.22, "C": 0.17, "NONE": 0.24]
                ),
            ])
        }
        let merged1 = try await MatchCodec.match(
            targetKind: "discover_offer",
            sourceKind: .wxGroup,
            receivedAt: "2026-12-02T00:00:00Z",
            targetText: "[平安银行] 领券中心阶梯满减券 | 满25000减80...",
            candidates: candidates,
            transport: unusedChat,
            decisionTransport: splitChosen
        )
        #expect(merged1 == "copy-1")

        // Case 2: NONE barely edged out individually only because 2 historical copies split 0.52 mass (A=0.28, B=0.24, NONE=0.48)
        let splitNone = StubDecisionTransport { _ in
            AIDecisionResponse(answers: [
                "match": .choice(
                    name: "match",
                    choice: "NONE",
                    confidence: 0.48,
                    probabilities: ["A": 0.28, "B": 0.24, "C": 0.00, "NONE": 0.48]
                ),
            ])
        }
        let merged2 = try await MatchCodec.match(
            targetKind: "discover_offer",
            sourceKind: .wxGroup,
            receivedAt: "2026-12-02T00:00:00Z",
            targetText: "[浦发银行] 周三景区门票5折",
            candidates: candidates,
            transport: unusedChat,
            decisionTransport: splitNone
        )
        #expect(merged2 == "copy-1")

        // Case 3: Genuine NONE with only 1 weak candidate (NONE=0.49, A=0.44, B=0.02) stays nil
        let weakSingleNone = StubDecisionTransport { _ in
            AIDecisionResponse(answers: [
                "match": .choice(
                    name: "match",
                    choice: "NONE",
                    confidence: 0.49,
                    probabilities: ["A": 0.44, "B": 0.02, "C": 0.05, "NONE": 0.49]
                ),
            ])
        }
        let stayedNew = try await MatchCodec.match(
            targetKind: "discover_offer",
            sourceKind: .wxGroup,
            receivedAt: "2026-12-02T00:00:00Z",
            targetText: "[浦发银行] 全新餐饮活动",
            candidates: candidates,
            transport: unusedChat,
            decisionTransport: weakSingleNone
        )
        #expect(stayedNew == nil)

        // Case 4: Personal receipt attribution STILL abstains under the exact same split probabilities!
        let personalAbstain = try await MatchCodec.match(
            targetKind: "personal_fact",
            sourceKind: .messages,
            receivedAt: "2026-12-02T00:00:00Z",
            targetText: "您获赠的立减金已到账",
            candidates: candidates,
            transport: unusedChat,
            decisionTransport: splitChosen
        )
        #expect(personalAbstain == nil)
    }

    @Test("DiscoverCodec repairs hallucinated prior-year deadlines and collapses composite channel+bank issuers")
    func discoverCodecYearRepairAndCompositeIssuer() {
        // Prior-year hallucination on Dec 2026 message -> 2026-12-31
        #expect(DiscoverCodec.normalizeDeadline("2025-12-31", receivedAt: "2026-12-07T08:00:00Z") == "2026-12-31")
        // Late-year message referencing Jan promo hallucinated as same year -> 2027-01-31
        #expect(DiscoverCodec.normalizeDeadline("2026-01-31", receivedAt: "2026-12-03T08:00:00Z") == "2027-01-31")
        // Genuine recent past expiry (same year, ~1 month prior) stays untouched
        #expect(DiscoverCodec.normalizeDeadline("2026-09-30", receivedAt: "2026-11-06T08:00:00Z") == "2026-09-30")

        // Composite "银联/农业银行" -> "中国农业银行"
        let composite = DiscoverCodec.normalizeAndFilterCard(DiscoverCard(
            issuer: "银联/农业银行",
            title: "银联手机Pay消费返现",
            benefit: "使用银联品牌信用卡通过手机Pay消费享1%刷卡金返现",
            category: .directDiscount,
            audience: .all
        ))
        #expect(composite?.issuer == "中国农业银行")

        // Card-network issuer mentioning a single bank -> bank canonical name
        let singleBankMC = DiscoverCodec.normalizeAndFilterCard(DiscoverCard(
            issuer: "万事达",
            title: "万事达线下消费达标礼",
            benefit: "使用农行万事达芯片信用卡线下消费满1万元领50元支付宝立减金",
            category: .taskCampaign,
            audience: .all
        ))
        #expect(singleBankMC?.issuer == "中国农业银行")

        // Multi-bank card-network promo stays on card network
        let multiBankMC = DiscoverCodec.normalizeAndFilterCard(DiscoverCard(
            issuer: "万事达",
            title: "境外消费笔笔返现",
            benefit: "各行万事达卡境外线下消费享3%返现",
            category: .directDiscount,
            audience: .all
        ))
        #expect(multiBankMC?.issuer == "万事达")
    }

    @Test("OfferRepository.commitDiscovery detects concurrent inserts via knownOfferIDs and PipelineOrchestrator deduplicates across concurrent workers")
    func concurrentInsertTriggersDeltaMatchInsteadOfDuplicate() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("dealradar-concurrent-dedup-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let db = try DatabaseContainer(inMemory: true)
        let offerRepo = OfferRepository(container: db)
        let sourceRepo = SourceRepository(container: db)
        let attachments = try AttachmentStore(libraryRoot: dir)

        let src1 = try sourceRepo.captureSource(SourceRecord(
            id: "src-race-1",
            kind: .wxGroup,
            streamKey: "wxdb:g1",
            upstreamId: "r1",
            receivedAt: "2026-12-18T10:00:00Z",
            rawText: "广发天天利8倍积分，单笔消费满500享8倍积分"
        ))
        let src2 = try sourceRepo.captureSource(SourceRecord(
            id: "src-race-2",
            kind: .wxGroup,
            streamKey: "wxdb:g1",
            upstreamId: "r2",
            receivedAt: "2026-12-18T10:00:05Z",
            rawText: "天天利8倍积分日，广发卡单笔满500享8倍积分"
        ))

        // Verify OfferRepository throws `WriteConflict.stale("concurrent_insert")` when another offer with overlapping
        // entity keys was inserted after the caller's snapshot.
        let card1 = DiscoverCard(
            issuer: "广发银行",
            title: "广发天天利8倍积分",
            benefit: "单笔消费满500元享8倍积分",
            category: .pointsBonus,
            audience: .all
        )
        let card2 = DiscoverCard(
            issuer: "广发银行",
            title: "天天利8倍积分日",
            benefit: "单笔消费满500元享8倍积分",
            category: .pointsBonus,
            audience: .all
        )
        let emptySnapshot: Set<String> = []
        let firstCommit = try offerRepo.commitDiscovery(
            [.init(card: card1, target: nil, fit: nil)],
            source: src1,
            entries: [],
            attachments: [],
            knownOfferIDs: emptySnapshot
        )
        #expect(firstCommit.created.count == 1)

        var sawConcurrentInsertConflict = false
        do {
            _ = try offerRepo.commitDiscovery(
                [.init(card: card2, target: nil, fit: nil)],
                source: src2,
                entries: [],
                attachments: [],
                knownOfferIDs: emptySnapshot
            )
        } catch WriteConflict.stale("concurrent_insert") {
            sawConcurrentInsertConflict = true
        }
        #expect(sawConcurrentInsertConflict)

        // End-to-end PipelineOrchestrator: intra-source duplicate cards collapse into 1 offer.
        let srcMulti = try sourceRepo.captureSource(SourceRecord(
            id: "src-intra-1",
            kind: .wxGroup,
            streamKey: "wxdb:g1",
            upstreamId: "m1",
            receivedAt: "2026-12-18T11:00:00Z",
            rawText: "浦发银行周三抢景区门票5折券，50元封顶"
        ))
        let chat = StubChatTransport { req in
            if req.schemaName == "discover_offers" {
                return AIChatResponse(content: """
                {"offers":[
                  {"issuer":"浦发银行","title":"浦发周三景区门票5折","benefit":"景区门票5折，50元封顶","category":"timed_drop","audience":"all","cadence":"每周三","deadline":"2026-12-31","path":null},
                  {"issuer":"浦发银行","title":"周三景区门票5折活动","benefit":"景区门票5折，50元封顶","category":"timed_drop","audience":"all","cadence":"每周三","deadline":"2026-12-31","path":null}
                ]}
                """)
            }
            return AIChatResponse(content: #"{"clauses":[],"exclusions":[],"hasUnmodeledCondition":false}"#)
        }
        let decision = StubDecisionTransport { req in
            if req.questions.contains(where: { $0.name == "hasOffer" }) {
                return AIDecisionResponse(answers: [
                    "hasOffer": .predicate(name: "hasOffer", probability: 0.95),
                    "isSpam": .predicate(name: "isSpam", probability: 0.01),
                    "isGimmick": .predicate(name: "isGimmick", probability: 0.01),
                ])
            }
            return AIDecisionResponse(answers: [
                "match": .choice(name: "match", choice: "NONE", confidence: 0.99, probabilities: ["NONE": 0.99]),
            ])
        }
        let orchestrator = PipelineOrchestrator(
            offerRepository: offerRepo,
            sourceRepository: sourceRepo,
            attachmentStore: attachments,
            transport: chat,
            decisionTransport: decision
        )
        let outcome = try await orchestrator.processSource(srcMulti, priority: .live)
        #expect(outcome.discoveredOfferIds.count == 1)
    }

    @Test("LibraryMaintenanceService.cleanupExistingLibraryWithAI repairs wrong-year deadlines and consolidates phrasing-variant duplicates via Decision API")
    func aiLibraryCleanupConsolidatesHistoricalDuplicates() async throws {
        let db = try DatabaseContainer(inMemory: true)
        let offerRepo = OfferRepository(container: db)

        // Pair 1: Wrong-year deadline (2025-12-31 on Dec 2026 offer) repaired in Phase 1, then merged deterministically in Phase 2a.
        _ = try offerRepo.insertOffer(OfferRecord(
            id: "abc-pts-good",
            issuer: "中国农业银行",
            title: "微信支付3倍积分券",
            benefit: "领微信支付3倍积分券，领券后至12月31日期间通过微信消费享3倍积分，最高2万分",
            category: .pointsBonus,
            deadline: "2026-12-31",
            sourceIds: ["s1", "s2"],
            publishedAt: "2026-12-08T08:00:00Z"
        ))
        _ = try offerRepo.insertOffer(OfferRecord(
            id: "abc-pts-badyear",
            issuer: "中国农业银行",
            title: "微信支付3倍积分券",
            benefit: "领微信支付3倍积分券，领券后至12月31日期间通过微信消费享3倍积分，最高2万分",
            category: .pointsBonus,
            deadline: "2025-12-31",
            sourceIds: ["s3"],
            publishedAt: "2026-12-02T01:00:00Z"
        ))

        // Pair 2: Phrasing-variant duplicate missed by deterministic rules, merged in Phase 2b by Decision API.
        _ = try offerRepo.insertOffer(OfferRecord(
            id: "spdb-ticket-1",
            issuer: "浦发银行",
            title: "周三抢景区门票5折券",
            benefit: "景区门票5折，50元封顶",
            category: .timedDrop,
            cadence: "每周三10点开抢，9-12月共限1次",
            deadline: "2026-12-31",
            sourceIds: ["s4", "s5"],
            publishedAt: "2026-12-16T01:00:00Z"
        ))
        _ = try offerRepo.insertOffer(OfferRecord(
            id: "spdb-ticket-2",
            issuer: "浦发银行",
            title: "浦发半价趣游门票优惠",
            benefit: "景区门票5折，50元封顶，限1次",
            category: .directDiscount,
            cadence: "每周三10点",
            deadline: "2026-12-31",
            sourceIds: ["s6"],
            publishedAt: "2026-11-25T01:00:00Z"
        ))

        let decision = StubDecisionTransport { req in
            if req.input.contains("浦发半价趣游门票优惠") {
                return AIDecisionResponse(answers: [
                    "match": .choice(name: "match", choice: "A", confidence: 0.92, probabilities: ["A": 0.92, "NONE": 0.08]),
                ])
            }
            return AIDecisionResponse(answers: [
                "match": .choice(name: "match", choice: "NONE", confidence: 0.95, probabilities: ["NONE": 0.95]),
            ])
        }

        let report = try await LibraryMaintenanceService.cleanupExistingLibraryWithAI(
            container: db,
            decisionTransport: decision
        )
        #expect(report.initialActiveOffers == 4)
        #expect(report.normalizedDeadlines == 1)
        #expect(report.mergedDuplicateOffers == 2)
        #expect(report.finalActiveOffers == 2)

        let remaining = try offerRepo.fetchActiveOffers()
        #expect(remaining.count == 2)
        let abcMerged = try #require(remaining.first { $0.id == "abc-pts-good" })
        #expect(Set(abcMerged.sourceIds) == ["s1", "s2", "s3"])
        let spdbMerged = try #require(remaining.first { $0.id == "spdb-ticket-1" })
        #expect(Set(spdbMerged.sourceIds) == ["s4", "s5", "s6"])
    }

    @Test("Pre-Discover exact repost short-circuit skips 4B/Decision AI and attaches evidence onto existing offers")
    func preDiscoverExactRepostSkipsAIAndAttachesEvidence() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("dealradar-repost-shortcircuit-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let db = try DatabaseContainer(inMemory: true)
        let offerRepo = OfferRepository(container: db)
        let sourceRepo = SourceRepository(container: db)
        let attachments = try AttachmentStore(libraryRoot: dir)

        let text = "【招商银行】周五满100元立减20元活动来啦，每周五10点在掌上生活App领取资格券即可参与。"
        let src1 = try sourceRepo.captureSource(SourceRecord(
            id: "src-repost-1",
            kind: .wxGroup,
            streamKey: "wxdb:roomA",
            upstreamId: "u1",
            receivedAt: "2026-12-18T08:00:00Z",
            rawText: text,
            blocks: [SourceBlock(id: "B1", author: "群友A", text: text)]
        ))
        let card = DiscoverCard(
            issuer: "招商银行",
            title: "周五满100减20",
            benefit: "每周五10点掌上生活领券满100元立减20元",
            category: .timedDrop,
            audience: .all
        )
        let commit1 = try offerRepo.commitDiscovery(
            [.init(card: card, target: nil, fit: nil)],
            source: src1,
            entries: [],
            attachments: []
        )
        #expect(commit1.created.count == 1)

        // Second WeChat group forwards the exact same text 2 days later -> zero AI calls!
        let src2 = try sourceRepo.captureSource(SourceRecord(
            id: "src-repost-2",
            kind: .wxGroup,
            streamKey: "wxdb:roomB",
            upstreamId: "u2",
            receivedAt: "2026-12-20T09:00:00Z",
            rawText: text,
            blocks: [SourceBlock(id: "B1", author: "群友B", text: text)]
        ))

        let failingChat = StubChatTransport { _ in
            Issue.record("Chat AI must not be called on exact cross-group text repost")
            return AIChatResponse(content: #"{"offers":[]}"#)
        }
        let failingDecision = StubDecisionTransport { _ in
            Issue.record("Decision AI must not be called on exact cross-group text repost")
            return AIDecisionResponse(answers: [:])
        }
        let orchestrator = PipelineOrchestrator(
            offerRepository: offerRepo,
            sourceRepository: sourceRepo,
            attachmentStore: attachments,
            transport: failingChat,
            decisionTransport: failingDecision
        )
        let outcome = try await orchestrator.processSource(src2, priority: .live)
        #expect(outcome.discoveredOfferIds.isEmpty)
        #expect(outcome.mergedIntoOfferIds == commit1.created)

        let merged = try #require(try offerRepo.fetchOffer(id: commit1.created[0]))
        #expect(Set(merged.sourceIds) == ["src-repost-1", "src-repost-2"])
        #expect(merged.evidence.count == 2)
        let src2Done = try #require(try sourceRepo.fetchSource(id: src2.id))
        #expect(src2Done.discoverStatus == .done)
    }

    @Test("Undated standing offers relax 60-day dedup window (180d / exact-title evergreen) and dirty issuers normalize or drop")
    func undatedWindowAndDirtyIssuerCleanup() {
        // 1. Undated offers > 60d apart still recall in Stage 1 (80d apart and >1y apart with exact title)
        let unionPay62Old = OfferRecord(
            id: "up-62-old",
            issuer: "中国银联",
            title: "62VIP开通赠15元券",
            benefit: "开通62VIP即赠15元通用券，全年享87元优惠",
            category: .directDiscount,
            deadline: nil,
            publishedAt: "2024-08-30T00:00:00Z"
        )
        let cmbBdayOld = OfferRecord(
            id: "cmb-bday-old",
            issuer: "招商银行",
            title: "白金卡生日10倍积分",
            benefit: "生日当天指定交易累计10倍积分",
            category: .pointsBonus,
            deadline: nil,
            publishedAt: "2023-12-27T00:00:00Z"
        )

        let upTarget = CandidateTarget(
            issuer: "中国银联",
            title: "62VIP开通赠券优惠",
            text: "开通62VIP即赠15元通用券，全年享87元优惠",
            deadline: nil,
            receivedAt: "2024-11-02T00:00:00Z"
        )
        let upPool = HardCandidateFilter.selectCandidates(for: upTarget, from: [unionPay62Old], mode: .offerDedup)
        #expect(upPool.map(\.id) == ["up-62-old"])

        let cmbTarget = CandidateTarget(
            issuer: "招商银行",
            title: "白金卡生日10倍积分",
            text: "生日当天指定交易累计10倍积分",
            deadline: nil,
            receivedAt: "2025-01-01T00:00:00Z"
        )
        let cmbPool = HardCandidateFilter.selectCandidates(for: cmbTarget, from: [cmbBdayOld], mode: .offerDedup)
        #expect(cmbPool.map(\.id) == ["cmb-bday-old"])

        // 2. Dirty issuer normalization & bare city/generic rejection
        #expect(IssuerRegistry.canonicalKey(for: "中国渣打银行") == "scb")
        #expect(IssuerRegistry.canonicalName(for: "中国渣打银行") == "渣打银行")

        let ccbMeituan = DiscoverCodec.normalizeAndFilterCard(DiscoverCard(
            issuer: "中国建设银行×美团", title: "美团满50减10", benefit: "建行卡美团支付满50减10",
            category: .directDiscount, audience: .all
        ))
        #expect(ccbMeituan?.issuer == "中国建设银行")

        let jdPab = DiscoverCodec.normalizeAndFilterCard(DiscoverCard(
            issuer: "京东/平安银行", title: "京东满100减15", benefit: "平安银行卡京东支付满100减15",
            category: .directDiscount, audience: .all
        ))
        #expect(jdPab?.issuer == "平安银行")

        let hrbCard = DiscoverCodec.normalizeAndFilterCard(DiscoverCard(
            issuer: "哈尔滨银行运通超然白金卡", title: "高端卡满减", benefit: "单笔满200减30",
            category: .directDiscount, audience: .all
        ))
        #expect(hrbCard?.issuer == "哈尔滨银行")

        // Bare city names and vague app placeholders drop cleanly
        #expect(DiscoverCodec.normalizeAndFilterCard(DiscoverCard(
            issuer: "上海", title: "上海50E卡", benefit: "消费达标送50元E卡",
            category: .taskCampaign, audience: .all
        )) == nil)
        #expect(DiscoverCodec.normalizeAndFilterCard(DiscoverCard(
            issuer: "银行APP", title: "随机立减", benefit: "付款满20减5",
            category: .directDiscount, audience: .all
        )) == nil)
        #expect(DiscoverCodec.normalizeAndFilterCard(DiscoverCard(
            issuer: "银行/信用卡", title: "满减优惠", benefit: "满100减10",
            category: .directDiscount, audience: .all
        )) == nil)
    }

    @Test("Distinct dated campaign rounds stay separate cards for Discovery float-up and calendar separation, while same-round reposts still merge")
    func distinctDatedCampaignRoundsStaySeparateCards() throws {
        // 1. Oct and Dec rounds of the same campaign have distinct explicit deadlines -> HardCandidateFilter keeps them separate
        let octOffer = OfferRecord(
            id: "abc-daily-oct",
            issuer: "中国农业银行",
            title: "天天返现活动",
            benefit: "报名后每日首笔满18元线上消费可享随机金额返现",
            category: .taskCampaign,
            deadline: "2026-10-31",
            sourceIds: ["s-oct"],
            publishedAt: "2026-10-05T08:00:00Z"
        )
        let decTarget = CandidateTarget(
            issuer: "中国农业银行",
            title: "天天返现活动",
            text: "报名后每日首笔满18元线上消费可享随机金额返现",
            category: .taskCampaign,
            deadline: "2026-12-31",
            receivedAt: "2026-12-02T08:00:00Z"
        )
        #expect(HardCandidateFilter.selectCandidates(for: decTarget, from: [octOffer], mode: .offerDedup).isEmpty)
        #expect(HardCandidateFilter.deterministicOfferMatch(for: decTarget, benefit: "报名后每日首笔满18元线上消费可享随机金额返现", from: [octOffer]) == nil)
        #expect(!HardCandidateFilter.isPlausibleAIDedupCandidate(target: decTarget, benefit: "报名后每日首笔满18元线上消费可享随机金额返现", candidate: octOffer))

        // 1b. Same bank + exact same title with a 1...6 day gap (e.g. spend cutoff 12-31 vs claim cutoff 1-5)
        //     passes Stage-1 so MatchCodec can verify identical thresholds/rewards and merge,
        //     while a 7-day weekly gap (10-25 vs 11-01) stays strictly excluded.
        let icbcSpendCutoff = OfferRecord(
            id: "icbc-spend-1231",
            issuer: "中国工商银行",
            title: "工银信用卡消费达标礼",
            benefit: "消费累计满10000元领5元刷卡金；满20000元领10元；满30000元领25元",
            category: .taskCampaign,
            deadline: "2026-12-31",
            sourceIds: ["s-a"],
            publishedAt: "2026-12-22T03:27:22Z"
        )
        let icbcClaimCutoff = CandidateTarget(
            issuer: "工银信用卡",
            title: "工银信用卡消费达标礼",
            text: "消费满10000元领5元刷卡金；满20000元领10元；满30000元领25元；最高40元",
            category: .taskCampaign,
            deadline: "2027-01-05",
            receivedAt: "2026-12-22T03:31:28Z"
        )
        #expect(HardCandidateFilter.selectCandidates(for: icbcClaimCutoff, from: [icbcSpendCutoff], mode: .offerDedup).map(\.id) == ["icbc-spend-1231"])
        #expect(HardCandidateFilter.isPlausibleAIDedupCandidate(target: icbcClaimCutoff, benefit: icbcClaimCutoff.text, candidate: icbcSpendCutoff))
        #expect(HardCandidateFilter.deterministicOfferMatch(for: icbcClaimCutoff, benefit: icbcClaimCutoff.text, from: [icbcSpendCutoff]) == nil)

        let weeklyWave1 = OfferRecord(
            id: "citic-weekly-1", issuer: "中信银行", title: "88元立返金限量领", benefit: "限量领取88元立返金",
            category: .timedDrop, deadline: "2026-10-25", sourceIds: ["ww1"], publishedAt: "2026-10-20T00:00:00Z"
        )
        let weeklyWave2 = CandidateTarget(
            issuer: "中信银行", title: "88元立返金限量领", text: "限量领取88元立返金",
            category: .timedDrop, deadline: "2026-11-01", receivedAt: "2026-10-27T00:00:00Z"
        )
        #expect(HardCandidateFilter.selectCandidates(for: weeklyWave2, from: [weeklyWave1], mode: .offerDedup).isEmpty)
        #expect(!HardCandidateFilter.isPlausibleAIDedupCandidate(target: weeklyWave2, benefit: weeklyWave2.text, candidate: weeklyWave1))

        // 2. LibraryMaintenanceService keeps distinct dated waves separate while merging exact same-wave duplicates
        let db2 = try DatabaseContainer(inMemory: true)
        let repo2 = OfferRepository(container: db2)
        _ = try repo2.insertOffer(OfferRecord(
            id: "citic-w1", issuer: "中信银行", title: "88元立返金限量领", benefit: "限量领取88元立返金",
            category: .timedDrop, deadline: "2026-10-11", sourceIds: ["w1"], publishedAt: "2026-10-08T00:00:00Z"
        ))
        _ = try repo2.insertOffer(OfferRecord(
            id: "citic-w2", issuer: "中信银行", title: "88元立返金限量领", benefit: "限量领取88元立返金",
            category: .timedDrop, deadline: "2026-10-25", sourceIds: ["w2"], publishedAt: "2026-10-20T00:00:00Z"
        ))
        _ = try repo2.insertOffer(OfferRecord(
            id: "citic-w2-dup", issuer: "中信银行", title: "88元立返金限量领", benefit: "限量领取88元立返金",
            category: .timedDrop, deadline: "2026-10-25", sourceIds: ["w2b"], publishedAt: "2026-10-21T00:00:00Z"
        ))
        _ = try repo2.insertOffer(OfferRecord(
            id: "citic-w3", issuer: "中信银行", title: "88元立返金限量领", benefit: "限量领取88元立返金",
            category: .timedDrop, deadline: "2026-11-01", sourceIds: ["w3"], publishedAt: "2026-10-27T00:00:00Z"
        ))

        let report = try LibraryMaintenanceService.cleanupExistingLibrary(container: db2)
        #expect(report.mergedDuplicateOffers == 1)
        #expect(report.finalActiveOffers == 3)
        let remaining = try repo2.fetchActiveOffers()
        #expect(Set(remaining.compactMap(\.deadline)) == ["2026-10-11", "2026-10-25", "2026-11-01"])

        // 3. Offers without a known deadline do not project recurring drops or deadlines onto the calendar
        let undatedOffer = OfferRecord(
            id: "abc-undated-drop",
            issuer: "中国农业银行",
            title: "支付宝消费满5000返20",
            benefit: "单笔满5000元返20元刷卡金",
            category: .timedDrop,
            deadline: nil,
            planningRules: OfferPlanningRules(
                dropSchedule: DropSchedule(cadence: .weekly, hour: 10, minute: 0, timezone: "Asia/Shanghai", weekdays: [5])
            ),
            trackingState: .explicitTracked,
            publishedAt: "2026-12-05T00:00:00Z"
        )
        let part = ParticipationRecord(
            offerId: undatedOffer.id,
            periodKey: "2026-12",
            trackingEnabled: true
        )
        let calEvents = CalendarPlanner.planCalendarEvents(
            offers: [undatedOffer],
            participations: [part],
            entitlements: [],
            year: 2026,
            month: 12,
            options: .trackingWorkspace
        )
        #expect(calEvents.isEmpty)
    }

    @Test("Bare instant-discount fragments without campaign rules or actionable participation path are filtered and cleaned up")
    func bareInstantDiscountFragmentsAreFiltered() throws {
        // 1. Bare checkout / personal instant-discount fragments drop cleanly
        #expect(DiscoverCodec.normalizeAndFilterCard(DiscoverCard(
            issuer: "广东农信银行",
            title: "中山农商立减6.6元",
            benefit: "中山农商立减6.6元",
            category: .directDiscount,
            audience: .all,
            cadence: nil,
            deadline: "长期",
            path: "添加银行卡"
        )) == nil)

        #expect(DiscoverCodec.normalizeAndFilterCard(DiscoverCard(
            issuer: "中国邮政储蓄银行",
            title: "邮储立减5元",
            benefit: "立减5元",
            category: .directDiscount,
            audience: .all,
            cadence: nil,
            deadline: nil,
            path: "选择银行卡"
        )) == nil)

        #expect(DiscoverCodec.normalizeAndFilterCard(DiscoverCard(
            issuer: "中国农业银行",
            title: "农行微信立减金8.8元",
            benefit: "立减8.8元",
            category: .directDiscount,
            audience: .all,
            cadence: nil,
            deadline: nil,
            path: nil
        )) == nil)

        // 1b. Unattributed e-commerce product SKU screenshots, personal checkout receipts, owned vouchers,
        //     generic add-card checkout prompts, and unknown non-financial issuers drop cleanly
        #expect(DiscoverCodec.normalizeAndFilterCard(DiscoverCard(
            issuer: "五粮液",
            title: "信用卡分期满减优惠",
            benefit: "信用卡专享用户专属福利，指导价¥3960，到手价¥3000（满3960减1000）；信用卡分期0手续费，积分抵现50%",
            category: .pointsBonus,
            audience: .all,
            deadline: "2026-12-31",
            path: "信用卡支付购买"
        )) == nil)

        #expect(DiscoverCodec.normalizeAndFilterCard(DiscoverCard(
            issuer: "抖音",
            title: "添加银行卡支付优惠",
            benefit: "使用银行卡支付，最高减16.88元",
            category: .directDiscount,
            audience: .all,
            path: "在抖音支付页面添加银行卡支付"
        )) == nil)

        #expect(DiscoverCodec.normalizeAndFilterCard(DiscoverCard(
            issuer: "中国建设银行",
            title: "满100减100立减金",
            benefit: "满¥100.01可用¥100银行立减金",
            category: .directDiscount,
            audience: .all,
            deadline: "2026-12-13",
            path: "点击使用"
        )) == nil)

        #expect(DiscoverCodec.normalizeAndFilterCard(DiscoverCard(
            issuer: "深圳前海入境消费立减活动",
            title: "前海入境消费立减",
            benefit: "消费立减，本单立减¥435.30（原价¥1,451.00，实付¥965.70）",
            category: .directDiscount,
            audience: .all
        )) == nil)

        #expect(DiscoverCodec.normalizeAndFilterCard(DiscoverCard(
            issuer: "财富节",
            title: "受邀客户享50元立减金券包",
            benefit: "受邀客户专享50元立减金券包",
            category: .directDiscount,
            audience: .invited,
            path: "点击链接领取"
        )) == nil)

        // 1c. Merchant-labeled offers that clearly name a single sponsoring bank in path/benefit re-home to that bank
        let abcTea = DiscoverCodec.normalizeAndFilterCard(DiscoverCard(
            issuer: "霸王茶姬",
            title: "香芋糯糯买一送一",
            benefit: "消费满¥18可用赠品兑换券，享晴山香芋糯糯买一送一",
            category: .directDiscount,
            audience: .all,
            path: "在农业银行信用卡权益页面领取赠品兑换券，消费满¥18时使用"
        ))
        #expect(abcTea?.issuer == "中国农业银行")

        let bocomLadyM = DiscoverCodec.normalizeAndFilterCard(DiscoverCard(
            issuer: "和平（LADY M）",
            title: "和平50元代金券",
            benefit: "50元代金券售价25元（5折，原价50元）",
            category: .timedDrop,
            audience: .all,
            path: "最红星期五活动页面抢购"
        ))
        #expect(bocomLadyM?.issuer == "交通银行")

        // 2. Legitimate direct_discount offers with thresholds, first-bind rules, scenes, or concrete paths survive
        #expect(DiscoverCodec.normalizeAndFilterCard(DiscoverCard(
            issuer: "招商银行",
            title: "招行满100减20",
            benefit: "单笔满100元立减20元",
            category: .directDiscount,
            audience: .all
        )) != nil)

        #expect(DiscoverCodec.normalizeAndFilterCard(DiscoverCard(
            issuer: "广发银行",
            title: "微信首绑立减10元",
            benefit: "首次绑定微信支付立减10元",
            category: .directDiscount,
            audience: .all,
            path: "添加银行卡"
        )) != nil)

        #expect(DiscoverCodec.normalizeAndFilterCard(DiscoverCard(
            issuer: "中国工商银行",
            title: "瑞幸咖啡立减8元",
            benefit: "瑞幸咖啡立减8元",
            category: .directDiscount,
            audience: .all
        )) != nil)

        #expect(DiscoverCodec.normalizeAndFilterCard(DiscoverCard(
            issuer: "中国建设银行",
            title: "建行立减6.6元",
            benefit: "立减6.6元",
            category: .directDiscount,
            audience: .all,
            path: "建行生活App领券中心领取后付款"
        )) != nil)

        // 3. Existing bare instant-discount noise in library is soft-deleted by LibraryMaintenanceService
        let db = try DatabaseContainer(inMemory: true)
        let repo = OfferRepository(container: db)
        _ = try repo.insertOffer(OfferRecord(
            id: "bare-gdrcb-66",
            issuer: "广东农信银行",
            title: "中山农商立减6.6元",
            benefit: "中山农商立减6.6元",
            category: .directDiscount,
            deadline: "长期",
            path: "添加银行卡",
            publishedAt: "2026-12-20T08:00:00Z"
        ))
        _ = try repo.insertOffer(OfferRecord(
            id: "valid-cmb-100-20",
            issuer: "招商银行",
            title: "周末餐饮满100减20",
            benefit: "指定餐饮商户满100元立减20元",
            category: .directDiscount,
            deadline: "2026-12-31",
            path: "掌上生活App领券",
            publishedAt: "2026-12-20T08:00:00Z"
        ))

        let report = try LibraryMaintenanceService.cleanupExistingLibrary(container: db)
        #expect(report.softDeletedNoiseOffers == 1)
        #expect(report.finalActiveOffers == 1)
        #expect(try repo.fetchActiveOffers().map(\.id) == ["valid-cmb-100-20"])
    }
}
