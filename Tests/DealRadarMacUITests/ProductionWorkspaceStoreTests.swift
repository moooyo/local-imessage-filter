import DealRadarAI
import DealRadarCore
import DealRadarMacEngine
import DealRadarMacUI
import Foundation
import XCTest

private final class StubProductionAITransport: AIInferenceTransport, @unchecked Sendable {
    let discoverJSON: String

    init(discoverJSON: String) {
        self.discoverJSON = discoverJSON
    }

    func probeHealth() async -> OMLXHealthStatus {
        .ready(loadedModels: ["Qwen3.5-4B-8bit"])
    }

    func send(_ request: AIChatRequest) async throws -> AIChatResponse {
        switch request.schemaName {
        case "discover_offers":
            return AIChatResponse(content: discoverJSON)
        case "fact_gate":
            return AIChatResponse(content: #"{"hasFact":false}"#)
        case "fit_predicate":
            return AIChatResponse(content: #"{"clauses":[],"exclusions":[],"hasUnmodeledCondition":false}"#)
        case "offer_summary":
            return AIChatResponse(content: "- 核心收益：满 100 减 20\n- 参与方式：微信支付")
        default:
            return AIChatResponse(content: "{}")
        }
    }
}

private final class StubNotificationClient: NotificationCenterClient, @unchecked Sendable {
    private var scheduled: [ScheduledReminder] = []

    func pendingRequests() async -> [PendingNotificationSnapshot] {
        scheduled.map {
            PendingNotificationSnapshot(
                identifier: $0.stableID,
                title: $0.title,
                body: $0.body,
                fireDate: $0.fireDate,
                isMustGrab: $0.isMustGrab
            )
        }
    }

    func removePendingRequests(withIdentifiers identifiers: [String]) async {
        let drop = Set(identifiers)
        scheduled.removeAll { drop.contains($0.stableID) }
    }

    func schedule(_ reminder: ScheduledReminder) async throws {
        scheduled.removeAll { $0.stableID == reminder.stableID }
        scheduled.append(reminder)
    }
}

@MainActor
final class ProductionWorkspaceStoreTests: XCTestCase {
    private func makeTempRoot() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("rf-prod-ui-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: url)
        }
        return url
    }

    func testProductionOnDiskLibraryBootsEmptyAndPersistsAcrossReopen() throws {
        let root = try makeTempRoot()
        let defaults = UserDefaults(suiteName: "rf.test.\(UUID().uuidString)")!

        let store = try WorkspaceStore.production(
            libraryRoot: root,
            notificationClient: StubNotificationClient(),
            defaults: defaults,
            useSystemKeychain: false
        )
        XCTAssertFalse(store.isSyntheticPreview)
        XCTAssertTrue(store.isEmptyLibrary)

        // Empty library shows no empty bank, payment-platform, or airline sidebar items.
        let initialGroups = store.institutionGroups()
        XCTAssertTrue(initialGroups.isEmpty)

        // Create a real bank card + manual offer + track it, then reopen a fresh store from the same SQLite directory.
        let holding = try store.createManualHolding(
            kind: .card,
            institution: "招商银行",
            name: "经典白金卡",
            network: .unionpay,
            tier: .platinum,
            cardType: .credit,
            last4: "8812",
            region: "中国内地"
        )
        let offer = try store.createManualOffer(
            issuer: "招商银行",
            title: "十元风暴冬日加赠",
            benefit: "满 500 返 50",
            category: .taskCampaign,
            deadline: "2027-01-31",
            cadence: "当期 1 次",
            path: "掌上生活 App 搜索「十元风暴」",
            notes: "手动录入测试"
        )
        _ = store.toggleTracking(offerId: offer.id)

        // Dynamic sidebar now derives 招商银行 from the user's real holding!
        let updatedGroups = store.institutionGroups()
        XCTAssertEqual(updatedGroups.first(where: { $0.id == "banks" })?.items.map(\.key), ["cmb"])

        let reopened = try WorkspaceStore.production(
            libraryRoot: root,
            notificationClient: StubNotificationClient(),
            defaults: defaults,
            useSystemKeychain: false
        )
        XCTAssertFalse(reopened.isEmptyLibrary)
        XCTAssertEqual(reopened.holdings.map(\.id), [holding.id])
        XCTAssertTrue(reopened.filteredDiscoveryOffers().contains(where: { $0.id == offer.id }))
        XCTAssertTrue(reopened.filteredTrackedCampaigns().contains(where: { $0.id == offer.id }))
    }

    func testProductionManualAIRecognitionRunsRealOrchestratorAndPersistsPosterAndOffer() async throws {
        let root = try makeTempRoot()
        let defaults = UserDefaults(suiteName: "rf.test.\(UUID().uuidString)")!
        let discoverPayload = """
        [
          {
            "issuer": "微信支付",
            "title": "周末商超随机立减",
            "benefit": "单笔满 50 减 10",
            "category": "direct_discount",
            "audience": "all",
            "cadence": "每周末 1 次",
            "deadline": "2027-01-15",
            "path": "微信支付小程序报名"
          }
        ]
        """

        let transport = StubProductionAITransport(discoverJSON: discoverPayload)
        let notifClient = StubNotificationClient()
        let store = try WorkspaceStore.production(
            libraryRoot: root,
            transport: transport,
            notificationClient: notifClient,
            defaults: defaults,
            useSystemKeychain: false
        )

        let pngBytes = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        let outcome = try await store.recognizeManualInputWithAI(
            text: "微信支付周末商超单笔满50减10，截止2027-01-15，https://pay.weixin.example/weekend-mart",
            imageData: pngBytes,
            imageExtension: "png"
        )
        XCTAssertFalse(outcome.queuedOffline)
        XCTAssertEqual(outcome.discoveredOfferIds.count, 1)
        XCTAssertNotNil(outcome.storedImageHash)

        let offerID = try XCTUnwrap(outcome.discoveredOfferIds.first)
        let detail = try XCTUnwrap(store.offerDetail(offerId: offerID))
        XCTAssertEqual(detail.offer.title, "周末商超随机立减")
        XCTAssertEqual(detail.offer.benefit, "单笔满 50 减 10")

        // Generate real on-demand AI summary via PipelineOrchestrator.
        let summarized = try await store.generateRealAISummary(for: offerID)
        XCTAssertTrue(summarized.aiSummaryMarkdown?.contains("满 100 减 20") == true)

        // Export library JSON & Markdown cleanly.
        XCTAssertTrue(store.exportLibraryJSON().contains("周末商超随机立减"))
        XCTAssertTrue(store.exportLibraryMarkdown().contains("周末商超随机立减"))

        // Reconcile notifications via real NotificationReconciler.
        let reconcile = await store.runtime?.reconcileNotifications()
        XCTAssertNotNil(reconcile)
    }

    func testDiscoveryMultiSelectIntersectsDimensionsWithoutRestrictingGlobalSearch() throws {
        let store = WorkspaceStore(container: try DatabaseContainer(inMemory: true))
        let offerA = try store.createManualOffer(issuer: "微信支付", title: "样例 饮品优惠", benefit: "立减", category: .directDiscount, deadline: nil, cadence: nil, path: nil, notes: nil)
        let offerB = try store.createManualOffer(issuer: "支付宝", title: "样例 出行奖励", benefit: "赠积分", category: .pointsBonus, deadline: nil, cadence: nil, path: nil, notes: nil)
        let offerC = try store.createManualOffer(issuer: "银联", title: "样例 消费任务", benefit: "赠券", category: .taskCampaign, deadline: nil, cadence: nil, path: nil, notes: nil)

        store.selectedIssuerFilters = ["wechatpay", "alipay"]
        store.selectedCategoryFilters = [.directDiscount, .pointsBonus]
        store.discoveryFitMode = .all
        XCTAssertEqual(Set(store.filteredDiscoveryOffers().map(\.id)), [offerA.id, offerB.id])

        _ = store.toggleFavorite(offerId: offerA.id)
        store.discoveryScope = .favorites
        XCTAssertEqual(store.filteredDiscoveryOffers().map(\.id), [offerA.id])
        store.globalSearchQuery = "样例"
        XCTAssertEqual(Set(store.globalSearchResults.offers.map(\.offer.id)), [offerA.id, offerB.id, offerC.id])
        XCTAssertEqual(store.discoveryScope, .favorites)
        XCTAssertEqual(store.filteredDiscoveryOffers().map(\.id), [offerA.id])

        store.openOffer(id: offerC.id, fromTitle: "全局搜索")
        XCTAssertNil(store.globalSearchQuery)
        store.navigateBack()
        XCTAssertEqual(store.globalSearchQuery, "样例")
        store.endGlobalSearch()
        XCTAssertNil(store.globalSearchQuery)
        XCTAssertEqual(store.filteredDiscoveryOffers().map(\.id), [offerA.id])
    }

    func testSwitchingPrimarySpacesReturnsToTheRootWithoutAddingBackHistory() throws {
        let store = WorkspaceStore(container: try DatabaseContainer(inMemory: true))
        store.openSpace(.tracking)
        XCTAssertEqual(store.activeSpace, .tracking)
        XCTAssertFalse(store.canNavigateBack)

        store.openInstitution("cmb")
        XCTAssertTrue(store.canNavigateBack)
        store.navigateBack()
        XCTAssertEqual(store.activeSpace, .tracking)

        store.openInstitution("ccb")
        store.globalSearchQuery = "previous search"
        store.openSpace(.wallet)
        XCTAssertEqual(store.activeSpace, .wallet)
        XCTAssertFalse(store.canNavigateBack)
        XCTAssertFalse(store.isGlobalSearch)
        XCTAssertNil(store.globalSearchQuery)
    }

    func testReanalysisIncludesEndDateButExcludesFollowingMidnight() throws {
        let container = try DatabaseContainer(inMemory: true)
        let sources = SourceRepository(container: container)
        let calendar = Calendar.current
        let start = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 18)))
        let nextDay = try XCTUnwrap(calendar.date(byAdding: .day, value: 1, to: start))
        for (id, receivedAt) in [("inside", nextDay.addingTimeInterval(-1)), ("outside", nextDay)] {
            try sources.captureSource(SourceRecord(
                id: id, kind: .messages, streamKey: "fixture",
                receivedAt: ISO8601Timestamp.string(from: receivedAt), discoverStatus: .done, factStatus: .done
            ))
        }
        let store = WorkspaceStore(container: container)
        XCTAssertEqual(try store.requeueSourcesInDateRange(from: start, to: start), 1)
        XCTAssertEqual(try sources.fetchPendingSources().map(\.id), ["inside"])
    }

    func testEntryPresentationModeClassifiesAllFourRealTypesWithoutFabricatingQR() {
        XCTAssertEqual(
            EntryPresentationMode.classify(OfferEntry(label: "打开报名页", kind: .url, value: "https://example.invalid/enroll", purpose: .enrollment)),
            .webURL
        )
        XCTAssertEqual(
            EntryPresentationMode.classify(OfferEntry(label: "复制小程序码", kind: .url, value: "#小程序://掌上生活/活动/123", purpose: .enrollment)),
            .miniProgramJumpCode
        )
        XCTAssertEqual(
            EntryPresentationMode.classify(OfferEntry(label: "扫码报名", kind: .url, value: "poster", purpose: .enrollment, fromPoster: true)),
            .posterSunCode
        )
        XCTAssertEqual(
            EntryPresentationMode.classify(OfferEntry(label: "复制口令", kind: .passphrase, value: "周五餐饮", purpose: .enrollment)),
            .appPassphrase
        )
    }

    func testSidebarAndWalletAutoGroupDiscoveredBanksPaymentPlatformsAndAirlinesWithoutManualHoldings() throws {
        let container = try DatabaseContainer(inMemory: true)
        let store = WorkspaceStore(container: container)
        XCTAssertTrue(store.holdings.isEmpty)

        // Discovered offers (including non-manual AI offers when catalogInitialized == false)
        // for known banks (>=5 offers => standalone), app-suffixed bank variants, low-count open-world bank (<5 => folded into 「其他银行」),
        // payment platforms, and airline — with ZERO manual holdings created!
        let offerRepo = OfferRepository(container: container)
        for idx in 1...WorkspaceBankGrouping.minStandaloneOfferCount {
            _ = try offerRepo.insertOffer(OfferRecord(
                id: "ai-cmb-\(idx)", issuer: "招商银行", title: "周五满100减20 #\(idx)", benefit: "满100减20",
                category: .directDiscount, deadline: "2027-01-31", publishedAt: "2026-12-18T00:00:00Z", isManual: false
            ))
            _ = try offerRepo.insertOffer(OfferRecord(
                id: "ai-citic-app-\(idx)", issuer: "中信银行（动卡空间）", title: "9分享兑 #\(idx)", benefit: "9积分兑饮品",
                category: .pointsBonus, deadline: "2027-01-31", publishedAt: "2026-12-18T00:00:00Z", isManual: false
            ))
            _ = try offerRepo.insertOffer(OfferRecord(
                id: "ai-abc-app-\(idx)", issuer: "农业银行掌银", title: "月月返现 #\(idx)", benefit: "满100返10",
                category: .taskCampaign, deadline: "2027-01-31", publishedAt: "2026-12-18T00:00:00Z", isManual: false
            ))
        }
        _ = try store.createManualOffer(issuer: "江苏银行", title: "苏银满50减10", benefit: "满50减10", category: .directDiscount, deadline: "2027-01-31", cadence: nil, path: nil, notes: nil)
        _ = try store.createManualOffer(issuer: "京东支付", title: "周末立减", benefit: "满20减5", category: .directDiscount, deadline: "2027-01-31", cadence: nil, path: nil, notes: nil)
        _ = try store.createManualOffer(issuer: "华为支付", title: "首绑立减", benefit: "立减8元", category: .directDiscount, deadline: "2027-01-31", cadence: nil, path: nil, notes: nil)
        _ = try store.createManualOffer(issuer: "中国国航", title: "冬日加赠里程", benefit: "加赠500里程", category: .pointsBonus, deadline: "2027-01-31", cadence: nil, path: nil, notes: nil)
        store.reload()

        // Non-manual AI offers are visible in Discovery without requiring manual card setup.
        XCTAssertTrue(store.filteredDiscoveryOffers().contains(where: { $0.offer.id == "ai-cmb-1" }))

        let groups = store.institutionGroups()
        let bankItems = groups.first(where: { $0.id == "banks" })?.items ?? []
        XCTAssertTrue(bankItems.contains(where: { $0.key == "cmb" && $0.name == "招商银行" }))
        XCTAssertTrue(bankItems.contains(where: { $0.key == "citic" && $0.name == "中信银行" }))
        XCTAssertTrue(bankItems.contains(where: { $0.key == "abc" && $0.name == "中国农业银行" }))
        XCTAssertFalse(bankItems.contains(where: { $0.name.contains("动卡空间") || $0.name.contains("掌银") }))
        // Low-count unheld bank folds into 「其他银行」 instead of cluttering the sidebar.
        XCTAssertFalse(bankItems.contains(where: { $0.name == "江苏银行" }))
        XCTAssertTrue(bankItems.contains(where: { $0.key == WorkspaceBankGrouping.otherBankKey && $0.name == "其他银行" && $0.offerCount == 1 }))

        let paymentItems = groups.first(where: { $0.id == "payments" })?.items ?? []
        XCTAssertTrue(paymentItems.contains(where: { $0.key == "jdpay" && $0.name == "京东支付" }))
        XCTAssertTrue(paymentItems.contains(where: { $0.name == "华为支付" }))
        // Empty payment platforms (no offers, no entitlements, no holdings) must NOT appear in sidebar!
        XCTAssertFalse(paymentItems.contains(where: { $0.key == "cloudquickpass" || $0.key == "alipay" }))

        let airlineItems = groups.first(where: { $0.id == "airlines" })?.items ?? []
        XCTAssertTrue(airlineItems.contains(where: { $0.key == "airchina" && $0.name == "中国国航" }))

        // Under 1A+2A: Wallet (`walletCardGroups`) stays 100% pure (actual holdings only),
        // while unlinked entitlements live in the dedicated `权益券` (`benefitGroups`) grouped by canonical issuer.
        let wechatEnt = try store.createManualEntitlement(issuer: "微信支付", title: "商超立减金", valueDisplay: "10元", family: .voucherInstance, holdingId: nil, expiresAt: nil, credentialCode: nil, initialPoints: nil)
        let cmbcEnt = try store.createManualEntitlement(issuer: "中国民生银行", title: "还款金券包", valueDisplay: "6元", family: .voucherInstance, holdingId: nil, expiresAt: nil, credentialCode: nil, initialPoints: nil)

        let walletGroups = store.walletCardGroups()
        XCTAssertTrue(walletGroups.allSatisfy { $0.holding != nil }, "Wallet card groups must contain only actual holdings.")
        XCTAssertFalse(walletGroups.flatMap(\.rows).contains(where: { $0.entitlement.id == wechatEnt.id || $0.entitlement.id == cmbcEnt.id }))

        let benefitGroups = store.benefitGroups(statusFilter: .current, institutionKey: nil)
        XCTAssertTrue(benefitGroups.contains(where: { $0.id == "benefit:wechatpay" && $0.title == "微信支付" && $0.rows.count == 1 }))
        XCTAssertTrue(benefitGroups.contains(where: { $0.id == "benefit:cmbc" && $0.title == "中国民生银行" && $0.rows.count == 1 }))
        XCTAssertEqual(store.sidebarBadgeCount(for: .benefits), 2)

        // Unlinked entitlement opens into the dedicated `.benefits` space.
        store.openEntitlement(id: wechatEnt.id)
        XCTAssertEqual(store.selectedSpace, .benefits)
        XCTAssertEqual(store.selectedBenefitRowId, "benefit::\(wechatEnt.id)")

        // Past-expiry entitlements automatically project as `.expired` (hidden from `.current`, shown in `.expired`).
        let expiredEnt = try store.createManualEntitlement(
            issuer: "中国农业银行", title: "10月待领2倍积分", valueDisplay: "完整活动规则说明超长文本不应撑爆右侧数值列",
            family: .recurringClaimRight, holdingId: nil, expiresAt: "2026-10-31", credentialCode: nil, initialPoints: nil
        )
        let currentRows = store.benefitGroups(statusFilter: .current, institutionKey: nil).flatMap(\.rows)
        XCTAssertFalse(currentRows.contains(where: { $0.entitlement.id == expiredEnt.id }))
        let expiredRows = store.benefitGroups(statusFilter: .expired, institutionKey: nil).flatMap(\.rows)
        XCTAssertEqual(expiredRows.first(where: { $0.entitlement.id == expiredEnt.id })?.entitlement.state, .expired)
        XCTAssertEqual(store.benefitStatusCount(.expired), 1)
    }

    func testSidebarFoldsLowCountBanksIntoOtherBankUnlessAddedToWallet() throws {
        let container = try DatabaseContainer(inMemory: true)
        let offerRepo = OfferRepository(container: container)
        let store = WorkspaceStore(container: container)

        // 5 offers for CMB -> standalone; 2 offers for Bank of Ningbo & 1 offer for Bank of Shanghai -> folded into 「其他银行」.
        for idx in 1...WorkspaceBankGrouping.minStandaloneOfferCount {
            _ = try offerRepo.insertOffer(OfferRecord(
                id: "cmb-\(idx)", issuer: "招商银行", title: "招行活动 #\(idx)", benefit: "满100减20",
                category: .directDiscount, deadline: "2027-01-31", publishedAt: "2026-12-18T00:00:00Z", isManual: false
            ))
        }
        _ = try offerRepo.insertOffer(OfferRecord(
            id: "nbcb-1", issuer: "宁波银行", title: "宁行周二满减1", benefit: "满50减10",
            category: .directDiscount, deadline: "2027-01-31", publishedAt: "2026-12-18T00:00:00Z", isManual: false
        ))
        _ = try offerRepo.insertOffer(OfferRecord(
            id: "nbcb-2", issuer: "宁波银行", title: "宁行周二满减2", benefit: "满100减20",
            category: .directDiscount, deadline: "2027-01-31", publishedAt: "2026-12-18T00:00:00Z", isManual: false
        ))
        _ = try offerRepo.insertOffer(OfferRecord(
            id: "bosc-1", issuer: "上海银行", title: "上行加油立减", benefit: "满200减20",
            category: .directDiscount, deadline: "2027-01-31", publishedAt: "2026-12-18T00:00:00Z", isManual: true
        ))
        store.reload()

        let initialBanks = store.institutionGroups().first(where: { $0.id == "banks" })?.items ?? []
        XCTAssertEqual(initialBanks.map(\.key), ["cmb", WorkspaceBankGrouping.otherBankKey])
        XCTAssertEqual(initialBanks.last?.name, "其他银行")
        XCTAssertEqual(initialBanks.last?.offerCount, 3)
        XCTAssertEqual(store.sidebarCardCountBadge(forInstitutionKey: WorkspaceBankGrouping.otherBankKey), "3")

        // Opening 「其他银行」 displays all offers from folded banks and excludes standalone banks.
        store.openInstitution(WorkspaceBankGrouping.otherBankKey, fromSidebar: true)
        XCTAssertEqual(store.selectedInstitutionName, "其他银行")
        let otherBankOfferIDs = Set(store.filteredDiscoveryOffers().map(\.offer.id))
        XCTAssertEqual(otherBankOfferIDs, ["nbcb-1", "nbcb-2", "bosc-1"])

        // Adding a Bank of Ningbo card to Wallet immediately promotes 宁波银行 to standalone, leaving only 上海银行 in 「其他银行」.
        _ = try store.createManualHolding(
            kind: .card,
            institution: "宁波银行",
            name: "宁波银行白金卡",
            network: .unionpay,
            tier: .platinum,
            cardType: .credit,
            last4: "8888",
            region: nil
        )
        let afterWalletBanks = store.institutionGroups().first(where: { $0.id == "banks" })?.items ?? []
        XCTAssertTrue(afterWalletBanks.contains(where: { $0.key == "nbcb" && $0.name == "宁波银行" }))
        XCTAssertFalse(afterWalletBanks.contains(where: { $0.key == "bosc" }))
        XCTAssertEqual(afterWalletBanks.first(where: { $0.key == WorkspaceBankGrouping.otherBankKey })?.offerCount, 1)
        XCTAssertEqual(store.sidebarCardCountBadge(forInstitutionKey: WorkspaceBankGrouping.otherBankKey), "1")
        XCTAssertEqual(Set(store.filteredDiscoveryOffers().map(\.offer.id)), ["bosc-1"])
    }

    func testCardApplyAndNewCustomerOffersAreIsolatedIntoDedicatedCardApplyTab() throws {
        let container = try DatabaseContainer(inMemory: true)
        let offerRepo = OfferRepository(container: container)
        let regular = try offerRepo.insertOffer(OfferRecord(
            id: "offer-regular", issuer: "中国农业银行", title: "周五满100减20",
            benefit: "每周五消费满100元立减20元", category: .directDiscount, audience: .all,
            deadline: "2027-01-31", publishedAt: "2026-12-18T00:00:00Z", isManual: false
        ))
        let cardApply = try offerRepo.insertOffer(OfferRecord(
            id: "offer-card-apply", issuer: "中国农业银行", title: "广深尊然白金新客礼",
            benefit: "128刷卡金+购五倍积分包年返88元", category: .cardApply, audience: .newCustomer,
            deadline: "2027-01-31", publishedAt: "2026-12-18T00:00:00Z", isManual: false
        ))
        let newAccount = try offerRepo.insertOffer(OfferRecord(
            id: "offer-new-acct", issuer: "四川银行", title: "首开II类户快捷支付送权益值",
            benefit: "单笔赠送500权益值", category: .taskCampaign, audience: .newCustomer,
            deadline: "2027-01-31", publishedAt: "2026-12-18T00:00:00Z", isManual: false
        ))

        let store = WorkspaceStore(container: container)
        store.openSpace(.discovery)
        XCTAssertEqual(store.filteredDiscoveryOffers().map(\.id), [regular.id])

        store.openSpace(.cardApply)
        let cardApplyIds = Set(store.filteredDiscoveryOffers().map(\.id))
        XCTAssertEqual(cardApplyIds, Set([cardApply.id, newAccount.id]))

        // Inside a bank view, regular promos exclude card-apply offers completely.
        store.openInstitution("abc")
        XCTAssertEqual(store.filteredDiscoveryOffers().map(\.id), [regular.id])

        // Opening a card-apply offer routes directly to the sidebar `.cardApply` tab.
        store.openOffer(id: cardApply.id)
        XCTAssertEqual(store.selectedSpace, .cardApply)
        XCTAssertEqual(store.selectedOfferId, cardApply.id)
    }

    @MainActor
    func testRunLibraryCleanupReloadsStoreAfterMergingAndTrashingNoise() async throws {
        let container = try DatabaseContainer(inMemory: true)
        let offerRepo = OfferRepository(container: container)
        _ = try offerRepo.insertOffer(OfferRecord(
            issuer: "广发银行", title: "银联臻萃白金卡权益",
            benefit: "10大知名咖啡茶饮10%返现、携程消费2%返现、800元/年达标免年费",
            category: .cardApply, audience: .all, publishedAt: "2026-12-18T00:00:00Z"
        ))
        _ = try offerRepo.insertOffer(OfferRecord(
            issuer: "兴业银行", title: "中石油充值满300减20",
            benefit: "云闪付充值300元满300减20",
            category: .directDiscount, audience: .all, publishedAt: "2026-12-01T00:00:00Z"
        ))
        _ = try offerRepo.insertOffer(OfferRecord(
            issuer: "兴业银行", title: "中石油充值满300减20",
            benefit: "中油好客e站云闪付充值300元满300减20",
            category: .directDiscount, audience: .all, publishedAt: "2026-12-12T00:00:00Z"
        ))

        let store = WorkspaceStore(container: container)
        XCTAssertEqual(try offerRepo.fetchActiveOffers().count, 3)

        let report = try await store.runLibraryCleanup()
        XCTAssertEqual(report.softDeletedNoiseOffers, 1)
        XCTAssertEqual(report.mergedDuplicateOffers, 1)
        XCTAssertEqual(report.finalActiveOffers, 1)
        XCTAssertEqual(try offerRepo.fetchActiveOffers().count, 1)
        XCTAssertEqual(store.trashedOffers.count, 1)
    }

    @MainActor
    func testStaleUndatedOffersAutoExpireAfter90DaysAndStalePendingReceiptsBulkDismiss() throws {
        let container = try DatabaseContainer(inMemory: true)
        let offerRepo = OfferRepository(container: container)
        let sourceRepo = SourceRepository(container: container)
        let now = ISO8601Timestamp.date(from: "2026-12-19T00:00:00Z")!

        // 1. Undated non-manual non-recurring offer > 90 days old -> ended
        let staleOffer = OfferRecord(
            issuer: "中信银行", title: "旧活动", benefit: "1积分兑20元券",
            category: .pointsBonus, deadline: nil, publishedAt: "2024-04-20T00:00:00Z", isManual: false
        )
        XCTAssertTrue(OfferVisibility.hasEnded(staleOffer, now: now))

        // 2. Recurring undated offer > 90 days old -> still active
        let recurringOffer = OfferRecord(
            issuer: "招商银行", title: "周五满减", benefit: "满100减20",
            category: .directDiscount, cadence: "每周五", deadline: nil,
            publishedAt: "2026-01-01T00:00:00Z", isManual: false
        )
        XCTAssertFalse(OfferVisibility.hasEnded(recurringOffer, now: now))

        // 3. Manual undated offer > 90 days old -> still active
        let manualOffer = OfferRecord(
            issuer: "招商银行", title: "手动记录", benefit: "满100减20",
            category: .directDiscount, deadline: nil,
            publishedAt: "2025-01-01T00:00:00Z", isManual: true
        )
        XCTAssertFalse(OfferVisibility.hasEnded(manualOffer, now: now))

        // 4. Bulk dismiss stale pending receipts (>30d) while keeping recent ones
        let candA = try offerRepo.insertOffer(OfferRecord(
            issuer: "中国农业银行", title: "月月返现A", benefit: "满1万返50",
            category: .taskCampaign, deadline: "2026-12-31", publishedAt: "2026-12-01T00:00:00Z"
        ))
        let candB = try offerRepo.insertOffer(OfferRecord(
            issuer: "中国农业银行", title: "月月返现B", benefit: "满2万返100",
            category: .taskCampaign, deadline: "2026-12-31", publishedAt: "2026-12-02T00:00:00Z"
        ))

        let oldSrc = try sourceRepo.captureSource(SourceRecord(
            id: "src-old-pending", kind: .messages, streamKey: "messages", upstreamId: "old-1",
            receivedAt: "2026-10-01T08:00:00Z",
            rawText: "【中国农业银行】您已报名月月返现活动",
            blocks: [SourceBlock(id: "B1", author: "95599", text: "【中国农业银行】您已报名月月返现活动")]
        ))
        let newSrc = try sourceRepo.captureSource(SourceRecord(
            id: "src-new-pending", kind: .messages, streamKey: "messages", upstreamId: "new-1",
            receivedAt: "2026-12-15T08:00:00Z",
            rawText: "【中国农业银行】您已报名月月返现活动",
            blocks: [SourceBlock(id: "B1", author: "95599", text: "【中国农业银行】您已报名月月返现活动")]
        ))

        let enrollFact = FactReadItem(
            src: "B1", category: .enrollment, polarity: .confirmed,
            issuer: "中国农业银行", campaignName: "月月返现", summary: "已报名月月返现活动",
            evidenceQuote: "您已报名月月返现活动"
        )
        _ = try sourceRepo.commitFacts([.init(fact: enrollFact, unresolved: [candA, candB])], source: oldSrc)
        _ = try sourceRepo.commitFacts([.init(fact: enrollFact, unresolved: [candA, candB])], source: newSrc)

        let store = WorkspaceStore(
            container: container,
            fixedReferenceDate: CivilDate(year: 2026, month: 12, day: 19)
        )
        XCTAssertEqual(store.pendingReceipts().count, 2)
        XCTAssertEqual(store.stalePendingReceiptCount(olderThanDays: 30), 1)

        let dismissed = try store.dismissStalePendingReceipts(olderThanDays: 30)
        XCTAssertEqual(dismissed, 1)
        XCTAssertEqual(store.pendingReceipts().count, 1)
        XCTAssertEqual(store.pendingReceipts().first?.pendingFact.createdAt, newSrc.receivedAt)
    }

    @MainActor
    func testDeferredInitialColdLaunchLoadsAsynchronouslyInStartProductionRuntime() async throws {
        let root = try makeTempRoot()
        let defaults = UserDefaults(suiteName: "rf.test.coldlaunch.\(UUID().uuidString)")!

        // Seed on-disk library first.
        let fakeChatDB = root.appendingPathComponent("nonexistent-chat.db")
        let transport = StubProductionAITransport(discoverJSON: "[]")
        let notifClient = StubNotificationClient()
        let seedStore = try WorkspaceStore.production(
            libraryRoot: root,
            transport: transport,
            notificationClient: notifClient,
            chatDBURL: fakeChatDB,
            defaults: defaults,
            useSystemKeychain: false
        )
        let holding = try seedStore.createManualHolding(
            kind: .card,
            institution: "招商银行",
            name: "经典白金卡",
            network: .unionpay,
            tier: .platinum,
            cardType: .credit,
            last4: "8888",
            region: nil
        )
        let offer = try seedStore.createManualOffer(
            issuer: "招商银行",
            title: "周五消费立减",
            benefit: "满 100 减 20",
            category: .directDiscount,
            deadline: "2027-01-31",
            cadence: "每周五",
            path: nil,
            notes: nil
        )

        // Reopen with deferInitialLoad: true (same path as DealRadarApp.init()).
        let coldStore = try WorkspaceStore.production(
            libraryRoot: root,
            transport: transport,
            notificationClient: notifClient,
            chatDBURL: fakeChatDB,
            defaults: defaults,
            useSystemKeychain: false,
            deferInitialLoad: true
        )
        XCTAssertTrue(coldStore.isInitialLoading)
        XCTAssertTrue(coldStore.holdings.isEmpty)
        XCTAssertNil(coldStore.selectedOfferId)

        // Async runtime startup performs off-@MainActor snapshot load + default selections.
        await coldStore.startProductionRuntime()
        coldStore.runtime?.stop()

        XCTAssertFalse(coldStore.isInitialLoading)
        XCTAssertEqual(coldStore.holdings.map(\.id), [holding.id])
        XCTAssertEqual(coldStore.selectedOfferId, offer.id)
        XCTAssertTrue(coldStore.filteredDiscoveryOffers().contains(where: { $0.id == offer.id }))
        coldStore.globalSearchQuery = "周五消费"
        XCTAssertTrue(coldStore.globalSearchResults.offers.contains(where: { $0.offer.id == offer.id }))
    }

    @MainActor
    func testSourceHealthStatsUpdateDoesNotBumpRevisionAndIncrementalWritesStayConsistent() async throws {
        let container = try DatabaseContainer(inMemory: true)
        let offerRepo = OfferRepository(container: container)
        let sourceRepo = SourceRepository(container: container)
        let offer = try offerRepo.insertOffer(OfferRecord(
            id: "inc-offer-1",
            issuer: "招商银行",
            title: "周末咖啡立减",
            benefit: "满 30 减 10",
            category: .directDiscount,
            deadline: "2027-01-31",
            publishedAt: "2026-12-18T00:00:00Z",
            isManual: true
        ))

        let store = WorkspaceStore(container: container, fixedReferenceDate: CivilDate(year: 2026, month: 12, day: 19))
        let initialVersion = store.stateVersion
        XCTAssertEqual(store.sourceHealthStats.totalCount, 0)

        // Capturing a source without mutating offers/entitlements/participations updates sourceHealthStats
        // without bumping global `stateVersion` (preventing discovery/wallet/tracking cache flushes).
        _ = try sourceRepo.captureSource(SourceRecord(
            id: "stats-only-src",
            kind: .messages,
            streamKey: "messages:default",
            receivedAt: "2026-12-19T08:00:00Z",
            discoverStatus: .done,
            factStatus: .done,
            rawText: "验证码 123456"
        ))
        await store.reloadAsync()
        XCTAssertEqual(store.sourceHealthStats.totalCount, 1)
        XCTAssertEqual(store.stateVersion, initialVersion)

        // Incremental single-offer write updates toolbar state, favorites projection, and LocalSearchEngine without full reload.
        _ = store.toggleFavorite(offerId: offer.id)
        XCTAssertEqual(store.offerToolbarState(offerId: offer.id)?.isFavorite, true)
        store.discoveryScope = .favorites
        XCTAssertTrue(store.filteredDiscoveryOffers().contains(where: { $0.id == offer.id }))

        // LocalSearchEngine generation guard rejects stale rebuilds after a newer incremental upsert.
        let engine = LocalSearchEngine(offers: [offer])
        var updatedOffer = offer
        updatedOffer.title = "周末咖啡超级立减"
        engine.upsertOffer(updatedOffer, generation: 2)
        engine.rebuildWorkspace(offers: [offer], participations: [], entitlements: [], holdings: [], generation: 1)
        let hits = engine.search(query: "超级立减", scope: .global, holdings: [], catalogInitialized: false, now: Date())
        XCTAssertEqual(hits.map(\.offer.id), [offer.id])
    }

    @MainActor
    func testManualOfferDedupReusesHardCandidateFilterAcrossActiveDismissedAndTrash() throws {
        let container = try DatabaseContainer(inMemory: true)
        let offerRepo = OfferRepository(container: container)

        let activeOffer = try offerRepo.insertOffer(OfferRecord(
            id: "dedup-active-1",
            issuer: "招商银行",
            title: "信用卡满10000返百",
            benefit: "单月信用卡消费满 10000 元返 100 元刷卡金",
            category: .taskCampaign,
            deadline: "2026-12-31",
            publishedAt: "2026-12-10T00:00:00Z",
            isManual: true
        ))
        let dismissedOffer = try offerRepo.insertOffer(OfferRecord(
            id: "dedup-dismissed-1",
            issuer: "交通银行",
            title: "最红星期五 · 超市返现",
            benefit: "满 ¥200 返 10%，最高 ¥30",
            category: .timedDrop,
            deadline: "2026-12-31",
            isDismissed: true,
            publishedAt: "2026-12-12T00:00:00Z",
            isManual: true
        ))
        let trashedOffer = try offerRepo.insertOffer(OfferRecord(
            id: "dedup-trashed-1",
            issuer: "中信银行",
            title: "9 分享兑 · 星巴克权益",
            benefit: "消费达标享 9 积分兑换星巴克大杯",
            category: .pointsBonus,
            deadline: "2026-12-31",
            publishedAt: "2026-12-12T00:00:00Z",
            deletedAt: "2026-12-15T00:00:00Z",
            isManual: true
        ))

        let store = WorkspaceStore(container: container, fixedReferenceDate: CivilDate(year: 2026, month: 12, day: 19))

        // Normalized Chinese numeral + invitation annotation matches active offer.
        XCTAssertEqual(
            store.detectOfferDedupStatus(
                issuer: "招商银行",
                title: "信用卡满万返百（特邀）",
                benefit: "满 10000 返 100",
                category: .taskCampaign,
                deadline: "2026-12-31"
            ),
            .merge(existingOfferId: activeOffer.id, title: activeOffer.title)
        )

        // Title-only manual entry (e.g. manual tracking form with empty benefit) still matches exact normalized title.
        XCTAssertEqual(
            store.detectOfferDedupStatus(
                issuer: "招商银行",
                title: "信用卡满万返百",
                benefit: "",
                category: .taskCampaign,
                deadline: nil
            ),
            .merge(existingOfferId: activeOffer.id, title: activeOffer.title)
        )

        let tieredOffer = try offerRepo.insertOffer(OfferRecord(
            id: "dedup-active-tiered",
            issuer: "招商银行",
            title: "信用卡消费达标礼",
            benefit: "单月消费满 10000 元返 100 元",
            category: .taskCampaign,
            deadline: "2026-12-31",
            publishedAt: "2026-12-10T00:00:00Z",
            isManual: true
        ))
        XCTAssertEqual(tieredOffer.id, "dedup-active-tiered")
        store.reload()

        // Distinct explicit deadline periods stay separate cards (Plan A: each round floats to Discovery
        // independently and renders its own calendar cutoff), and hard exclusions protect distinct card type,
        // region, or disjoint numbers.
        XCTAssertEqual(
            store.detectOfferDedupStatus(
                issuer: "招商银行",
                title: "信用卡满10000返百",
                benefit: "消费满 10000 返 100",
                category: .taskCampaign,
                deadline: "2027-01-31"
            ),
            .new
        )
        XCTAssertEqual(
            store.detectOfferDedupStatus(
                issuer: "招商银行",
                title: "借记卡满10000返百",
                benefit: "借记卡消费满 10000 返 100",
                category: .taskCampaign,
                deadline: "2026-12-31"
            ),
            .new
        )
        XCTAssertEqual(
            store.detectOfferDedupStatus(
                issuer: "招商银行",
                title: "信用卡消费达标礼",
                benefit: "消费满 500 返 20",
                category: .taskCampaign,
                deadline: "2026-12-31"
            ),
            .new
        )

        // Dismissed and trashed offers are detected via HardCandidateFilter with includeDeleted support.
        XCTAssertEqual(
            store.detectOfferDedupStatus(
                issuer: "交通银行",
                title: "最红星期五超市返现（受邀）",
                benefit: "满 200 返 10% 最高 30 元",
                category: .timedDrop,
                deadline: "2026-12-31"
            ),
            .dismissed(offerId: dismissedOffer.id)
        )
        XCTAssertEqual(
            store.detectOfferDedupStatus(
                issuer: "中信银行",
                title: "9分享兑星巴克权益",
                benefit: "9积分兑换星巴克大杯",
                category: .pointsBonus,
                deadline: "2026-12-31"
            ),
            .inTrash(offerId: trashedOffer.id)
        )
    }

    @MainActor
    func testRunAIRecognitionUsesHardCandidateFilterAndMergeManualOfferInputPreservesExistingFields() throws {
        let container = try DatabaseContainer(inMemory: true)
        let offerRepo = OfferRepository(container: container)

        let existing = try offerRepo.insertOffer(OfferRecord(
            id: "existing-dining-1",
            issuer: "招商银行",
            title: "岁末餐饮特惠（特邀）",
            benefit: "餐饮满 150 减 30",
            category: .directDiscount,
            deadline: "2026-12-28",
            publishedAt: "2026-12-12T00:00:00Z",
            isManual: true
        ))

        let store = WorkspaceStore(container: container, fixedReferenceDate: CivilDate(year: 2026, month: 12, day: 19))

        // runAIRecognition delegates to HardCandidateFilter and matches despite invitation annotation / punctuation differences.
        let sample = store.sampleDraft(for: .text)
        let recognized = store.runAIRecognition(
            text: sample.text,
            imageData: nil,
            imageName: nil,
            sampleKind: .text
        )
        XCTAssertEqual(recognized.dedupStatus, .merge(existingOfferId: existing.id, title: existing.title))

        // Merging manual form input appends a manual source evidence and fills only missing fields.
        let merged = try store.mergeManualOfferInput(
            into: existing.id,
            title: "岁末餐饮特惠",
            benefit: "满 150 减 30",
            deadline: "2026-12-31",
            cadence: "每周六限 2 次",
            path: "掌上生活 App 报名",
            notes: "需先领券"
        )
        XCTAssertEqual(merged.id, existing.id)
        XCTAssertEqual(merged.deadline, "2026-12-28", "Existing deadline must not be overwritten")
        XCTAssertEqual(merged.cadence, "每周六限 2 次", "Missing cadence should be filled")
        XCTAssertEqual(merged.path, "掌上生活 App 报名", "Missing path should be filled")
        XCTAssertEqual(merged.userNotes, "需先领券", "Missing notes should be filled")
        XCTAssertEqual(merged.evidence.count, 1)
        XCTAssertTrue(merged.evidence[0].note.contains("掌上生活 App 报名"))
    }

    @MainActor
    func testCreatingAirlineHoldingAutoCreatesMileageAccountAndSyncsEndToEndThroughRuntime() async throws {
        struct StubAirlineDirectClient: AirlineMileageDirectClient {
            let outcome: AirlineDirectAPIRefreshOutcome
            func refresh(
                credential: AirlineAuthSessionCredential,
                timeoutSeconds: TimeInterval
            ) async -> (outcome: AirlineDirectAPIRefreshOutcome, updatedCredential: AirlineAuthSessionCredential) {
                var updated = credential
                if case .success = outcome {
                    updated.lastDirectRefreshAt = Date()
                }
                return (outcome, updated)
            }
        }

        let root = try makeTempRoot()
        let defaults = UserDefaults(suiteName: "rf.test.airline.\(UUID().uuidString)")!
        let fakeChatDB = root.appendingPathComponent("nonexistent-chat.db")
        let expDate = try XCTUnwrap(CivilDate(year: 2027, month: 4, day: 30).date(in: "Asia/Shanghai", hour: 23, minute: 59))
        let snapshot = ParsedMileageSnapshot(
            issuerName: "中国南方航空",
            programName: "明珠俱乐部",
            tierName: "金卡",
            memberNumber: "CZ00115678",
            availableBalance: 64_500,
            qualifyingSegments: 22.5,
            qualifyingMiles: 43_000,
            expiringBatches: [ParsedMileageExpiryBatch(expireDate: expDate, milesAmount: 3_200, note: "南航明珠月度到期")],
            expiryBatchesVerified: true,
            summaryNote: "余额 64500 · 22.5 航段 · 1 批到期明细"
        )

        let store = try WorkspaceStore.production(
            libraryRoot: root,
            transport: StubProductionAITransport(discoverJSON: "[]"),
            airlineClient: StubAirlineDirectClient(outcome: .success(snapshot: snapshot, endpointCount: 2, elapsedMs: 120)),
            notificationClient: StubNotificationClient(),
            chatDBURL: fakeChatDB,
            defaults: defaults,
            useSystemKeychain: false
        )

        // 1. Creating an airline `.account` holding automatically creates a linked `.pointsMilesAccount` entitlement.
        let holding = try store.createManualHolding(
            kind: .account,
            institution: "南航",
            name: "明珠俱乐部",
            network: nil,
            tier: nil,
            cardType: nil,
            last4: "5678",
            region: "中国内地"
        )
        let accounts = store.airlineAccounts(forInstitutionKey: "csair")
        XCTAssertEqual(accounts.count, 1)
        let account = try XCTUnwrap(accounts.first)
        XCTAssertEqual(account.holding?.id, holding.id)
        XCTAssertEqual(account.entitlement.airlineMetadata.programName, "明珠俱乐部")
        XCTAssertFalse(store.hasSavedAirlineCredential(account.id))

        // 2. Saving a WebView login credential immediately runs direct API refresh and updates projections.
        let cred = AirlineAuthSessionCredential(
            issuerName: "中国南方航空",
            cookies: [StoredHTTPCookie(name: "cs1246643sso", value: "tok-live", domain: ".csair.com")]
        )
        let outcome = await store.saveAirlineCredentialAndRefresh(cred, entitlementId: account.id)
        if case .success(let synced, _, _) = outcome {
            XCTAssertEqual(synced.availableBalance, 64_500)
        } else {
            XCTFail("Expected .success outcome, got \(outcome)")
        }

        XCTAssertTrue(store.hasSavedAirlineCredential(account.id))
        let refreshed = try XCTUnwrap(store.airlineAccounts(forInstitutionKey: "csair").first)
        XCTAssertEqual(refreshed.redeemableBalance.minorUnits, 6_450_000)
        XCTAssertEqual(refreshed.entitlement.airlineMetadata.eliteTier, "金卡")
        XCTAssertEqual(refreshed.entitlement.airlineMetadata.qualifyingSegments?.minorUnits, 2_250)
        XCTAssertEqual(refreshed.validityEvents.count, 1)
        XCTAssertEqual(refreshed.validityEvents[0].localDate, CivilDate(year: 2027, month: 4, day: 30))

        // 3. Scheduled due-check skips recently refreshed accounts, while `forceAll: true` refreshes them.
        let dueResult = await store.runtime?.refreshDueAirlineAccounts(forceAll: false)
        XCTAssertEqual(dueResult?.refreshed, 0)
        let forcedResult = await store.runtime?.refreshDueAirlineAccounts(forceAll: true)
        XCTAssertEqual(forcedResult?.refreshed, 1)

        // 4. Clearing the session removes the saved credential cache.
        await store.clearAirlineSession(entitlementId: account.id, issuerName: "中国南方航空")
        XCTAssertFalse(store.hasSavedAirlineCredential(account.id))
    }

    @MainActor
    func testAirlineLoginFallbackSnapshotPersistsWhenDirectReplayFailsTransiently() async throws {
        struct FailingAirlineDirectClient: AirlineMileageDirectClient {
            func refresh(
                credential: AirlineAuthSessionCredential,
                timeoutSeconds: TimeInterval
            ) async -> (outcome: AirlineDirectAPIRefreshOutcome, updatedCredential: AirlineAuthSessionCredential) {
                (.failed("临时限流"), credential)
            }
        }

        let root = try makeTempRoot()
        let defaults = UserDefaults(suiteName: "rf.test.airline.fallback.\(UUID().uuidString)")!
        let fakeChatDB = root.appendingPathComponent("nonexistent-chat.db")

        let store = try WorkspaceStore.production(
            libraryRoot: root,
            transport: StubProductionAITransport(discoverJSON: "[]"),
            airlineClient: FailingAirlineDirectClient(),
            notificationClient: StubNotificationClient(),
            chatDBURL: fakeChatDB,
            defaults: defaults,
            useSystemKeychain: false
        )

        _ = try store.createManualHolding(
            kind: .account,
            institution: "国泰航空",
            name: "亚洲万里通",
            network: nil,
            tier: nil,
            cardType: nil,
            last4: "9012",
            region: "香港"
        )
        let account = try XCTUnwrap(store.airlineAccounts(forInstitutionKey: "cathaypacific").first)
        let cred = AirlineAuthSessionCredential(
            issuerName: "国泰航空",
            cookies: [StoredHTTPCookie(name: "cx_session", value: "live", domain: ".cathaypacific.com")],
            endpoints: [AirlineCapturedEndpoint(urlString: "https://www.cathaypacific.com/mpo/memberProfile")]
        )
        let fallback = ParsedMileageSnapshot(
            issuerName: "国泰航空",
            programName: "亚洲万里通",
            tierName: "银卡",
            availableBalance: 38_000,
            expiryBatchesVerified: true,
            summaryNote: "余额 38000"
        )

        let outcome = await store.saveAirlineCredentialAndRefresh(cred, fallbackSnapshot: fallback, entitlementId: account.id)
        if case .success(let snap, _, _) = outcome {
            XCTAssertEqual(snap.availableBalance, 38_000)
        } else {
            XCTFail("Expected fallback snapshot to succeed, got \(outcome)")
        }

        let updated = try XCTUnwrap(store.airlineAccounts(forInstitutionKey: "cathaypacific").first)
        XCTAssertEqual(updated.redeemableBalance.minorUnits, 3_800_000)
        XCTAssertEqual(updated.entitlement.airlineMetadata.eliteTier, "银卡")
    }

    @MainActor
    func testAirlineLoginFirstOnboardingAtomicPairRollbackDeleteRestoreCoBrandLinkingAndSMSDedup() async throws {
        struct StubAirlineClient: AirlineMileageDirectClient {
            let outcome: AirlineDirectAPIRefreshOutcome
            func refresh(
                credential: AirlineAuthSessionCredential,
                timeoutSeconds: TimeInterval
            ) async -> (outcome: AirlineDirectAPIRefreshOutcome, updatedCredential: AirlineAuthSessionCredential) {
                (outcome, credential)
            }
        }

        // Part 1: Failed onboarding leaves ZERO orphan holding, entitlement, or Keychain credential (D3/D5).
        let failRoot = try makeTempRoot()
        let failDefaults = UserDefaults(suiteName: "rf.test.airline.onboard.fail.\(UUID().uuidString)")!
        let failStore = try WorkspaceStore.production(
            libraryRoot: failRoot,
            transport: StubProductionAITransport(discoverJSON: "[]"),
            airlineClient: StubAirlineClient(outcome: .needsWebLogin(reason: "尚未登录")),
            notificationClient: StubNotificationClient(),
            chatDBURL: failRoot.appendingPathComponent("missing-chat.db"),
            defaults: failDefaults,
            useSystemKeychain: false
        )
        let badCred = AirlineAuthSessionCredential(
            issuerName: "中国国航",
            cookies: [StoredHTTPCookie(name: "sid", value: "expired", domain: ".airchina.com.cn")],
            endpoints: [AirlineCapturedEndpoint(urlString: "https://ffp.airchina.com.cn/api/memberInfo")]
        )
        let failedDraftID = UUID().uuidString
        let failedResult = await failStore.completeAirlineOnboardingLogin(
            badCred,
            fallbackSnapshot: nil,
            issuerName: "中国国航",
            draftEntitlementId: failedDraftID
        )
        XCTAssertNil(failedResult.entitlementId)
        XCTAssertTrue(failStore.airlineAccounts(forInstitutionKey: nil).isEmpty)
        XCTAssertTrue(failStore.holdings.isEmpty)
        XCTAssertFalse(failStore.hasSavedAirlineCredential(failedDraftID))

        // Part 2: Successful onboarding + D1 routing + D5 tier/last4 sync + co-brand cards + D6 SMS expiry dedup.
        let root = try makeTempRoot()
        let defaults = UserDefaults(suiteName: "rf.test.airline.onboard.ok.\(UUID().uuidString)")!
        let expiryDate = Calendar(identifier: .gregorian).date(from: DateComponents(
            timeZone: TimeZone(identifier: "Asia/Shanghai"),
            year: 2027, month: 1, day: 31
        ))!
        let csairSnapshot = ParsedMileageSnapshot(
            issuerName: "中国南方航空",
            programName: "明珠俱乐部",
            tierName: "明珠金卡",
            memberNumber: "415300007382",
            availableBalance: 42_850,
            qualifyingSegments: 14,
            qualifyingMiles: 18_200,
            expiringBatches: [ParsedMileageExpiryBatch(expireDate: expiryDate, milesAmount: 302, note: "2027-01-31 到期里程")],
            expiryBatchesVerified: true,
            summaryNote: "余额 42850 公里"
        )
        let store = try WorkspaceStore.production(
            libraryRoot: root,
            transport: StubProductionAITransport(discoverJSON: "[]"),
            airlineClient: StubAirlineClient(outcome: .success(snapshot: csairSnapshot, endpointCount: 2, elapsedMs: 90)),
            notificationClient: StubNotificationClient(),
            chatDBURL: root.appendingPathComponent("missing-chat.db"),
            defaults: defaults,
            useSystemKeychain: false
        )

        // Seed held co-brand bank cards + an SMS mileage expiry voucher + a real airline flight coupon.
        let citicCSAirCard = try store.createManualHolding(
            kind: .card, institution: "中信银行", name: "南航尊贵白金卡",
            network: .unionpay, tier: .platinum, cardType: .credit, last4: "5616", region: "中国内地"
        )
        _ = try store.createManualEntitlement(
            issuer: "中信银行", title: "消费自动累积南航里程（10:1）",
            valueDisplay: "人民币 10:1 · 月上限 1 万", family: .standingPrivilege,
            holdingId: citicCSAirCard.id, expiresAt: nil, credentialCode: nil, initialPoints: nil
        )
        let citicSZCard = try store.createManualHolding(
            kind: .card, institution: "中信银行", name: "深圳航空联名金卡",
            network: .unionpay, tier: .gold, cardType: .credit, last4: "3446", region: "中国内地"
        )
        _ = try store.createManualEntitlement(
            issuer: "中信银行", title: "消费自动累积凤凰知音（深航）里程",
            valueDisplay: "人民币 18:1", family: .standingPrivilege,
            holdingId: citicSZCard.id, expiresAt: nil, credentialCode: nil, initialPoints: nil
        )
        let smsExpiryVoucher = try store.createManualEntitlement(
            issuer: "南航", title: "南航会员卡尾号 7382 有 302 里程即将到期",
            valueDisplay: "302里程", family: .voucherInstance,
            holdingId: nil, expiresAt: "2027-01-31", credentialCode: nil, initialPoints: nil
        )
        let realFlightCoupon = try store.createManualEntitlement(
            issuer: "中国南方航空", title: "南航 50 元机票优惠券",
            valueDisplay: "¥50", family: .voucherInstance,
            holdingId: nil, expiresAt: "2027-01-31", credentialCode: nil, initialPoints: nil
        )

        // Before official sync, SMS expiry reminder IS visible in 权益券 (fallback works!).
        XCTAssertTrue(store.benefitGroups(statusFilter: .current, institutionKey: nil).flatMap(\.rows).contains(where: { $0.entitlement.id == smsExpiryVoucher.id }))
        XCTAssertTrue(store.walletExpiryRows().contains(where: { $0.entitlementID == smsExpiryVoucher.id }))

        // Complete login-first onboarding for China Southern.
        let draftID = UUID().uuidString
        let cred = AirlineAuthSessionCredential(
            issuerName: "中国南方航空",
            cookies: [StoredHTTPCookie(name: "cs_sso", value: "live-tok", domain: ".csair.com")],
            endpoints: [AirlineCapturedEndpoint(urlString: "https://skypearl.csair.com/api/mileage")]
        )
        let onboardResult = await store.completeAirlineOnboardingLogin(
            cred,
            fallbackSnapshot: csairSnapshot,
            issuerName: "中国南方航空",
            draftEntitlementId: draftID
        )
        let createdEntitlementID = try XCTUnwrap(onboardResult.entitlementId)
        XCTAssertEqual(createdEntitlementID, draftID)

        // D1: Automatically routed into `卡包 → 航司会籍`, and `.byCard` stays pure bank cards!
        XCTAssertEqual(store.selectedSpace, .wallet)
        XCTAssertEqual(store.walletDisplayMode, .airlines)
        XCTAssertEqual(store.selectedAirlineEntitlementId, createdEntitlementID)
        XCTAssertFalse(store.filteredWalletCardGroups().contains(where: { $0.holding?.kind == .membership }))

        // D5: Paired holding has synced tier (.gold) & member tail ("7382"), plus co-brand cards auto-link cleanly.
        let syncedAccount = try XCTUnwrap(store.airlineAccounts(forInstitutionKey: "csair").first)
        XCTAssertEqual(syncedAccount.holding?.tier, .gold)
        XCTAssertEqual(syncedAccount.holding?.last4, "7382")
        let csairCards = store.linkedAirlineEarningCards(forIssuer: "中国南方航空")
        XCTAssertEqual(csairCards.map(\.holding.id), [citicCSAirCard.id])
        // Air China & Shenzhen Airlines share PhoenixMiles, so Shenzhen co-brand cards unify under PhoenixMiles (`中国国航`).
        XCTAssertEqual(store.linkedAirlineEarningCards(forIssuer: "中国国航").map(\.holding.id), [citicSZCard.id])
        XCTAssertEqual(store.linkedAirlineEarningCards(forIssuer: "深圳航空").map(\.holding.id), [citicSZCard.id])

        // D6: SMS mileage-expiry alert is superseded & hidden from 权益券 / expiry timeline, while real flight coupon stays!
        let benefitIDs = store.benefitGroups(statusFilter: .current, institutionKey: nil).flatMap(\.rows).map(\.entitlement.id)
        XCTAssertFalse(benefitIDs.contains(smsExpiryVoucher.id))
        XCTAssertFalse(benefitIDs.contains(createdEntitlementID))
        XCTAssertTrue(benefitIDs.contains(realFlightCoupon.id))
        XCTAssertFalse(store.walletExpiryRows().contains(where: { $0.entitlementID == smsExpiryVoucher.id }))
        XCTAssertTrue(store.walletExpiryRows().contains(where: { $0.entitlementID == createdEntitlementID }))
        XCTAssertEqual(store.supersededSMSMileageAlerts(forIssuer: "中国南方航空").map(\.id), [smsExpiryVoucher.id])

        // D5: Atomic delete removes both entitlement & paired holding + clears credential; restoring revives both!
        try await store.deleteAirlineAccount(entitlementId: createdEntitlementID)
        XCTAssertTrue(store.airlineAccounts(forInstitutionKey: "csair").isEmpty)
        XCTAssertFalse(store.holdings.contains(where: { $0.id == syncedAccount.holding?.id }))
        XCTAssertFalse(store.hasSavedAirlineCredential(createdEntitlementID))
        // Once disconnected, SMS expiry alert gracefully falls back to visible again!
        XCTAssertTrue(store.benefitGroups(statusFilter: .current, institutionKey: nil).flatMap(\.rows).contains(where: { $0.entitlement.id == smsExpiryVoucher.id }))

        // Restore from trash reactivates the paired airline holding.
        try store.restoreEntitlements(ids: [createdEntitlementID])
        let restoredAccount = try XCTUnwrap(store.airlineAccounts(forInstitutionKey: "csair").first)
        XCTAssertEqual(restoredAccount.holding?.id, syncedAccount.holding?.id)
    }

    @MainActor
    func testSavedAirlineLoginAccountDrivesSilentBackgroundReauthAndCleansUpOnDelete() async throws {
        final class FlippingAirlineClient: AirlineMileageDirectClient, @unchecked Sendable {
            private let lock = NSLock()
            private var freshSnapshot: ParsedMileageSnapshot

            init(freshSnapshot: ParsedMileageSnapshot) {
                self.freshSnapshot = freshSnapshot
            }

            func refresh(
                credential: AirlineAuthSessionCredential,
                timeoutSeconds: TimeInterval
            ) async -> (outcome: AirlineDirectAPIRefreshOutcome, updatedCredential: AirlineAuthSessionCredential) {
                let isFresh = credential.cookies.contains { $0.value == "fresh-session" }
                if isFresh {
                    let snap = lock.withLock { freshSnapshot }
                    return (.success(snapshot: snap, endpointCount: 2, elapsedMs: 65), credential)
                }
                return (.tokenExpired(reason: "中国国航 登录态已过期"), credential)
            }
        }

        let root = try makeTempRoot()
        let defaults = UserDefaults(suiteName: "rf.test.airline.silent.reauth.\(UUID().uuidString)")!
        let freshSnap = ParsedMileageSnapshot(
            issuerName: "中国国航",
            programName: "凤凰知音",
            tierName: "普通卡",
            memberNumber: "126521125532",
            availableBalance: 38_404,
            qualifyingSegments: 1.0,
            qualifyingMiles: 1_561,
            expiringBatches: [],
            expiryBatchesVerified: true,
            summaryNote: "余额 38404 · 定级 1561 公里 · 1 航段"
        )

        var silentCallCount = 0
        var nextSilentOutcome: AirlineSilentReauthOutcome = .succeeded(
            credential: AirlineAuthSessionCredential(
                issuerName: "中国国航",
                cookies: [StoredHTTPCookie(name: "ffp_id_v1", value: "fresh-session", domain: "ffp.airchina.com.cn")],
                endpoints: [AirlineCapturedEndpoint(urlString: "https://ffp.airchina.com.cn/app/index/member/")]
            ),
            liveSnapshot: freshSnap
        )

        let store = try WorkspaceStore.production(
            libraryRoot: root,
            transport: StubProductionAITransport(discoverJSON: "[]"),
            airlineClient: FlippingAirlineClient(freshSnapshot: freshSnap),
            silentReauthExecutor: { _, _, _, _ in
                silentCallCount += 1
                return nextSilentOutcome
            },
            notificationClient: StubNotificationClient(),
            chatDBURL: root.appendingPathComponent("missing-chat.db"),
            defaults: defaults,
            useSystemKeychain: false
        )

        let entId = UUID().uuidString
        let initialFreshCred = AirlineAuthSessionCredential(
            issuerName: "中国国航",
            cookies: [StoredHTTPCookie(name: "ffp_id_v1", value: "fresh-session", domain: "ffp.airchina.com.cn")],
            endpoints: [AirlineCapturedEndpoint(urlString: "https://ffp.airchina.com.cn/app/index/member/")]
        )
        let onboard = await store.completeAirlineOnboardingLogin(
            initialFreshCred,
            fallbackSnapshot: freshSnap,
            issuerName: "中国国航",
            draftEntitlementId: entId
        )
        XCTAssertEqual(onboard.entitlementId, entId)

        // Save login credentials to the account login store (device-local Keychain in production).
        await store.saveAirlineLoginAccount(
            AirlineLoginAccountCredential(issuerName: "中国国航", username: "126521125532", password: "secret-password"),
            entitlementId: entId
        )
        XCTAssertTrue(store.hasSavedAirlineLoginAccount(entId))

        // Simulate expired session cookie in Keychain -> refreshAirlineAccount silently re-authenticates via saved login!
        let staleCred = AirlineAuthSessionCredential(
            issuerName: "中国国航",
            cookies: [StoredHTTPCookie(name: "ffp_id_v1", value: "expired-session", domain: "ffp.airchina.com.cn")],
            endpoints: [AirlineCapturedEndpoint(urlString: "https://ffp.airchina.com.cn/app/index/member/")]
        )
        try store.runtime?.airlineCredentialStore.save(staleCred, entitlementId: entId)

        let renewedOutcome = await store.refreshAirlineAccount(entitlementId: entId)
        XCTAssertEqual(silentCallCount, 1)
        if case .success(let snap, _, _) = renewedOutcome {
            XCTAssertEqual(snap.availableBalance, 38_404)
            XCTAssertEqual(snap.qualifyingMiles, 1_561)
            XCTAssertEqual(snap.qualifyingSegments, 1.0)
        } else {
            XCTFail("Expected silent background re-auth to succeed, got \(renewedOutcome)")
        }

        // Invalid-password error stops immediately and surfaces error reason for the native login card.
        try store.runtime?.airlineCredentialStore.save(staleCred, entitlementId: entId)
        nextSilentOutcome = .invalidCredentials(message: "登录名或密码错误")
        let badPassOutcome = await store.refreshAirlineAccount(entitlementId: entId)
        XCTAssertEqual(silentCallCount, 2)
        if case .tokenExpired(let reason) = badPassOutcome {
            XCTAssertTrue(reason.contains("登录名或密码错误"))
        } else {
            XCTFail("Expected .tokenExpired carrying invalid password message, got \(badPassOutcome)")
        }

        // Deleting the airline account wipes BOTH session cookies and saved login account credentials.
        try await store.deleteAirlineAccount(entitlementId: entId)
        XCTAssertFalse(store.hasSavedAirlineCredential(entId))
        XCTAssertFalse(store.hasSavedAirlineLoginAccount(entId))
        let loadedAfterDelete = await store.loadSavedAirlineLoginAccount(entitlementId: entId)
        XCTAssertNil(loadedAfterDelete)
    }

    func testAirlineValidityEventDetectsRollingActivityExpiryAndKeepAliveHints() throws {
        let day = CivilDate(year: 2029, month: 12, day: 31)
        let miles = ScaledQuantity(minorUnits: 804_300, unit: .miles)
        let checkpoint = EntitlementLogEntry(
            kind: .balanceCheckpoint,
            deltaMinorUnits: 804_300,
            unit: .miles,
            effectiveAt: "2026-12-28T14:51:00.000Z",
            origin: .airlineAPI
        )

        func makeAccount(id: String, issuer: String, program: String, bucketLabel: String) -> EntitlementRecord {
            var meta = AirlineMetadata(programName: program, accountTimeZone: "Asia/Shanghai")
            meta.lastRefreshedAt = "2026-12-28T14:51:00.000Z"
            meta.redeemableVerifiedAt = "2026-12-28T14:51:00.000Z"
            return EntitlementRecord(
                id: id,
                family: .pointsMilesAccount,
                issuer: issuer,
                title: "\(program)会员账户",
                valueDisplay: "8043里程",
                buckets: [
                    EntitlementBucket(label: bucketLabel, quantity: miles, expiresAt: day, kind: .redeemableExpiry)
                ],
                airlineMetadata: meta,
                logs: [checkpoint],
                state: .available
            )
        }

        let events = CalendarPlanner.planAirlineValidityEvents(entitlements: [
            makeAccount(id: "ce", issuer: "中国东方航空", program: "东方万里行", bucketLabel: "东航滚动积分到期（任意变动顺延 36 个月）"),
            makeAccount(id: "cx", issuer: "国泰航空", program: "亚洲万里通", bucketLabel: "亚洲万里通 18 个月滚动保活截止日"),
            makeAccount(id: "ca", issuer: "中国国航", program: "凤凰知音", bucketLabel: "国航预失效明细")
        ])

        let ceRolling = try XCTUnwrap(events.first { $0.entitlementID == "ce" })
        XCTAssertTrue(ceRolling.isRollingActivityExpiry)
        XCTAssertEqual(ceRolling.rollingKeepAliveHint, "任意变动顺延 36 个月")

        let cxRolling = try XCTUnwrap(events.first { $0.entitlementID == "cx" })
        XCTAssertTrue(cxRolling.isRollingActivityExpiry)
        XCTAssertEqual(cxRolling.rollingKeepAliveHint, "任意变动顺延 18 个月")

        let fixedBatch = try XCTUnwrap(events.first { $0.entitlementID == "ca" })
        XCTAssertFalse(fixedBatch.isRollingActivityExpiry)
        XCTAssertNil(fixedBatch.rollingKeepAliveHint)
    }

    func testPhoenixMilesDisplayNameAndShenzhenCoBrandCardAutoLinking() throws {
        XCTAssertEqual(AirlineMileageCatalog.displayName(for: "中国国航"), "凤凰知音")
        XCTAssertEqual(AirlineMileageCatalog.preset(for: "中国国航")?.displaySubtitle, "国航 · 深航")
        XCTAssertFalse(AirlineMileageCatalog.pickerPresets.contains { $0.issuerName == "深圳航空" })

        let container = try DatabaseContainer(inMemory: true)
        let repo = WalletRepository(container: container)
        let now = "2026-12-29T05:00:00.000Z"
        _ = try repo.saveHolding(HoldingRecord(
            id: "card-citic-szair", kind: .card, institution: "中信银行",
            name: "深航联名卡30周年特别版（金卡）", last4: "1073",
            createdAt: now, updatedAt: now
        ), now: now)
        _ = try repo.grantEntitlements([
            EntitlementRecord(
                id: "priv-citic-szair",
                family: .standingPrivilege,
                issuer: "中信银行",
                title: "消费自动累积凤凰知音（深航）里程",
                valueDisplay: "人民币 18:1",
                linkedHoldingIds: ["card-citic-szair"],
                state: .available,
                createdAt: now
            )
        ], now: now)

        let store = WorkspaceStore(container: container, fixedReferenceDate: CivilDate(year: 2026, month: 12, day: 29))
        let linked = store.linkedAirlineEarningCards(forIssuer: "中国国航")
        XCTAssertEqual(linked.map(\.holding.id), ["card-citic-szair"])
    }
}
