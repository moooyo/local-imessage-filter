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

@Observable
@MainActor
public final class DealStore {
    public var deals: [DealItem] = []
    public var scanLogs: [ScanLogEntry] = []
    public var failedScanLogs: [ScanLogEntry] = []
    public var failedScanLogsCount: Int = 0
    public var settings: AppSettings = AppSettings()
    public var userCards: [UserCard] = []
    public var pendingTransactionMatches: [TransactionMatchRecord] = []
    public var recentTransactionsByID: [UUID: TransactionEvent] = [:]

    public var selectedDestination: SidebarDestination = .pendingRewards {
        didSet {
            if oldValue != selectedDestination {
                syncSelectionWithFilteredList()
            }
        }
    }
    public var selectedDealID: UUID?
    public var selectedLogID: UUID?
    public var searchQuery: String = ""
    public var sortOrder: DealSortOrder = .expiringSoon
    public var sourceFilter: SourceKind?
    public var offerKindFilter: OfferKind?
    public var hideCompletedInOverview: Bool = false

    public var permissionStatus: MessagesPermissionStatus = .denied
    public var appleAIStatus: AppleAIAvailabilityStatus = .unavailable(reason: "正在检测…")
    public var applePCCAvailable: Bool = false
    public var cloudKitSyncStatus: CloudKitSyncStatus = .idle

    public var scanProgress: ScanProgress?
    public var globalErrorBanner: String?
    public var toastMessage: String?
    public var recentlyDeletedDeal: DealItem?
    public var reanalyzingDealID: UUID?
    public var pendingUndoDeal: (id: UUID, previous: DealItem)?

    public var showQuickImportSheet: Bool = false
    public var quickImportInitialText: String = ""
    public var quickImportInitialImageURLs: [URL] = []
    public var showRescanSheet: Bool = false
    public var showOnboardingSheet: Bool = false

    public let database: DatabaseService
    public let messagesReader: MessagesReaderService
    public let aiAnalyzer: AIAnalyzerService
    public let notifications: NotificationService
    public let syncCoordinator: CloudKitSyncCoordinator

    var batchScanTask: Task<Void, Never>?
    var isMonitoringPollActive = false
    var toastClearTask: Task<Void, Never>?

    public init(
        database: DatabaseService? = nil,
        messagesReader: MessagesReaderService = MessagesReaderService(),
        aiAnalyzer: AIAnalyzerService = AIAnalyzerService(),
        notifications: NotificationService = NotificationService()
    ) {
        if let database {
            self.database = database
        } else {
            do {
                self.database = try DatabaseService()
            } catch {
                fatalError("Failed to initialize DealRadar database: \(error)")
            }
        }
        self.messagesReader = messagesReader
        self.aiAnalyzer = aiAnalyzer
        self.notifications = notifications
        self.syncCoordinator = CloudKitSyncCoordinator(database: self.database)

        self.syncCoordinator.onStatusChanged = { [weak self] newStatus in
            Task { @MainActor [weak self] in
                self?.cloudKitSyncStatus = newStatus
            }
        }
        self.syncCoordinator.onRemoteDealsApplied = { [weak self] applied in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.deals = (try? self.database.loadAllDeals()) ?? self.deals
                for deal in applied where deal.isDeleted || !deal.isActionable {
                    self.notifications.cancelReminders(for: deal.id)
                }
                self.syncSelectionWithFilteredList()
            }
        }
        self.syncCoordinator.onRemoteInboxTasksFetched = { [weak self] tasks in
            Task { @MainActor [weak self] in
                await self?.processRemoteInboxTasksFromPhone(tasks)
            }
        }

