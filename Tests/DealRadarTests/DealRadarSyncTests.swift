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
    func dealRecordCodecRoundTrip() throws {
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
                stage: .inProgress,
                progressUnit: .cny,
                currentValue: 15_000,
                targetValue: 20_000,
                rewardDescription: "50元刷卡金",
                completedCycles: [
                    CampaignCycleRecord(
                        periodKey: "2026-10",
                        finalValue: 20_000,
                        targetValue: 20_000,
                        stageAtClose: .completed,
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

        // Verify system fields round-trip in SQLite.
        let db = try DatabaseService(databaseURL: tempRoot.appendingPathComponent("ck.sqlite"))
        try db.upsertDeal(original)
        let sysFields = DealRecordCodec.encodeSystemFields(of: record)
        try db.saveCloudKitSystemFields(sysFields, for: original.id)
        let loadedSysFields = db.loadCloudKitSystemFields(for: original.id)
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

    @Test("CloudKitSyncCoordinator persists outbound RemoteInboxTasks in SQLite across restarts")
    func durableRemoteInboxOutboxSurvivesRestart() throws {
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
            let db1 = try DatabaseService(databaseURL: dbURL)
            let coord1 = CloudKitSyncCoordinator(database: db1)
            coord1.enqueueRemoteInboxTask(task)
            #expect(coord1.pendingOutboundInboxTasks().count == 1)
        }

        // Simulated app relaunch: fresh DatabaseService + CloudKitSyncCoordinator still see the task.
        let db2 = try DatabaseService(databaseURL: dbURL)
        let coord2 = CloudKitSyncCoordinator(database: db2)
        let restored = coord2.pendingOutboundInboxTasks()
        #expect(restored.count == 1)
        #expect(restored.first?.id == task.id)
        #expect(restored.first?.rawText == task.rawText)

        coord2.deleteRemoteInboxTask(id: task.id)
        #expect(coord2.pendingOutboundInboxTasks().isEmpty)
    }

    @Test("DealRecordCodec skips CKAsset re-upload when persisted image manifest is unchanged")
    func dealRecordCodecSkipsUnchangedImageAssets() throws {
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

        let db = try DatabaseService(databaseURL: tempRoot.appendingPathComponent("manifest.sqlite"))
        try db.upsertDeal(deal)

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
        try db.saveCloudKitSystemFields(sysFields, for: deal.id)
        try db.saveSyncedImageManifest(manifest, for: deal.id)

        // Subsequent scalar-only edit reuses persisted manifest -> imageAssets is omitted (zero re-upload).
        deal.status = .used
        let secondRecord = try DealRecordCodec.encode(
            deal: deal,
            existingSystemFields: db.loadCloudKitSystemFields(for: deal.id),
            previousImageManifest: db.loadSyncedImageManifest(for: deal.id),
            stagingDirectory: stagingDir
        )
        #expect(secondRecord["imageAssets"] == nil)
        #expect(secondRecord["imageManifestJSON"] == nil)
        #expect((secondRecord["status"] as? String) == DealStatus.used.rawValue)
    }

    @Test("Remote deletion with markSyncDirty=false does not trigger a CloudKit push-back loop")
    func remoteDeletionDoesNotMarkDirty() throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("dealradar-remote-del-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let db = try DatabaseService(databaseURL: tempRoot.appendingPathComponent("del.sqlite"))
        let deal = DealItem(issuerName: "交通银行", domain: .bank, title: "交行最红星期五")
        try db.upsertDeal(deal)
        try db.markDealsSynced(ids: [deal.id])
        #expect(try db.loadDirtyDeals().isEmpty)

        try db.deleteDeal(id: deal.id, markSyncDirty: false)
        #expect(try db.loadAllDeals().isEmpty)
        #expect(db.searchDealIDs(query: "交通银行").isEmpty)
        #expect(try db.loadDirtyDeals().isEmpty)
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
                stage: .inProgress,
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
        #expect(snapshot.topCampaignTitle == "月月刷消费礼")
        #expect(snapshot.topCampaignFraction == 0.6)
        #expect(snapshot.activeCampaignSummaries.count == 1)
        #expect(snapshot.activeCampaignSummaries.first?.id == campaign.id)

        let url = tempRoot.appendingPathComponent(WidgetSnapshot.defaultFilename)
        try WidgetSnapshotStore.write(snapshot, to: url)
        let loaded = try #require(WidgetSnapshotStore.read(from: url))
        #expect(loaded.pendingRewardsCount == snapshot.pendingRewardsCount)
        #expect(loaded.topRewardTitle == snapshot.topRewardTitle)
        #expect(loaded.topCampaignProgressText == snapshot.topCampaignProgressText)
        #expect(loaded.activeCampaignSummaries == snapshot.activeCampaignSummaries)
    }

    @Test("DatabaseService.purgeOrphanedAttachments removes unreferenced files while keeping active and outbox images")
    func purgeOrphanedAttachmentsSafety() throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("dealradar-gc-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let db = try DatabaseService(databaseURL: tempRoot.appendingPathComponent("gc.sqlite"))
        let dir = db.attachmentsDirectoryURL

        let activeImg = dir.appendingPathComponent("active.jpg")
        let outboxImg = dir.appendingPathComponent("outbox.jpg")
        let orphanImg = dir.appendingPathComponent("orphan.jpg")
        try Data("a".utf8).write(to: activeImg)
        try Data("b".utf8).write(to: outboxImg)
        try Data("c".utf8).write(to: orphanImg)

        let deal = DealItem(
            issuerName: "浦发银行",
            domain: .bank,
            title: "浦发红包",
            imageFilePaths: [activeImg.path]
        )
        try db.upsertDeal(deal)

        let removed = db.purgeOrphanedAttachments(extraReferencedPaths: [outboxImg.path], minAgeSeconds: 0)
        #expect(removed == 1)
        #expect(FileManager.default.fileExists(atPath: activeImg.path))
        #expect(FileManager.default.fileExists(atPath: outboxImg.path))
        #expect(!FileManager.default.fileExists(atPath: orphanImg.path))
    }
}
