import Foundation
import Testing
@testable import DealRadarCore
@testable import DealRadarMacIngestion

@Suite("DealRadar Relational GRDB, FTS5 & Gray-Zone Dedup Tests")
struct DealRadarRelationalFTSAndGrayZoneTests {

    @Test("Relational GRDB persists child tables, supports indexed queryDealSummaries, and hides deleted rows from FTS5")
    func relationalSchemaAndFTS5Search() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("dealradar-rel-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let dbURL = tempDir.appendingPathComponent("rel.sqlite")
        let repo = try DealRepository(databaseURL: dbURL)

        let campaignID = UUID()
        let campaign = DealItem(
            id: campaignID,
            offerKind: .campaign,
            campaign: CampaignDetails(
                recurrence: .monthly,
                progressUnit: .cny,
                targetValue: 20_000,
                rewardDescription: "50元刷卡金",
                progressEvents: [
                    CampaignProgressEvent.checkpoint(
                        dealID: campaignID,
                        periodKey: CampaignCalendar.periodKey(for: .monthly, date: Date()),
                        authoritativeValue: 12_000,
                        origin: .manualCheckpoint,
                        note: "周末消费",
                        sourceLabel: "手动更新",
                        hlcTimestamp: "0000000001-0000-mac"
                    )
                ]
            ),
            issuerName: "招商银行",
            domain: .bank,
            title: "招行月月刷满2万返50",
            benefitSummary: "满2万返50元刷卡金",
            actionEntries: [
                ActionEntry(kind: .link, label: "活动链接", value: "https://cmbchina.com/m2026")
            ],
            lifecycle: .campaign(.inProgress),
            rawText: "招商银行月月刷累计消费满20000元返50元刷卡金"
        )
        let airlineReward = DealItem(
            offerKind: .reward,
            issuerName: "中国国航",
            domain: .airline,
            title: "国航里程即将到期提醒",
            benefitSummary: "12000里程本月底过期",
            actionEntries: [
                ActionEntry(kind: .couponCode, label: "优惠码", value: "CA2026MILE")
            ],
            lifecycle: .reward(.available),
            rawText: "中国国航凤凰知音12000里程即将到期，请及时兑换"
        )

        _ = try await repo.upsertLocalDeal(campaign)
        _ = try await repo.upsertLocalDeal(airlineReward)

        let bankCampaigns = try await repo.queryDealSummaries(
            query: DealListQuery(destination: .issuer(domain: .bank, name: "招商银行"), offerKindFilter: .campaign)
        )
        #expect(bankCampaigns.count == 1)
        #expect(bankCampaigns.first?.id == campaign.id)
        #expect(bankCampaigns.first?.currentValue == 12_000)

        let airlineRewards = try await repo.queryDealSummaries(
            query: DealListQuery(destination: .pendingRewards)
        )
        #expect(airlineRewards.count == 1)
        #expect(airlineRewards.first?.id == airlineReward.id)

        // Verify FTS5 trigram search (>=3 chars) and short query fallback (1-2 chars).
        #expect(await repo.searchDealIDs(query: "招商银行") == [campaign.id])
        #expect(await repo.searchDealIDs(query: "CA2026MILE") == [airlineReward.id])
        #expect(await repo.searchDealIDs(query: "刷卡金") == [campaign.id])
        #expect(await repo.searchDealIDs(query: "国航") == [airlineReward.id])
        #expect(await repo.searchDealIDs(query: "招行") == [campaign.id])

        // Soft-delete campaign and confirm FTS5 + summary queries hide it immediately.
        _ = try await repo.softDeleteDeals(ids: [campaign.id])
        #expect(await repo.searchDealIDs(query: "招商银行").isEmpty)
        let afterDelete = try await repo.queryDealSummaries(
            query: DealListQuery(destination: .issuer(domain: .bank, name: "招商银行"))
        )
        #expect(afterDelete.isEmpty)
    }

