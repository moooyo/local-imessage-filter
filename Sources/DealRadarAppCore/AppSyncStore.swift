import DealRadarCore
import DealRadarSync
import Foundation
import Observation

/// Cross-platform `@Observable @MainActor` controller managing CloudKit & WebDAV sync status,
/// Keychain credential persistence, connection tests, and lifecycle start/stop across macOS and iOS.
@Observable
@MainActor
public final class AppSyncStore {
    public let coordinator: UnifiedSyncCoordinator
    public var cloudKitStatus: SyncStatus = .idle
    public var webDAVStatus: SyncStatus = .idle

    private var cloudKitStartTask: Task<Void, Never>?
    private let onToast: @MainActor (String, Double) -> Void

    public init(
        coordinator: UnifiedSyncCoordinator,
        onRemoteWeChatConfigApplied: (@Sendable (WeChatSyncConfig) -> Void)? = nil,
        onToast: @escaping @MainActor (String, Double) -> Void = { _, _ in }
    ) {
        self.coordinator = coordinator
        self.onToast = onToast
        self.coordinator.onStatusChanged = { [weak self] kind, newStatus in
            Task { @MainActor [weak self] in
                guard let self else { return }
                switch kind {
                case .cloudKit: self.cloudKitStatus = newStatus
                case .webDAV: self.webDAVStatus = newStatus
                }
            }
        }
        self.coordinator.onRemoteWeChatConfigApplied = onRemoteWeChatConfigApplied
    }

    public func makeWebDAVConfig(
        baseURL: String,
        username: String,
        password: String? = nil,
        passphrase: String? = nil
    ) -> WebDAVSyncConfig {
        WebDAVSyncConfig(
            baseURL: baseURL,
            username: username,
            password: password ?? KeychainService.loadWebDAVPassword(),
            passphrase: passphrase ?? KeychainService.loadWebDAVPassphrase()
        )
    }

    public func saveWebDAVCredentials(password: String, passphrase: String) {
        try? KeychainService.saveWebDAVPassword(password)
        try? KeychainService.saveWebDAVPassphrase(passphrase)
    }

    public func startWebDAVIfConfigured(config: WebDAVSyncConfig) {
        guard config.normalizedBaseURL != nil else {
            webDAVStatus = .unavailable("请先填写有效的 WebDAV 目录地址")
            return
        }
        coordinator.startWebDAV(config: config)
    }

    public func updateWebDAVConfig(_ config: WebDAVSyncConfig, isEnabled: Bool) {
        if isEnabled {
            startWebDAVIfConfigured(config: config)
        } else {
            coordinator.updateWebDAVConfig(config)
        }
    }

    public func stopWebDAV(showToastFeedback: Bool = false) {
        coordinator.stopWebDAV()
        webDAVStatus = .idle
        if showToastFeedback {
            onToast("已关闭 NAS WebDAV 同步", 3.0)
        }
    }

    public func testWebDAVConnection(config: WebDAVSyncConfig) async throws -> String {
        try await coordinator.testWebDAVConnection(config: config)
    }

    public func triggerWebDAVSyncNow(config: WebDAVSyncConfig) async {
        coordinator.updateWebDAVConfig(config)
        await coordinator.syncWebDAVNow(overrideConfig: config)
    }

    public func startCloudKit(
        isStillEnabled: @escaping @MainActor () -> Bool,
        showErrorToast: Bool
    ) {
        cloudKitStartTask?.cancel()
        cloudKitStartTask = Task { [weak self] in
            guard let self else { return }
            do {
                try await self.coordinator.startCloudKit()
                guard !Task.isCancelled, isStillEnabled() else { return }
                await self.coordinator.syncCloudKitNow()
                if showErrorToast && !Task.isCancelled && isStillEnabled() {
                    self.onToast("已开启 iCloud 私有同步", 3.0)
                }
            } catch {
                guard !Task.isCancelled, isStillEnabled() else { return }
                self.cloudKitStatus = .unavailable(error.localizedDescription)
                if showErrorToast {
                    self.onToast(error.localizedDescription, 5.0)
                }
            }
        }
    }

    public func stopCloudKit(showToastFeedback: Bool = false) {
        cloudKitStartTask?.cancel()
        cloudKitStartTask = nil
        coordinator.stopCloudKit()
        cloudKitStatus = .idle
        if showToastFeedback {
            onToast("已关闭 iCloud 私有同步", 3.0)
        }
    }

    public func triggerCloudKitSyncNow() async {
        await coordinator.syncCloudKitNow()
    }

    public func syncAllActiveNow() async {
        await coordinator.syncAllActiveNow()
    }
}
