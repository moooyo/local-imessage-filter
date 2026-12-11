import CloudKit
import DealRadarCore
import Foundation
#if os(macOS)
import Security
#endif

public enum CloudKitSyncStatus: Equatable, Sendable {
    case idle
    case syncing
    case succeeded(Date)
    case unavailable(String)
    case failed(String)
}

/// Private-database CloudKit sync coordinator built directly on Apple's native `CKSyncEngine`.
/// Bridges local SQLite (`DatabaseService`) + conflict resolution (`SyncMergeService`) across Mac and iPhone
/// with zero custom backend servers.
public final class CloudKitSyncCoordinator: NSObject, CKSyncEngineDelegate, @unchecked Sendable {
    public static let defaultContainerIdentifier = "iCloud.com.dealradar.sync"

    public let containerIdentifier: String
    public let database: DatabaseService

    private let stateLock = NSLock()
    private var _syncEngine: CKSyncEngine?
    private var _status: CloudKitSyncStatus = .idle

    private let inboxEncoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    private let inboxDecoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    /// Invoked whenever remote CloudKit changes are merged into local SQLite so UI stores can reload.
    public var onRemoteDealsApplied: (@Sendable ([DealItem]) -> Void)?
    /// Invoked on Mac when iPhone offloads raw text/screenshots for Mac-side AI analysis.
    public var onRemoteInboxTasksFetched: (@Sendable ([RemoteInboxTask]) -> Void)?
    /// Invoked whenever sync status transitions.
    public var onStatusChanged: (@Sendable (CloudKitSyncStatus) -> Void)?

    public var status: CloudKitSyncStatus {
        stateLock.withLock { _status }
    }

    public init(
        database: DatabaseService,
        containerIdentifier: String = CloudKitSyncCoordinator.defaultContainerIdentifier
    ) {
        self.database = database
        self.containerIdentifier = containerIdentifier
        super.init()
    }

    /// Checks whether the running binary carries CloudKit entitlements so unentitled local dev builds
    /// fail gracefully instead of triggering an Obj-C `CKException`.
    public static func hasCloudKitEntitlement() -> Bool {
        #if os(macOS)
        guard let task = SecTaskCreateFromSelf(nil) else { return false }
        let services = SecTaskCopyValueForEntitlement(task, "com.apple.developer.icloud-services" as CFString, nil)
        let containers = SecTaskCopyValueForEntitlement(task, "com.apple.developer.icloud-container-identifiers" as CFString, nil)
        guard let serviceList = services as? [String],
              let containerList = containers as? [String] else {
            return false
        }
        return serviceList.contains("CloudKit") && !containerList.isEmpty
        #else
        return true
        #endif
    }

    /// Starts the underlying `CKSyncEngine` using the persisted state serialization (if any).
    /// Fails cleanly with a descriptive error if the build lacks CloudKit entitlements.
    public func start() throws {
        guard Self.hasCloudKitEntitlement() else {
            let reason = "当前开发包尚未嵌入 iCloud/CloudKit Entitlements（需使用带 Provisioning Profile 的 Xcode 签名包启用）"
            updateStatus(.unavailable(reason))
            throw NSError(domain: "DealRadar.Sync", code: 403, userInfo: [NSLocalizedDescriptionKey: reason])
        }

        let container = CKContainer(identifier: containerIdentifier)
        let privateDB = container.privateCloudDatabase

        let savedState: CKSyncEngine.State.Serialization? = database.loadSyncEngineState().flatMap { data in
            try? JSONDecoder().decode(CKSyncEngine.State.Serialization.self, from: data)
        }

        let config = CKSyncEngine.Configuration(
            database: privateDB,
            stateSerialization: savedState,
            delegate: self
        )
        let engine = CKSyncEngine(config)
        stateLock.withLock {
            self._syncEngine = engine
        }

        // Ensure our custom private zone exists and queue any locally dirty deals or pending outbound inbox tasks.
        engine.state.add(pendingDatabaseChanges: [
            .saveZone(CKRecordZone(zoneID: DealRecordCodec.zoneID))
        ])
        enqueueLocalDirtyDeals()
        enqueuePendingOutboundInboxTasks()
    }

    /// Registers all locally dirty deals (including soft-delete tombstones) with `CKSyncEngine`.
    public func enqueueLocalDirtyDeals() {
        guard let engine = stateLock.withLock({ _syncEngine }) else { return }
        guard let dirtyDeals = try? database.loadDirtyDeals(), !dirtyDeals.isEmpty else { return }
        let changes: [CKSyncEngine.PendingRecordZoneChange] = dirtyDeals.map {
            .saveRecord(DealRecordCodec.recordID(for: $0.id))
        }
        engine.state.add(pendingRecordZoneChanges: changes)
    }