    @Test("Gray-zone candidate finder surfaces cross-channel same-issuer offers while excluding distinct codes")
    func grayZoneCandidateDetection() {
        let now = Date()
        let smsDeal = DealItem(
            offerKind: .campaign,
            issuerName: "招商银行",
            domain: .bank,
            title: "招行信用卡消费达标返50元",
            benefitSummary: "累计消费满2万元返50元刷卡金",
            expireTime: now.addingTimeInterval(15 * 86_400),
            sourceMessageID: "messages:gz1",
            contentHash: "gz-1",
            rawText: "【招商银行】本月累计消费满2万元即可返50元刷卡金",
            discoveredAt: now
        )
        let wechatPosterDeal = DealItem(
            offerKind: .campaign,
            issuerName: "招行",
            domain: .bank,
            title: "月月刷享50元现金回馈礼遇",
            benefitSummary: "刷卡消费满2万元返50元刷卡金",
            expireTime: now.addingTimeInterval(15 * 86_400),
            sourceKind: .manualImage,
            contentHash: "gz-2",
            rawText: "微信海报：招行月月刷刷满2万元返50元刷卡金",
            discoveredAt: now
        )

        if case .unique = DeduplicationService.findDuplicate(for: wechatPosterDeal, in: [smsDeal]) {
            let candidates = DeduplicationService.findGrayZoneCandidates(for: wechatPosterDeal, in: [smsDeal])
            #expect(candidates.count == 1)
            #expect(candidates.first?.existing.id == smsDeal.id)
        } else {
            Issue.record("Expected cross-wording offer to fall into gray zone rather than deterministic auto-merge")
        }

        let voucherA = DealItem(
            issuerName: "兴业银行",
            domain: .bank,
            title: "兴业5元微信立减金",
            benefitSummary: "5元微信立减金",
            actionEntries: [ActionEntry(kind: .couponCode, label: "优惠码", value: "AAA111")],
            discoveredAt: now
        )
        let voucherB = DealItem(
            issuerName: "兴业银行",
            domain: .bank,
            title: "兴业周周领5元立减金",
            benefitSummary: "5元微信立减金",
            actionEntries: [ActionEntry(kind: .couponCode, label: "优惠码", value: "BBB222")],
            discoveredAt: now
        )
        #expect(DeduplicationService.findGrayZoneCandidates(for: voucherB, in: [voucherA]).isEmpty)
    }

    @Test("CampaignCycleRecord archives completed periods, tracks cumulative earnings, and exports to Markdown")
    func campaignCycleLedgerAndPersistence() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("dealradar-cycle-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let repo = try DealRepository(databaseURL: tempDir.appendingPathComponent("cycles.sqlite"))

        let campaign = DealItem(
            offerKind: .campaign,
            campaign: CampaignDetails(
                recurrence: .monthly,
                progressUnit: .cny,
                currentValue: 20_000,
                targetValue: 20_000,
                rewardDescription: "50元微信立减金",
                periodKey: "2026-11"
            ),
            issuerName: "兴业银行",
            domain: .bank,
            title: "兴业月月刷达标礼",
            benefitSummary: "满2万返50",
            lifecycle: .campaign(.completed)
        )
        _ = try await repo.upsertLocalDeal(campaign)

        let (updated, _) = try await repo.advanceCampaignToNextPeriod(
            dealID: campaign.id,
            earnedValueCNY: 50,
            earnedSummary: "50元微信立减金已到账",
            note: "11月达标"
        )

        #expect(updated.lifecycle == .campaign(.inProgress))
        #expect(updated.campaign?.currentValue == 0)
        #expect(updated.campaignLifecycle == .inProgress)
        #expect(updated.campaign?.completedCycles.count == 1)
        #expect(updated.campaign?.completedCycles.first?.periodKey == "2026-11")
        #expect(updated.campaign?.completedCycles.first?.earnedValueCNY == 50)

        let reloaded = try await repo.loadAllDeals()
        #expect(reloaded.first?.campaign?.completedCycles.count == 1)
        #expect(reloaded.first?.campaign?.totalRecordedEarningsCNY == 50)

        let markdown = repo.exportDealsMarkdown(reloaded)
        #expect(markdown.contains("已归档 1 期"))
        #expect(markdown.contains("¥50.00"))
    }
}
