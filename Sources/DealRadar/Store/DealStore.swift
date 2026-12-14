import DealRadarCore
import DealRadarSync
import Foundation
import Observation
import ServiceManagement

public enum QuickImportOutcome: Sendable {
    case saved(DealItem)
    case savedMultiple(saved: [DealItem], skippedDuplicates: Int)
    case duplicate(existing: DealItem, candidate: DealItem)
    case notDeal(reason: String, candidate: DealItem)
    case failed(String)
}

public struct ToastState: Equatable, Sendable {
    public let id: UUID
    public let message: String
    public let showsUndoDelete: Bool

    public init(id: UUID = UUID(), message: String, showsUndoDelete: Bool = false) {
        self.id = id
        self.message = message
        self.showsUndoDelete = showsUndoDelete
    }
}

@Observable
@MainActor
public final class DealStore {
    // MARK: - SQL-Pushed Reactive Projections (Zero Full [DealItem] In-Memory List)

    public var dealSummaries: [DealSummaryRow] = []
    public var bucketCounts: SidebarBucketCounts = .zero
    public var sidebarIssuerCounts: [SidebarIssuerCount] = []
    public var availableRegionCounts: [RegionCountProjection] = []
    public var selectedDealDetail: DealDetailProjection?
    public var menuBarHighlights: [DealSummaryRow] = []
    public var pendingTransactionMatchProjections: [PendingTransactionMatchProjection] = []
    public var earningsSummary: CampaignEarningsSummary = .zero
    public var syncHealth: SyncHealthProjection = .empty
    public var mileageAccounts: [MileageAccount] = []
    public var activeAirlineCampaigns: [DealSummaryRow] = []
    public var recentAPIMileageGainByAccountID: [UUID: Double] = [:]
    public var recentAPISegmentGainByAccountID: [UUID: Double] = [:]
    public var directAPIEndpointCountByIssuer: [String: Int] = [:]
    public var selectedMileageAccountID: UUID?
    public var refreshingMileageAccountID: UUID?
    public var isBatchRefreshingMileage: Bool = false

    // MARK: - WeChat Local Monitoring & Target Picker State

    public var weChatConfig: WeChatSyncConfig = WeChatSyncConfig()
    public var weChatAccountCandidates: [WeChatAccountCandidate] = []
    public var weChatSessions: [WeChatSessionSummary] = []
    public var isLoadingWeChatSessions: Bool = false
    public var isWeChatPollingNow: Bool = false
    public var lastWeChatSyncAt: Date?
    public var lastWeChatSyncSummary: String?
    /// Bounded 3-minute sender text memory for live group polling so a follow-up QR image or
    /// structured card arriving in a later poll tick still inherits its parent offer description.
    var recentWeChatGroupTextsBySender: [String: [WeChatDecodedMessage]] = [:]
    public var isManualPollingNow: Bool = false
    public var lastManualPollSummary: String?
    public var isBackfillingTransactions: Bool = false
    public var lastTransactionBackfillSummary: String?

    public var scanLogs: [ScanLogEntry] = []
    public var failedScanLogs: [ScanLogEntry] = []
    public var failedScanLogsCount: Int = 0
    public var scanLogAvailableSenders: [String] = []
    public var scanLogChannelCounts: ScanLogChannelCounts = .zero
    public var failedScanLogChannelCounts: ScanLogChannelCounts = .zero

    public var scanLogChannelFilter: ScanLogChannelFilter = .all {
        didSet {
            if oldValue != scanLogChannelFilter {
                scanLogSenderFilter = nil
                scheduleScanLogReload(debounced: false)
            }
        }
    }
    public var scanLogOutcomeFilter: ScanOutcome? {
        didSet {
            if oldValue != scanLogOutcomeFilter {
                scheduleScanLogReload(debounced: false)
            }
        }
    }
    public var scanLogSenderFilter: String? {
        didSet {
            if oldValue != scanLogSenderFilter {
                scheduleScanLogReload(debounced: false)
            }
        }
    }
    public var scanLogSearchQuery: String = "" {
        didSet {
            if oldValue != scanLogSearchQuery {
                scheduleScanLogReload(debounced: true)
            }
        }
    }
    public var settings: AppSettings = AppSettings()
    public var userCards: [UserCard] = [] {
        didSet {
            if onlyMyCardIssuers && oldValue != userCards {
                restartDealSummariesObservation(debounced: false)
            }
        }
    }

    // MARK: - Query & Selection State

