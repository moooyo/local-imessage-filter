import CoreGraphics
import DealRadarCore
import DealRadarSync
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers

@Suite("DealRadar Code Review Hardening Regression Tests")
struct DealRadarCodeReviewHardeningTests {

    private func makeTempRepository(label: String) throws -> (DealRepository, URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("dealradar-hardening-\(label)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dbURL = dir.appendingPathComponent("dealradar.sqlite")
        let repo = try DealRepository(databaseURL: dbURL)
        return (repo, dir)
    }

    private func makePNGData(seed: UInt8) throws -> Data {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let ctx = try #require(CGContext(
            data: nil,
            width: 32,
            height: 32,
            bitsPerComponent: 8,
            bytesPerRow: 32 * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        ctx.setFillColor(
            red: CGFloat(seed) / 255.0,
            green: CGFloat((seed &* 3) & 0xFF) / 255.0,
            blue: CGFloat((seed &* 7) & 0xFF) / 255.0,
            alpha: 1.0
        )
        ctx.fill(CGRect(x: 0, y: 0, width: 32, height: 32))
        let cgImage = try #require(ctx.makeImage())
        let data = NSMutableData()
        let dest = try #require(CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, cgImage, nil)
        #expect(CGImageDestinationFinalize(dest))
        return data as Data
    }

    @Test("Cross-device dedup retains reparented loser progress events and action entries in GRDB even after tombstone purge")
    func testCrossDeviceDedupRetainsWinnerChildrenAfterTombstonePurge() async throws {
        let (repo, dir) = try makeTempRepository(label: "dedup")
        defer { try? FileManager.default.removeItem(at: dir) }

        let now = Date(timeIntervalSince1970: 1_782_000_000)
        // Deterministic UUID ordering so winnerID < loserID lexicographically.
        let winnerID = try #require(UUID(uuidString: "00000000-0000-4000-8000-000000000001"))
        let loserID = try #require(UUID(uuidString: "00000000-0000-4000-8000-000000000002"))
        let loserEventID = UUID()
        let loserCodeID = UUID()

        let winner = DealItem(
            id: winnerID,
            offerKind: .campaign,
            campaign: CampaignDetails(
                recurrence: .monthly,
                progressUnit: .cny,
                currentValue: 0,
                targetValue: 5000,
                rewardDescription: "50 元刷卡金",
                periodKey: "2026-06"
            ),
            issuerName: "招商银行",
            domain: .bank,
            title: "招行 6 月消费达标礼",
            benefitSummary: "满 5000 赠 50 元刷卡金",
            expireTime: now.addingTimeInterval(15 * 86_400),
            lifecycle: .campaign(.inProgress),
            contentHash: "shared-content-hash-cmb",
            discoveredAt: now
        )

        let loserEvent = CampaignProgressEvent.delta(
            id: loserEventID,
            dealID: loserID,
            periodKey: "2026-06",
            signedDelta: 1200,
            effectiveAt: now.addingTimeInterval(60),
            origin: .manualDelta,
            note: "iPhone 手动记一笔",
            sourceLabel: "iPhone",
            createdAt: now.addingTimeInterval(60),
            hlcTimestamp: "2026-06-20T00:01:00.000Z-0001-iphone"
        )
        var loserCampaign = CampaignDetails(
            recurrence: .monthly,
            progressUnit: .cny,
            currentValue: 1200,
            targetValue: 5000,
            rewardDescription: "50 元刷卡金",
            periodKey: "2026-06",
            progressEvents: [loserEvent]
        )
        loserCampaign.recomputeDerivedProgress()

        let loser = DealItem(
            id: loserID,
            offerKind: .campaign,
            campaign: loserCampaign,
            issuerName: "招商银行",
            domain: .bank,
            title: "招行 6 月消费达标礼",
            benefitSummary: "满 5000 赠 50 元刷卡金",
            expireTime: now.addingTimeInterval(15 * 86_400),
            actionEntries: [
                ActionEntry(id: loserCodeID, kind: .couponCode, label: "报名码", value: "CMB2026JUNE")
            ],
            lifecycle: .campaign(.inProgress),
            contentHash: "shared-content-hash-cmb",
            discoveredAt: now.addingTimeInterval(30)
        )

        _ = try await repo.upsertLocalDeal(winner, origin: .localIngestion)
        _ = try await repo.upsertLocalDeal(loser, origin: .localIngestion, preserveExistingLedger: false)

        let directives = try await repo.applyCrossDeviceDedup(now: now.addingTimeInterval(120))
        #expect(directives.count == 1)
        #expect(directives[0].loserTombstone.actionEntries.isEmpty)
        #expect(directives[0].loserTombstone.campaign?.progressEvents.isEmpty == true)

        // Reload winner from GRDB immediately after dedup.
        let reloadedWinner = try #require(await repo.loadDeal(id: winnerID))
        #expect(reloadedWinner.campaign?.progressEvents.map(\.id) == [loserEventID])
        #expect(abs((reloadedWinner.campaign?.currentValue ?? 0) - 1200) < 0.001)
        #expect(reloadedWinner.actionEntries.contains(where: { $0.id == loserCodeID && $0.value == "CMB2026JUNE" }))

        // Mark tombstone synced and purge it -> winner MUST still own E1 and C1!
        try await repo.markDealsSynced(ids: [loserID])
        let purged = try await repo.purgeSyncedTombstones(olderThan: now.addingTimeInterval(3600))
        #expect(purged == 1)

        let afterPurgeWinner = try #require(await repo.loadDeal(id: winnerID))
        #expect(afterPurgeWinner.campaign?.progressEvents.map(\.id) == [loserEventID])
        #expect(abs((afterPurgeWinner.campaign?.currentValue ?? 0) - 1200) < 0.001)
        #expect(afterPurgeWinner.actionEntries.contains(where: { $0.id == loserCodeID }))
    }

    @Test("confirmTransactionMatch binds exact older delta event ID and is strictly idempotent on repeated calls")
    func testConfirmTransactionMatchExactBindingAndIdempotency() async throws {
        let (repo, dir) = try makeTempRepository(label: "confirm-txn")
        defer { try? FileManager.default.removeItem(at: dir) }

        let baseTime = Date(timeIntervalSince1970: 1_782_000_000)
        let t10 = baseTime.addingTimeInterval(10 * 3600)
        let t12 = baseTime.addingTimeInterval(12 * 3600)
        let periodKey = CampaignCalendar.periodKey(for: .monthly, date: t10)

        let campaignID = UUID()
        let campaign = DealItem(
            id: campaignID,
            offerKind: .campaign,
            campaign: CampaignDetails(
                recurrence: .monthly,
                progressUnit: .cny,
                currentValue: 0,
                targetValue: 5000,
                rewardDescription: "50 元",
                periodKey: periodKey
            ),
            issuerName: "中国银行",
            domain: .bank,
            title: "中行月度消费礼",
            expireTime: t12.addingTimeInterval(15 * 86_400),
            lifecycle: .campaign(.inProgress),
            discoveredAt: baseTime
        )
        _ = try await repo.upsertLocalDeal(campaign, origin: .localIngestion)

        // Newer manual delta at 12:00 (+800) so `progressEvents.first` sorts to 12:00, NOT 10:00!
        let newer = try await repo.appendProgressDeltaReturningEvent(
            dealID: campaignID,
            signedDelta: 800,
            effectiveAt: t12,
            origin: .manualDelta,
            note: "12点手动记账",
            sourceLabel: "手动"
        )

        // Older pending SMS transaction at 10:00 (+400).
        let txn = TransactionEvent(
            issuerName: "中国银行",
            transactionTime: t10,
            amount: 400,
            sourceMessageID: "sms-boc-10",
            dedupHash: "hash-boc-10",
            sanitizedSnippet: "中行消费 400"
        )
        _ = try await repo.insertTransactionEventIfNew(txn)
        let match = TransactionMatchRecord(
            transactionID: txn.id,
            dealID: campaignID,
            periodKey: periodKey,
            deltaValue: 400,
            unit: .cny,
            status: .pendingConfirm,
            matchedAt: t10
        )
        try await repo.upsertTransactionMatch(match)

        // Confirm twice (simulating double-tap) -> must only count +400 ONCE (800 + 400 = 1200).
        let (firstDeal, firstDerived) = try await repo.confirmTransactionMatch(matchID: match.id)
        let (_, secondDerived) = try await repo.confirmTransactionMatch(matchID: match.id)
        #expect(abs(firstDerived.currentValue - 1200) < 0.001)
        #expect(abs(secondDerived.currentValue - 1200) < 0.001)
        #expect(firstDeal.campaign?.progressEvents.count == 2)

        // Excluding the 12:00 manual delta must NOT revert the 10:00 transaction match!
        _ = try await repo.setProgressEventExcluded(dealID: campaignID, eventID: newer.event.id, isExcluded: true)
        let matchesAfterNewerExcluded = try await repo.loadTransactionMatches(forDealID: campaignID)
        #expect(matchesAfterNewerExcluded.first?.status == .applied)

        // Excluding the actual 10:00 transaction delta MUST revert the 10:00 transaction match!
        let olderEventID = try #require(
            firstDeal.campaign?.progressEvents.first(where: { $0.id != newer.event.id })?.id
        )
        _ = try await repo.setProgressEventExcluded(dealID: campaignID, eventID: olderEventID, isExcluded: true)
        let matchesAfterOlderExcluded = try await repo.loadTransactionMatches(forDealID: campaignID)
        #expect(matchesAfterOlderExcluded.first?.status == .reverted)
    }

