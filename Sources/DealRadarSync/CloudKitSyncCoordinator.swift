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
/// Bridges `DealRepository` (GRDB normalized storage + CRDT `SyncMergeService`) across Mac and iPhone,
/// subscribing automatically to `repository.changes()` so local edits are never missed.
public final class CloudKitSyncCoordinator: NSObject, CKSyncEngineDelegate, @unchecked Sendable {
    public static let defaultContainerIdentifier = "iCloud.com.dealradar.sync"

    public let containerIdentifier: String
    public let repository: DealRepository

    private let stateLock = NSLock()
    private var _syncEngine: CKSyncEngine?
    private var _status: CloudKitSyncStatus = .idle
    private var _subscriberTask: Task<Void, Never>?
    private var _lifecycleGeneration: UInt64 = 0
    private var _onRemoteDealsApplied: (@Sendable ([DealItem]) -> Void)?
    private var _onRemoteInboxTasksFetched: (@Sendable ([RemoteInboxTask]) -> Void)?
    private var _onStatusChanged: (@Sendable (CloudKitSyncStatus) -> Void)?
    private var _onRemoteWeChatConfigApplied: (@Sendable (WeChatSyncConfig) -> Void)?

    /// Invoked whenever remote CloudKit changes are merged into local storage so UI stores can refresh.
    public var onRemoteDealsApplied: (@Sendable ([DealItem]) -> Void)? {
        get { stateLock.withLock { _onRemoteDealsApplied } }
        set { stateLock.withLock { _onRemoteDealsApplied = newValue } }
    }
    /// Invoked on Mac when iPhone offloads raw text/screenshots for Mac-side AI analysis.
    public var onRemoteInboxTasksFetched: (@Sendable ([RemoteInboxTask]) -> Void)? {
        get { stateLock.withLock { _onRemoteInboxTasksFetched } }
        set { stateLock.withLock { _onRemoteInboxTasksFetched = newValue } }
    }
    /// Invoked whenever sync status transitions.
    public var onStatusChanged: (@Sendable (CloudKitSyncStatus) -> Void)? {
        get { stateLock.withLock { _onStatusChanged } }
        set { stateLock.withLock { _onStatusChanged = newValue } }
    }

    /// Invoked when an E2EE `WeChatSyncConfig` record is fetched and merged from iCloud.
    public var onRemoteWeChatConfigApplied: (@Sendable (WeChatSyncConfig) -> Void)? {
        get { stateLock.withLock { _onRemoteWeChatConfigApplied } }
        set { stateLock.withLock { _onRemoteWeChatConfigApplied = newValue } }
    }

    public var status: CloudKitSyncStatus {
        stateLock.withLock { _status }
    }