    /// Registers all persisted outbound `RemoteInboxTask`s from SQLite with `CKSyncEngine`.
    public func enqueuePendingOutboundInboxTasks() {
        guard let engine = stateLock.withLock({ _syncEngine }) else { return }
        guard let rows = try? database.loadOutboundInboxTaskPayloads(), !rows.isEmpty else { return }
        let changes: [CKSyncEngine.PendingRecordZoneChange] = rows.map {
            .saveRecord(RemoteInboxCodec.recordID(for: $0.id))
        }
        engine.state.add(pendingRecordZoneChanges: changes)
    }

    /// Persists and enqueues a raw capture task from iPhone to be uploaded to CloudKit and processed by Mac.
    /// Durable in SQLite (`remote_inbox_outbox`) so offline periods or app termination never drop tasks.
    public func enqueueRemoteInboxTask(_ task: RemoteInboxTask) {
        if let data = try? inboxEncoder.encode(task) {
            try? database.saveOutboundInboxTaskPayload(id: task.id, createdAt: task.createdAt, payload: data)
        }
        guard let engine = stateLock.withLock({ _syncEngine }) else { return }
        engine.state.add(pendingRecordZoneChanges: [
            .saveRecord(RemoteInboxCodec.recordID(for: task.id))
        ])
    }

    /// Deletes a completed `RemoteInboxTask` from CloudKit after Mac finishes analyzing it.
    public func deleteRemoteInboxTask(id: UUID) {
        try? database.deleteOutboundInboxTask(id: id)
        guard let engine = stateLock.withLock({ _syncEngine }) else { return }
        engine.state.add(pendingRecordZoneChanges: [
            .deleteRecord(RemoteInboxCodec.recordID(for: id))
        ])
    }

    /// Returns all currently persisted outbound inbox tasks waiting for CloudKit upload.
    public func pendingOutboundInboxTasks() -> [RemoteInboxTask] {
        guard let rows = try? database.loadOutboundInboxTaskPayloads() else { return [] }
        return rows.compactMap { try? inboxDecoder.decode(RemoteInboxTask.self, from: $0.payload) }
    }

    /// Triggers an immediate fetch + send cycle.
    public func syncNow() async {
        guard let engine = stateLock.withLock({ _syncEngine }) else {
            updateStatus(.unavailable("CloudKit 同步引擎尚未启动"))
            return
        }
        updateStatus(.syncing)
        enqueueLocalDirtyDeals()
        enqueuePendingOutboundInboxTasks()
        do {
            try await engine.fetchChanges()
            try await engine.sendChanges()
            let thirtyDaysAgo = Date().addingTimeInterval(-30 * 86_400)
            _ = try? database.purgeSyncedTombstones(olderThan: thirtyDaysAgo)
            let pendingOutboxImages = Set(pendingOutboundInboxTasks().flatMap(\.imageFilePaths))
            _ = database.purgeOrphanedAttachments(extraReferencedPaths: pendingOutboxImages)
            updateStatus(.succeeded(Date()))
        } catch {
            updateStatus(.failed(error.localizedDescription))
        }
    }

    // MARK: - CKSyncEngineDelegate