    @Test("Explicit restore on an expired deal with past expireTime clears expireTime while preserving rawTimeText")
    func testExplicitRestoreClearsPastExpireTime() async throws {
        let (repo, dir) = try makeTempRepository(label: "restore-expired")
        defer { try? FileManager.default.removeItem(at: dir) }

        let now = Date()
        let deal = DealItem(
            offerKind: .reward,
            issuerName: "支付宝",
            domain: .payment,
            title: "10 元出行立减券",
            expireTime: now.addingTimeInterval(-86_400),
            rawTimeText: "昨日 23:59 前有效",
            lifecycle: .reward(.available),
            discoveredAt: now.addingTimeInterval(-3 * 86_400)
        )
        _ = try await repo.upsertLocalDeal(deal, origin: .localIngestion)

        let expiredBefore = try await repo.queryDealSummaries(query: DealListQuery(destination: .expired), now: now)
        #expect(expiredBefore.map(\.id) == [deal.id])

        let (restored, _) = try await repo.transitionLifecycle(
            dealID: deal.id,
            to: .reward(.available),
            explicitRestore: true
        )
        #expect(restored.expireTime == nil)
        #expect(restored.rawTimeText == "昨日 23:59 前有效")
        #expect(restored.restoreEpoch == 1)
        #expect(!restored.isEffectivelyExpired(now: now))

        let pendingAfter = try await repo.queryDealSummaries(query: DealListQuery(destination: .pendingRewards), now: now)
        let expiredAfter = try await repo.queryDealSummaries(query: DealListQuery(destination: .expired), now: now)
        #expect(pendingAfter.map(\.id) == [deal.id])
        #expect(expiredAfter.isEmpty)
    }

