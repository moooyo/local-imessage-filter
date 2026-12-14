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
        let qrCGImage = try #require(QRCodeRenderer.generateCGImage(from: "https://cmbchina.com/sync-test", dimension: 320))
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

    @Test("DealRecordCodec skips CKAsset re-upload when persisted image manifest is unchanged")
    func dealRecordCodecSkipsUnchangedImageAssets() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("dealradar-manifest-\(UUID().uuidString)", isDirectory: true)
        let attachmentsDir = tempRoot.appendingPathComponent("Attachments", isDirectory: true)
        let stagingDir = tempRoot.appendingPathComponent("Staging", isDirectory: true)
        try FileManager.default.createDirectory(at: attachmentsDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let qrCGImage = try #require(QRCodeRenderer.generateCGImage(from: "manifest-test", dimension: 240))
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

    @Test("AttachmentStore GC removes unreferenced files while keeping active deal images")
    func purgeOrphanedAttachmentsSafety() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("dealradar-gc-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let repo = try DealRepository(databaseURL: tempRoot.appendingPathComponent("gc.sqlite"))
        let t0 = Date(timeIntervalSince1970: 1_760_000_000)

        let qr1 = try #require(QRCodeRenderer.generateCGImage(from: "active-img", dimension: 120))
        func toPNG(_ img: CGImage) throws -> Data {
            let m = NSMutableData()
            let d = try #require(CGImageDestinationCreateWithData(m, UTType.png.identifier as CFString, 1, nil))
            CGImageDestinationAddImage(d, img, nil)
            #expect(CGImageDestinationFinalize(d) == true)
            return m as Data
        }

        let activeAtt = try await repo.attachments.ingestImageData(try toPNG(qr1), now: t0)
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

        let report = try await repo.attachments.runGarbageCollection(now: t0.addingTimeInterval(25 * 3600))
        #expect(report.deletedOrphanFileCount == 1)
        #expect(FileManager.default.fileExists(atPath: activeAtt.fileURL.path))
        #expect(!FileManager.default.fileExists(atPath: orphanURL.path))
    }
}
