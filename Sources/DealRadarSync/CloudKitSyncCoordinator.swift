import CloudKit
import DealRadarCore
import Foundation
#if os(macOS)
import Security
#endif

/// Private-database CloudKit sync backend built directly on Apple's native `CKSyncEngine`.
/// Bridges `DealRepository` (GRDB normalized storage + CRDT `SyncMergeService`) across Mac and iPhone,
/// subscribing automatically to `repository.changes()` (or driven by `UnifiedSyncCoordinator`).
public final class CloudKitSyncCoordinator: NSObject, CKSyncEngineDelegate, SyncBackend, @unchecked Sendable {
    public static let defaultContainerIdentifier = "iCloud.com.dealradar.sync"

    public let kind: SyncBackendKind = .cloudKit
    public let containerIdentifier: String
    public let repository: DealRepository
    private let manageOwnRepositorySubscriber: Bool

    private let stateLock = NSLock()
    private var _syncEngine: CKSyncEngine?
    private var _status: SyncStatus = .idle
    private var _subscriberTask: Task<Void, Never>?
    private var _lifecycleGeneration: UInt64 = 0
    private var _onRemoteDealsApplied: (@Sendable ([DealItem]) -> Void)?
    private var _onStatusChanged: (@Sendable (SyncStatus) -> Void)?
    private var _onRemoteWeChatConfigApplied: (@Sendable (WeChatSyncConfig) -> Void)?

    /// Invoked whenever remote CloudKit changes are merged into local storage so UI stores can refresh.
    public var onRemoteDealsApplied: (@Sendable ([DealItem]) -> Void)? {
        get { stateLock.withLock { _onRemoteDealsApplied } }
        set { stateLock.withLock { _onRemoteDealsApplied = newValue } }
    }
    /// Invoked whenever sync status transitions.
    public var onStatusChanged: (@Sendable (SyncStatus) -> Void)? {
        get { stateLock.withLock { _onStatusChanged } }
        set { stateLock.withLock { _onStatusChanged = newValue } }
    }

    /// Invoked when an E2EE `WeChatSyncConfig` record is fetched and merged from iCloud.
    public var onRemoteWeChatConfigApplied: (@Sendable (WeChatSyncConfig) -> Void)? {
        get { stateLock.withLock { _onRemoteWeChatConfigApplied } }
        set { stateLock.withLock { _onRemoteWeChatConfigApplied = newValue } }
    }

    public var status: SyncStatus {
        stateLock.withLock { _status }
    }

    public var isActive: Bool {
        stateLock.withLock { _syncEngine != nil }
    }

    public init(
        repository: DealRepository,
        containerIdentifier: String = CloudKitSyncCoordinator.defaultContainerIdentifier,
        manageOwnRepositorySubscriber: Bool = true
    ) {
        self.repository = repository
        self.containerIdentifier = containerIdentifier
        self.manageOwnRepositorySubscriber = manageOwnRepositorySubscriber
        super.init()
    }

