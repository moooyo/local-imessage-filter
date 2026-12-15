import CloudKit
import Foundation
import GRDB
#if os(macOS)
import Security
#endif

public enum SyncMode: String, Codable, Hashable, Sendable {
    case off
    case cloudKit = "cloudkit"
}

public enum CloudKitSyncStatus: Equatable, Sendable {
    case off
    case idle(lastSyncedAt: String?)
    case syncing
    case unavailable(String)
    case error(String)
}

/// Native `CKSyncEngine` coordinator over a single Private Database zone (`RewardsFilterZone`).
/// Features:
/// - Durable, race-free `sync_dirty` + `local_revision` outbox replay across crashes.
/// - Uniform per-field `user_field_ts_json` LWW + set-union conflict merge on `serverRecordChanged`.
/// - Topological batch import (`SyncApplier`) and native `zoneDeleted` / `zoneNotFound` wipe & re-pull.
/// - Content-addressed immutable `CKAsset` attachment upload and lazy on-demand download into `AttachmentStore`.
public final class CloudKitSyncEngine: NSObject, CKSyncEngineDelegate, @unchecked Sendable {
    public static let defaultContainerIdentifier = "iCloud.com.dealradar.sync"

    public let containerIdentifier: String
    private let container: DatabaseContainer
    private let syncApplier: SyncApplier
    private let attachmentStore: AttachmentStore?

    private let lock = NSLock()
    private var engine: CKSyncEngine?
    private var _status: CloudKitSyncStatus = .off
    private var inFlightRevisions: [CKRecord.ID: (tableName: String, revision: Int64)] = [:]
    private var inFlightRecordTypes: [CKRecord.ID: String] = [:]
    private var onRemoteChangesApplied: (@Sendable () -> Void)?
    private var onStatusChanged: (@Sendable (CloudKitSyncStatus) -> Void)?

    public var status: CloudKitSyncStatus {
        lock.withLock { _status }
    }

    public init(
        databaseContainer: DatabaseContainer,
        attachmentStore: AttachmentStore? = nil,
        containerIdentifier: String = CloudKitSyncEngine.defaultContainerIdentifier,
        onRemoteChangesApplied: (@Sendable () -> Void)? = nil,
        onStatusChanged: (@Sendable (CloudKitSyncStatus) -> Void)? = nil
    ) {
        self.container = databaseContainer
        self.syncApplier = SyncApplier(container: databaseContainer)
        self.attachmentStore = attachmentStore
        self.containerIdentifier = containerIdentifier
        self.onRemoteChangesApplied = onRemoteChangesApplied
        self.onStatusChanged = onStatusChanged
        super.init()
    }

    /// Checks macOS binary entitlements before touching `CKContainer` so unentitled dev runs fail cleanly.
    public static func hasCloudKitEntitlement() -> Bool {
        #if os(macOS)
        guard let task = SecTaskCreateFromSelf(nil) else { return false }
        let services = SecTaskCopyValueForEntitlement(task, "com.apple.developer.icloud-services" as CFString, nil) as? [String]
        let containers = SecTaskCopyValueForEntitlement(task, "com.apple.developer.icloud-container-identifiers" as CFString, nil) as? [String]
        return (services?.contains("CloudKit") == true) && !(containers?.isEmpty ?? true)
        #else
        return true
        #endif
    }

