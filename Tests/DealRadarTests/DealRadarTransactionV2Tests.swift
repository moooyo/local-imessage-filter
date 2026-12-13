import Foundation
import GRDB
import Testing
@testable import DealRadarCore

@Suite("Transaction Auto-Progress V2 Tests")
struct DealRadarTransactionV2Tests {

    private func makeTempRepository() throws -> (DealRepository, URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("dealradar-txn-v2-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dbURL = dir.appendingPathComponent("dealradar.sqlite")
        let repo = try DealRepository(databaseURL: dbURL)
        return (repo, dir)
    }

    private func makeDate(
        year: Int = 2026,
        month: Int = 5,
        day: Int = 15,
        hour: Int = 14,
        minute: Int = 1,
        second: Int = 59
    ) -> Date {
        var comps = DateComponents()
        comps.year = year
        comps.month = month
        comps.day = day
        comps.hour = hour
        comps.minute = minute
        comps.second = second
        return Calendar.current.date(from: comps)!
    }

    private func makeCampaignDeal(
        issuer: String,
        title: String,
        benefitSummary: String = "达标领 50 元刷卡金",
        target: Double = 1000,
        unit: ProgressUnit = .cny,
        rules: CampaignAutoMatchRules? = nil,
        startDate: Date? = nil,
        expiryDate: Date? = nil
    ) -> DealItem {
        let campaign = CampaignDetails(
            progressUnit: unit,
            currentValue: 0,
            targetValue: target,
            rewardDescription: benefitSummary,
            autoMatchRules: rules
        )
        return DealItem(
            offerKind: .campaign,
            campaign: campaign,
            issuerName: issuer,
            domain: IssuerRegistry.matchKnownIssuer(rawIssuer: issuer)?.domain ?? .bank,
            title: title,
            benefitSummary: benefitSummary,
            startTime: startDate,
            expireTime: expiryDate,
            sender: "95555",
            sourceMessageID: "deal:\(UUID().uuidString)",
            rawText: title
        )
    }

    // MARK: - 1. Expanded Payment Channels (JD Pay, Meituan Pay, Douyin Pay)

    @Test("Extracts jdPay, meituanPay, and douyinPay channels and strips gateway merchant prefixes")
    func extractsExpandedPaymentChannels() {
        let now = makeDate(hour: 10, minute: 30, second: 0)

        let jd = TransactionExtractorService.extract(
            sender: "95555",
            text: "您尾号8848招行信用卡05月15日10:30在京东支付-苹果自营消费人民币199.00元，可用额度42000元。",
            receivedAt: now,
            sourceMessageID: "msg:jdpay-1"
        )
        #expect(jd != nil)
        #expect(jd?.issuerName == "招商银行")
        #expect(jd?.channel == .jdPay)
        #expect(jd?.merchantName == "苹果自营")
        #expect(jd?.amount == 199.00)

        let jdGateway = TransactionExtractorService.extract(
            sender: "95588",
            text: "您尾号6622信用卡5月15日10:30工商银行支出(网银在线-京东超市)88.50元。【工商银行】",
            receivedAt: now,
            sourceMessageID: "msg:jdpay-gateway"
        )
        #expect(jdGateway != nil)
        #expect(jdGateway?.channel == .jdPay)
        #expect(jdGateway?.merchantName == "京东超市")

        let meituan = TransactionExtractorService.extract(
            sender: "95533",
            text: "您尾号3311信用卡05月15日10:30美团支付消费人民币65.00元，商户：美团支付-海底捞。",
            receivedAt: now,
            sourceMessageID: "msg:meituanpay-1"
        )
        #expect(meituan != nil)
        #expect(meituan?.issuerName == "中国建设银行")
        #expect(meituan?.channel == .meituanPay)
        #expect(meituan?.merchantName == "海底捞")

        let douyin = TransactionExtractorService.extract(
            sender: "95566",
            text: "您尾号7799信用卡05月15日10:30通过合众易宝消费人民币120.00元，商户：抖音支付-东方甄选。",
            receivedAt: now,
            sourceMessageID: "msg:douyinpay-1"
        )
        #expect(douyin != nil)
        #expect(douyin?.issuerName == "中国银行")
        #expect(douyin?.channel == .douyinPay)
        #expect(douyin?.merchantName == "东方甄选")
    }

    @Test("Infers default rules for jdPay, meituanPay, and douyinPay and fans out to bank + payment campaigns")
    func infersExpandedChannelsAndFansOut() {
        let now = makeDate(hour: 15, minute: 0, second: 0)
        let bankDeal = makeCampaignDeal(
            issuer: "招商银行",
            title: "招行信用卡使用京东支付满100元返10元"
        )
        let jdDeal = makeCampaignDeal(
            issuer: "京东支付",
            title: "京东支付每周笔笔立减消费满3笔",
            target: 3,
            unit: .count
        )
        let meituanDeal = makeCampaignDeal(
            issuer: "美团支付",
            title: "使用美团支付满50元返5元"
        )
        let douyinDeal = makeCampaignDeal(
            issuer: "抖音支付",
            title: "抖音支付单笔满20元立减"
        )

        #expect(TransactionCampaignMatcher.inferDefaultRules(from: bankDeal.title, progressUnit: .cny).allowedChannels.contains(.jdPay))
        #expect(TransactionCampaignMatcher.inferDefaultRules(from: meituanDeal.title, progressUnit: .cny).allowedChannels.contains(.meituanPay))
        #expect(TransactionCampaignMatcher.inferDefaultRules(from: douyinDeal.title, progressUnit: .cny).allowedChannels.contains(.douyinPay))

        let txn = TransactionExtractorService.extract(
            sender: "95555",
            text: "您尾号8848招行信用卡05月15日15:00在京东支付-京东自营消费人民币150.00元。",
            receivedAt: now,
            sourceMessageID: "msg:fanout-jd"
        )!
        let proposals = TransactionCampaignMatcher.match(
            transaction: txn,
            against: [bankDeal, jdDeal, meituanDeal, douyinDeal],
            userCards: [UserCard(issuerName: "招商银行", cardLast4: "8848", cardKind: .credit)],
            existingMatches: [],
            mode: .autoApply
        )
        let matchedDealIDs = Set(proposals.map(\.dealID))
        #expect(matchedDealIDs == Set([bankDeal.id, jdDeal.id]))
        #expect(proposals.allSatisfy { $0.recommendedStatus == .applied })
    }

    // MARK: - 2. 120s Sliding-Window Merge Across Minute Boundaries

    @Test("Merges paired bank + payment SMS straddling a 2-minute boundary and fans out without double counting")
    func slidingWindowMergeAcrossMinuteBoundary() async throws {
        let (repo, dir) = try makeTempRepository()
        defer { try? FileManager.default.removeItem(at: dir) }

        let card = UserCard(issuerName: "招商银行", cardLast4: "8848", cardKind: .credit, network: "银联")
        try await repo.upsertUserCard(card)

        let bankDeal = makeCampaignDeal(
            issuer: "招商银行",
            title: "招行信用卡本月消费满1000元返30元",
            target: 1000,
            unit: .cny,
            rules: CampaignAutoMatchRules(autoApply: true, allowedCardKinds: [.credit])
        )
        let alipayDeal = makeCampaignDeal(
            issuer: "支付宝",
            title: "支付宝消费达标满500元领红包",
            target: 500,
            unit: .cny,
            rules: CampaignAutoMatchRules(autoApply: true, allowedChannels: [.alipay])
        )
        _ = try await repo.upsertLocalDeal(bankDeal, origin: .localUser)
        _ = try await repo.upsertLocalDeal(alipayDeal, origin: .localUser)

        let service = TransactionIngestionService(repository: repo)

        // Message 1 at 14:01:59 (bank SMS without payment channel keyword)
        let t1 = makeDate(hour: 14, minute: 1, second: 59)
        let msg1 = RawTransactionMessage(
            sender: "95555",
            text: "您尾号8848招行信用卡05月15日14:01消费人民币200.00元，可用额度48000.00元。",
            receivedAt: t1,
            sourceMessageID: "msg:pair-bank",
            rowID: 101
        )

        // Message 2 at 14:02:01 (2 seconds later, crossing the 120s wall-clock boundary, payment-platform SMS with merchant)
        let t2 = makeDate(hour: 14, minute: 2, second: 1)
        let msg2 = RawTransactionMessage(
            sender: "95188",
            text: "【支付宝】您于05月15日14:02在星巴克付款200.00元（招商银行8848）。",
            receivedAt: t2,
            sourceMessageID: "msg:pair-alipay",
            rowID: 102
        )

        let summary = await service.ingestMessagesBatch([msg1, msg2], mode: .autoApply)
        #expect(summary.extractedCount == 2)
        #expect(summary.insertedCount == 1)
        #expect(summary.mergedCount == 1)
        // Bank campaign matched once on msg1; Alipay campaign matched once after enrichment on msg2 — zero double count!
        #expect(summary.appliedMatchCount == 2)

        let storedEvents = try await repo.loadRecentTransactionEvents(limit: 20)
        #expect(storedEvents.count == 1)
        #expect(storedEvents[0].issuerName == "招商银行")
        #expect(storedEvents[0].cardLast4 == "8848")
        #expect(storedEvents[0].channel == .alipay)
        #expect(storedEvents[0].merchantName == "星巴克")

        // Verify matched_card_id column was populated in SQLite
        let storedMatchedCardID: String? = try await repo.dbPool.read { db in
            try String.fetchOne(db, sql: "SELECT matched_card_id FROM transaction_events WHERE id = ?", arguments: [storedEvents[0].id.uuidString])
        }
        #expect(storedMatchedCardID == card.id.uuidString)

        let reloadedBank = await repo.loadDeal(id: bankDeal.id)
        let reloadedAlipay = await repo.loadDeal(id: alipayDeal.id)
        #expect(reloadedBank?.campaign?.currentValue == 200.0)
        #expect(reloadedAlipay?.campaign?.currentValue == 200.0)

        // Verify progress note never leaks raw SMS text
        let progressEvents = reloadedBank?.campaign?.progressEvents ?? []
        #expect(progressEvents.count == 1)
        #expect(progressEvents[0].note.contains("可用额度") == false)
        #expect(progressEvents[0].note.contains("招商银行") == true)
        #expect(await repo.loadLastTransactionRowID() == 102)
    }

    // MARK: - 3. Ambiguity Downgrade: Unknown CardKind & Multi-Card Missing Last4

    @Test("Downgrades unknown SMS cardKind to pendingConfirm instead of silent drop, while still rejecting debit")
    func unknownCardKindDowngradesToPendingConfirm() {
        let now = makeDate(hour: 12, minute: 0, second: 0)
        let creditOnlyDeal = makeCampaignDeal(
            issuer: "招商银行",
            title: "招行信用卡本月满1000元返现",
            rules: CampaignAutoMatchRules(autoApply: true, allowedCardKinds: [.credit])
        )

        // SMS omits "信用卡"/"借记卡" -> cardKind == .unknown
        let unknownKindTxn = TransactionExtractorService.extract(
            sender: "95555",
            text: "您账户8848于05月15日12:00在支付宝-星巴克消费人民币180.00元。",
            receivedAt: now,
            sourceMessageID: "msg:unknown-kind"
        )!
        #expect(unknownKindTxn.cardKind == .unknown)

        // No user cards registered -> NOT silently dropped; downgraded to .pendingConfirm even in .autoApply mode
        let noWalletProposals = TransactionCampaignMatcher.match(
            transaction: unknownKindTxn,
            against: [creditOnlyDeal],
            userCards: [],
            existingMatches: [],
            mode: .autoApply
        )
        #expect(noWalletProposals.count == 1)
        #expect(noWalletProposals[0].recommendedStatus == .pendingConfirm)

        // All registered cards at that bank are debit -> contradicted, so rejected
        let debitOnlyWallet = [UserCard(issuerName: "招商银行", cardLast4: "1111", cardKind: .debit)]
        let contradictedProposals = TransactionCampaignMatcher.match(
            transaction: unknownKindTxn,
            against: [creditOnlyDeal],
            userCards: debitOnlyWallet,
            existingMatches: [],
            mode: .autoApply
        )
        #expect(contradictedProposals.isEmpty)

        // Explicit debit SMS on credit-only campaign -> still rejected
        let explicitDebitTxn = TransactionExtractorService.extract(
            sender: "95555",
            text: "您尾号8848招行借记卡于05月15日12:00消费人民币180.00元，余额5000元。",
            receivedAt: now,
            sourceMessageID: "msg:explicit-debit"
        )!
        #expect(explicitDebitTxn.cardKind == .debit)
        let explicitDebitProposals = TransactionCampaignMatcher.match(
            transaction: explicitDebitTxn,
            against: [creditOnlyDeal],
            userCards: [],
            existingMatches: [],
            mode: .autoApply
        )
        #expect(explicitDebitProposals.isEmpty)
    }

    @Test("Downgrades missing cardLast4 to pendingConfirm when user holds multiple cards at the same bank")
    func multiCardMissingLast4DowngradesToPendingConfirm() {
        let now = makeDate(hour: 16, minute: 0, second: 0)
        let deal = makeCampaignDeal(
            issuer: "招商银行",
            title: "招行信用卡本月消费满1000元",
            rules: CampaignAutoMatchRules(autoApply: true, allowedCardKinds: [.credit])
        )
        let twoCards = [
            UserCard(issuerName: "招商银行", cardLast4: "8848", cardKind: .credit),
            UserCard(issuerName: "招商银行", cardLast4: "6622", cardKind: .credit)
        ]

        // SMS has credit cardKind & bank issuer, but no cardLast4
        let noLast4Txn = TransactionExtractorService.extract(
            sender: "95555",
            text: "您的招行信用卡05月15日16:00在支付宝-星巴克消费人民币300.00元。",
            receivedAt: now,
            sourceMessageID: "msg:no-last4"
        )!
        #expect(noLast4Txn.cardLast4 == nil)

        let proposals = TransactionCampaignMatcher.match(
            transaction: noLast4Txn,
            against: [deal],
            userCards: twoCards,
            existingMatches: [],
            mode: .autoApply
        )
        #expect(proposals.count == 1)
        #expect(proposals[0].recommendedStatus == .pendingConfirm)
    }

    // MARK: - 4. Historical Backfill Idempotency & Re-Evaluation After Rule/Card Edit

    @Test("Historical backfill is idempotent and reEvaluateRecentTransactions picks up newly added campaigns")
    func backfillIdempotencyAndRuleReEvaluation() async throws {
        let (repo, dir) = try makeTempRepository()
        defer { try? FileManager.default.removeItem(at: dir) }

        let service = TransactionIngestionService(repository: repo)
        let recentDate = Date().addingTimeInterval(-3600)

        let msg = RawTransactionMessage(
            sender: "95555",
            text: "您尾号8848招行信用卡今日在美团支付-瑞幸咖啡消费人民币35.00元。",
            receivedAt: recentDate,
            sourceMessageID: "msg:backfill-1",
            rowID: 500
        )

        // 1. Ingest before any campaign exists
        let first = await service.ingestMessagesBatch([msg], mode: .pendingConfirm)
        #expect(first.insertedCount == 1)
        #expect(first.totalProposalCount == 0)

        // 2. Repeat backfill with same message -> 100% idempotent
        let repeatRun = await service.ingestMessagesBatch([msg], mode: .pendingConfirm)
        #expect(repeatRun.insertedCount == 0)
        #expect(repeatRun.mergedCount == 0)

        // 3. Now add a campaign targeting Meituan Pay and re-evaluate local transactions
        let meituanDeal = makeCampaignDeal(
            issuer: "美团支付",
            title: "美团支付满20元笔笔返现",
            target: 5,
            unit: .count,
            rules: CampaignAutoMatchRules(autoApply: false, allowedChannels: [.meituanPay], minSingleAmount: 20)
        )
        _ = try await repo.upsertLocalDeal(meituanDeal, origin: .localUser)

        let reeval = await service.reEvaluateRecentTransactions(days: 7, targetDealID: meituanDeal.id, mode: .pendingConfirm)
        #expect(reeval.pendingMatchCount == 1)

        // 4. Re-evaluating again must not duplicate the pending match
        let reevalAgain = await service.reEvaluateRecentTransactions(days: 7, targetDealID: meituanDeal.id, mode: .pendingConfirm)
        #expect(reevalAgain.totalProposalCount == 0)
    }

    // MARK: - 5. Persisted AppSettings.transactionAutoProgressMode

    @Test("AppSettings persists transactionAutoProgressMode and defaults to pendingConfirm on legacy JSON")
    func settingsTransactionAutoProgressModeRoundTrip() async throws {
        let (repo, dir) = try makeTempRepository()
        defer { try? FileManager.default.removeItem(at: dir) }

        var s = AppSettings()
        #expect(s.transactionAutoProgressMode == .pendingConfirm)

        s.transactionAutoProgressMode = .autoApply
        try await repo.saveSettings(s)

        let loaded = repo.loadSettingsSync()
        #expect(loaded.transactionAutoProgressMode == .autoApply)

        // Decode minimal JSON lacking the key -> defaults safely to .pendingConfirm
        let legacyDecoded = try JSONDecoder().decode(AppSettings.self, from: Data("{}".utf8))
        #expect(legacyDecoded.transactionAutoProgressMode == .pendingConfirm)
    }
}