    deinit {
        stateLock.withLock {
            _subscriberTask?.cancel()
            _subscriberTask = nil
        }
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

    /// Starts the underlying `CKSyncEngine` using the persisted state serialization (if any),
    /// and attaches the automatic `DealRepository.changes()` subscriber.
    public func start() async throws {
        let myGen: UInt64 = stateLock.withLock {
            _lifecycleGeneration &+= 1
            return _lifecycleGeneration
        }

        guard Self.hasCloudKitEntitlement() else {
            let reason = "当前开发包尚未嵌入 iCloud/CloudKit Entitlements（需使用带 Provisioning Profile 的 Xcode 签名包启用）"
            if stateLock.withLock({ _lifecycleGeneration == myGen }) {
                updateStatus(.unavailable(reason))
            }
            throw NSError(domain: "DealRadar.Sync", code: 403, userInfo: [NSLocalizedDescriptionKey: reason])
        }

        let container = CKContainer(identifier: containerIdentifier)
        let privateDB = container.privateCloudDatabase

        let savedState: CKSyncEngine.State.Serialization? = await repository.loadSyncEngineState().flatMap { data in
            try? JSONDecoder().decode(CKSyncEngine.State.Serialization.self, from: data)
        }

        // Abort if `stop()` or a newer `start()` ran while loading persisted state.
        let stillCurrent = stateLock.withLock { () -> Bool in
            guard _lifecycleGeneration == myGen else { return false }
            let config = CKSyncEngine.Configuration(
                database: privateDB,
                stateSerialization: savedState,
                delegate: self
            )
            let engine = CKSyncEngine(config)
            self._syncEngine = engine
            engine.state.add(pendingDatabaseChanges: [
                .saveZone(CKRecordZone(zoneID: DealRecordCodec.zoneID))
            ])
            return true
        }
        guard stillCurrent else { return }

        if manageOwnRepositorySubscriber {
            attachRepositorySubscriber()
        }
        await enqueueLocalDirtyDeals()
        await enqueueLocalDirtyMileageAccounts()
        await enqueueLocalDirtyWeChatConfig()
    }

    /// Detaches the repository change subscriber and tears down the active `CKSyncEngine`
    /// when the user disables iCloud private sync in Settings.
    public func stop() {
        stateLock.withLock {
            _lifecycleGeneration &+= 1
            _subscriberTask?.cancel()
            _subscriberTask = nil
            _syncEngine = nil
        }
        updateStatus(.idle)
    }

    public func handleLocalChange(_ change: RepositoryChange) async {
        switch change {
        case .dealsUpserted(_, let origin),
             .dealsSoftDeleted(_, let origin),
             .progressUpdated(_, _, let origin):
            if origin != .remoteSync {
                await enqueueLocalDirtyDeals()
            }
        case .mileageAccountsChanged(_, let origin):
            if origin != .remoteSync {
                await enqueueLocalDirtyMileageAccounts()
            }
        case .weChatConfigChanged(let origin):
            if origin != .remoteSync {
                await enqueueLocalDirtyWeChatConfig()
            }
        default:
            break
        }
    }

    /// Attaches a post-commit subscriber to `repository.changes()` that treats local mutations
    /// as wake-up signals and drains `deal_sync_state WHERE sync_dirty = 1` (preventing missed
    /// dirty records even if the bounded stream buffer coalesces under bulk scans).
    public func attachRepositorySubscriber() {
        let stream = repository.changes()
        stateLock.withLock {
            _subscriberTask?.cancel()
            _subscriberTask = Task { [weak self] in
                guard let self else { return }
                for await change in stream {
                    if Task.isCancelled { break }
                    await self.handleLocalChange(change)
                }
            }
        }
    }

    /// Registers all locally unsynced immutable deal `DomainEventRecord`s with `CKSyncEngine`.
    public func enqueueLocalDirtyDeals() async {
        guard let engine = stateLock.withLock({ _syncEngine }) else { return }
        guard let unsyncedEventIDs = try? await repository.loadUnsyncedDealDomainEventIDs(channel: "cloudkit"),
              !unsyncedEventIDs.isEmpty else { return }
        let changes: [CKSyncEngine.PendingRecordZoneChange] = unsyncedEventIDs.map {
            .saveRecord(DomainEventRecordCodec.recordID(for: $0))
        }
        engine.state.add(pendingRecordZoneChanges: changes)
    }

    /// Registers all locally dirty airline mileage accounts with `CKSyncEngine`.
    public func enqueueLocalDirtyMileageAccounts() async {
        guard let engine = stateLock.withLock({ _syncEngine }) else { return }
        guard let dirtyIDs = try? await repository.loadDirtyMileageAccountIDs(), !dirtyIDs.isEmpty else { return }
        let changes: [CKSyncEngine.PendingRecordZoneChange] = dirtyIDs.map {
            .saveRecord(MileageRecordCodec.recordID(for: $0))
        }
        engine.state.add(pendingRecordZoneChanges: changes)
    }

    /// Registers the singleton E2EE `WeChatSyncConfig` record with `CKSyncEngine` when locally modified (macOS only).
    public func enqueueLocalDirtyWeChatConfig() async {
        #if os(macOS)
        guard let engine = stateLock.withLock({ _syncEngine }) else { return }
        guard await repository.isWeChatConfigSyncDirty() else { return }
        engine.state.add(pendingRecordZoneChanges: [
            .saveRecord(WeChatConfigRecordCodec.singletonRecordID)
        ])
        #endif
    }

    /// Triggers an immediate fetch + send cycle plus tombstone and attachment GC maintenance.
    public func syncNow() async {
        let snapshot: (engine: CKSyncEngine?, gen: UInt64) = stateLock.withLock {
            (_syncEngine, _lifecycleGeneration)
        }
        guard let engine = snapshot.engine else {
            updateStatus(.unavailable("CloudKit 同步引擎尚未启动"))
            return
        }
        updateStatus(.syncing)
        await enqueueLocalDirtyDeals()
        await enqueueLocalDirtyMileageAccounts()
        await enqueueLocalDirtyWeChatConfig()
        do {
            try await engine.fetchChanges()
            guard stateLock.withLock({ _lifecycleGeneration == snapshot.gen }) else { return }
            try await engine.sendChanges()
            guard stateLock.withLock({ _lifecycleGeneration == snapshot.gen }) else { return }
            await SyncMaintenance.runPostSyncMaintenance(repository: repository)
            if stateLock.withLock({ _lifecycleGeneration == snapshot.gen }) {
                updateStatus(.succeeded(Date()))
            }
        } catch {
            if stateLock.withLock({ _lifecycleGeneration == snapshot.gen }) {
                updateStatus(.failed(error.localizedDescription))
            }
        }
    }

    // MARK: - CKSyncEngineDelegate

    public func handleEvent(_ event: CKSyncEngine.Event, syncEngine: CKSyncEngine) async {
        guard stateLock.withLock({ _syncEngine === syncEngine }) else { return }
        switch event {
        case .stateUpdate(let stateUpdate):
            if let data = try? JSONEncoder().encode(stateUpdate.stateSerialization) {
                try? await repository.saveSyncEngineState(data)
            }

        case .accountChange(let accountChange):
            switch accountChange.changeType {
            case .signIn:
                await enqueueLocalDirtyDeals()
                await enqueueLocalDirtyMileageAccounts()
                await enqueueLocalDirtyWeChatConfig()
            case .signOut, .switchAccounts:
                updateStatus(.unavailable("iCloud 账号已切换或退出登录"))
            @unknown default:
                break
            }

        case .fetchedRecordZoneChanges(let fetched):
            var fetchedEvents: [DomainEventRecord] = []
            var pushBackMileageIDs: [UUID] = []
            for modification in fetched.modifications {
                let record = modification.record
                if record.recordType == DomainEventRecordCodec.recordType {
                    if let event = try? await DomainEventRecordCodec.decode(
                        record: record,
                        attachmentStore: repository.attachments
                    ) {
                        fetchedEvents.append(event)
                    }
                } else if record.recordType == MileageRecordCodec.recordType {
                    if let remoteAccount = try? MileageRecordCodec.decode(record: record),
                       let (merged, needsPushBack) = try? await repository.applyRemoteMileageAccount(
                           remoteAccount,
                           systemFields: MileageRecordCodec.encodeSystemFields(of: record)
                       ),
                       needsPushBack {
                        pushBackMileageIDs.append(merged.id)
                    }
                } else if record.recordType == WeChatConfigRecordCodec.recordType {
                    #if os(macOS)
                    if let remoteConfig = try? WeChatConfigRecordCodec.decode(record: record),
                       let (merged, needsPushBack) = try? await repository.applyRemoteWeChatConfig(
                           remoteConfig,
                           systemFields: WeChatConfigRecordCodec.encodeSystemFields(of: record)
                       ) {
                        onRemoteWeChatConfigApplied?(merged)
                        if needsPushBack {
                            syncEngine.state.add(pendingRecordZoneChanges: [
                                .saveRecord(WeChatConfigRecordCodec.singletonRecordID)
                            ])
                        }
                    }
                    #endif
                }
            }
            for deletion in fetched.deletions {
                if let accountID = MileageRecordCodec.accountID(from: deletion.recordID) {
                    try? await repository.softDeleteMileageAccount(
                        id: accountID,
                        markSyncDirty: false,
                        origin: .remoteSync
                    )
                }
            }
            let appliedDeals: [DealItem] = fetchedEvents.isEmpty
                ? []
                : ((try? await repository.appendAndMaterializeRemoteDomainEvents(
                    fetchedEvents,
                    markSyncedChannel: "cloudkit"
                )) ?? [])
            let pushBackChanges: [CKSyncEngine.PendingRecordZoneChange] = pushBackMileageIDs.map {
                .saveRecord(MileageRecordCodec.recordID(for: $0))
            }
            if !pushBackChanges.isEmpty {
                syncEngine.state.add(pendingRecordZoneChanges: pushBackChanges)
            }
            await SyncMaintenance.reconcilePulledDeals(
                repository: repository,
                appliedDeals: appliedDeals,
                onDedupProducedDirtyDeals: { [weak self] in
                    await self?.enqueueLocalDirtyDeals()
                },
                onRemoteDealsApplied: onRemoteDealsApplied
            )

        case .sentRecordZoneChanges(let sent):
            var syncedEventIDs: [UUID] = []
            var syncedDealHLCs: [UUID: String] = [:]
            var syncedMileageHLCs: [UUID: String] = [:]
            var retryChanges: [CKSyncEngine.PendingRecordZoneChange] = []
            for savedRecord in sent.savedRecords {
                if let eventID = DomainEventRecordCodec.eventID(from: savedRecord.recordID) {
                    syncedEventIDs.append(eventID)
                    if let aggIDRaw = savedRecord["aggregateID"] as? String,
                       let dealID = UUID(uuidString: aggIDRaw),
                       let eventHLC = savedRecord["hlc"] as? String {
                        if let existing = syncedDealHLCs[dealID] {
                            if HybridLogicalClock.compare(eventHLC, existing) == .orderedDescending {
                                syncedDealHLCs[dealID] = eventHLC
                            }
                        } else {
                            syncedDealHLCs[dealID] = eventHLC
                        }
                    }
                    continue
                }
                let uploadedHLC = (savedRecord["hlcTimestamp"] as? String) ?? ""
                if let accountID = MileageRecordCodec.accountID(from: savedRecord.recordID) {
                    try? await repository.saveMileageCloudKitSystemFields(
                        MileageRecordCodec.encodeSystemFields(of: savedRecord),
                        for: accountID
                    )
                    if let existing = syncedMileageHLCs[accountID] {
                        if HybridLogicalClock.compare(uploadedHLC, existing) == .orderedDescending {
                            syncedMileageHLCs[accountID] = uploadedHLC
                        }
                    } else {
                        syncedMileageHLCs[accountID] = uploadedHLC
                    }
                } else if WeChatConfigRecordCodec.isWeChatConfigRecordID(savedRecord.recordID) {
                    try? await repository.saveWeChatConfigCloudKitSystemFields(
                        WeChatConfigRecordCodec.encodeSystemFields(of: savedRecord)
                    )
                    let cleared = (try? await repository.markWeChatConfigSynced(uploadedHLC: uploadedHLC)) ?? true
                    if !cleared {
                        retryChanges.append(.saveRecord(WeChatConfigRecordCodec.singletonRecordID))
                    }
                }
            }
            if !syncedEventIDs.isEmpty {
                try? await repository.markDomainEventsSynced(ids: syncedEventIDs, channel: "cloudkit")
            }
            if !syncedDealHLCs.isEmpty {
                _ = try? await repository.markDealsSynced(syncedHLCByID: syncedDealHLCs)
            }
            if !syncedMileageHLCs.isEmpty {
                if let stillDirtyMileage = try? await repository.markMileageAccountsSynced(syncedHLCByID: syncedMileageHLCs) {
                    retryChanges.append(contentsOf: stillDirtyMileage.map {
                        .saveRecord(MileageRecordCodec.recordID(for: $0))
                    })
                }
            }

            // Immutable DomainEventRecords never collide; if the same event_id already exists on server,
            // acknowledge it as synced. Mileage and WeChatConfig still resolve concurrent updates via CRDT.
            for failed in sent.failedRecordSaves {
                if failed.error.code == .serverRecordChanged,
                   let serverRecord = failed.error.serverRecord,
                   let eventID = DomainEventRecordCodec.eventID(from: serverRecord.recordID) {
                    try? await repository.markDomainEventsSynced(ids: [eventID], channel: "cloudkit")
                    continue
                }
                #if os(macOS)
                if failed.error.code == .serverRecordChanged,
                   let serverRecord = failed.error.serverRecord,
                   WeChatConfigRecordCodec.isWeChatConfigRecordID(serverRecord.recordID),
                   let remoteConfig = try? WeChatConfigRecordCodec.decode(record: serverRecord) {
                    if let (merged, needsPushBack) = try? await repository.applyRemoteWeChatConfig(
                        remoteConfig,
                        systemFields: WeChatConfigRecordCodec.encodeSystemFields(of: serverRecord)
                    ) {
                        onRemoteWeChatConfigApplied?(merged)
                        if needsPushBack {
                            retryChanges.append(.saveRecord(serverRecord.recordID))
                        }
                    }
                    continue
                }
                #endif
                if failed.error.code == .serverRecordChanged,
                   let serverRecord = failed.error.serverRecord,
                   MileageRecordCodec.accountID(from: serverRecord.recordID) != nil,
                   let remoteAccount = try? MileageRecordCodec.decode(record: serverRecord) {
                    _ = try? await repository.applyRemoteMileageAccount(
                        remoteAccount,
                        systemFields: MileageRecordCodec.encodeSystemFields(of: serverRecord)
                    )
                    retryChanges.append(.saveRecord(serverRecord.recordID))
                }
            }
            if !retryChanges.isEmpty {
                syncEngine.state.add(pendingRecordZoneChanges: retryChanges)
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
        guard stateLock.withLock({ _syncEngine === syncEngine }) else { return nil }
        let scope = context.options.scope
        let pending = syncEngine.state.pendingRecordZoneChanges.filter { scope.contains($0) }
        guard !pending.isEmpty else { return nil }

        return await CKSyncEngine.RecordZoneChangeBatch(pendingChanges: pending) { recordID in
            if WeChatConfigRecordCodec.isWeChatConfigRecordID(recordID) {
                #if os(macOS)
                guard let config = await self.repository.loadWeChatConfigForSyncUpload() else {
                    return nil
                }
                let sysFields = await self.repository.loadWeChatConfigCloudKitSystemFields()
                return try? WeChatConfigRecordCodec.encode(config: config, existingSystemFields: sysFields)
                #else
                syncEngine.state.remove(pendingRecordZoneChanges: [.saveRecord(recordID)])
                return nil
                #endif
            }
            if let accountID = MileageRecordCodec.accountID(from: recordID) {
                guard let account = await self.repository.loadMileageAccount(id: accountID) else {
                    syncEngine.state.remove(pendingRecordZoneChanges: [.saveRecord(recordID)])
                    return nil
                }
                let sysFields = await self.repository.loadMileageCloudKitSystemFields(for: accountID)
                return try? MileageRecordCodec.encode(account: account, existingSystemFields: sysFields)
            }
            guard let eventID = DomainEventRecordCodec.eventID(from: recordID),
                  let event = try? await self.repository.loadDomainEvent(id: eventID) else {
                syncEngine.state.remove(pendingRecordZoneChanges: [.saveRecord(recordID)])
                return nil
            }
            return try? DomainEventRecordCodec.encode(
                event: event,
                attachmentStore: self.repository.attachments
            )
        }
    }

    private func updateStatus(_ newStatus: SyncStatus) {
        stateLock.withLock {
            _status = newStatus
        }
        onStatusChanged?(newStatus)
    }
}