    @Test("Concurrent AttachmentStore ingestion and GC never delete an in-flight or freshly ingested attachment file")
    func testConcurrentAttachmentIngestionAndZeroGraceGC() async throws {
        let (repo, dir) = try makeTempRepository(label: "att-race")
        defer { try? FileManager.default.removeItem(at: dir) }

        let payloads: [Data] = try (1...16).map { try makePNGData(seed: UInt8($0 * 13)) }

        try await withThrowingTaskGroup(of: Void.self) { group in
            for (idx, png) in payloads.enumerated() {
                group.addTask {
                    let stored = try await repo.attachments.ingestImageData(png)
                    // Immediately bind to a deal so once ingested it is referenced.
                    let deal = DealItem(
                        offerKind: .reward,
                        issuerName: "中国银行",
                        domain: .bank,
                        title: "并发海报 \(idx)",
                        lifecycle: .reward(.available),
                        imageFilePaths: [stored.fileURL.path]
                    )
                    _ = try await repo.upsertLocalDeal(deal, origin: .localIngestion)
                }
            }
            for _ in 0..<8 {
                group.addTask {
                    // Settings manual GC uses a 60s grace window so in-flight imports are never raced.
                    _ = try await repo.attachments.runGarbageCollection(graceInterval: 60)
                }
            }
            try await group.waitForAll()
        }

        // Every deal's attachment file MUST still exist on disk after the concurrent storm and a subsequent zero-grace GC.
        _ = try await repo.attachments.runGarbageCollection(graceInterval: 0)
        let deals = try await repo.loadAllDeals()
        #expect(deals.count == payloads.count)
        for deal in deals {
            let path = try #require(deal.imageFilePaths.first)
            #expect(FileManager.default.fileExists(atPath: path))
        }
    }

