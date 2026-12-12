import CloudKit
import DealRadarCore
import DealRadarSync
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers

@Suite("DealRadar Step 3 CloudKit Sync & SharedInbox Tests")
struct DealRadarSyncTests {

    @Test("DealRecordCodec round-trips DealItem + compressed CKAsset across devices without leaking local paths")
    func dealRecordCodecRoundTrip() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("dealradar-ck-\(UUID().uuidString)", isDirectory: true)
        let macAttachments = tempRoot.appendingPathComponent("MacAttachments", isDirectory: true)
        let iphoneAttachments = tempRoot.appendingPathComponent("iPhoneAttachments", isDirectory: true)
        let stagingDir = tempRoot.appendingPathComponent("Staging", isDirectory: true)
        try FileManager.default.createDirectory(at: macAttachments, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: iphoneAttachments, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        // Create a real PNG poster image using VisionOCRService's cross-platform CGImage generator.
        let qrCGImage = try #require(VisionOCRService.generateQRCodeCGImage(from: "https://cmbchina.com/sync-test", dimension: 320))
        let posterURL = macAttachments.appendingPathComponent("mac-poster.png")
        let dest = try #require(CGImageDestinationCreateWithURL(posterURL as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, qrCGImage, nil)
        #expect(CGImageDestinationFinalize(dest) == true)

        let original = DealItem(
            offerKind: .campaign,
            campaign: CampaignDetails(
                recurrence: .monthly,
                progressUnit: .cny,
                currentValue: 15_000,
                targetValue: 20_000,
                rewardDescription: "50元刷卡金",
                completedCycles: [
                    CampaignCycleRecord(
                        periodKey: "2026-10",
                        finalValue: 20_000,
                        targetValue: 20_000,
                        lifecycleAtClose: .completed,
                        earnedValueCNY: 50,
                        earnedSummary: "50元刷卡金"
                    )
                ]
            ),
            issuerName: "招商银行",
            domain: .bank,
            title: "招行月月刷满2万返50",
            benefitSummary: "满2万返50元刷卡金",
            actionEntries: [
                ActionEntry(kind: .qrCode, label: "海报二维码", value: "https://cmbchina.com/sync-test", imagePath: posterURL.path)
            ],
            imageFilePaths: [posterURL.path]
        )

        // Encode on "Mac"
        let record = try DealRecordCodec.encode(
            deal: original,
            existingSystemFields: nil,
            stagingDirectory: stagingDir
        )
        #expect(record.recordType == DealRecordCodec.dealRecordType)
        #expect(record.recordID.recordName == original.id.uuidString)
        #expect((record["imageAssets"] as? [CKAsset])?.count == 1)

        // Verify v2 stores full payload inside CloudKit end-to-end encryptedValues (not plaintext payloadJSON)
        // and never embeds local Mac absolute paths.
        #expect(record["payloadJSON"] == nil)
        let payloadJSON = try #require(record.encryptedValues["encryptedPayloadJSON"] as? Data)
        let payloadText = String(data: payloadJSON, encoding: .utf8) ?? ""
        #expect(!payloadText.contains("MacAttachments"))

        // Decode on "iPhone" into a separate Attachments directory.
        let decoded = try DealRecordCodec.decode(record: record, attachmentsDirectory: iphoneAttachments)
        #expect(decoded.id == original.id)
        #expect(decoded.issuerName == "招商银行")
        #expect(decoded.campaign?.currentValue == 15_000)
        #expect(decoded.campaign?.completedCycles.count == 1)
        #expect(decoded.imageFilePaths.count == 1)
        #expect(decoded.imageFilePaths.first?.hasPrefix(iphoneAttachments.path) == true)
        #expect(FileManager.default.fileExists(atPath: decoded.imageFilePaths[0]) == true)
        #expect(decoded.actionEntries.first?.imagePath == decoded.imageFilePaths[0])

        // Verify system fields round-trip in GRDB DealRepository.
        let repo = try DealRepository(databaseURL: tempRoot.appendingPathComponent("ck.sqlite"))
        _ = try await repo.upsertLocalDeal(original)
        let sysFields = DealRecordCodec.encodeSystemFields(of: record)
        try await repo.saveCloudKitSystemFields(sysFields, for: original.id)
        let loadedSysFields = await repo.loadCloudKitSystemFields(for: original.id)
        #expect(loadedSysFields == sysFields)
        let restoredBase = DealRecordCodec.makeBaseRecord(for: original.id, systemFieldsData: loadedSysFields)
        #expect(restoredBase.recordID == record.recordID)
    }

