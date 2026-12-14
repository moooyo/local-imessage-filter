import AppKit
import Foundation
import Testing
@testable import DealRadarAI
@testable import DealRadarCore
@testable import DealRadarMacIngestion
@testable import DealRadarWebIngestion

@Suite("DealRadar Core Tests")
struct DealRadarCoreTests {

    @Test("Verify action entries detects hallucinated codes and short links")
    func verifyActionEntries() {
        let sourceText = "【招商银行】满100减50！口令 #CMB8899#，点击 https://dpurl.cn/demo88 领取"
        let entries = [
            ActionEntry(kind: .passphrase, label: "口令", value: "#CMB8899#"),
            ActionEntry(kind: .link, label: "活动链接", value: "https://dpurl.cn/demo88"),
            ActionEntry(kind: .couponCode, label: "优惠码", value: "FAKECODE999")
        ]

        let result = DeduplicationService.verifyActionEntries(entries, sourceText: sourceText, ocrText: "")
        #expect(result.entries[0].verifiedInSource == true)
        #expect(result.entries[1].verifiedInSource == true)
        #expect(result.entries[1].isShortURL == true)
        #expect(result.entries[2].verifiedInSource == false)
        #expect(result.hasUnverifiedCodeOrLink == true)
    }

    @Test("DealDomain parses AI domain labels cleanly without hardcoded merchant parsing")
    func domainLabelParsing() {
        #expect(DealDomain.fromModelOutput("银行") == .bank)
        #expect(DealDomain.fromModelOutput("卡组织") == .cardNetwork)
        #expect(DealDomain.fromModelOutput("支付平台") == .payment)
        #expect(DealDomain.fromModelOutput("航司") == .airline)
        #expect(DealDomain.fromModelOutput("其他") == nil)
    }

    @Test("Explicit time expression detector prevents fake anchor timestamps and recognizes month ranges")
    func explicitTimeDetection() {
        #expect(OfferTemporalParser.containsExplicitTimeExpression(in: "【中国银行】消费达标100%中奖，最高得1888元立减金券包") == false)
        #expect(OfferTemporalParser.containsExplicitTimeExpression(in: "【招商银行】明晚20点开抢，7天内有效") == true)
        #expect(OfferTemporalParser.containsExplicitTimeExpression(in: "截止至2026年12月31日") == true)
        #expect(OfferTemporalParser.containsExplicitTimeExpression(in: "2026年8-12月境外消费累计满5000美元") == true)
        #expect(OfferTemporalParser.containsExplicitTimeExpression(in: "积分有效期为09月") == true)
    }

    @Test("Distinct coupon codes sharing the same redemption URL are never merged")
    func distinctCouponCodesNeverMerge() {
        let first = DealItem(
            issuerName: "兴业银行",
            domain: .bank,
            title: "5元微信立减金",
            actionEntries: [
                ActionEntry(kind: .couponCode, label: "优惠码", value: "CODE111"),
                ActionEntry(kind: .link, label: "活动链接", value: "https://zfbmall.pu-up.com/qunarqiy/cibWxCode")
            ],
            sourceMessageID: "messages:201",
            contentHash: "hash-201"
        )
        let second = DealItem(
            issuerName: "兴业银行",
            domain: .bank,
            title: "5元微信立减金",
            actionEntries: [
                ActionEntry(kind: .couponCode, label: "优惠码", value: "CODE222"),
                ActionEntry(kind: .link, label: "活动链接", value: "https://zfbmall.pu-up.com/qunarqiy/cibWxCode")
            ],
            sourceMessageID: "messages:202",
            contentHash: "hash-202"
        )

        let match = DeduplicationService.findDuplicate(for: second, in: [first])
        if case .unique = match {
            // Expected: separate vouchers stay separate.
        } else {
            Issue.record("Distinct coupon codes must never be merged")
        }
    }

