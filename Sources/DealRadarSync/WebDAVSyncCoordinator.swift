import CryptoKit
import DealRadarCore
import Foundation

/// Bidirectional incremental NAS / WebDAV sync coordinator with optional local AES-256-GCM E2EE.
/// Syncs Deal aggregates as immutable append-only `DomainEventRecord`s (`events/<event_id>.<ext>`)
/// folded deterministically via `DealEventReducer`, while keeping content-addressed `AttachmentStore`
/// JPEGs deduplicated via `HEAD` checks and syncing airline mileage accounts alongside.
public final class WebDAVSyncCoordinator: SyncBackend, @unchecked Sendable {
    public struct SyncIndex: Codable, Equatable, Sendable {
        public var schemaVersion: Int
        public var updatedAt: Date
        public var events: [String: String]
        public var mileage: [String: String]

        public init(
            schemaVersion: Int = 2,
            updatedAt: Date = Date(),
            events: [String: String] = [:],
            mileage: [String: String] = [:]
        ) {
            self.schemaVersion = schemaVersion
            self.updatedAt = updatedAt
            self.events = events
            self.mileage = mileage
        }
    }

    public let kind: SyncBackendKind = .webDAV
    public let repository: DealRepository
    private let transport: any WebDAVTransport
    private let manageOwnRepositorySubscriber: Bool

    private let stateLock = NSLock()
    private var _config: WebDAVSyncConfig?
    private var _status: SyncStatus = .idle
    private var _isRunning: Bool = false
    private var _isSyncing: Bool = false
    private var _needsFollowUpSync: Bool = false
    private var _subscriberTask: Task<Void, Never>?
    private var _debounceTask: Task<Void, Never>?
    private var _onStatusChanged: (@Sendable (SyncStatus) -> Void)?
    private var _onRemoteDealsApplied: (@Sendable ([DealItem]) -> Void)?
    private var _onRemoteWeChatConfigApplied: (@Sendable (WeChatSyncConfig) -> Void)?

    public var onStatusChanged: (@Sendable (SyncStatus) -> Void)? {
        get { stateLock.withLock { _onStatusChanged } }
        set { stateLock.withLock { _onStatusChanged = newValue } }
    }

    public var onRemoteDealsApplied: (@Sendable ([DealItem]) -> Void)? {
        get { stateLock.withLock { _onRemoteDealsApplied } }
        set { stateLock.withLock { _onRemoteDealsApplied = newValue } }
    }

    public var onRemoteWeChatConfigApplied: (@Sendable (WeChatSyncConfig) -> Void)? {
        get { stateLock.withLock { _onRemoteWeChatConfigApplied } }
        set { stateLock.withLock { _onRemoteWeChatConfigApplied = newValue } }
    }

    public var status: SyncStatus {
        stateLock.withLock { _status }
    }

    public var isActive: Bool {
        stateLock.withLock { _isRunning }
    }

    public init(
        repository: DealRepository,
        transport: any WebDAVTransport = URLSessionWebDAVTransport(),
        manageOwnRepositorySubscriber: Bool = true
    ) {
        self.repository = repository
        self.transport = transport
        self.manageOwnRepositorySubscriber = manageOwnRepositorySubscriber
    }

    deinit {
        stateLock.withLock {
            _subscriberTask?.cancel()
            _debounceTask?.cancel()
        }
    }

    public func handleLocalChange(_ change: RepositoryChange) async {
        switch change {
        case .dealsUpserted(_, let origin),
             .dealsSoftDeleted(_, let origin),
             .progressUpdated(_, _, let origin),
             .mileageAccountsChanged(_, let origin):
            if origin != .remoteSync {
                scheduleDebouncedSync()
            }
        default:
            break
        }
    }

