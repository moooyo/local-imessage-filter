import Foundation
import SQLite3
import Testing
@testable import DealRadarAI
@testable import DealRadarCore
@testable import DealRadarMacIngestion
@testable import DealRadarWebIngestion

@Suite("DealRadar P0 Architecture & Eval Suite")
struct DealRadarP0ArchitectureTests {

    // MARK: - 1. MessagesReaderService Batched Attachments & Async Fetch

    @Test("MessagesReaderService batch-loads attachments across >500 rows without N+1 loss")
    func messagesReaderBatchedAttachments() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("dealradar-chatdb-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let img1 = tempDir.appendingPathComponent("poster1.png")
        let img2 = tempDir.appendingPathComponent("poster2.jpg")
        let pdfFile = tempDir.appendingPathComponent("bill.pdf")
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: img1)
        try Data([0xFF, 0xD8, 0xFF]).write(to: img2)
        try Data("pdf".utf8).write(to: pdfFile)

        let dbURL = tempDir.appendingPathComponent("chat.db")
        var db: OpaquePointer?
        #expect(sqlite3_open_v2(dbURL.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK)
        defer { if let db { sqlite3_close(db) } }

        let schema = """
        CREATE TABLE handle (ROWID INTEGER PRIMARY KEY, id TEXT);
        CREATE TABLE message (
            ROWID INTEGER PRIMARY KEY,
            guid TEXT,
            handle_id INTEGER,
            text TEXT,
            attributedBody BLOB,
            date INTEGER,
            is_from_me INTEGER,
            associated_message_type INTEGER
        );
        CREATE TABLE attachment (ROWID INTEGER PRIMARY KEY, filename TEXT, mime_type TEXT);
        CREATE TABLE message_attachment_join (message_id INTEGER, attachment_id INTEGER);
        INSERT INTO handle (ROWID, id) VALUES (1, '95555');
        INSERT INTO attachment (ROWID, filename, mime_type) VALUES
            (1, '\(img1.path)', 'image/png'),
            (2, '\(img2.path)', 'image/jpeg'),
            (3, '\(pdfFile.path)', 'application/pdf'),
            (4, '\(tempDir.appendingPathComponent("missing.png").path)', 'image/png');
        """
        #expect(sqlite3_exec(db, schema, nil, nil, nil) == SQLITE_OK)

        let baseNS = MessagesReaderService.appleNanoseconds(from: Date())
        #expect(sqlite3_exec(db, "BEGIN IMMEDIATE;", nil, nil, nil) == SQLITE_OK)
        // Insert 560 rows so batching spans multiple 500-row chunks.
        for i in 1...560 {
            let text = (i == 550) ? "" : "【招商银行】测试短信 #\(i)"
            let sql = "INSERT INTO message (ROWID, guid, handle_id, text, date, is_from_me, associated_message_type) VALUES (\(i), 'g-\(i)', 1, '\(text)', \(baseNS + Int64(i)), 0, 0);"
            #expect(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
        }
        // Attach two images + one PDF + one missing file to row 10, and one image to image-only row 550 (second chunk).
        let joins = """
        INSERT INTO message_attachment_join (message_id, attachment_id) VALUES
            (10, 1), (10, 2), (10, 3), (10, 4),
            (550, 1);
        COMMIT;
        """
        #expect(sqlite3_exec(db, joins, nil, nil, nil) == SQLITE_OK)

        let reader = MessagesReaderService(chatDBURL: dbURL)
        let messages = try await reader.fetchMessagesAsync(afterRowID: 0, limit: 600)
        #expect(messages.count == 560)

        let row10 = messages.first(where: { $0.rowID == 10 })
        #expect(row10?.attachmentPaths.count == 2)
        #expect(row10?.attachmentPaths.contains(img1.path) == true)
        #expect(row10?.attachmentPaths.contains(img2.path) == true)