    @Test("Undated deals older than 30 days auto-expire unless manually restored")
    func staleUndatedDealAutoExpiry() {
        let now = Date()
        let oldDate = now.addingTimeInterval(-45 * 86_400)
        let recentDate = now.addingTimeInterval(-5 * 86_400)

        let oldUndated = DealItem(issuerName: "中国银行", domain: .bank, title: "旧无日期活动", discoveredAt: oldDate)
        #expect(oldUndated.isExpiredOrStale(now: now) == true)

        var restoredOld = oldUndated
        restoredOld.userEdited = true
        #expect(restoredOld.isExpiredOrStale(now: now) == false)

        let recentUndated = DealItem(issuerName: "中国银行", domain: .bank, title: "近期无日期活动", discoveredAt: recentDate)
        #expect(recentUndated.isExpiredOrStale(now: now) == false)
    }

    @Test("Two-level deduplication merges cross-source deal without overwriting user edits")
    func deduplicationAndMerge() {
        var existing = DealItem(
            issuerName: "招商银行",
            domain: .bank,
            title: "周三5折满100减50",
            benefitSummary: "满100减50",
            actionEntries: [ActionEntry(kind: .couponCode, label: "优惠码", value: "CMB2026")],
            sourceKind: .messages,
            sender: "95555",
            sourceMessageID: "messages:100",
            contentHash: "hash-a",
            rawText: "招商银行周三5折 优惠码 CMB2026",
            userEdited: true
        )
        existing.title = "用户手动改过的标题"

        let incoming = DealItem(
            issuerName: "招商银行",
            domain: .bank,
            title: "招行周三餐饮5折券",
            benefitSummary: "满100减50",
            actionEntries: [
                ActionEntry(kind: .couponCode, label: "优惠码", value: "CMB2026"),
                ActionEntry(kind: .link, label: "活动链接", value: "https://cmbchina.com/promo")
            ],
            sourceKind: .manualImage,
            sender: "微信群",
            contentHash: "hash-b",
            rawText: "微信群海报：招行周三5折 CMB2026"
        )

        let match = DeduplicationService.findDuplicate(for: incoming, in: [existing])
        if case .similarDeal(let matched) = match {
            #expect(matched.id == existing.id)
            let merged = DeduplicationService.merge(incoming: incoming, into: matched)
            #expect(merged.title == "用户手动改过的标题")
            #expect(merged.associatedSources.count == 1)
            #expect(merged.associatedSources.first?.sender == "微信群")
        } else {
            Issue.record("Expected similarDeal duplicate match")
        }
    }

    @Test("DealRepository persists deals, redeemed lifecycle, cursor, and exports Markdown")
    func databasePersistence() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("dealradar-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let dbURL = tempDir.appendingPathComponent("test.sqlite")
        let repo = try DealRepository(databaseURL: dbURL)

        let deal = DealItem(
            issuerName: "招商银行",
            domain: .bank,
            title: "周三5折满100减50",
            benefitSummary: "满100减50",
            actionEntries: [ActionEntry(kind: .steps, label: "步骤 1", value: "掌上生活App搜饭票")],
            lifecycle: .reward(.redeemed),
            sourceKind: .messages,
            sender: "95555",
            contentHash: "abc123",
            rawText: "招行周三5折"
        )
        _ = try await repo.upsertLocalDeal(deal)

        let loaded = try await repo.loadAllDeals()
        #expect(loaded.count == 1)
        #expect(loaded.first?.issuerName == "招商银行")
        #expect(loaded.first?.lifecycle == .reward(.redeemed))

        try await repo.saveLastMessageRowID(42)
        #expect(await repo.loadLastMessageRowID() == 42)

        let markdown = repo.exportDealsMarkdown(loaded)
        #expect(markdown.contains("招商银行"))
        #expect(markdown.contains("已使用"))
    }

    @Test("MessagesReaderService parses legacy typedstream attributedBody")
    func attributedBodyExtraction() {
        let text = "【招商银行】满100减50限时券"
        let utf8 = Array(text.utf8)
        var blob: [UInt8] = [0x04, 0x0B]
        blob.append(contentsOf: Array("streamtyped".utf8))
        blob.append(contentsOf: [0x81, 0x01])
        blob.append(contentsOf: Array("NSString".utf8))
        blob.append(contentsOf: [0x01, 0x94, 0x84, 0x01, 0x2B]) // '+'
        blob.append(UInt8(utf8.count))
        blob.append(contentsOf: utf8)
        blob.append(contentsOf: [0x86, 0x84])

        let extracted = MessagesReaderService.extractText(fromAttributedBody: Data(blob))
        #expect(extracted == text)
    }