    public init(
        repository: DealRepository,
        containerIdentifier: String = CloudKitSyncCoordinator.defaultContainerIdentifier
    ) {
        self.repository = repository
        self.containerIdentifier = containerIdentifier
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

        attachRepositorySubscriber()
        await enqueueLocalDirtyDeals()
        await enqueueLocalDirtyMileageAccounts()
        await enqueueLocalDirtyWeChatConfig()
        await enqueuePendingOutboundInboxTasks()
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
                    switch change {
                    case .dealsUpserted(_, let origin),
                         .dealsSoftDeleted(_, let origin),
                         .progressUpdated(_, _, let origin):
                        if origin != .remoteSync {
                            await self.enqueueLocalDirtyDeals()
                        }
                    case .mileageAccountsChanged(_, let origin):
                        if origin != .remoteSync {
                            await self.enqueueLocalDirtyMileageAccounts()
                        }
                    case .weChatConfigChanged(let origin):
                        if origin != .remoteSync {
                            await self.enqueueLocalDirtyWeChatConfig()
                        }
                    case .outboxEnqueued:
                        await self.enqueuePendingOutboundInboxTasks()
                    default:
                        break
                    }
                }
            }
        }
    }

    /// Registers all locally dirty deals (including soft-delete tombstones) with `CKSyncEngine`.
    public func enqueueLocalDirtyDeals() async {
        guard let engine = stateLock.withLock({ _syncEngine }) else { return }
        guard let dirtyIDs = try? await repository.loadDirtyDealIDs(), !dirtyIDs.isEmpty else { return }
        let changes: [CKSyncEngine.PendingRecordZoneChange] = dirtyIDs.map {
            .saveRecord(DealRecordCodec.recordID(for: $0))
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

    /// Registers all queued/uploading persisted outbound `RemoteInboxTask`s from GRDB `outbox_tasks` with `CKSyncEngine`.
    /// Tasks in `.failed` state remain visible in `SyncHealthProjection` until the user explicitly retries them.
    public func enqueuePendingOutboundInboxTasks() async {
        guard let engine = stateLock.withLock({ _syncEngine }) else { return }
        guard let records = try? await repository.loadOutboxTasks() else { return }
        let eligible = records.filter { $0.state != .failed && $0.state != .uploaded }
        guard !eligible.isEmpty else { return }
        let changes: [CKSyncEngine.PendingRecordZoneChange] = eligible.map {
            .saveRecord(RemoteInboxCodec.recordID(for: $0.id))
        }
        engine.state.add(pendingRecordZoneChanges: changes)
    }

    /// Resets all failed outbox tasks back to `queued`, re-registers them with `CKSyncEngine`, and triggers sync.
    public func retryFailedOutboxTasks() async {
        _ = try? await repository.retryFailedOutboxTasks()
        await enqueuePendingOutboundInboxTasks()
        if stateLock.withLock({ _syncEngine }) != nil {
            await syncNow()
        }
    }

    /// Resets a single failed outbox task back to `queued`, re-registers it with `CKSyncEngine`, and triggers sync.
    public func retryOutboxTask(id: UUID) async {
        _ = try? await repository.retryOutboxTask(id: id)
        await enqueuePendingOutboundInboxTasks()
        if stateLock.withLock({ _syncEngine }) != nil {
            await syncNow()
        }
    }

    /// Persists and enqueues a raw capture task from iPhone to be uploaded to CloudKit and processed by Mac.
    /// Durable in GRDB (`outbox_tasks` + `outbox_task_attachments`) so offline periods or restarts never drop tasks.
    public func enqueueRemoteInboxTask(_ task: RemoteInboxTask) async {
        var attachmentSHAs: [String] = []
        for path in task.imageFilePaths {
            let url = URL(fileURLWithPath: path)
            if let existingSHA = Self.extractSHA256(from: path) {
                attachmentSHAs.append(existingSHA)
            } else if FileManager.default.fileExists(atPath: url.path),
                      let data = try? Data(contentsOf: url),
                      let stored = try? await repository.attachments.ingestImageData(data) {
                attachmentSHAs.append(stored.sha256)
            }
        }

        let record = OutboxTaskRecord(
            id: task.id,
            intent: task.intent.rawValue,
            targetCampaignID: task.targetCampaignID,
            rawText: task.rawText,
            sourceNote: task.sourceNote,
            state: .queued,
            attachmentSHAs: attachmentSHAs,
            createdAt: task.createdAt,
            updatedAt: Date()
        )
        try? await repository.enqueueOutboxTask(record)

        guard let engine = stateLock.withLock({ _syncEngine }) else { return }
        engine.state.add(pendingRecordZoneChanges: [
            .saveRecord(RemoteInboxCodec.recordID(for: task.id))
        ])
    }

    /// Deletes a completed `RemoteInboxTask` from local outbox and CloudKit after Mac finishes analyzing it.
    public func deleteRemoteInboxTask(id: UUID) async {
        try? await repository.deleteOutboxTask(id: id)
        guard let engine = stateLock.withLock({ _syncEngine }) else { return }
        engine.state.add(pendingRecordZoneChanges: [
            .deleteRecord(RemoteInboxCodec.recordID(for: id))
        ])
    }

    /// Returns all currently persisted outbound inbox tasks waiting for CloudKit upload.
    public func pendingOutboundInboxTasks() async -> [RemoteInboxTask] {
        guard let records = try? await repository.loadOutboxTasks() else { return [] }
        return records.map(remoteInboxTask(from:))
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
        await enqueuePendingOutboundInboxTasks()
        do {
            try await engine.fetchChanges()
            guard stateLock.withLock({ _lifecycleGeneration == snapshot.gen }) else { return }
            try await engine.sendChanges()
            guard stateLock.withLock({ _lifecycleGeneration == snapshot.gen }) else { return }
            let thirtyDaysAgo = Date().addingTimeInterval(-30 * 86_400)
            _ = try? await repository.purgeSyncedTombstones(olderThan: thirtyDaysAgo)
            _ = try? await repository.attachments.runGarbageCollection()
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
                await enqueuePendingOutboundInboxTasks()
            case .signOut, .switchAccounts:
                updateStatus(.unavailable("iCloud 账号已切换或退出登录"))
            @unknown default:
                break
            }

        case .fetchedRecordZoneChanges(let fetched):
            var appliedDeals: [DealItem] = []
            var pushBackDealIDs: [UUID] = []
            var pushBackMileageIDs: [UUID] = []
            var fetchedInboxTasks: [RemoteInboxTask] = []
            for modification in fetched.modifications {
                let record = modification.record
                if record.recordType == DealRecordCodec.dealRecordType {
                    do {
                        let remoteDeal = try await DealRecordCodec.decode(
                            record: record,
                            attachmentStore: repository.attachments
                        )
                        let (merged, needsPushBack) = try await repository.applyRemoteDeal(
                            remoteDeal,
                            systemFields: DealRecordCodec.encodeSystemFields(of: record),
                            syncedManifest: record["imageManifestJSON"] as? Data
                        )
                        appliedDeals.append(merged)
                        if needsPushBack {
                            pushBackDealIDs.append(merged.id)
                        }
                    } catch {
                        continue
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
                } else if record.recordType == RemoteInboxCodec.recordType {
                    if let task = try? await RemoteInboxCodec.decode(
                        record: record,
                        attachmentStore: repository.attachments
                    ), task.state == .pending {
                        fetchedInboxTasks.append(task)
                    }
                }
            }
            for deletion in fetched.deletions {
                if let dealID = DealRecordCodec.dealID(from: deletion.recordID) {
                    _ = try? await repository.softDeleteDeals(
                        ids: [dealID],
                        markSyncDirty: false,
                        origin: .remoteSync
                    )
                } else if let accountID = MileageRecordCodec.accountID(from: deletion.recordID) {
                    try? await repository.softDeleteMileageAccount(
                        id: accountID,
                        markSyncDirty: false,
                        origin: .remoteSync
                    )
                }
            }
            var pushBackChanges: [CKSyncEngine.PendingRecordZoneChange] = pushBackDealIDs.map {
                .saveRecord(DealRecordCodec.recordID(for: $0))
            }
            pushBackChanges.append(contentsOf: pushBackMileageIDs.map {
                .saveRecord(MileageRecordCodec.recordID(for: $0))
            })
            if !pushBackChanges.isEmpty {
                syncEngine.state.add(pendingRecordZoneChanges: pushBackChanges)
            }
            if !appliedDeals.isEmpty {
                if let mergeDirectives = try? await repository.applyCrossDeviceDedup(), !mergeDirectives.isEmpty {
                    await enqueueLocalDirtyDeals()
                    appliedDeals.append(contentsOf: mergeDirectives.map(\.winner))
                    appliedDeals.append(contentsOf: mergeDirectives.map(\.loserTombstone))
                }
                onRemoteDealsApplied?(appliedDeals)
            }
            if !fetchedInboxTasks.isEmpty {
                onRemoteInboxTasksFetched?(fetchedInboxTasks)
            }

        case .sentRecordZoneChanges(let sent):
            var syncedDealHLCs: [UUID: String] = [:]
            var syncedMileageHLCs: [UUID: String] = [:]
            var retryChanges: [CKSyncEngine.PendingRecordZoneChange] = []
            for savedRecord in sent.savedRecords {
                let uploadedHLC = (savedRecord["hlcTimestamp"] as? String) ?? ""
                if let dealID = DealRecordCodec.dealID(from: savedRecord.recordID) {
                    try? await repository.saveCloudKitSystemFields(
                        DealRecordCodec.encodeSystemFields(of: savedRecord),
                        for: dealID
                    )
                    if let manifest = savedRecord["imageManifestJSON"] as? Data {
                        try? await repository.saveSyncedImageManifest(manifest, for: dealID)
                    }
                    if let existing = syncedDealHLCs[dealID] {
                        if HybridLogicalClock.compare(uploadedHLC, existing) == .orderedDescending {
                            syncedDealHLCs[dealID] = uploadedHLC
                        }
                    } else {
                        syncedDealHLCs[dealID] = uploadedHLC
                    }
                } else if let accountID = MileageRecordCodec.accountID(from: savedRecord.recordID) {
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
                } else if let inboxTaskID = RemoteInboxCodec.taskID(from: savedRecord.recordID) {
                    try? await repository.deleteOutboxTask(id: inboxTaskID)
                }
            }
            if !syncedDealHLCs.isEmpty {
                if let stillDirtyDeals = try? await repository.markDealsSynced(syncedHLCByID: syncedDealHLCs) {
                    retryChanges.append(contentsOf: stillDirtyDeals.map {
                        .saveRecord(DealRecordCodec.recordID(for: $0))
                    })
                }
            }
            if !syncedMileageHLCs.isEmpty {
                if let stillDirtyMileage = try? await repository.markMileageAccountsSynced(syncedHLCByID: syncedMileageHLCs) {
                    retryChanges.append(contentsOf: stillDirtyMileage.map {
                        .saveRecord(MileageRecordCodec.recordID(for: $0))
                    })
                }
            }

            // Resolve concurrent `serverRecordChanged` conflicts deterministically via CRDT merge,
            // and persist failure details on durable `outbox_tasks` so iPhone offload errors are visible & retryable.
            var resolvedDeals: [DealItem] = []
            for failed in sent.failedRecordSaves {
                if let inboxTaskID = RemoteInboxCodec.taskID(from: failed.record.recordID) {
                    try? await repository.updateOutboxTaskState(
                        id: inboxTaskID,
                        state: .failed,
                        incrementRetry: true,
                        lastError: failed.error.localizedDescription
                    )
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
                    continue
                }
                guard failed.error.code == .serverRecordChanged,
                      let serverRecord = failed.error.serverRecord,
                      let dealID = DealRecordCodec.dealID(from: serverRecord.recordID),
                      let localDeal = await repository.loadDeal(id: dealID) else {
                    continue
                }
                if let remoteDeal = try? await DealRecordCodec.decode(
                    record: serverRecord,
                    attachmentStore: repository.attachments
                ) {
                    let merged = SyncMergeService.merge(local: localDeal, remote: remoteDeal)
                    _ = try? await repository.upsertLocalDeal(
                        merged,
                        origin: .maintenance,
                        preserveExistingLedger: false
                    )
                    try? await repository.saveCloudKitSystemFields(
                        DealRecordCodec.encodeSystemFields(of: serverRecord),
                        for: dealID
                    )
                    if let manifest = serverRecord["imageManifestJSON"] as? Data {
                        try? await repository.saveSyncedImageManifest(manifest, for: dealID)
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
        guard stateLock.withLock({ _syncEngine === syncEngine }) else { return nil }
        let scope = context.options.scope
        let pending = syncEngine.state.pendingRecordZoneChanges.filter { scope.contains($0) }
        guard !pending.isEmpty else { return nil }

        return await CKSyncEngine.RecordZoneChangeBatch(pendingChanges: pending) { recordID in
            if let inboxTaskID = RemoteInboxCodec.taskID(from: recordID) {
                guard let record = await self.repository.loadOutboxTask(id: inboxTaskID),
                      record.state != .failed else {
                    syncEngine.state.remove(pendingRecordZoneChanges: [.saveRecord(recordID)])
                    return nil
                }
                let task = self.remoteInboxTask(from: record)
                do {
                    let ckRecord = try RemoteInboxCodec.encode(task: task)
                    try? await self.repository.updateOutboxTaskState(id: inboxTaskID, state: .uploading)
                    return ckRecord
                } catch {
                    try? await self.repository.updateOutboxTaskState(
                        id: inboxTaskID,
                        state: .failed,
                        incrementRetry: true,
                        lastError: error.localizedDescription
                    )
                    syncEngine.state.remove(pendingRecordZoneChanges: [.saveRecord(recordID)])
                    return nil
                }
            }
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
            guard let dealID = DealRecordCodec.dealID(from: recordID),
                  let deal = await self.repository.loadDeal(id: dealID) else {
                syncEngine.state.remove(pendingRecordZoneChanges: [.saveRecord(recordID)])
                return nil
            }
            let sysFields = await self.repository.loadCloudKitSystemFields(for: dealID)
            let prevManifest = await self.repository.loadSyncedImageManifest(for: dealID)
            return try? DealRecordCodec.encode(
                deal: deal,
                existingSystemFields: sysFields,
                previousImageManifest: prevManifest
            )
        }
    }

    private func remoteInboxTask(from record: OutboxTaskRecord) -> RemoteInboxTask {
        let intent = SharedInboxTask.Intent(rawValue: record.intent) ?? .importDeal
        let paths = record.attachmentSHAs.map { repository.attachments.fileURL(for: $0).path }
        return RemoteInboxTask(
            id: record.id,
            createdAt: record.createdAt,
            intent: intent,
            targetCampaignID: record.targetCampaignID,
            rawText: record.rawText,
            sourceNote: record.sourceNote,
            imageFilePaths: paths,
            state: .pending
        )
    }

    private static func extractSHA256(from path: String) -> String? {
        let stem = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
        guard stem.count == 64,
              stem.unicodeScalars.allSatisfy({ ($0 >= "0" && $0 <= "9") || ($0 >= "a" && $0 <= "f") }) else {
            return nil
        }
        return stem
    }

    private func updateStatus(_ newStatus: CloudKitSyncStatus) {
        stateLock.withLock {
            _status = newStatus
        }
        onStatusChanged?(newStatus)
    }
}