    @Test("SharedInboxQueue enqueues share extension tasks, compresses images, and cleans up on completion")
    func sharedInboxQueueLifecycle() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("dealradar-inbox-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let queue = try SharedInboxQueue(directoryURL: tempDir)
        let campaignID = UUID()

        let qrCGImage = try #require(VisionOCRService.generateQRCodeCGImage(from: "progress-test", dimension: 240))
        let mutableData = NSMutableData()
        let dest = try #require(CGImageDestinationCreateWithData(mutableData, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, qrCGImage, nil)
        #expect(CGImageDestinationFinalize(dest) == true)

        let task1 = try queue.enqueue(
            intent: .importDeal,
            text: "https://cmbchina.com/promo",
            sourceNote: "微信分享",
            imageDataList: [mutableData as Data]
        )
        let task2 = try queue.enqueue(
            intent: .updateCampaignProgress,
            targetCampaignID: campaignID,
            text: "当前累计消费 12450 / 20000",
            sourceNote: "银行 App 截屏",
            imageDataList: [mutableData as Data]
        )

        let pending = try queue.pendingTasks()
        #expect(pending.count == 2)
        #expect(pending[0].id == task1.id)
        #expect(pending[1].intent == .updateCampaignProgress)
        #expect(pending[1].targetCampaignID == campaignID)
        #expect(queue.imageURLs(for: pending[0]).count == 1)

        queue.markCompleted(task1)
        queue.markCompleted(task2)
        #expect(try queue.pendingTasks().isEmpty)
        let remainingFiles = try FileManager.default.contentsOfDirectory(atPath: tempDir.path)
        #expect(remainingFiles.isEmpty)
    }

    @Test("RemoteInboxCodec round-trips iPhone offload task and compressed screenshot to Mac")
    func remoteInboxCodecRoundTrip() throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("dealradar-remote-inbox-\(UUID().uuidString)", isDirectory: true)
        let phoneDir = tempRoot.appendingPathComponent("Phone", isDirectory: true)
        let macDir = tempRoot.appendingPathComponent("Mac", isDirectory: true)
        let stagingDir = tempRoot.appendingPathComponent("Staging", isDirectory: true)
        try FileManager.default.createDirectory(at: phoneDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: macDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let qrCGImage = try #require(VisionOCRService.generateQRCodeCGImage(from: "offload-test", dimension: 240))
        let imgURL = phoneDir.appendingPathComponent("bank-progress.png")
        let dest = try #require(CGImageDestinationCreateWithURL(imgURL as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, qrCGImage, nil)
        #expect(CGImageDestinationFinalize(dest) == true)

        let targetCampaignID = UUID()
        let task = RemoteInboxTask(
            intent: .updateCampaignProgress,
            targetCampaignID: targetCampaignID,
            rawText: "当前累计消费 18500 / 20000",
            sourceNote: "iOS 系统分享",
            imageFilePaths: [imgURL.path]
        )

        let record = try RemoteInboxCodec.encode(task: task, stagingDirectory: stagingDir)
        #expect(record.recordType == RemoteInboxCodec.recordType)
        #expect(RemoteInboxCodec.taskID(from: record.recordID) == task.id)
        // Verify sensitive text/metadata reside in CloudKit encryptedValues (never plaintext fields).
        #expect((record["schemaVersion"] as? Int64) == 2)
        #expect(record["rawText"] == nil)
        #expect(record["sourceNote"] == nil)
        #expect(record["targetCampaignID"] == nil)
        #expect((record.encryptedValues["encryptedTaskJSON"] as? Data) != nil)

        let decodedOnMac = try RemoteInboxCodec.decode(record: record, attachmentsDirectory: macDir)
        #expect(decodedOnMac.id == task.id)
        #expect(decodedOnMac.intent == .updateCampaignProgress)
        #expect(decodedOnMac.targetCampaignID == targetCampaignID)
        #expect(decodedOnMac.rawText == task.rawText)
        #expect(decodedOnMac.imageFilePaths.count == 1)
        #expect(decodedOnMac.imageFilePaths[0].hasPrefix(macDir.path))
        #expect(FileManager.default.fileExists(atPath: decodedOnMac.imageFilePaths[0]))
    }

