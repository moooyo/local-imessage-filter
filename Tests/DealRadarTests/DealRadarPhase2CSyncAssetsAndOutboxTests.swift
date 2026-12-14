import CloudKit
import CoreGraphics
import DealRadarCore
import DealRadarSync
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers

@Suite("DealRadar Phase 2C Direct CKAsset Upload, AttachmentStore Ingest & Sync Health Tests")
struct DealRadarPhase2CSyncAssetsAndOutboxTests {

    private func makeTempRepository(label: String) throws -> (DealRepository, URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("dealradar-phase2c-\(label)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dbURL = dir.appendingPathComponent("dealradar.sqlite")
        let repo = try DealRepository(databaseURL: dbURL)
        return (repo, dir)
    }

    private func makeSolidPNGData(width: Int = 64, height: Int = 64) throws -> Data {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let ctx = try #require(CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        ctx.setFillColor(red: 0.15, green: 0.55, blue: 0.88, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let cgImage = try #require(ctx.makeImage())
        let data = NSMutableData()
        let dest = try #require(CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, cgImage, nil)
        #expect(CGImageDestinationFinalize(dest))
        return data as Data
    }

    @Test("DealRecordCodec and RemoteInboxCodec upload canonical AttachmentStore JPEGs directly with zero staging copies and ingest cleanly on receiver")
    func testDirectAttachmentStoreCKAssetRoundTrip() async throws {
        let (senderRepo, senderDir) = try makeTempRepository(label: "sender")
        let (receiverRepo, receiverDir) = try makeTempRepository(label: "receiver")
        defer {
            try? FileManager.default.removeItem(at: senderDir)
            try? FileManager.default.removeItem(at: receiverDir)
        }

        let pngData = try makeSolidPNGData(width: 120, height: 80)
        let stored = try await senderRepo.attachments.ingestImageData(pngData)
        #expect(DealRecordCodec.canonicalAttachmentSHA256(for: stored.fileURL) == stored.sha256)

        let unusedStagingDir = senderDir.appendingPathComponent("should-not-be-created", isDirectory: true)

        // 1. DealRecordCodec direct encode -> CKAsset points straight at AttachmentStore file, staging dir never created.
        let deal = DealItem(
            offerKind: .reward,
            issuerName: "招商银行",
            domain: .bank,
            title: "招行 30 元立减金海报",
            benefitSummary: "满 30.01 减 30",
            actionEntries: [
                ActionEntry(kind: .qrCode, label: "核销码", value: "CMB30", imagePath: stored.fileURL.path)
            ],
            lifecycle: .reward(.available),
            imageFilePaths: [stored.fileURL.path]
        )

        let ckRecord = try DealRecordCodec.encode(
            deal: deal,
            existingSystemFields: nil,
            previousImageManifest: nil,
            stagingDirectory: unusedStagingDir
        )
        #expect(!FileManager.default.fileExists(atPath: unusedStagingDir.path))

        let assets = try #require(ckRecord["imageAssets"] as? [CKAsset])
        #expect(assets.count == 1)
        #expect(assets[0].fileURL?.standardizedFileURL == stored.fileURL.standardizedFileURL)

        let manifestData = try #require(ckRecord["imageManifestJSON"] as? Data)
        let manifestKeys = try JSONDecoder().decode([String].self, from: manifestData)
        #expect(manifestKeys == ["\(stored.sha256).jpg"])

        // 2. Receiver decodes directly into receiverRepo.attachments and applies deal -> survives immediate GC!
        let decodedDeal = try await DealRecordCodec.decode(
            record: ckRecord,
            attachmentStore: receiverRepo.attachments
        )
        let expectedReceiverURL = receiverRepo.attachments.fileURL(for: stored.sha256)
        #expect(decodedDeal.imageFilePaths == [expectedReceiverURL.path])
        #expect(decodedDeal.actionEntries.first?.imagePath == expectedReceiverURL.path)
        #expect(FileManager.default.fileExists(atPath: expectedReceiverURL.path))

        _ = try await receiverRepo.applyRemoteDeal(decodedDeal)
        let gcReport = try await receiverRepo.attachments.runGarbageCollection(graceInterval: 0)
        #expect(gcReport.deletedRowCount == 0)
        #expect(FileManager.default.fileExists(atPath: expectedReceiverURL.path))

        let receiverHealth = try await receiverRepo.fetchSyncHealth()
        #expect(receiverHealth.attachmentCount == 1)
        #expect(receiverHealth.attachmentBytes == stored.byteSize)
    }

    @Test("observeSyncHealth tracks dirty deals and attachment footprint live")
    func testObserveSyncHealthLive() async throws {
        let (repo, dir) = try makeTempRepository(label: "sync-health")
        defer { try? FileManager.default.removeItem(at: dir) }

        let pngData = try makeSolidPNGData(width: 40, height: 40)
        let stored = try await repo.attachments.ingestImageData(pngData)

        let deal = DealItem(
            offerKind: .reward,
            issuerName: "中国工商银行",
            domain: .bank,
            title: "工行 15 元立减金",
            lifecycle: .reward(.available)
        )
        _ = try await repo.upsertLocalDeal(deal, origin: .localIngestion)

        let health = try await repo.fetchSyncHealth()
        #expect(health.dirtyDealsCount == 1)
        #expect(health.attachmentCount == 1)
        #expect(health.attachmentBytes == stored.byteSize)

        let observationTask = Task<SyncHealthProjection, Error> {
            var latest: SyncHealthProjection = .empty
            for try await snapshot in repo.observeSyncHealth() {
                latest = snapshot
                if snapshot.dirtyDealsCount == 0 {
                    break
                }
            }
            return latest
        }

        try await Task.sleep(nanoseconds: 50_000_000)
        try await repo.markDealsSynced(ids: [deal.id])

        let finalHealth = try await observationTask.value
        #expect(finalHealth.dirtyDealsCount == 0)
        #expect(finalHealth.attachmentCount == 1)
    }
}
