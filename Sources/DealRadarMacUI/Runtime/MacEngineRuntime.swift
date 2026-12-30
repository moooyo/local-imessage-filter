import DealRadarAI
import DealRadarCore
import DealRadarMacEngine
import Foundation
import Observation
import os
import UserNotifications
#if canImport(AppKit)
import AppKit
import UniformTypeIdentifiers
#endif

/// Persisted user configuration for the local oMLX runtime.
public struct AIRuntimePreferences: Equatable, Sendable {
    public var localBaseURLString: String
    public var localChatModel: String
    public var localDecisionModel: String

    public static let defaultLocal = AIRuntimePreferences(
        localBaseURLString: "http://127.0.0.1:8000/v1",
        localChatModel: "Qwen3.5-4B-8bit",
        localDecisionModel: "d3-flash-oQ4e"
    )

    public init(
        localBaseURLString: String,
        localChatModel: String,
        localDecisionModel: String
    ) {
        self.localBaseURLString = localBaseURLString
        self.localChatModel = localChatModel
        self.localDecisionModel = localDecisionModel
    }

    public var effectiveChatConcurrency: Int { 2 }

    public func resolvedEndpointConfig() -> AIEndpointConfig {
        let localURL = URL(string: localBaseURLString.trimmingCharacters(in: .whitespacesAndNewlines))
            ?? AIEndpointConfig.defaultLocalOMLX.baseURL
        let chatModel = localChatModel.trimmingCharacters(in: .whitespacesAndNewlines)
        let decisionModel = localDecisionModel.trimmingCharacters(in: .whitespacesAndNewlines)
        return AIEndpointConfig(
            baseURL: localURL,
            model: chatModel.isEmpty ? "Qwen3.5-4B-8bit" : chatModel,
            decisionModel: decisionModel.isEmpty ? nil : decisionModel,
            apiKey: nil,
            concurrency: effectiveChatConcurrency
        )
    }
}

/// Persisted user configuration for the optional external `wx-db` WeChat HTTP archive.
public struct WxDBRuntimePreferences: Equatable, Sendable {
    public var enabled: Bool
    public var baseURLString: String
    public var selectedRooms: [WxDBRoomSelection]

    public static let defaultUnconfigured = WxDBRuntimePreferences(
        enabled: false,
        baseURLString: "http://127.0.0.1:8787",
        selectedRooms: []
    )

    public init(enabled: Bool, baseURLString: String, selectedRooms: [WxDBRoomSelection]) {
        self.enabled = enabled
        self.baseURLString = baseURLString
        self.selectedRooms = selectedRooms
    }

    public func resolvedConfig(apiToken: String?) -> WxDBConfig? {
        guard enabled else { return nil }
        let trimmed = baseURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let url = URL(string: trimmed) else { return nil }
        return WxDBConfig(baseURL: url, apiToken: apiToken, selectedRooms: selectedRooms)
    }
}

/// Real manual AI recognition outcome returned to the `+ -> AI 识别` sheet.
public struct ManualAIRecognitionOutcome: Sendable {
    public let sourceId: String
    public let discoveredOfferIds: [String]
    public let mergedOfferIds: [String]
    public let factsApplied: Int
    public let pendingFactsQueued: Int
    public let storedImageHash: String?
    public let queuedOffline: Bool
    public let statusMessage: String
    public let elapsedSeconds: Int?

    public init(
        sourceId: String,
        discoveredOfferIds: [String],
        mergedOfferIds: [String],
        factsApplied: Int,
        pendingFactsQueued: Int,
        storedImageHash: String?,
        queuedOffline: Bool,
        statusMessage: String,
        elapsedSeconds: Int? = nil
    ) {
        self.sourceId = sourceId
        self.discoveredOfferIds = discoveredOfferIds
        self.mergedOfferIds = mergedOfferIds
        self.factsApplied = factsApplied
        self.pendingFactsQueued = pendingFactsQueued
        self.storedImageHash = storedImageHash
        self.queuedOffline = queuedOffline
        self.statusMessage = statusMessage
        self.elapsedSeconds = elapsedSeconds
    }
}

/// Thread-safe in-memory airline credential store used in unit tests when `useSystemKeychain == false`.
private final class InMemoryRuntimeAirlineCredentialStore: AirlineCredentialStore, @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock(initialState: [String: AirlineAuthSessionCredential]())

    func save(_ credential: AirlineAuthSessionCredential, entitlementId: String) throws {
        lock.withLock { $0[entitlementId] = credential }
    }

    func load(entitlementId: String) -> AirlineAuthSessionCredential? {
        lock.withLock { $0[entitlementId] }
    }

    func delete(entitlementId: String) {
        lock.withLock { _ = $0.removeValue(forKey: entitlementId) }
    }
}

/// Thread-safe in-memory airline login account store used in unit tests when `useSystemKeychain == false`.
private final class InMemoryRuntimeAirlineLoginAccountStore: AirlineLoginAccountStore, @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock(initialState: [String: AirlineLoginAccountCredential]())

    func save(_ credential: AirlineLoginAccountCredential, entitlementId: String) throws {
        lock.withLock { $0[entitlementId] = credential }
    }

    func load(entitlementId: String) -> AirlineLoginAccountCredential? {
        lock.withLock { $0[entitlementId] }
    }

    func delete(entitlementId: String) {
        lock.withLock { _ = $0.removeValue(forKey: entitlementId) }
    }
}

/// Production Mac background runtime bridging `MessagesAdapter`, `WxDBAdapter`, `AirlineMileageRefreshService`,
/// `OMLXClient`, `PipelineOrchestrator`, `AttachmentStore`, and `NotificationReconciler`.
@MainActor
@Observable
public final class MacEngineRuntime {
    private enum DefaultsKey {
        static let localBaseURL = "rf.ai.localBaseURL"
        static let localChatModel = "rf.ai.localChatModel"
        static let localDecisionModel = "rf.ai.localDecisionModel"
        static let wxdbEnabled = "rf.wxdb.enabled"
        static let wxdbBaseURL = "rf.wxdb.baseURL"
        static let wxdbSelectedRooms = "rf.wxdb.selectedRooms"
        static let paused = "rf.runtime.paused"
        static let airlineAutoRefreshEnabled = "rf.airline.autoRefreshEnabled"
        static let airlineAutoRefreshIntervalHours = "rf.airline.autoRefreshIntervalHours"
    }

    public static let wxDBAPITokenAccount = "wxdb_api_token"

    public private(set) var messagesPermission: MessagesPermissionStatus = .unavailable("尚未检测")
    public private(set) var wxDBStatus: WxDBAvailability = .unconfigured
    public private(set) var aiHealth: OMLXHealthStatus = .offline(reason: "尚未检测本机 oMLX")
    public private(set) var localDecisionHealth: OMLXHealthStatus = .offline(reason: "尚未检测本机决策模型")
    public private(set) var notificationAuthStatus: UNAuthorizationStatus = .notDetermined
    public private(set) var lastReconcileSummary: NotificationReconcileSummary?
    public private(set) var isScanningMessages: Bool = false
    public private(set) var isSyncingWxDB: Bool = false
    public private(set) var isLoadingWxDBRooms: Bool = false
    public private(set) var availableWxDBRooms: [WxDBRoomSummary] = []
    public private(set) var isProcessingQueue: Bool = false
    public private(set) var refreshingAirlineEntitlementIDs: Set<String> = []
    public private(set) var isRefreshingAllAirlines: Bool = false
    public private(set) var savedAirlineCredentialEntitlementIDs: Set<String> = []
    public private(set) var savedAirlineLoginAccountEntitlementIDs: Set<String> = []
    public private(set) var lastRuntimeNote: String = "本机运行就绪"
    public private(set) var hasStoredWxDBToken: Bool = false
    public var aiPreferences: AIRuntimePreferences
    public var wxDBPreferences: WxDBRuntimePreferences
    public var airlineAutoRefreshEnabled: Bool
    public var airlineAutoRefreshIntervalHours: Int
    public var isPaused: Bool {
        didSet {
            defaults.set(isPaused, forKey: DefaultsKey.paused)
            if isPaused {
                messagesAdapter.stopMonitoring()
                wxDBPollTask?.cancel()
                wxDBPollTask = nil
                airlinePollTask?.cancel()
                airlinePollTask = nil
                airlineKeepAliveTask?.cancel()
                airlineKeepAliveTask = nil
                maintenanceTask?.cancel()
                maintenanceTask = nil
            } else if isStarted {
                startMessagesMonitoringIfAuthorized()
                startWxDBPollingIfEnabled()
                startAirlinePollingIfEnabled()
                startMaintenanceLoopIfRunning()
            }
        }
    }

    @ObservationIgnored public let attachmentStore: AttachmentStore
    @ObservationIgnored public let airlineCredentialStore: any AirlineCredentialStore
    @ObservationIgnored public let airlineLoginAccountStore: any AirlineLoginAccountStore
    @ObservationIgnored private let silentReauthExecutor: @MainActor (String, String, AirlineLoginAccountCredential, any AirlineCredentialStore) async -> AirlineSilentReauthOutcome
    @ObservationIgnored private let offerRepo: OfferRepository
    @ObservationIgnored private let walletRepo: WalletRepository
    @ObservationIgnored private let sourceRepo: SourceRepository
    @ObservationIgnored private let messagesAdapter: MessagesAdapter
    @ObservationIgnored private let wxDBAdapter: WxDBAdapter
    @ObservationIgnored private let airlineRefreshService: AirlineMileageRefreshService
    @ObservationIgnored private let omlxClient: OMLXClient?
    /// Exposes the local oMLX transport for on-demand tasks (e.g. Travel Benefits rule parsing) only when ready.
    public var activeAITransport: (any AIInferenceTransport)? {
        guard aiHealth.isReady else { return nil }
        return omlxClient
    }
    @ObservationIgnored private let localDecisionAvailable = OSAllocatedUnfairLock(initialState: false)
    @ObservationIgnored private let orchestrator: PipelineOrchestrator
    @ObservationIgnored private let reconciler: NotificationReconciler
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let useSystemKeychain: Bool
    @ObservationIgnored private var isStarted: Bool = false
    @ObservationIgnored private var hasLoadedKeychainToken: Bool = false
    @ObservationIgnored private var cachedWxDBToken: String?
    @ObservationIgnored private var wxDBPollTask: Task<Void, Never>?
    @ObservationIgnored private var airlinePollTask: Task<Void, Never>?
    @ObservationIgnored private var airlineKeepAliveTask: Task<Void, Never>?
    @ObservationIgnored private var maintenanceTask: Task<Void, Never>?
    @ObservationIgnored private var wxDBPollInFlight: Bool = false
    @ObservationIgnored private var messagesPollInFlight: Bool = false
    @ObservationIgnored private var wxDBConsecutiveFailures: Int = 0
    @ObservationIgnored private var queueKnownEmpty: Bool = false
    @ObservationIgnored private var needsAnotherQueuePass: Bool = false
    @ObservationIgnored private var offlineAIProbeFailures: Int = 0
    @ObservationIgnored private var nextOfflineAIProbeAt: Date?
    @ObservationIgnored private var activeManualSourceIDs: Set<String> = []
    @ObservationIgnored private var airlineSilentAutoLoginDisabledIDs: Set<String> = []
    @ObservationIgnored private var airlineNextAutoRetryAt: [String: Date] = [:]
    @ObservationIgnored private var airlineConsecutiveAutoFailures: [String: Int] = [:]
    @ObservationIgnored private var airlineCredentialEpoch: [String: UInt64] = [:]
    @ObservationIgnored private var lastTrashPurgeDay: CivilDate?
    @ObservationIgnored private var wakeNetworkGraceUntil: Date?
    @ObservationIgnored private var lastNotificationReconcileAt: Date?
    @ObservationIgnored private var onDataChanged: (@MainActor () -> Void)?
    @ObservationIgnored private var onStatsChanged: (@MainActor () -> Void)?

