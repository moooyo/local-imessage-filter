import DealRadarCore
import Foundation

/// Unified cross-platform sync orchestrator owning a single `DealRepository.changes()` subscription
/// and multiplexing local mutations, status updates, and manual sync cycles across CloudKit and WebDAV.
public final class UnifiedSyncCoordinator: @unchecked Sendable {
    public let repository: DealRepository
    public let cloudKit: CloudKitSyncCoordinator
    public let webDAV: WebDAVSyncCoordinator

    private let stateLock = NSLock()
    private var _subscriberTask: Task<Void, Never>?
    private var _onStatusChanged: (@Sendable (SyncBackendKind, SyncStatus) -> Void)?
    private var _onRemoteDealsApplied: (@Sendable (SyncBackendKind, [DealItem]) -> Void)?
    private var _onRemoteWeChatConfigApplied: (@Sendable (WeChatSyncConfig) -> Void)?

    public var onStatusChanged: (@Sendable (SyncBackendKind, SyncStatus) -> Void)? {
        get { stateLock.withLock { _onStatusChanged } }
        set { stateLock.withLock { _onStatusChanged = newValue } }
    }

    public var onRemoteDealsApplied: (@Sendable (SyncBackendKind, [DealItem]) -> Void)? {
        get { stateLock.withLock { _onRemoteDealsApplied } }
        set { stateLock.withLock { _onRemoteDealsApplied = newValue } }
    }

    public var onRemoteWeChatConfigApplied: (@Sendable (WeChatSyncConfig) -> Void)? {
        get { stateLock.withLock { _onRemoteWeChatConfigApplied } }
        set { stateLock.withLock { _onRemoteWeChatConfigApplied = newValue } }
    }

    public var cloudKitStatus: SyncStatus { cloudKit.status }
    public var webDAVStatus: SyncStatus { webDAV.status }

    public func status(for kind: SyncBackendKind) -> SyncStatus {
        switch kind {
        case .cloudKit: cloudKit.status
        case .webDAV: webDAV.status
        }
    }

    public init(
        repository: DealRepository,
        cloudKitContainerIdentifier: String = CloudKitSyncCoordinator.defaultContainerIdentifier,
        webDAVTransport: any WebDAVTransport = URLSessionWebDAVTransport()
    ) {
        self.repository = repository
        self.cloudKit = CloudKitSyncCoordinator(
            repository: repository,
            containerIdentifier: cloudKitContainerIdentifier,
            manageOwnRepositorySubscriber: false
        )
        self.webDAV = WebDAVSyncCoordinator(
            repository: repository,
            transport: webDAVTransport,
            manageOwnRepositorySubscriber: false
        )
        wireBackendCallbacks()
    }

    deinit {
        stateLock.withLock {
            _subscriberTask?.cancel()
            _subscriberTask = nil
        }
    }

    private func wireBackendCallbacks() {
        let backends: [any SyncBackend] = [cloudKit, webDAV]
        for backend in backends {
            let kind = backend.kind
            backend.onStatusChanged = { [weak self] status in
                self?.onStatusChanged?(kind, status)
            }
            backend.onRemoteDealsApplied = { [weak self] deals in
                self?.onRemoteDealsApplied?(kind, deals)
            }
            backend.onRemoteWeChatConfigApplied = { [weak self] config in
                self?.onRemoteWeChatConfigApplied?(config)
            }
        }
    }

    private func ensureSharedSubscriberRunning() {
        let needsStart: Bool = stateLock.withLock {
            guard _subscriberTask == nil else { return false }
            let stream = repository.changes()
            _subscriberTask = Task { [weak self] in
                guard let self else { return }
                for await change in stream {
                    if Task.isCancelled { break }
                    await self.fanOutLocalChange(change)
                }
            }
            return true
        }
        _ = needsStart
    }

    private func stopSharedSubscriberIfNoActiveBackends() {
        guard !cloudKit.isActive && !webDAV.isActive else { return }
        stateLock.withLock {
            _subscriberTask?.cancel()
            _subscriberTask = nil
        }
    }

    private func fanOutLocalChange(_ change: RepositoryChange) async {
        if cloudKit.isActive {
            await cloudKit.handleLocalChange(change)
        }
        if webDAV.isActive {
            await webDAV.handleLocalChange(change)
        }
    }

    // MARK: - CloudKit Lifecycle

    public func startCloudKit() async throws {
        ensureSharedSubscriberRunning()
        do {
            try await cloudKit.start()
        } catch {
            stopSharedSubscriberIfNoActiveBackends()
            throw error
        }
    }

    public func stopCloudKit() {
        cloudKit.stop()
        stopSharedSubscriberIfNoActiveBackends()
    }

    public func syncCloudKitNow() async {
        await cloudKit.syncNow()
    }

    // MARK: - WebDAV Lifecycle

    public func startWebDAV(config: WebDAVSyncConfig) {
        ensureSharedSubscriberRunning()
        webDAV.start(config: config)
    }

    public func updateWebDAVConfig(_ config: WebDAVSyncConfig) {
        webDAV.updateConfig(config)
    }

    public func stopWebDAV() {
        webDAV.stop()
        stopSharedSubscriberIfNoActiveBackends()
    }

    public func testWebDAVConnection(config: WebDAVSyncConfig) async throws -> String {
        try await webDAV.testConnection(config: config)
    }

    public func syncWebDAVNow(overrideConfig: WebDAVSyncConfig? = nil) async {
        await webDAV.syncNow(overrideConfig: overrideConfig)
    }

    // MARK: - Aggregate Operations

    public func syncAllActiveNow() async {
        if webDAV.isActive {
            await webDAV.syncNow()
        }
        if cloudKit.isActive {
            await cloudKit.syncNow()
        }
    }

    public func stopAll() {
        cloudKit.stop()
        webDAV.stop()
        stopSharedSubscriberIfNoActiveBackends()
    }
}