    @Test("CloudKitSyncCoordinator persists outbound RemoteInboxTasks in GRDB across restarts")
    func durableRemoteInboxOutboxSurvivesRestart() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("dealradar-outbox-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let dbURL = tempRoot.appendingPathComponent("outbox.sqlite")
        let task = RemoteInboxTask(
            intent: .importDeal,
            rawText: "招商银行周三满100减50",
            sourceNote: "iPhone 离线分享"
        )

        // First coordinator instance enqueues while offline / before engine start.
        do {
            let repo1 = try DealRepository(databaseURL: dbURL)
            let coord1 = CloudKitSyncCoordinator(repository: repo1)
            await coord1.enqueueRemoteInboxTask(task)
            #expect(await coord1.pendingOutboundInboxTasks().count == 1)
        }

        // Simulated app relaunch: fresh DealRepository + CloudKitSyncCoordinator still see the task.
        let repo2 = try DealRepository(databaseURL: dbURL)
        let coord2 = CloudKitSyncCoordinator(repository: repo2)
        let restored = await coord2.pendingOutboundInboxTasks()
        #expect(restored.count == 1)
        #expect(restored.first?.id == task.id)
        #expect(restored.first?.rawText == task.rawText)

        await coord2.deleteRemoteInboxTask(id: task.id)
        #expect(await coord2.pendingOutboundInboxTasks().isEmpty)
    }

    @Test("DealRecordCodec skips CKAsset re-upload when persisted image manifest is unchanged")
    func dealRecordCodecSkipsUnchangedImageAssets() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("dealradar-manifest-\(UUID().uuidString)", isDirectory: true)
        let attachmentsDir = tempRoot.appendingPathComponent("Attachments", isDirectory: true)
        let stagingDir = tempRoot.appendingPathComponent("Staging", isDirectory: true)
        try FileManager.default.createDirectory(at: attachmentsDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let qrCGImage = try #require(VisionOCRService.generateQRCodeCGImage(from: "manifest-test", dimension: 240))
        let posterURL = attachmentsDir.appendingPathComponent("poster.png")
        let dest = try #require(CGImageDestinationCreateWithURL(posterURL as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, qrCGImage, nil)
        #expect(CGImageDestinationFinalize(dest) == true)

        var deal = DealItem(
            issuerName: "中国银行",
            domain: .bank,
            title: "中行满200减30",
            imageFilePaths: [posterURL.path]
        )

        let repo = try DealRepository(databaseURL: tempRoot.appendingPathComponent("manifest.sqlite"))
        _ = try await repo.upsertLocalDeal(deal)

        // First upload includes CKAsset and imageManifestJSON.
        let firstRecord = try DealRecordCodec.encode(
            deal: deal,
            existingSystemFields: nil,
            previousImageManifest: nil,
            stagingDirectory: stagingDir
        )
        #expect((firstRecord["imageAssets"] as? [CKAsset])?.count == 1)
        let manifest = try #require(firstRecord["imageManifestJSON"] as? Data)
        let sysFields = DealRecordCodec.encodeSystemFields(of: firstRecord)
        try await repo.saveCloudKitSystemFields(sysFields, for: deal.id)
        try await repo.saveSyncedImageManifest(manifest, for: deal.id)

        // Subsequent scalar-only edit reuses persisted manifest -> imageAssets is omitted (zero re-upload).
        deal.lifecycle = .reward(.redeemed)
        let secondRecord = try DealRecordCodec.encode(
            deal: deal,
            existingSystemFields: await repo.loadCloudKitSystemFields(for: deal.id),
            previousImageManifest: await repo.loadSyncedImageManifest(for: deal.id),
            stagingDirectory: stagingDir
        )
        #expect(secondRecord["imageAssets"] == nil)
        #expect(secondRecord["imageManifestJSON"] == nil)
        #expect((secondRecord["lifecycleState"] as? String) == RewardLifecycle.redeemed.rawValue)
    }

    @Test("Remote deletion with markSyncDirty=false does not trigger a CloudKit push-back loop")
    func remoteDeletionDoesNotMarkDirty() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("dealradar-remote-del-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let repo = try DealRepository(databaseURL: tempRoot.appendingPathComponent("del.sqlite"))
        let deal = DealItem(issuerName: "交通银行", domain: .bank, title: "交行最红星期五")
        _ = try await repo.upsertLocalDeal(deal)
        try await repo.markDealsSynced(ids: [deal.id])
        #expect(try await repo.loadDirtyDeals().isEmpty)

        _ = try await repo.softDeleteDeals(ids: [deal.id], markSyncDirty: false, origin: .remoteSync)
        #expect(try await repo.loadAllDeals().isEmpty)
        #expect(await repo.searchDealIDs(query: "交通银行").isEmpty)
        #expect(try await repo.loadDirtyDeals().isEmpty)
    }

