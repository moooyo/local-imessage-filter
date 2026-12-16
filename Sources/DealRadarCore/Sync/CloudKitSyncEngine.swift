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

public enum CloudKitSyncPauseReason: String, Codable, Hashable, Sendable {
    case remoteZoneDeleted = "remote_zone_deleted"
    case remoteZoneNotFound = "remote_zone_not_found"
    case userDeletedZone = "user_deleted_zone"
}

public struct CloudKitSyncPauseState: Codable, Equatable, Hashable, Sendable {
    public let reason: CloudKitSyncPauseReason
    public let detail: String
    public let zoneName: String
    public let pausedAt: String

    public init(
        reason: CloudKitSyncPauseReason,
        detail: String,
        zoneName: String = CloudKitRecordCodec.zoneID.zoneName,
        pausedAt: String = ISO8601Timestamp.string()
    ) {
        self.reason = reason
        self.detail = detail
        self.zoneName = zoneName
        self.pausedAt = pausedAt
    }
}

public enum CloudKitSyncStatus: Equatable, Sendable {
    case off
    case idle(lastSyncedAt: String?)
    case syncing
    case paused(CloudKitSyncPauseState)
    case unavailable(String)
    case error(String)
}

public struct CloudKitSyncFailure: Equatable, Hashable, Sendable {
    public let stage: String
    public let recordType: String?
    public let recordID: String?
    public let message: String

    public init(stage: String, recordType: String? = nil, recordID: String? = nil, message: String) {
        self.stage = stage
        self.recordType = recordType
        self.recordID = recordID
        self.message = message
    }
}

public enum CloudKitSyncError: Error, LocalizedError, Equatable, Sendable {
    case entitlementMissing(String)
    case accountUnavailable(String)
    case notStarted
    case syncPaused(CloudKitSyncPauseState)
    case recordDecodeFailed(recordType: String, recordID: String)
    case remoteDeleteConflicts([RemoteDeleteConflict])
    case syncFailed([CloudKitSyncFailure])

    public var errorDescription: String? {
        switch self {
        case .entitlementMissing(let reason), .accountUnavailable(let reason): return reason
        case .notStarted: return "CloudKit sync engine is not started"
        case .syncPaused(let state): return "CloudKit sync is paused (\(state.reason.rawValue)): \(state.detail)"
        case .recordDecodeFailed(let type, let id): return "Failed to decode CloudKit \(type) record '\(id)'"
        case .remoteDeleteConflicts(let conflicts):
            return "CloudKit sync preserved \(conflicts.count) dirty local record(s) deleted remotely; upload blocked"
        case .syncFailed(let failures):
            return "CloudKit sync failed with \(failures.count) error(s): \(failures.first?.message ?? "unknown")"
        }
    }
}

/// Native `CKSyncEngine` coordinator over a single Private Database zone (`RewardsFilterZone`).
/// Plan B stop-loss guarantees:
/// - Missing/deleted remote zone persistently pauses sync in `local_kv` without wiping local data.
/// - Remote deletion of dirty local rows preserves local data with durable conflicts and blocked upload.
/// - All sync/delegate/decode/budget failures are surfaced (never reported as `.idle` success).
/// - Upload acks are guarded by tracked in-flight saves/deletes and `local_revision` + `sync_dirty`.
public final class CloudKitSyncEngine: NSObject, CKSyncEngineDelegate, @unchecked Sendable {
    public static let defaultContainerIdentifier = "iCloud.com.dealradar.sync"
    public static let syncPauseStateKVKey = "ck_sync_pause_state"

    // The server echoes this opaque per-attempt field. Record IDs alone cannot
    // distinguish an older duplicate callback from a newer write of identical values.
    private static let attemptField = "write_attempt"
    private struct InFlightSave: Sendable {
        let attempt: String
        let tableName: String
        let recordType: String
        let revision: Int64
    }

    public let containerIdentifier: String
    private let container: DatabaseContainer
    private let syncApplier: SyncApplier
    private let attachmentStore: AttachmentStore?

    private let lock = NSLock()
    private var engine: CKSyncEngine?
    private var _status: CloudKitSyncStatus = .off
    private var inFlightSaves: [CKRecord.ID: [InFlightSave]] = [:]
    private var inFlightDeletes: [CKRecord.ID: PendingCKDelete] = [:]
    private var inFlightRecordTypes: [CKRecord.ID: String] = [:]
    private var inFlightAssetUploads: Set<String> = []
    private var isRunningSyncCycle = false
    private var cycleFailures: [CloudKitSyncFailure] = []
    private var cycleConflicts: [RemoteDeleteConflict] = []
    private var cyclePausedState: CloudKitSyncPauseState?
    private var _recentFailures: [CloudKitSyncFailure] = []
    private var onRemoteChangesApplied: (@Sendable () -> Void)?
    private var onStatusChanged: (@Sendable (CloudKitSyncStatus) -> Void)?

    public var status: CloudKitSyncStatus { lock.withLock { _status } }
    public var recentFailures: [CloudKitSyncFailure] { lock.withLock { _recentFailures } }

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
        if let persisted = try? Self.loadPersistedPauseState(from: databaseContainer) {
            self._status = .paused(persisted)
        }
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

    // MARK: - Stop-Loss State Inspection & Missing-Zone Pause

