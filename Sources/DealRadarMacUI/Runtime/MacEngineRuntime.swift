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

/// Persisted user configuration for the local oMLX runtime and optional one-time remote backfill API.
public struct AIRuntimePreferences: Equatable, Sendable {
    public var localBaseURLString: String
    public var localChatModel: String
    public var localDecisionModel: String
    public var remoteBackfillEnabled: Bool
    public var remoteBaseURLString: String
    public var remoteModel: String
    public var remoteConcurrency: Int

    public static let defaultLocal = AIRuntimePreferences(
        localBaseURLString: "http://127.0.0.1:8000/v1",
        localChatModel: "Qwen3.5-4B-8bit",
        localDecisionModel: "d3-flash-oQ4e",
        remoteBackfillEnabled: false,
        remoteBaseURLString: "",
        remoteModel: "",
        remoteConcurrency: 4
    )

    public init(
        localBaseURLString: String,
        localChatModel: String,
        localDecisionModel: String,
        remoteBackfillEnabled: Bool,
        remoteBaseURLString: String,
        remoteModel: String,
        remoteConcurrency: Int
    ) {
        self.localBaseURLString = localBaseURLString
        self.localChatModel = localChatModel
        self.localDecisionModel = localDecisionModel
        self.remoteBackfillEnabled = remoteBackfillEnabled
        self.remoteBaseURLString = remoteBaseURLString
        self.remoteModel = remoteModel
        self.remoteConcurrency = max(1, min(16, remoteConcurrency))
    }

    public var isRemoteBackfillActive: Bool {
        remoteBackfillEnabled
            && URL(string: remoteBaseURLString.trimmingCharacters(in: .whitespacesAndNewlines)) != nil
            && !remoteModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public var effectiveChatConcurrency: Int {
        isRemoteBackfillActive ? max(1, min(16, remoteConcurrency)) : 2
    }

    public func resolvedLocalDecisionConfig() -> AIEndpointConfig? {
        let decisionModel = localDecisionModel.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !decisionModel.isEmpty else { return nil }
        let localURL = URL(string: localBaseURLString.trimmingCharacters(in: .whitespacesAndNewlines))
            ?? AIEndpointConfig.defaultLocalOMLX.baseURL
        let chatModel = localChatModel.trimmingCharacters(in: .whitespacesAndNewlines)
        return AIEndpointConfig(
            baseURL: localURL,
            model: chatModel.isEmpty ? "Qwen3.5-4B-8bit" : chatModel,
            decisionModel: decisionModel,
            apiKey: nil,
            concurrency: 2
        )
    }

    public func resolvedEndpointConfig(remoteAPIKey: String?) -> AIEndpointConfig {
        if remoteBackfillEnabled,
           let url = URL(string: remoteBaseURLString.trimmingCharacters(in: .whitespacesAndNewlines)),
           !remoteModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return AIEndpointConfig(
                baseURL: url,
                model: remoteModel.trimmingCharacters(in: .whitespacesAndNewlines),
                decisionModel: nil,
                apiKey: remoteAPIKey,
                concurrency: remoteConcurrency
            )
        }
        let localURL = URL(string: localBaseURLString.trimmingCharacters(in: .whitespacesAndNewlines))
            ?? AIEndpointConfig.defaultLocalOMLX.baseURL
        let chatModel = localChatModel.trimmingCharacters(in: .whitespacesAndNewlines)
        let decisionModel = localDecisionModel.trimmingCharacters(in: .whitespacesAndNewlines)
        return AIEndpointConfig(
            baseURL: localURL,
            model: chatModel.isEmpty ? "Qwen3.5-4B-8bit" : chatModel,
            decisionModel: decisionModel.isEmpty ? nil : decisionModel,
            apiKey: nil,
            concurrency: 2
        )
    }
}

public enum OneTimeBackfillPhase: String, Equatable, Sendable {
    case idle
    case preparing
    case capturingSMS
    case capturingWeChat
    case processingAI
    case completed
    case cancelled
    case failed
}

public struct OneTimeBackfillState: Equatable, Sendable {
    public var phase: OneTimeBackfillPhase = .idle
    public var smsCaptured: Int = 0
    public var weChatCaptured: Int = 0
    public var processedCount: Int = 0
    public var totalPendingAtStart: Int = 0
    public var remainingPending: Int = 0
    public var failedCount: Int = 0
    public var offersDiscovered: Int = 0
    public var factsApplied: Int = 0
    public var usingLocalDecisionGate: Bool = false
    public var activeChatEndpointLabel: String = ""
    public var startedAt: Date?
    public var finishedAt: Date?
    public var errorMessage: String?

    public init() {}

    public var isRunning: Bool {
        phase == .preparing || phase == .capturingSMS || phase == .capturingWeChat || phase == .processingAI
    }