    public func start() async throws {
        guard Self.hasCloudKitEntitlement() else {
            let reason = "CloudKit entitlement missing (sign via Xcode target with iCloud container)"
            updateStatus(.unavailable(reason))
            throw NSError(domain: "DealRadar.CloudKit", code: 403, userInfo: [NSLocalizedDescriptionKey: reason])
        }

        let ckContainer = CKContainer(identifier: containerIdentifier)
        let accStatus = try await ckContainer.accountStatus()
        guard accStatus == .available else {
            let reason = "iCloud account unavailable (status=\(accStatus.rawValue))"
            updateStatus(.unavailable(reason))
            throw NSError(domain: "DealRadar.CloudKit", code: 401, userInfo: [NSLocalizedDescriptionKey: reason])
        }

        let savedState: CKSyncEngine.State.Serialization? = try await container.writer.read { db in
            try LocalKVStore.readCodable(CKSyncEngine.State.Serialization.self, key: LocalKVKey.ckSyncEngineState, in: db)
        }

        let config = CKSyncEngine.Configuration(
            database: ckContainer.privateCloudDatabase,
            stateSerialization: savedState,
            delegate: self
        )
        let syncEngine = CKSyncEngine(config)
        lock.withLock { self.engine = syncEngine }

        // Ensure fixed private zone exists & replay any crash-surviving dirty rows immediately.
        syncEngine.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: CloudKitRecordCodec.zoneID))])
        try enqueueAllDirtyRecordsAndDeletes()
        updateStatus(.idle(lastSyncedAt: nil))
    }

    public func stop() {
        lock.withLock {
            self.engine = nil
            self.inFlightRevisions.removeAll()
            self.inFlightRecordTypes.removeAll()
        }
        updateStatus(.off)
    }

    /// Scans `sync_dirty = 1`, `pending_ck_deletes`, and `pending_asset_uploads` and schedules them with `CKSyncEngine`.
    public func enqueueAllDirtyRecordsAndDeletes() throws {
        guard let syncEngine = lock.withLock({ self.engine }) else { return }
        let dirty = try syncApplier.fetchDirtyRecords()

        var changes: [CKSyncEngine.PendingRecordZoneChange] = []
        var typeMap: [CKRecord.ID: String] = [:]

        func queueSave(id: String, recordType: String) {
            let rid = CKRecord.ID(recordName: id, zoneID: CloudKitRecordCodec.zoneID)
            changes.append(.saveRecord(rid))
            typeMap[rid] = recordType
        }

        for r in dirty.userProfiles { queueSave(id: r.id, recordType: CloudKitRecordCodec.RecordType.userProfile) }
        for r in dirty.holdings { queueSave(id: r.id, recordType: CloudKitRecordCodec.RecordType.holding) }
        for r in dirty.offers { queueSave(id: r.id, recordType: CloudKitRecordCodec.RecordType.offer) }
        for r in dirty.participations { queueSave(id: r.id, recordType: CloudKitRecordCodec.RecordType.participation) }
        for r in dirty.entitlements { queueSave(id: r.id, recordType: CloudKitRecordCodec.RecordType.entitlement) }

        for del in dirty.pendingDeletes {
            let rid = CKRecord.ID(recordName: del.recordID, zoneID: CloudKitRecordCodec.zoneID)
            changes.append(.deleteRecord(rid))
            typeMap[rid] = del.recordType
        }

        // Queue offline-created attachment uploads (e.g. iPhone manual photos)
        let pendingAssets: [String] = (try? container.writer.read { db in
            try LocalKVStore.readCodable([String].self, key: LocalKVKey.pendingAssetUploads, in: db)
        }) ?? []
        for filename in pendingAssets {
            let parts = filename.split(separator: ".", maxSplits: 1)
            guard parts.count == 2 else { continue }
            let rid = CKRecord.ID(recordName: "att:\(String(parts[0]).lowercased())", zoneID: CloudKitRecordCodec.zoneID)
            changes.append(.saveRecord(rid))
            typeMap[rid] = CloudKitRecordCodec.RecordType.attachment
        }

        if !changes.isEmpty {
            lock.withLock {
                for (k, v) in typeMap { self.inFlightRecordTypes[k] = v }
            }
            syncEngine.state.add(pendingRecordZoneChanges: changes)
        }
    }

    public func syncNow() async throws {
        guard let syncEngine = lock.withLock({ self.engine }) else { return }
        updateStatus(.syncing)
        do {
            try enqueueAllDirtyRecordsAndDeletes()
            try await syncEngine.sendChanges()
            try await syncEngine.fetchChanges()
            updateStatus(.idle(lastSyncedAt: ISO8601Timestamp.string()))
        } catch {
            updateStatus(.error(error.localizedDescription))
            throw error
        }
    }

    /// Mac-only full-replace restore / library reset: deletes remote `RewardsFilterZone`, recreates it empty,
    /// clears all local `ck_system_fields` & sync state, marks all synced rows `sync_dirty = 1`, and pushes cleanly.
    public func resetRemoteZoneAndRepushAll() async throws {
        guard Self.hasCloudKitEntitlement() else { return }
        updateStatus(.syncing)
        let ckContainer = CKContainer(identifier: containerIdentifier)
        let privateDB = ckContainer.privateCloudDatabase

        do {
            try await privateDB.deleteRecordZone(withID: CloudKitRecordCodec.zoneID)
        } catch {
            // Ignore zoneNotFound if remote zone was not yet created.
        }
        _ = try await privateDB.save(CKRecordZone(zoneID: CloudKitRecordCodec.zoneID))

        try await container.writer.write { db in
            for table in ["offers", "holdings", "participations", "entitlements", "user_profile"] {
                try db.execute(sql: "UPDATE \(table) SET ck_system_fields = NULL, sync_dirty = 1, local_revision = local_revision + 1")
            }
            try db.execute(sql: "DELETE FROM local_kv WHERE key IN (?, ?)", arguments: [LocalKVKey.ckSyncEngineState, LocalKVKey.pendingCKDeletes])
        }

        stop()
        try await start()
        try await syncNow()
    }

    /// Lazy-fetches a remote immutable `CKAsset` attachment on first view (iPhone) and caches it in `AttachmentStore`.
    public func fetchAttachmentIfNeeded(_ ref: AttachmentRef) async throws -> URL? {
        guard let attachmentStore else { return nil }
        if attachmentStore.exists(sha256: ref.sha256, ext: ref.ext) {
            return attachmentStore.fileURL(for: ref)
        }
        guard Self.hasCloudKitEntitlement() else { return nil }
        let ckContainer = CKContainer(identifier: containerIdentifier)
        let rid = CKRecord.ID(recordName: "att:\(ref.sha256.lowercased())", zoneID: CloudKitRecordCodec.zoneID)
        let record = try await ckContainer.privateCloudDatabase.record(for: rid)
        guard let decoded = CloudKitRecordCodec.decodeAttachmentAsset(from: record) else { return nil }
        let data = try Data(contentsOf: decoded.assetFileURL)
        let stored = try attachmentStore.store(data: data, ext: ref.ext, role: ref.role, sourceId: ref.sourceId, caption: ref.caption)
        return attachmentStore.fileURL(for: stored)
    }

    // MARK: - Conflict Resolution Helper (Also Directly Testable Without Live CloudKit)

    /// Resolves a `serverRecordChanged` conflict by decoding `serverRecord`, merging it with the local SQLite row
    /// using `SyncMergeRules`, persisting the converged result (with `serverRecord`'s `ck_system_fields` & `sync_dirty = 1`),
    /// and returning the re-encoded `CKRecord` ready for retry push.
    public func resolveServerRecordChanged(serverRecord: CKRecord) throws -> CKRecord? {
        let now = ISO8601Timestamp.string()
        return try container.writer.write { db in
            switch serverRecord.recordType {
            case CloudKitRecordCodec.RecordType.offer:
                guard let remote = CloudKitRecordCodec.decodeOffer(from: serverRecord) else { return nil }
                var merged: OfferRecord
                if let local = try OfferRecord.fetchOne(db, key: remote.id) {
                    merged = SyncMergeRules.mergeOffer(local: local, remote: remote)
                    merged.localRevision = local.localRevision + 1
                } else {
                    merged = remote
                    merged.localRevision = 1
                }
                merged.ckSystemFields = CloudKitRecordCodec.encodeSystemFields(of: serverRecord)
                merged.syncDirty = true
                try merged.save(db)
                return CloudKitRecordCodec.encode(merged)

            case CloudKitRecordCodec.RecordType.participation:
                guard let remote = CloudKitRecordCodec.decodeParticipation(from: serverRecord) else { return nil }
                var merged: ParticipationRecord
                if let local = try ParticipationRecord.fetchOne(db, key: remote.id) {
                    merged = SyncMergeRules.mergeParticipation(local: local, remote: remote)
                    merged.localRevision = local.localRevision + 1
                } else {
                    merged = remote
                    merged.localRevision = 1
                }
                merged.ckSystemFields = CloudKitRecordCodec.encodeSystemFields(of: serverRecord)
                merged.syncDirty = true
                try merged.save(db)
                return CloudKitRecordCodec.encode(merged)

            case CloudKitRecordCodec.RecordType.entitlement:
                guard let remote = CloudKitRecordCodec.decodeEntitlement(from: serverRecord) else { return nil }
                var merged: EntitlementRecord
                if let local = try EntitlementRecord.fetchOne(db, key: remote.id) {
                    merged = SyncMergeRules.mergeEntitlement(local: local, remote: remote)
                    merged.localRevision = local.localRevision + 1
                } else {
                    merged = remote
                    merged.localRevision = 1
                }
                merged.ckSystemFields = CloudKitRecordCodec.encodeSystemFields(of: serverRecord)
                merged.syncDirty = true
                try merged.save(db)
                return CloudKitRecordCodec.encode(merged)

            case CloudKitRecordCodec.RecordType.holding:
                guard let remote = CloudKitRecordCodec.decodeHolding(from: serverRecord) else { return nil }
                var merged: HoldingRecord
                if let local = try HoldingRecord.fetchOne(db, key: remote.id) {
                    merged = SyncMergeRules.mergeHolding(local: local, remote: remote)
                    merged.localRevision = local.localRevision + 1
                } else {
                    merged = remote
                    merged.localRevision = 1
                }
                merged.ckSystemFields = CloudKitRecordCodec.encodeSystemFields(of: serverRecord)
                merged.syncDirty = true
                try merged.save(db)
                return CloudKitRecordCodec.encode(merged)

            case CloudKitRecordCodec.RecordType.userProfile:
                guard let remote = CloudKitRecordCodec.decodeUserProfile(from: serverRecord) else { return nil }
                var merged: UserProfileRecord
                if let local = try UserProfileRecord.fetchOne(db, key: remote.id) {
                    merged = SyncMergeRules.mergeUserProfile(local: local, remote: remote)
                    merged.localRevision = local.localRevision + 1
                } else {
                    merged = remote
                    merged.localRevision = 1
                }
                merged.ckSystemFields = CloudKitRecordCodec.encodeSystemFields(of: serverRecord)
                merged.syncDirty = true
                merged.updatedAt = max(merged.updatedAt, now)
                try merged.save(db)
                return CloudKitRecordCodec.encode(merged)

            default:
                return nil
            }
        }
    }

    /// Handles CloudKit's native `zoneDeleted` / `zoneNotFound` signal (e.g. after Mac full-replace restore):
    /// wipes all local synced tables and sync engine state so the next fetch re-pulls cleanly from scratch.
    public func handleRemoteZoneReset() throws {
        try container.writer.write { db in
            for table in ["entitlements", "participations", "offers", "holdings", "user_profile"] {
                try db.execute(sql: "DELETE FROM \(table)")
            }
            try db.execute(sql: "DELETE FROM local_kv WHERE key IN (?, ?)", arguments: [LocalKVKey.ckSyncEngineState, LocalKVKey.pendingCKDeletes])
            let now = ISO8601Timestamp.string()
            try db.execute(
                sql: """
                    INSERT INTO user_profile (
                        id, catalog_initialized, interest_rules_json, primary_reminder_device,
                        quiet_start_hour, quiet_end_hour, sync_dirty, local_revision, user_field_ts_json, updated_at
                    ) VALUES ('default', 0, '[]', 'auto', 23, 8, 0, 0, '{}', ?)
                """,
                arguments: [now]
            )
        }
        onRemoteChangesApplied?()
    }

    // MARK: - CKSyncEngineDelegate

    public func handleEvent(_ event: CKSyncEngine.Event, syncEngine: CKSyncEngine) {
        switch event {
        case .stateUpdate(let update):
            try? container.writer.write { db in
                try LocalKVStore.writeCodable(update.stateSerialization, key: LocalKVKey.ckSyncEngineState, in: db)
            }

        case .fetchedDatabaseChanges(let dbChanges):
            let zoneWasDeleted = dbChanges.deletions.contains { $0.zoneID == CloudKitRecordCodec.zoneID }
            if zoneWasDeleted {
                try? handleRemoteZoneReset()
            }

        case .fetchedRecordZoneChanges(let zoneChanges):
            var batch = CloudKitInboundBatch()
            for mod in zoneChanges.modifications {
                let r = mod.record
                switch r.recordType {
                case CloudKitRecordCodec.RecordType.userProfile:
                    if let rec = CloudKitRecordCodec.decodeUserProfile(from: r) { batch.userProfiles.append(rec) }
                case CloudKitRecordCodec.RecordType.holding:
                    if let rec = CloudKitRecordCodec.decodeHolding(from: r) { batch.holdings.append(rec) }
                case CloudKitRecordCodec.RecordType.offer:
                    if let rec = CloudKitRecordCodec.decodeOffer(from: r) { batch.offers.append(rec) }
                case CloudKitRecordCodec.RecordType.participation:
                    if let rec = CloudKitRecordCodec.decodeParticipation(from: r) { batch.participations.append(rec) }
                case CloudKitRecordCodec.RecordType.entitlement:
                    if let rec = CloudKitRecordCodec.decodeEntitlement(from: r) { batch.entitlements.append(rec) }
                case CloudKitRecordCodec.RecordType.attachment:
                    if let attachmentStore,
                       let decoded = CloudKitRecordCodec.decodeAttachmentAsset(from: r),
                       !attachmentStore.exists(sha256: decoded.sha256, ext: decoded.ext),
                       let data = try? Data(contentsOf: decoded.assetFileURL) {
                        _ = try? attachmentStore.store(data: data, ext: decoded.ext, role: .poster)
                    }
                default:
                    break
                }
            }
            for del in zoneChanges.deletions {
                batch.deletedRecordIDs.append(PendingCKDelete(recordType: del.recordType, recordID: del.recordID.recordName))
            }
            if !batch.userProfiles.isEmpty || !batch.holdings.isEmpty || !batch.offers.isEmpty
                || !batch.participations.isEmpty || !batch.entitlements.isEmpty || !batch.deletedRecordIDs.isEmpty {
                try? syncApplier.applyCloudKitBatch(batch)
                onRemoteChangesApplied?()
            }

        case .sentRecordZoneChanges(let sent):
            var acks: [SyncedRecordAck] = []
            var uploadedHashes = Set<String>()
            for saved in sent.savedRecords {
                if saved.recordType == CloudKitRecordCodec.RecordType.attachment,
                   let sha = saved["sha256"] as? String {
                    uploadedHashes.insert(sha.lowercased())
                    continue
                }
                if let info = lock.withLock({ self.inFlightRevisions.removeValue(forKey: saved.recordID) }) {
                    acks.append(
                        SyncedRecordAck(
                            tableName: info.tableName,
                            id: saved.recordID.recordName,
                            sentLocalRevision: info.revision,
                            ckSystemFields: CloudKitRecordCodec.encodeSystemFields(of: saved)
                        )
                    )
                }
            }
            var ackedDeletes: [PendingCKDelete] = []
            for delID in sent.deletedRecordIDs {
                if let rType = lock.withLock({ self.inFlightRecordTypes.removeValue(forKey: delID) }) {
                    ackedDeletes.append(PendingCKDelete(recordType: rType, recordID: delID.recordName))
                }
            }
            if !acks.isEmpty || !ackedDeletes.isEmpty {
                try? syncApplier.markSyncedIfRevisionMatches(acks: acks, acknowledgedDeletes: ackedDeletes)
            }
            if !uploadedHashes.isEmpty {
                try? container.writer.write { db in
                    let pending = try LocalKVStore.readCodable([String].self, key: LocalKVKey.pendingAssetUploads, in: db) ?? []
                    let remaining = pending.filter { fname in
                        let hash = String(fname.split(separator: ".").first ?? "").lowercased()
                        return !uploadedHashes.contains(hash)
                    }
                    try LocalKVStore.writeCodable(remaining, key: LocalKVKey.pendingAssetUploads, in: db)
                }
            }

            // Handle serverRecordChanged conflicts & zoneNotFound errors
            var retryIDs: [CKSyncEngine.PendingRecordZoneChange] = []
            for failure in sent.failedRecordSaves {
                let err = failure.error
                if err.code == .serverRecordChanged, let serverRec = err.serverRecord {
                    if (try? resolveServerRecordChanged(serverRecord: serverRec)) != nil {
                        retryIDs.append(.saveRecord(serverRec.recordID))
                    }
                } else if err.code == .zoneNotFound {
                    try? handleRemoteZoneReset()
                }
            }
            if !retryIDs.isEmpty {
                syncEngine.state.add(pendingRecordZoneChanges: retryIDs)
            }

        default:
            break
        }
    }

    public func nextRecordZoneChangeBatch(
        _ context: CKSyncEngine.SendChangesContext,
        syncEngine: CKSyncEngine
    ) async -> CKSyncEngine.RecordZoneChangeBatch? {
        let scope = context.options.scope
        let pending = syncEngine.state.pendingRecordZoneChanges.filter { scope.contains($0) }
        guard !pending.isEmpty else { return nil }

        return await CKSyncEngine.RecordZoneChangeBatch(pendingChanges: pending) { recordID in
            self.buildCKRecord(for: recordID)
        }
    }

    private func buildCKRecord(for recordID: CKRecord.ID) -> CKRecord? {
        let name = recordID.recordName
        if name.hasPrefix("att:") {
            guard let attachmentStore else { return nil }
            let sha = String(name.dropFirst(4)).lowercased()
            let pending: [String] = (try? container.writer.read { db in
                try LocalKVStore.readCodable([String].self, key: LocalKVKey.pendingAssetUploads, in: db)
            }) ?? []
            if let fname = pending.first(where: { $0.lowercased().hasPrefix("\(sha).") }) {
                let parts = fname.split(separator: ".", maxSplits: 1)
                let ext = parts.count == 2 ? String(parts[1]) : "png"
                let url = attachmentStore.fileURL(sha256: sha, ext: ext)
                if FileManager.default.fileExists(atPath: url.path) {
                    return CloudKitRecordCodec.encodeAttachment(sha256: sha, ext: ext, fileURL: url)
                }
            }
            return nil
        }

        return try? container.writer.read { db in
            if let offer = try OfferRecord.fetchOne(db, key: name) {
                lock.withLock { self.inFlightRevisions[recordID] = (OfferRecord.databaseTableName, offer.localRevision) }
                return CloudKitRecordCodec.encode(offer)
            }
            if let part = try ParticipationRecord.fetchOne(db, key: name) {
                lock.withLock { self.inFlightRevisions[recordID] = (ParticipationRecord.databaseTableName, part.localRevision) }
                return CloudKitRecordCodec.encode(part)
            }
            if let ent = try EntitlementRecord.fetchOne(db, key: name) {
                lock.withLock { self.inFlightRevisions[recordID] = (EntitlementRecord.databaseTableName, ent.localRevision) }
                return CloudKitRecordCodec.encode(ent)
            }
            if let holding = try HoldingRecord.fetchOne(db, key: name) {
                lock.withLock { self.inFlightRevisions[recordID] = (HoldingRecord.databaseTableName, holding.localRevision) }
                return CloudKitRecordCodec.encode(holding)
            }
            if let profile = try UserProfileRecord.fetchOne(db, key: name) {
                lock.withLock { self.inFlightRevisions[recordID] = (UserProfileRecord.databaseTableName, profile.localRevision) }
                return CloudKitRecordCodec.encode(profile)
            }
            return nil
        }
    }

    private func updateStatus(_ next: CloudKitSyncStatus) {
        lock.withLock { _status = next }
        onStatusChanged?(next)
    }
}