    public var selectedDestination: SidebarDestination = .pendingRewards {
        didSet {
            if oldValue != selectedDestination {
                restartDealSummariesObservation(debounced: false)
                syncSelectionWithFilteredList()
            }
        }
    }
    public var selectedDealID: UUID? {
        didSet {
            if oldValue != selectedDealID {
                restartSelectedDealDetailObservation()
            }
        }
    }
    public var selectedLogID: UUID?
    public var searchQuery: String = "" {
        didSet {
            if oldValue != searchQuery {
                restartDealSummariesObservation(debounced: true)
            }
        }
    }
    private static let sortOrderKey = "com.dealradar.macos.sortOrder"
    public var sortOrder: DealSortOrder = SortOrderStore.load(key: DealStore.sortOrderKey) {
        didSet {
            if oldValue != sortOrder {
                SortOrderStore.save(sortOrder, key: Self.sortOrderKey)
                restartDealSummariesObservation(debounced: false)
                restartMenuBarHighlightsObservation()
            }
        }
    }
    private static let regionFilterPrefix = "com.dealradar.macos.regionFilter"
    private static let onlyMyCardIssuersKey = "com.dealradar.macos.onlyMyCardIssuers"

    public var sourceFilter: DealSourceFilter? {
        didSet {
            if oldValue != sourceFilter {
                restartDealSummariesObservation(debounced: false)
            }
        }
    }
    public var regionFilter: DealRegionFilter = RegionFilterStore.load(prefix: DealStore.regionFilterPrefix) {
        didSet {
            if oldValue != regionFilter {
                RegionFilterStore.save(regionFilter, prefix: Self.regionFilterPrefix)
                restartDealSummariesObservation(debounced: false)
            }
        }
    }
    public var onlyMyCardIssuers: Bool = UserDefaults.standard.bool(forKey: DealStore.onlyMyCardIssuersKey) {
        didSet {
            if oldValue != onlyMyCardIssuers {
                UserDefaults.standard.set(onlyMyCardIssuers, forKey: Self.onlyMyCardIssuersKey)
                restartDealSummariesObservation(debounced: false)
            }
        }
    }

    public var myCardBankIssuers: Set<String> {
        Set(
            userCards
                .filter(\.isActive)
                .map { IssuerRegistry.canonicalName(for: $0.issuerName) }
                .filter { !$0.isEmpty }
        )
    }
    public var offerKindFilter: OfferKind? {
        didSet {
            if oldValue != offerKindFilter {
                restartDealSummariesObservation(debounced: false)
            }
        }
    }
    public var hideCompletedInOverview: Bool = false {
        didSet {
            if oldValue != hideCompletedInOverview {
                restartDealSummariesObservation(debounced: false)
            }
        }
    }

    public var permissionStatus: MessagesPermissionStatus = .denied
    public var appleAIStatus: AppleAIAvailabilityStatus = .unavailable(reason: "正在检测…")
    public var applePCCAvailable: Bool = false
    public var cloudKitSyncStatus: CloudKitSyncStatus = .idle
    public var webDAVSyncStatus: CloudKitSyncStatus = .idle

    public var scanProgress: ScanProgress?
    public var globalErrorBanner: String?
    public var isFDABannerDismissed: Bool = false
    public var toast: ToastState?
    public var toastMessage: String? { toast?.message }
    public var recentlyDeletedDeal: DealItem?
    public var reanalyzingDealID: UUID?
    public var pendingUndoDeal: (id: UUID, previous: DealItem)?

    public var showQuickImportSheet: Bool = false
    public var quickImportInitialText: String = ""
    public var quickImportInitialImageURLs: [URL] = []
    public var showRescanSheet: Bool = false
    public var showOnboardingSheet: Bool = false

    public let repository: DealRepository
    public let transactionIngestion: TransactionIngestionService
    public let messagesReader: MessagesReaderService
    public let weChatReader: WeChatDatabaseReader = WeChatDatabaseReader()
    public let aiPipeline: any OfferAIPipeline
    public let notifications: NotificationService
    public let syncCoordinator: CloudKitSyncCoordinator
    public let webDAVSyncCoordinator: WebDAVSyncCoordinator

    var batchScanTask: Task<Void, Never>?
    var isMonitoringPollActive = false
    var toastClearTask: Task<Void, Never>?

