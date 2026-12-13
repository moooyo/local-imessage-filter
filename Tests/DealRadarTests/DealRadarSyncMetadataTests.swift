import Foundation
import Testing
@testable import DealRadarCore
@testable import DealRadarMacIngestion

@Suite("DealRadar Step 2 Sync Metadata, Tombstones & Conflict Merge Tests")
struct DealRadarSyncMetadataTests {

    @Test("Soft-delete creates sync tombstone hidden from UI/FTS5 and purges only after sync")
    func softDeleteTombstoneLifecycle() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("dealradar-sync-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let repo = try DealRepository(databaseURL: tempDir.appendingPathComponent("sync.sqlite"))
        let deal = DealItem(
            issuerName: "招商银行",
            domain: .bank,
            title: "招行周三满100减50",
            benefitSummary: "满100减50",
            rawText: "招商银行周三餐饮满100减50"
        )
        _ = try await repo.upsertLocalDeal(deal)
        #expect(try await repo.loadAllDeals().count == 1)
        #expect(await repo.searchDealIDs(query: "招商银行") == [deal.id])
        #expect(try await repo.loadDirtyDeals().count == 1)

        // Mark synced, then soft-delete.
        try await repo.markDealsSynced(ids: [deal.id])
        #expect(try await repo.loadDirtyDeals().isEmpty)

        let deletedAt = Date().addingTimeInterval(-40 * 86_400)
        _ = try await repo.softDeleteDeals(ids: [deal.id], deletedAt: deletedAt)

        // Invisible to UI & FTS5 search, but queued as dirty tombstone for CloudKit upload.
        #expect(try await repo.loadAllDeals().isEmpty)
        #expect(await repo.searchDealIDs(query: "招商银行").isEmpty)

        let dirty = try await repo.loadDirtyDeals()
        #expect(dirty.count == 1)
        #expect(dirty.first?.isDeleted == true)

        // Unsynced tombstone must NOT be purged even if older than cutoff.
        let cutoff = Date().addingTimeInterval(-30 * 86_400)
        #expect(try await repo.purgeSyncedTombstones(olderThan: cutoff) == 0)

        // Once synced, old tombstone purges cleanly.
        try await repo.markDealsSynced(ids: [deal.id])
        #expect(try await repo.purgeSyncedTombstones(olderThan: cutoff) == 1)
        #expect(try await repo.loadAllDeals(includeDeleted: true).isEmpty)
    }

    @Test("SyncMergeService enforces monotonic redemption, set-union histories, and tombstone timestamps")
    func conflictMergeSemantics() {
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let t1 = t0.addingTimeInterval(60)
        let t2 = t0.addingTimeInterval(120)

        let id = UUID()
        let hlcA = HybridLogicalClock(date: t0, logical: 1, nodeID: "mac").encodedString
        let hlcB = HybridLogicalClock(date: t1, logical: 1, nodeID: "ios").encodedString
        let eventA = CampaignProgressEvent.delta(dealID: id, periodKey: "2026-11", signedDelta: 5_000, effectiveAt: t0, origin: .manualDelta, note: "Mac 记账", sourceLabel: "手动更新", hlcTimestamp: hlcA)
        let eventB = CampaignProgressEvent.checkpoint(dealID: id, periodKey: "2026-11", authoritativeValue: 12_000, asOf: t1, origin: .screenshotCheckpoint, note: "iPhone 截图", sourceLabel: "截图识别更新", hlcTimestamp: hlcB)
        let cycleOct = CampaignCycleRecord(periodKey: "2026-10", completedAt: t0, finalValue: 20_000, targetValue: 20_000, lifecycleAtClose: .completed, earnedValueCNY: 50, earnedSummary: "50元立减金")

        let macLocal = DealItem(
            id: id,
            offerKind: .campaign,
            campaign: CampaignDetails(
                recurrence: .monthly,
                progressUnit: .cny,
                targetValue: 20_000,
                periodKey: "2026-11",
                progressEvents: [eventA],
                completedCycles: [cycleOct]
            ),
            issuerName: "兴业银行",
            domain: .bank,
            title: "兴业月月刷",
            lifecycle: .campaign(.inProgress),
            discoveredAt: t0,
            updatedAt: t1
        )

        let iphoneRemote = DealItem(
            id: id,
            offerKind: .campaign,
            campaign: CampaignDetails(
                recurrence: .monthly,
                progressUnit: .cny,
                targetValue: 20_000,
                periodKey: "2026-11",
                progressEvents: [eventB],
                completedCycles: []
            ),
            issuerName: "兴业银行",
            domain: .bank,
            title: "兴业月月刷",
            lifecycle: .campaign(.completed),
            discoveredAt: t0,
            updatedAt: t0,
            userEdited: true
        )

        // Even though Mac's non-edited timestamp is newer, iPhone's `.completed` lifecycle wins monotonically,
        // checkpoint B supersedes earlier delta A (deriving 12_000 without double-counting), and both events + Mac's cycle survive!
        let merged = SyncMergeService.merge(local: macLocal, remote: iphoneRemote)
        #expect(merged.isDone == true)
        #expect(merged.campaignLifecycle == .completed)
        #expect(merged.campaign?.currentValue == 12_000)
        #expect(merged.campaign?.progressEvents.count == 2)
        #expect(merged.campaign?.completedCycles.count == 1)

        // Newer remote tombstone deletes older local deal.
        var remoteDeleted = iphoneRemote
        remoteDeleted.isDeleted = true
        remoteDeleted.deletedAt = t2
        remoteDeleted.updatedAt = t2
        let tombMerged = SyncMergeService.merge(local: macLocal, remote: remoteDeleted)
        #expect(tombMerged.isDeleted == true)

        // Strictly newer local resurrection beats older tombstone.
        var localResurrected = macLocal
        localResurrected.updatedAt = t2.addingTimeInterval(60)
        localResurrected.userEdited = true
        let resurrected = SyncMergeService.merge(local: localResurrected, remote: remoteDeleted)
        #expect(resurrected.isDeleted == false)
    }

    @Test("DealRepository.applyRemoteDeal merges remote iPhone redemption cleanly into GRDB without push-back loop")
    func applyRemoteDealRoundTrip() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("dealradar-remote-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let repo = try DealRepository(databaseURL: tempDir.appendingPathComponent("remote.sqlite"))
        let deal = DealItem(
            issuerName: "中国国航",
            domain: .airline,
            title: "国航机票立减券",
            lifecycle: .reward(.available)
        )
        let (persisted, _) = try await repo.upsertLocalDeal(deal)
        try await repo.markDealsSynced(ids: [deal.id])

        var remoteUsed = persisted
        remoteUsed.lifecycle = .reward(.redeemed)
        remoteUsed.userEdited = true
        remoteUsed.updatedAt = Date().addingTimeInterval(30)
        remoteUsed.hlcTimestamp = HybridLogicalClock(date: Date().addingTimeInterval(30), logical: 1, nodeID: "ios").encodedString

        let (resolved, needsPushBack) = try await repo.applyRemoteDeal(remoteUsed)
        #expect(resolved.lifecycle == .reward(.redeemed))
        #expect(needsPushBack == false)
        #expect(try await repo.loadAllDeals().first?.lifecycle == .reward(.redeemed))
        // Exact match with remote means no push-back loop is triggered.
        #expect(try await repo.loadDirtyDeals().isEmpty)
    }
}