    /// Starts automatic debounced background sync whenever local deals or mileage accounts change.
    public func start(config: WebDAVSyncConfig) {
        let shouldSubscribe = manageOwnRepositorySubscriber
        let stream = shouldSubscribe ? repository.changes() : nil
        stateLock.withLock {
            _config = config
            _isRunning = true
            _subscriberTask?.cancel()
            if let stream {
                _subscriberTask = Task { [weak self] in
                    guard let self else { return }
                    for await change in stream {
                        if Task.isCancelled { break }
                        await self.handleLocalChange(change)
                    }
                }
            } else {
                _subscriberTask = nil
            }
        }
        Task { [weak self] in
            await self?.syncNow()
        }
    }

    public func updateConfig(_ config: WebDAVSyncConfig) {
        stateLock.withLock {
            _config = config
        }
    }

    public func stop() {
        stateLock.withLock {
            _isRunning = false
            _config = nil
            _subscriberTask?.cancel()
            _subscriberTask = nil
            _debounceTask?.cancel()
            _debounceTask = nil
        }
        updateStatus(.idle)
    }

    /// Verifies WebDAV reachability, write permission, and (if configured) E2EE vault passphrase match.
    public func testConnection(config: WebDAVSyncConfig) async throws -> String {
        guard config.normalizedBaseURL != nil else {
            throw WebDAVSyncError.invalidBaseURL(config.baseURL)
        }
        try await ensureRemoteLayout(config: config)
        let cryptoKey = try await resolveOrInitializeCryptoKey(config: config, allowInitializeVault: false)
        let modeNote: String
        if config.isEncrypted {
            if cryptoKey != nil {
                modeNote = "端到端加密口令校验通过"
            } else {
                modeNote = "远端为空，首次同步将自动初始化 AES-256-GCM 加密库"
            }
        } else {
            modeNote = "明文模式（建议配合 HTTPS 或 Tailscale 使用）"
        }
        return "WebDAV 连接成功 · \(modeNote)"
    }

    public func syncNow() async {
        await syncNow(overrideConfig: nil)
    }

    /// Runs one complete bidirectional incremental sync cycle (Pull -> CRDT Merge -> Push -> Index Update).
    public func syncNow(overrideConfig: WebDAVSyncConfig?) async {
        let activeConfig: WebDAVSyncConfig? = stateLock.withLock {
            if _isSyncing {
                _needsFollowUpSync = true
                return nil
            }
            guard let cfg = overrideConfig ?? _config else { return nil }
            _isSyncing = true
            _needsFollowUpSync = false
            return cfg
        }
        guard let config = activeConfig else { return }

        defer {
            let shouldFollowUp: Bool = stateLock.withLock {
                _isSyncing = false
                let pending = _needsFollowUpSync && _isRunning
                _needsFollowUpSync = false
                return pending
            }
            if shouldFollowUp {
                scheduleDebouncedSync(delayNanoseconds: 600_000_000)
            }
        }

        guard config.normalizedBaseURL != nil else {
            updateStatus(.failed(WebDAVSyncError.invalidBaseURL(config.baseURL).localizedDescription))
            return
        }

        updateStatus(.syncing)
        do {
            try await performSync(config: config)
            await SyncMaintenance.runPostSyncMaintenance(repository: repository)
            updateStatus(.succeeded(Date()))
        } catch {
            updateStatus(.failed(error.localizedDescription))
        }
    }

