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

        // Verify local Mac absolute path is never embedded in portable payloadJSON.
        let payloadJSON = try #require(record["payloadJSON"] as? Data)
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

        let decodedOnMac = try RemoteInboxCodec.decode(record: record, attachmentsDirectory: macDir)
        #expect(decodedOnMac.id == task.id)
        #expect(decodedOnMac.intent == .updateCampaignProgress)
        #expect(decodedOnMac.targetCampaignID == targetCampaignID)
        #expect(decodedOnMac.rawText == task.rawText)
        #expect(decodedOnMac.imageFilePaths.count == 1)
        #expect(decodedOnMac.imageFilePaths[0].hasPrefix(macDir.path))
        #expect(FileManager.default.fileExists(atPath: decodedOnMac.imageFilePaths[0]))
    }
}
