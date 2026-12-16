import CloudKit
@testable import DealRadarCore
import Foundation
import GRDB
import Testing

@Suite("Plan B Stop-Loss — CloudKit Zone Reset, Remote Deletion & Upload Ack Protections")
struct CloudKitSyncStopLossTests {

    // MARK: - 1. Missing Zone Pauses Sync Persistently Without Wipe

    @Test("Missing remote zone pauses sync persistently across restarts without wiping local data")
    func testMissingZonePausesPersistentlyWithoutWipe() async throws {
        let db = try DatabaseContainer(inMemory: true)
        let offerRepo = OfferRepository(container: db)
        let walletRepo = WalletRepository(container: db)
        let engine = CloudKitSyncEngine(databaseContainer: db)

        _ = try offerRepo.insertOffer(
            OfferRecord(
                id: "o-keep-on-reset",
                issuer: "招商银行",
                title: "本地未同步活动",
                benefit: "满100返20",
                category: .directDiscount,
                syncDirty: true
            )
        )
        _ = try walletRepo.saveHolding(
            HoldingRecord(
                id: "h-keep-on-reset",
                kind: .card,
                institution: "招行",
                name: "经典白",
                syncDirty: true
            )
        )
        _ = try walletRepo.updateUserProfile(quietStartHour: 22, quietEndHour: 7, now: "2026-12-10T08:00:00Z")

        try engine.handleRemoteZoneReset()

        // Local synced data MUST remain intact.
        let preservedOffer = try #require(try offerRepo.fetchOffer(id: "o-keep-on-reset"))
        #expect(preservedOffer.title == "本地未同步活动")
        #expect(preservedOffer.syncDirty == true)
        #expect(try walletRepo.fetchHoldings(activeOnly: false).map(\.id) == ["h-keep-on-reset"])
        let profile = try walletRepo.fetchUserProfile()
        #expect(profile.quietStartHour == 22 && profile.quietEndHour == 7)

        // Pause state persisted in local_kv and reflected in status.
        let pauseState = try #require(try engine.persistedPauseState())
        #expect(pauseState.reason == .remoteZoneDeleted)
        #expect(engine.status == .paused(pauseState))

        // Simulate app restart with a fresh engine instance over the same DB.
        let restarted = CloudKitSyncEngine(databaseContainer: db)
        #expect(restarted.status == .paused(pauseState))
        #expect(try restarted.persistedPauseState() == pauseState)

        // start(), syncNow(), and enqueueAllDirtyRecordsAndDeletes() all refuse with .syncPaused without touching CloudKit.
        await #expect(throws: CloudKitSyncError.syncPaused(pauseState)) {
            try await restarted.start()
        }
        await #expect(throws: CloudKitSyncError.syncPaused(pauseState)) {
            try await restarted.syncNow()
        }
        #expect(throws: CloudKitSyncError.syncPaused(pauseState)) {
            try restarted.enqueueAllDirtyRecordsAndDeletes()
        }

        // Outbound record building is blocked while paused.
        let offerRID = CKRecord.ID(recordName: "o-keep-on-reset", zoneID: CloudKitRecordCodec.zoneID)
        #expect(restarted.buildCKRecord(for: offerRID) == nil)
    }

    @Test("zoneNotFound during sendChanges pauses sync persistently, preserves data, and aborts before fetch")
    func testZoneNotFoundDuringSendPausesAndAbortsCycle() async throws {
        let db = try DatabaseContainer(inMemory: true)
        let offerRepo = OfferRepository(container: db)
        let engine = CloudKitSyncEngine(databaseContainer: db)

        let offer = try offerRepo.insertOffer(
            OfferRecord(id: "o-zone-missing", issuer: "工行", title: "工行活动", benefit: "返15", category: .directDiscount)
        )
        let ckRecord = try #require(engine.buildCKRecord(for: CKRecord.ID(recordName: offer.id, zoneID: CloudKitRecordCodec.zoneID)))
        let zoneNotFoundErr = CKError(_nsError: NSError(domain: CKError.errorDomain, code: CKError.Code.zoneNotFound.rawValue))

        var fetchCalled = false
        var caughtPause: CloudKitSyncPauseState?
        do {
            try await engine.runSyncCycle(
                enqueue: {},
                send: {
                    let retries = try engine.applySentZoneChanges(
                        savedRecords: [],
                        deletedRecordIDs: [],
                        failedRecordSaves: [(record: ckRecord, error: zoneNotFoundErr)]
                    )
                    #expect(retries.isEmpty)
                },
                fetch: {
                    fetchCalled = true
                }
            )
        } catch CloudKitSyncError.syncPaused(let state) {
            caughtPause = state
        }

        let paused = try #require(caughtPause)
        #expect(paused.reason == .remoteZoneNotFound)
        #expect(fetchCalled == false)
        #expect(engine.status == .paused(paused))
        #expect(try offerRepo.fetchOffer(id: "o-zone-missing") != nil)
    }

    @Test("fetchedDatabaseChanges zone deletion pauses persistently without wiping local rows")
    func testFetchedDatabaseZoneDeletionPausesWithoutWipe() throws {
        let db = try DatabaseContainer(inMemory: true)
        let offerRepo = OfferRepository(container: db)
        let engine = CloudKitSyncEngine(databaseContainer: db)

        _ = try offerRepo.insertOffer(
            OfferRecord(id: "o-db-del", issuer: "招行", title: "保留活动", benefit: "减30", category: .directDiscount)
        )

        try engine.applyFetchedDatabaseDeletions([CloudKitRecordCodec.zoneID])

        let pause = try #require(try engine.persistedPauseState())
        #expect(pause.reason == .remoteZoneDeleted)
        #expect(engine.status == .paused(pause))
        #expect(try offerRepo.fetchOffer(id: "o-db-del") != nil)
    }

    // MARK: - 2. Remote Deletion of Dirty Rows Preserved with Durable Conflict & Blocked Upload

    @Test("Remote deletion preserves dirty local rows across tables, records durable conflicts, and blocks upload")
    func testRemoteDeletionPreservesDirtyRowsAndBlocksUpload() throws {
        let db = try DatabaseContainer(inMemory: true)
        let offerRepo = OfferRepository(container: db)
        let walletRepo = WalletRepository(container: db)
        let syncApplier = SyncApplier(container: db)
        let engine = CloudKitSyncEngine(databaseContainer: db)

        _ = try offerRepo.insertOffer(
            OfferRecord(id: "o-dirty", issuer: "招行", title: "脏活动", benefit: "返30", category: .taskCampaign, syncDirty: true)
        )
        // Clean synced offer (imported via CloudKit with syncDirty == false)
        try syncApplier.applyCloudKitBatch(
            CloudKitInboundBatch(offers: [
                OfferRecord(id: "o-clean", issuer: "工行", title: "干净活动", benefit: "减10", category: .directDiscount, syncDirty: false)
            ])
        )
        _ = try walletRepo.saveHolding(
            HoldingRecord(id: "h-dirty", kind: .card, institution: "招行", name: "经典白", syncDirty: true)
        )
        let dirtyPart = try walletRepo.confirmEnrollment(
            offerId: "o-dirty",
            periodKey: "2026-12",
            state: .enrolled,
            isUserAction: true,
            now: "2026-12-10T09:00:00Z"
        )
        let dirtyEnt = EntitlementRecord(
            id: "e-dirty",
            family: .voucherInstance,
            issuer: "招行",
            title: "20元券",
            valueDisplay: "¥20",
            syncDirty: true
        )
        _ = try walletRepo.grantEntitlements([dirtyEnt])
        _ = try walletRepo.updateUserProfile(quietStartHour: 22, quietEndHour: 7, now: "2026-12-10T09:10:00Z")

        let result = try syncApplier.applyCloudKitBatch(
            CloudKitInboundBatch(deletedRecordIDs: [
                PendingCKDelete(recordType: "Offer", recordID: "o-dirty"),
                PendingCKDelete(recordType: "Offer", recordID: "o-clean"),
                PendingCKDelete(recordType: "Holding", recordID: "h-dirty"),
                PendingCKDelete(recordType: "Participation", recordID: dirtyPart.id),
                PendingCKDelete(recordType: "Entitlement", recordID: "e-dirty"),
                PendingCKDelete(recordType: "UserProfile", recordID: UserProfileRecord.defaultID)
            ]),
            now: "2026-12-10T10:00:00Z"
        )

        // Clean offer deleted; all dirty rows preserved intact with syncDirty == true.
        #expect(result.appliedDeletes == 1)
        #expect(result.remoteDeleteConflicts.count == 5)
        #expect(try offerRepo.fetchOffer(id: "o-clean") == nil)
        #expect(try offerRepo.fetchOffer(id: "o-dirty")?.syncDirty == true)
        #expect(try walletRepo.fetchHoldings(activeOnly: false).map(\.id) == ["h-dirty"])
        #expect(try walletRepo.fetchParticipation(offerId: "o-dirty", periodKey: "2026-12")?.syncDirty == true)
        #expect(try walletRepo.fetchEntitlement(id: "e-dirty")?.syncDirty == true)
        #expect(try walletRepo.fetchUserProfile().syncDirty == true)

        // Conflicts are durably stored in local_kv across fresh applier/engine instances.
        let reloadedConflicts = try SyncApplier(container: db).fetchRemoteDeleteConflicts()
        #expect(Set(reloadedConflicts.map(\.recordID)) == ["o-dirty", "h-dirty", dirtyPart.id, "e-dirty", UserProfileRecord.defaultID])

        // Upload is blocked both in fetchDirtyRecords() and in buildCKRecord(for:).
        let dirtyOutbox = try syncApplier.fetchDirtyRecords()
        #expect(dirtyOutbox.offers.isEmpty)
        #expect(dirtyOutbox.holdings.isEmpty)
        #expect(dirtyOutbox.participations.isEmpty)
        #expect(dirtyOutbox.entitlements.isEmpty)
        #expect(dirtyOutbox.userProfiles.isEmpty)

        #expect(engine.buildCKRecord(for: CKRecord.ID(recordName: "o-dirty", zoneID: CloudKitRecordCodec.zoneID)) == nil)
        #expect(engine.buildCKRecord(for: CKRecord.ID(recordName: "h-dirty", zoneID: CloudKitRecordCodec.zoneID)) == nil)

        // Even a matching-revision ack cannot clear sync_dirty on a conflict-blocked row.
        let dirtyOffer = try #require(try offerRepo.fetchOffer(id: "o-dirty"))
        let ackRes = try syncApplier.markSyncedIfRevisionMatches(acks: [
            SyncedRecordAck(tableName: "offers", id: "o-dirty", sentLocalRevision: dirtyOffer.localRevision, ckSystemFields: Data("tag".utf8))
        ])
        #expect(ackRes.appliedCount == 0)
        #expect(ackRes.skippedBlockedConflictCount == 1)
        #expect(try offerRepo.fetchOffer(id: "o-dirty")?.syncDirty == true)
    }

    @Test("unknownItem on outbound save of dirty row records durable conflict, blocks upload, and surfaces error")
    func testUnknownItemOnSaveCreatesDurableConflictAndSurfacesFailure() async throws {
        let db = try DatabaseContainer(inMemory: true)
        let offerRepo = OfferRepository(container: db)
        let engine = CloudKitSyncEngine(databaseContainer: db)

        let offer = try offerRepo.insertOffer(
            OfferRecord(id: "o-unknown", issuer: "招行", title: "远端已删", benefit: "返20", category: .directDiscount, ckSystemFields: Data("old".utf8), syncDirty: true)
        )
        let ckRecord = try #require(engine.buildCKRecord(for: CKRecord.ID(recordName: offer.id, zoneID: CloudKitRecordCodec.zoneID)))
        let unknownErr = CKError(_nsError: NSError(domain: CKError.errorDomain, code: CKError.Code.unknownItem.rawValue))

        var surfacedConflicts: [RemoteDeleteConflict] = []
        do {
            try await engine.runSyncCycle(
                enqueue: {},
                send: {
                    _ = try engine.applySentZoneChanges(
                        savedRecords: [],
                        deletedRecordIDs: [],
                        failedRecordSaves: [(record: ckRecord, error: unknownErr)]
                    )
                },
                fetch: {}
            )
        } catch CloudKitSyncError.remoteDeleteConflicts(let conflicts) {
            surfacedConflicts = conflicts
        }

        #expect(surfacedConflicts.map(\.recordID) == ["o-unknown"])
        #expect(try offerRepo.fetchOffer(id: "o-unknown")?.syncDirty == true)
        #expect(try engine.fetchRemoteDeleteConflicts().map(\.recordID) == ["o-unknown"])
        #expect(engine.buildCKRecord(for: CKRecord.ID(recordName: "o-unknown", zoneID: CloudKitRecordCodec.zoneID)) == nil)
        if case .error = engine.status {
            // Expected error status, not false-success .idle
        } else {
            Issue.record("Expected .error status on remoteDeleteConflicts, got \(engine.status)")
        }
    }

    // MARK: - 3. Failures Surfaced (Not False-Success)

    @Test("syncNow throws notStarted when engine is not started instead of returning false success")
    func testSyncNowThrowsWhenNotStarted() async throws {
        let db = try DatabaseContainer(inMemory: true)
        let engine = CloudKitSyncEngine(databaseContainer: db)

        await #expect(throws: CloudKitSyncError.notStarted) {
            try await engine.syncNow()
        }
        #expect(engine.status == .off)
    }

    @Test("Per-record save failures, decode failures, and payload budget errors surface instead of reporting idle success")
    func testDelegateFailuresSurfaceAsErrors() async throws {
        let db = try DatabaseContainer(inMemory: true)
        let offerRepo = OfferRepository(container: db)
        let engine = CloudKitSyncEngine(databaseContainer: db)

        let offer = try offerRepo.insertOffer(
            OfferRecord(id: "o-fail", issuer: "招行", title: "失败活动", benefit: "返10", category: .directDiscount)
        )
        let rid = CKRecord.ID(recordName: offer.id, zoneID: CloudKitRecordCodec.zoneID)
        let ckRecord = try #require(engine.buildCKRecord(for: rid))
        let quotaErr = CKError(_nsError: NSError(domain: CKError.errorDomain, code: CKError.Code.quotaExceeded.rawValue))

        // 1) Non-recovered failedRecordSaves surfaces .syncFailed and sets .error status
        var failedStages: [String] = []
        do {
            try await engine.runSyncCycle(
                enqueue: {},
                send: {
                    _ = try engine.applySentZoneChanges(
                        savedRecords: [],
                        deletedRecordIDs: [],
                        failedRecordSaves: [(record: ckRecord, error: quotaErr)]
                    )
                },
                fetch: {}
            )
        } catch CloudKitSyncError.syncFailed(let failures) {
            failedStages = failures.map(\.stage)
        }
        #expect(failedStages == ["save_record"])
        if case .error = engine.status {} else {
            Issue.record("Expected .error status after failedRecordSaves, got \(engine.status)")
        }

        // 2) Corrupt inbound record surfaces decode_record failure
        let corruptOfferCK = CKRecord(recordType: CloudKitRecordCodec.RecordType.offer, recordID: CKRecord.ID(recordName: "o-corrupt", zoneID: CloudKitRecordCodec.zoneID))
        var decodeStages: [String] = []
        do {
            try await engine.runSyncCycle(
                enqueue: {},
                send: {},
                fetch: {
                    _ = try engine.applyFetchedZoneChanges(modifications: [corruptOfferCK], deletions: [])
                }
            )
        } catch CloudKitSyncError.syncFailed(let failures) {
            decodeStages = failures.map(\.stage)
        }
        #expect(decodeStages == ["decode_record"])

        // 3) Oversized record (> 900KB) rejected by CloudKitRecordCodec.checkPayloadBudget, preserves dirty row & surfaces error
        let hugeNotes = String(repeating: "a", count: 950 * 1024)
        _ = try offerRepo.insertOffer(
            OfferRecord(id: "o-huge", issuer: "招行", title: "超大备注", benefit: "返5", category: .directDiscount, userNotes: hugeNotes, syncDirty: true)
        )
        var budgetStages: [String] = []
        do {
            try await engine.runSyncCycle(
                enqueue: {},
                send: {
                    let built = engine.buildCKRecord(for: CKRecord.ID(recordName: "o-huge", zoneID: CloudKitRecordCodec.zoneID))
                    #expect(built == nil)
                },
                fetch: {}
            )
        } catch CloudKitSyncError.syncFailed(let failures) {
            budgetStages = failures.map(\.stage)
        }
        #expect(budgetStages == ["payload_budget"])
        #expect(try offerRepo.fetchOffer(id: "o-huge")?.syncDirty == true)
    }

    @Test("Remote delete conflict during fetch surfaces remoteDeleteConflicts instead of false idle success")
    func testRemoteDeleteConflictDuringFetchSurfacesError() async throws {
        let db = try DatabaseContainer(inMemory: true)
        let offerRepo = OfferRepository(container: db)
        let engine = CloudKitSyncEngine(databaseContainer: db)

        _ = try offerRepo.insertOffer(
            OfferRecord(id: "o-fetch-del", issuer: "招行", title: "离线已改", benefit: "返50", category: .taskCampaign, syncDirty: true)
        )

        var caughtConflictIDs: [String] = []
        do {
            try await engine.runSyncCycle(
                enqueue: {},
                send: {},
                fetch: {
                    _ = try engine.applyFetchedZoneChanges(
                        modifications: [],
                        deletions: [PendingCKDelete(recordType: "Offer", recordID: "o-fetch-del")]
                    )
                }
            )
        } catch CloudKitSyncError.remoteDeleteConflicts(let conflicts) {
            caughtConflictIDs = conflicts.map(\.recordID)
        }

        #expect(caughtConflictIDs == ["o-fetch-del"])
        #expect(try offerRepo.fetchOffer(id: "o-fetch-del")?.syncDirty == true)
        if case .error = engine.status {} else {
            Issue.record("Expected .error status when fetch produces remote delete conflicts, got \(engine.status)")
        }
    }

    // MARK: - 4. Upload Ack Guarded

    @Test("Stale upload ack does not clobber ck_system_fields or clear sync_dirty when local_revision advanced")
    func testStaleUploadAckDoesNotClobberSystemFields() throws {
        let db = try DatabaseContainer(inMemory: true)
        let offerRepo = OfferRepository(container: db)
        let syncApplier = SyncApplier(container: db)

        let freshTag = Data("fresh-system-fields-v2".utf8)
        let staleTag = Data("stale-system-fields-v1".utf8)
        let inserted = try offerRepo.insertOffer(
            OfferRecord(
                id: "o-ack-guard",
                issuer: "建行",
                title: "龙卡活动",
                benefit: "满100减20",
                category: .directDiscount,
                ckSystemFields: freshTag,
                syncDirty: true,
                localRevision: 2
            )
        )
        #expect(inserted.localRevision == 2)

        let res = try syncApplier.markSyncedIfRevisionMatches(acks: [
            SyncedRecordAck(
                tableName: "offers",
                id: "o-ack-guard",
                sentLocalRevision: 1,
                ckSystemFields: staleTag
            )
        ])
        #expect(res.appliedCount == 0)
        #expect(res.skippedRevisionMismatchCount == 1)

        let afterStale = try #require(try offerRepo.fetchOffer(id: "o-ack-guard"))
        #expect(afterStale.syncDirty == true)
        #expect(afterStale.ckSystemFields == freshTag)
    }

    @Test("Overlapping multi-batch saves and untracked acks are strictly guarded")
    func testOverlappingMultiBatchAndUntrackedAcksGuarded() throws {
        let db = try DatabaseContainer(inMemory: true)
        let offerRepo = OfferRepository(container: db)
        let engine = CloudKitSyncEngine(databaseContainer: db)

        let base = try offerRepo.insertOffer(
            OfferRecord(id: "o-overlap", issuer: "招行", title: "版本1", benefit: "返10", category: .directDiscount)
        )
        let rid = CKRecord.ID(recordName: base.id, zoneID: CloudKitRecordCodec.zoneID)

        // Batch 1 builds at rev 0
        let ckRev1 = try #require(engine.buildCKRecord(for: rid))

        // Mid-flight local edit bumps local_revision to 1
        _ = try offerRepo.setFavorite(offerId: base.id, isFavorite: true)

        // Batch 2 builds at rev 1 before Batch 1 acks
        let ckRev2 = try #require(engine.buildCKRecord(for: rid))

        // Batch 1 ack arrives first -> pops rev 0 -> DB is at rev 1 -> MUST stay dirty!
        _ = try engine.applySentZoneChanges(savedRecords: [ckRev1], deletedRecordIDs: [], failedRecordSaves: [])
        #expect(try offerRepo.fetchOffer(id: base.id)?.syncDirty == true)

        // Batch 2 ack arrives next -> pops rev 1 -> DB is at rev 1 -> now clears sync_dirty!
        _ = try engine.applySentZoneChanges(savedRecords: [ckRev2], deletedRecordIDs: [], failedRecordSaves: [])
        #expect(try offerRepo.fetchOffer(id: base.id)?.syncDirty == false)

        // Re-dirty row and send an UNTRACKED ack (without buildCKRecord) -> MUST be rejected & surfaced!
        _ = try offerRepo.setFavorite(offerId: base.id, isFavorite: false)
        let forgedCK = CloudKitRecordCodec.encode(try #require(try offerRepo.fetchOffer(id: base.id)))
        _ = try engine.applySentZoneChanges(savedRecords: [forgedCK], deletedRecordIDs: [], failedRecordSaves: [])
        #expect(try offerRepo.fetchOffer(id: base.id)?.syncDirty == true)
        #expect(engine.recentFailures.contains { $0.stage == "ack_upload" && $0.recordID == base.id })
    }

    @Test("Repeated idempotent inbound replay does not bump local_revision or invalidate pending upload ack")
    func testIdempotentReplayDoesNotInvalidatePendingAck() throws {
        let db = try DatabaseContainer(inMemory: true)
        let offerRepo = OfferRepository(container: db)
        let syncApplier = SyncApplier(container: db)

        let local = try offerRepo.insertOffer(
            OfferRecord(
                id: "o-replay",
                issuer: "招行",
                title: "本地编辑标题",
                benefit: "返20",
                category: .directDiscount,
                syncDirty: true,
                localRevision: 3,
                aiUpdatedAt: "2026-12-10T10:00:00Z",
                userFieldTs: ["title": "2026-12-10T10:05:00Z"]
            )
        )

        // Older remote copy whose fields lose to local (merged payload == local payload)
        var olderRemote = local
        olderRemote.title = "旧标题"
        olderRemote.userFieldTimestamps = ["title": "2026-12-10T09:00:00Z"]
        olderRemote.syncDirty = false
        olderRemote.localRevision = 0

        try syncApplier.applyCloudKitBatch(CloudKitInboundBatch(offers: [olderRemote]))

        let afterReplay = try #require(try offerRepo.fetchOffer(id: "o-replay"))
        #expect(afterReplay.title == "本地编辑标题")
        #expect(afterReplay.localRevision == 3) // Unchanged -> pending ack for rev 3 remains valid!

        let ackRes = try syncApplier.markSyncedIfRevisionMatches(acks: [
            SyncedRecordAck(tableName: "offers", id: "o-replay", sentLocalRevision: 3)
        ])
        #expect(ackRes.appliedCount == 1)
        #expect(try offerRepo.fetchOffer(id: "o-replay")?.syncDirty == false)
    }

    // MARK: - 5. Unified normal & serverRecordChanged Merge/Apply

    @Test("resolveServerRecordChanged shares logical-scope safety net and adopts server ckSystemFields for holdings")
    func testUnifiedServerRecordChangedMergeSafetyNets() throws {
        let db = try DatabaseContainer(inMemory: true)
        let offerRepo = OfferRepository(container: db)
        let walletRepo = WalletRepository(container: db)
        let syncApplier = SyncApplier(container: db)
        let engine = CloudKitSyncEngine(databaseContainer: db)

        _ = try offerRepo.insertOffer(
            OfferRecord(id: "o-scope", issuer: "招行", title: "范围测试", benefit: "返30", category: .taskCampaign)
        )
        let localPart = try walletRepo.confirmEnrollment(
            offerId: "o-scope",
            periodKey: "2026-12",
            state: .enrolled,
            isUserAction: true,
            now: "2026-12-10T09:00:00Z"
        )
        _ = try walletRepo.recordPeriodQuotaUse(
            offerId: "o-scope",
            periodKey: "2026-12",
            useActionId: "u-local",
            now: "2026-12-10T09:05:00Z"
        )

        // Rogue server Participation with mismatched ID for the SAME logical scope
        var roguePart = localPart
        roguePart.id = UUID().uuidString
        roguePart.quotaUseIds = ["u-remote"]
        let rogueCK = CloudKitRecordCodec.encode(roguePart)

        let resolvedCK = try #require(try engine.resolveServerRecordChanged(serverRecord: rogueCK))
        #expect(resolvedCK.recordID.recordName == localPart.id)

        let allParts = try walletRepo.fetchParticipations(offerId: "o-scope")
        #expect(allParts.count == 1)
        #expect(allParts[0].quotaUseIds == ["u-local", "u-remote"])
        let dirty = try syncApplier.fetchDirtyRecords()
        #expect(dirty.pendingDeletes.contains(PendingCKDelete(recordType: "Participation", recordID: roguePart.id)))

        // Holding conflict where local name is newer still adopts serverRecord's ckSystemFields
        let savedLocalHolding = try walletRepo.saveHolding(
            HoldingRecord(
                id: "h-conflict",
                kind: .card,
                institution: "招行",
                name: "初始名称",
                ckSystemFields: nil
            ),
            now: "2026-12-10T09:00:00Z"
        )
        var editedHolding = savedLocalHolding
        editedHolding.name = "本地较新名称"
        _ = try walletRepo.saveHolding(editedHolding, basedOn: savedLocalHolding, now: "2026-12-10T12:00:00Z")

        var remoteHolding = savedLocalHolding
        remoteHolding.name = "远端较旧名称"
        remoteHolding.userFieldTimestamps = ["name": "2026-12-10T10:00:00Z"]
        remoteHolding.updatedAt = "2026-12-10T10:00:00Z"
        let serverHoldingCK = CloudKitRecordCodec.encode(remoteHolding)
        let expectedServerSysFields = CloudKitRecordCodec.encodeSystemFields(of: serverHoldingCK)

        let resolvedHoldingCK = try #require(try engine.resolveServerRecordChanged(serverRecord: serverHoldingCK))
        let decodedHolding = try #require(CloudKitRecordCodec.decodeHolding(from: resolvedHoldingCK))
        #expect(decodedHolding.name == "本地较新名称")
        let storedHolding = try #require(try walletRepo.fetchHoldings(activeOnly: false).first { $0.id == "h-conflict" })
        #expect(storedHolding.ckSystemFields == expectedServerSysFields)

        // Malformed known entity type throws recordDecodeFailed instead of silently returning nil
        let badOfferCK = CKRecord(recordType: CloudKitRecordCodec.RecordType.offer, recordID: CKRecord.ID(recordName: "o-bad", zoneID: CloudKitRecordCodec.zoneID))
        #expect(throws: CloudKitSyncError.recordDecodeFailed(recordType: "Offer", recordID: "o-bad")) {
            _ = try engine.resolveServerRecordChanged(serverRecord: badOfferCK)
        }
    }
}