    private func scheduleDebouncedSync(delayNanoseconds: UInt64 = 2_000_000_000) {
        stateLock.withLock {
            guard _isRunning else { return }
            _debounceTask?.cancel()
            _debounceTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: delayNanoseconds)
                guard !Task.isCancelled else { return }
                await self?.syncNow()
            }
        }
    }

    private func performSync(config: WebDAVSyncConfig) async throws {
        try await ensureRemoteLayout(config: config)
        let key = try await resolveOrInitializeCryptoKey(config: config, allowInitializeVault: true)
        let ext = key == nil ? "json" : "enc"
        let indexPath = key == nil ? "index.json" : "index.json.enc"

        let decoder = Self.makeJSONDecoder()
        let encoder = Self.makeJSONEncoder()

        // 1. Fetch remote index (404 means fresh NAS folder)
        var remoteIndex: SyncIndex
        if let rawIndex = try await transport.get(relativePath: indexPath, config: config) {
            let plain = try decodePayload(rawIndex, key: key)
            remoteIndex = try decoder.decode(SyncIndex.self, from: plain)
        } else {
            remoteIndex = SyncIndex()
        }

        // 2. Snapshot local domain event IDs & mileage HLCs
        let localEventsByID = try await repository.loadAllDealDomainEventIDsAndHLCs()
        let localMileage = try await repository.loadMileageAccounts()
        let localMileageHLCByID = Dictionary(uniqueKeysWithValues: localMileage.map { ($0.id.uuidString, $0.hlcTimestamp ?? "") })

        // 3. PULL: download only immutable deal domain events missing locally, hydrate attachments,
        //    and materialize all affected deals in one atomic transaction.
        let missingRemoteEventIDs: [String] = remoteIndex.events
            .filter { idStr, _ in
                guard let id = UUID(uuidString: idStr) else { return false }
                return localEventsByID[id] == nil
            }
            .sorted { lhs, rhs in
                let cmp = HybridLogicalClock.compare(lhs.value, rhs.value)
                if cmp != .orderedSame { return cmp == .orderedAscending }
                return lhs.key < rhs.key
            }
            .map(\.key)

        var pulledEvents: [DomainEventRecord] = []
        var downloadedSHAs = Set<String>()
        for idStr in missingRemoteEventIDs {
            guard let raw = try await transport.get(relativePath: "events/\(idStr).\(ext)", config: config) else {
                continue
            }
            let plain = try decodePayload(raw, key: key)
            let event = try decoder.decode(DomainEventRecord.self, from: plain)
            try await hydrateAttachmentsForIncomingEvent(
                event,
                config: config,
                key: key,
                alreadyCheckedSHAs: &downloadedSHAs
            )
            pulledEvents.append(event)
        }

        let appliedDeals: [DealItem] = pulledEvents.isEmpty
            ? []
            : try await repository.appendAndMaterializeRemoteDomainEvents(pulledEvents)

        var pushBackMileageIDs = Set<UUID>()
        for (idStr, remoteHLC) in remoteIndex.mileage {
            guard UUID(uuidString: idStr) != nil else { continue }
            let localHLC = localMileageHLCByID[idStr]
            let shouldFetch: Bool
            if let localHLC {
                shouldFetch = HybridLogicalClock.compare(remoteHLC, localHLC) == .orderedDescending
            } else {
                shouldFetch = true
            }
            guard shouldFetch else { continue }

            guard let raw = try await transport.get(relativePath: "mileage/\(idStr).\(ext)", config: config) else {
                continue
            }
            let plain = try decodePayload(raw, key: key)
            let remoteAccount = try decoder.decode(MileageAccount.self, from: plain)
            let (merged, needsPushBack) = try await repository.applyRemoteMileageAccount(remoteAccount)
            if needsPushBack {
                pushBackMileageIDs.insert(merged.id)
            }
        }

        await SyncMaintenance.reconcilePulledDeals(
            repository: repository,
            appliedDeals: appliedDeals,
            onRemoteDealsApplied: onRemoteDealsApplied
        )

        // 4. PUSH: upload any local immutable deal domain events absent from `remoteIndex.events`
        let latestLocalEventsByID = try await repository.loadAllDealDomainEventIDsAndHLCs()
        let eventIDsToPush: [UUID] = latestLocalEventsByID.keys.filter { remoteIndex.events[$0.uuidString] == nil }
        let eventsToPush = try await repository.loadDomainEvents(ids: eventIDsToPush)

        var uploadedSHAs = Set<String>()
        var updatedIndex = remoteIndex
        var pushedDealHLCs: [UUID: String] = [:]
        for event in eventsToPush {
            try await uploadAttachmentsIfNeeded(
                shas: event.attachmentSHAs,
                config: config,
                key: key,
                alreadyCheckedSHAs: &uploadedSHAs
            )
            let plain = try encoder.encode(event)
            let wire = try encodePayload(plain, key: key)
            let idStr = event.id.uuidString
            try await transport.put(
                relativePath: "events/\(idStr).\(ext)",
                data: wire,
                contentType: key == nil ? "application/json" : "application/octet-stream",
                config: config
            )
            updatedIndex.events[idStr] = event.hlc
            pushedDealHLCs[event.aggregateID] = Self.maxHLC(pushedDealHLCs[event.aggregateID], event.hlc)
        }

        let dirtyMileageIDs = Set(try await repository.loadDirtyMileageAccountIDs())
        let latestLocalMileage = try await repository.loadMileageAccounts()
        let mileageToPush = latestLocalMileage.filter { acc in
            if dirtyMileageIDs.contains(acc.id) || pushBackMileageIDs.contains(acc.id) {
                return true
            }
            let idStr = acc.id.uuidString
            guard let remoteHLC = remoteIndex.mileage[idStr] else { return true }
            return HybridLogicalClock.compare(acc.hlcTimestamp ?? "", remoteHLC) == .orderedDescending
        }

        var syncedMileageHLCs: [UUID: String] = [:]
        for account in mileageToPush {
            var sanitized = account
            // Never sync device-local auth session status across devices
            sanitized.sessionStatus = .unlinked
            let plain = try encoder.encode(sanitized)
            let wire = try encodePayload(plain, key: key)
            let idStr = account.id.uuidString
            try await transport.put(
                relativePath: "mileage/\(idStr).\(ext)",
                data: wire,
                contentType: key == nil ? "application/json" : "application/octet-stream",
                config: config
            )
            let hlc = account.hlcTimestamp ?? ""
            syncedMileageHLCs[account.id] = hlc
            updatedIndex.mileage[idStr] = Self.maxHLC(updatedIndex.mileage[idStr], hlc)
        }

        // 5. Commit updated index only if we pushed anything (re-read latest remote index for set-union merge)
        if !eventsToPush.isEmpty || !mileageToPush.isEmpty {
            if let freshRaw = try await transport.get(relativePath: indexPath, config: config),
               let freshPlain = try? decodePayload(freshRaw, key: key),
               let freshIndex = try? decoder.decode(SyncIndex.self, from: freshPlain) {
                for (k, v) in freshIndex.events {
                    updatedIndex.events[k] = Self.maxHLC(updatedIndex.events[k], v)
                }
                for (k, v) in freshIndex.mileage {
                    updatedIndex.mileage[k] = Self.maxHLC(updatedIndex.mileage[k], v)
                }
            }
            updatedIndex.updatedAt = Date()
            let indexPlain = try encoder.encode(updatedIndex)
            let indexWire = try encodePayload(indexPlain, key: key)
            try await transport.put(
                relativePath: indexPath,
                data: indexWire,
                contentType: key == nil ? "application/json" : "application/octet-stream",
                config: config
            )
        }

        if !pushedDealHLCs.isEmpty {
            _ = try? await repository.markDealsSynced(syncedHLCByID: pushedDealHLCs)
        }
        if !syncedMileageHLCs.isEmpty {
            _ = try? await repository.markMileageAccountsSynced(syncedHLCByID: syncedMileageHLCs)
        }
    }

    private func ensureRemoteLayout(config: WebDAVSyncConfig) async throws {
        try await transport.ensureDirectory(relativePath: "", config: config)
        try await transport.ensureDirectory(relativePath: "events", config: config)
        try await transport.ensureDirectory(relativePath: "mileage", config: config)
        try await transport.ensureDirectory(relativePath: "attachments", config: config)
    }

    private func resolveOrInitializeCryptoKey(
        config: WebDAVSyncConfig,
        allowInitializeVault: Bool
    ) async throws -> SymmetricKey? {
        let trimmedPassphrase = config.passphrase.trimmingCharacters(in: .whitespacesAndNewlines)
        let remoteVaultData = try await transport.get(relativePath: SyncEnvelopeCrypto.vaultFilename, config: config)

        if let remoteVaultData {
            guard !trimmedPassphrase.isEmpty else {
                throw WebDAVSyncError.remoteEncryptedMissingPassphrase
            }
            let header = try JSONDecoder().decode(SyncEnvelopeCrypto.VaultHeader.self, from: remoteVaultData)
            return try SyncEnvelopeCrypto.unlockVault(header: header, passphrase: trimmedPassphrase)
        }

        if trimmedPassphrase.isEmpty {
            return nil
        }

        // Passphrase is set, but no vault.json yet — guard against mixing encrypted data into a plaintext folder.
        if try await transport.head(relativePath: "index.json", config: config) {
            throw WebDAVSyncError.remotePlaintextConflictWithPassphrase
        }

        guard allowInitializeVault else {
            return nil
        }

        let (header, key) = try SyncEnvelopeCrypto.makeVaultHeader(passphrase: trimmedPassphrase)
        let headerData = try Self.makeJSONEncoder().encode(header)
        try await transport.put(
            relativePath: SyncEnvelopeCrypto.vaultFilename,
            data: headerData,
            contentType: "application/json",
            config: config
        )
        return key
    }

    private func uploadAttachmentsIfNeeded(
        shas: [String],
        config: WebDAVSyncConfig,
        key: SymmetricKey?,
        alreadyCheckedSHAs: inout Set<String>
    ) async throws {
        let attExt = key == nil ? "jpg" : "enc"
        for sha in shas where !alreadyCheckedSHAs.contains(sha) {
            let remotePath = "attachments/\(sha).\(attExt)"
            let existsRemotely = try await transport.head(relativePath: remotePath, config: config)
            if !existsRemotely {
                let localURL = repository.attachments.fileURL(for: sha)
                if let rawImage = try? Data(contentsOf: localURL) {
                    let wire = try encodePayload(rawImage, key: key)
                    try await transport.put(
                        relativePath: remotePath,
                        data: wire,
                        contentType: key == nil ? "image/jpeg" : "application/octet-stream",
                        config: config
                    )
                }
            }
            alreadyCheckedSHAs.insert(sha)
        }
    }

    private func hydrateAttachmentsForIncomingEvent(
        _ event: DomainEventRecord,
        config: WebDAVSyncConfig,
        key: SymmetricKey?,
        alreadyCheckedSHAs: inout Set<String>
    ) async throws {
        guard !event.attachmentSHAs.isEmpty else { return }
        let attExt = key == nil ? "jpg" : "enc"
        for sha in event.attachmentSHAs where !alreadyCheckedSHAs.contains(sha) {
            let localURL = repository.attachments.fileURL(for: sha)
            if !FileManager.default.fileExists(atPath: localURL.path),
               let raw = try await transport.get(relativePath: "attachments/\(sha).\(attExt)", config: config) {
                let plain = try decodePayload(raw, key: key)
                _ = try await repository.attachments.ingestNormalizedData(plain, expectedSHA256: sha)
            }
            alreadyCheckedSHAs.insert(sha)
        }
    }

    private func encodePayload(_ plaintext: Data, key: SymmetricKey?) throws -> Data {
        guard let key else { return plaintext }
        return try SyncEnvelopeCrypto.encrypt(plaintext, using: key)
    }

    private func decodePayload(_ payload: Data, key: SymmetricKey?) throws -> Data {
        guard let key else { return payload }
        return try SyncEnvelopeCrypto.decrypt(payload, using: key)
    }

    private static func maxHLC(_ a: String?, _ b: String) -> String {
        guard let a, !a.isEmpty else { return b }
        return HybridLogicalClock.compare(a, b) == .orderedDescending ? a : b
    }

    private static func extractSHA256(from path: String) -> String? {
        let stem = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
        guard stem.count == 64,
              stem.unicodeScalars.allSatisfy({ ($0 >= "0" && $0 <= "9") || ($0 >= "a" && $0 <= "f") }) else {
            return nil
        }
        return stem
    }

    private static func makeJSONEncoder() -> JSONEncoder {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        enc.outputFormatting = [.sortedKeys]
        return enc
    }

    private static func makeJSONDecoder() -> JSONDecoder {
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return dec
    }

    private func updateStatus(_ newStatus: SyncStatus) {
        stateLock.withLock {
            _status = newStatus
        }
        onStatusChanged?(newStatus)
    }
}