    public init(
        container: DatabaseContainer,
        attachmentStore: AttachmentStore,
        transport: (any AIInferenceTransport)? = nil,
        decisionTransport: (any AIDecisionTransport)? = nil,
        wxDBTransport: any WxDBHTTPTransport = URLSessionWxDBTransport(),
        airlineClient: any AirlineMileageDirectClient = LiveAirlineMileageDirectClient(),
        airlineCredentialStore: (any AirlineCredentialStore)? = nil,
        airlineLoginAccountStore: (any AirlineLoginAccountStore)? = nil,
        silentReauthExecutor: (@MainActor (String, String, AirlineLoginAccountCredential, any AirlineCredentialStore) async -> AirlineSilentReauthOutcome)? = nil,
        notificationClient: any NotificationCenterClient = LiveNotificationCenterClient(),
        chatDBURL: URL = MessagesAdapter.defaultChatDBURL,
        defaults: UserDefaults = .standard,
        useSystemKeychain: Bool = true,
        deferKeychainLoad: Bool = false
    ) {
        self.attachmentStore = attachmentStore
        self.offerRepo = OfferRepository(container: container)
        self.walletRepo = WalletRepository(container: container)
        self.sourceRepo = SourceRepository(container: container)
        self.defaults = defaults
        self.useSystemKeychain = useSystemKeychain
        let resolvedAirlineStore: any AirlineCredentialStore = airlineCredentialStore
            ?? (useSystemKeychain ? SystemAirlineKeychainStore() : InMemoryRuntimeAirlineCredentialStore())
        self.airlineCredentialStore = resolvedAirlineStore
        self.airlineLoginAccountStore = airlineLoginAccountStore
            ?? (useSystemKeychain ? SystemAirlineLoginAccountKeychainStore() : InMemoryRuntimeAirlineLoginAccountStore())
        self.silentReauthExecutor = silentReauthExecutor ?? { issuerName, entitlementId, accountCred, credStore in
            await AirlineSilentReauthRunner.attemptSilentLogin(
                issuerName: issuerName,
                entitlementId: entitlementId,
                accountCredential: accountCred,
                credentialStore: credStore
            )
        }
        self.airlineRefreshService = AirlineMileageRefreshService(
            walletRepository: walletRepo,
            client: airlineClient,
            credentialStore: resolvedAirlineStore
        )
        self.airlineAutoRefreshEnabled = defaults.object(forKey: DefaultsKey.airlineAutoRefreshEnabled) as? Bool ?? true
        let storedInterval = defaults.integer(forKey: DefaultsKey.airlineAutoRefreshIntervalHours)
        self.airlineAutoRefreshIntervalHours = storedInterval > 0 ? max(1, min(48, storedInterval)) : 12
        self.messagesAdapter = MessagesAdapter(
            chatDBURL: chatDBURL,
            sourceRepository: sourceRepo,
            attachmentStore: attachmentStore
        )

        let decodedRooms: [WxDBRoomSelection] = {
            guard let data = defaults.data(forKey: DefaultsKey.wxdbSelectedRooms),
                  let rooms = try? JSONDecoder().decode([WxDBRoomSelection].self, from: data) else {
                return []
            }
            return rooms
        }()
        let loadedWxDBPrefs = WxDBRuntimePreferences(
            enabled: defaults.bool(forKey: DefaultsKey.wxdbEnabled),
            baseURLString: defaults.string(forKey: DefaultsKey.wxdbBaseURL) ?? WxDBRuntimePreferences.defaultUnconfigured.baseURLString,
            selectedRooms: decodedRooms
        )
        self.wxDBPreferences = loadedWxDBPrefs
        let storedWxDBToken: String?
        if useSystemKeychain && !deferKeychainLoad {
            storedWxDBToken = KeychainSecretStore.load(account: Self.wxDBAPITokenAccount)
            self.cachedWxDBToken = storedWxDBToken
            self.hasLoadedKeychainToken = true
        } else {
            storedWxDBToken = nil
            self.hasLoadedKeychainToken = !useSystemKeychain
        }
        self.hasStoredWxDBToken = (storedWxDBToken?.isEmpty == false)

        self.wxDBAdapter = WxDBAdapter(
            config: loadedWxDBPrefs.resolvedConfig(apiToken: storedWxDBToken),
            sourceRepository: sourceRepo,
            attachmentStore: attachmentStore,
            transport: wxDBTransport
        )
        self.reconciler = NotificationReconciler(walletRepository: walletRepo, client: notificationClient)

        let loadedPrefs = AIRuntimePreferences(
            localBaseURLString: defaults.string(forKey: DefaultsKey.localBaseURL) ?? AIRuntimePreferences.defaultLocal.localBaseURLString,
            localChatModel: defaults.string(forKey: DefaultsKey.localChatModel) ?? AIRuntimePreferences.defaultLocal.localChatModel,
            localDecisionModel: defaults.string(forKey: DefaultsKey.localDecisionModel) ?? AIRuntimePreferences.defaultLocal.localDecisionModel
        )
        self.aiPreferences = loadedPrefs
        self.isPaused = defaults.bool(forKey: DefaultsKey.paused)

        let chatQueue = InferenceQueue(maxConcurrency: loadedPrefs.effectiveChatConcurrency)
        let decisionQueue = InferenceQueue(maxConcurrency: 2)

        if let transport {
            self.omlxClient = nil
            self.localDecisionAvailable.withLock { $0 = (decisionTransport != nil) }
            self.orchestrator = PipelineOrchestrator(
                offerRepository: offerRepo,
                sourceRepository: sourceRepo,
                walletRepository: walletRepo,
                attachmentStore: attachmentStore,
                transport: transport,
                decisionTransport: decisionTransport,
                queue: chatQueue,
                decisionQueue: decisionQueue
            )
        } else {
            let client = OMLXClient(config: loadedPrefs.resolvedEndpointConfig())
            self.omlxClient = client
            self.orchestrator = PipelineOrchestrator(
                offerRepository: offerRepo,
                sourceRepository: sourceRepo,
                walletRepository: walletRepo,
                attachmentStore: attachmentStore,
                transport: client,
                decisionTransportProvider: {
                    client.config.decisionModel != nil ? client : nil
                },
                queue: chatQueue,
                decisionQueue: decisionQueue
            )
        }
    }

    public func attachDataChangeHandler(_ handler: @escaping @MainActor () -> Void) {
        self.onDataChanged = handler
    }

    public func attachStatsChangeHandler(_ handler: @escaping @MainActor () -> Void) {
        self.onStatsChanged = handler
    }

    /// Returns the local oMLX decision transport (`d3-flash-oQ4e`) when configured and currently reachable.
    public func activeLocalDecisionTransport() async -> (any AIDecisionTransport)? {
        guard let client = omlxClient, client.config.decisionModel != nil else {
            return nil
        }
        let health = await client.probeHealth()
        if aiHealth != health { aiHealth = health }
        guard health.isReady else { return nil }
        return client
    }

    // MARK: - Lifecycle & Health Probes

    public func start() async {
        guard !isStarted else { return }
        isStarted = true
        queueKnownEmpty = false

        // Check local Messages permission & load deferred Keychain secret concurrently off @MainActor
        // (skipping Keychain IPC completely at cold launch when wx-db is disabled).
        let adapter = self.messagesAdapter
        let needsKeychain = self.useSystemKeychain && !self.hasLoadedKeychainToken && self.wxDBPreferences.enabled
        let tokenAccount = Self.wxDBAPITokenAccount
        async let permTask = Task.detached(priority: .userInitiated) { adapter.checkPermission() }.value
        async let tokenTask: String? = needsKeychain
            ? Task.detached(priority: .userInitiated) {
                KeychainSecretStore.load(account: tokenAccount)
            }.value
            : nil

        let (initialPerm, loadedToken) = await (permTask, tokenTask)
        if needsKeychain {
            hasLoadedKeychainToken = true
            cachedWxDBToken = loadedToken
            let hasToken = (loadedToken?.isEmpty == false)
            if hasStoredWxDBToken != hasToken { hasStoredWxDBToken = hasToken }
            wxDBAdapter.config = wxDBPreferences.resolvedConfig(apiToken: loadedToken)
        }
        if messagesPermission != initialPerm {
            messagesPermission = initialPerm
        }
        if !isPaused {
            startMessagesMonitoringIfAuthorized()
            startWxDBPollingIfEnabled()
            startAirlinePollingIfEnabled()
            startMaintenanceLoopIfRunning()
        }

        await refreshDiagnostics(skipMessagesPermissionCheck: true)
        await reloadSavedAirlineCredentialIndex()
        await purgeExpiredTrashIfDue()
        let startedAt = Date()
        if !isPaused {
            // Deterministic zero-AI rescan of stored bank notices for active current-period spend tasks (`4A`).
            let sRepo = self.sourceRepo
            let wRepo = self.walletRepo
            let rescannedSpend = await Task.detached(priority: .utility) {
                (try? CardSpendProgressNoticeParser.rescanStoredBankNotices(
                    sourceRepository: sRepo,
                    walletRepository: wRepo
                )) ?? []
            }.value
            if !rescannedSpend.isEmpty {
                let txCount = rescannedSpend.reduce(0) { $0 + $1.appliedSnapshots.count }
                lastRuntimeNote = "已从当月消费推送自动补充 \(txCount) 笔刷卡进度"
                onDataChanged?()
                await reconcileNotifications()
            }
            await pollMessagesAndProcessPending()
            if wxDBStatus.isAvailable && !wxDBPreferences.selectedRooms.isEmpty {
                await pollWxDBAndProcessPending()
            }
            if airlineAutoRefreshEnabled && !savedAirlineCredentialEntitlementIDs.isEmpty {
                Task { @MainActor [weak self] in
                    _ = await self?.refreshDueAirlineAccounts(forceAll: false)
                }
            }
        }
        // Avoid a duplicate full-DB notification reconcile if startup queue processing just ran one.
        if lastNotificationReconcileAt == nil || lastNotificationReconcileAt! < startedAt {
            await reconcileNotifications()
        }
    }

