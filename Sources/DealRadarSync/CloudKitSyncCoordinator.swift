import CloudKit
import DealRadarCore
import Foundation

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

    /// Invoked whenever remote CloudKit changes are merged into local SQLite so UI stores can reload.
    public var onRemoteDealsApplied: (@Sendable ([DealItem]) -> Void)?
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

    /// Starts the underlying `CKSyncEngine` using the persisted state serialization (if any).
    /// Safe to call only when the app bundle is signed with CloudKit entitlements.
    public func start() throws {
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

        // Ensure our custom private zone exists and queue any locally dirty deals.
        engine.state.add(pendingDatabaseChanges: [
            .saveZone(CKRecordZone(zoneID: DealRecordCodec.zoneID))
        ])
        enqueueLocalDirtyDeals()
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

    /// Triggers an immediate fetch + send cycle.
    public func syncNow() async {
        guard let engine = stateLock.withLock({ _syncEngine }) else {
            updateStatus(.unavailable("CloudKit 同步引擎尚未启动"))
            return
        }
        updateStatus(.syncing)
        enqueueLocalDirtyDeals()
        do {
            try await engine.fetchChanges()
            try await engine.sendChanges()
            let thirtyDaysAgo = Date().addingTimeInterval(-30 * 86_400)
            _ = try? database.purgeSyncedTombstones(olderThan: thirtyDaysAgo)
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
            case .signOut, .switchAccounts:
                updateStatus(.unavailable("iCloud 账号已切换或退出登录"))
            @unknown default:
                break
            }

        case .fetchedRecordZoneChanges(let fetched):
            var appliedDeals: [DealItem] = []
            for modification in fetched.modifications {
                let record = modification.record
                guard record.recordType == DealRecordCodec.dealRecordType else { continue }
                do {
                    let remoteDeal = try DealRecordCodec.decode(
                        record: record,
                        attachmentsDirectory: database.attachmentsDirectoryURL
                    )
                    let merged = try database.applyRemoteDeal(remoteDeal)
                    try database.saveCloudKitSystemFields(DealRecordCodec.encodeSystemFields(of: record), for: merged.id)
                    appliedDeals.append(merged)
                } catch {
                    continue
                }
            }
            for deletion in fetched.deletions {
                if let dealID = DealRecordCodec.dealID(from: deletion.recordID) {
                    try? database.deleteDeal(id: dealID)
                }
            }
            if !appliedDeals.isEmpty {
                onRemoteDealsApplied?(appliedDeals)
            }

        case .sentRecordZoneChanges(let sent):
            var syncedIDs: [UUID] = []
            for savedRecord in sent.savedRecords {
                if let dealID = DealRecordCodec.dealID(from: savedRecord.recordID) {
                    try? database.saveCloudKitSystemFields(DealRecordCodec.encodeSystemFields(of: savedRecord), for: dealID)
                    syncedIDs.append(dealID)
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
            guard let dealID = DealRecordCodec.dealID(from: recordID),
                  let deal = self.database.loadDeal(id: dealID) else {
                syncEngine.state.remove(pendingRecordZoneChanges: [.saveRecord(recordID)])
                return nil
            }
            let sysFields = self.database.loadCloudKitSystemFields(for: dealID)
            return try? DealRecordCodec.encode(deal: deal, existingSystemFields: sysFields)
        }
    }

    private func updateStatus(_ newStatus: CloudKitSyncStatus) {
        stateLock.withLock {
            _status = newStatus
        }
        onStatusChanged?(newStatus)
    }
}
