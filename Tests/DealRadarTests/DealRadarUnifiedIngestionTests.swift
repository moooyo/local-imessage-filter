import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import DealRadarAI
@testable import DealRadarCore

@Suite("DealRadar Unified IngestionEngine & Dedup Suite")
struct DealRadarUnifiedIngestionTests {

    private static func makeMinimalPNGData() throws -> Data {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: 8,
            height: 8,
            bitsPerComponent: 8,
            bytesPerRow: 8 * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw AttachmentStoreError.invalidImageData
        }
        ctx.setFillColor(red: 0.15, green: 0.45, blue: 0.85, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        guard let cgImage = ctx.makeImage() else {
            throw AttachmentStoreError.invalidImageData
        }
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
            throw AttachmentStoreError.invalidImageData
        }
        CGImageDestinationAddImage(dest, cgImage, nil)
        guard CGImageDestinationFinalize(dest) else {
            throw AttachmentStoreError.invalidImageData
        }
        return data as Data
    }

    // MARK: - 1. Canonical Attachment Content Hash

    @Test("DeduplicationService.contentHash produces identical hashes for differently named files with identical bytes and canonical SHA paths")
    func contentHashCanonicalAttachmentSHA() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("dealradar-hash-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let bytes = try Self.makeMinimalPNGData()
        let imessageFile = tempDir.appendingPathComponent("IMG_001.PNG")
        let wechatFile = tempDir.appendingPathComponent("WeChat_Poster_999.jpg")
        try bytes.write(to: imessageFile)
        try bytes.write(to: wechatFile)

        let hashA = DeduplicationService.contentHash(text: "招商银行 满2万返50", imagePaths: [imessageFile.path])
        let hashB = DeduplicationService.contentHash(text: "招商银行   满2万返50", imagePaths: [wechatFile.path])
        #expect(hashA == hashB)

        // Canonical 64-char hex AttachmentStore filenames and explicit attachmentSHAs produce the exact same hash.
        let sha = AttachmentStore.sha256Hex(of: bytes)
        let macCanonicalPath = "/Users/mac/Attachments/\(sha).jpg"
        let iosCanonicalPath = "/var/mobile/Attachments/\(sha).png"
        let hashMac = DeduplicationService.contentHash(text: "招商银行 满2万返50", imagePaths: [macCanonicalPath])
        let hashIOS = DeduplicationService.contentHash(text: "招商银行 满2万返50", imagePaths: [iosCanonicalPath])
        let hashExplicitSHA = DeduplicationService.contentHash(text: "招商银行 满2万返50", attachmentSHAs: [sha])
        #expect(hashMac == hashIOS)
        #expect(hashMac == hashExplicitSHA)
        #expect(hashMac == hashA)

        // Non-existent synthetic paths fall back cleanly to lastPathComponent without failing.
        let synthA = DeduplicationService.contentHash(text: "promo", imagePaths: ["/nonexistent/a/poster.png"])
        let synthB = DeduplicationService.contentHash(text: "promo", imagePaths: ["/other/dir/poster.png"])
        let synthC = DeduplicationService.contentHash(text: "promo", imagePaths: ["/other/dir/different.png"])
        #expect(synthA == synthB)
        #expect(synthA != synthC)
    }

    // MARK: - 2. Gray-Zone Conflict Guards

    @Test("DeduplicationService.findGrayZoneCandidates excludes conflicting spend tiers and conflicting calendar months")
    func grayZoneConflictGuards() {
        let now = Date()

        // Conflicting spend tiers (5000元 vs 20000元) must NOT surface in gray zone.
        let tier5k = DealItem(
            offerKind: .campaign,
            campaign: CampaignDetails(
                recurrence: .monthly,
                progressUnit: .cny,
                targetValue: 5_000,
                rewardDescription: "10元立减金"
            ),
            issuerName: "招商银行",
            domain: .bank,
            title: "招行刷卡达标满5000元返10元",
            benefitSummary: "累计消费满5000元返10元微信立减金",
            expireTime: now.addingTimeInterval(15 * 86_400),
            discoveredAt: now
        )
        let tier20k = DealItem(
            offerKind: .campaign,
            campaign: CampaignDetails(
                recurrence: .monthly,
                progressUnit: .cny,
                targetValue: 20_000,
                rewardDescription: "50元立减金"
            ),
            issuerName: "招商银行",
            domain: .bank,
            title: "招行消费达标满20000元享50元礼遇",
            benefitSummary: "累计消费满20000元返50元微信立减金",
            expireTime: now.addingTimeInterval(15 * 86_400),
            discoveredAt: now
        )
        #expect(DeduplicationService.findGrayZoneCandidates(for: tier20k, in: [tier5k], now: now).isEmpty)

        // Non-campaign rewards with conflicting monetary amounts (5000元 vs 20000元) must also be skipped.
        let reward5k = DealItem(
            offerKind: .reward,
            issuerName: "兴业银行",
            domain: .bank,
            title: "兴业消费满5000元领好礼",
            benefitSummary: "满5000元享刷卡返现",
            expireTime: now.addingTimeInterval(10 * 86_400),
            discoveredAt: now
        )
        let reward20k = DealItem(
            offerKind: .reward,
            issuerName: "兴业银行",
            domain: .bank,
            title: "兴业消费满20000元享返现礼",
            benefitSummary: "满20000元享刷卡返现",
            expireTime: now.addingTimeInterval(10 * 86_400),
            discoveredAt: now
        )
        #expect(DeduplicationService.findGrayZoneCandidates(for: reward20k, in: [reward5k], now: now).isEmpty)

        // Conflicting single calendar months (8月 vs 9月) must NOT surface in gray zone.
        let augDeal = DealItem(
            offerKind: .campaign,
            issuerName: "中国银行",
            domain: .bank,
            title: "中行8月消费达标返30元",
            benefitSummary: "满1万元返30元微信立减金",
            expireTime: now.addingTimeInterval(12 * 86_400),
            discoveredAt: now
        )
        let sepDeal = DealItem(
            offerKind: .campaign,
            issuerName: "中国银行",
            domain: .bank,
            title: "中行9月消费达标返30元礼遇",
            benefitSummary: "满1万元返30元微信立减金",
            expireTime: now.addingTimeInterval(12 * 86_400),
            discoveredAt: now
        )
        #expect(DeduplicationService.findGrayZoneCandidates(for: sepDeal, in: [augDeal], now: now).isEmpty)
    }

    // MARK: - 3. Historical Event-Time Campaign Auto-Completion

    @Test("DealIngestionPipeline.ingest with historical eventTime completes a past-month recurring campaign despite later wall-clock now")
    func historicalEventTimeCampaignAutoComplete() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let aug01 = try #require(cal.date(from: DateComponents(year: 2026, month: 8, day: 1, hour: 9)))
        let aug31 = try #require(cal.date(from: DateComponents(year: 2026, month: 8, day: 31, hour: 23, minute: 59)))
        let sep03 = try #require(cal.date(from: DateComponents(year: 2026, month: 9, day: 3, hour: 10)))
        let dec13 = try #require(cal.date(from: DateComponents(year: 2026, month: 12, day: 13, hour: 12)))

        // Recurring monthly campaign that was active in Sep 2026 (expired by Dec 13 wall-clock!)
        // with an archived 2026-08 cycle closed as `.inProgress`.
        let sep30 = try #require(cal.date(from: DateComponents(year: 2026, month: 9, day: 30, hour: 23, minute: 59)))
        let archivedAugCycle = CampaignCycleRecord(
            periodKey: "2026-08",
            completedAt: aug31,
            finalValue: 12_000,
            targetValue: 20_000,
            lifecycleAtClose: .inProgress
        )
        let recurringCampaign = DealItem(
            offerKind: .campaign,
            campaign: CampaignDetails(
                recurrence: .monthly,
                progressUnit: .cny,
                currentValue: 0,
                targetValue: 20_000,
                rewardDescription: "50元微信立减金",
                periodKey: "2026-09",
                completedCycles: [archivedAugCycle]
            ),
            issuerName: "兴业银行",
            domain: .bank,
            title: "兴业月月刷达标礼",
            benefitSummary: "每月满2万返50元立减金",
            expireTime: sep30,
            lifecycle: .campaign(.inProgress),
            discoveredAt: aug01
        )

        var deals = [recurringCampaign]
        let input = DealAnalysisInput(
            sender: "95561",
            text: "【兴业银行】恭喜您在兴业月月刷活动已达标，赠您50元立减金，兑换码CIB0888",
            receivedAt: sep03,
            sourceKind: .messages,
            sourceMessageID: "messages:hist-sep03"
        )
        let result = DealAnalysisResult(
            isDeal: true,
            offerKind: .reward,
            isCompletionNotice: true,
            completedCampaignHint: "兴业月月刷",
            confidence: 0.96,
            reason: "历史达标通知",
            issuerName: "兴业银行",
            domain: .bank,
            title: "兴业50元微信立减金",
            benefitSummary: "50元微信立减金",
            expireTime: sep30,
            actionEntries: [ActionEntry(kind: .couponCode, label: "兑换码", value: "CIB0888")],
            providerName: "Test"
        )

        let outcome = DealIngestionPipeline.ingest(
            result: result,
            input: input,
            persistedImagePaths: [],
            deals: &deals,
            duplicateHandling: .mergeIntoExisting,
            notifyUser: false,
            eventTime: sep03,
            now: dec13
        )

        // Matched & completed archived 2026-08 cycle even though wall-clock `now` is Dec 13 (past sep30 expiry!).
        #expect(outcome.autoCompletedCampaign?.id == recurringCampaign.id)
        let updatedCampaign = try #require(deals.first(where: { $0.id == recurringCampaign.id }))
        #expect(updatedCampaign.campaign?.completedCycles.first?.periodKey == "2026-08")
        #expect(updatedCampaign.campaign?.completedCycles.first?.lifecycleAtClose == .completed)
        #expect(updatedCampaign.campaign?.completedCycles.first?.finalValue == 20_000)
        // Wall-clock reminder must NOT be scheduled for an already-expired historical reward.
        #expect(outcome.dealToScheduleReminder == nil)
    }

    // MARK: - 4. IngestionEngine End-to-End Persistence, Dedup Policies & SQLite Skip Beyond 500 Logs

    @Test("IngestionEngine persists canonical AttachmentStore images, handles multi-offer dedup policies, records scan logs, and checks SQLite beyond 500 logs")
    func ingestionEngineEndToEnd() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("dealradar-engine-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let repo = try DealRepository(
            databaseURL: tempDir.appendingPathComponent("deals.sqlite"),
            attachmentsDirectoryURL: tempDir.appendingPathComponent("Attachments", isDirectory: true)
        )
        let engine = IngestionEngine(repository: repo, aiPipeline: OfferIntelligenceEngine())
        let settings = AppSettings()
        let now = Date()

        // Create a raw temp PNG outside AttachmentStore.
        let rawPosterURL = tempDir.appendingPathComponent("raw_poster_from_imessage.png")
        try Self.makeMinimalPNGData().write(to: rawPosterURL)

        let offerA = DealAnalysisResult(
            isDeal: true,
            offerKind: .reward,
            confidence: 0.94,
            reason: "招行立减金",
            issuerName: "招商银行",
            domain: .bank,
            title: "招行10元微信立减金",
            benefitSummary: "领10元微信立减金",
            expireTime: now.addingTimeInterval(14 * 86_400),
            actionEntries: [ActionEntry(kind: .couponCode, label: "券码", value: "CMB10A")],
            providerName: "UnitTest"
        )
        let offerB = DealAnalysisResult(
            isDeal: true,
            offerKind: .campaign,
            campaignDetails: CampaignDetails(
                recurrence: .monthly,
                progressUnit: .cny,
                targetValue: 10_000,
                rewardDescription: "30元刷卡金"
            ),
            confidence: 0.92,
            reason: "建行月月刷",
            issuerName: "中国建设银行",
            domain: .bank,
            title: "建行消费满1万返30元",
            benefitSummary: "累计消费满1万元返30元刷卡金",
            expireTime: now.addingTimeInterval(20 * 86_400),
            providerName: "UnitTest"
        )

        // 1) Multi-offer ingestion with attachment persistence into AttachmentStore.
        let multiEnvelope = RawIngestEnvelope(
            sender: "羊毛分享群",
            text: "今日两张银行活动海报",
            imageURLs: [rawPosterURL],
            receivedAt: now,
            sourceKind: .manualImage,
            sourceMessageID: "manual:multi-1"
        )
        var initialOptions = IngestOptions.remoteInbox
        initialOptions.enableGrayZoneJudge = false // Keep test deterministic without network/LLM.
        let firstOutcome = await engine.persistAnalyzedResults(
            [offerA, offerB],
            envelope: multiEnvelope,
            persistedImagePaths: [],
            settings: settings,
            options: initialOptions,
            now: now
        )

        #expect(firstOutcome.insertedDeals.count == 2)
        #expect(firstOutcome.mergedDeals.isEmpty)
        #expect(firstOutcome.persistedImagePaths.count == 1)
        let storedPath = try #require(firstOutcome.persistedImagePaths.first)
        #expect(storedPath.hasPrefix(repo.attachmentsDirectoryURL.path))
        #expect(storedPath != rawPosterURL.path)
        let storedStem = URL(fileURLWithPath: storedPath).deletingPathExtension().lastPathComponent
        #expect(storedStem.count == 64)
        #expect(firstOutcome.scanLogEntry?.outcome == .archived)

        // 2) Re-ingesting offerA with `.mergeIntoExisting` (RemoteInbox semantics) merges instead of duplicating.
        let remoteDupEnvelope = RawIngestEnvelope(
            sender: "iPhone 卸载识别",
            text: "招商银行10元微信立减金（手机转发）",
            imageURLs: [URL(fileURLWithPath: storedPath)],
            receivedAt: now.addingTimeInterval(60),
            sourceKind: .manualPaste,
            sourceMessageID: "remote:dup-1"
        )
        var mergeOptions = IngestOptions.remoteInbox
        mergeOptions.enableGrayZoneJudge = false
        let mergeOutcome = await engine.persistAnalyzedResults(
            [offerA],
            envelope: remoteDupEnvelope,
            persistedImagePaths: [storedPath],
            settings: settings,
            options: mergeOptions,
            now: now.addingTimeInterval(60)
        )
        #expect(mergeOutcome.insertedDeals.isEmpty)
        #expect(mergeOutcome.mergedDeals.count == 1)
        #expect(mergeOutcome.duplicateMatches.isEmpty)

        // 3) Re-ingesting offerB with `.reportDuplicate` reports duplicate without inserting a 3rd deal.
        let reportDupEnvelope = RawIngestEnvelope(
            sender: "手动录入",
            text: "建行消费满1万返30元刷卡金",
            receivedAt: now.addingTimeInterval(120),
            sourceKind: .manualPaste,
            sourceMessageID: "manual:dup-2"
        )
        var reportOptions = IngestOptions.manualQuickImport
        reportOptions.enableGrayZoneJudge = false
        let reportOutcome = await engine.persistAnalyzedResults(
            [offerB],
            envelope: reportDupEnvelope,
            persistedImagePaths: [],
            settings: settings,
            options: reportOptions,
            now: now.addingTimeInterval(120)
        )
        #expect(reportOutcome.insertedDeals.isEmpty)
        #expect(reportOutcome.mergedDeals.isEmpty)
        #expect(reportOutcome.duplicateMatches.count == 1)
        #expect(reportOutcome.duplicatePairs.count == 1)

        let allDeals = try await repo.loadAllDeals()
        #expect(allDeals.count == 2)

        // 4) Non-deal rejection records a `.notDeal` scan log.
        let rejectedResult = DealAnalysisResult(
            isDeal: false,
            offerKind: .reward,
            confidence: 0.99,
            reason: "普通验证码短信",
            issuerName: "",
            domain: .bank,
            title: "",
            benefitSummary: "",
            providerName: "UnitTest"
        )
        let noiseEnvelope = RawIngestEnvelope(
            sender: "95555",
            text: "您的验证码是 123456",
            receivedAt: now,
            sourceKind: .messages,
            sourceMessageID: "messages:otp-1"
        )
        var liveOpts = IngestOptions.liveMessages
        liveOpts.enableGrayZoneJudge = false
        let noiseOutcome = await engine.persistAnalyzedResults(
            [rejectedResult],
            envelope: noiseEnvelope,
            persistedImagePaths: [],
            settings: settings,
            options: liveOpts,
            now: now
        )
        #expect(noiseOutcome.insertedDeals.isEmpty)
        #expect(noiseOutcome.rejectedReason == "普通验证码短信")
        #expect(noiseOutcome.scanLogEntry?.outcome == .notDeal)

        // 5) `shouldSkipMessageInSQLite` finds processed messages beyond the 500-row UI scan log cap!
        let oldMsgID = "messages:ancient-0001"
        let oldText = "这是一条非常早期的普通通知消息"
        var bulkLogs: [ScanLogEntry] = [
            ScanLogEntry(
                timestamp: now.addingTimeInterval(-10_000),
                messageDate: now.addingTimeInterval(-10_000),
                sourceKind: .messages,
                sender: "10086",
                sourceMessageID: oldMsgID,
                contentHash: DeduplicationService.contentHash(text: oldText),
                snippet: oldText,
                rawText: oldText,
                outcome: .notDeal,
                aiReason: "非优惠",
                providerName: "UnitTest"
            )
        ]
        for i in 1...520 {
            let txt = "填充消息 #\(i)"
            bulkLogs.append(ScanLogEntry(
                timestamp: now.addingTimeInterval(Double(i)),
                messageDate: now.addingTimeInterval(Double(i)),
                sourceKind: .wechat,
                sender: "测试群",
                sourceMessageID: "wx:filler:\(i)",
                contentHash: DeduplicationService.contentHash(text: txt),
                snippet: txt,
                rawText: txt,
                outcome: .notDeal,
                aiReason: "非优惠",
                providerName: "UnitTest"
            ))
        }
        let failedMsgID = "messages:failed-retry-me"
        let failedText = "网络超时未分析的银行消息"
        bulkLogs.append(ScanLogEntry(
            timestamp: now.addingTimeInterval(600),
            messageDate: now.addingTimeInterval(600),
            sourceKind: .messages,
            sender: "95555",
            sourceMessageID: failedMsgID,
            contentHash: DeduplicationService.contentHash(text: failedText),
            snippet: failedText,
            rawText: failedText,
            outcome: .failed,
            aiReason: "",
            errorMessage: "timeout",
            providerName: "UnitTest"
        ))
        try await repo.upsertScanLogs(bulkLogs)

        // Verify UI-capped 500-row slice genuinely evicted `oldMsgID`, yet SQLite skip check finds it!
        let uiSlice = try await repo.loadAllScanLogs(limit: 500)
        #expect(uiSlice.count == 500)
        #expect(!uiSlice.contains(where: { $0.sourceMessageID == oldMsgID }))

        let shouldSkipOld = await engine.shouldSkipMessageInSQLite(
            sourceMessageID: oldMsgID,
            text: oldText,
            imagePaths: [],
            rescanMode: .unscannedAndFailed
        )
        #expect(shouldSkipOld == true)

        // `.failed` logs must NOT be skipped in `.unscannedAndFailed` mode.
        let shouldSkipFailed = await engine.shouldSkipMessageInSQLite(
            sourceMessageID: failedMsgID,
            text: failedText,
            imagePaths: [],
            rescanMode: .unscannedAndFailed
        )
        #expect(shouldSkipFailed == false)

        // `.includeNotDeals` does NOT skip `.notDeal` logs, while `.full` never skips anything.
        let shouldSkipOldInIncludeNotDeals = await engine.shouldSkipMessageInSQLite(
            sourceMessageID: oldMsgID,
            text: oldText,
            imagePaths: [],
            rescanMode: .includeNotDeals
        )
        #expect(shouldSkipOldInIncludeNotDeals == false)

        let shouldSkipArchivedDealInIncludeNotDeals = await engine.shouldSkipMessageInSQLite(
            sourceMessageID: "manual:multi-1#0",
            text: "今日两张银行活动海报",
            imagePaths: [storedPath],
            rescanMode: .includeNotDeals
        )
        #expect(shouldSkipArchivedDealInIncludeNotDeals == true)

        let shouldSkipFull = await engine.shouldSkipMessageInSQLite(
            sourceMessageID: "manual:multi-1#0",
            text: "今日两张银行活动海报",
            imagePaths: [storedPath],
            rescanMode: .full
        )
        #expect(shouldSkipFull == false)
    }
}
