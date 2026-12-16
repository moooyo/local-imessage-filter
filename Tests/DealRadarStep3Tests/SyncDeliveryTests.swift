import CloudKit
import Foundation
import Testing
@testable import DealRadarCore

@Suite("Out-of-order delivery and persistent sync health")
struct SyncDeliveryTests {
    @Test(arguments: [true, false])
    func duplicateAndOutOfOrderAcksCannotConfirmAnotherUpload(failureFirst: Bool) throws {
        let db = try DatabaseContainer(inMemory: true)
        let offers = OfferRepository(container: db)
        let engine = CloudKitSyncEngine(databaseContainer: db)
        let initial = try offers.insertOffer(.init(id: "X", issuer: "Bank", title: "X", benefit: "1", category: .taskCampaign))
        let id = CKRecord.ID(recordName: initial.id, zoneID: CloudKitRecordCodec.zoneID)
        let old = try #require(engine.buildCKRecord(for: id))
        try offers.setFavorite(offerId: initial.id, isFavorite: true)
        let latest = try #require(engine.buildCKRecord(for: id))
        func accept(_ record: CKRecord) throws {
            try engine.applySentZoneChanges(savedRecords: [record], deletedRecordIDs: [], failedRecordSaves: [])
        }
        if failureFirst {
            try engine.applySentZoneChanges(savedRecords: [], deletedRecordIDs: [], failedRecordSaves: [(latest, CKError(.networkFailure))])
        }
        try accept(old)
        try accept(old)
        #expect(try offers.fetchOffer(id: initial.id)?.syncDirty == true)
        let retry = try #require(engine.buildCKRecord(for: id))
        if failureFirst {
            // The retried payload is identical, but a delayed callback for the failed attempt is not its ACK.
            try accept(latest)
            #expect(try offers.fetchOffer(id: initial.id)?.syncDirty == true)
        }
        try accept(retry)
        #expect(try offers.fetchOffer(id: initial.id)?.syncDirty == false)
    }

    @Test func blockedDeleteIsStillReportedOnTheNextEmptyCycle() async throws {
        let db = try DatabaseContainer(inMemory: true)
        let row = try OfferRepository(container: db).insertOffer(.init(issuer: "Bank", title: "X", benefit: "1", category: .taskCampaign))
        let sync = SyncApplier(container: db)
        try sync.applyCloudKitBatch(.init(deletedRecordIDs: [.init(recordType: "Offer", recordID: row.id)]))
        let engine = CloudKitSyncEngine(databaseContainer: db)
        do {
            try await engine.runSyncCycle(enqueue: { _ = try engine.preparePendingChangesAndTrack() }, send: {}, fetch: {})
            Issue.record("Blocked deletion was reported as healthy")
        } catch CloudKitSyncError.remoteDeleteConflicts(let conflicts) {
            #expect(conflicts.map(\.recordID) == [row.id])
        }
        guard case .error = engine.status else { Issue.record("Expected persistent sync error"); return }
    }

    @Test func missingAssetIsReportedAndStaysQueued() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let db = try DatabaseContainer(inMemory: true)
        let engine = CloudKitSyncEngine(databaseContainer: db, attachmentStore: try AttachmentStore(libraryRoot: root))
        let offers = OfferRepository(container: db)
        let row = try offers.insertOffer(.init(issuer: "Bank", title: "X", benefit: "1", category: .taskCampaign))
        let ref = AttachmentRef(sha256: "missing", ext: "jpg", role: .manualPhoto)
        try offers.attachMedia(offerId: row.id, attachment: ref, queueRemoteUpload: true)
        let id = CKRecord.ID(recordName: "att:missing", zoneID: CloudKitRecordCodec.zoneID)
        do {
            try await engine.runSyncCycle(enqueue: {}, send: { _ = engine.buildCKRecord(for: id) }, fetch: {})
            Issue.record("Missing media was reported as healthy")
        } catch CloudKitSyncError.syncFailed(let failures) {
            #expect(failures.contains { $0.recordID == id.recordName && $0.stage == "asset_unavailable" })
        }
        #expect(try engine.preparePendingChangesAndTrack().contains(.saveRecord(id)))
    }
}