    public func handleEvent(_ event: CKSyncEngine.Event, syncEngine: CKSyncEngine) async {
        switch event {
        case .stateUpdate(let stateUpdate):
            if let data = try? JSONEncoder().encode(stateUpdate.stateSerialization) {
                try? database.saveSyncEngineState(data)
            }

        case .accountChange(let accountChange):
            switch accountChange.changeType {
            case .signIn:
                enqueueLocalDirtyDeals()
                enqueuePendingOutboundInboxTasks()
            case .signOut, .switchAccounts:
                updateStatus(.unavailable("iCloud 账号已切换或退出登录"))
            @unknown default:
                break
            }

        case .fetchedRecordZoneChanges(let fetched):
            var appliedDeals: [DealItem] = []
            var fetchedInboxTasks: [RemoteInboxTask] = []
            for modification in fetched.modifications {
                let record = modification.record
                if record.recordType == DealRecordCodec.dealRecordType {
                    do {
                        let remoteDeal = try DealRecordCodec.decode(
                            record: record,
                            attachmentsDirectory: database.attachmentsDirectoryURL
                        )
                        let merged = try database.applyRemoteDeal(remoteDeal)
                        try database.saveCloudKitSystemFields(DealRecordCodec.encodeSystemFields(of: record), for: merged.id)
                        if let manifest = record["imageManifestJSON"] as? Data {
                            try? database.saveSyncedImageManifest(manifest, for: merged.id)
                        }
                        appliedDeals.append(merged)
                    } catch {
                        continue
                    }
                } else if record.recordType == RemoteInboxCodec.recordType {
                    if let task = try? RemoteInboxCodec.decode(
                        record: record,
                        attachmentsDirectory: database.attachmentsDirectoryURL
                    ), task.state == .pending {
                        fetchedInboxTasks.append(task)
                    }
                }
            }
            for deletion in fetched.deletions {
                if let dealID = DealRecordCodec.dealID(from: deletion.recordID) {
                    try? database.deleteDeal(id: dealID, markSyncDirty: false)
                }
            }
            if !appliedDeals.isEmpty {
                if let mergeDirectives = try? database.applyCrossDeviceDedup(), !mergeDirectives.isEmpty {
                    enqueueLocalDirtyDeals()
                    appliedDeals.append(contentsOf: mergeDirectives.map(\.winner))
                    appliedDeals.append(contentsOf: mergeDirectives.map(\.loserTombstone))
                }
                onRemoteDealsApplied?(appliedDeals)
            }
            if !fetchedInboxTasks.isEmpty {
                onRemoteInboxTasksFetched?(fetchedInboxTasks)
            }

        case .sentRecordZoneChanges(let sent):
            var syncedIDs: [UUID] = []
            for savedRecord in sent.savedRecords {
                if let dealID = DealRecordCodec.dealID(from: savedRecord.recordID) {
                    try? database.saveCloudKitSystemFields(DealRecordCodec.encodeSystemFields(of: savedRecord), for: dealID)
                    if let manifest = savedRecord["imageManifestJSON"] as? Data {
                        try? database.saveSyncedImageManifest(manifest, for: dealID)
                    }
                    syncedIDs.append(dealID)
                } else if let inboxTaskID = RemoteInboxCodec.taskID(from: savedRecord.recordID) {
                    try? database.deleteOutboundInboxTask(id: inboxTaskID)
                }
            }
            if !syncedIDs.isEmpty {
                try? database.markDealsSynced(ids: syncedIDs)
            }

            // Resolve concurrent `serverRecordChanged` conflicts deterministically via `SyncMergeService`.
            var retryChanges: [CKSyncEngine.PendingRecordZoneChange] = []
            var resolvedDeals: [DealItem] = []
            for failed in sent.failedRecordSaves {
                guard failed.error.code == .serverRecordChanged,
                      let serverRecord = failed.error.serverRecord,
                      let dealID = DealRecordCodec.dealID(from: serverRecord.recordID),
                      let localDeal = database.loadDeal(id: dealID) else {
                    continue
                }
                if let remoteDeal = try? DealRecordCodec.decode(
                    record: serverRecord,
                    attachmentsDirectory: database.attachmentsDirectoryURL
                ) {
                    let merged = SyncMergeService.merge(local: localDeal, remote: remoteDeal)
                    try? database.upsertDeal(merged, markSyncDirty: true)
                    try? database.saveCloudKitSystemFields(DealRecordCodec.encodeSystemFields(of: serverRecord), for: dealID)
                    if let manifest = serverRecord["imageManifestJSON"] as? Data {
                        try? database.saveSyncedImageManifest(manifest, for: dealID)
                    }
                    retryChanges.append(.saveRecord(serverRecord.recordID))
                    resolvedDeals.append(merged)
                }
            }
            if !retryChanges.isEmpty {
                syncEngine.state.add(pendingRecordZoneChanges: retryChanges)
            }
            if !resolvedDeals.isEmpty {
                onRemoteDealsApplied?(resolvedDeals)
            }

        case .fetchedDatabaseChanges, .sentDatabaseChanges, .willFetchChanges, .willFetchRecordZoneChanges,
             .didFetchRecordZoneChanges, .didFetchChanges, .willSendChanges, .didSendChanges:
            break

        @unknown default:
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
            if let inboxTaskID = RemoteInboxCodec.taskID(from: recordID) {
                guard let payload = self.database.loadOutboundInboxTaskPayload(id: inboxTaskID),
                      let task = try? self.inboxDecoder.decode(RemoteInboxTask.self, from: payload) else {
                    syncEngine.state.remove(pendingRecordZoneChanges: [.saveRecord(recordID)])
                    return nil
                }
                return try? RemoteInboxCodec.encode(task: task)
            }
            guard let dealID = DealRecordCodec.dealID(from: recordID),
                  let deal = self.database.loadDeal(id: dealID) else {
                syncEngine.state.remove(pendingRecordZoneChanges: [.saveRecord(recordID)])
                return nil
            }
            let sysFields = self.database.loadCloudKitSystemFields(for: dealID)
            let prevManifest = self.database.loadSyncedImageManifest(for: dealID)
            return try? DealRecordCodec.encode(
                deal: deal,
                existingSystemFields: sysFields,
                previousImageManifest: prevManifest
            )
        }
    }

    private func updateStatus(_ newStatus: CloudKitSyncStatus) {
        stateLock.withLock {
            _status = newStatus
        }
        onStatusChanged?(newStatus)
    }
}