    public var progressFraction: Double {
        guard totalPendingAtStart > 0 else { return phase == .completed ? 1.0 : 0.0 }
        return min(1.0, max(0.0, Double(processedCount) / Double(totalPendingAtStart)))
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

/// Production Mac background runtime bridging `MessagesAdapter`, `WxDBAdapter`, `OMLXClient`,
/// `PipelineOrchestrator`, `AttachmentStore`, and `NotificationReconciler`.
@MainActor
@Observable
public final class MacEngineRuntime {
    private enum DefaultsKey {
        static let localBaseURL = "rf.ai.localBaseURL"
        static let localChatModel = "rf.ai.localChatModel"
        static let localDecisionModel = "rf.ai.localDecisionModel"
        static let remoteEnabled = "rf.ai.remoteBackfillEnabled"
        static let remoteBaseURL = "rf.ai.remoteBaseURL"
        static let remoteModel = "rf.ai.remoteModel"
        static let remoteConcurrency = "rf.ai.remoteConcurrency"
        static let wxdbEnabled = "rf.wxdb.enabled"
        static let wxdbBaseURL = "rf.wxdb.baseURL"
        static let wxdbSelectedRooms = "rf.wxdb.selectedRooms"
        static let paused = "rf.runtime.paused"
    }

    public static let remoteAPIKeyAccount = "remote_backfill_api_key"
    public static let wxDBAPITokenAccount = "wxdb_api_token"
    public static let oneTimeBackfillCompletedKVKey = "backfill:one_time_completed_at"

    public private(set) var messagesPermission: MessagesPermissionStatus = .unavailable("尚未检测")
    public private(set) var wxDBStatus: WxDBAvailability = .unconfigured
    public private(set) var aiHealth: OMLXHealthStatus = .offline(reason: "尚未检测本机 oMLX")
    public private(set) var localDecisionHealth: OMLXHealthStatus = .offline(reason: "尚未检测本机决策模型")
    public private(set) var notificationAuthStatus: UNAuthorizationStatus = .notDetermined
    public private(set) var lastReconcileSummary: NotificationReconcileSummary?
    public private(set) var isScanningMessages: Bool = false
    public private(set) var isSyncingWxDB: Bool = false
    public private(set) var isRunningWxDBBackfill: Bool = false
    public private(set) var isLoadingWxDBRooms: Bool = false
    public private(set) var availableWxDBRooms: [WxDBRoomSummary] = []
    public private(set) var isProcessingQueue: Bool = false
    public private(set) var isRunningBackfill: Bool = false
    public private(set) var oneTimeBackfill: OneTimeBackfillState = OneTimeBackfillState()
    public private(set) var oneTimeBackfillCompletedAt: String?
    public private(set) var lastRuntimeNote: String = "本机运行就绪"
    public private(set) var hasStoredRemoteAPIKey: Bool = false
    public private(set) var hasStoredWxDBToken: Bool = false
    public var aiPreferences: AIRuntimePreferences
    public var wxDBPreferences: WxDBRuntimePreferences
    public var isPaused: Bool {
        didSet {
            defaults.set(isPaused, forKey: DefaultsKey.paused)
            if isPaused {
                messagesAdapter.stopMonitoring()
                wxDBPollTask?.cancel()
                wxDBPollTask = nil
                oneTimeBackfillTask?.cancel()
                oneTimeBackfillTask = nil
            } else if isStarted {
                startMessagesMonitoringIfAuthorized()
                startWxDBPollingIfEnabled()
            }
        }
    }

    @ObservationIgnored public let attachmentStore: AttachmentStore
    @ObservationIgnored private let offerRepo: OfferRepository
    @ObservationIgnored private let walletRepo: WalletRepository
    @ObservationIgnored private let sourceRepo: SourceRepository
    @ObservationIgnored private let messagesAdapter: MessagesAdapter
    @ObservationIgnored private let wxDBAdapter: WxDBAdapter
    @ObservationIgnored private let omlxClient: OMLXClient?
    @ObservationIgnored private let localDecisionClient: OMLXClient?
    @ObservationIgnored private let localDecisionAvailable = OSAllocatedUnfairLock(initialState: false)
    @ObservationIgnored private let orchestrator: PipelineOrchestrator
    @ObservationIgnored private let reconciler: NotificationReconciler
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let useSystemKeychain: Bool
    @ObservationIgnored private var isStarted: Bool = false
    @ObservationIgnored private var wxDBPollTask: Task<Void, Never>?
    @ObservationIgnored private var oneTimeBackfillTask: Task<Void, Never>?
    @ObservationIgnored private var onDataChanged: (@MainActor () -> Void)?
    @ObservationIgnored private var onStatsChanged: (@MainActor () -> Void)?

    public init(
        container: DatabaseContainer,
        attachmentStore: AttachmentStore,
        transport: (any AIInferenceTransport)? = nil,
        decisionTransport: (any AIDecisionTransport)? = nil,
        wxDBTransport: any WxDBHTTPTransport = URLSessionWxDBTransport(),
        notificationClient: any NotificationCenterClient = LiveNotificationCenterClient(),
        chatDBURL: URL = MessagesAdapter.defaultChatDBURL,
        defaults: UserDefaults = .standard,
        useSystemKeychain: Bool = true
    ) {
        self.attachmentStore = attachmentStore
        self.offerRepo = OfferRepository(container: container)
        self.walletRepo = WalletRepository(container: container)
        self.sourceRepo = SourceRepository(container: container)
        self.defaults = defaults
        self.useSystemKeychain = useSystemKeychain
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
        let storedWxDBToken = useSystemKeychain ? KeychainSecretStore.load(account: Self.wxDBAPITokenAccount) : nil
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
            localDecisionModel: defaults.string(forKey: DefaultsKey.localDecisionModel) ?? AIRuntimePreferences.defaultLocal.localDecisionModel,
            remoteBackfillEnabled: defaults.bool(forKey: DefaultsKey.remoteEnabled),
            remoteBaseURLString: defaults.string(forKey: DefaultsKey.remoteBaseURL) ?? "",
            remoteModel: defaults.string(forKey: DefaultsKey.remoteModel) ?? "",
            remoteConcurrency: defaults.object(forKey: DefaultsKey.remoteConcurrency) as? Int ?? 4
        )
        self.aiPreferences = loadedPrefs
        self.isPaused = defaults.bool(forKey: DefaultsKey.paused)

        let storedKey = useSystemKeychain ? KeychainSecretStore.load(account: Self.remoteAPIKeyAccount) : nil
        self.hasStoredRemoteAPIKey = (storedKey?.isEmpty == false)

        self.oneTimeBackfillCompletedAt = try? sourceRepo.readKV(String.self, key: Self.oneTimeBackfillCompletedKVKey)

        let chatQueue = InferenceQueue(maxConcurrency: loadedPrefs.effectiveChatConcurrency)
        let decisionQueue = InferenceQueue(maxConcurrency: 2)

        if let transport {
            self.omlxClient = nil
            self.localDecisionClient = nil
            self.localDecisionAvailable.withLock { $0 = (decisionTransport != nil) }
            self.orchestrator = PipelineOrchestrator(
                offerRepository: offerRepo,
                sourceRepository: sourceRepo,
                attachmentStore: attachmentStore,
                transport: transport,
                decisionTransport: decisionTransport,
                queue: chatQueue,
                decisionQueue: decisionQueue
            )
        } else {
            let client = OMLXClient(config: loadedPrefs.resolvedEndpointConfig(remoteAPIKey: storedKey))
            let decisionClient = OMLXClient(config: loadedPrefs.resolvedLocalDecisionConfig() ?? .defaultLocalOMLX)
            let decisionFlag = self.localDecisionAvailable
            self.omlxClient = client
            self.localDecisionClient = decisionClient
            self.orchestrator = PipelineOrchestrator(
                offerRepository: offerRepo,
                sourceRepository: sourceRepo,
                attachmentStore: attachmentStore,
                transport: client,
                decisionTransportProvider: {
                    if client.config.decisionModel != nil {
                        return client
                    }
                    if decisionFlag.withLock({ $0 }), decisionClient.config.decisionModel != nil {
                        return decisionClient
                    }
                    return nil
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

    // MARK: - Lifecycle & Health Probes

    public func start() async {
        guard !isStarted else { return }
        isStarted = true
        await refreshDiagnostics()
        if !isPaused {
            startMessagesMonitoringIfAuthorized()
            startWxDBPollingIfEnabled()
            await pollMessagesAndProcessPending()
            if wxDBStatus.isAvailable && !wxDBPreferences.selectedRooms.isEmpty {
                await pollWxDBAndProcessPending()
            }
        }
        await reconcileNotifications()
    }

    public func stop() {
        isStarted = false
        messagesAdapter.stopMonitoring()
        wxDBPollTask?.cancel()
        wxDBPollTask = nil
        oneTimeBackfillTask?.cancel()
        oneTimeBackfillTask = nil
    }

    public func refreshDiagnostics() async {
        messagesPermission = messagesAdapter.checkPermission()
        wxDBStatus = await wxDBAdapter.probeStatus()
        if let omlxClient {
            aiHealth = await omlxClient.probeHealth()
        } else {
            aiHealth = .ready(loadedModels: [aiPreferences.localChatModel])
        }
        if let localDecisionClient {
            let decHealth = await localDecisionClient.probeDecisionHealth()
            localDecisionHealth = decHealth
            localDecisionAvailable.withLock { $0 = decHealth.isReady }
        } else {
            let injectedReady = localDecisionAvailable.withLock { $0 }
            localDecisionHealth = injectedReady
                ? .ready(loadedModels: [aiPreferences.localDecisionModel])
                : .offline(reason: "decision_transport_not_injected")
        }
        await refreshNotificationAuthorizationStatus()
    }

    public func refreshNotificationAuthorizationStatus() async {
        guard Bundle.main.bundleURL.pathExtension == "app" else {
            notificationAuthStatus = .notDetermined
            return
        }
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        notificationAuthStatus = settings.authorizationStatus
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

    public func saveAIPreferences(_ next: AIRuntimePreferences, newRemoteAPIKey: String? = nil) async {
        aiPreferences = next
        defaults.set(next.localBaseURLString, forKey: DefaultsKey.localBaseURL)
        defaults.set(next.localChatModel, forKey: DefaultsKey.localChatModel)
        defaults.set(next.localDecisionModel, forKey: DefaultsKey.localDecisionModel)
        defaults.set(next.remoteBackfillEnabled, forKey: DefaultsKey.remoteEnabled)
        defaults.set(next.remoteBaseURLString, forKey: DefaultsKey.remoteBaseURL)
        defaults.set(next.remoteModel, forKey: DefaultsKey.remoteModel)
        defaults.set(next.remoteConcurrency, forKey: DefaultsKey.remoteConcurrency)

        if let newRemoteAPIKey, useSystemKeychain {
            KeychainSecretStore.save(newRemoteAPIKey, account: Self.remoteAPIKeyAccount)
        }
        let key = useSystemKeychain ? KeychainSecretStore.load(account: Self.remoteAPIKeyAccount) : newRemoteAPIKey
        hasStoredRemoteAPIKey = (key?.isEmpty == false)

        if let omlxClient {
            omlxClient.config = next.resolvedEndpointConfig(remoteAPIKey: key)
            aiHealth = await omlxClient.probeHealth()
        }
        if let localDecisionClient {
            if let decCfg = next.resolvedLocalDecisionConfig() {
                localDecisionClient.config = decCfg
                let decHealth = await localDecisionClient.probeDecisionHealth()
                localDecisionHealth = decHealth
                localDecisionAvailable.withLock { $0 = decHealth.isReady }
            } else {
                localDecisionHealth = .offline(reason: "decision_model_unconfigured")
                localDecisionAvailable.withLock { $0 = false }
            }
        }
        await orchestrator.setChatConcurrency(next.effectiveChatConcurrency)

        if next.isRemoteBackfillActive {
            let gateSuffix = localDecisionHealth.isReady ? "（联动本机 \(next.localDecisionModel) 初筛）" : "（纯远程模式）"
            lastRuntimeNote = "已切换至临时远程回扫端点 · 并发 \(next.effectiveChatConcurrency)\(gateSuffix)"
        } else {
            lastRuntimeNote = "已应用本机 oMLX 配置"
        }
    }

    public func clearRemoteAPIKey() async {
        if useSystemKeychain {
            KeychainSecretStore.delete(account: Self.remoteAPIKeyAccount)
        }
        hasStoredRemoteAPIKey = false
        await saveAIPreferences(aiPreferences, newRemoteAPIKey: nil)
    }

    // MARK: - wx-db Configuration, Room Selection & Sync

    public func saveWxDBPreferences(_ next: WxDBRuntimePreferences, newAPIToken: String? = nil) async {
        wxDBPreferences = next
        defaults.set(next.enabled, forKey: DefaultsKey.wxdbEnabled)
        defaults.set(next.baseURLString, forKey: DefaultsKey.wxdbBaseURL)
        if let encoded = try? JSONEncoder().encode(next.selectedRooms) {
            defaults.set(encoded, forKey: DefaultsKey.wxdbSelectedRooms)
        }

        if let newAPIToken, useSystemKeychain {
            KeychainSecretStore.save(newAPIToken, account: Self.wxDBAPITokenAccount)
        }
        let token = useSystemKeychain ? KeychainSecretStore.load(account: Self.wxDBAPITokenAccount) : newAPIToken
        hasStoredWxDBToken = (token?.isEmpty == false)

        wxDBAdapter.config = next.resolvedConfig(apiToken: token)
        wxDBStatus = await wxDBAdapter.probeStatus()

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
        if useSystemKeychain {
            KeychainSecretStore.delete(account: Self.wxDBAPITokenAccount)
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

    public func resolveWxDBContextURL(for source: SourceRecord) async -> URL? {
        await wxDBAdapter.resolveContextWebURL(for: source)
    }

    private func startWxDBPollingIfEnabled() {
        wxDBPollTask?.cancel()
        wxDBPollTask = nil
        guard wxDBPreferences.enabled, !isPaused else { return }
        wxDBPollTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                guard !Task.isCancelled, let self, !self.isPaused, self.wxDBPreferences.enabled else { continue }
                await self.pollWxDBAndProcessPending()
            }
        }
    }

    public func pollWxDBAndProcessPending() async {
        guard !isSyncingWxDB, wxDBPreferences.enabled else { return }
        guard !wxDBPreferences.selectedRooms.isEmpty else {
            lastRuntimeNote = "尚未在设置中选择要采集的微信群聊或公众号"
            return
        }
        isSyncingWxDB = true
        defer { isSyncingWxDB = false }
        do {
            let page = try await wxDBAdapter.pollLive(limit: 100)
            wxDBStatus = await wxDBAdapter.probeStatus()
            if !page.capturedSources.isEmpty {
                lastRuntimeNote = "wx-db 已捕获 \(page.capturedSources.count) 条微信来源"
                onDataChanged?()
            } else {
                lastRuntimeNote = "wx-db 已同步，暂无新微信消息"
            }
        } catch {
            wxDBStatus = (error as? WxDBClientError) == .unauthorized
                ? .unauthorized
                : .unavailable(reason: error.localizedDescription)
            lastRuntimeNote = "wx-db 同步失败：\(error.localizedDescription)"
        }
        await processPendingQueue()
    }

    @discardableResult
    public func stepWxDBBackfill(pageSize: Int = 100) async -> Int {
        guard !isRunningWxDBBackfill, wxDBPreferences.enabled else { return 0 }
        guard !wxDBPreferences.selectedRooms.isEmpty else {
            lastRuntimeNote = "请先在设置中勾选要回扫的微信群聊或公众号"
            return 0
        }
        isRunningWxDBBackfill = true
        defer { isRunningWxDBBackfill = false }
        do {
            let page = try await wxDBAdapter.stepBackfill(pageSize: pageSize)
            onDataChanged?()
            await processPendingQueue(priority: .backfill)
            lastRuntimeNote = page.reachedEnd
                ? "已选微信会话历史回扫已完成"
                : "本批回扫捕获 \(page.capturedSources.count) 条历史微信消息"
            return page.capturedSources.count
        } catch {
            lastRuntimeNote = "微信历史回扫失败：\(error.localizedDescription)"
            return 0
        }
    }

    // MARK: - Live Messages Monitoring & Historical Backfill

    private func startMessagesMonitoringIfAuthorized() {
        guard messagesPermission == .authorized else { return }
        messagesAdapter.startMonitoring { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, !self.isPaused else { return }
                await self.pollMessagesAndProcessPending()
            }
        }
    }

    public func pollMessagesAndProcessPending() async {
        guard !isScanningMessages else { return }
        messagesPermission = messagesAdapter.checkPermission()
        if messagesPermission == .authorized {
            isScanningMessages = true
            defer { isScanningMessages = false }
            do {
                let page = try await messagesAdapter.pollLive(limit: 100)
                if !page.capturedSources.isEmpty {
                    lastRuntimeNote = "已捕获 \(page.capturedSources.count) 条新短信"
                    onDataChanged?()
                }
            } catch {
                lastRuntimeNote = "读取短信失败：\(error.localizedDescription)"
            }
        }
        await processPendingQueue()
    }

    public func stepHistoricalBackfill(pageSize: Int = 50) async -> Int {
        guard !isRunningBackfill else { return 0 }
        messagesPermission = messagesAdapter.checkPermission()
        guard messagesPermission == .authorized else {
            lastRuntimeNote = "尚未授予完全磁盘访问权限，无法回扫历史短信"
            return 0
        }
        isRunningBackfill = true
        defer { isRunningBackfill = false }
        do {
            let page = try await messagesAdapter.stepBackfill(pageSize: pageSize)
            onDataChanged?()
            await processPendingQueue(priority: .backfill)
            lastRuntimeNote = page.reachedEnd
                ? "历史短信回扫已完成"
                : "本批回扫捕获 \(page.capturedSources.count) 条历史短信"
            return page.capturedSources.count
        } catch {
            lastRuntimeNote = "历史回扫失败：\(error.localizedDescription)"
            return 0
        }
    }

    // MARK: - One-Time Initial Full Backfill (All SMS + 60-Day Selected Groups + 1-Year Official Accounts)

    public func startOneTimeInitialBackfill(
        weChatGroupLookbackDays: Int = 60,
        weChatOfficialLookbackDays: Int = 365
    ) {
        guard !oneTimeBackfill.isRunning else { return }
        oneTimeBackfillTask?.cancel()
        oneTimeBackfillTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.runOneTimeInitialBackfill(
                weChatGroupLookbackDays: weChatGroupLookbackDays,
                weChatOfficialLookbackDays: weChatOfficialLookbackDays
            )
            self.oneTimeBackfillTask = nil
        }
    }

    public func cancelOneTimeInitialBackfill() {
        oneTimeBackfillTask?.cancel()
        oneTimeBackfillTask = nil
    }

    @discardableResult
    public func runOneTimeInitialBackfill(
        weChatGroupLookbackDays: Int = 60,
        weChatOfficialLookbackDays: Int = 365
    ) async -> OneTimeBackfillState {
        guard !oneTimeBackfill.isRunning else { return oneTimeBackfill }
        guard !isPaused else {
            lastRuntimeNote = "本机识别已暂停，请先恢复识别再开始一次性回扫"
            return oneTimeBackfill
        }

        // Enter running state immediately so the UI reflects start feedback before network probes return.
        var preparing = OneTimeBackfillState()
        preparing.phase = .preparing
        preparing.startedAt = Date()
        oneTimeBackfill = preparing
        lastRuntimeNote = "正在检查模型与数据源连接…"

        await refreshDiagnostics()
        if Task.isCancelled {
            oneTimeBackfill.phase = .cancelled
            oneTimeBackfill.finishedAt = Date()
            return oneTimeBackfill
        }
        guard aiHealth.isReady else {
            var failed = OneTimeBackfillState()
            failed.phase = .failed
            failed.errorMessage = "AI 模型端点未就绪，请先检查连接"
            oneTimeBackfill = failed
            lastRuntimeNote = failed.errorMessage!
            return failed
        }

        let hasSMS = (messagesPermission == .authorized)
        let hasWeChat = wxDBPreferences.enabled && !wxDBPreferences.selectedRooms.isEmpty && wxDBStatus.isAvailable
        guard hasSMS || hasWeChat else {
            var failed = OneTimeBackfillState()
            failed.phase = .failed
            failed.errorMessage = "没有可用的回扫数据源（请授权短信或启用 wx-db 并勾选微信群聊/公众号）"
            oneTimeBackfill = failed
            lastRuntimeNote = failed.errorMessage!
            return failed
        }

        let chatConcurrency = aiPreferences.effectiveChatConcurrency
        await orchestrator.setChatConcurrency(chatConcurrency)
        let usingHybridDecisionGate = localDecisionAvailable.withLock { $0 }
        let endpointLabel = aiPreferences.isRemoteBackfillActive
            ? "\(aiPreferences.remoteModel)（批量\(BatchGateCodec.defaultBatchSize)条初筛 · 并发 \(chatConcurrency)）"
            : "\(aiPreferences.localChatModel)（本机并发 \(chatConcurrency)）"

        var state = OneTimeBackfillState()
        state.phase = hasSMS ? .capturingSMS : .capturingWeChat
        state.usingLocalDecisionGate = usingHybridDecisionGate
        state.activeChatEndpointLabel = endpointLabel
        state.startedAt = Date()
        oneTimeBackfill = state
        isRunningBackfill = true
        isRunningWxDBBackfill = hasWeChat
        defer {
            isRunningBackfill = false
            isRunningWxDBBackfill = false
        }

        // Phase 1A: Pull ALL historical SMS from chat.db (no date cutoff).
        if hasSMS {
            oneTimeBackfill.phase = .capturingSMS
            lastRuntimeNote = "正在拉取全部历史短信…"
            do {
                while !Task.isCancelled && !isPaused {
                    let page = try await messagesAdapter.stepBackfill(pageSize: 200)
                    oneTimeBackfill.smsCaptured += page.capturedSources.count
                    if page.reachedEnd || page.rawRowCount == 0 {
                        break
                    }
                }
            } catch {
                oneTimeBackfill.phase = .failed
                oneTimeBackfill.finishedAt = Date()
                oneTimeBackfill.errorMessage = "拉取历史短信失败：\(error.localizedDescription)"
                lastRuntimeNote = oneTimeBackfill.errorMessage!
                return oneTimeBackfill
            }
        }

        if Task.isCancelled || isPaused {
            oneTimeBackfill.phase = .cancelled
            oneTimeBackfill.finishedAt = Date()
            lastRuntimeNote = "一次性回扫已暂停，下次可从断点继续"
            onDataChanged?()
            return oneTimeBackfill
        }

        // Phase 1B: Pull recent 60 days of selected WeChat groups + recent 1 year of official accounts from wx-db.
        if hasWeChat {
            oneTimeBackfill.phase = .capturingWeChat
            lastRuntimeNote = "正在拉取近 \(weChatGroupLookbackDays) 天微信群聊与近一年公众号…"
            let now = Date()
            let groupCutoffTs = Int64(now.addingTimeInterval(-Double(max(1, weChatGroupLookbackDays)) * 86_400).timeIntervalSince1970)
            let bizCutoffTs = Int64(now.addingTimeInterval(-Double(max(1, weChatOfficialLookbackDays)) * 86_400).timeIntervalSince1970)
            do {
                while !Task.isCancelled && !isPaused {
                    let page = try await wxDBAdapter.stepBackfill(
                        pageSize: 200,
                        groupMinTimestamp: groupCutoffTs,
                        bizMinTimestamp: bizCutoffTs
                    )
                    oneTimeBackfill.weChatCaptured += page.capturedSources.count
                    if page.reachedEnd || page.rawRowCount == 0 {
                        break
                    }
                }
            } catch {
                // Non-fatal: keep already-captured SMS/WeChat rows moving into Phase 2 AI recognition.
                oneTimeBackfill.errorMessage = "部分微信历史拉取失败（将继续识别已拉取消息）：\(error.localizedDescription)"
                lastRuntimeNote = oneTimeBackfill.errorMessage!
                onDataChanged?()
            }
        }

        onDataChanged?()

        if Task.isCancelled || isPaused {
            oneTimeBackfill.phase = .cancelled
            oneTimeBackfill.finishedAt = Date()
            lastRuntimeNote = "一次性回扫已暂停，下次可从断点继续"
            return oneTimeBackfill
        }

        // Phase 2: Concurrently drain ALL pending sources with bounded worker pool.
        oneTimeBackfill.phase = .processingAI
        while isProcessingQueue && !Task.isCancelled && !isPaused {
            try? await Task.sleep(for: .milliseconds(100))
        }
        guard !Task.isCancelled && !isPaused else {
            oneTimeBackfill.phase = .cancelled
            oneTimeBackfill.finishedAt = Date()
            return oneTimeBackfill
        }
        isProcessingQueue = true
        defer { isProcessingQueue = false }

        let initialStats = (try? sourceRepo.fetchSourceStats())
        let initialPending = max(initialStats?.discoverPending ?? 0, initialStats?.factPending ?? 0)
        oneTimeBackfill.totalPendingAtStart = initialPending
        oneTimeBackfill.remainingPending = initialPending
        lastRuntimeNote = "正在并发回扫识别（共 \(initialPending) 条待处理）…"

        let useRemoteBatchGate = aiPreferences.isRemoteBackfillActive
        let workerLimit = useRemoteBatchGate ? max(1, chatConcurrency) : chatConcurrency
        let batchLimit = useRemoteBatchGate ? max(160, chatConcurrency * BatchGateCodec.defaultBatchSize * 2) : max(40, workerLimit * 4)
        let orchestrator = self.orchestrator
        var attemptedIds: Set<String> = []
        var lastUIRefresh = Date()
        var hasContentDeltaSinceRefresh = false

        do {
            while !Task.isCancelled && !isPaused {
                let batch = try sourceRepo.fetchPendingSources(limit: batchLimit)
                    .filter { !attemptedIds.contains($0.id) }
                guard !batch.isEmpty else { break }

                for src in batch {
                    attemptedIds.insert(src.id)
                }

                // Step A: Zero-AI instant bypass for trivial WeChat group emoji/short chit-chat in a single SQLite txn.
                var trivialTargets: [(id: String, expectedRevision: Int)] = []
                var nonTrivial: [SourceRecord] = []
                nonTrivial.reserveCapacity(batch.count)
                for src in batch {
                    if TrivialGroupNoiseFilter.shouldSkipZeroAI(src) {
                        trivialTargets.append((src.id, src.revision))
                    } else {
                        nonTrivial.append(src)
                    }
                }
                if !trivialTargets.isEmpty {
                    let skippedCount = try sourceRepo.markSourcesDoneBatch(trivialTargets)
                    oneTimeBackfill.processedCount += skippedCount
                    oneTimeBackfill.remainingPending = max(0, oneTimeBackfill.remainingPending - skippedCount)
                }

                // Step B: When running one-time remote backfill (e.g. LAN 4090), screen text-only sources in
                // concurrent 20-message batches (~28+ msg/s vs ~0.76 msg/s single-sequence local decision API).
                var workItems: [(source: SourceRecord, gate: JointGateDecision?)] = []
                if useRemoteBatchGate {
                    let textOnly = nonTrivial.filter { $0.assetHashes.isEmpty && $0.attachmentRetryAttempts == 0 }
                    let withMedia = nonTrivial.filter { !$0.assetHashes.isEmpty || $0.attachmentRetryAttempts > 0 }

                    let chunks = BatchGateCodec.makeChunks(from: textOnly)
                    var batchDecisions: [String: JointGateDecision] = [:]
                    if !chunks.isEmpty {
                        await withTaskGroup(of: [String: JointGateDecision].self) { group in
                            var chunkIter = chunks.makeIterator()
                            var inFlight = 0
                            while inFlight < workerLimit, !Task.isCancelled, !isPaused, let chunk = chunkIter.next() {
                                inFlight += 1
                                group.addTask {
                                    await orchestrator.runBatchGate(for: chunk, priority: .backfill)
                                }
                            }
                            while let partial = await group.next() {
                                inFlight -= 1
                                for (k, v) in partial { batchDecisions[k] = v }
                                if !Task.isCancelled, !isPaused, let chunk = chunkIter.next() {
                                    inFlight += 1
                                    group.addTask {
                                        await orchestrator.runBatchGate(for: chunk, priority: .backfill)
                                    }
                                }
                            }
                        }
                    }

                    var gatedNoiseTargets: [(id: String, expectedRevision: Int)] = []
                    for src in textOnly {
                        if let decision = batchDecisions[src.id] {
                            let forcedFact = TrivialGroupNoiseFilter.shouldForceFactGatePass(src)
                            let effectiveHasFact = (src.kind == .wxGroup) ? false : (decision.hasFact || forcedFact)
                            if !decision.hasOffer && !effectiveHasFact {
                                gatedNoiseTargets.append((src.id, src.revision))
                            } else {
                                let normalized = JointGateDecision(
                                    hasOffer: decision.hasOffer,
                                    offerProbability: decision.offerProbability,
                                    hasFact: effectiveHasFact,
                                    factProbability: effectiveHasFact ? max(decision.factProbability, forcedFact ? 1.0 : 0.0) : 0.0
                                )
                                workItems.append((src, normalized))
                            }
                        } else {
                            // Missing from batch response -> fail-open.
                            workItems.append((src, nil))
                        }
                    }
                    if !gatedNoiseTargets.isEmpty {
                        let gatedCount = try sourceRepo.markSourcesDoneBatch(gatedNoiseTargets)
                        oneTimeBackfill.processedCount += gatedCount
                        oneTimeBackfill.remainingPending = max(0, oneTimeBackfill.remainingPending - gatedCount)
                    }
                    for src in withMedia {
                        workItems.append((src, nil))
                    }
                } else {
                    workItems = nonTrivial.map { ($0, nil) }
                }

                guard !Task.isCancelled && !isPaused else { break }

                if !workItems.isEmpty {
                    await withTaskGroup(of: Result<SourceProcessingOutcome, Error>.self) { group in
                        var iterator = workItems.makeIterator()
                        var inFlight = 0

                        while inFlight < workerLimit, !Task.isCancelled, !isPaused, let next = iterator.next() {
                            inFlight += 1
                            group.addTask {
                                do {
                                    let outcome = try await orchestrator.processSource(
                                        next.source,
                                        priority: .backfill,
                                        precomputedGate: next.gate
                                    )
                                    return .success(outcome)
                                } catch {
                                    return .failure(error)
                                }
                            }
                        }

                        while let result = await group.next() {
                            inFlight -= 1
                            oneTimeBackfill.processedCount += 1
                            oneTimeBackfill.remainingPending = max(0, oneTimeBackfill.remainingPending - 1)
                            switch result {
                            case .success(let outcome):
                                let offerDelta = outcome.discoveredOfferIds.count + outcome.mergedIntoOfferIds.count
                                let factDelta = outcome.factsApplied + outcome.pendingFactsQueued
                                oneTimeBackfill.offersDiscovered += outcome.discoveredOfferIds.count
                                oneTimeBackfill.factsApplied += factDelta
                                if offerDelta > 0 || factDelta > 0 {
                                    hasContentDeltaSinceRefresh = true
                                }
                            case .failure:
                                oneTimeBackfill.failedCount += 1
                            }

                            let now = Date()
                            if now.timeIntervalSince(lastUIRefresh) >= 2.5 {
                                lastUIRefresh = now
                                if hasContentDeltaSinceRefresh {
                                    hasContentDeltaSinceRefresh = false
                                    onDataChanged?()
                                } else {
                                    onStatsChanged?()
                                }
                            }

                            if !Task.isCancelled && !isPaused, let next = iterator.next() {
                                inFlight += 1
                                group.addTask {
                                    do {
                                        let outcome = try await orchestrator.processSource(
                                            next.source,
                                            priority: .backfill,
                                            precomputedGate: next.gate
                                        )
                                        return .success(outcome)
                                    } catch {
                                        return .failure(error)
                                    }
                                }
                            }
                        }
                    }
                } else {
                    let now = Date()
                    if now.timeIntervalSince(lastUIRefresh) >= 2.0 {
                        lastUIRefresh = now
                        onStatsChanged?()
                    }
                }
            }
        } catch {
            oneTimeBackfill.phase = .failed
            oneTimeBackfill.finishedAt = Date()
            oneTimeBackfill.errorMessage = "回扫识别队列读取失败：\(error.localizedDescription)"
            lastRuntimeNote = oneTimeBackfill.errorMessage!
            onDataChanged?()
            return oneTimeBackfill
        }

        if Task.isCancelled || isPaused {
            oneTimeBackfill.phase = .cancelled
            oneTimeBackfill.finishedAt = Date()
            lastRuntimeNote = "一次性回扫已暂停（已完成 \(oneTimeBackfill.processedCount) 条），下次可继续恢复"
            onDataChanged?()
            return oneTimeBackfill
        }

        // Clean completion: record one-time marker and automatically restore local oMLX steady-state mode.
        let completedISO = ISO8601Timestamp.string()
        try? sourceRepo.writeKV(completedISO, key: Self.oneTimeBackfillCompletedKVKey, now: completedISO)
        oneTimeBackfillCompletedAt = completedISO
        oneTimeBackfill.phase = .completed
        oneTimeBackfill.remainingPending = 0
        oneTimeBackfill.finishedAt = Date()

        let switchedBackToLocal = aiPreferences.remoteBackfillEnabled
        if switchedBackToLocal {
            var localPrefs = aiPreferences
            localPrefs.remoteBackfillEnabled = false
            await saveAIPreferences(localPrefs, newRemoteAPIKey: nil)
        }

        lastRuntimeNote = "一次性全量回扫完成：识别 \(oneTimeBackfill.processedCount) 条，发现 \(oneTimeBackfill.offersDiscovered) 条活动、\(oneTimeBackfill.factsApplied) 条权益\(switchedBackToLocal ? "，已自动切回本机 oMLX" : "")"
        onDataChanged?()
        await reconcileNotifications()
        return oneTimeBackfill
    }

    public func processPendingQueue(priority: InferencePriority = .live, limit: Int = 20) async {
        guard !isPaused, !isProcessingQueue, !oneTimeBackfill.isRunning else { return }
        if let omlxClient {
            let health = await omlxClient.probeHealth()
            aiHealth = health
            guard health.isReady else { return }
        }
        isProcessingQueue = true
        defer { isProcessingQueue = false }
        do {
            let useRemoteBatchGate = aiPreferences.isRemoteBackfillActive
            let chatConcurrency = aiPreferences.effectiveChatConcurrency
            await orchestrator.setChatConcurrency(chatConcurrency)
            let fetchLimit = useRemoteBatchGate ? max(limit, chatConcurrency * BatchGateCodec.defaultBatchSize) : limit
            let pending = try sourceRepo.fetchPendingSources(limit: fetchLimit)
            guard !pending.isEmpty else { return }

            let workerLimit = max(1, chatConcurrency)
            let orchestrator = self.orchestrator
            var processedCount = 0

            // Step A: Zero-AI instant bypass for trivial WeChat group noise and routine bank bill/transaction SMS.
            var trivialTargets: [(id: String, expectedRevision: Int)] = []
            var nonTrivial: [SourceRecord] = []
            nonTrivial.reserveCapacity(pending.count)
            for src in pending {
                if TrivialGroupNoiseFilter.shouldSkip(src) || TrivialGroupNoiseFilter.shouldSkipRoutineBankSMS(src) {
                    trivialTargets.append((src.id, src.revision))
                } else {
                    nonTrivial.append(src)
                }
            }
            if !trivialTargets.isEmpty {
                processedCount += try sourceRepo.markSourcesDoneBatch(trivialTargets)
                onStatsChanged?()
            }

            // Step B: When temporary remote backfill API is active, batch-20 screen text-only sources on the
            // remote GPU instead of stalling on single-sequence local oMLX Decision API.
            var workItems: [(source: SourceRecord, gate: JointGateDecision?)] = []
            if useRemoteBatchGate {
                let textOnly = nonTrivial.filter { $0.assetHashes.isEmpty && $0.attachmentRetryAttempts == 0 }
                let withMedia = nonTrivial.filter { !$0.assetHashes.isEmpty || $0.attachmentRetryAttempts > 0 }
                let chunks = BatchGateCodec.makeChunks(from: textOnly)
                var batchDecisions: [String: JointGateDecision] = [:]
                if !chunks.isEmpty {
                    await withTaskGroup(of: [String: JointGateDecision].self) { group in
                        var chunkIter = chunks.makeIterator()
                        var inFlight = 0
                        while inFlight < workerLimit, !isPaused, !Task.isCancelled, let chunk = chunkIter.next() {
                            inFlight += 1
                            group.addTask {
                                await orchestrator.runBatchGate(for: chunk, priority: priority)
                            }
                        }
                        while let partial = await group.next() {
                            inFlight -= 1
                            for (k, v) in partial { batchDecisions[k] = v }
                            if !isPaused, !Task.isCancelled, let chunk = chunkIter.next() {
                                inFlight += 1
                                group.addTask {
                                    await orchestrator.runBatchGate(for: chunk, priority: priority)
                                }
                            }
                        }
                    }
                }
                var gatedNoiseTargets: [(id: String, expectedRevision: Int)] = []
                for src in textOnly {
                    if let decision = batchDecisions[src.id] {
                        let effectiveHasFact = (src.kind == .wxGroup) ? false : decision.hasFact
                        if !decision.hasOffer && !effectiveHasFact {
                            gatedNoiseTargets.append((src.id, src.revision))
                        } else {
                            let normalized = JointGateDecision(
                                hasOffer: decision.hasOffer,
                                offerProbability: decision.offerProbability,
                                hasFact: effectiveHasFact,
                                factProbability: effectiveHasFact ? decision.factProbability : 0.0
                            )
                            workItems.append((src, normalized))
                        }
                    } else {
                        workItems.append((src, nil))
                    }
                }
                if !gatedNoiseTargets.isEmpty {
                    processedCount += try sourceRepo.markSourcesDoneBatch(gatedNoiseTargets)
                    onStatsChanged?()
                }
                for src in withMedia {
                    workItems.append((src, nil))
                }
            } else {
                workItems = nonTrivial.map { ($0, nil) }
            }

            var hasAnyContentDelta = false
            if !workItems.isEmpty {
                var lastUIRefresh = Date()
                var hasDeltaSinceRefresh = false
                await withTaskGroup(of: Bool.self) { group in
                    var iterator = workItems.makeIterator()
                    var inFlight = 0
                    while inFlight < workerLimit, !isPaused, !Task.isCancelled, let next = iterator.next() {
                        inFlight += 1
                        group.addTask {
                            guard let outcome = try? await orchestrator.processSource(
                                next.source,
                                priority: priority,
                                precomputedGate: next.gate
                            ) else { return false }
                            return !outcome.discoveredOfferIds.isEmpty
                                || !outcome.mergedIntoOfferIds.isEmpty
                                || outcome.factsApplied > 0
                                || outcome.pendingFactsQueued > 0
                        }
                    }
                    while let changed = await group.next() {
                        inFlight -= 1
                        processedCount += 1
                        if changed {
                            hasDeltaSinceRefresh = true
                            hasAnyContentDelta = true
                        }
                        let now = Date()
                        if now.timeIntervalSince(lastUIRefresh) >= 2.5 {
                            lastUIRefresh = now
                            if hasDeltaSinceRefresh {
                                hasDeltaSinceRefresh = false
                                onDataChanged?()
                            } else {
                                onStatsChanged?()
                            }
                        }
                        if !isPaused, !Task.isCancelled, let next = iterator.next() {
                            inFlight += 1
                            group.addTask {
                                guard let outcome = try? await orchestrator.processSource(
                                    next.source,
                                    priority: priority,
                                    precomputedGate: next.gate
                                ) else { return false }
                                return !outcome.discoveredOfferIds.isEmpty
                                    || !outcome.mergedIntoOfferIds.isEmpty
                                    || outcome.factsApplied > 0
                                    || outcome.pendingFactsQueued > 0
                            }
                        }
                    }
                }
            }

            if processedCount > 0 {
                lastRuntimeNote = "已完成 \(processedCount) 条来源识别"
                if hasAnyContentDelta {
                    onDataChanged?()
                    await reconcileNotifications()
                } else {
                    onStatsChanged?()
                }
            }
        } catch {
            lastRuntimeNote = "待识别队列读取失败：\(error.localizedDescription)"
        }
    }

    // MARK: - Real Manual AI Recognition (+ -> AI 识别 / ⌘I)

    public func recognizeManualInput(
        text: String,
        imageData: Data?,
        imageExtension: String = "png"
    ) async throws -> ManualAIRecognitionOutcome {
        let startedAt = Date()
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var assetHashes: [String] = []
        var storedHash: String?
        if let imageData, !imageData.isEmpty {
            let ref = try attachmentStore.store(
                data: imageData,
                ext: imageExtension,
                role: .poster,
                caption: "手动 AI 识别图片"
            )
            assetHashes.append("\(ref.sha256).\(ref.ext)")
            storedHash = ref.sha256
        }

        let nowISO = ISO8601Timestamp.string()
        let sourceID = "manual-\(UUID().uuidString.lowercased())"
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
            sourceTimezone: TimeZone.current.identifier,
            discoverStatus: .pending,
            factStatus: .pending,
            rawText: trimmed,
            blocks: blocks,
            assetHashes: assetHashes,
            createdAt: nowISO,
            updatedAt: nowISO
        )
        let saved = try sourceRepo.captureSource(source, now: nowISO)

        if let omlxClient {
            let health = await omlxClient.probeHealth()
            aiHealth = health
            guard health.isReady else {
                onDataChanged?()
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
        onDataChanged?()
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

    public func generateOnDemandSummary(for offerId: String) async throws -> OfferRecord {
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
        onDataChanged?()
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
            let summary = try await reconciler.reconcile(now: now, localTimeZone: .current)
            lastReconcileSummary = summary
            return summary
        } catch {
            return nil
        }
    }

    // MARK: - macOS System Helpers & Native File Exports

    public func openFullDiskAccessSettings() {
        #if canImport(AppKit)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
            NSWorkspace.shared.open(url)
        }
        #endif
    }

    @discardableResult
    static func saveTextFileWithPanel(
        content: String,
        suggestedFilename: String,
        fileExtension: String
    ) throws -> URL? {
        #if canImport(AppKit)
        let panel = NSSavePanel()
        panel.nameFieldStringValue = suggestedFilename
        if let utType = UTType(filenameExtension: fileExtension) {
            panel.allowedContentTypes = [utType]
        }
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        try content.write(to: url, atomically: true, encoding: .utf8)
        return url
        #else
        return nil
        #endif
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
