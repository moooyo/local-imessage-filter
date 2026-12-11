import Foundation
import Testing
@testable import DealRadar

@Suite("DealRadar Step 2 Sync Metadata, Tombstones & Conflict Merge Tests")
struct DealRadarSyncMetadataTests {

    @Test("Soft-delete creates sync tombstone hidden from UI/FTS5 and purges only after sync")
    func softDeleteTombstoneLifecycle() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("dealradar-sync-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let db = try DatabaseService(databaseURL: tempDir.appendingPathComponent("sync.sqlite"))
        let deal = DealItem(
            issuerName: "招商银行",
            domain: .bank,
            title: "招行周三满100减50",
            benefitSummary: "满100减50",
            rawText: "招商银行周三餐饮满100减50"
        )
        try db.upsertDeal(deal)
        #expect(try db.loadAllDeals().count == 1)
        #expect(db.searchDealIDs(query: "招商银行") == [deal.id])
        #expect(try db.loadDirtyDeals().count == 1)

        // Mark synced, then soft-delete.
        try db.markDealsSynced(ids: [deal.id])
        #expect(try db.loadDirtyDeals().isEmpty)

        let deletedAt = Date().addingTimeInterval(-40 * 86_400)
        try db.deleteDeal(id: deal.id, deletedAt: deletedAt)

        // Invisible to UI & FTS5 search, but queued as dirty tombstone for CloudKit upload.
        #expect(try db.loadAllDeals().isEmpty)
        #expect(try db.queryDeals(domain: .bank).isEmpty)
        #expect(db.searchDealIDs(query: "招商银行").isEmpty)

        let dirty = try db.loadDirtyDeals()
        #expect(dirty.count == 1)
        #expect(dirty.first?.isDeleted == true)

        // Unsynced tombstone must NOT be purged even if older than cutoff.
        let cutoff = Date().addingTimeInterval(-30 * 86_400)
        #expect(try db.purgeSyncedTombstones(olderThan: cutoff) == 0)

        // Once synced, old tombstone purges cleanly.
        try db.markDealsSynced(ids: [deal.id])
        #expect(try db.purgeSyncedTombstones(olderThan: cutoff) == 1)
        #expect(try db.queryDeals(includeDeleted: true).isEmpty)
    }

    @Test("SyncMergeService enforces monotonic redemption, set-union histories, and tombstone timestamps")
    func conflictMergeSemantics() {
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let t1 = t0.addingTimeInterval(60)
        let t2 = t0.addingTimeInterval(120)

        let entryA = ProgressEntry(timestamp: t0, valueAfter: 5_000, delta: 5_000, note: "Mac 记账", sourceLabel: "手动更新")
        let entryB = ProgressEntry(timestamp: t1, valueAfter: 12_000, delta: 7_000, note: "iPhone 截图", sourceLabel: "截图识别更新")
        let cycleOct = CampaignCycleRecord(periodKey: "2026-10", completedAt: t0, finalValue: 20_000, targetValue: 20_000, stageAtClose: .completed, earnedValueCNY: 50, earnedSummary: "50元立减金")

        let id = UUID()
        let macLocal = DealItem(
            id: id,
            offerKind: .campaign,
            campaign: CampaignDetails(
                recurrence: .monthly,
                stage: .inProgress,
                progressUnit: .cny,
                currentValue: 5_000,
                targetValue: 20_000,
                periodKey: "2026-11",
                progressHistory: [entryA],
                completedCycles: [cycleOct]
            ),
            issuerName: "兴业银行",
            domain: .bank,
            title: "兴业月月刷",
            status: .unused,
            discoveredAt: t0,
            updatedAt: t1
        )

        let iphoneRemote = DealItem(
            id: id,
            offerKind: .campaign,
            campaign: CampaignDetails(
                recurrence: .monthly,
                stage: .completed,
                progressUnit: .cny,
                currentValue: 12_000,
                targetValue: 20_000,
                periodKey: "2026-11",
                progressHistory: [entryB],
                completedCycles: []
            ),
            issuerName: "兴业银行",
            domain: .bank,
            title: "兴业月月刷",
            status: .used,
            discoveredAt: t0,
            updatedAt: t0,
            userEdited: true
        )

        // Even though Mac's non-edited timestamp is newer, iPhone's `.used` redemption wins monotonically
        // AND both progress entries + Mac's archived cycle ledger survive via set union!
        let merged = SyncMergeService.merge(local: macLocal, remote: iphoneRemote)
        #expect(merged.status == .used)
        #expect(merged.campaign?.stage == .completed)
        #expect(merged.campaign?.currentValue == 12_000)
        #expect(merged.campaign?.progressHistory.count == 2)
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

    @Test("DatabaseService.applyRemoteDeal merges remote iPhone redemption cleanly into local SQLite")
    func applyRemoteDealRoundTrip() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("dealradar-remote-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let db = try DatabaseService(databaseURL: tempDir.appendingPathComponent("remote.sqlite"))
        let deal = DealItem(
            issuerName: "中国国航",
            domain: .airline,
            title: "国航机票立减券",
            status: .unused
        )
        try db.upsertDeal(deal)
        try db.markDealsSynced(ids: [deal.id])

        var remoteUsed = deal
        remoteUsed.status = .used
        remoteUsed.userEdited = true
        remoteUsed.updatedAt = Date().addingTimeInterval(30)

        let resolved = try db.applyRemoteDeal(remoteUsed)
        #expect(resolved.status == .used)
        #expect(try db.loadAllDeals().first?.status == .used)
        // Exact match with remote means no push-back loop is triggered.
        #expect(try db.loadDirtyDeals().isEmpty)
    }
}