    @Test("CloudKitSyncCoordinator.stop() resets status to idle cleanly")
    func testCoordinatorStopResetsStatus() throws {
        let (repo, dir) = try makeTempRepository(label: "stop-sync")
        defer { try? FileManager.default.removeItem(at: dir) }

        let coordinator = CloudKitSyncCoordinator(repository: repo)
        coordinator.attachRepositorySubscriber()
        coordinator.stop()
        #expect(coordinator.status == .idle)
    }

    @Test("SyncMergeService preserves restored expireTime == nil across offline edits symmetrically and strips redirect tombstone children")
    func testSyncMergePreservesRestoreExpireTimeAndStripsRedirectChildren() {
        let now = Date(timeIntervalSince1970: 1_782_100_000)
        let yesterday = now.addingTimeInterval(-86_400)
        let dealID = UUID()

        let restoredSide = DealItem(
            id: dealID,
            offerKind: .reward,
            issuerName: "微信支付",
            domain: .payment,
            title: "10 元立减金",
            expireTime: nil,
            rawTimeText: "昨日有效",
            lifecycle: .reward(.available),
            restoreEpoch: 1,
            updatedAt: now,
            hlcTimestamp: "2026-06-21T00:00:00.000Z-0001-mac",
            userEdited: true
        )
        let offlineEditSide = DealItem(
            id: dealID,
            offerKind: .reward,
            issuerName: "微信支付",
            domain: .payment,
            title: "10 元立减金（备注）",
            expireTime: yesterday,
            rawTimeText: "昨日有效",
            lifecycle: .reward(.available),
            restoreEpoch: 0,
            isRead: true,
            updatedAt: now.addingTimeInterval(60),
            hlcTimestamp: "2026-06-21T00:01:00.000Z-0001-iphone"
        )

        let ab = SyncMergeService.merge(local: restoredSide, remote: offlineEditSide)
        let ba = SyncMergeService.merge(local: offlineEditSide, remote: restoredSide)
        #expect(ab == ba)
        #expect(ab.restoreEpoch == 1)
        #expect(ab.expireTime == nil)
        #expect(!ab.isEffectivelyExpired(now: now))

        // Redirect tombstone merge strips child collections even when local edit has newer HLC.
        let winnerTarget = UUID()
        let localWithChildren = DealItem(
            id: dealID,
            offerKind: .reward,
            issuerName: "微信支付",
            domain: .payment,
            title: "本地旧副本",
            actionEntries: [ActionEntry(kind: .couponCode, label: "码", value: "CODE1")],
            lifecycle: .reward(.available),
            updatedAt: now.addingTimeInterval(120),
            hlcTimestamp: "2026-06-21T00:02:00.000Z-0001-mac"
        )
        let remoteRedirect = DealItem(
            id: dealID,
            offerKind: .reward,
            issuerName: "微信支付",
            domain: .payment,
            title: "远端重定向墓碑",
            lifecycle: .reward(.available),
            updatedAt: now,
            hlcTimestamp: "2026-06-21T00:00:00.000Z-0001-iphone",
            isDeleted: true,
            deletedAt: now,
            mergedIntoID: winnerTarget
        )
        let mergedRedirect = SyncMergeService.merge(local: localWithChildren, remote: remoteRedirect)
        #expect(mergedRedirect.isDeleted == true)
        #expect(mergedRedirect.mergedIntoID == winnerTarget)
        #expect(mergedRedirect.actionEntries.isEmpty)
        #expect(mergedRedirect.imageFilePaths.isEmpty)
    }