    public func persistedPauseState() throws -> CloudKitSyncPauseState? {
        try Self.loadPersistedPauseState(from: container)
    }

    public func fetchRemoteDeleteConflicts() throws -> [RemoteDeleteConflict] {
        try syncApplier.fetchRemoteDeleteConflicts()
    }

    /// Persistently pauses sync in `local_kv` without wiping any local synced tables.
    public func handleRemoteZoneReset() throws {
        _ = try pauseSyncForMissingZone(
            reason: .remoteZoneDeleted,
            detail: "Remote CloudKit zone '\(CloudKitRecordCodec.zoneID.zoneName)' was deleted or reset; local data preserved"
        )
    }

    @discardableResult
    public func pauseSyncForMissingZone(
        reason: CloudKitSyncPauseReason,
        detail: String,
        now: String = ISO8601Timestamp.string()
    ) throws -> CloudKitSyncPauseState {
        let state = CloudKitSyncPauseState(reason: reason, detail: detail, pausedAt: now)
        try container.writer.write { db in
            try LocalKVStore.writeCodable(state, key: Self.syncPauseStateKVKey, in: db, now: now)
        }
        lock.withLock {
            self.engine = nil
            self.clearInFlightLocked()
            if self.isRunningSyncCycle { self.cyclePausedState = state }
        }
        updateStatus(.paused(state))
        return state
    }

    // MARK: - Lifecycle