    private var notificationSubscriberTask: Task<Void, Never>?
    private var summariesObservationTask: Task<Void, Never>?
    private var bucketObservationTask: Task<Void, Never>?
    private var issuerObservationTask: Task<Void, Never>?
    private var regionCountsObservationTask: Task<Void, Never>?
    private var scanLogReloadTask: Task<Void, Never>?
    private var detailObservationTask: Task<Void, Never>?
    private var menuBarObservationTask: Task<Void, Never>?
    private var pendingMatchesObservationTask: Task<Void, Never>?
    private var earningsObservationTask: Task<Void, Never>?
    private var syncHealthObservationTask: Task<Void, Never>?
    private var mileageObservationTask: Task<Void, Never>?
    private var hasLoadedAirlineCredentialCache = false
    private var lastObservedMileageIssuers: Set<String> = []
    private var airlineCampaignsObservationTask: Task<Void, Never>?
    var mileageAutoRefreshTask: Task<Void, Never>?
    private var cloudKitStartTask: Task<Void, Never>?
    var weChatWatcherTask: Task<Void, Never>?
    var weChatWatcherGeneration: UInt64 = 0
    var weChatAutoRetryCounts: [String: Int] = [:]
    private var dayChangedObserver: NSObjectProtocol?

    public init(
        repository: DealRepository? = nil,
        messagesReader: MessagesReaderService = MessagesReaderService(),
        aiPipeline: any OfferAIPipeline,
        notifications: NotificationService = NotificationService()
    ) {
        if let repository {
            self.repository = repository
        } else {
            do {
                self.repository = try DealRepository()
            } catch {
                fatalError("Failed to initialize DealRadar GRDB repository: \(error)")
            }
        }
        self.transactionIngestion = TransactionIngestionService(repository: self.repository)
        self.messagesReader = messagesReader
        self.aiPipeline = aiPipeline
        self.notifications = notifications
        self.syncCoordinator = CloudKitSyncCoordinator(repository: self.repository)
        self.webDAVSyncCoordinator = WebDAVSyncCoordinator(repository: self.repository)

        self.syncCoordinator.onStatusChanged = { [weak self] newStatus in
            Task { @MainActor [weak self] in
                self?.cloudKitSyncStatus = newStatus
            }
        }
        self.webDAVSyncCoordinator.onStatusChanged = { [weak self] newStatus in
            Task { @MainActor [weak self] in
                self?.webDAVSyncStatus = newStatus
            }
        }
        self.syncCoordinator.onRemoteWeChatConfigApplied = { [weak self] syncedConfig in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.weChatConfig = syncedConfig
                self.refreshWeChatAccounts()
                if syncedConfig.monitoringEnabled && syncedConfig.hasValidDBKey && !syncedConfig.monitoredTargets.isEmpty && self.permissionStatus == .authorized {
                    self.startWeChatMonitoring(initialGapLookback: true)
                } else {
                    self.stopWeChatMonitoring()
                }
            }
        }

        // Attach automatic post-commit expiry notification reconciler.
        self.notificationSubscriberTask = DealRepositorySubscribers.startNotificationSubscriber(
            repository: self.repository,
            notifications: self.notifications
        )