    @Test("WidgetSnapshotStore builds and atomically round-trips lightweight JSON snapshot")
    func widgetSnapshotRoundTrip() throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("dealradar-widget-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let now = Date()
        let reward = DealItem(
            offerKind: .reward,
            issuerName: "招商银行",
            domain: .bank,
            title: "周三5折美食券",
            expireTime: now.addingTimeInterval(12 * 3600)
        )
        let campaign = DealItem(
            offerKind: .campaign,
            campaign: CampaignDetails(
                progressUnit: .cny,
                currentValue: 12_000,
                targetValue: 20_000
            ),
            issuerName: "兴业银行",
            domain: .bank,
            title: "月月刷消费礼"
        )

        let snapshot = WidgetSnapshotStore.buildSnapshot(from: [reward, campaign], now: now)
        #expect(snapshot.pendingRewardsCount == 1)
        #expect(snapshot.expiringSoonCount == 1)
        #expect(snapshot.topRewardIssuer == "招商银行")
        #expect(snapshot.topCampaignID == campaign.id)
        #expect(snapshot.topCampaignTitle == "月月刷消费礼")
        #expect(snapshot.topCampaignFraction == 0.6)
        #expect(snapshot.activeCampaignSummaries.count == 1)
        #expect(snapshot.activeCampaignSummaries.first?.id == campaign.id)

        let url = tempRoot.appendingPathComponent(WidgetSnapshot.defaultFilename)
        try WidgetSnapshotStore.write(snapshot, to: url)
        let loaded = try #require(WidgetSnapshotStore.read(from: url))
        #expect(loaded.pendingRewardsCount == snapshot.pendingRewardsCount)
        #expect(loaded.topRewardTitle == snapshot.topRewardTitle)
        #expect(loaded.topCampaignID == campaign.id)
        #expect(loaded.topCampaignProgressText == snapshot.topCampaignProgressText)
        #expect(loaded.activeCampaignSummaries == snapshot.activeCampaignSummaries)
    }

    @Test("AttachmentStore GC removes unreferenced files while keeping active deal and outbox images")
    func purgeOrphanedAttachmentsSafety() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("dealradar-gc-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let repo = try DealRepository(databaseURL: tempRoot.appendingPathComponent("gc.sqlite"))
        let t0 = Date(timeIntervalSince1970: 1_760_000_000)

        let qr1 = try #require(VisionOCRService.generateQRCodeCGImage(from: "active-img", dimension: 120))
        let qr2 = try #require(VisionOCRService.generateQRCodeCGImage(from: "outbox-img", dimension: 120))
        func toPNG(_ img: CGImage) throws -> Data {
            let m = NSMutableData()
            let d = try #require(CGImageDestinationCreateWithData(m, UTType.png.identifier as CFString, 1, nil))
            CGImageDestinationAddImage(d, img, nil)
            #expect(CGImageDestinationFinalize(d) == true)
            return m as Data
        }

        let activeAtt = try await repo.attachments.ingestImageData(try toPNG(qr1), now: t0)
        let outboxAtt = try await repo.attachments.ingestImageData(try toPNG(qr2), now: t0)
        let orphanURL = repo.attachmentsDirectoryURL.appendingPathComponent("orphan.jpg")
        try Data("c".utf8).write(to: orphanURL)
        try FileManager.default.setAttributes([.modificationDate: t0], ofItemAtPath: orphanURL.path)

        let deal = DealItem(
            issuerName: "浦发银行",
            domain: .bank,
            title: "浦发红包",
            imageFilePaths: [activeAtt.fileURL.path]
        )
        _ = try await repo.upsertLocalDeal(deal)
        try await repo.enqueueOutboxTask(OutboxTaskRecord(intent: SharedInboxTask.Intent.importDeal.rawValue, rawText: "outbox", attachmentSHAs: [outboxAtt.sha256]))

        let report = try await repo.attachments.runGarbageCollection(now: t0.addingTimeInterval(25 * 3600))
        #expect(report.deletedOrphanFileCount == 1)
        #expect(FileManager.default.fileExists(atPath: activeAtt.fileURL.path))
        #expect(FileManager.default.fileExists(atPath: outboxAtt.fileURL.path))
        #expect(!FileManager.default.fileExists(atPath: orphanURL.path))
    }
}
