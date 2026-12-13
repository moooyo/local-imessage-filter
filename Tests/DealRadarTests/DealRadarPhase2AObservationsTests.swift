import DealRadarCore
import Foundation
import Testing

@Suite("DealRadar Phase 2A Reactive ValueObservation & SQL Projections Tests")
struct DealRadarPhase2AObservationsTests {

    private func makeTempRepository() throws -> (DealRepository, URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("dealradar-phase2a-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dbURL = dir.appendingPathComponent("dealradar.sqlite")
        let repo = try DealRepository(databaseURL: dbURL)
        return (repo, dir)
    }

    @Test("DealSummaryRow projects firstCondition, tiered effectiveTarget, launchable primaryLinkValue, and primaryCodeValue directly in SQL")
    func testSummaryRowSQLProjections() async throws {
        let (repo, dir) = try makeTempRepository()
        defer { try? FileManager.default.removeItem(at: dir) }

        let now = Date(timeIntervalSince1970: 1_780_000_000)

        // 1. Reward with a non-URL QR code first AND a real HTTPS link second, plus a coupon code and multi-line conditions.
        let reward = DealItem(
            offerKind: .reward,
            issuerName: "微信支付",
            domain: .payment,
            title: "满 50 减 10 立减金",
            benefitSummary: "满50减10",
            conditions: ["仅限微信支付使用", "不可与其他优惠叠加"],
            expireTime: now.addingTimeInterval(24 * 3600),
            actionEntries: [
                ActionEntry(kind: .qrCode, label: "核销二维码", value: "PLAIN-QR-PAYLOAD-001"),
                ActionEntry(kind: .link, label: "领取链接", value: "https://pay.weixin.qq.com/coupon/123"),
                ActionEntry(kind: .couponCode, label: "券码", value: "WX5010")
            ],
            lifecycle: .reward(.available),
            discoveredAt: now
        )

        // 2. Multi-tier campaign where explicit targetValue == 0 (should fall back to MAX(campaign_tiers.target_value)).
        let campaign = DealItem(
            offerKind: .campaign,
            campaign: CampaignDetails(
                recurrence: .monthly,
                progressUnit: .cny,
                currentValue: 4000,
                targetValue: 0,
                tiers: [
                    CampaignTier(targetValue: 5000, rewardDescription: "30元刷卡金"),
                    CampaignTier(targetValue: 10000, rewardDescription: "100元刷卡金")
                ],
                rewardDescription: "最高 100 元刷卡金",
                periodKey: "2026-06"
            ),
            issuerName: "招商银行",
            domain: .bank,
            title: "掌上生活消费阶梯礼",
            benefitSummary: "满 10000 领 100 元刷卡金",
            expireTime: now.addingTimeInterval(15 * 24 * 3600),
            lifecycle: .campaign(.inProgress),
            discoveredAt: now.addingTimeInterval(-60)
        )

        _ = try await repo.upsertLocalDeal(reward, origin: .localIngestion)
        _ = try await repo.upsertLocalDeal(campaign, origin: .localIngestion)

        let rewardRows = try await repo.queryDealSummaries(
            query: DealListQuery(destination: .pendingRewards),
            now: now
        )
        #expect(rewardRows.count == 1)
        let r = try #require(rewardRows.first)
        #expect(r.firstCondition == "仅限微信支付使用")
        #expect(r.primaryLinkValue == "https://pay.weixin.qq.com/coupon/123")
        #expect(r.primaryLaunchURL?.absoluteString == "https://pay.weixin.qq.com/coupon/123")
        #expect(r.primaryCodeValue == "WX5010")
        #expect(r.isExpiringWithin48Hours(now: now))
        #expect(r.expiryUrgency(now: now) == .soon(days: 1))

        let campaignRows = try await repo.queryDealSummaries(
            query: DealListQuery(destination: .activeCampaigns),
            now: now
        )
        #expect(campaignRows.count == 1)
        let c = try #require(campaignRows.first)
        #expect(c.effectiveTarget == 10000)
        #expect(abs(c.progressFraction - 0.4) < 0.001)
    }

    @Test("observeMenuBarHighlights, observeArchivedDealSummaries, observeCampaignEarningsSummary, and DealDetailProjection.linkedRewards react live")
    func testNewReactiveObservationStreams() async throws {
        let (repo, dir) = try makeTempRepository()
        defer { try? FileManager.default.removeItem(at: dir) }

        let now = Date(timeIntervalSince1970: 1_780_000_000)

        let campaignID = UUID()
        let linkedRewardID = UUID()
        let expiredRewardID = UUID()

        let linkedReward = DealItem(
            id: linkedRewardID,
            offerKind: .reward,
            issuerName: "中国工商银行",
            domain: .bank,
            title: "工行 60 元立减金已到账",
            benefitSummary: "60 元立减金",
            expireTime: now.addingTimeInterval(18 * 3600),
            lifecycle: .reward(.available),
            discoveredAt: now
        )

        let campaign = DealItem(
            id: campaignID,
            offerKind: .campaign,
            campaign: CampaignDetails(
                recurrence: .monthly,
                progressUnit: .cny,
                currentValue: 1500,
                targetValue: 3000,
                rewardDescription: "60 元微信立减金",
                periodKey: "2026-06",
                linkedRewardDealIDs: [linkedRewardID],
                completedCycles: [
                    CampaignCycleRecord(
                        id: UUID(),
                        periodKey: "2026-05",
                        completedAt: now.addingTimeInterval(-10 * 24 * 3600),
                        finalValue: 3200,
                        targetValue: 3000,
                        lifecycleAtClose: .completed,
                        earnedValueCNY: 60,
                        earnedSummary: "60 元微信立减金"
                    ),
                    CampaignCycleRecord(
                        id: UUID(),
                        periodKey: "2026-04",
                        completedAt: now.addingTimeInterval(-40 * 24 * 3600),
                        finalValue: 3050,
                        targetValue: 3000,
                        lifecycleAtClose: .completed,
                        earnedValueCNY: 60,
                        earnedSummary: "60 元微信立减金"
                    )
                ]
            ),
            issuerName: "中国工商银行",
            domain: .bank,
            title: "爱购消费季月度返现",
            benefitSummary: "返现 60 元",
            expireTime: now.addingTimeInterval(20 * 24 * 3600),
            lifecycle: .campaign(.inProgress),
            discoveredAt: now.addingTimeInterval(-3600)
        )

        let expiredReward = DealItem(
            id: expiredRewardID,
            offerKind: .reward,
            issuerName: "交通银行",
            domain: .bank,
            title: "上月已过期立减金",
            benefitSummary: "10 元立减金",
            expireTime: now.addingTimeInterval(-7200),
            lifecycle: .reward(.available),
            discoveredAt: now.addingTimeInterval(-100_000)
        )

        // Insert reward before campaign so the campaign's deal_links FK target exists.
        _ = try await repo.upsertLocalDeal(linkedReward, origin: .localIngestion)
        _ = try await repo.upsertLocalDeal(campaign, origin: .localIngestion)
        _ = try await repo.upsertLocalDeal(expiredReward, origin: .localIngestion)

        // 1. MenuBar highlights puts actionable reward before campaign, and excludes expired reward.
        var menuStream = repo.observeMenuBarHighlights(limit: 5, nowProvider: { now }).makeAsyncIterator()
        let highlights = try #require(try await menuStream.next())
        #expect(highlights.map(\.id) == [linkedRewardID, campaignID])

        // 2. Earnings summary aggregates completed_cycles in SQL without hydrating DealItems.
        var earningsStream = repo.observeCampaignEarningsSummary().makeAsyncIterator()
        let earnings = try #require(try await earningsStream.next())
        #expect(earnings.completedCyclesCount == 2)
        #expect(abs(earnings.totalRecordedEarningsCNY - 120) < 0.001)

        // 3. DealDetailProjection hydrates linkedRewards from deal_links.
        let detail = try #require(try await repo.fetchDealDetail(id: campaignID))
        #expect(detail.linkedRewards.map(\.id) == [linkedRewardID])

        // 4. Archived stream initially contains expiredReward, and reactively includes linkedReward after redemption.
        let archivedTask = Task<[DealSummaryRow], Error> {
            var latest: [DealSummaryRow] = []
            for try await rows in repo.observeArchivedDealSummaries(nowProvider: { now }) {
                latest = rows
                if rows.contains(where: { $0.id == linkedRewardID }) {
                    break
                }
            }
            return latest
        }

        try await Task.sleep(nanoseconds: 50_000_000)
        _ = try await repo.transitionLifecycle(dealID: linkedRewardID, to: .reward(.redeemed))

        let archivedRows = try await archivedTask.value
        let archivedIDs = Set(archivedRows.map(\.id))
        #expect(archivedIDs.contains(expiredRewardID))
        #expect(archivedIDs.contains(linkedRewardID))
        #expect(!archivedIDs.contains(campaignID))
    }

    @Test("Fast indexed deduplication helpers detect existing sourceMessageID, contentHash, and expired IDs without full hydration")
    func testFastIndexedLookupHelpers() async throws {
        let (repo, dir) = try makeTempRepository()
        defer { try? FileManager.default.removeItem(at: dir) }

        let now = Date(timeIntervalSince1970: 1_780_000_000)

        let active = DealItem(
            offerKind: .reward,
            issuerName: "中国银行",
            domain: .bank,
            title: "中行 20 元立减金",
            expireTime: now.addingTimeInterval(5 * 24 * 3600),
            lifecycle: .reward(.available),
            sourceMessageID: "msg-active-1",
            contentHash: "hash-active-1",
            discoveredAt: now
        )
        let expired = DealItem(
            offerKind: .reward,
            issuerName: "中国银行",
            domain: .bank,
            title: "中行过期券",
            expireTime: now.addingTimeInterval(-3600),
            lifecycle: .reward(.available),
            sourceMessageID: "msg-expired-2",
            contentHash: "hash-expired-2",
            discoveredAt: now.addingTimeInterval(-86400)
        )

        _ = try await repo.upsertLocalDeal(active, origin: .localIngestion)
        _ = try await repo.upsertLocalDeal(expired, origin: .localIngestion)

        #expect(await repo.hasDealMatching(sourceMessageID: "msg-active-1", contentHash: "other"))
        #expect(await repo.hasDealMatching(sourceMessageID: nil, contentHash: "hash-expired-2"))
        #expect(!(await repo.hasDealMatching(sourceMessageID: "missing", contentHash: "missing")))

        let keys = await repo.loadDealDeduplicationKeys()
        #expect(keys.messageIDs == Set(["msg-active-1", "msg-expired-2"]))
        #expect(keys.contentHashes == Set(["hash-active-1", "hash-expired-2"]))

        let expiredIDs = try await repo.loadExpiredDealIDs(now: now)
        #expect(expiredIDs == [expired.id])
    }

    @Test("DealListQuery defaults to newest discovered first while preserving explicit expiringSoon ordering")
    func testDefaultSortOrderIsNewestDiscoveredFirst() async throws {
        let (repo, dir) = try makeTempRepository()
        defer { try? FileManager.default.removeItem(at: dir) }

        let now = Date(timeIntervalSince1970: 1_780_000_000)

        let olderButExpiringSoon = DealItem(
            issuerName: "招商银行",
            domain: .bank,
            title: "较早发现但明天到期立减金",
            benefitSummary: "满 50 减 10",
            expireTime: now.addingTimeInterval(12 * 3600),
            lifecycle: .reward(.available),
            discoveredAt: now.addingTimeInterval(-7200)
        )
        let newerWithLaterExpiry = DealItem(
            issuerName: "建设银行",
            domain: .bank,
            title: "最新发现的月度立减金",
            benefitSummary: "满 100 减 20",
            expireTime: now.addingTimeInterval(20 * 24 * 3600),
            lifecycle: .reward(.available),
            discoveredAt: now.addingTimeInterval(-60)
        )

        _ = try await repo.upsertLocalDeal(olderButExpiringSoon, origin: .localIngestion)
        _ = try await repo.upsertLocalDeal(newerWithLaterExpiry, origin: .localIngestion)

        let defaultQuery = DealListQuery(destination: .pendingRewards)
        #expect(defaultQuery.sortOrder == .newest)

        let defaultRows = try await repo.queryDealSummaries(query: defaultQuery, now: now)
        #expect(defaultRows.map(\.id) == [newerWithLaterExpiry.id, olderButExpiringSoon.id])

        let expiringRows = try await repo.queryDealSummaries(
            query: DealListQuery(destination: .pendingRewards, sortOrder: .expiringSoon),
            now: now
        )
        #expect(expiringRows.map(\.id) == [olderButExpiringSoon.id, newerWithLaterExpiry.id])
    }

    @Test("SortOrderStore persists user preference with .newest default and MenuBar highlights honor sortOrder")
    func testSortOrderPersistenceAndMenuBarOrdering() async throws {
        let suiteName = "com.dealradar.test.sortOrder.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let key = "sortOrder"
        #expect(SortOrderStore.load(key: key, defaults: defaults) == .newest)

        SortOrderStore.save(.expiringSoon, key: key, defaults: defaults)
        #expect(SortOrderStore.load(key: key, defaults: defaults) == .expiringSoon)

        SortOrderStore.save(.newest, key: key, defaults: defaults)
        #expect(SortOrderStore.load(key: key, defaults: defaults) == .newest)

        defaults.set("invalid_order", forKey: key)
        #expect(SortOrderStore.load(key: key, defaults: defaults) == .newest)

        let (repo, dir) = try makeTempRepository()
        defer { try? FileManager.default.removeItem(at: dir) }

        let now = Date(timeIntervalSince1970: 1_780_000_000)
        let olderReward = DealItem(
            offerKind: .reward,
            issuerName: "招商银行",
            domain: .bank,
            title: "较早发现的临期立减金",
            benefitSummary: "10 元立减金",
            expireTime: now.addingTimeInterval(6 * 3600),
            lifecycle: .reward(.available),
            discoveredAt: now.addingTimeInterval(-3600)
        )
        let newerCampaign = DealItem(
            offerKind: .campaign,
            issuerName: "建设银行",
            domain: .bank,
            title: "刚刚发现的月度达标活动",
            benefitSummary: "满 5000 领 50 元",
            expireTime: now.addingTimeInterval(15 * 24 * 3600),
            lifecycle: .campaign(.inProgress),
            discoveredAt: now
        )

        _ = try await repo.upsertLocalDeal(olderReward, origin: .localIngestion)
        _ = try await repo.upsertLocalDeal(newerCampaign, origin: .localIngestion)

        var newestStream = repo.observeMenuBarHighlights(limit: 5, nowProvider: { now }).makeAsyncIterator()
        let newestRows = try #require(try await newestStream.next())
        #expect(newestRows.map(\.id) == [newerCampaign.id, olderReward.id])

        var expiringStream = repo.observeMenuBarHighlights(limit: 5, sortOrder: .expiringSoon, nowProvider: { now }).makeAsyncIterator()
        let expiringRows = try #require(try await expiringStream.next())
        #expect(expiringRows.map(\.id) == [olderReward.id, newerCampaign.id])

        // WidgetSnapshotStore also honors sortOrder (defaults to .newest)
        let newerReward = DealItem(
            offerKind: .reward,
            issuerName: "交通银行",
            domain: .bank,
            title: "最新发现的 20 元立减金",
            benefitSummary: "20 元立减金",
            expireTime: now.addingTimeInterval(20 * 24 * 3600),
            lifecycle: .reward(.available),
            discoveredAt: now.addingTimeInterval(-30)
        )
        let newestWidget = WidgetSnapshotStore.buildSnapshot(from: [olderReward, newerReward], now: now)
        #expect(newestWidget.topRewardTitle == newerReward.title)
        let expiringWidget = WidgetSnapshotStore.buildSnapshot(from: [olderReward, newerReward], sortOrder: .expiringSoon, now: now)
        #expect(expiringWidget.topRewardTitle == olderReward.title)

        // Background widget subscriber preserves the dynamic sortOrderProvider across repository writes
        let snapshotURL = dir.appendingPathComponent("widget-snapshot.json")
        let futureNow = Date()
        let liveOlderSoon = DealItem(
            offerKind: .reward,
            issuerName: "招商银行",
            domain: .bank,
            title: "背景写入测试-较早发现临期",
            benefitSummary: "10 元立减金",
            expireTime: futureNow.addingTimeInterval(3600),
            lifecycle: .reward(.available),
            discoveredAt: futureNow.addingTimeInterval(-3600)
        )
        let liveNewerLater = DealItem(
            offerKind: .reward,
            issuerName: "交通银行",
            domain: .bank,
            title: "背景写入测试-最新发现",
            benefitSummary: "20 元立减金",
            expireTime: futureNow.addingTimeInterval(20 * 24 * 3600),
            lifecycle: .reward(.available),
            discoveredAt: futureNow
        )
        let subTask = DealRepositorySubscribers.startWidgetSnapshotSubscriber(
            repository: repo,
            snapshotURL: snapshotURL,
            debounceNanoseconds: 10_000_000,
            sortOrderProvider: { .expiringSoon }
        )
        defer { subTask.cancel() }
        _ = try await repo.upsertLocalDeal(liveOlderSoon, origin: .localIngestion)
        _ = try await repo.upsertLocalDeal(liveNewerLater, origin: .localIngestion)
        try await Task.sleep(nanoseconds: 120_000_000)
        let writtenSnapshot = try #require(WidgetSnapshotStore.read(from: snapshotURL))
        #expect(writtenSnapshot.topRewardTitle == liveOlderSoon.title)
    }
}