        // Refresh time-sensitive observations & trigger lazy recurring rollover across midnight boundaries.
        self.dayChangedObserver = NotificationCenter.default.addObserver(
            forName: .NSCalendarDayChanged,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                await self.rolloverRecurringCampaignsIfNeeded()
                self.startTimeSensitiveObservations()
            }
        }

        loadInitialState()
    }

    public func loadInitialState() {
        settings = repository.loadSettingsSync()
        refreshSystemStatus()

        if Bundle.main.bundleURL.pathExtension == "app" {
            settings.launchAtLogin = (SMAppService.mainApp.status == .enabled)
        }

        if !settings.hasCompletedOnboarding {
            showOnboardingSheet = true
        }
        if settings.messagesMonitoringEnabled && permissionStatus == .authorized {
            startMessagesMonitoring()
        }
        if settings.cloudKitSyncEnabled {
            startCloudKitSyncIfPossible(showErrorToast: false)
        }
        if settings.webDAVSyncEnabled {
            startWebDAVSyncIfConfigured()
        }
        notifications.requestAuthorizationIfPossible()

        startPersistentObservations()
        startTimeSensitiveObservations()
        startMileageAutoRefreshLoop()

        Task { [weak self] in
            guard let self else { return }
            _ = try? await self.repository.rolloverRecurringCampaignsIfNeeded()
            await self.reloadScanLogsFromDisk()
            await self.reloadTransactionState()
            await self.loadWeChatInitialState()
        }
    }

    // MARK: - GRDB ValueObservation Wiring

    private func startPersistentObservations() {
        pendingMatchesObservationTask?.cancel()
        pendingMatchesObservationTask = Task { [weak self, repository] in
            do {
                for try await projections in repository.observePendingTransactionMatches() {
                    if Task.isCancelled { break }
                    self?.pendingTransactionMatchProjections = projections
                }
            } catch {}
        }

        earningsObservationTask?.cancel()
        earningsObservationTask = Task { [weak self, repository] in
            do {
                for try await summary in repository.observeCampaignEarningsSummary() {
                    if Task.isCancelled { break }
                    self?.earningsSummary = summary
                }
            } catch {}
        }

        syncHealthObservationTask?.cancel()
        syncHealthObservationTask = Task { [weak self, repository] in
            do {
                for try await health in repository.observeSyncHealth() {
                    if Task.isCancelled { break }
                    self?.syncHealth = health
                }
            } catch {}
        }

        mileageObservationTask?.cancel()
        mileageObservationTask = Task { [weak self, repository] in
            do {
                for try await accounts in repository.observeMileageAccounts() {
                    if Task.isCancelled { break }
                    guard let self else { break }
                    self.mileageAccounts = accounts
                    let canonicalIssuers = Set(
                        accounts.map { IssuerRegistry.matchKnownIssuer(rawIssuer: $0.issuerName)?.canonicalName ?? $0.issuerName }
                    )
                    if !self.hasLoadedAirlineCredentialCache || canonicalIssuers != self.lastObservedMileageIssuers {
                        self.hasLoadedAirlineCredentialCache = true
                        self.lastObservedMileageIssuers = canonicalIssuers
                        self.refreshAirlineCredentialCache()
                    }
                    if let sel = self.selectedMileageAccountID,
                       !accounts.contains(where: { $0.id == sel }) {
                        self.selectedMileageAccountID = accounts.first?.id
                    } else if self.selectedMileageAccountID == nil {
                        self.selectedMileageAccountID = accounts.first?.id
                    }
                }
            } catch {}
        }
    }

    private func startTimeSensitiveObservations() {
        bucketObservationTask?.cancel()
        bucketObservationTask = Task { [weak self, repository] in
            do {
                for try await counts in repository.observeBucketCounts() {
                    if Task.isCancelled { break }
                    self?.bucketCounts = counts
                }
            } catch {}
        }

        issuerObservationTask?.cancel()
        issuerObservationTask = Task { [weak self, repository] in
            do {
                for try await counts in repository.observeSidebarIssuerCounts() {
                    if Task.isCancelled { break }
                    self?.sidebarIssuerCounts = counts
                }
            } catch {}
        }

        regionCountsObservationTask?.cancel()
        regionCountsObservationTask = Task { [weak self, repository] in
            do {
                for try await counts in repository.observeAvailableRegionCounts() {
                    if Task.isCancelled { break }
                    self?.availableRegionCounts = counts
                }
            } catch {}
        }

        restartMenuBarHighlightsObservation()

        airlineCampaignsObservationTask?.cancel()
        airlineCampaignsObservationTask = Task { [weak self, repository] in
            do {
                for try await rows in repository.observeActiveAirlineCampaigns() {
                    if Task.isCancelled { break }
                    self?.activeAirlineCampaigns = rows
                }
            } catch {}
        }

        restartDealSummariesObservation(debounced: false)
        restartSelectedDealDetailObservation()
    }

    private func restartMenuBarHighlightsObservation() {
        menuBarObservationTask?.cancel()
        let activeSortOrder = sortOrder
        menuBarObservationTask = Task { [weak self, repository] in
            do {
                for try await rows in repository.observeMenuBarHighlights(limit: 5, sortOrder: activeSortOrder) {
                    if Task.isCancelled { break }
                    self?.menuBarHighlights = rows
                }
            } catch {}
        }
    }

    private func currentListQuery() -> DealListQuery {
        let allowedBanks: Set<String>? = {
            guard onlyMyCardIssuers, !isIssuerDestination else { return nil }
            let banks = myCardBankIssuers
            return banks.isEmpty ? nil : banks
        }()
        return DealListQuery(
            destination: selectedDestination,
            searchQuery: searchQuery,
            sortOrder: selectedDestination == .expiringSoon ? .expiringSoon : sortOrder,
            sourceFilter: sourceFilter,
            regionFilter: regionFilter,
            offerKindFilter: supportsOfferKindFilter ? offerKindFilter : nil,
            hideCompletedInOverview: hideCompletedInOverview,
            allowedBankIssuers: allowedBanks
        )
    }

    private func restartDealSummariesObservation(debounced: Bool) {
        summariesObservationTask?.cancel()
        let query = currentListQuery()
        summariesObservationTask = Task { [weak self, repository] in
            if debounced {
                try? await Task.sleep(nanoseconds: 120_000_000)
                if Task.isCancelled { return }
            }
            do {
                for try await rows in repository.observeDealSummaries(query: query) {
                    if Task.isCancelled { break }
                    guard let self else { break }
                    self.dealSummaries = rows
                    self.syncSelectionWithFilteredList()
                }
            } catch {}
        }
    }

    private func restartSelectedDealDetailObservation() {
        detailObservationTask?.cancel()
        guard let dealID = selectedDealID else {
            selectedDealDetail = nil
            return
        }
        detailObservationTask = Task { [weak self, repository] in
            do {
                for try await detail in repository.observeDealDetail(id: dealID) {
                    if Task.isCancelled { break }
                    self?.selectedDealDetail = detail
                }
            } catch {}
        }
    }

    // MARK: - WebDAV E2EE Sync & CloudKit Sync (Optional Backup)

    public func currentWebDAVConfig(password: String? = nil, passphrase: String? = nil) -> WebDAVSyncConfig {
        WebDAVSyncConfig(
            baseURL: settings.webDAVBaseURL,
            username: settings.webDAVUsername,
            password: password ?? KeychainService.loadWebDAVPassword(),
            passphrase: passphrase ?? KeychainService.loadWebDAVPassphrase()
        )
    }

    public func setWebDAVSyncEnabled(_ enabled: Bool) {
        updateSettings { $0.webDAVSyncEnabled = enabled }
        if enabled {
            startWebDAVSyncIfConfigured()
        } else {
            webDAVSyncCoordinator.stop()
            webDAVSyncStatus = .idle
            showToast("已关闭 NAS WebDAV 同步")
        }
    }

    public func saveWebDAVConfig(
        baseURL: String,
        username: String,
        password: String,
        passphrase: String
    ) {
        try? KeychainService.saveWebDAVPassword(password)
        try? KeychainService.saveWebDAVPassphrase(passphrase)
        updateSettings {
            $0.webDAVBaseURL = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
            $0.webDAVUsername = username.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let cfg = currentWebDAVConfig(password: password, passphrase: passphrase)
        if settings.webDAVSyncEnabled {
            webDAVSyncCoordinator.start(config: cfg)
        } else {
            webDAVSyncCoordinator.updateConfig(cfg)
        }
    }

    public func testWebDAVConnection(
        baseURL: String,
        username: String,
        password: String,
        passphrase: String
    ) async throws -> String {
        let cfg = WebDAVSyncConfig(
            baseURL: baseURL,
            username: username,
            password: password,
            passphrase: passphrase
        )
        return try await webDAVSyncCoordinator.testConnection(config: cfg)
    }

    public func triggerWebDAVSyncNow() async {
        guard settings.webDAVSyncEnabled else { return }
        let cfg = currentWebDAVConfig()
        webDAVSyncCoordinator.updateConfig(cfg)
        await webDAVSyncCoordinator.syncNow(overrideConfig: cfg)
    }

    private func startWebDAVSyncIfConfigured() {
        let cfg = currentWebDAVConfig()
        guard cfg.normalizedBaseURL != nil else {
            webDAVSyncStatus = .unavailable("请先填写有效的 WebDAV 目录地址")
            return
        }
        webDAVSyncCoordinator.start(config: cfg)
    }

    public func setCloudKitSyncEnabled(_ enabled: Bool) {
        updateSettings { $0.cloudKitSyncEnabled = enabled }
        if enabled {
            startCloudKitSyncIfPossible(showErrorToast: true)
        } else {
            cloudKitStartTask?.cancel()
            cloudKitStartTask = nil
            syncCoordinator.stop()
            cloudKitSyncStatus = .idle
            showToast("已关闭 iCloud 私有同步")
        }
    }

    public func triggerCloudKitSyncNow() async {
        guard settings.cloudKitSyncEnabled else { return }
        await syncCoordinator.syncNow()
    }

    public func runAttachmentGarbageCollection() {
        Task { [weak self, repository] in
            do {
                let report = try await repository.attachments.runGarbageCollection(graceInterval: 60)
                let cleaned = report.deletedFileCount + report.deletedOrphanFileCount
                if cleaned > 0 || report.deletedRowCount > 0 {
                    self?.showToast("已清理 \(cleaned) 个孤立附件文件（\(report.deletedRowCount) 条索引）")
                } else {
                    self?.showToast("附件缓存已很干净，无孤立文件")
                }
            } catch {
                self?.showToast("清理附件失败：\(error.localizedDescription)")
            }
        }
    }


    private func startCloudKitSyncIfPossible(showErrorToast: Bool) {
        cloudKitStartTask?.cancel()
        cloudKitStartTask = Task { [weak self] in
            guard let self else { return }
            do {
                try await self.syncCoordinator.start()
                guard !Task.isCancelled, self.settings.cloudKitSyncEnabled else { return }
                await self.syncCoordinator.syncNow()
                if showErrorToast && !Task.isCancelled && self.settings.cloudKitSyncEnabled {
                    self.showToast("已开启 iCloud 私有同步")
                }
            } catch {
                guard !Task.isCancelled, self.settings.cloudKitSyncEnabled else { return }
                self.cloudKitSyncStatus = .unavailable(error.localizedDescription)
                if showErrorToast {
                    self.showToast(error.localizedDescription, duration: 5)
                }
            }
        }
    }

    private func scheduleScanLogReload(debounced: Bool) {
        scanLogReloadTask?.cancel()
        scanLogReloadTask = Task { [weak self] in
            if debounced {
                try? await Task.sleep(nanoseconds: 140_000_000)
                if Task.isCancelled { return }
            }
            await self?.reloadScanLogsFromDisk()
        }
    }

    func matchesCurrentScanLogFilters(_ entry: ScanLogEntry, ignoreOutcomeFilter: Bool = false) -> Bool {
        entry.matchesFilter(
            channel: scanLogChannelFilter,
            outcome: ignoreOutcomeFilter ? nil : scanLogOutcomeFilter,
            sender: scanLogSenderFilter,
            searchQuery: scanLogSearchQuery
        )
    }

    public func reloadScanLogsFromDisk() async {
        let channel = scanLogChannelFilter
        let outcome = scanLogOutcomeFilter
        let sender = scanLogSenderFilter
        let search = scanLogSearchQuery
        let isFailedView = (selectedDestination == .failedLogs)

        async let logsResult = repository.loadScanLogs(
            channel: channel,
            outcome: outcome,
            sender: sender,
            searchQuery: search,
            limit: 500
        )
        async let failedResult = repository.loadFailedScanLogs(
            channel: channel,
            sender: sender,
            searchQuery: search
        )
        async let sendersResult = repository.loadScanLogSenders(
            channel: channel,
            failedOnly: isFailedView
        )
        async let allChannelCountsResult = repository.loadScanLogChannelCounts(failedOnly: false)
        async let failedChannelCountsResult = repository.loadScanLogChannelCounts(failedOnly: true)
        async let failedTotalCountResult = repository.countFailedScanLogs()

        scanLogs = (try? await logsResult) ?? scanLogs
        failedScanLogs = (try? await failedResult) ?? failedScanLogs
        scanLogAvailableSenders = (try? await sendersResult) ?? scanLogAvailableSenders
        scanLogChannelCounts = (try? await allChannelCountsResult) ?? scanLogChannelCounts
        failedScanLogChannelCounts = (try? await failedChannelCountsResult) ?? failedScanLogChannelCounts
        failedScanLogsCount = await failedTotalCountResult

        if selectedDestination == .scanLog {
            if let selectedLogID, !scanLogs.contains(where: { $0.id == selectedLogID }) {
                self.selectedLogID = scanLogs.first?.id
            }
        } else if selectedDestination == .failedLogs {
            if let selectedLogID, !failedScanLogs.contains(where: { $0.id == selectedLogID }) {
                self.selectedLogID = failedScanLogs.first?.id
            }
        }
    }

    public var isWeChatMonitoringActive: Bool {
        permissionStatus == .authorized
            && weChatConfig.monitoringEnabled
            && weChatConfig.hasValidDBKey
            && !weChatConfig.monitoredTargets.isEmpty
    }

    public var isMessagesMonitoringActive: Bool {
        permissionStatus == .authorized && settings.messagesMonitoringEnabled
    }

    public var activeMonitoringChannelsSummary: String {
        var parts: [String] = []
        if isMessagesMonitoringActive {
            parts.append("短信")
        }
        if isWeChatMonitoringActive {
            parts.append("微信(\(weChatConfig.monitoredTargets.count))")
        }
        return parts.joined(separator: " + ")
    }

    public func refreshSystemStatus() {
        permissionStatus = messagesReader.checkPermission()
        if permissionStatus == .authorized {
            isFDABannerDismissed = false
        }
        appleAIStatus = aiPipeline.checkAppleAIAvailability()
        applePCCAvailable = aiPipeline.isApplePCCAvailable()

        if settings.messagesMonitoringEnabled && permissionStatus == .authorized {
            startMessagesMonitoring()
        } else {
            messagesReader.stopMonitoring()
        }

        refreshWeChatAccounts()
        if permissionStatus == .authorized
            && weChatConfig.monitoringEnabled
            && weChatConfig.hasValidDBKey
            && !weChatConfig.monitoredTargets.isEmpty {
            if weChatWatcherTask == nil {
                startWeChatMonitoring(initialGapLookback: true)
            }
        } else {
            stopWeChatMonitoring()
        }
    }

    public func testCloudConnection(settings: AppSettings, apiKey: String) async throws -> String {
        try await aiPipeline.testCloudConnection(settings: settings, apiKey: apiKey)
    }

    public func fetchCloudModels(baseURL: String, apiKey: String) async throws -> [String] {
        try await aiPipeline.fetchAvailableCloudModels(baseURL: baseURL, apiKey: apiKey)
    }

    public func loadOffendingRuleHotspots(minCount: Int = 1) async -> [(ruleID: String, count: Int)] {
        (try? await SemanticFeedbackStore(repository: repository).loadOffendingRuleHotspots(minCount: minCount)) ?? []
    }

    public func loadCascadeDisagreementsSummary(limit: Int = 5) async -> (totalCount: Int, recent: [CascadeDisagreementRecord]) {
        let total = await repository.countCascadeDisagreements()
        let recent = (try? await repository.loadCascadeDisagreements(limit: limit)) ?? []
        return (total, recent)
    }

    public func clearCascadeDisagreements() async {
        try? await repository.clearCascadeDisagreements()
    }

    public func setLaunchAtLogin(_ enabled: Bool) {
        if Bundle.main.bundleURL.pathExtension == "app" {
            do {
                if enabled {
                    try SMAppService.mainApp.register()
                } else {
                    try SMAppService.mainApp.unregister()
                }
                let actual = (SMAppService.mainApp.status == .enabled)
                updateSettings { $0.launchAtLogin = actual }
                showToast(actual ? "已开启开机自动启动" : "已关闭开机自动启动")
            } catch {
                showToast("更新开机启动失败：\(error.localizedDescription)", duration: 4.5)
                let actual = (SMAppService.mainApp.status == .enabled)
                updateSettings { $0.launchAtLogin = actual }
            }
        } else {
            updateSettings { $0.launchAtLogin = enabled }
        }
    }

    public func syncSelectionWithFilteredList() {
        if selectedDestination == .failedLogs {
            if let selectedLogID, failedScanLogs.contains(where: { $0.id == selectedLogID }) { return }
            selectedLogID = failedScanLogs.first?.id
            return
        }
        guard selectedDestination != .scanLog && selectedDestination != .mileage else { return }
        if let selectedDealID, dealSummaries.contains(where: { $0.id == selectedDealID }) {
            return
        }
        self.selectedDealID = dealSummaries.first?.id
    }

    public func updateSettings(_ mutate: (inout AppSettings) -> Void) {
        mutate(&settings)
        let snapshot = settings
        Task { [repository] in
            try? await repository.saveSettings(snapshot)
        }
        if settings.messagesMonitoringEnabled && permissionStatus == .authorized {
            startMessagesMonitoring()
        } else {
            messagesReader.stopMonitoring()
        }
    }

    public func completeOnboarding() {
        updateSettings { $0.hasCompletedOnboarding = true }
        showOnboardingSheet = false
    }

    // MARK: - Dynamic Sidebar Tabs (Backed by SQL-Pushed SidebarIssuerCount)

    public func dynamicTabs(for domain: DealDomain) -> [DynamicIssuerTab] {
        sidebarIssuerCounts
            .filter { $0.domain == domain }
            .map(\.asDynamicIssuerTab)
    }

    public var dynamicBankTabs: [DynamicIssuerTab] { dynamicTabs(for: .bank) }
    public var dynamicCardNetworkTabs: [DynamicIssuerTab] { dynamicTabs(for: .cardNetwork) }
    public var dynamicPaymentTabs: [DynamicIssuerTab] { dynamicTabs(for: .payment) }
    public var dynamicAirlineTabs: [DynamicIssuerTab] { dynamicTabs(for: .airline) }

    // MARK: - Computed Properties Backed by SQL Projections

    public var pendingRewardsCount: Int { bucketCounts.pendingRewards }
    public var activeCampaignsCount: Int { bucketCounts.activeCampaigns }
    public var expiringSoonCount: Int { bucketCounts.expiringSoon }
    public var hasAnyDeals: Bool {
        bucketCounts.allDeals > 0 || bucketCounts.expired > 0 || bucketCounts.completed > 0
    }

    public var totalRecordedEarningsCNY: Double { earningsSummary.totalRecordedEarningsCNY }
    public var completedCyclesCount: Int { earningsSummary.completedCyclesCount }

    public var activeEngineLabel: String {
        switch settings.aiEngineMode {
        case .appleOnDevice:
            return "本机 Apple AI"
        case .applePCC:
            return "Apple 私有云"
        case .cloudAPI:
            let shortModel = Self.compactModelName(settings.cloudModel)
            if settings.enableCascadeRouting && appleAIStatus.isAvailable {
                return shortModel.isEmpty ? "分级 · 3B→API" : "分级 · 3B→\(shortModel)"
            }
            if settings.isLocalOrLANEndpoint {
                return shortModel.isEmpty ? "本机 oMLX" : "本机 AI · \(shortModel)"
            }
            return settings.cloudProvider.displayName
        }
    }

    private static func compactModelName(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if trimmed.localizedCaseInsensitiveContains("Qwen4-35B") { return "Qwen4-35B" }
        if trimmed.localizedCaseInsensitiveContains("Qwen3.5-4B-8bit") { return "Qwen3.5-4B" }
        if trimmed.localizedCaseInsensitiveContains("Qwen3.5-4B-4bit") { return "Qwen3.5-4B-4bit" }
        if trimmed.localizedCaseInsensitiveContains("Qwen3.5-9B") { return "Qwen3.5-9B" }
        return trimmed.count <= 18 ? trimmed : String(trimmed.prefix(16)) + "…"
    }

    public var isIssuerDestination: Bool {
        if case .issuer = selectedDestination { return true }
        return false
    }

    public var supportsOfferKindFilter: Bool {
        switch selectedDestination {
        case .allDeals, .issuer, .expiringSoon, .expired, .completed:
            return true
        case .pendingRewards, .activeCampaigns, .scanLog, .failedLogs, .mileage:
            return false
        }
    }

    public var selectedDeal: DealItem? {
        selectedDealDetail?.deal
    }

    public func destination(for summary: DealSummaryRow) -> SidebarDestination {
        if summary.isDone {
            return .completed
        }
        if summary.isEffectivelyExpired() {
            return .expired
        }
        if summary.isIgnored {
            return .allDeals
        }
        return summary.offerKind == .campaign ? .activeCampaigns : .pendingRewards
    }

    public func destination(for deal: DealItem) -> SidebarDestination {
        if deal.isDone {
            return .completed
        }
        if deal.isEffectivelyExpired() {
            return .expired
        }
        if deal.isIgnored {
            return .allDeals
        }
        return deal.offerKind == .campaign ? .activeCampaigns : .pendingRewards
    }

    public func openDeal(id dealID: UUID, destination: SidebarDestination) {
        let hadActiveFilters = !searchQuery.isEmpty
            || sourceFilter != nil
            || regionFilter.isActive
            || offerKindFilter != nil
            || hideCompletedInOverview
            || onlyMyCardIssuers
        searchQuery = ""
        sourceFilter = nil
        regionFilter = .all
        offerKindFilter = nil
        hideCompletedInOverview = false
        onlyMyCardIssuers = false

        if selectedDestination != destination {
            selectedDestination = destination
        } else if hadActiveFilters {
            restartDealSummariesObservation(debounced: false)
        }
        selectDeal(dealID)
    }

    public func navigateToDeal(_ summary: DealSummaryRow) {
        openDeal(id: summary.id, destination: destination(for: summary))
    }

    public func openDealByID(_ dealID: UUID) {
        Task { [weak self, repository] in
            guard let self else { return }
            guard let deal = await repository.loadDeal(id: dealID) else {
                self.showToast("未找到对应优惠，可能已被删除")
                return
            }
            self.openDeal(id: deal.id, destination: self.destination(for: deal))
        }
    }

    public func showToast(_ message: String, duration: Double = 3.0, showsUndoDelete: Bool = false) {
        if !showsUndoDelete {
            recentlyDeletedDeal = nil
        }
        toast = ToastState(message: message, showsUndoDelete: showsUndoDelete)
        toastClearTask?.cancel()
        toastClearTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(duration))
            guard !Task.isCancelled else { return }
            self?.toast = nil
            self?.recentlyDeletedDeal = nil
        }
    }
}