        let row550 = messages.first(where: { $0.rowID == 550 })
        #expect(row550?.text.isEmpty == true)
        #expect(row550?.attachmentPaths == [img1.path])
    }

    // MARK: - 2. Unified DealIngestionPipeline

    @Test("DealIngestionPipeline inserts deal, auto-completes matching campaign, and schedules reminder")
    func ingestionPipelineAutoCompletesCampaign() {
        let now = Date()
        let activeCampaign = DealItem(
            offerKind: .campaign,
            campaign: CampaignDetails(
                recurrence: .monthly,
                progressUnit: .cny,
                currentValue: 12_000,
                targetValue: 20_000,
                rewardDescription: "50元微信立减金"
            ),
            issuerName: "兴业银行",
            domain: .bank,
            title: "兴业月月刷消费达标",
            benefitSummary: "满2万得50元立减金",
            lifecycle: .campaign(.inProgress),
            sourceMessageID: "messages:1001",
            contentHash: "camp-1001",
            rawText: "兴业银行月月刷累计消费满20000元得50元微信立减金",
            discoveredAt: now.addingTimeInterval(-3 * 86_400)
        )

        var deals = [activeCampaign]
        let input = DealAnalysisInput(
            sender: "95561",
            text: "【兴业银行】恭喜您在兴业月月刷活动已达标，赠您50元微信立减金券码 CIB5088",
            receivedAt: now,
            sourceKind: .messages,
            sourceMessageID: "messages:1002"
        )
        let analysis = DealAnalysisResult(
            isDeal: true,
            offerKind: .reward,
            campaignDetails: nil,
            isCompletionNotice: true,
            completedCampaignHint: "兴业月月刷",
            confidence: 0.95,
            reason: "达标领券通知",
            issuerName: "兴业银行",
            domain: .bank,
            title: "50元微信立减金",
            benefitSummary: "50元立减金",
            conditions: [],
            startTime: nil,
            expireTime: now.addingTimeInterval(7 * 86_400),
            rawTimeText: "7天内有效",
            actionEntries: [ActionEntry(kind: .couponCode, label: "优惠码", value: "CIB5088")],
            needsReview: false,
            ocrText: "",
            providerName: "Test"
        )

        let outcome = DealIngestionPipeline.ingest(
            result: analysis,
            input: input,
            persistedImagePaths: [],
            deals: &deals,
            duplicateHandling: .autoMerge,
            notifyUser: true,
            now: now
        )

        if case .inserted(let inserted) = outcome.action {
            #expect(inserted.title == "50元微信立减金")
        } else {
            Issue.record("Expected .inserted action")
        }
        #expect(outcome.shouldNotifyNewDeal == true)
        #expect(outcome.dealToScheduleReminder != nil)
        #expect(outcome.autoCompletedCampaign?.id == activeCampaign.id)

        let updatedCampaign = deals.first(where: { $0.id == activeCampaign.id })
        #expect(updatedCampaign?.isDone == true)
        #expect(updatedCampaign?.campaignLifecycle == .completed)
        #expect(updatedCampaign?.campaign?.currentValue == 20_000)
        #expect(updatedCampaign?.campaign?.linkedRewardDealIDs.count == 1)
    }

    @Test("DealIngestionPipeline respects reportDuplicate vs autoMerge and preserves user progress")
    func ingestionPipelineDuplicatePolicies() {
        let now = Date()
        let existing = DealItem(
            offerKind: .campaign,
            campaign: CampaignDetails(
                recurrence: .oneTime,
                progressUnit: .cny,
                currentValue: 8_000,
                targetValue: 10_000,
                rewardDescription: "30元刷卡金"
            ),
            issuerName: "招商银行",
            domain: .bank,
            title: "招行消费满1万返30元",
            benefitSummary: "满1万返30",
            expireTime: now.addingTimeInterval(10 * 86_400),
            lifecycle: .campaign(.inProgress),
            sourceMessageID: "messages:500",
            contentHash: "hash-500",
            rawText: "招商银行消费满1万元返30元刷卡金",
            discoveredAt: now
        )

        let input = DealAnalysisInput(
            sender: "95555",
            text: "招商银行消费满1万元返30元刷卡金",
            receivedAt: now,
            sourceKind: .messages,
            sourceMessageID: "messages:500"
        )
        let analysis = DealAnalysisResult(
            isDeal: true,
            offerKind: .campaign,
            campaignDetails: CampaignDetails(
                recurrence: .oneTime,
                progressUnit: .cny,
                currentValue: 0,
                targetValue: 10_000,
                rewardDescription: "30元刷卡金（更新版）"
            ),
            suggestedCampaignLifecycle: .pendingEnrollment,
            isCompletionNotice: false,
            completedCampaignHint: "",
            confidence: 0.92,
            reason: "重新分析",
            issuerName: "招商银行",
            domain: .bank,
            title: "招行消费满1万返30元",
            benefitSummary: "满1万返30元刷卡金",
            conditions: [],
            startTime: nil,
            expireTime: now.addingTimeInterval(10 * 86_400),
            rawTimeText: "",
            actionEntries: [],
            needsReview: false,
            ocrText: "",
            providerName: "Test"
        )

        var reportDeals = [existing]
        let reportOutcome = DealIngestionPipeline.ingest(
            result: analysis,
            input: input,
            persistedImagePaths: [],
            deals: &reportDeals,
            duplicateHandling: .reportDuplicate,
            now: now
        )
        if case .duplicateFound(let matched, _) = reportOutcome.action {
            #expect(matched.id == existing.id)
        } else {
            Issue.record("Expected .duplicateFound when duplicateHandling is .reportDuplicate")
        }

        var mergeDeals = [existing]
        let mergeOutcome = DealIngestionPipeline.ingest(
            result: analysis,
            input: input,
            persistedImagePaths: [],
            deals: &mergeDeals,
            duplicateHandling: .autoMerge,
            now: now
        )
        if case .updatedExact(let updated) = mergeOutcome.action {
            #expect(updated.campaign?.currentValue == 8_000)
            #expect(updated.campaignLifecycle == .inProgress)
            #expect(updated.benefitSummary == "满1万返30元刷卡金")
        } else {
            Issue.record("Expected .updatedExact when duplicateHandling is .autoMerge")
        }
    }

    // MARK: - 3. Security & Context Window Hardening

    @Test("URLMetadataService blocks SSRF private/loopback/metadata hosts and non-HTTP schemes")
    func ssrfGuardMatrix() {
        let unsafeURLs = [
            "file:///etc/passwd",
            "javascript:alert(1)",
            "http://localhost:8080/admin",
            "http://127.0.0.1/secret",
            "http://10.0.0.238/",
            "http://192.168.1.1/router",
            "http://172.16.0.5/internal",
            "http://169.254.169.254/latest/meta-data/",
            "http://[::1]:11434/api",
            "http://[::ffff:127.0.0.1]/admin",
            "http://[::ffff:169.254.169.254]/latest/meta-data/",
            "http://0177.0.0.1/secret",
            "http://0x7f000001/secret",
            "http://2130706433/secret",
            "http://127.1/secret",
            "http://localhost./admin",
            "http://my-mac.local.:3000/",
            "http://[fe90::1]/link-local",
            "http://[fc00::1]/ula",
            "http://my-mac.local:3000/"
        ]
        for raw in unsafeURLs {
            let url = URL(string: raw)!
            #expect(URLMetadataService.isSafeExternalURL(url) == false, "Should block unsafe URL: \(raw)")
        }

        let safeURLs = [
            "https://cmbchina.com/promo",
            "https://dpurl.cn/demo88",
            "http://95559.com.cn/activity",
            "https://fcm.googleapis.com/fcm/send",
            "https://fdic.gov/resources"
        ]
        for raw in safeURLs {
            let url = URL(string: raw)!
            #expect(URLMetadataService.isSafeExternalURL(url) == true, "Should allow public URL: \(raw)")
        }
    }

    @Test("MessagesReaderService.fetchMessagePage advances maxScannedRowID past 120 empty/audio rows without livelock")
    func messagesReaderCursorDoesNotLivelockOnEmptyRows() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("dealradar-cursor-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let dbURL = tempDir.appendingPathComponent("chat.db")
        var db: OpaquePointer?
        #expect(sqlite3_open_v2(dbURL.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK)
        defer { if let db { sqlite3_close(db) } }

        let schema = """
        CREATE TABLE handle (ROWID INTEGER PRIMARY KEY, id TEXT);
        CREATE TABLE message (ROWID INTEGER PRIMARY KEY, guid TEXT, handle_id INTEGER, text TEXT, attributedBody BLOB, date INTEGER, is_from_me INTEGER, associated_message_type INTEGER);
        CREATE TABLE attachment (ROWID INTEGER PRIMARY KEY, filename TEXT, mime_type TEXT);
        CREATE TABLE message_attachment_join (message_id INTEGER, attachment_id INTEGER);
        INSERT INTO handle (ROWID, id) VALUES (1, '95555');
        """
        #expect(sqlite3_exec(db, schema, nil, nil, nil) == SQLITE_OK)
        let baseNS = MessagesReaderService.appleNanoseconds(from: Date())
        for i in 1...120 {
            let sql = "INSERT INTO message (ROWID, guid, handle_id, text, date, is_from_me, associated_message_type) VALUES (\(i), 'empty-\(i)', 1, '', \(baseNS + Int64(i)), 0, 0);"
            #expect(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
        }
        let realSQL = "INSERT INTO message (ROWID, guid, handle_id, text, date, is_from_me, associated_message_type) VALUES (121, 'real-121', 1, '【招商银行】满100减30', \(baseNS + 121), 0, 0);"
        #expect(sqlite3_exec(db, realSQL, nil, nil, nil) == SQLITE_OK)

        let reader = MessagesReaderService(chatDBURL: dbURL)
        let page1 = try reader.fetchMessagePage(afterRowID: 0, limit: 100)
        #expect(page1.messages.isEmpty)
        #expect(page1.rawRowCount == 100)
        #expect(page1.maxScannedRowID == 100)

        let page2 = try reader.fetchMessagePage(afterRowID: page1.maxScannedRowID, limit: 100)
        #expect(page2.rawRowCount == 21)
        #expect(page2.maxScannedRowID == 121)
        #expect(page2.messages.count == 1)
        #expect(page2.messages[0].rowID == 121)
    }

    @Test("Gemini endpoint URL never leaks API key in query string")
    func geminiEndpointHasNoQueryKey() {
        let url = CloudHTTPTransport.buildGeminiEndpointURL(
            baseURL: "https://generativelanguage.googleapis.com/",
            model: "gemini-2.5-flash"
        )
        #expect(url?.absoluteString == "https://generativelanguage.googleapis.com/v1beta/models/gemini-2.5-flash:generateContent")
        #expect(url?.query == nil)
    }

    @Test("OCR truncation enforces context budget while preserving head and tail cues")
    func ocrTruncationPreservesHeadAndTail() {
        let head = "【中国农业银行】消费进阶享多倍福气值"
        let filler = String(repeating: "活动细则条款说明文字", count: 400)
        let tail = "活动截止至2026年12月31日"
        let longOCR = "\(head)\n\(filler)\n\(tail)"

        let truncated = OfferPromptBuilder.truncateOCRText(longOCR, maxChars: 600)
        #expect(truncated.count <= 600)
        #expect(truncated.hasPrefix(head))
        #expect(truncated.hasSuffix(tail))
        #expect(truncated.contains("中间内容已省略"))
    }

    // MARK: - 4. Desensitized Eval Regression Corpus

    @Test("Eval corpus: net-incremental-value, phishing, retail payment, and offer-kind guardrails")
    func deterministicEvalCorpus() {
        // Points-burn hard negatives (must reject)
        let pointsBurnNegatives = [
            "【中国银行】信用卡积分抵现，单笔最高抵扣20元，积分当钱花",
            "【招商银行】4800积分可兑换品牌大米一袋，数量有限先到先得",
            "【建设银行】1000积分抵1元，结账时直接积分抵扣"
        ]
        for sample in pointsBurnNegatives {
            #expect(OfferGuardPredicates.isRoutinePointsBurnPromo(sourceText: sample) == true, "Expected reject: \(sample)")
        }

        // Points-burn hard positives (must preserve)
        let pointsBurnPositives = [
            "【中国国航】您的12000里程即将到期，请于本月底前及时兑换以免清零",
            "【招商银行】积分兑换航空里程限时加赠50%，最高额外送10000里程",
            "【建设银行】6积分兑地铁乘车券，乘车满10笔享返现20元",
            "【中信银行】积分抵现再送10元微信立减金"
        ]
        for sample in pointsBurnPositives {
            #expect(OfferGuardPredicates.isRoutinePointsBurnPromo(sourceText: sample) == false, "Expected preserve: \(sample)")
        }

        // Retail-to-payment misattribution negatives
        #expect(OfferGuardPredicates.isUnbackedRetailPaymentAttribution(
            issuer: "京东支付",
            sourceText: "【京东买药】春季囤药节，感冒药满99减20"
        ) == true)
        #expect(OfferGuardPredicates.isUnbackedRetailPaymentAttribution(
            issuer: "京东支付",
            sourceText: "【京东支付】绑卡付款立减15元，名额有限"
        ) == false)

        // Phishing / anonymous issuer negatives
        for suspicious in ["", "用户通知", "品兑好货", "积分通知", "未知机构"] {
            #expect(OfferGuardPredicates.isGenericOrSuspiciousIssuer(suspicious) == true)
        }
        #expect(OfferGuardPredicates.isGenericOrSuspiciousIssuer("中国农业银行") == false)

        // Campaign vs Reward normalization
        #expect(OfferCampaignParser.shouldNormalizeCampaignToReward(
            sourceText: "【美国运通】您已满足超然5万档条件，点击领取50元星巴克券",
            hasDirectRedeemCode: false,
            isCompletionNotice: true,
            targetValue: 0,
            tiersCount: 0
        ) == true)
        #expect(OfferCampaignParser.shouldNormalizeCampaignToReward(
            sourceText: "【中国农业银行】点击报名后累计消费满20000元返50元刷卡金",
            hasDirectRedeemCode: false,
            isCompletionNotice: false,
            targetValue: 20_000,
            tiersCount: 0
        ) == false)
    }
}