    public func start() async throws {
        try ensureNotPaused()
        guard Self.hasCloudKitEntitlement() else {
            let reason = "CloudKit entitlement missing (sign via Xcode target with iCloud container)"
            updateStatus(.unavailable(reason))
            throw CloudKitSyncError.entitlementMissing(reason)
        }

        let ckContainer = CKContainer(identifier: containerIdentifier)
        let accStatus = try await ckContainer.accountStatus()
        guard accStatus == .available else {
            let reason = "iCloud account unavailable (status=\(accStatus.rawValue))"
            updateStatus(.unavailable(reason))
            throw CloudKitSyncError.accountUnavailable(reason)
        }

        let savedState: CKSyncEngine.State.Serialization? = try await container.writer.read { db in
            try LocalKVStore.readCodable(CKSyncEngine.State.Serialization.self, key: LocalKVKey.ckSyncEngineState, in: db)
        }
        let syncEngine = CKSyncEngine(CKSyncEngine.Configuration(
            database: ckContainer.privateCloudDatabase,
            stateSerialization: savedState,
            delegate: self
        ))
        lock.withLock {
            self.engine = syncEngine
            self.clearInFlightLocked()
        }
        // Provision only on first setup. A returning library must observe missing-zone
        // errors rather than recreating the zone before it has a chance to fetch them.
        if savedState == nil {
            syncEngine.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: CloudKitRecordCodec.zoneID))])
        }
        try enqueueAllDirtyRecordsAndDeletes()
        let blocked = try syncApplier.fetchRemoteDeleteConflicts()
        if blocked.isEmpty {
            updateStatus(.idle(lastSyncedAt: nil))
        } else {
            updateStatus(.error(CloudKitSyncError.remoteDeleteConflicts(blocked).localizedDescription))
        }
    }

    public func stop() {
        lock.withLock {
            self.engine = nil
            self.clearInFlightLocked()
        }
        if let pauseState = try? persistedPauseState() {
            updateStatus(.paused(pauseState))
        } else {
            updateStatus(.off)
        }
    }

    public func enqueueAllDirtyRecordsAndDeletes() throws {
        try ensureNotPaused()
        guard let syncEngine = lock.withLock({ self.engine }) else { return }
        let changes = try preparePendingChangesAndTrack()
        if !changes.isEmpty {
            syncEngine.state.add(pendingRecordZoneChanges: changes)
        }
    }

    public func syncNow() async throws {
        try ensureNotPaused()
        guard let syncEngine = lock.withLock({ self.engine }) else {
            throw CloudKitSyncError.notStarted
        }
        try await runSyncCycle(
            enqueue: { try self.enqueueAllDirtyRecordsAndDeletes() },
            send: { try await syncEngine.sendChanges() },
            fetch: { try await syncEngine.fetchChanges() }
        )
    }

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

    /// Unified `serverRecordChanged` conflict merge via `SyncApplier.mergeServerRecordChanged`.
    public func resolveServerRecordChanged(serverRecord: CKRecord) throws -> CKRecord? {
        try resolveServerRecordChangedWithOrphans(serverRecord: serverRecord)?.record
    }

    // MARK: - CKSyncEngineDelegate

    public func handleEvent(_ event: CKSyncEngine.Event, syncEngine: CKSyncEngine) {
        switch event {
        case .stateUpdate(let update):
            runDelegateStep("state_update") {
                if try persistedPauseState() != nil { return }
                try container.writer.write { db in
                    try LocalKVStore.writeCodable(update.stateSerialization, key: LocalKVKey.ckSyncEngineState, in: db)
                }
            }

        case .fetchedDatabaseChanges(let dbChanges):
            runDelegateStep("fetch_database") {
                try applyFetchedDatabaseDeletions(dbChanges.deletions.map(\.zoneID))
            }

        case .fetchedRecordZoneChanges(let zoneChanges):
            runDelegateStep("fetch_zone") {
                let deletions = zoneChanges.deletions.map { PendingCKDelete(recordType: $0.recordType, recordID: $0.recordID.recordName) }
                _ = try applyFetchedZoneChanges(modifications: zoneChanges.modifications.map(\.record), deletions: deletions)
            }

        case .sentRecordZoneChanges(let sent):
            runDelegateStep("send_zone") {
                let retries = try applySentZoneChanges(
                    savedRecords: sent.savedRecords,
                    deletedRecordIDs: sent.deletedRecordIDs,
                    failedRecordSaves: sent.failedRecordSaves.map { ($0.record, $0.error) },
                    failedRecordDeletes: sent.failedRecordDeletes
                )
                if !retries.isEmpty, (try? persistedPauseState()) == nil {
                    syncEngine.state.add(pendingRecordZoneChanges: retries)
                }
            }

        case .sentDatabaseChanges(let sent):
            runDelegateStep("send_database") {
                try applySentDatabaseChanges(
                    deletedZoneIDs: sent.deletedZoneIDs,
                    failedZoneSaves: sent.failedZoneSaves.map { ($0.zone.zoneID, $0.error) },
                    failedZoneDeletes: sent.failedZoneDeletes
                )
            }

        case .accountChange(let accountChange):
            switch accountChange.changeType {
            case .signOut:
                stop()
                updateStatus(.unavailable("iCloud account signed out; local data preserved"))
            case .switchAccounts:
                stop()
                updateStatus(.unavailable("iCloud account switched; local data preserved"))
            case .signIn: break
            @unknown default: break
            }

        default:
            break
        }
    }

    public func nextRecordZoneChangeBatch(
        _ context: CKSyncEngine.SendChangesContext,
        syncEngine: CKSyncEngine
    ) async -> CKSyncEngine.RecordZoneChangeBatch? {
        if (try? persistedPauseState()) != nil { return nil }
        let scope = context.options.scope
        let pending = syncEngine.state.pendingRecordZoneChanges.filter { scope.contains($0) }
        guard !pending.isEmpty else { return nil }
        return await CKSyncEngine.RecordZoneChangeBatch(pendingChanges: pending) { self.buildCKRecord(for: $0) }
    }

    // MARK: - Internal Engine Primitives (Offline-Testable via @testable)

    internal func runSyncCycle(
        enqueue: () throws -> Void,
        send: () async throws -> Void,
        fetch: () async throws -> Void
    ) async throws {
        try ensureNotPaused()
        lock.withLock {
            self.isRunningSyncCycle = true
            self.cycleFailures.removeAll()
            self.cycleConflicts.removeAll()
            self.cyclePausedState = nil
        }
        defer { lock.withLock { self.isRunningSyncCycle = false } }

        updateStatus(.syncing)
        do {
            try enqueue()
            try await send()
            if let pause = try lock.withLock({ self.cyclePausedState }) ?? persistedPauseState() {
                updateStatus(.paused(pause))
                throw CloudKitSyncError.syncPaused(pause)
            }
            try await fetch()

            let (pausedAfterFetch, failures, conflicts) = lock.withLock {
                (self.cyclePausedState, self.cycleFailures, self.cycleConflicts)
            }
            if let pause = try pausedAfterFetch ?? persistedPauseState() {
                updateStatus(.paused(pause))
                throw CloudKitSyncError.syncPaused(pause)
            }
            if !failures.isEmpty {
                let err = CloudKitSyncError.syncFailed(failures)
                updateStatus(.error(err.localizedDescription))
                throw err
            }
            let blocked = try syncApplier.fetchRemoteDeleteConflicts()
            if !blocked.isEmpty || !conflicts.isEmpty {
                let err = CloudKitSyncError.remoteDeleteConflicts(blocked.isEmpty ? conflicts : blocked)
                updateStatus(.error(err.localizedDescription))
                throw err
            }
            updateStatus(.idle(lastSyncedAt: ISO8601Timestamp.string()))
        } catch let ckError as CKError where ckError.code == .zoneNotFound || ckError.code == .userDeletedZone {
            let state = try pauseForZoneError(ckError)
            throw CloudKitSyncError.syncPaused(state)
        } catch let syncErr as CloudKitSyncError {
            if case .syncPaused(let state) = syncErr { updateStatus(.paused(state)) }
            else { updateStatus(.error(syncErr.localizedDescription)) }
            throw syncErr
        } catch {
            updateStatus(.error(error.localizedDescription))
            throw error
        }
    }

    internal func preparePendingChangesAndTrack() throws -> [CKSyncEngine.PendingRecordZoneChange] {
        try ensureNotPaused()
        let dirty = try syncApplier.fetchDirtyRecords()
        var changes: [CKSyncEngine.PendingRecordZoneChange] = []
        var saveTypes: [CKRecord.ID: String] = [:]
        var deleteMap: [CKRecord.ID: PendingCKDelete] = [:]

        func queueSave(_ id: String, _ type: String) {
            let rid = CKRecord.ID(recordName: id, zoneID: CloudKitRecordCodec.zoneID)
            changes.append(.saveRecord(rid))
            saveTypes[rid] = type
        }

        dirty.userProfiles.forEach { queueSave($0.id, CloudKitRecordCodec.RecordType.userProfile) }
        dirty.holdings.forEach { queueSave($0.id, CloudKitRecordCodec.RecordType.holding) }
        dirty.offers.forEach { queueSave($0.id, CloudKitRecordCodec.RecordType.offer) }
        dirty.participations.forEach { queueSave($0.id, CloudKitRecordCodec.RecordType.participation) }
        dirty.entitlements.forEach { queueSave($0.id, CloudKitRecordCodec.RecordType.entitlement) }
        for del in dirty.pendingDeletes {
            let rid = CKRecord.ID(recordName: del.recordID, zoneID: CloudKitRecordCodec.zoneID)
            changes.append(.deleteRecord(rid))
            deleteMap[rid] = del
        }

        let pendingAssets = try container.writer.read { db in
            try LocalKVStore.readCodable([String].self, key: LocalKVKey.pendingAssetUploads, in: db) ?? []
        }
        for filename in pendingAssets {
            let parts = filename.split(separator: ".", maxSplits: 1)
            guard parts.count == 2 else { continue }
            queueSave("att:\(String(parts[0]).lowercased())", CloudKitRecordCodec.RecordType.attachment)
        }

        if !changes.isEmpty {
            lock.withLock {
                for (k, v) in saveTypes { self.inFlightRecordTypes[k] = v }
                for (k, v) in deleteMap { self.inFlightDeletes[k] = v }
            }
        }
        return changes
    }

    internal func applyFetchedDatabaseDeletions(_ deletedZoneIDs: [CKRecordZone.ID], now: String = ISO8601Timestamp.string()) throws {
        guard deletedZoneIDs.contains(CloudKitRecordCodec.zoneID) else { return }
        _ = try pauseSyncForMissingZone(
            reason: .remoteZoneDeleted,
            detail: "CloudKit reported deletion of zone '\(CloudKitRecordCodec.zoneID.zoneName)'; local data preserved",
            now: now
        )
    }

    @discardableResult
    internal func applyFetchedZoneChanges(
        modifications: [CKRecord],
        deletions: [PendingCKDelete],
        now: String = ISO8601Timestamp.string()
    ) throws -> CloudKitBatchApplyResult {
        try ensureNotPaused()
        var batch = CloudKitInboundBatch(deletedRecordIDs: deletions)
        var failures: [CloudKitSyncFailure] = []

        func failDecode(_ r: CKRecord) {
            failures.append(CloudKitSyncFailure(stage: "decode_record", recordType: r.recordType, recordID: r.recordID.recordName, message: "Failed to decode \(r.recordType)"))
        }

        for r in modifications {
            switch r.recordType {
            case CloudKitRecordCodec.RecordType.userProfile:
                if let rec = CloudKitRecordCodec.decodeUserProfile(from: r) { batch.userProfiles.append(rec) } else { failDecode(r) }
            case CloudKitRecordCodec.RecordType.holding:
                if let rec = CloudKitRecordCodec.decodeHolding(from: r) { batch.holdings.append(rec) } else { failDecode(r) }
            case CloudKitRecordCodec.RecordType.offer:
                if let rec = CloudKitRecordCodec.decodeOffer(from: r) { batch.offers.append(rec) } else { failDecode(r) }
            case CloudKitRecordCodec.RecordType.participation:
                if let rec = CloudKitRecordCodec.decodeParticipation(from: r) { batch.participations.append(rec) } else { failDecode(r) }
            case CloudKitRecordCodec.RecordType.entitlement:
                if let rec = CloudKitRecordCodec.decodeEntitlement(from: r) { batch.entitlements.append(rec) } else { failDecode(r) }
            case CloudKitRecordCodec.RecordType.attachment:
                guard let attachmentStore else { continue }
                guard let decoded = CloudKitRecordCodec.decodeAttachmentAsset(from: r) else { failDecode(r); continue }
                if !attachmentStore.exists(sha256: decoded.sha256, ext: decoded.ext) {
                    do {
                        let data = try Data(contentsOf: decoded.assetFileURL)
                        _ = try attachmentStore.store(data: data, ext: decoded.ext, role: .poster)
                    } catch {
                        failures.append(CloudKitSyncFailure(stage: "asset_store", recordType: r.recordType, recordID: r.recordID.recordName, message: error.localizedDescription))
                    }
                }
            default:
                break
            }
        }

        var result = CloudKitBatchApplyResult()
        if !batch.userProfiles.isEmpty || !batch.holdings.isEmpty || !batch.offers.isEmpty
            || !batch.participations.isEmpty || !batch.entitlements.isEmpty || !batch.deletedRecordIDs.isEmpty {
            result = try syncApplier.applyCloudKitBatch(batch, now: now)
            if result.appliedModifications > 0 || result.appliedDeletes > 0 { onRemoteChangesApplied?() }
        }
        recordOutcome(failures: failures, conflicts: result.remoteDeleteConflicts)
        return result
    }

    @discardableResult
    internal func applySentZoneChanges(
        savedRecords: [CKRecord],
        deletedRecordIDs: [CKRecord.ID],
        failedRecordSaves: [(record: CKRecord, error: CKError)],
        failedRecordDeletes: [CKRecord.ID: CKError] = [:],
        now: String = ISO8601Timestamp.string()
    ) throws -> [CKSyncEngine.PendingRecordZoneChange] {
        var acks: [SyncedRecordAck] = []
        var ackedDeletes: [PendingCKDelete] = []
        var uploadedHashes = Set<String>()
        var failures: [CloudKitSyncFailure] = []
        var conflicts: [RemoteDeleteConflict] = []
        var paused = false

        for saved in savedRecords {
            if saved.recordType == CloudKitRecordCodec.RecordType.attachment {
                if let sha = (saved["sha256"] as? String)?.lowercased(), lock.withLock({ self.inFlightAssetUploads.remove(sha) != nil }) {
                    uploadedHashes.insert(sha)
                } else {
                    failures.append(CloudKitSyncFailure(stage: "ack_upload", recordType: saved.recordType, recordID: saved.recordID.recordName, message: "Rejected untracked attachment ack"))
                }
            } else if let info = popInFlightSave(for: saved) {
                acks.append(SyncedRecordAck(
                    tableName: info.tableName,
                    id: saved.recordID.recordName,
                    sentLocalRevision: info.revision,
                    ckSystemFields: CloudKitRecordCodec.encodeSystemFields(of: saved)
                ))
            } else {
                failures.append(CloudKitSyncFailure(stage: "ack_upload", recordType: saved.recordType, recordID: saved.recordID.recordName, message: "Rejected unguarded upload ack"))
            }
        }

        for delID in deletedRecordIDs {
            if let pending = lock.withLock({ self.inFlightDeletes.removeValue(forKey: delID) }) {
                ackedDeletes.append(pending)
            } else {
                failures.append(CloudKitSyncFailure(stage: "ack_delete", recordID: delID.recordName, message: "Rejected untracked delete ack"))
            }
        }

        for (delID, delErr) in failedRecordDeletes {
            let pending = lock.withLock { self.inFlightDeletes.removeValue(forKey: delID) }
            if try pauseIfZoneMissing(delErr, now: now) {
                paused = true
            } else if delErr.code == .unknownItem {
                if let pending { ackedDeletes.append(pending) }
            } else {
                failures.append(CloudKitSyncFailure(stage: "delete_record", recordType: pending?.recordType, recordID: delID.recordName, message: delErr.localizedDescription))
            }
        }

        if !acks.isEmpty || !ackedDeletes.isEmpty {
            _ = try syncApplier.markSyncedIfRevisionMatches(acks: acks, acknowledgedDeletes: ackedDeletes, now: now)
        }
        if !uploadedHashes.isEmpty {
            try container.writer.write { db in
                let pending = try LocalKVStore.readCodable([String].self, key: LocalKVKey.pendingAssetUploads, in: db) ?? []
                let remaining = pending.filter { !uploadedHashes.contains(String($0.split(separator: ".").first ?? "").lowercased()) }
                try LocalKVStore.writeCodable(remaining, key: LocalKVKey.pendingAssetUploads, in: db, now: now)
            }
        }

        var dedupedAssetFilenames = Set<String>()
        var retryChanges: [CKSyncEngine.PendingRecordZoneChange] = []
        for (record, err) in failedRecordSaves {
            let trackedAttachmentSha: String?
            if record.recordType == CloudKitRecordCodec.RecordType.attachment {
                trackedAttachmentSha = popInFlightAttachment(for: record)
            } else {
                _ = popInFlightSave(for: record)
                trackedAttachmentSha = nil
            }
            if try pauseIfZoneMissing(err, now: now) {
                paused = true
            } else if err.code == .serverRecordChanged {
                guard let serverRec = err.serverRecord else {
                    failures.append(CloudKitSyncFailure(stage: "resolve_conflict", recordType: record.recordType, recordID: record.recordID.recordName, message: "serverRecordChanged missing serverRecord"))
                    continue
                }
                if record.recordType == CloudKitRecordCodec.RecordType.attachment {
                    guard let trackedSha = trackedAttachmentSha else {
                        failures.append(CloudKitSyncFailure(stage: "resolve_conflict", recordType: record.recordType, recordID: record.recordID.recordName, message: "Rejected untracked attachment conflict"))
                        continue
                    }
                    switch verifyImmutableAttachmentConflict(localRecord: record, serverRecord: serverRec, expectedSha: trackedSha) {
                    case .success(let filename):
                        dedupedAssetFilenames.insert(filename)
                    case .failure(let reason):
                        failures.append(CloudKitSyncFailure(stage: "resolve_conflict", recordType: serverRec.recordType, recordID: serverRec.recordID.recordName, message: reason.message))
                    }
                    continue
                }
                do {
                    if let resolved = try resolveServerRecordChangedWithOrphans(serverRecord: serverRec, now: now) {
                        retryChanges.append(.saveRecord(resolved.record.recordID))
                        lock.withLock { self.inFlightRecordTypes[resolved.record.recordID] = resolved.record.recordType }
                        for orphan in resolved.orphanDeletes {
                            let orphanID = CKRecord.ID(recordName: orphan.recordID, zoneID: CloudKitRecordCodec.zoneID)
                            retryChanges.append(.deleteRecord(orphanID))
                            lock.withLock { self.inFlightDeletes[orphanID] = orphan }
                        }
                    } else {
                        failures.append(CloudKitSyncFailure(stage: "resolve_conflict", recordType: serverRec.recordType, recordID: serverRec.recordID.recordName, message: "Unsupported recordType in serverRecordChanged"))
                    }
                } catch {
                    failures.append(CloudKitSyncFailure(stage: "resolve_conflict", recordType: serverRec.recordType, recordID: serverRec.recordID.recordName, message: error.localizedDescription))
                }
            } else if err.code == .unknownItem,
                      let conflict = try syncApplier.recordRemoteDeleteConflictIfDirty(recordType: record.recordType, recordID: record.recordID.recordName, now: now) {
                conflicts.append(conflict)
            } else {
                failures.append(CloudKitSyncFailure(stage: "save_record", recordType: record.recordType, recordID: record.recordID.recordName, message: err.localizedDescription))
            }
        }

        if !paused && !dedupedAssetFilenames.isEmpty {
            try container.writer.write { db in
                let pending = try LocalKVStore.readCodable([String].self, key: LocalKVKey.pendingAssetUploads, in: db) ?? []
                let remaining = pending.filter { !dedupedAssetFilenames.contains($0.lowercased()) }
                if remaining.count != pending.count {
                    try LocalKVStore.writeCodable(remaining, key: LocalKVKey.pendingAssetUploads, in: db, now: now)
                }
            }
        }

        if paused { retryChanges.removeAll() }
        recordOutcome(failures: failures, conflicts: conflicts)
        return retryChanges
    }

    internal func applySentDatabaseChanges(
        deletedZoneIDs: [CKRecordZone.ID],
        failedZoneSaves: [(zoneID: CKRecordZone.ID, error: CKError)],
        failedZoneDeletes: [CKRecordZone.ID: CKError],
        now: String = ISO8601Timestamp.string()
    ) throws {
        if deletedZoneIDs.contains(CloudKitRecordCodec.zoneID) {
            _ = try pauseSyncForMissingZone(reason: .remoteZoneDeleted, detail: "Remote zone was deleted", now: now)
            return
        }
        var failures: [CloudKitSyncFailure] = []
        for (zoneID, err) in failedZoneSaves where zoneID == CloudKitRecordCodec.zoneID {
            if err.code == .userDeletedZone {
                _ = try pauseSyncForMissingZone(reason: .userDeletedZone, detail: err.localizedDescription, now: now)
                return
            }
            failures.append(CloudKitSyncFailure(stage: "save_zone", recordID: zoneID.zoneName, message: err.localizedDescription))
        }
        for (zoneID, err) in failedZoneDeletes where zoneID == CloudKitRecordCodec.zoneID {
            failures.append(CloudKitSyncFailure(stage: "delete_zone", recordID: zoneID.zoneName, message: err.localizedDescription))
        }
        recordOutcome(failures: failures, conflicts: [])
    }

    internal func buildCKRecord(for recordID: CKRecord.ID) -> CKRecord? {
        do {
            guard try persistedPauseState() == nil else { return nil }
            let name = recordID.recordName

            if name.hasPrefix("att:") {
                let sha = String(name.dropFirst(4)).lowercased()
                let pending = try container.writer.read { db in
                    try LocalKVStore.readCodable([String].self, key: LocalKVKey.pendingAssetUploads, in: db) ?? []
                }
                guard let fname = pending.first(where: { $0.lowercased().hasPrefix("\(sha).") }) else { return nil }
                let parts = fname.split(separator: ".", maxSplits: 1)
                let ext = parts.count == 2 ? String(parts[1]) : "png"
                guard let attachmentStore,
                      FileManager.default.isReadableFile(atPath: attachmentStore.fileURL(sha256: sha, ext: ext).path) else {
                    recordOutcome(failures: [.init(stage: "asset_unavailable", recordType: CloudKitRecordCodec.RecordType.attachment,
                                                    recordID: name, message: "Queued attachment is unavailable locally; retry after restoring the file")],
                                  conflicts: [])
                    return nil
                }
                let url = attachmentStore.fileURL(sha256: sha, ext: ext)
                let record = CloudKitRecordCodec.encodeAttachment(sha256: sha, ext: ext, fileURL: url)
                try CloudKitRecordCodec.checkPayloadBudget(record)
                lock.withLock { _ = self.inFlightAssetUploads.insert(sha) }
                return record
            }

            let preferredType = lock.withLock { self.inFlightRecordTypes[recordID] }
            let built: (record: CKRecord, tableName: String, revision: Int64)? = try container.writer.read { db in
                let conflicts = try LocalKVStore.readCodable([RemoteDeleteConflict].self, key: SyncApplier.remoteDeleteConflictsKVKey, in: db) ?? []
                let blockedTables = Set(conflicts.filter { $0.recordID == name }.map(\.tableName))
                let order = [
                    CloudKitRecordCodec.RecordType.offer,
                    CloudKitRecordCodec.RecordType.participation,
                    CloudKitRecordCodec.RecordType.entitlement,
                    CloudKitRecordCodec.RecordType.holding,
                    CloudKitRecordCodec.RecordType.userProfile
                ]
                let types = preferredType.map { preferred in [preferred] + order.filter { $0 != preferred } } ?? order

                for type in types {
                    switch type {
                    case CloudKitRecordCodec.RecordType.offer:
                        if !blockedTables.contains(OfferRecord.databaseTableName), let r = try OfferRecord.fetchOne(db, key: name), r.syncDirty {
                            return (CloudKitRecordCodec.encode(r), OfferRecord.databaseTableName, r.localRevision)
                        }
                    case CloudKitRecordCodec.RecordType.participation:
                        if !blockedTables.contains(ParticipationRecord.databaseTableName), let r = try ParticipationRecord.fetchOne(db, key: name), r.syncDirty {
                            return (CloudKitRecordCodec.encode(r), ParticipationRecord.databaseTableName, r.localRevision)
                        }
                    case CloudKitRecordCodec.RecordType.entitlement:
                        if !blockedTables.contains(EntitlementRecord.databaseTableName), let r = try EntitlementRecord.fetchOne(db, key: name), r.syncDirty {
                            return (CloudKitRecordCodec.encode(r), EntitlementRecord.databaseTableName, r.localRevision)
                        }
                    case CloudKitRecordCodec.RecordType.holding:
                        if !blockedTables.contains(HoldingRecord.databaseTableName), let r = try HoldingRecord.fetchOne(db, key: name), r.syncDirty {
                            return (CloudKitRecordCodec.encode(r), HoldingRecord.databaseTableName, r.localRevision)
                        }
                    case CloudKitRecordCodec.RecordType.userProfile:
                        if !blockedTables.contains(UserProfileRecord.databaseTableName), let r = try UserProfileRecord.fetchOne(db, key: name), r.syncDirty {
                            return (CloudKitRecordCodec.encode(r), UserProfileRecord.databaseTableName, r.localRevision)
                        }
                    default: break
                    }
                }
                return nil
            }

            guard let built else { return nil }
            let attempt = UUID().uuidString
            built.record[Self.attemptField] = attempt as CKRecordValue
            try CloudKitRecordCodec.checkPayloadBudget(built.record)
            lock.withLock {
                self.inFlightSaves[recordID, default: []].append(
                    InFlightSave(attempt: attempt, tableName: built.tableName, recordType: built.record.recordType, revision: built.revision)
                )
            }
            return built.record
        } catch let budgetErr as CloudKitRecordCodec.PayloadTooLarge {
            recordOutcome(failures: [CloudKitSyncFailure(
                stage: "payload_budget",
                recordType: budgetErr.recordType,
                recordID: budgetErr.recordID,
                message: "Record \(budgetErr.recordType)/\(budgetErr.recordID) exceeds CloudKit payload budget (\(budgetErr.estimatedBytes) bytes)"
            )], conflicts: [])
            return nil
        } catch {
            recordOutcome(failures: [CloudKitSyncFailure(stage: "build_record", recordID: recordID.recordName, message: error.localizedDescription)], conflicts: [])
            return nil
        }
    }

    // MARK: - Private Helpers

    private func ensureNotPaused() throws {
        if let pauseState = try persistedPauseState() {
            updateStatus(.paused(pauseState))
            throw CloudKitSyncError.syncPaused(pauseState)
        }
    }

    private func pauseForZoneError(_ err: CKError, now: String = ISO8601Timestamp.string()) throws -> CloudKitSyncPauseState {
        let reason: CloudKitSyncPauseReason = err.code == .userDeletedZone ? .userDeletedZone : .remoteZoneNotFound
        return try pauseSyncForMissingZone(reason: reason, detail: err.localizedDescription, now: now)
    }

    private func pauseIfZoneMissing(_ err: CKError, now: String) throws -> Bool {
        guard err.code == .zoneNotFound || err.code == .userDeletedZone else { return false }
        _ = try pauseForZoneError(err, now: now)
        return true
    }

    private func runDelegateStep(_ stage: String, _ work: () throws -> Void) {
        do {
            try work()
        } catch CloudKitSyncError.syncPaused {
            // Pause state is already persisted and surfaced via status.
        } catch {
            recordOutcome(failures: [CloudKitSyncFailure(stage: stage, message: error.localizedDescription)], conflicts: [])
        }
    }

    private func resolveServerRecordChangedWithOrphans(
        serverRecord: CKRecord,
        now: String = ISO8601Timestamp.string()
    ) throws -> (record: CKRecord, orphanDeletes: [PendingCKDelete])? {
        func requireDecoded<T>(_ value: T?) throws -> T {
            guard let value else {
                throw CloudKitSyncError.recordDecodeFailed(recordType: serverRecord.recordType, recordID: serverRecord.recordID.recordName)
            }
            return value
        }

        let input: ServerRecordConflictInput
        switch serverRecord.recordType {
        case CloudKitRecordCodec.RecordType.offer: input = .offer(try requireDecoded(CloudKitRecordCodec.decodeOffer(from: serverRecord)))
        case CloudKitRecordCodec.RecordType.participation: input = .participation(try requireDecoded(CloudKitRecordCodec.decodeParticipation(from: serverRecord)))
        case CloudKitRecordCodec.RecordType.entitlement: input = .entitlement(try requireDecoded(CloudKitRecordCodec.decodeEntitlement(from: serverRecord)))
        case CloudKitRecordCodec.RecordType.holding: input = .holding(try requireDecoded(CloudKitRecordCodec.decodeHolding(from: serverRecord)))
        case CloudKitRecordCodec.RecordType.userProfile: input = .userProfile(try requireDecoded(CloudKitRecordCodec.decodeUserProfile(from: serverRecord)))
        default: return nil
        }

        let resolution = try syncApplier.mergeServerRecordChanged(input, now: now)
        let encoded: CKRecord
        switch resolution.output {
        case .offer(let rec): encoded = CloudKitRecordCodec.encode(rec)
        case .participation(let rec): encoded = CloudKitRecordCodec.encode(rec)
        case .entitlement(let rec): encoded = CloudKitRecordCodec.encode(rec)
        case .holding(let rec): encoded = CloudKitRecordCodec.encode(rec)
        case .userProfile(let rec): encoded = CloudKitRecordCodec.encode(rec)
        }
        return (encoded, resolution.orphanDeletes)
    }

    private struct AttachmentConflictError: Error {
        let message: String
    }

    /// Verifies that a server-side `Attachment` conflict carries the exact same immutable
    /// content-addressed identity (`recordType`, `recordID`, `sha256`, `ext`) and identical
    /// readable payload bytes matching the SHA-256 digest before clearing the pending upload.
    private func verifyImmutableAttachmentConflict(
        localRecord: CKRecord,
        serverRecord: CKRecord,
        expectedSha: String
    ) -> Result<String, AttachmentConflictError> {
        guard serverRecord.recordType == CloudKitRecordCodec.RecordType.attachment else {
            return .failure(.init(message: "Attachment serverRecordChanged returned mismatched recordType '\(serverRecord.recordType)'"))
        }
        guard serverRecord.recordID == localRecord.recordID,
              serverRecord.recordID.recordName == "att:\(expectedSha)" else {
            return .failure(.init(message: "Attachment serverRecordChanged recordID mismatch"))
        }
        guard let localDecoded = CloudKitRecordCodec.decodeAttachmentAsset(from: localRecord) else {
            return .failure(.init(message: "Local attachment record missing immutable asset payload"))
        }
        guard let serverDecoded = CloudKitRecordCodec.decodeAttachmentAsset(from: serverRecord) else {
            return .failure(.init(message: "Server attachment record missing immutable asset payload"))
        }
        guard localDecoded.sha256 == expectedSha,
              serverDecoded.sha256 == expectedSha,
              localDecoded.ext == serverDecoded.ext,
              !localDecoded.ext.isEmpty else {
            return .failure(.init(message: "Attachment serverRecordChanged identity metadata mismatch"))
        }
        let localData: Data
        let serverData: Data
        do {
            localData = try Data(contentsOf: localDecoded.assetFileURL)
            serverData = try Data(contentsOf: serverDecoded.assetFileURL)
        } catch {
            return .failure(.init(message: "Failed to read attachment payload during conflict verification: \(error.localizedDescription)"))
        }
        guard AttachmentStore.sha256Hex(of: localData) == expectedSha,
              AttachmentStore.sha256Hex(of: serverData) == expectedSha,
              localData == serverData else {
            return .failure(.init(message: "Attachment serverRecordChanged content digest mismatch"))
        }
        return .success("\(expectedSha).\(localDecoded.ext)")
    }

    private func popInFlightAttachment(for record: CKRecord) -> String? {
        guard record.recordType == CloudKitRecordCodec.RecordType.attachment,
              record.recordID.recordName.hasPrefix("att:") else {
            return nil
        }
        let sha = String(record.recordID.recordName.dropFirst(4)).lowercased()
        return lock.withLock {
            self.inFlightAssetUploads.remove(sha) != nil ? sha : nil
        }
    }

    private func popInFlightSave(for record: CKRecord) -> InFlightSave? {
        let recordID = record.recordID, recordType = record.recordType
        return lock.withLock {
            if recordType == CloudKitRecordCodec.RecordType.attachment {
                self.inFlightAssetUploads.remove(String(recordID.recordName.dropFirst(4)).lowercased())
                return nil
            }
            guard let attempt = record[Self.attemptField] as? String,
                  var attempts = self.inFlightSaves[recordID],
                  let idx = attempts.firstIndex(where: { $0.recordType == recordType && $0.attempt == attempt }) else {
                return nil
            }
            let matched = attempts.remove(at: idx)
            if attempts.isEmpty { self.inFlightSaves.removeValue(forKey: recordID) }
            else { self.inFlightSaves[recordID] = attempts }
            return matched
        }
    }

    private func clearInFlightLocked() {
        self.inFlightSaves.removeAll()
        self.inFlightDeletes.removeAll()
        self.inFlightRecordTypes.removeAll()
        self.inFlightAssetUploads.removeAll()
    }

    private func recordOutcome(failures: [CloudKitSyncFailure], conflicts: [RemoteDeleteConflict]) {
        guard !failures.isEmpty || !conflicts.isEmpty else { return }
        let immediateError: String? = lock.withLock {
            if !failures.isEmpty { self._recentFailures = failures }
            if self.isRunningSyncCycle {
                self.cycleFailures.append(contentsOf: failures)
                self.cycleConflicts.append(contentsOf: conflicts)
                return nil
            }
            if case .paused = self._status { return nil }
            if !failures.isEmpty { return CloudKitSyncError.syncFailed(failures).localizedDescription }
            return CloudKitSyncError.remoteDeleteConflicts(conflicts).localizedDescription
        }
        if let immediateError { updateStatus(.error(immediateError)) }
    }

    private static func loadPersistedPauseState(from container: DatabaseContainer) throws -> CloudKitSyncPauseState? {
        try container.writer.read { db in
            try LocalKVStore.readCodable(CloudKitSyncPauseState.self, key: syncPauseStateKVKey, in: db)
        }
    }

    private func updateStatus(_ next: CloudKitSyncStatus) {
        lock.withLock { _status = next }
        onStatusChanged?(next)
    }
}