    public func stop() {
        isStarted = false
        messagesAdapter.stopMonitoring()
        wxDBPollTask?.cancel()
        wxDBPollTask = nil
        airlinePollTask?.cancel()
        airlinePollTask = nil
        airlineKeepAliveTask?.cancel()
        airlineKeepAliveTask = nil
        maintenanceTask?.cancel()
        maintenanceTask = nil
    }

    private func startMaintenanceLoopIfRunning() {
        maintenanceTask?.cancel()
        maintenanceTask = nil
        guard isStarted, !isPaused else { return }
        maintenanceTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(120))
                guard !Task.isCancelled, let self, self.isStarted, !self.isPaused else { continue }
                await self.purgeExpiredTrashIfDue()
                if self.messagesPermission == .authorized {
                    let sRepo = self.sourceRepo
                    let adapter = self.messagesAdapter
                    let materialized = await Task.detached(priority: .utility) {
                        guard (try? sRepo.hasPendingAttachmentRetries()) == true else { return 0 }
                        return (try? adapter.retryPendingAttachments(ignoreCooldown: false)) ?? 0
                    }.value
                    if materialized > 0 {
                        self.markPendingQueueDirty()
                        self.onDataChanged?()
                    }
                }
                if !self.queueKnownEmpty {
                    await self.processPendingQueue()
                }
            }
        }
    }

    /// Defers background network polling briefly after macOS wakes from sleep so Wi-Fi/DHCP can settle
    /// instead of tripping immediate failure backoffs.
    public func notifySystemDidWake(graceSeconds: TimeInterval = 12) {
        let deadline = Date().addingTimeInterval(max(0, graceSeconds))
        if let existing = wakeNetworkGraceUntil, existing > deadline { return }
        wakeNetworkGraceUntil = deadline
    }

    private func waitForWakeNetworkGraceIfNeeded() async {
        guard let deadline = wakeNetworkGraceUntil else { return }
        let remaining = deadline.timeIntervalSinceNow
        if remaining > 0 {
            try? await Task.sleep(for: .seconds(remaining))
        }
        if let current = wakeNetworkGraceUntil, current <= Date() {
            wakeNetworkGraceUntil = nil
        }
    }

    /// Automatically hard-deletes 30-day expired trash items at most once per business day.
    @discardableResult
    public func purgeExpiredTrashIfDue(now: Date = Date(), retentionDays: Int = 30) async -> Int {
        let today = ISO8601Timestamp.civilDate(from: now)
        if lastTrashPurgeDay == today { return 0 }
        let cutoff = now.addingTimeInterval(-TimeInterval(max(1, retentionDays)) * 86_400)
        let repo = self.offerRepo
        let attachStore = self.attachmentStore
        let nowISO = ISO8601Timestamp.string(from: now)
        let purged = await Task.detached(priority: .utility) {
            (try? repo.purgeExpiredTrash(olderThan: cutoff, now: nowISO, attachmentStore: attachStore)) ?? 0
        }.value
        lastTrashPurgeDay = today
        if purged > 0 {
            onDataChanged?()
            await reconcileNotifications(now: now)
        }
        return purged
    }

    public func refreshDiagnostics(skipMessagesPermissionCheck: Bool = false) async {
        let adapter = self.messagesAdapter
        let wxAdapter = self.wxDBAdapter
        let client = self.omlxClient
        let prefs = self.aiPreferences
        let decisionLock = self.localDecisionAvailable

        async let permTask: MessagesPermissionStatus? = skipMessagesPermissionCheck
            ? nil
            : Task.detached(priority: .userInitiated) { adapter.checkPermission() }.value
        async let wxTask: WxDBAvailability = wxAdapter.probeStatus()
        async let aiTask: (chat: OMLXHealthStatus, decision: OMLXHealthStatus, decisionReady: Bool) = {
            if let client {
                let chatHealth = await client.probeHealth()
                let decHealth: OMLXHealthStatus
                if let decModel = client.config.decisionModel, !decModel.isEmpty {
                    // Derive decision model readiness from the same `/v1/models` response when chat probe succeeded,
                    // avoiding a duplicate sequential HTTP request to the same local oMLX endpoint.
                    switch chatHealth {
                    case .ready(let loaded):
                        if loaded.isEmpty || loaded.contains(decModel) {
                            decHealth = .ready(loadedModels: loaded)
                        } else {
                            decHealth = .modelMissing(expected: decModel, loadedModels: loaded)
                        }
                    case .modelMissing(let missing, let loaded) where missing != decModel:
                        if loaded.contains(decModel) {
                            decHealth = .ready(loadedModels: loaded)
                        } else {
                            decHealth = .modelMissing(expected: decModel, loadedModels: loaded)
                        }
                    case .modelMissing:
                        decHealth = chatHealth
                    case .offline:
                        decHealth = chatHealth
                    }
                } else {
                    decHealth = .offline(reason: "decision_model_unconfigured")
                }
                return (chatHealth, decHealth, decHealth.isReady)
            } else {
                let injectedReady = decisionLock.withLock { $0 }
                let decHealth: OMLXHealthStatus = injectedReady
                    ? .ready(loadedModels: [prefs.localDecisionModel])
                    : .offline(reason: "decision_transport_not_injected")
                return (.ready(loadedModels: [prefs.localChatModel]), decHealth, injectedReady)
            }
        }()

        let (perm, wx, ai) = await (permTask, wxTask, aiTask)
        if let perm, messagesPermission != perm {
            messagesPermission = perm
            if perm == .authorized && isStarted && !isPaused {
                startMessagesMonitoringIfAuthorized()
            }
        }
        if wxDBStatus != wx { wxDBStatus = wx }
        if aiHealth != ai.chat { aiHealth = ai.chat }
        if localDecisionHealth != ai.decision { localDecisionHealth = ai.decision }
        localDecisionAvailable.withLock { $0 = ai.decisionReady }
        await refreshNotificationAuthorizationStatus()
    }

    public func refreshNotificationAuthorizationStatus() async {
        guard Bundle.main.bundleURL.pathExtension == "app" else {
            if notificationAuthStatus != .notDetermined {
                notificationAuthStatus = .notDetermined
            }
            return
        }
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        if notificationAuthStatus != settings.authorizationStatus {
            notificationAuthStatus = settings.authorizationStatus
        }
    }

    public func requestNotificationAuthorization() async -> Bool {
        do {
            let granted = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
            await refreshNotificationAuthorizationStatus()
            if granted {
                await reconcileNotifications()
            }
            return granted
        } catch {
            lastRuntimeNote = "通知权限申请失败：\(error.localizedDescription)"
            return false
        }
    }

    private static func deriveDecisionHealth(
        from chatHealth: OMLXHealthStatus,
        decisionModel: String?
    ) -> OMLXHealthStatus {
        guard let decModel = decisionModel, !decModel.isEmpty else {
            return .offline(reason: "decision_model_unconfigured")
        }
        switch chatHealth {
        case .ready(let loaded):
            return (loaded.isEmpty || loaded.contains(decModel))
                ? .ready(loadedModels: loaded)
                : .modelMissing(expected: decModel, loadedModels: loaded)
        case .modelMissing(let missing, let loaded) where missing != decModel:
            return loaded.contains(decModel)
                ? .ready(loadedModels: loaded)
                : .modelMissing(expected: decModel, loadedModels: loaded)
        case .modelMissing, .offline:
            return chatHealth
        }
    }

    public func saveAIPreferences(_ next: AIRuntimePreferences) async {
        aiPreferences = next
        defaults.set(next.localBaseURLString, forKey: DefaultsKey.localBaseURL)
        defaults.set(next.localChatModel, forKey: DefaultsKey.localChatModel)
        defaults.set(next.localDecisionModel, forKey: DefaultsKey.localDecisionModel)

        if let omlxClient {
            omlxClient.config = next.resolvedEndpointConfig()
            // Single `/v1/models` probe derives both chat and decision model readiness.
            let chatHealth = await omlxClient.probeHealth()
            aiHealth = chatHealth
            let decHealth = Self.deriveDecisionHealth(from: chatHealth, decisionModel: omlxClient.config.decisionModel)
            localDecisionHealth = decHealth
            localDecisionAvailable.withLock { $0 = decHealth.isReady }
        }
        await orchestrator.setChatConcurrency(next.effectiveChatConcurrency)
        lastRuntimeNote = "已应用本机 oMLX 配置"
        if aiHealth.isReady {
            offlineAIProbeFailures = 0
            nextOfflineAIProbeAt = nil
            if !isPaused {
                Task { @MainActor [weak self] in
                    await self?.processPendingQueue()
                }
            }
        }
    }

    // MARK: - wx-db Configuration, Room Selection & Sync

    public func saveWxDBPreferences(_ next: WxDBRuntimePreferences, newAPIToken: String? = nil) async {
        let connectionChanged = wxDBPreferences.enabled != next.enabled
            || wxDBPreferences.baseURLString != next.baseURLString
            || newAPIToken != nil
        wxDBPreferences = next
        defaults.set(next.enabled, forKey: DefaultsKey.wxdbEnabled)
        defaults.set(next.baseURLString, forKey: DefaultsKey.wxdbBaseURL)
        if let encoded = try? JSONEncoder().encode(next.selectedRooms) {
            defaults.set(encoded, forKey: DefaultsKey.wxdbSelectedRooms)
        }

        let tokenAccount = Self.wxDBAPITokenAccount
        let token: String?
        if let newAPIToken {
            cachedWxDBToken = newAPIToken
            hasLoadedKeychainToken = true
            if useSystemKeychain {
                await Task.detached(priority: .userInitiated) {
                    KeychainSecretStore.save(newAPIToken, account: tokenAccount)
                }.value
            }
            token = newAPIToken
        } else if useSystemKeychain && !hasLoadedKeychainToken && next.enabled {
            let loaded = await Task.detached(priority: .userInitiated) {
                KeychainSecretStore.load(account: tokenAccount)
            }.value
            cachedWxDBToken = loaded
            hasLoadedKeychainToken = true
            token = loaded
        } else {
            token = cachedWxDBToken
        }
        hasStoredWxDBToken = (token?.isEmpty == false)

        wxDBAdapter.config = next.resolvedConfig(apiToken: token)
        if connectionChanged || !wxDBStatus.isAvailable {
            wxDBStatus = await wxDBAdapter.probeStatus()
        }
        if wxDBStatus.isAvailable || connectionChanged {
            wxDBConsecutiveFailures = 0
        }

        if isStarted && !isPaused {
            startWxDBPollingIfEnabled()
        }
        switch wxDBStatus {
        case .available(_, let messages, let articles):
            lastRuntimeNote = "wx-db 已连接（\(messages) 条消息 · \(articles) 篇文章）"
        case .unauthorized:
            lastRuntimeNote = "wx-db Token 无效，请检查 WX_DB_API_TOKEN"
        case .unconfigured:
            lastRuntimeNote = "wx-db 微信数据源已关闭"
        case .unavailable(let reason):
            lastRuntimeNote = "wx-db 未连接：\(reason)"
        }
    }

    public func clearWxDBToken() async {
        cachedWxDBToken = nil
        hasLoadedKeychainToken = true
        if useSystemKeychain {
            let tokenAccount = Self.wxDBAPITokenAccount
            await Task.detached(priority: .userInitiated) {
                KeychainSecretStore.delete(account: tokenAccount)
            }.value
        }
        hasStoredWxDBToken = false
        await saveWxDBPreferences(wxDBPreferences, newAPIToken: nil)
    }

    public func loadWxDBRooms(query: String? = nil) async {
        guard !isLoadingWxDBRooms else { return }
        isLoadingWxDBRooms = true
        defer { isLoadingWxDBRooms = false }
        do {
            let rooms = try await wxDBAdapter.listSelectableRooms(query: query)
            availableWxDBRooms = rooms
            lastRuntimeNote = "已加载 \(rooms.count) 个微信群聊与公众号"
        } catch {
            lastRuntimeNote = "加载 wx-db 会话列表失败：\(error.localizedDescription)"
        }
    }

    public func clearCachedWxDBRooms() {
        if !availableWxDBRooms.isEmpty {
            availableWxDBRooms = []
        }
    }

    public func resolveWxDBContextURL(for source: SourceRecord) async -> URL? {
        await wxDBAdapter.resolveContextWebURL(for: source)
    }

    private func startWxDBPollingIfEnabled() {
        wxDBPollTask?.cancel()
        wxDBPollTask = nil
        guard wxDBPreferences.enabled, !isPaused, !wxDBPreferences.selectedRooms.isEmpty else { return }
        wxDBPollTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                let backoffSteps: [Int] = [60, 120, 300, 600]
                let failureIndex = min(self?.wxDBConsecutiveFailures ?? 0, backoffSteps.count - 1)
                let delaySeconds = backoffSteps[max(0, failureIndex)]
                try? await Task.sleep(for: .seconds(delaySeconds))
                await self?.waitForWakeNetworkGraceIfNeeded()
                guard !Task.isCancelled,
                      let self,
                      !self.isPaused,
                      self.wxDBPreferences.enabled,
                      !self.wxDBPreferences.selectedRooms.isEmpty else { continue }
                await self.pollWxDBAndProcessPending(userInitiated: false)
            }
        }
    }

    public func pollWxDBAndProcessPending(userInitiated: Bool = false) async {
        guard !wxDBPollInFlight, wxDBPreferences.enabled else { return }
        guard !wxDBPreferences.selectedRooms.isEmpty else {
            if userInitiated {
                lastRuntimeNote = "尚未在设置中选择要采集的微信群聊或公众号"
            }
            return
        }
        wxDBPollInFlight = true
        if userInitiated { isSyncingWxDB = true }
        defer {
            wxDBPollInFlight = false
            if userInitiated { isSyncingWxDB = false }
        }
        var capturedCount = 0
        do {
            let report = try await wxDBAdapter.pollLiveDetailed(limit: 100)
            let page = report.page
            capturedCount = page.capturedSources.count
            let syncedSpend: [WalletRepository.AutoSpendCommitItem]
            if !page.capturedSources.isEmpty {
                let captured = page.capturedSources
                let wRepo = self.walletRepo
                syncedSpend = await Task.detached(priority: .utility) {
                    (try? CardSpendProgressNoticeParser.syncParticipations(
                        from: captured,
                        walletRepository: wRepo
                    )) ?? []
                }.value
            } else {
                syncedSpend = []
            }
            if report.roomErrors.contains(where: \.isUnauthorized) {
                wxDBConsecutiveFailures = min(wxDBConsecutiveFailures + 1, 10)
                if wxDBStatus != .unauthorized { wxDBStatus = .unauthorized }
            } else {
                wxDBConsecutiveFailures = 0
                // Avoid issuing a redundant GET /api/status on every silent 60s idle poll;
                // only probe status on explicit user sync or when recovering from a non-available state.
                if userInitiated || !wxDBStatus.isAvailable {
                    let probed = await wxDBAdapter.probeStatus()
                    if wxDBStatus != probed { wxDBStatus = probed }
                }
            }
            let partialErrorSuffix: String = report.hasErrors
                ? "（另有 \(report.roomErrors.count) 个会话请求失败，已保留成功结果）"
                : ""
            if capturedCount > 0 {
                queueKnownEmpty = false
                if !syncedSpend.isEmpty {
                    let txCount = syncedSpend.reduce(0) { $0 + $1.appliedSnapshots.count }
                    lastRuntimeNote = "wx-db 已捕获 \(capturedCount) 条微信来源，并自动记录 \(txCount) 笔刷卡进度\(partialErrorSuffix)"
                    await reconcileNotifications()
                } else {
                    lastRuntimeNote = "wx-db 已捕获 \(capturedCount) 条微信来源\(partialErrorSuffix)"
                }
                onDataChanged?()
            } else if report.hasErrors {
                if userInitiated {
                    lastRuntimeNote = "wx-db 部分会话同步失败：\(report.roomErrors.first?.errorDescription ?? "未知错误")"
                }
            } else if userInitiated {
                lastRuntimeNote = "wx-db 已同步，暂无新微信消息"
            }
        } catch {
            wxDBConsecutiveFailures = min(wxDBConsecutiveFailures + 1, 10)
            let nextStatus: WxDBAvailability = (error as? WxDBClientError) == .unauthorized
                ? .unauthorized
                : .unavailable(reason: error.localizedDescription)
            if wxDBStatus != nextStatus { wxDBStatus = nextStatus }
            if userInitiated || wxDBConsecutiveFailures == 1 {
                lastRuntimeNote = "wx-db 同步失败：\(error.localizedDescription)"
            }
        }
        if capturedCount > 0 || !queueKnownEmpty || userInitiated {
            await processPendingQueue()
        }
    }

    // MARK: - Live Messages Monitoring

    private func startMessagesMonitoringIfAuthorized() {
        guard messagesPermission == .authorized else { return }
        messagesAdapter.startMonitoring { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, !self.isPaused else { return }
                await self.pollMessagesAndProcessPending(userInitiated: false)
            }
        }
    }

    public func pollMessagesAndProcessPending(userInitiated: Bool = false) async {
        guard !messagesPollInFlight else { return }
        messagesPollInFlight = true
        defer { messagesPollInFlight = false }
        let adapter = self.messagesAdapter
        // Avoid opening chat.db twice on every idle poll once authorized; only re-probe when unauthorized or on error.
        if messagesPermission != .authorized {
            let perm = await Task.detached(priority: .utility) { adapter.checkPermission() }.value
            if messagesPermission != perm {
                messagesPermission = perm
                if perm == .authorized && isStarted && !isPaused {
                    startMessagesMonitoringIfAuthorized()
                }
            }
        }
        var capturedCount = 0
        if messagesPermission == .authorized {
            if userInitiated { isScanningMessages = true }
            defer { if userInitiated { isScanningMessages = false } }
            do {
                let wRepo = self.walletRepo
                let (page, syncedBilling, syncedSpend) = try await Task.detached(priority: .utility) {
                    let polled = try await adapter.pollLive(limit: 100)
                    let synced = (try? CardBillingCycleSMSParser.syncHoldings(
                        from: polled.capturedSources,
                        walletRepository: wRepo
                    )) ?? []
                    let spend = (try? CardSpendProgressNoticeParser.syncParticipations(
                        from: polled.capturedSources,
                        walletRepository: wRepo
                    )) ?? []
                    return (polled, synced, spend)
                }.value
                capturedCount = page.capturedSources.count
                if capturedCount > 0 {
                    queueKnownEmpty = false
                    if !syncedBilling.isEmpty || !syncedSpend.isEmpty {
                        var parts: [String] = ["已捕获 \(capturedCount) 条新短信"]
                        if !syncedBilling.isEmpty {
                            parts.append("自动更新 \(syncedBilling.count) 张卡的账单/还款日")
                        }
                        if !syncedSpend.isEmpty {
                            let txCount = syncedSpend.reduce(0) { $0 + $1.appliedSnapshots.count }
                            parts.append("自动记录 \(txCount) 笔刷卡进度")
                        }
                        lastRuntimeNote = parts.joined(separator: "，")
                        await reconcileNotifications()
                    } else {
                        lastRuntimeNote = "已捕获 \(capturedCount) 条新短信"
                    }
                    onDataChanged?()
                } else if userInitiated {
                    lastRuntimeNote = "短信已检查，暂无新消息"
                }
            } catch {
                let perm = await Task.detached(priority: .utility) { adapter.checkPermission() }.value
                if messagesPermission != perm {
                    messagesPermission = perm
                }
                lastRuntimeNote = "读取短信失败：\(error.localizedDescription)"
            }
        }
        if capturedCount > 0 || !queueKnownEmpty || userInitiated {
            await processPendingQueue()
        }
    }

    /// Marks the pending source queue as potentially non-empty after manual retry or requeue operations.
    public func markPendingQueueDirty() {
        queueKnownEmpty = false
        offlineAIProbeFailures = 0
        nextOfflineAIProbeAt = nil
    }

    /// Re-checks delayed `.icloud` Messages image attachments and enqueues newly materialized sources for AI recognition.
    @discardableResult
    public func retryPendingAttachments() async -> Int {
        let adapter = self.messagesAdapter
        if messagesPermission != .authorized {
            let perm = await Task.detached(priority: .userInitiated) { adapter.checkPermission() }.value
            if messagesPermission != perm {
                messagesPermission = perm
            }
        }
        guard messagesPermission == .authorized else {
            lastRuntimeNote = "需要“完全磁盘访问权限”才能重试短信图片附件"
            return 0
        }
        let materialized = await Task.detached(priority: .userInitiated) {
            (try? adapter.retryPendingAttachments(ignoreCooldown: true)) ?? 0
        }.value
        onStatsChanged?()
        if materialized > 0 {
            markPendingQueueDirty()
            lastRuntimeNote = "已找回 \(materialized) 条待重试附件并加入识别队列"
            onDataChanged?()
            await processPendingQueue(priority: .interactive, forceProbe: true)
        } else {
            lastRuntimeNote = "已检查待重试附件，暂无新就绪图片"
        }
        return materialized
    }

    public func processPendingQueue(priority: InferencePriority = .live, limit: Int = 20, forceProbe: Bool = false) async {
        guard !isPaused else { return }
        if isProcessingQueue {
            needsAnotherQueuePass = true
            return
        }
        // Acquire the queue lock before the first suspension point to prevent cross-await reentrancy.
        isProcessingQueue = true
        defer { isProcessingQueue = false }

        // Fast partial-index SQLite check off @MainActor: skip HTTP `/v1/models` health probe and
        // `@Observable` state flips completely when the queue is empty.
        let repo = self.sourceRepo
        let hasPending = await Task.detached(priority: .utility) {
            (try? repo.hasPendingSources()) ?? false
        }.value
        guard hasPending else {
            queueKnownEmpty = true
            return
        }
        queueKnownEmpty = false

        if let omlxClient {
            let now = Date()
            if !forceProbe && priority != .interactive,
               let retryAfter = nextOfflineAIProbeAt,
               now < retryAfter {
                return
            }
            let health = await omlxClient.probeHealth()
            if aiHealth != health { aiHealth = health }
            guard health.isReady else {
                offlineAIProbeFailures = min(offlineAIProbeFailures + 1, 4)
                let delaySeconds: TimeInterval = min(180, 30 * pow(2.0, Double(offlineAIProbeFailures - 1)))
                nextOfflineAIProbeAt = now.addingTimeInterval(delaySeconds)
                return
            }
            offlineAIProbeFailures = 0
            nextOfflineAIProbeAt = nil
        }

        var anyContentDeltaAcrossRun = false
        var drainBatches = 0
        let maxDrainBatches = 5
        repeat {
            needsAnotherQueuePass = false
            drainBatches += 1
            do {
                let chatConcurrency = aiPreferences.effectiveChatConcurrency
                await orchestrator.setChatConcurrency(chatConcurrency)
                let rawPending = try await Task.detached(priority: .utility) {
                    try repo.fetchPendingSources(limit: limit)
                }.value
                let activeManual = self.activeManualSourceIDs
                let pending = activeManual.isEmpty ? rawPending : rawPending.filter { !activeManual.contains($0.id) }
                if pending.isEmpty {
                    if rawPending.isEmpty {
                        queueKnownEmpty = true
                    }
                    break
                }

                let workerLimit = max(1, chatConcurrency)
                let orchestrator = self.orchestrator
                var processedCount = 0

                // Zero-AI instant bypass for trivial WeChat group noise and routine bank bill/transaction notices.
                var trivialTargets: [(id: String, expectedRevision: Int)] = []
                var trivialBankNoticeSources: [SourceRecord] = []
                var nonTrivial: [SourceRecord] = []
                nonTrivial.reserveCapacity(pending.count)
                for src in pending {
                    if TrivialGroupNoiseFilter.shouldSkipZeroAI(src) {
                        trivialTargets.append((src.id, src.revision))
                        if src.kind == .messages || src.kind == .wxOfficial {
                            trivialBankNoticeSources.append(src)
                        }
                    } else {
                        nonTrivial.append(src)
                    }
                }
                if !trivialTargets.isEmpty {
                    let targets = trivialTargets
                    let noticeBatch = trivialBankNoticeSources
                    let wRepo = self.walletRepo
                    let (markedCount, billingReport, syncedSpend) = try await Task.detached(priority: .utility) {
                        let report = try? CardBillingCycleSMSParser.syncHoldingsReport(
                            from: noticeBatch,
                            walletRepository: wRepo
                        )
                        let spend = (try? CardSpendProgressNoticeParser.syncParticipations(
                            from: noticeBatch,
                            walletRepository: wRepo
                        )) ?? []
                        let done = try repo.markSourcesDoneBatch(targets)
                        return (done, report, spend)
                    }.value
                    processedCount += markedCount
                    let didPersistBilling = billingReport?.didPersistAnyHolding ?? false
                    let hasVisibleBilling = !(billingReport?.visibleChanges.isEmpty ?? true)
                    if didPersistBilling || !syncedSpend.isEmpty {
                        if hasVisibleBilling || !syncedSpend.isEmpty {
                            anyContentDeltaAcrossRun = true
                        }
                        onDataChanged?()
                    } else {
                        onStatsChanged?()
                    }
                }

                var hasAnyContentDelta = false
                var anyEnrollmentAppliedInBatch = false
                var offlineFailureReason: String?
                if !nonTrivial.isEmpty {
                    enum WorkerStepResult: Sendable {
                        case processed(changed: Bool, enrollmentApplied: Bool, deferred: Bool)
                        case offline(String)
                        case failed
                    }
                    var lastUIRefresh = Date()
                    var hasDeltaSinceRefresh = false
                    await withTaskGroup(of: WorkerStepResult.self) { group in
                        var iterator = nonTrivial.makeIterator()
                        var inFlight = 0
                        @MainActor func enqueueOne() {
                            guard offlineFailureReason == nil, !isPaused, !Task.isCancelled,
                                  let next = iterator.next() else { return }
                            inFlight += 1
                            group.addTask {
                                do {
                                    let outcome = try await orchestrator.processSource(next, priority: priority)
                                    let changed = !outcome.discoveredOfferIds.isEmpty
                                        || !outcome.mergedIntoOfferIds.isEmpty
                                        || outcome.factsApplied > 0
                                        || outcome.pendingFactsQueued > 0
                                        || !outcome.billingCycleUpdatedHoldingIds.isEmpty
                                        || !outcome.spendProgressUpdatedParticipationIds.isEmpty
                                    return .processed(
                                        changed: changed,
                                        enrollmentApplied: !outcome.enrollmentAppliedOfferIds.isEmpty,
                                        deferred: outcome.deferredAwaitingAttachment
                                    )
                                } catch {
                                    if PipelineOrchestrator.isTransientOfflineError(error) {
                                        return .offline(error.localizedDescription)
                                    }
                                    return .failed
                                }
                            }
                        }
                        while inFlight < workerLimit {
                            let before = inFlight
                            enqueueOne()
                            if inFlight == before { break }
                        }
                        while let step = await group.next() {
                            inFlight -= 1
                            switch step {
                            case .processed(let changed, let enrollmentApplied, let deferred):
                                if !deferred {
                                    processedCount += 1
                                }
                                if enrollmentApplied { anyEnrollmentAppliedInBatch = true }
                                if changed {
                                    hasDeltaSinceRefresh = true
                                    hasAnyContentDelta = true
                                }
                            case .offline(let reason):
                                if offlineFailureReason == nil {
                                    offlineFailureReason = reason
                                }
                            case .failed:
                                break
                            }
                            let now = Date()
                            if now.timeIntervalSince(lastUIRefresh) >= 4.0 {
                                lastUIRefresh = now
                                if hasDeltaSinceRefresh {
                                    hasDeltaSinceRefresh = false
                                    onDataChanged?()
                                } else {
                                    onStatsChanged?()
                                }
                            }
                            enqueueOne()
                        }
                    }
                }

                // Re-scan stored bank notices whenever AI FactRead confirmed a new enrollment in this batch
                // (catches spend notices that arrived alongside or shortly after the enrollment confirmation).
                if anyEnrollmentAppliedInBatch {
                    let sRepo = self.sourceRepo
                    let wRepo = self.walletRepo
                    let rescanned = await Task.detached(priority: .utility) {
                        (try? CardSpendProgressNoticeParser.rescanStoredBankNotices(
                            sourceRepository: sRepo,
                            walletRepository: wRepo
                        )) ?? []
                    }.value
                    if !rescanned.isEmpty {
                        hasAnyContentDelta = true
                    }
                }

                if let offlineFailureReason {
                    let nextHealth: OMLXHealthStatus = .offline(reason: offlineFailureReason)
                    if aiHealth != nextHealth { aiHealth = nextHealth }
                    offlineAIProbeFailures = min(offlineAIProbeFailures + 1, 4)
                    let delaySeconds: TimeInterval = min(180, 30 * pow(2.0, Double(offlineAIProbeFailures - 1)))
                    nextOfflineAIProbeAt = Date().addingTimeInterval(delaySeconds)
                    queueKnownEmpty = false
                    needsAnotherQueuePass = false
                    lastRuntimeNote = "本机 oMLX 中途离线，已暂停队列等待自动恢复"
                    if hasAnyContentDelta {
                        anyContentDeltaAcrossRun = true
                        onDataChanged?()
                    } else {
                        onStatsChanged?()
                    }
                    break
                }

                if processedCount > 0 {
                    lastRuntimeNote = "已完成 \(processedCount) 条来源识别"
                    if hasAnyContentDelta {
                        anyContentDeltaAcrossRun = true
                        onDataChanged?()
                    } else {
                        onStatsChanged?()
                    }
                }
                if rawPending.count == limit && drainBatches < maxDrainBatches {
                    // Continue draining bursts > `limit` immediately instead of waiting for the next 30-60s timer tick.
                    needsAnotherQueuePass = true
                } else if rawPending.count < limit && !needsAnotherQueuePass {
                    let stillHasPending = await Task.detached(priority: .utility) {
                        (try? repo.hasPendingSources()) ?? false
                    }.value
                    if !stillHasPending {
                        queueKnownEmpty = true
                    }
                }
            } catch {
                lastRuntimeNote = "待识别队列读取失败：\(error.localizedDescription)"
                break
            }
        } while needsAnotherQueuePass && !isPaused && !Task.isCancelled

        if anyContentDeltaAcrossRun {
            await reconcileNotifications()
        }
    }

    // MARK: - Real Manual AI Recognition (+ -> AI 识别 / ⌘I)

    public func recognizeManualInput(
        text: String,
        imageData: Data?,
        imageExtension: String = "png",
        notifyDataChanged: Bool = true
    ) async throws -> ManualAIRecognitionOutcome {
        let startedAt = Date()
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let attachStore = self.attachmentStore
        let repo = self.sourceRepo
        let tzID = TimeZone.current.identifier
        let sourceID = "manual-\(UUID().uuidString.lowercased())"
        // Prevent background `processPendingQueue` from racing this interactive import.
        activeManualSourceIDs.insert(sourceID)
        defer { activeManualSourceIDs.remove(sourceID) }

        // Offload SHA-256 + fsync attachment storage and SQLite capture off @MainActor.
        let (saved, storedHash): (SourceRecord, String?) = try await Task.detached(priority: .userInitiated) {
            var assetHashes: [String] = []
            var storedHash: String?
            if let imageData, !imageData.isEmpty {
                let ref = try attachStore.store(
                    data: imageData,
                    ext: imageExtension,
                    role: .poster,
                    caption: "手动 AI 识别图片"
                )
                assetHashes.append("\(ref.sha256).\(ref.ext)")
                storedHash = ref.sha256
            }

            let nowISO = ISO8601Timestamp.string()
            let blocks: [SourceBlock] = trimmed.isEmpty
                ? []
                : [SourceBlock(id: "B1", author: "手动导入", quoted: false, text: trimmed)]
            let source = SourceRecord(
                id: sourceID,
                kind: imageData != nil ? .poster : .manual,
                streamKey: "manual:import",
                upstreamId: sourceID,
                senderId: "手动 AI 识别",
                receivedAt: nowISO,
                sourceTimezone: tzID,
                discoverStatus: .pending,
                factStatus: .pending,
                rawText: trimmed,
                blocks: blocks,
                assetHashes: assetHashes,
                createdAt: nowISO,
                updatedAt: nowISO
            )
            let captured = try repo.captureSource(source, now: nowISO)
            return (captured, storedHash)
        }.value

        if let omlxClient {
            let health = await omlxClient.probeHealth()
            aiHealth = health
            guard health.isReady else {
                queueKnownEmpty = false
                if notifyDataChanged { onDataChanged?() }
                return ManualAIRecognitionOutcome(
                    sourceId: saved.id,
                    discoveredOfferIds: [],
                    mergedOfferIds: [],
                    factsApplied: 0,
                    pendingFactsQueued: 0,
                    storedImageHash: storedHash,
                    queuedOffline: true,
                    statusMessage: "本机 oMLX 未就绪，已将材料保存在待识别队列中，服务就绪后将自动识别。"
                )
            }
        }

        let outcome = try await orchestrator.processSource(saved, priority: .live)
        if notifyDataChanged { onDataChanged?() }
        await reconcileNotifications()

        let summary: String
        if !outcome.discoveredOfferIds.isEmpty {
            summary = "已识别并入库 \(outcome.discoveredOfferIds.count) 条新活动"
        } else if !outcome.mergedIntoOfferIds.isEmpty {
            summary = "已合并补充至 \(outcome.mergedIntoOfferIds.count) 条已有活动"
        } else if outcome.factsApplied > 0 || outcome.pendingFactsQueued > 0 {
            summary = "已提取 \(outcome.factsApplied + outcome.pendingFactsQueued) 条个人权益/进度事实"
        } else {
            summary = "识别完成，未发现可入库的优惠活动或权益事实"
        }

        let elapsedSeconds = max(1, Int(Date().timeIntervalSince(startedAt).rounded()))

        return ManualAIRecognitionOutcome(
            sourceId: outcome.sourceId,
            discoveredOfferIds: outcome.discoveredOfferIds,
            mergedOfferIds: outcome.mergedIntoOfferIds,
            factsApplied: outcome.factsApplied,
            pendingFactsQueued: outcome.pendingFactsQueued,
            storedImageHash: storedHash,
            queuedOffline: false,
            statusMessage: summary,
            elapsedSeconds: elapsedSeconds
        )
    }

    // MARK: - On-Demand AI Summary & Notifications

    public func generateOnDemandSummary(
        for offerId: String,
        notifyDataChanged: Bool = true
    ) async throws -> OfferRecord {
        if let omlxClient {
            let health = await omlxClient.probeHealth()
            aiHealth = health
            guard health.isReady else {
                throw NSError(
                    domain: "DealRadarMacUI",
                    code: 1001,
                    userInfo: [NSLocalizedDescriptionKey: "本机 oMLX 未就绪，请先启动本地模型服务。"]
                )
            }
        }
        let updated = try await orchestrator.generateOnDemandSummary(for: offerId)
        if notifyDataChanged { onDataChanged?() }
        return updated
    }

    public func preFillPlanning(for offerId: String) async {
        if let omlxClient {
            let health = await omlxClient.probeHealth()
            guard health.isReady else { return }
        }
        _ = try? await orchestrator.preFillPlanning(for: offerId)
        onDataChanged?()
        await reconcileNotifications()
    }

    @discardableResult
    public func reconcileNotifications(now: Date = Date()) async -> NotificationReconcileSummary? {
        do {
            let summary = try await reconciler.reconcile(now: now, localTimeZone: .autoupdatingCurrent)
            lastNotificationReconcileAt = now
            lastReconcileSummary = summary
            return summary
        } catch {
            return nil
        }
    }

    // MARK: - Airline Direct API Sync & Scheduled Refresh

    public func hasSavedAirlineCredential(entitlementId: String) -> Bool {
        savedAirlineCredentialEntitlementIDs.contains(entitlementId)
    }

    public func hasSavedAirlineLoginAccount(entitlementId: String) -> Bool {
        savedAirlineLoginAccountEntitlementIDs.contains(entitlementId)
    }

    public func loadSavedAirlineLoginAccount(entitlementId: String) async -> AirlineLoginAccountCredential? {
        let store = self.airlineLoginAccountStore
        return await Task.detached(priority: .userInitiated) {
            store.load(entitlementId: entitlementId)
        }.value
    }

    public func saveAirlineLoginAccount(
        _ credential: AirlineLoginAccountCredential,
        entitlementId: String
    ) async throws {
        let store = self.airlineLoginAccountStore
        try await Task.detached(priority: .userInitiated) {
            try store.save(credential, entitlementId: entitlementId)
        }.value
        savedAirlineLoginAccountEntitlementIDs.insert(entitlementId)
        airlineSilentAutoLoginDisabledIDs.remove(entitlementId)
        airlineNextAutoRetryAt.removeValue(forKey: entitlementId)
        airlineConsecutiveAutoFailures.removeValue(forKey: entitlementId)
    }

    public func deleteSavedAirlineLoginAccount(entitlementId: String) async {
        let store = self.airlineLoginAccountStore
        await Task.detached(priority: .userInitiated) {
            store.delete(entitlementId: entitlementId)
        }.value
        savedAirlineLoginAccountEntitlementIDs.remove(entitlementId)
        airlineSilentAutoLoginDisabledIDs.remove(entitlementId)
    }

    public func latestAirlineSMSVerificationCode(
        forIssuer issuerName: String,
        since: Date? = nil
    ) async -> AirlineSMSVerificationCodeMatch? {
        let adapter = self.messagesAdapter
        return await Task.detached(priority: .userInitiated) {
            adapter.latestAirlineVerificationCode(forIssuer: issuerName, withinSeconds: 180, since: since)
        }.value
    }

    public func saveAirlineAutoRefreshPreferences(enabled: Bool, intervalHours: Int) {
        let clamped = max(1, min(48, intervalHours))
        airlineAutoRefreshEnabled = enabled
        airlineAutoRefreshIntervalHours = clamped
        defaults.set(enabled, forKey: DefaultsKey.airlineAutoRefreshEnabled)
        defaults.set(clamped, forKey: DefaultsKey.airlineAutoRefreshIntervalHours)
        if isStarted && !isPaused {
            startAirlinePollingIfEnabled()
        }
        lastRuntimeNote = enabled ? "已开启航司里程自动同步（每 \(clamped) 小时）" : "已关闭航司里程自动同步"
    }

    public func reloadSavedAirlineCredentialIndex() async {
        let wRepo = self.walletRepo
        let credStore = self.airlineCredentialStore
        let loginStore = self.airlineLoginAccountStore
        let (sessionIDs, loginIDs): (Set<String>, Set<String>) = await Task.detached(priority: .utility) {
            let entitlements = (try? wRepo.fetchActiveEntitlements()) ?? []
            let airlineIDs = entitlements
                .filter { $0.family == .pointsMilesAccount }
                .map(\.id)
            guard !airlineIDs.isEmpty else { return ([], []) }
            var foundSessions = Set<String>()
            var foundLogins = Set<String>()
            for id in airlineIDs {
                if let cred = credStore.load(entitlementId: id), cred.hasDirectAPIEndpoints {
                    foundSessions.insert(id)
                }
                if loginStore.load(entitlementId: id) != nil {
                    foundLogins.insert(id)
                }
            }
            return (foundSessions, foundLogins)
        }.value
        if savedAirlineCredentialEntitlementIDs != sessionIDs {
            savedAirlineCredentialEntitlementIDs = sessionIDs
        }
        if savedAirlineLoginAccountEntitlementIDs != loginIDs {
            savedAirlineLoginAccountEntitlementIDs = loginIDs
        }
    }

    private func startAirlinePollingIfEnabled() {
        airlinePollTask?.cancel()
        airlinePollTask = nil
        airlineKeepAliveTask?.cancel()
        airlineKeepAliveTask = nil
        guard airlineAutoRefreshEnabled, !isPaused else { return }
        airlinePollTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                // Check hourly for accounts whose per-account interval has elapsed.
                try? await Task.sleep(for: .seconds(3600))
                await self?.waitForWakeNetworkGraceIfNeeded()
                guard !Task.isCancelled,
                      let self,
                      !self.isPaused,
                      self.airlineAutoRefreshEnabled else { continue }
                _ = await self.refreshDueAirlineAccounts(forceAll: false)
            }
        }
        airlineKeepAliveTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                // Lightweight keep-alive every 10 minutes for short-idle airline web sessions (e.g. Air China).
                try? await Task.sleep(for: .seconds(600))
                await self?.waitForWakeNetworkGraceIfNeeded()
                guard !Task.isCancelled,
                      let self,
                      !self.isPaused,
                      self.airlineAutoRefreshEnabled else { continue }
                await self.keepAliveShortSessionAirlines()
            }
        }
    }

    private func bumpAirlineCredentialEpoch(for entitlementId: String) {
        airlineCredentialEpoch[entitlementId, default: 0] &+= 1
    }

    private func recordAirlineAutoFailureBackoff(for entitlementId: String, now: Date = Date()) {
        let count = min(airlineConsecutiveAutoFailures[entitlementId, default: 0] + 1, 4)
        airlineConsecutiveAutoFailures[entitlementId] = count
        let delayHours = min(24.0, 2.0 * pow(2.0, Double(count - 1)))
        airlineNextAutoRetryAt[entitlementId] = now.addingTimeInterval(delayHours * 3600)
    }

    private func clearAirlineAutoFailureBackoff(for entitlementId: String) {
        airlineConsecutiveAutoFailures.removeValue(forKey: entitlementId)
        airlineNextAutoRetryAt.removeValue(forKey: entitlementId)
        airlineSilentAutoLoginDisabledIDs.remove(entitlementId)
    }

    /// Quietly pings keep-alive endpoints for active, non-expired accounts whose airline adapter
    /// requires short-idle session renewal (such as Air China's ~15–20 minute portal timeout).
    public func keepAliveShortSessionAirlines() async {
        guard !savedAirlineCredentialEntitlementIDs.isEmpty else { return }
        let wRepo = self.walletRepo
        let service = self.airlineRefreshService
        let savedIDs = self.savedAirlineCredentialEntitlementIDs

        let candidateIDs: [String] = await Task.detached(priority: .utility) {
            let active = ((try? wRepo.fetchActiveEntitlements()) ?? []).filter {
                $0.family == .pointsMilesAccount
                    && ($0.state == .available || $0.state == .claimable)
                    && savedIDs.contains($0.id)
                    && !$0.airlineMetadata.sessionNeedsReauth
            }
            return active.compactMap { ent in
                AirlineMileageAdapterRegistry.adapter(for: ent.issuer).sessionKeepAlive != nil ? ent.id : nil
            }
        }.value

        var expiredIDs: [String] = []
        for id in candidateIDs {
            guard !Task.isCancelled else { break }
            guard !refreshingAirlineEntitlementIDs.contains(id) else { continue }
            let startEpoch = airlineCredentialEpoch[id, default: 0]
            refreshingAirlineEntitlementIDs.insert(id)
            let outcome = await Task.detached(priority: .utility) {
                try? await service.keepAliveAccount(entitlementId: id)
            }.value
            refreshingAirlineEntitlementIDs.remove(id)
            guard airlineCredentialEpoch[id, default: 0] == startEpoch else { continue }
            if outcome == .expired {
                expiredIDs.append(id)
            }
        }

        if !expiredIDs.isEmpty {
            // Immediately attempt silent re-auth for expired short-session accounts that have an unblocked
            // Keychain login account instead of leaving validity notifications suppressed for up to 12 hours.
            var remainingExpired = false
            for id in expiredIDs {
                guard !Task.isCancelled else { break }
                let canSilent = !airlineSilentAutoLoginDisabledIDs.contains(id)
                    && savedAirlineLoginAccountEntitlementIDs.contains(id)
                    && (airlineNextAutoRetryAt[id].map { Date() >= $0 } ?? true)
                if canSilent {
                    let reauthOutcome = await refreshAirlineAccount(
                        entitlementId: id,
                        userInitiated: false,
                        allowSilentAutoLogin: true
                    )
                    if case .success = reauthOutcome {
                        continue
                    }
                    recordAirlineAutoFailureBackoff(for: id)
                }
                remainingExpired = true
            }
            if remainingExpired {
                onDataChanged?()
                await reconcileNotifications()
            }
        }
    }

    public func refreshAirlineAccount(
        entitlementId: String,
        userInitiated: Bool = true,
        allowSilentAutoLogin: Bool = true,
        markNeedsReauthOnAuthFailure: Bool = true
    ) async -> AirlineDirectAPIRefreshOutcome {
        guard !refreshingAirlineEntitlementIDs.contains(entitlementId) else {
            return .failed("该航司账户正在同步中")
        }
        let startEpoch = airlineCredentialEpoch[entitlementId, default: 0]
        refreshingAirlineEntitlementIDs.insert(entitlementId)
        defer { refreshingAirlineEntitlementIDs.remove(entitlementId) }

        let service = self.airlineRefreshService
        let credStore = self.airlineCredentialStore
        let result: Result<(outcome: AirlineDirectAPIRefreshOutcome, updatedCredential: AirlineAuthSessionCredential?), Error> =
            await Task.detached(priority: userInitiated ? .userInitiated : .utility) {
                do {
                    let loaded = credStore.load(entitlementId: entitlementId)
                    let outcome = try await service.refreshAccount(
                        entitlementId: entitlementId,
                        credential: loaded,
                        persistCredential: true,
                        markNeedsReauthOnAuthFailure: markNeedsReauthOnAuthFailure
                    )
                    return .success(outcome)
                } catch {
                    return .failure(error)
                }
            }.value

        guard airlineCredentialEpoch[entitlementId, default: 0] == startEpoch else {
            return .failed("航司登录态已更新，已忽略旧的同步结果")
        }

        switch result {
        case .success(let (outcome, updatedCred)):
            if let updatedCred, updatedCred.hasDirectAPIEndpoints {
                savedAirlineCredentialEntitlementIDs.insert(entitlementId)
            }
            switch outcome {
            case .success(let snapshot, _, _):
                clearAirlineAutoFailureBackoff(for: entitlementId)
                let summary = snapshot.summaryNote.isEmpty ? "已同步最新里程" : snapshot.summaryNote
                lastRuntimeNote = "\(snapshot.issuerName ?? "航司")同步成功：\(summary)"
                onDataChanged?()
                await reconcileNotifications()
                return outcome
            case .tokenExpired(let reason), .needsWebLogin(let reason):
                let canAttemptSilent = allowSilentAutoLogin && (userInitiated || !airlineSilentAutoLoginDisabledIDs.contains(entitlementId))
                if canAttemptSilent,
                   let savedLogin = await loadSavedAirlineLoginAccount(entitlementId: entitlementId) {
                    let canonicalIssuer = IssuerRegistry.canonicalName(for: savedLogin.issuerName)
                    lastRuntimeNote = "\(canonicalIssuer)会话已过期，正在使用钥匙串凭据后台静默重登…"
                    let silentResult = await silentReauthExecutor(
                        canonicalIssuer,
                        entitlementId,
                        savedLogin,
                        credStore
                    )
                    guard airlineCredentialEpoch[entitlementId, default: 0] == startEpoch else {
                        return .failed("航司登录态已更新，已取消静默重登")
                    }
                    switch silentResult {
                    case .succeeded(let freshCred, let liveSnapshot):
                        let hasLiveData = liveSnapshot.map {
                            $0.hasUsefulData || $0.expiryBatchesVerified || $0.memberNumber != nil
                        } ?? false
                        var stampedCred = freshCred
                        if hasLiveData && stampedCred.lastDirectRefreshAt == nil {
                            stampedCred.lastDirectRefreshAt = Date()
                        }
                        let credToSave = stampedCred
                        let persisted: Bool = await Task.detached(priority: .userInitiated) {
                            do {
                                try credStore.save(credToSave, entitlementId: entitlementId)
                                if hasLiveData, let liveSnapshot {
                                    try service.applySnapshot(liveSnapshot, entitlementId: entitlementId)
                                }
                                return true
                            } catch {
                                return false
                            }
                        }.value
                        if persisted {
                            savedAirlineCredentialEntitlementIDs.insert(entitlementId)
                            let replayOutcome: AirlineDirectAPIRefreshOutcome = await Task.detached(priority: .userInitiated) {
                                (try? await service.refreshAccount(
                                    entitlementId: entitlementId,
                                    credential: credToSave,
                                    persistCredential: true,
                                    markNeedsReauthOnAuthFailure: !hasLiveData
                                ).outcome) ?? .failed("重登后同步失败")
                            }.value
                            guard airlineCredentialEpoch[entitlementId, default: 0] == startEpoch else {
                                return .failed("航司登录态已更新，已忽略旧的静默重登结果")
                            }
                            if case .success(let snap, _, _) = replayOutcome {
                                clearAirlineAutoFailureBackoff(for: entitlementId)
                                let summary = snap.summaryNote.isEmpty ? "已静默续签并同步" : snap.summaryNote
                                lastRuntimeNote = "\(canonicalIssuer)自动续签成功：\(summary)"
                                onDataChanged?()
                                await reconcileNotifications()
                                return replayOutcome
                            }
                            if let liveSnapshot, liveSnapshot.hasUsefulData || liveSnapshot.expiryBatchesVerified {
                                clearAirlineAutoFailureBackoff(for: entitlementId)
                                let summary = liveSnapshot.summaryNote.isEmpty ? "已静默续签并同步" : liveSnapshot.summaryNote
                                lastRuntimeNote = "\(canonicalIssuer)自动续签成功：\(summary)"
                                onDataChanged?()
                                await reconcileNotifications()
                                return .success(
                                    snapshot: liveSnapshot,
                                    endpointCount: max(1, credToSave.effectiveDirectAPIEndpoints.count),
                                    elapsedMs: 1
                                )
                            }
                        }
                    case .needsInteractiveVerification(let verifyReason):
                        airlineSilentAutoLoginDisabledIDs.insert(entitlementId)
                        lastRuntimeNote = verifyReason
                        onDataChanged?()
                        await reconcileNotifications()
                        return .tokenExpired(reason: verifyReason)
                    case .invalidCredentials(let errMsg):
                        airlineSilentAutoLoginDisabledIDs.insert(entitlementId)
                        let msg = "\(canonicalIssuer)自动登录失败：\(errMsg)"
                        lastRuntimeNote = msg
                        onDataChanged?()
                        await reconcileNotifications()
                        return .tokenExpired(reason: msg)
                    case .timedOut:
                        recordAirlineAutoFailureBackoff(for: entitlementId)
                        break
                    }
                }
                if markNeedsReauthOnAuthFailure {
                    lastRuntimeNote = reason
                    onDataChanged?()
                    await reconcileNotifications()
                }
                return outcome
            case .failed(let message):
                if userInitiated {
                    lastRuntimeNote = message
                }
                return outcome
            }

        case .failure(let error):
            let message = "航司里程写入失败：\(error.localizedDescription)"
            lastRuntimeNote = message
            return .failed(message)
        }
    }

    /// Saves a newly extracted WebView login credential to Keychain and runs direct API sync.
    /// When `fallbackSnapshot` already contains verified live data from the login page, persists it
    /// immediately (preserving DOM-captured qualifying miles/segments) and — when `deferBackgroundRefresh`
    /// is true — lets the login sheet close right away while full direct-API sync completes in the background.
    public func saveAirlineCredentialAndRefresh(
        _ credential: AirlineAuthSessionCredential,
        fallbackSnapshot: ParsedMileageSnapshot? = nil,
        entitlementId: String,
        deferBackgroundRefresh: Bool = false
    ) async -> AirlineDirectAPIRefreshOutcome {
        bumpAirlineCredentialEpoch(for: entitlementId)
        clearAirlineAutoFailureBackoff(for: entitlementId)

        let hasLiveFallback = fallbackSnapshot.map {
            $0.hasUsefulData || $0.expiryBatchesVerified || $0.memberNumber != nil
        } ?? false
        var credToPersist = credential
        if hasLiveFallback && credToPersist.lastDirectRefreshAt == nil {
            credToPersist.lastDirectRefreshAt = Date()
        }
        let savedCred = credToPersist
        let credStore = self.airlineCredentialStore
        do {
            try await Task.detached(priority: .userInitiated) {
                try credStore.save(savedCred, entitlementId: entitlementId)
            }.value
        } catch {
            let msg = "保存航司登录凭证到钥匙串失败：\(error.localizedDescription)"
            lastRuntimeNote = msg
            return .failed(msg)
        }

        if savedCred.hasDirectAPIEndpoints {
            savedAirlineCredentialEntitlementIDs.insert(entitlementId)
        }

        let service = self.airlineRefreshService
        var savedLiveSnapshot = false
        if hasLiveFallback, let fallbackSnapshot {
            savedLiveSnapshot = await Task.detached(priority: .userInitiated) {
                do {
                    try service.applySnapshot(fallbackSnapshot, entitlementId: entitlementId)
                    return true
                } catch {
                    return false
                }
            }.value
            if savedLiveSnapshot && deferBackgroundRefresh {
                let summary = fallbackSnapshot.summaryNote.isEmpty ? "已保存登录态，正在后台同步" : fallbackSnapshot.summaryNote
                lastRuntimeNote = "\(savedCred.issuerName)已连接：\(summary)"
                onDataChanged?()
                await reconcileNotifications()
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    _ = await self.refreshAirlineAccount(
                        entitlementId: entitlementId,
                        userInitiated: false,
                        allowSilentAutoLogin: false,
                        markNeedsReauthOnAuthFailure: false
                    )
                }
                return .success(
                    snapshot: fallbackSnapshot,
                    endpointCount: max(1, savedCred.effectiveDirectAPIEndpoints.count),
                    elapsedMs: 1
                )
            }
        }

        let outcome = await refreshAirlineAccount(
            entitlementId: entitlementId,
            userInitiated: true,
            allowSilentAutoLogin: false,
            markNeedsReauthOnAuthFailure: !savedLiveSnapshot
        )
        if case .success = outcome {
            return outcome
        }

        if savedLiveSnapshot, let fallbackSnapshot {
            clearAirlineAutoFailureBackoff(for: entitlementId)
            let summary = fallbackSnapshot.summaryNote.isEmpty ? "已通过官网登录同步里程" : fallbackSnapshot.summaryNote
            lastRuntimeNote = "\(savedCred.issuerName)登录成功：\(summary)"
            onDataChanged?()
            await reconcileNotifications()
            return .success(
                snapshot: fallbackSnapshot,
                endpointCount: max(1, savedCred.effectiveDirectAPIEndpoints.count),
                elapsedMs: 1
            )
        }

        return outcome
    }

    public func clearAirlineSession(entitlementId: String, issuerName: String) async {
        #if canImport(WebKit)
        await AirlineWebScraper.clearSession(
            for: issuerName,
            entitlementId: entitlementId,
            credentialStore: airlineCredentialStore
        )
        #else
        let credStore = self.airlineCredentialStore
        await Task.detached(priority: .userInitiated) {
            credStore.delete(entitlementId: entitlementId)
        }.value
        #endif
        savedAirlineCredentialEntitlementIDs.remove(entitlementId)
        bumpAirlineCredentialEpoch(for: entitlementId)
        clearAirlineAutoFailureBackoff(for: entitlementId)
        lastRuntimeNote = "已清除\(issuerName)本地登录态与缓存"
    }

    /// Deletes only the Keychain credential for a rolled-back onboarding attempt while preserving
    /// the interactive WebView cookies so the user can navigate to the mileage page and retry.
    public func removeSavedAirlineCredentialOnly(entitlementId: String) async {
        let credStore = self.airlineCredentialStore
        await Task.detached(priority: .userInitiated) {
            credStore.delete(entitlementId: entitlementId)
        }.value
        savedAirlineCredentialEntitlementIDs.remove(entitlementId)
        bumpAirlineCredentialEpoch(for: entitlementId)
        clearAirlineAutoFailureBackoff(for: entitlementId)
    }

    @discardableResult
    public func refreshDueAirlineAccounts(forceAll: Bool = false) async -> (refreshed: Int, expired: Int, failed: Int) {
        guard !isRefreshingAllAirlines else { return (0, 0, 0) }
        isRefreshingAllAirlines = true
        defer { isRefreshingAllAirlines = false }

        let wRepo = self.walletRepo
        let credStore = self.airlineCredentialStore
        let loginStore = self.airlineLoginAccountStore
        let interval = self.airlineAutoRefreshIntervalHours
        let disabledSilentIDs = self.airlineSilentAutoLoginDisabledIDs
        let retryAfterMap = self.airlineNextAutoRetryAt
        let dueEntitlementIDs: [String] = await Task.detached(priority: forceAll ? .userInitiated : .utility) {
            let entitlements = (try? wRepo.fetchActiveEntitlements()) ?? []
            let airlineEntitlements = entitlements.filter {
                $0.family == .pointsMilesAccount && ($0.state == .available || $0.state == .claimable)
            }
            let now = Date()
            var due: [String] = []
            for ent in airlineEntitlements {
                guard let cred = credStore.load(entitlementId: ent.id), cred.hasDirectAPIEndpoints else {
                    continue
                }
                if forceAll {
                    due.append(ent.id)
                    continue
                }
                if let nextRetry = retryAfterMap[ent.id], now < nextRetry {
                    continue
                }
                // Never poll an already-expired session every hour unless an unblocked login credential exists;
                // when one DOES exist, recover promptly without waiting for the full 12-hour interval.
                if ent.airlineMetadata.sessionNeedsReauth {
                    if !disabledSilentIDs.contains(ent.id),
                       loginStore.load(entitlementId: ent.id) != nil {
                        due.append(ent.id)
                    }
                    continue
                }
                if AirlineMileageAPIClient.isDueForScheduledRefresh(credential: cred, intervalHours: interval, now: now) {
                    due.append(ent.id)
                }
            }
            return due
        }.value

        var refreshed = 0
        var expired = 0
        var failed = 0
        for id in dueEntitlementIDs {
            if Task.isCancelled { break }
            let outcome = await refreshAirlineAccount(
                entitlementId: id,
                userInitiated: forceAll,
                allowSilentAutoLogin: forceAll || !airlineSilentAutoLoginDisabledIDs.contains(id)
            )
            switch outcome {
            case .success:
                refreshed += 1
            case .tokenExpired, .needsWebLogin:
                expired += 1
                if !forceAll {
                    recordAirlineAutoFailureBackoff(for: id)
                }
            case .failed:
                failed += 1
                if !forceAll {
                    recordAirlineAutoFailureBackoff(for: id)
                }
            }
        }

        if forceAll {
            if dueEntitlementIDs.isEmpty {
                lastRuntimeNote = "尚无已登录的航司会员账户可同步"
            } else {
                var parts: [String] = ["航司同步完成：成功 \(refreshed)"]
                if expired > 0 { parts.append("需重新登录 \(expired)") }
                if failed > 0 { parts.append("失败 \(failed)") }
                lastRuntimeNote = parts.joined(separator: " · ")
            }
        }
        return (refreshed, expired, failed)
    }

    // MARK: - macOS System Helpers & Native File Exports

    public func openFullDiskAccessSettings() {
        #if canImport(AppKit)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
            NSWorkspace.shared.open(url)
        }
        #endif
    }

    static func pickSaveURLWithPanel(
        suggestedFilename: String,
        fileExtension: String
    ) -> URL? {
        #if canImport(AppKit)
        let panel = NSSavePanel()
        panel.nameFieldStringValue = suggestedFilename
        if let utType = UTType(filenameExtension: fileExtension) {
            panel.allowedContentTypes = [utType]
        }
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK else { return nil }
        return panel.url
        #else
        return nil
        #endif
    }

    @discardableResult
    static func saveTextFileWithPanel(
        content: String,
        suggestedFilename: String,
        fileExtension: String
    ) throws -> URL? {
        guard let url = pickSaveURLWithPanel(suggestedFilename: suggestedFilename, fileExtension: fileExtension) else {
            return nil
        }
        try content.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    public var sidebarHealthHeadline: String {
        if isPaused {
            return "识别已暂停"
        }
        let smsPart: String
        switch messagesPermission {
        case .authorized: smsPart = "短信已授权"
        case .denied: smsPart = "需完全磁盘访问"
        case .unavailable: smsPart = "短信未连接"
        }
        let aiPart: String
        switch aiHealth {
        case .ready: aiPart = "本地识别正常"
        case .modelMissing: aiPart = "缺少模型"
        case .offline: aiPart = "oMLX 未连接"
        }
        return "\(smsPart) · \(aiPart)"
    }

    public var isHealthy: Bool {
        !isPaused && messagesPermission == .authorized && aiHealth.isReady
    }
}