    @Test("Date string parsing handles date-only and full timestamps")
    func dateParsing() {
        let full = OfferTemporalParser.parseDateString("2026-12-16 18:00")
        #expect(full != nil)
        let dateOnly = OfferTemporalParser.parseDateString("2026-12-15")
        #expect(dateOnly != nil)
        let empty = OfferTemporalParser.parseDateString("")
        #expect(empty == nil)
    }

    @Test("QR code generation and Vision barcode detection round-trip accurately")
    func qrCodeRoundTrip() async throws {
        let payload = "https://mbs.boc.cn/v/JjIJN"
        let qrImage = QRCodeRenderer.generateNSImage(from: payload, dimension: 240)
        #expect(qrImage != nil)

        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("dealradar-qr-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let fileURL = tempDir.appendingPathComponent("qr.png")
        let tiff = try #require(qrImage?.tiffRepresentation)
        let rep = try #require(NSBitmapImageRep(data: tiff))
        let png = try #require(rep.representation(using: .png, properties: [:]))
        try png.write(to: fileURL)

        let detected = await VisionOCRService.detectQRCodes(from: [fileURL])
        #expect(detected.count == 1)
        #expect(detected.first?.payload == payload)
    }

    @Test("Campaign tier parsing and completion matching work accurately")
    func campaignTiersAndCompletionMatching() {
        let tiers = OfferCampaignParser.parseTiers(from: ["5000:多倍积分券", "20000：30元刷卡金"])
        #expect(tiers.count == 2)
        #expect(tiers[0].targetValue == 5000)
        #expect(tiers[1].targetValue == 20000)

        // Compound qualifier phrases like "6笔每笔满20元" must parse as 6 (first threshold), never 620.
        let compoundTiers = OfferCampaignParser.parseTiers(from: [
            "6笔每笔满20元：最高88元刷卡金",
            "2万元（单笔满100元）：88元刷卡金"
        ])
        #expect(compoundTiers.count == 2)
        #expect(compoundTiers[0].targetValue == 6)
        #expect(compoundTiers[1].targetValue == 20_000)

        let activeCampaign = DealItem(
            offerKind: .campaign,
            campaign: CampaignDetails(
                recurrence: .monthly,
                progressUnit: .cny,
                currentValue: 8000,
                targetValue: 20000,
                tiers: tiers,
                rewardDescription: "5元微信立减金 / 30元刷卡金",
                payoutTiming: "次月15日前入账"
            ),
            issuerName: "兴业银行",
            domain: .bank,
            title: "支付有礼月月刷活动",
            benefitSummary: "消费达标享微信立减金"
        )
        #expect(activeCampaign.campaign?.progressFraction == 0.4)
        #expect(activeCampaign.isExpiredOrStale(now: Date().addingTimeInterval(30 * 86_400)) == false)
        #expect(activeCampaign.isExpiredOrStale(now: Date().addingTimeInterval(60 * 86_400)) == true)

        var userTrackedCampaign = activeCampaign
        userTrackedCampaign.userEdited = true
        #expect(userTrackedCampaign.isExpiredOrStale(now: Date().addingTimeInterval(60 * 86_400)) == false)

        let matched = DeduplicationService.findMatchingActiveCampaign(
            issuerName: "兴业银行",
            completionHint: "支付有礼月月刷",
            incomingTitle: "5元微信立减金",
            incomingRawText: "【兴业银行】恭喜您在支付有礼 月月刷活动中达标档位2，获得5元微信立减金",
            in: [activeCampaign]
        )
        #expect(matched?.id == activeCampaign.id)
    }

    @Test("Dense batch chunking respects both maxCount=6 and maxChars=1200 limits")
    func denseTriageChunking() {
        let texts = [
            String(repeating: "a", count: 500),
            String(repeating: "b", count: 500),
            String(repeating: "c", count: 500), // exceeds 1200 with a+b -> starts chunk 2
            String(repeating: "d", count: 1500), // oversized single message -> own chunk
            "1", "2", "3", "4", "5", "6", "7" // 7 short items -> chunk of 6 + chunk of 1
        ]
        let chunks = TriageBatchChunker.makeDenseChunks(items: texts, maxCount: 6, maxChars: 1200, textLength: \.count)
        #expect(chunks.count == 5)
        #expect(chunks[0].count == 2)
        #expect(chunks[1].count == 1)
        #expect(chunks[2].count == 1)
        #expect(chunks[3].count == 6)
        #expect(chunks[4].count == 1)
    }

    @Test("LAN endpoint detection and cloud concurrency clamping behave accurately")
    func lanDetectionAndConcurrencyClamping() {
        #expect(AppSettings.isLocalOrLANURL("http://10.0.0.2:8080/v1") == true)
        #expect(AppSettings.isLocalOrLANURL("http://192.168.1.50:8000/v1") == true)
        #expect(AppSettings.isLocalOrLANURL("http://127.0.0.1:8080/v1") == true)
        #expect(AppSettings.isLocalOrLANURL("https://api.openai.com/v1") == false)

        var settings = AppSettings()
        settings.cloudConcurrency = 0
        #expect(settings.clampedCloudConcurrency == 1)
        settings.cloudConcurrency = 64
        #expect(settings.clampedCloudConcurrency == 32)
        settings.cloudConcurrency = 20
        #expect(settings.clampedCloudConcurrency == 20)

        settings.cloudBatchSize = 0
        #expect(settings.clampedCloudBatchSize == 1)
        settings.cloudBatchSize = 40
        #expect(settings.clampedCloudBatchSize == 24)
        settings.cloudBatchSize = 20
        #expect(settings.clampedCloudBatchSize == 20)
        #expect(settings.cloudBatchMaxChars == 5600)
    }

    @Test("JSON quote repair rescues unescaped quotes emitted inside LLM string values")
    func jsonQuoteRepair() throws {
        let broken = #"{"messageType":"actionable_deal","isDeal":true,"title":"无限次机场贵宾厅","participationGuide":"打开农行掌银App → 点击"我的" → 进入"礼券"查看详情，或登录"我的优惠券",即可使用。"}"#
        let repaired = CloudJSONUtilities.repairUnescapedQuotesInJSON(broken)
        let data = try #require(repaired.data(using: .utf8))
        let dict = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(dict["isDeal"] as? Bool == true)
        #expect((dict["participationGuide"] as? String)?.contains("我的") == true)
        #expect((dict["participationGuide"] as? String)?.contains("我的优惠券") == true)

        #expect(OfferTemporalParser.containsExplicitTimeExpression(in: "12月通过微信使用浦发借记卡消费达100元") == true)
        #expect(OfferTemporalParser.containsExplicitTimeExpression(in: "8月通过链接查看账单次月得微信立减金") == true)
    }

    @Test("Same explicit-expiry reminders sent months apart merge while expired prior-month deals never merge into active ones")
    func explicitExpiryDeduplicationAndExpiredGuard() throws {
        let dec31 = try #require(OfferTemporalParser.parseDateString("2026-12-31"))
        let jul31 = try #require(OfferTemporalParser.parseDateString("2026-07-31"))
        let aug06 = try #require(OfferTemporalParser.parseDateString("2026-08-06"))
        let sep01 = try #require(OfferTemporalParser.parseDateString("2026-09-01"))
        let dec01 = try #require(OfferTemporalParser.parseDateString("2026-12-01"))

        let earlierReminder = DealItem(
            issuerName: "中国农业银行",
            domain: .bank,
            title: "农行信用卡支付宝消费积分抵现",
            benefitSummary: "最高抵扣20元",
            expireTime: dec31,
            actionEntries: [ActionEntry(kind: .link, label: "活动链接", value: "go.abchina.com/k/AH9")],
            discoveredAt: sep01
        )
        let laterReminder = DealItem(
            issuerName: "中国农业银行",
            domain: .bank,
            title: "农行信用卡支付宝消费积分抵现",
            benefitSummary: "最高抵扣20元",
            expireTime: dec31,
            actionEntries: [ActionEntry(kind: .link, label: "活动链接", value: "go.abchina.com/k/AH9")],
            discoveredAt: dec01
        )
        if case .similarDeal(let matched) = DeduplicationService.findDuplicate(for: laterReminder, in: [earlierReminder]) {
            #expect(matched.id == earlierReminder.id)
        } else {
            Issue.record("Expected identical Dec 31 reminders sent 90 days apart to merge")
        }

        let activeAug = DealItem(
            offerKind: .campaign,
            issuerName: "中国农业银行",
            domain: .bank,
            title: "农行天天返现活动",
            benefitSummary: "随机返现",
            expireTime: nil,
            lifecycle: .campaign(.inProgress),
            discoveredAt: aug06
        )
        let expiredJul = DealItem(
            offerKind: .campaign,
            issuerName: "中国农业银行",
            domain: .bank,
            title: "农行天天返现活动",
            benefitSummary: "随机返现",
            expireTime: jul31,
            lifecycle: .campaign(.inProgress),
            discoveredAt: jul31
        )
        if case .unique = DeduplicationService.findDuplicate(for: expiredJul, in: [activeAug], now: aug06) {
            // Expected: expired July deal must not merge into newer August deal.
        } else {
            Issue.record("Expired prior-month deal should never merge into an active newer deal")
        }
    }

    @Test("DealRepository queries all failed scan logs independently of recent log cap")
    func failedScanLogsPersistence() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("dealradar-failed-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let repo = try DealRepository(databaseURL: tempDir.appendingPathComponent("failed.sqlite"))
        let failedEntry = ScanLogEntry(
            timestamp: Date(timeIntervalSinceNow: -3600),
            sourceKind: .messages,
            sender: "95561",
            sourceMessageID: "messages:fail-1",
            contentHash: "hash-fail-1",
            snippet: "【兴业银行】5元微信立减金",
            rawText: "【兴业银行】5元微信立减金",
            outcome: .failed,
            errorMessage: "请求超时。"
        )
        let okEntry = ScanLogEntry(
            timestamp: Date(),
            sourceKind: .messages,
            sender: "95555",
            sourceMessageID: "messages:ok-1",
            contentHash: "hash-ok-1",
            snippet: "验证码 123456",
            rawText: "验证码 123456",
            outcome: .notDeal,
            aiReason: "验证码"
        )
        try await repo.upsertScanLogs([failedEntry, okEntry])
        #expect(await repo.countFailedScanLogs() == 1)
        let failed = try await repo.loadFailedScanLogs()
        #expect(failed.count == 1)
        #expect(failed.first?.id == failedEntry.id)
    }

    @Test("Small-model campaign-to-reward guard rescues vouchers and earned perks while preserving spend campaigns")
    func rewardNormalizationGuard() {
        #expect(OfferCampaignParser.shouldNormalizeCampaignToReward(
            sourceText: "【兴业银行】恭喜获得8.8元微信立减金，券码为05B58D6D80003395",
            hasDirectRedeemCode: true, isCompletionNotice: false, targetValue: 0, tiersCount: 0
        ) == true)
        #expect(OfferCampaignParser.shouldNormalizeCampaignToReward(
            sourceText: "【中国国航】您有一张50元机票优惠券到账，2026年12月31日前有效",
            hasDirectRedeemCode: false, isCompletionNotice: false, targetValue: 0, tiersCount: 0
        ) == true)
        #expect(OfferCampaignParser.shouldNormalizeCampaignToReward(
            sourceText: "【中国农业银行】尊敬的客户，您已满足运通超然商务卡消费达标12万档活动条件，点击领取800元机票券",
            hasDirectRedeemCode: false, isCompletionNotice: true, targetValue: 120000, tiersCount: 0
        ) == true)
        #expect(OfferCampaignParser.shouldNormalizeCampaignToReward(
            sourceText: "【中国农业银行】1分起购5元支付宝立减金，戳链接抢购",
            hasDirectRedeemCode: false, isCompletionNotice: false, targetValue: 0, tiersCount: 0
        ) == true)
        #expect(OfferCampaignParser.shouldNormalizeCampaignToReward(
            sourceText: "【中国农业银行】12月底前登录掌银报名后，境外消费享精选商户返10%、超额返3%",
            hasDirectRedeemCode: false, isCompletionNotice: false, targetValue: 0, tiersCount: 0
        ) == false)
        #expect(OfferCampaignParser.shouldNormalizeCampaignToReward(
            sourceText: "【浦发银行】12月通过微信/支付宝使用浦发借记卡消费满100元抽支付红包",
            hasDirectRedeemCode: false, isCompletionNotice: false, targetValue: 100, tiersCount: 0
        ) == false)
    }

    @Test("ScanLogEntry preserves original messageDate for retries and generic/phishing issuers are blocked")
    func retryTimestampAndPhishingIssuerGuard() {
        let originalDate = Date(timeIntervalSince1970: 1_700_000_000)
        let logTime = Date()
        let entry = ScanLogEntry(
            timestamp: logTime,
            messageDate: originalDate,
            sourceKind: .messages,
            sender: "95599",
            snippet: "旧短信",
            rawText: "旧短信",
            outcome: .failed
        )
        #expect(entry.effectiveMessageDate == originalDate)

        #expect(OfferGuardPredicates.isGenericOrSuspiciousIssuer("银行") == true)
        #expect(OfferGuardPredicates.isGenericOrSuspiciousIssuer("用户 通知") == true)
        #expect(OfferGuardPredicates.isGenericOrSuspiciousIssuer("品兑好货") == true)
        #expect(OfferGuardPredicates.isGenericOrSuspiciousIssuer("") == true)
        #expect(OfferGuardPredicates.isGenericOrSuspiciousIssuer("中国农业银行") == false)
        #expect(OfferGuardPredicates.isGenericOrSuspiciousIssuer("美国运通") == false)
    }

    @Test("Multimodal guardrails filter placeholder links, OCR logo codes, and bare screenshot timestamps")
    func multimodalGuardrails() {
        #expect(OfferGuardPredicates.isPlaceholderURL("https://www.example.com") == true)
        #expect(OfferGuardPredicates.isPlaceholderURL("https://go.abchina.com/k/Adh") == false)

        #expect(OfferGuardPredicates.isLikelyBrandOrNoiseCode("BAXK OF CHEXA") == true)
        #expect(OfferGuardPredicates.isLikelyBrandOrNoiseCode("BANK OF CHINA") == true)
        #expect(OfferGuardPredicates.isLikelyBrandOrNoiseCode("返20元") == true)
        #expect(OfferGuardPredicates.isLikelyBrandOrNoiseCode("￥4N1+1K6C￥") == false)
        #expect(OfferGuardPredicates.isLikelyBrandOrNoiseCode("CMB30") == false)
        #expect(OfferGuardPredicates.isLikelyBrandOrNoiseCode("05B58D6D80003395") == false)

        #expect(OfferTemporalParser.containsExplicitDeadlineOrMonthCue(in: "消息详情\n消费进阶享多倍福气值\n2026/12/10 20:10\n点击报名") == false)
        #expect(OfferTemporalParser.containsExplicitDeadlineOrMonthCue(in: "刷卡达标享好礼-消费5千返20元刷卡金（12月）") == true)
        #expect(OfferTemporalParser.containsExplicitDeadlineOrMonthCue(in: "12月31日前有效") == true)
        #expect(OfferTemporalParser.containsExplicitDeadlineOrMonthCue(in: "南航联名卡 即日起至12.15 刷卡累计1500里程获赠500里程") == true)
        #expect(OfferTemporalParser.parseDateString("2026.12.15") != nil)

        #expect(ProgressUnit.fromModelOutput("里程") == .points)
        #expect(ProgressUnit.fromModelOutput("points") == .points)
        #expect(ProgressUnit.points.format(1500) == "1500 里程/分")
    }

    @Test("URLMetadataService parses OpenGraph HTML metadata and detects opaque app-redirect wrappers")
    func urlMetadataParsing() {
        let html = """
        <html><head>
        <title>活动详情页</title>
        <meta property="og:title" content="中国农业银行满100减30立减活动" />
        <meta property="og:description" content="即日起至12月31日使用农行信用卡消费满100元立减30元" />
        </head><body><p>立即报名参与活动</p></body></html>
        """
        let meta = URLMetadataService.parseHTMLMetadata(
            html,
            originalURL: "https://example.bank.cn/promo",
            finalURL: "https://example.bank.cn/promo"
        )
        #expect(meta.hasUsefulContent == true)
        #expect(meta.isOpaqueAppRedirect == false)
        #expect(meta.title == "中国农业银行满100减30立减活动")
        #expect(meta.description.contains("满100元立减30元"))

        let opaqueShell = "<html><head><title></title></head><body>m.abchina.com 全国24小时服务热线：95599 中国农业银行版权所有</body></html>"
        let opaqueMeta = URLMetadataService.parseHTMLMetadata(
            opaqueShell,
            originalURL: "https://wx.abchina.com/webank/main-view/openTagForZHSes?id=abc",
            finalURL: "https://wx.abchina.com/webank/main-view/openTagForZHSes?id=abc"
        )
        #expect(opaqueMeta.isOpaqueAppRedirect == true)
        #expect(opaqueMeta.hasUsefulContent == false)
        #expect(URLMetadataService.isMostlyBareURL("https://wx.abchina.com/webank/main-view/openTagForZHSes?id=abc") == true)
        #expect(URLMetadataService.isMostlyBareURL("【中国农业银行】满100减30活动，点击 https://go.abchina.com/k/Adh 报名") == false)
    }

    @Test("Retail ads like 京东买药 or 抖音商城 are not misattributed to payment platforms")
    func retailPaymentGuard() {
        #expect(OfferGuardPredicates.isUnbackedRetailPaymentAttribution(
            issuer: "京东支付",
            sourceText: "【京东买药】双12好价补贴来袭！诺和忻司美格鲁肽片7mg×3盒，到手价228元/盒"
        ) == true)
        #expect(OfferGuardPredicates.isUnbackedRetailPaymentAttribution(
            issuer: "京东支付",
            sourceText: "【京东支付】买单领权益！您通过农行卡*5312支付26.89元，天天领红包"
        ) == false)
        #expect(OfferGuardPredicates.isUnbackedRetailPaymentAttribution(
            issuer: "抖音支付",
            sourceText: "【抖音商城】双12羽绒服限时直降200元，速抢"
        ) == true)
        #expect(OfferGuardPredicates.isUnbackedRetailPaymentAttribution(
            issuer: "抖音支付",
            sourceText: "【抖音支付】绑卡消费满100元立减10元"
        ) == false)
    }

    @Test("Routine points-burn promos are rejected while bonus points, expiry alerts, and symbolic-cost rebates stay")
    func routinePointsBurnGuard() {
        #expect(OfferGuardPredicates.isRoutinePointsBurnPromo(
            sourceText: "【中国农业银行】农行积分抵现金！12月31日前在12306、麦当劳付款，单笔最高抵扣10%，最高抵扣10元"
        ) == true)
        #expect(OfferGuardPredicates.isRoutinePointsBurnPromo(
            sourceText: "【中国农业银行】观影优惠来袭！12月31日前用农行信用卡在掌银猫眼购票可享积分抵扣，最高可抵100元"
        ) == true)
        #expect(OfferGuardPredicates.isRoutinePointsBurnPromo(
            sourceText: "【东方航空】尊敬的会员，您可用4800积分兑金龙鱼御品生态东北大米10斤"
        ) == true)
        #expect(OfferGuardPredicates.isRoutinePointsBurnPromo(
            sourceText: "【中国农业银行】6积分兑换乘车券，乘车满1元享0.5-1元刷卡金返现，每人最多10笔"
        ) == false)
        #expect(OfferGuardPredicates.isRoutinePointsBurnPromo(
            sourceText: "【中国农业银行】美团农行日，每周四通过美团支付-农行信用卡付款享2倍积分"
        ) == false)
        #expect(OfferGuardPredicates.isRoutinePointsBurnPromo(
            sourceText: "【南航】您尾号7382的会员卡有500里程将在2027-02-01零点到期"
        ) == false)
        #expect(OfferGuardPredicates.isRoutinePointsBurnPromo(
            sourceText: "【中国农业银行】积分抵现限时加赠！使用积分抵扣消费再送10元立减金"
        ) == false)
    }

    @Test("KeychainMemoryCache caches hits & misses, invalidates on mutations, and never caches transient errors")
    func keychainMemoryCacheBehavior() {
        let cache = KeychainMemoryCache()

        // 1. API Key: hit cached, notFound negative-cached, transientError NOT cached
        var apiCalls = 0
        let firstHit = cache.loadAPIKey(for: .openAICompatible) {
            apiCalls += 1
            return .hit("sk-cached-1")
        }
        let secondHit = cache.loadAPIKey(for: .openAICompatible) {
            apiCalls += 1
            return .hit("sk-should-not-run")
        }
        #expect(firstHit == "sk-cached-1")
        #expect(secondHit == "sk-cached-1")
        #expect(apiCalls == 1)

        // Store updates cache immediately without touching Keychain
        cache.storeAPIKey("sk-updated-2", for: .openAICompatible)
        let afterStore = cache.loadAPIKey(for: .openAICompatible) {
            apiCalls += 1
            return .hit("sk-stale")
        }
        #expect(afterStore == "sk-updated-2")
        #expect(apiCalls == 1)

        // Negative cache for .notFound avoids repeated IPC for empty providers
        var anthropicCalls = 0
        #expect(cache.loadAPIKey(for: .anthropic) { anthropicCalls += 1; return .notFound } == "")
        #expect(cache.loadAPIKey(for: .anthropic) { anthropicCalls += 1; return .hit("later") } == "")
        #expect(anthropicCalls == 1)

        // Transient error (e.g., locked Keychain) must NOT be cached
        var geminiCalls = 0
        #expect(cache.loadAPIKey(for: .gemini) { geminiCalls += 1; return .transientError } == "")
        #expect(cache.loadAPIKey(for: .gemini) { geminiCalls += 1; return .hit("sk-after-unlock") } == "sk-after-unlock")
        #expect(geminiCalls == 2)

        // 2. Airline credentials: hit, negative cache, delete single, delete all, transient error
        var airlineCalls = 0
        let cred = AirlineAuthSessionCredential(issuerName: "中国国航")
        let loadedCred = cache.loadAirlineCredential(for: "中国国航") {
            airlineCalls += 1
            return .hit(cred)
        }
        #expect(loadedCred?.issuerName == "中国国航")
        _ = cache.loadAirlineCredential(for: "中国国航") {
            airlineCalls += 1
            return .notFound
        }
        #expect(airlineCalls == 1)

        var missingIssuerCalls = 0
        #expect(cache.loadAirlineCredential(for: "中国东方航空") { missingIssuerCalls += 1; return .notFound } == nil)
        #expect(cache.loadAirlineCredential(for: "中国东方航空") { missingIssuerCalls += 1; return .hit(cred) } == nil)
        #expect(missingIssuerCalls == 1)

        cache.removeAllAirlineCredentials()
        _ = cache.loadAirlineCredential(for: "中国国航") {
            airlineCalls += 1
            return .notFound
        }
        #expect(airlineCalls == 2)

        // 3. WeChat config: .failed(OSStatus) is NEVER cached so CloudKit upload stays locked-safe
        var wechatCalls = 0
        let firstFail = cache.loadWeChatConfig {
            wechatCalls += 1
            return .failed(errSecInteractionNotAllowed)
        }
        if case .failed(let code) = firstFail {
            #expect(code == errSecInteractionNotAllowed)
        } else {
            Issue.record("Expected .failed result")
        }
        let recovered = cache.loadWeChatConfig {
            wechatCalls += 1
            return .notFound
        }
        if case .notFound = recovered {
            // expected
        } else {
            Issue.record("Expected .notFound after retry")
        }
        _ = cache.loadWeChatConfig {
            wechatCalls += 1
            return .failed(errSecAuthFailed)
        }
        #expect(wechatCalls == 2)
    }
}