    @Test("Cross-device dedup cleans up un-reparented loser action_entries and releases loser-only attachments for GC")
    func testCrossDeviceDedupCleansUnreparentedLoserActionEntriesForGC() async throws {
        let (repo, dir) = try makeTempRepository(label: "dedup-gc")
        defer { try? FileManager.default.removeItem(at: dir) }

        let now = Date(timeIntervalSince1970: 1_782_200_000)
        let winnerID = try #require(UUID(uuidString: "00000000-0000-4000-8000-000000000011"))
        let loserID = try #require(UUID(uuidString: "00000000-0000-4000-8000-000000000012"))

        let winnerPNG = try makePNGData(seed: 42)
        let winnerStored = try await repo.attachments.ingestImageData(winnerPNG, now: now.addingTimeInterval(-3600))
        let loserOnlyPNG = try makePNGData(seed: 99)
        let loserStored = try await repo.attachments.ingestImageData(loserOnlyPNG, now: now.addingTimeInterval(-3600))

        let winner = DealItem(
            id: winnerID,
            offerKind: .reward,
            issuerName: "招商银行",
            domain: .bank,
            title: "招行 20 元立减金",
            actionEntries: [ActionEntry(kind: .qrCode, label: "核销码", value: "QR-SAME", imagePath: winnerStored.fileURL.path)],
            lifecycle: .reward(.available),
            contentHash: "shared-qr-hash",
            discoveredAt: now
        )
        // Loser carries a semantically identical QR entry (different UUID!) with a loser-only attachment.
        let loser = DealItem(
            id: loserID,
            offerKind: .reward,
            issuerName: "招商银行",
            domain: .bank,
            title: "招行 20 元立减金",
            actionEntries: [ActionEntry(kind: .qrCode, label: "核销码", value: "QR-SAME", imagePath: loserStored.fileURL.path)],
            lifecycle: .reward(.available),
            contentHash: "shared-qr-hash",
            discoveredAt: now.addingTimeInterval(10)
        )

        _ = try await repo.upsertLocalDeal(winner, origin: .localIngestion)
        _ = try await repo.upsertLocalDeal(loser, origin: .localIngestion)

        let directives = try await repo.applyCrossDeviceDedup(now: now.addingTimeInterval(60))
        #expect(directives.count == 1)

        // Hydrating the loser tombstone must NOT leak leftover action_entries.
        let hydratedLoser = try #require(await repo.loadDeal(id: loserID))
        #expect(hydratedLoser.isDeleted == true)
        #expect(hydratedLoser.actionEntries.isEmpty)

        let hydratedWinner = try #require(await repo.loadDeal(id: winnerID))
        let keptPath = try #require(hydratedWinner.actionEntries.first?.imagePath)
        let droppedPath = (keptPath == winnerStored.fileURL.path) ? loserStored.fileURL.path : winnerStored.fileURL.path

        // Zero-grace GC must reclaim the un-chosen duplicate attachment while preserving the winner's attachment!
        let gc = try await repo.attachments.runGarbageCollection(now: now.addingTimeInterval(120), graceInterval: 0)
        #expect(gc.deletedRowCount == 1)
        #expect(FileManager.default.fileExists(atPath: keptPath))
        #expect(!FileManager.default.fileExists(atPath: droppedPath))
    }
}