        loadInitialState()
    }

    public func loadInitialState() {
        settings = database.loadSettings()
        deals = (try? database.loadAllDeals()) ?? []
        reloadScanLogsFromDisk()
        reloadTransactionState()
        rolloverRecurringCampaignsIfNeeded()
        refreshSystemStatus()

        if Bundle.main.bundleURL.pathExtension == "app" {
            settings.launchAtLogin = (SMAppService.mainApp.status == .enabled)
        }
        syncSelectionWithFilteredList()

        if !settings.hasCompletedOnboarding {
            showOnboardingSheet = true
        }
        if settings.messagesMonitoringEnabled && permissionStatus == .authorized {
            startMessagesMonitoring()
        }
        if settings.cloudKitSyncEnabled {
            startCloudKitSyncIfPossible(showErrorToast: false)
        }
        notifications.requestAuthorizationIfPossible()
    }

    public func setCloudKitSyncEnabled(_ enabled: Bool) {
        updateSettings { $0.cloudKitSyncEnabled = enabled }
        if enabled {
            startCloudKitSyncIfPossible(showErrorToast: true)
        } else {
            cloudKitSyncStatus = .idle
            showToast("已关闭 iCloud 私有同步")
        }
    }

    public func triggerCloudKitSyncNow() async {
        guard settings.cloudKitSyncEnabled else { return }
        await syncCoordinator.syncNow()
    }

    private func processRemoteInboxTasksFromPhone(_ tasks: [RemoteInboxTask]) async {
        for task in tasks where task.state == .pending {
            let imageURLs = task.imageFilePaths.map { URL(fileURLWithPath: $0) }
            let shouldDeleteRemoteTask: Bool
            switch task.intent {
            case .importDeal:
                let outcome = await runQuickImport(text: task.rawText, imageURLs: imageURLs, sourceNote: task.sourceNote)
                if case .failed = outcome {
                    // Retain the CloudKit inbox task on transient AI/network failure so it retries on next sync.
                    shouldDeleteRemoteTask = false
                } else {
                    shouldDeleteRemoteTask = true
                }
            case .updateCampaignProgress:
                if let rawTargetID = task.targetCampaignID {
                    let canonicalTargetID = database.resolveCanonicalDealID(for: rawTargetID)
                    let result = await updateCampaignProgressFromInput(canonicalTargetID, text: task.rawText, imageURLs: imageURLs)
                    if case .success = result {
                        shouldDeleteRemoteTask = true
                    } else {
                        // Keep task if target campaign hasn't synced yet or AI analysis failed transiently.
                        shouldDeleteRemoteTask = false
                    }
                } else {
                    let outcome = await runQuickImport(text: task.rawText, imageURLs: imageURLs, sourceNote: task.sourceNote)
                    if case .failed = outcome {
                        shouldDeleteRemoteTask = false
                    } else {
                        shouldDeleteRemoteTask = true
                    }
                }
            }
            if shouldDeleteRemoteTask {
                syncCoordinator.deleteRemoteInboxTask(id: task.id)
            }
        }
        notifySyncDirtyIfEnabled()
    }

    func notifySyncDirtyIfEnabled() {
        if settings.cloudKitSyncEnabled {
            syncCoordinator.enqueueLocalDirtyDeals()
        }
    }

    private func startCloudKitSyncIfPossible(showErrorToast: Bool) {
        do {
            try syncCoordinator.start()
            Task {
                await syncCoordinator.syncNow()
            }
            if showErrorToast {
                showToast("已开启 iCloud 私有同步")
            }
        } catch {
            cloudKitSyncStatus = .unavailable(error.localizedDescription)
            if showErrorToast {
                showToast(error.localizedDescription, duration: 5)
            }
        }
    }

    public func reloadScanLogsFromDisk() {
        scanLogs = (try? database.loadAllScanLogs()) ?? scanLogs
        failedScanLogs = (try? database.loadFailedScanLogs()) ?? failedScanLogs
        failedScanLogsCount = database.countFailedScanLogs()
    }

    public func refreshSystemStatus() {
        permissionStatus = messagesReader.checkPermission()
        appleAIStatus = aiAnalyzer.checkAppleAIAvailability()
        applePCCAvailable = aiAnalyzer.isApplePCCAvailable()

        if settings.messagesMonitoringEnabled && permissionStatus == .authorized {
            startMessagesMonitoring()
        } else {
            messagesReader.stopMonitoring()
        }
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
                globalErrorBanner = "更新开机启动失败：\(error.localizedDescription)"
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
        guard selectedDestination != .scanLog else { return }
        let current = filteredDeals
        if let selectedDealID, current.contains(where: { $0.id == selectedDealID }) {
            return
        }
        self.selectedDealID = current.first?.id
    }

    public func updateSettings(_ mutate: (inout AppSettings) -> Void) {
        mutate(&settings)
        try? database.saveSettings(settings)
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

    // MARK: - Dynamic Sidebar Tabs (Banks / Payment Platforms / Airlines)

    public func dynamicTabs(for domain: DealDomain) -> [DynamicIssuerTab] {
        let now = Date()
        let grouped = Dictionary(grouping: deals.filter { $0.domain == domain && !$0.isEffectivelyExpired(now: now) }) { $0.issuerName }
        return grouped.map { name, items in
            let activeCount = items.filter { $0.isActionable }.count
            return DynamicIssuerTab(domain: domain, name: name, activeCount: activeCount, totalCount: items.count)
        }
        .sorted { lhs, rhs in
            if lhs.activeCount != rhs.activeCount {
                return lhs.activeCount > rhs.activeCount
            }
            if lhs.totalCount != rhs.totalCount {
                return lhs.totalCount > rhs.totalCount
            }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    public var dynamicBankTabs: [DynamicIssuerTab] { dynamicTabs(for: .bank) }
    public var dynamicCardNetworkTabs: [DynamicIssuerTab] { dynamicTabs(for: .cardNetwork) }
    public var dynamicPaymentTabs: [DynamicIssuerTab] { dynamicTabs(for: .payment) }
    public var dynamicAirlineTabs: [DynamicIssuerTab] { dynamicTabs(for: .airline) }

    // MARK: - Computed Collections & Counts

    public var pendingRewardsCount: Int {
        deals.filter(\.isPendingReward).count
    }

    public var activeCampaignsCount: Int {
        deals.filter(\.isActiveCampaign).count
    }

    public var expiringSoonCount: Int {
        deals.filter { $0.isExpiringWithin48Hours() }.count
    }

    public var totalRecordedEarningsCNY: Double {
        deals.compactMap { $0.campaign?.totalRecordedEarningsCNY }.reduce(0, +)
    }

    public var completedCyclesCount: Int {
        deals.compactMap { $0.campaign?.completedCycles.count }.reduce(0, +)
    }

    public var activeEngineLabel: String {
        switch settings.aiEngineMode {
        case .appleOnDevice: "本机 Apple AI"
        case .applePCC: "Apple 私有云"
        case .cloudAPI:
            settings.isLocalOrLANEndpoint ? "局域网 AI" : settings.cloudProvider.displayName
        }
    }

    public var isIssuerDestination: Bool {
        if case .issuer = selectedDestination { return true }
        return false
    }

    public var supportsOfferKindFilter: Bool {
        switch selectedDestination {
        case .allDeals, .issuer, .expiringSoon, .expired, .completed:
            return true
        case .pendingRewards, .activeCampaigns, .scanLog, .failedLogs:
            return false
        }
    }

    public var filteredDeals: [DealItem] {
        let now = Date()
        var result = deals.filter { deal in
            switch selectedDestination {
            case .pendingRewards:
                return deal.isPendingReward(now: now)
            case .activeCampaigns:
                return deal.isActiveCampaign(now: now)
            case .expiringSoon:
                return deal.isExpiringWithin48Hours(now: now)
            case .completed:
                return deal.isDone
            case .allDeals:
                return !deal.isEffectivelyExpired(now: now)
            case .issuer(let domain, let name):
                return deal.domain == domain && deal.issuerName == name && !deal.isEffectivelyExpired(now: now)
            case .expired:
                return deal.isEffectivelyExpired(now: now)
            case .scanLog, .failedLogs:
                return false
            }
        }

        if supportsOfferKindFilter, let offerKindFilter {
            result = result.filter { $0.offerKind == offerKindFilter }
        }

        if hideCompletedInOverview && (selectedDestination == .allDeals || isIssuerDestination) {
            result = result.filter { $0.isActionable }
        }

        if let sourceFilter {
            result = result.filter { $0.sourceKind == sourceFilter }
        }

        let trimmedQuery = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedQuery.isEmpty {
            let ftsMatches = database.searchDealIDs(query: trimmedQuery)
            result = result.filter { ftsMatches.contains($0.id) }
        }

        switch sortOrder {
        case .expiringSoon:
            result.sort { lhs, rhs in
                if lhs.isDone != rhs.isDone {
                    return !lhs.isDone
                }
                switch (lhs.expireTime, rhs.expireTime) {
                case let (a?, b?): return a < b
                case (_?, nil): return true
                case (nil, _?): return false
                case (nil, nil): return lhs.discoveredAt > rhs.discoveredAt
                }
            }
        case .newest:
            result.sort { $0.discoveredAt > $1.discoveredAt }
        }

        return result
    }

    public var selectedDeal: DealItem? {
        guard let selectedDealID else { return nil }
        return deals.first(where: { $0.id == selectedDealID })
    }

    public var menuBarHighlights: [DealItem] {
        let now = Date()
        let active = deals.filter { $0.isActionable && !$0.isEffectivelyExpired(now: now) }
        let sorted = active.sorted { lhs, rhs in
            if lhs.isPendingReward != rhs.isPendingReward {
                return lhs.isPendingReward
            }
            if lhs.isExpiringWithin48Hours() != rhs.isExpiringWithin48Hours() {
                return lhs.isExpiringWithin48Hours()
            }
            return lhs.discoveredAt > rhs.discoveredAt
        }
        return Array(sorted.prefix(5))
    }

    public func showToast(_ message: String, duration: Double = 3, keepUndoDelete: Bool = false) {
        if !keepUndoDelete {
            recentlyDeletedDeal = nil
        }
        toastMessage = message
        toastClearTask?.cancel()
        toastClearTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(duration))
            guard !Task.isCancelled else { return }
            self?.toastMessage = nil
            self?.recentlyDeletedDeal = nil
        }
    }
}
