import AppKit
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

    private var batchScanTask: Task<Void, Never>?
    private var isMonitoringPollActive = false
    private var toastClearTask: Task<Void, Never>?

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
                for deal in applied where deal.isDeleted || deal.status != .unused || deal.isDone {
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
        refreshExpiredStatuses()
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
            switch task.intent {
            case .importDeal:
                _ = await runQuickImport(text: task.rawText, imageURLs: imageURLs, sourceNote: task.sourceNote)
            case .updateCampaignProgress:
                if let targetID = task.targetCampaignID {
                    _ = await updateCampaignProgressFromInput(targetID, text: task.rawText, imageURLs: imageURLs)
                } else {
                    _ = await runQuickImport(text: task.rawText, imageURLs: imageURLs, sourceNote: task.sourceNote)
                }
            }
            syncCoordinator.deleteRemoteInboxTask(id: task.id)
        }
        notifySyncDirtyIfEnabled()
    }

    private func notifySyncDirtyIfEnabled() {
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
        let grouped = Dictionary(grouping: deals.filter { $0.domain == domain && $0.status != .expired }) { $0.issuerName }
        return grouped.map { name, items in
            let activeCount = items.filter { $0.status == .unused && !$0.isDone }.count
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
        var result = deals.filter { deal in
            switch selectedDestination {
            case .pendingRewards:
                return deal.isPendingReward
            case .activeCampaigns:
                return deal.isActiveCampaign
            case .expiringSoon:
                return deal.isExpiringWithin48Hours()
            case .completed:
                return deal.isDone
            case .allDeals:
                return deal.status != .expired
            case .issuer(let domain, let name):
                return deal.domain == domain && deal.issuerName == name && deal.status != .expired
            case .expired:
                return deal.status == .expired
            case .scanLog, .failedLogs:
                return false
            }
        }

        if supportsOfferKindFilter, let offerKindFilter {
            result = result.filter { $0.offerKind == offerKindFilter }
        }

        if hideCompletedInOverview && (selectedDestination == .allDeals || isIssuerDestination) {
            result = result.filter { !$0.isDone && $0.status != .ignored }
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
        let active = deals.filter { $0.status == .unused && !$0.isDone }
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

    // MARK: - Deal & Campaign Mutations

    public func selectDeal(_ id: UUID?) {
        selectedDealID = id
        guard let id, let idx = deals.firstIndex(where: { $0.id == id }) else { return }
        if !deals[idx].isRead {
            deals[idx].isRead = true
            try? database.upsertDeal(deals[idx])
        }
    }

    public func updateDealStatus(_ dealID: UUID, status: DealStatus) {
        let visibleBefore = filteredDeals.map(\.id)
        let priorIndex = visibleBefore.firstIndex(of: dealID)

        guard let idx = deals.firstIndex(where: { $0.id == dealID }) else { return }
        deals[idx].status = status
        deals[idx].isRead = true
        deals[idx].userEdited = true
        if deals[idx].offerKind == .campaign {
            if status == .used {
                deals[idx].campaign?.stage = .completed
            } else if status == .unused, deals[idx].campaign?.stage == .completed {
                deals[idx].campaign?.stage = .inProgress
            }
        }
        try? database.upsertDeal(deals[idx])
        notifySyncDirtyIfEnabled()

        switch status {
        case .used:
            notifications.cancelReminders(for: dealID)
            showToast(deals[idx].offerKind == .campaign ? "活动已标为完成，不再提醒" : "已标为已使用，不再提醒")
        case .ignored:
            notifications.cancelReminders(for: dealID)
            showToast("已忽略此优惠")
        case .unused:
            notifications.scheduleExpiryReminder(for: deals[idx], leadHours: settings.expiryReminderLeadTime.rawValue)
            showToast("已恢复为待处理")
        case .expired:
            notifications.cancelReminders(for: dealID)
        }

        // Advance selection smoothly to the next remaining item in the current view.
        if selectedDealID == dealID {
            let visibleAfter = filteredDeals
            if !visibleAfter.contains(where: { $0.id == dealID }) {
                if let priorIndex, priorIndex < visibleAfter.count {
                    selectedDealID = visibleAfter[priorIndex].id
                } else {
                    selectedDealID = visibleAfter.last?.id
                }
            }
        }
    }

    public func markDealAsUsed(_ dealID: UUID) {
        updateDealStatus(dealID, status: .used)
    }

    public func convertOfferKind(_ dealID: UUID, to kind: OfferKind) {
        guard let idx = deals.firstIndex(where: { $0.id == dealID }) else { return }
        guard deals[idx].offerKind != kind else { return }
        deals[idx].offerKind = kind
        deals[idx].userEdited = true
        if kind == .campaign && deals[idx].campaign == nil {
            deals[idx].campaign = CampaignDetails(
                stage: deals[idx].status == .used ? .completed : .inProgress,
                rewardDescription: deals[idx].benefitSummary
            )
        }
        try? database.upsertDeal(deals[idx])
        showToast("已切换为「\(kind.displayName)」")
    }

    public func updateCampaignStage(_ dealID: UUID, stage: CampaignStage) {
        guard let idx = deals.firstIndex(where: { $0.id == dealID }) else { return }
        var details = deals[idx].campaign ?? CampaignDetails(rewardDescription: deals[idx].benefitSummary)
        details.stage = stage
        if (stage == .awaitingPayout || stage == .completed) && details.effectiveTarget > 0 && details.currentValue < details.effectiveTarget {
            details.currentValue = details.effectiveTarget
        }
        deals[idx].campaign = details
        deals[idx].userEdited = true

        if stage == .completed {
            deals[idx].status = .used
            notifications.cancelReminders(for: dealID)
            showToast("活动已完成，不再提醒")
        } else {
            if deals[idx].status == .used || deals[idx].status == .expired {
                deals[idx].status = .unused
            }
            showToast("活动阶段已更新为「\(stage.displayName)」")
        }
        try? database.upsertDeal(deals[idx])
    }

    public func setCampaignProgress(
        _ dealID: UUID,
        currentValue: Double,
        targetOverride: Double? = nil,
        note: String = "",
        sourceLabel: String = "手动更新",
        forceCompleted: Bool = false
    ) {
        guard let idx = deals.firstIndex(where: { $0.id == dealID }) else { return }
        var details = deals[idx].campaign ?? CampaignDetails(rewardDescription: deals[idx].benefitSummary)
        if let targetOverride, targetOverride > 0 {
            details.targetValue = targetOverride
            if details.progressUnit == .checklist {
                details.progressUnit = .cny
            }
        }
        let clamped = max(0, currentValue)
        let delta = clamped - details.currentValue
        details.currentValue = clamped

        let entry = ProgressEntry(
            valueAfter: clamped,
            delta: delta != 0 ? delta : nil,
            note: note,
            sourceLabel: sourceLabel
        )
        details.progressHistory.insert(entry, at: 0)

        let target = details.effectiveTarget
        let reachedTarget = forceCompleted || (target > 0 && clamped >= target)
        if reachedTarget {
            if details.stage == .pendingEnrollment || details.stage == .inProgress {
                details.stage = .awaitingPayout
            }
            if target > 0 && details.currentValue < target {
                details.currentValue = target
            }
        } else if details.stage == .pendingEnrollment && clamped > 0 {
            details.stage = .inProgress
        }

        deals[idx].campaign = details
        deals[idx].userEdited = true
        try? database.upsertDeal(deals[idx])
        showToast(reachedTarget ? "已达标，进度已推进至「待发奖」" : "活动进度已更新")
    }

    public func addCampaignProgressDelta(_ dealID: UUID, delta: Double, note: String = "") {
        guard let idx = deals.firstIndex(where: { $0.id == dealID }) else { return }
        let current = deals[idx].campaign?.currentValue ?? 0
        setCampaignProgress(dealID, currentValue: current + delta, note: note, sourceLabel: "手动记账")
    }

    public func deleteCampaignProgressEntry(_ dealID: UUID, entryID: UUID) {
        guard let idx = deals.firstIndex(where: { $0.id == dealID }),
              var details = deals[idx].campaign else { return }
        details.progressHistory.removeAll(where: { $0.id == entryID })
        if let latest = details.progressHistory.first {
            details.currentValue = latest.valueAfter
        } else {
            details.currentValue = 0
        }
        deals[idx].campaign = details
        try? database.upsertDeal(deals[idx])
    }

    public var totalRecordedEarningsCNY: Double {
        deals.compactMap { $0.campaign?.totalRecordedEarningsCNY }.reduce(0, +)
    }

    public var completedCyclesCount: Int {
        deals.compactMap { $0.campaign?.completedCycles.count }.reduce(0, +)
    }

    public func advanceCampaignToNextPeriod(
        _ dealID: UUID,
        earnedValueCNY: Double? = nil,
        earnedSummary: String = "",
        note: String = ""
    ) {
        guard let idx = deals.firstIndex(where: { $0.id == dealID }),
              var details = deals[idx].campaign else { return }

        // Archive the finished period into the campaign's cycle ledger before resetting progress.
        let summaryText = earnedSummary.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveSummary = summaryText.isEmpty ? details.rewardDescription : summaryText
        let cycleRecord = CampaignCycleRecord(
            periodKey: details.periodKey,
            completedAt: Date(),
            finalValue: details.currentValue,
            targetValue: details.effectiveTarget,
            stageAtClose: details.stage,
            earnedValueCNY: earnedValueCNY.flatMap { $0 > 0 ? $0 : nil },
            earnedSummary: effectiveSummary,
            note: note.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        details.completedCycles.insert(cycleRecord, at: 0)

        details.currentValue = 0
        details.stage = .inProgress
        details.periodKey = details.recurrence.currentPeriodKey(date: Date())
        details.progressHistory.insert(
            ProgressEntry(valueAfter: 0, note: "已归档 \(cycleRecord.periodKey)，开启新周期 \(details.periodKey)", sourceLabel: "周期重置"),
            at: 0
        )
        deals[idx].campaign = details
        deals[idx].status = .unused
        deals[idx].userEdited = true
        try? database.upsertDeal(deals[idx])
        showToast("已归档上期记录并开启新一期追踪")
    }

    public func deleteCampaignCycleRecord(_ dealID: UUID, cycleID: UUID) {
        guard let idx = deals.firstIndex(where: { $0.id == dealID }),
              var details = deals[idx].campaign else { return }
        details.completedCycles.removeAll(where: { $0.id == cycleID })
        deals[idx].campaign = details
        try? database.upsertDeal(deals[idx])
    }

    /// Way 1: Parse a pasted screenshot or text from a Bank/Payment/Airline App to update campaign progress.
    public func updateCampaignProgressFromInput(
        _ dealID: UUID,
        text: String,
        imageURLs: [URL]
    ) async -> Result<ProgressUpdateResult, Error> {
        guard let deal = deals.first(where: { $0.id == dealID }) else {
            return .failure(NSError(domain: "DealRadar", code: 404, userInfo: [NSLocalizedDescriptionKey: "未找到该活动"]))
        }
        let persistedPaths = persistAttachments(from: imageURLs)
        let persistedURLs = persistedPaths.map { URL(fileURLWithPath: $0) }

        do {
            let parsed = try await aiAnalyzer.analyzeProgressUpdate(
                campaign: deal,
                text: text,
                imageURLs: persistedURLs,
                settings: settings
            )

            let existingValue = deal.campaign?.currentValue ?? 0
            let effectiveTarget = parsed.targetValue ?? deal.campaign?.effectiveTarget ?? 0
            let newValue: Double
            if let v = parsed.currentValue {
                newValue = v
            } else if parsed.isCompleted && effectiveTarget > 0 {
                newValue = effectiveTarget
            } else {
                newValue = existingValue
            }

            let sourceLabel = persistedURLs.isEmpty ? "粘贴文本解析" : "截图识别更新"
            setCampaignProgress(
                dealID,
                currentValue: newValue,
                targetOverride: parsed.targetValue,
                note: parsed.summaryNote,
                sourceLabel: sourceLabel,
                forceCompleted: parsed.isCompleted
            )
            return .success(parsed)
        } catch {
            return .failure(error)
        }
    }

    public func saveEditedDeal(_ updated: DealItem) {
        var deal = updated
        deal.userEdited = true
        if let idx = deals.firstIndex(where: { $0.id == deal.id }) {
            deals[idx] = deal
        } else {
            deals.insert(deal, at: 0)
        }
        try? database.upsertDeal(deal)
        showToast("已保存修改")
    }

    public func deleteDeal(_ dealID: UUID) {
        let visibleBefore = filteredDeals.map(\.id)
        let priorIndex = visibleBefore.firstIndex(of: dealID)
        guard let removed = deals.first(where: { $0.id == dealID }) else { return }

        notifications.cancelReminders(for: dealID)
        deals.removeAll(where: { $0.id == dealID })
        try? database.deleteDeal(id: dealID)

        if case .issuer(let domain, let name) = selectedDestination,
           !dynamicTabs(for: domain).contains(where: { $0.name == name }) {
            selectedDestination = .pendingRewards
        }

        if selectedDealID == dealID {
            let visibleAfter = filteredDeals
            if let priorIndex, priorIndex < visibleAfter.count {
                selectedDealID = visibleAfter[priorIndex].id
            } else {
                selectedDealID = visibleAfter.last?.id
            }
        }

        recentlyDeletedDeal = removed
        showToast("已删除「\(String(removed.title.prefix(18)))」", duration: 5, keepUndoDelete: true)
    }

    public func undoDeleteDeal() {
        guard let restored = recentlyDeletedDeal else { return }
        recentlyDeletedDeal = nil
        deals.insert(restored, at: 0)
        try? database.upsertDeal(restored)
        selectedDealID = restored.id
        showToast("已恢复「\(String(restored.title.prefix(18)))」")
    }

    public func undoLastReanalysis() {
        guard let pending = pendingUndoDeal,
              let idx = deals.firstIndex(where: { $0.id == pending.id }) else {
            return
        }
        deals[idx] = pending.previous
        try? database.upsertDeal(pending.previous)
        pendingUndoDeal = nil
        showToast("已撤销到上一版识别结果")
    }

    public func clearExpiredDeals() {
        let removed = (try? database.deleteExpiredDeals()) ?? 0
        deals.removeAll(where: { $0.status == .expired })
        showToast("已清理 \(removed) 条过期优惠")
    }

    public func resetAllLocalData() {
        try? database.resetAllData()
        deals = []
        scanLogs = []
        failedScanLogs = []
        failedScanLogsCount = 0
        selectedDealID = nil
        selectedLogID = nil
        selectedDestination = .pendingRewards
        showToast("已清空全部本地数据")
    }

    public func refreshExpiredStatuses(now: Date = Date()) {
        var changed = false
        for idx in deals.indices {
            if deals[idx].status == .unused && !deals[idx].isDone && deals[idx].isExpiredOrStale(now: now) {
                deals[idx].status = .expired
                try? database.upsertDeal(deals[idx])
                changed = true
            }
        }
        if changed {
            deals.sort { $0.discoveredAt > $1.discoveredAt }
        }
    }

    // MARK: - Unified Deal Ingestion Side-Effects

    @discardableResult
    private func applyIngestionSideEffects(
        _ outcome: DealIngestionPipeline.Outcome,
        notifyUser: Bool
    ) -> String? {
        if let dealToPersist = outcome.dealToPersist {
            try? database.upsertDeal(dealToPersist)
            notifySyncDirtyIfEnabled()
        }
        if let completedCampaign = outcome.autoCompletedCampaign {
            try? database.upsertDeal(completedCampaign)
            notifySyncDirtyIfEnabled()
            if completedCampaign.status == .used {
                notifications.cancelReminders(for: completedCampaign.id)
            }
        }
        if outcome.shouldNotifyNewDeal && notifyUser && settings.notifyNewDeals,
           case .inserted(let deal) = outcome.action {
            notifications.notifyNewDeal(deal)
        }
        if let reminderDeal = outcome.dealToScheduleReminder {
            notifications.scheduleExpiryReminder(for: reminderDeal, leadHours: settings.expiryReminderLeadTime.rawValue)
        }
        return outcome.autoCompletedCampaign?.title
    }

    // MARK: - Messages Auto-Monitoring

    public func startMessagesMonitoring() {
        guard permissionStatus == .authorized else { return }
        if database.loadLastMessageRowID() == nil {
            if let latest = try? messagesReader.latestRowID() {
                try? database.saveLastMessageRowID(latest)
            }
        }
        messagesReader.startMonitoring { [weak self] in
            Task { @MainActor [weak self] in
                await self?.pollNewMessages()
            }
        }
    }

    public func pollNewMessages() async {
        guard settings.messagesMonitoringEnabled,
              permissionStatus == .authorized,
              !isMonitoringPollActive,
              scanProgress == nil else {
            return
        }

        isMonitoringPollActive = true
        defer { isMonitoringPollActive = false }

        var cursor = database.loadLastMessageRowID() ?? ((try? messagesReader.latestRowID()) ?? 0)
        let pageSize = 100
        let maxPagesPerPoll = 10

        for _ in 0..<maxPagesPerPoll {
            guard settings.messagesMonitoringEnabled, scanProgress == nil else { break }
            guard let newMessages = try? await messagesReader.fetchMessagesAsync(afterRowID: cursor, limit: pageSize),
                  !newMessages.isEmpty else {
                break
            }

            var maxRowID = cursor
            for message in newMessages {
                maxRowID = max(maxRowID, message.rowID)
                let outcome = await processIncomingMessage(message, rescanMode: .unscannedAndFailed, notifyUser: true)
                if case .foundDeal = outcome {
                    globalErrorBanner = nil
                }
            }
            cursor = maxRowID
            try? database.saveLastMessageRowID(cursor)
            if newMessages.count < pageSize {
                break
            }
        }
    }

    // MARK: - Manual Batch Rescan

    public func estimateMessageCount(from startDate: Date, to endDate: Date) -> Int {
        guard permissionStatus == .authorized else { return 0 }
        return (try? messagesReader.countMessages(from: startDate, to: endDate)) ?? 0
    }

    public func startManualRescan(from startDate: Date, to endDate: Date, mode: RescanMode) {
        guard permissionStatus == .authorized else {
            globalErrorBanner = "未获得「完全磁盘访问权限」，无法读取 macOS 信息。"
            return
        }
        batchScanTask?.cancel()

        batchScanTask = Task { [weak self] in
            guard let self else { return }
            do {
                scanProgress = ScanProgress(total: 0, completed: 0, newlyFound: 0, isPaused: false, statusLabel: "正在读取信息库…")
                globalErrorBanner = nil
                let messages = try await messagesReader.fetchMessagesAsync(from: startDate, to: endDate, limit: 500_000)
                if Task.isCancelled {
                    scanProgress = nil
                    return
                }
                if messages.isEmpty {
                    scanProgress = nil
                    showToast("所选时间范围内没有新消息")
                    return
                }

                scanProgress = ScanProgress(total: messages.count, completed: 0, newlyFound: 0, isPaused: false, statusLabel: "正在扫描")

                var foundCount = 0
                var analyzedCount = 0
                var skippedCount = 0
                var failedCount = 0
                var consecutiveFailures = 0

                let persistedProcessed = database.loadProcessedNonFailedKeys()
                let dealMessageIDs = Set(deals.compactMap(\.sourceMessageID))
                let dealHashes = Set(deals.map(\.contentHash).filter { !$0.isEmpty })

                var toAnalyze: [IncomingMessage] = []
                for message in messages {
                    let hash = DeduplicationService.contentHash(text: message.text, imagePaths: message.attachmentPaths)
                    let inDeals = dealMessageIDs.contains(message.sourceMessageID) || dealHashes.contains(hash)
                    let inProcessedLogs = persistedProcessed.messageIDs.contains(message.sourceMessageID) || persistedProcessed.contentHashes.contains(hash)
                    let shouldSkip: Bool = switch mode {
                    case .unscannedAndFailed: inDeals || inProcessedLogs
                    case .includeNotDeals: inDeals
                    case .full: false
                    }
                    if shouldSkip {
                        skippedCount += 1
                    } else {
                        toAnalyze.append(message)
                    }
                }
                scanProgress?.completed = skippedCount

                let settingsSnapshot = settings
                let analyzer = aiAnalyzer
                let providerFallback = activeEngineLabel
                let maxConcurrency: Int = switch settingsSnapshot.aiEngineMode {
                case .appleOnDevice: 2
                case .applePCC: 3
                case .cloudAPI: settingsSnapshot.clampedCloudConcurrency
                }

                if settingsSnapshot.aiEngineMode == .appleOnDevice || settingsSnapshot.aiEngineMode == .cloudAPI {
                    // Decoupled unified concurrency pool: Stage-1 dense/compact batch triage and Stage-2 full
                    // extraction share all worker slots so high-speed LAN/Cloud APIs stay 100% saturated
                    // with zero head-of-line blocking when multiple deals hit in the same batch.
                    enum BatchPoolEvent: Sendable {
                        case triageCompleted(
                            rejected: [IncomingMessage],
                            hits: [IncomingMessage],
                            failures: [(IncomingMessage, Error)]
                        )
                        case extractionCompleted(IncomingMessage, Result<DealAnalysisResult, Error>)
                    }

                    let isCloudMode = settingsSnapshot.aiEngineMode == .cloudAPI
                    let batchMaxCount = isCloudMode ? settingsSnapshot.clampedCloudBatchSize : 6
                    let batchMaxChars = isCloudMode ? settingsSnapshot.cloudBatchMaxChars : 1200

                    let textOnlyMessages = toAnalyze.filter { $0.attachmentPaths.isEmpty }
                    let imageMessages = toAnalyze.filter { !$0.attachmentPaths.isEmpty }

                    let triageChunks: [[IncomingMessage]] = AIAnalyzerService.makeDenseTriageChunks(
                        items: textOnlyMessages,
                        maxCount: batchMaxCount,
                        maxChars: batchMaxChars,
                        textLength: { $0.text.count }
                    )

                    await withTaskGroup(of: BatchPoolEvent.self) { group in
                        var nextChunkIndex = 0
                        var pendingStage2: [IncomingMessage] = imageMessages
                        var activeTasks = 0
                        var lastProgressFlush = Date.distantPast

                        func enqueueExtraction(_ message: IncomingMessage, into group: inout TaskGroup<BatchPoolEvent>) {
                            activeTasks += 1
                            group.addTask {
                                let input = DealAnalysisInput(
                                    sender: message.sender,
                                    text: message.text,
                                    imageURLs: message.attachmentPaths.map { URL(fileURLWithPath: $0) },
                                    receivedAt: message.date,
                                    sourceKind: .messages,
                                    sourceMessageID: message.sourceMessageID
                                )
                                do {
                                    let res = try await analyzer.analyze(input: input, settings: settingsSnapshot, skipStage1Triage: true)
                                    return .extractionCompleted(message, .success(res))
                                } catch {
                                    return .extractionCompleted(message, .failure(error))
                                }
                            }
                        }

                        func enqueueTriageChunk(_ chunk: [IncomingMessage], into group: inout TaskGroup<BatchPoolEvent>) {
                            activeTasks += 1
                            group.addTask {
                                let verdicts: [Result<Bool, Error>] = if isCloudMode {
                                    await analyzer.triageChunkWithCloudAPI(
                                        texts: chunk.map(\.text),
                                        settings: settingsSnapshot
                                    )
                                } else {
                                    await analyzer.triageChunkWithAppleOnDevice(
                                        texts: chunk.map(\.text),
                                        settings: settingsSnapshot
                                    )
                                }

                                var rejected: [IncomingMessage] = []
                                var hits: [IncomingMessage] = []
                                var failures: [(IncomingMessage, Error)] = []
                                for (message, verdict) in zip(chunk, verdicts) {
                                    switch verdict {
                                    case .success(false): rejected.append(message)
                                    case .success(true): hits.append(message)
                                    case .failure(let err): failures.append((message, err))
                                    }
                                }
                                return .triageCompleted(rejected: rejected, hits: hits, failures: failures)
                            }
                        }

                        func fillPool(into group: inout TaskGroup<BatchPoolEvent>) {
                            while activeTasks < maxConcurrency {
                                // Prioritize Stage-2 extractions so discovered deals stream into the UI immediately.
                                if !pendingStage2.isEmpty {
                                    let nextMsg = pendingStage2.removeFirst()
                                    enqueueExtraction(nextMsg, into: &group)
                                } else if nextChunkIndex < triageChunks.count {
                                    let chunk = triageChunks[nextChunkIndex]
                                    nextChunkIndex += 1
                                    enqueueTriageChunk(chunk, into: &group)
                                } else {
                                    break
                                }
                            }
                        }

                        fillPool(into: &group)

                        while let event = await group.next() {
                            activeTasks -= 1
                            var foundNewDeal = false

                            switch event {
                            case .triageCompleted(let rejected, let hits, let failures):
                                if !rejected.isEmpty || !hits.isEmpty {
                                    consecutiveFailures = 0
                                }
                                if !rejected.isEmpty {
                                    analyzedCount += rejected.count
                                    let now = Date()
                                    let rejectedLogs: [ScanLogEntry] = rejected.map { message in
                                        let baseText = message.text.isEmpty ? "[图片] \(message.attachmentPaths.count) 张" : message.text
                                        let snippet = baseText.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
                                        return ScanLogEntry(
                                            timestamp: now,
                                            messageDate: message.date,
                                            sourceKind: .messages,
                                            sender: message.sender,
                                            sourceMessageID: message.sourceMessageID,
                                            contentHash: DeduplicationService.contentHash(text: message.text, imagePaths: message.attachmentPaths),
                                            snippet: String(snippet.prefix(120)),
                                            rawText: message.text,
                                            imageFilePaths: message.attachmentPaths,
                                            outcome: .notDeal,
                                            aiReason: "批量快筛判定为非目标优惠",
                                            errorMessage: nil,
                                            providerName: providerFallback,
                                            linkedDealID: nil
                                        )
                                    }
                                    try? database.upsertScanLogs(rejectedLogs)
                                    if selectedDestination == .scanLog {
                                        scanLogs.insert(contentsOf: rejectedLogs, at: 0)
                                        if scanLogs.count > 500 {
                                            scanLogs = Array(scanLogs.prefix(500))
                                        }
                                    }
                                }
                                for (message, err) in failures {
                                    analyzedCount += 1
                                    failedCount += 1
                                    consecutiveFailures += 1
                                    _ = applyAnalysisResult(
                                        .failure(err),
                                        for: message,
                                        notifyUser: false,
                                        fallbackProviderName: providerFallback,
                                        deferLogUIRefresh: selectedDestination != .scanLog,
                                        suppressGlobalErrorBanner: consecutiveFailures < 5
                                    )
                                }
                                if !hits.isEmpty {
                                    pendingStage2.append(contentsOf: hits)
                                }

                            case .extractionCompleted(let message, let result):
                                analyzedCount += 1
                                switch result {
                                case .success:
                                    consecutiveFailures = 0
                                case .failure:
                                    failedCount += 1
                                    consecutiveFailures += 1
                                }
                                let found = applyAnalysisResult(
                                    result,
                                    for: message,
                                    notifyUser: false,
                                    fallbackProviderName: providerFallback,
                                    deferLogUIRefresh: selectedDestination != .scanLog,
                                    suppressGlobalErrorBanner: consecutiveFailures < 5
                                )
                                if found {
                                    foundCount += 1
                                    foundNewDeal = true
                                    if selectedDealID == nil {
                                        syncSelectionWithFilteredList()
                                    }
                                }
                            }

                            let now = Date()
                            if foundNewDeal || now.timeIntervalSince(lastProgressFlush) >= 0.25 || (skippedCount + analyzedCount) == messages.count {
                                scanProgress?.completed = skippedCount + analyzedCount
                                scanProgress?.newlyFound = foundCount
                                lastProgressFlush = now
                            }

                            if Task.isCancelled {
                                group.cancelAll()
                                break
                            }
                            while scanProgress?.isPaused == true {
                                if Task.isCancelled { break }
                                try? await Task.sleep(for: .milliseconds(200))
                            }
                            if Task.isCancelled {
                                group.cancelAll()
                                break
                            }

                            fillPool(into: &group)
                            await Task.yield()
                        }
                    }
                } else {
                    await withTaskGroup(of: (IncomingMessage, Result<DealAnalysisResult, Error>).self) { group in
                        var nextIndex = 0

                        while nextIndex < toAnalyze.count || !group.isEmpty {
                            if Task.isCancelled {
                                group.cancelAll()
                                break
                            }
                            while scanProgress?.isPaused == true {
                                if Task.isCancelled { break }
                                try? await Task.sleep(for: .milliseconds(200))
                            }
                            if Task.isCancelled {
                                group.cancelAll()
                                break
                            }

                            var activeWorkers = 0
                            while activeWorkers < maxConcurrency && nextIndex < toAnalyze.count {
                                let message = toAnalyze[nextIndex]
                                nextIndex += 1
                                activeWorkers += 1
                                let input = DealAnalysisInput(
                                    sender: message.sender,
                                    text: message.text,
                                    imageURLs: message.attachmentPaths.map { URL(fileURLWithPath: $0) },
                                    receivedAt: message.date,
                                    sourceKind: .messages,
                                    sourceMessageID: message.sourceMessageID
                                )
                                group.addTask {
                                    do {
                                        let res = try await analyzer.analyze(input: input, settings: settingsSnapshot)
                                        return (message, .success(res))
                                    } catch {
                                        return (message, .failure(error))
                                    }
                                }
                            }

                            var lastProgressFlush = Date.distantPast
                            while let (message, result) = await group.next() {
                                analyzedCount += 1
                                switch result {
                                case .success: consecutiveFailures = 0
                                case .failure:
                                    failedCount += 1
                                    consecutiveFailures += 1
                                }
                                let found = applyAnalysisResult(
                                    result,
                                    for: message,
                                    notifyUser: false,
                                    fallbackProviderName: providerFallback,
                                    deferLogUIRefresh: selectedDestination != .scanLog,
                                    suppressGlobalErrorBanner: consecutiveFailures < 5
                                )
                                if found { foundCount += 1 }

                                let now = Date()
                                if found || now.timeIntervalSince(lastProgressFlush) >= 0.25 || (skippedCount + analyzedCount) == messages.count {
                                    scanProgress?.completed = skippedCount + analyzedCount
                                    scanProgress?.newlyFound = foundCount
                                    lastProgressFlush = now
                                }

                                if Task.isCancelled {
                                    group.cancelAll()
                                    break
                                }
                                while scanProgress?.isPaused == true {
                                    if Task.isCancelled { break }
                                    try? await Task.sleep(for: .milliseconds(200))
                                }
                                if Task.isCancelled {
                                    group.cancelAll()
                                    break
                                }

                                if nextIndex < toAnalyze.count {
                                    let nextMessage = toAnalyze[nextIndex]
                                    nextIndex += 1
                                    let nextInput = DealAnalysisInput(
                                        sender: nextMessage.sender,
                                        text: nextMessage.text,
                                        imageURLs: nextMessage.attachmentPaths.map { URL(fileURLWithPath: $0) },
                                        receivedAt: nextMessage.date,
                                        sourceKind: .messages,
                                        sourceMessageID: nextMessage.sourceMessageID
                                    )
                                    group.addTask {
                                        do {
                                            let res = try await analyzer.analyze(input: nextInput, settings: settingsSnapshot)
                                            return (nextMessage, .success(res))
                                        } catch {
                                            return (nextMessage, .failure(error))
                                        }
                                    }
                                }
                            }
                        }
                    }
                }

                reloadScanLogsFromDisk()

                if let maxRow = messages.map(\.rowID).max() {
                    let currentCursor = database.loadLastMessageRowID() ?? 0
                    if maxRow > currentCursor {
                        try? database.saveLastMessageRowID(maxRow)
                    }
                }

                let finalFound = scanProgress?.newlyFound ?? 0
                scanProgress = nil
                let failedSuffix = failedCount > 0 ? "（\(failedCount) 条失败，可在扫描记录重扫）" : ""
                let summary: String
                if Task.isCancelled {
                    summary = "已取消扫描：分析 \(analyzedCount) 条，发现 \(finalFound) 条优惠\(failedSuffix)"
                } else if skippedCount > 0 && analyzedCount == 0 {
                    summary = "共 \(skippedCount) 条均已扫描过，如需重跑请选「含此前判定非优惠项」或「全量重新分析」"
                } else if skippedCount > 0 {
                    summary = "扫描完成：分析 \(analyzedCount) 条（跳过 \(skippedCount) 条已扫），发现 \(finalFound) 条优惠\(failedSuffix)"
                } else {
                    summary = "扫描完成：分析 \(analyzedCount) 条，发现 \(finalFound) 条优惠\(failedSuffix)"
                }
                showToast(summary)
            } catch {
                scanProgress = nil
                globalErrorBanner = "读取信息失败：\(error.localizedDescription)"
            }
        }
    }

    public func retryAllFailedLogs() {
        reloadScanLogsFromDisk()
        let targets = failedScanLogs
        guard !targets.isEmpty else {
            showToast("当前没有待重试的失败记录")
            return
        }
        batchScanTask?.cancel()

        batchScanTask = Task { [weak self] in
            guard let self else { return }
            scanProgress = ScanProgress(total: targets.count, completed: 0, newlyFound: 0, isPaused: false, statusLabel: "正在重试失败项")
            let settingsSnapshot = settings
            let analyzer = aiAnalyzer
            let maxConcurrency: Int = switch settingsSnapshot.aiEngineMode {
            case .appleOnDevice: 2
            case .applePCC: 3
            case .cloudAPI: min(12, settingsSnapshot.clampedCloudConcurrency)
            }

            var resolvedCount = 0
            var newlyFoundCount = 0
            var stillFailedCount = 0
            var completedCount = 0

            await withTaskGroup(of: (ScanLogEntry, Result<DealAnalysisResult, Error>).self) { group in
                var nextIdx = 0
                func enqueueNext(into group: inout TaskGroup<(ScanLogEntry, Result<DealAnalysisResult, Error>)>) {
                    guard nextIdx < targets.count else { return }
                    let entry = targets[nextIdx]
                    nextIdx += 1
                    let input = DealAnalysisInput(
                        sender: entry.sender,
                        text: entry.rawText,
                        imageURLs: entry.imageFilePaths.map { URL(fileURLWithPath: $0) },
                        receivedAt: entry.effectiveMessageDate,
                        sourceKind: entry.sourceKind,
                        sourceMessageID: entry.sourceMessageID
                    )
                    group.addTask {
                        do {
                            let res = try await analyzer.analyze(input: input, settings: settingsSnapshot, skipStage1Triage: true)
                            return (entry, .success(res))
                        } catch {
                            return (entry, .failure(error))
                        }
                    }
                }

                for _ in 0..<min(maxConcurrency, targets.count) {
                    enqueueNext(into: &group)
                }

                while let (entry, outcome) = await group.next() {
                    completedCount += 1
                    var updated = entry
                    switch outcome {
                    case .success(let result):
                        resolvedCount += 1
                        updated.aiReason = result.reason
                        updated.errorMessage = nil
                        updated.providerName = result.providerName
                        if result.isDeal {
                            let input = DealAnalysisInput(
                                sender: entry.sender,
                                text: entry.rawText,
                                imageURLs: entry.imageFilePaths.map { URL(fileURLWithPath: $0) },
                                receivedAt: entry.effectiveMessageDate,
                                sourceKind: entry.sourceKind,
                                sourceMessageID: entry.sourceMessageID
                            )
                            let ingested = DealIngestionPipeline.ingest(
                                result: result,
                                input: input,
                                persistedImagePaths: entry.imageFilePaths,
                                deals: &deals,
                                duplicateHandling: .autoMerge,
                                notifyUser: false
                            )
                            applyIngestionSideEffects(ingested, notifyUser: false)
                            if case .inserted = ingested.action {
                                newlyFoundCount += 1
                            }
                            updated.aiReason = ingested.logReason
                            updated.linkedDealID = ingested.linkedDealID
                            updated.outcome = .archived
                        } else {
                            updated.outcome = .notDeal
                        }
                        try? database.upsertScanLog(updated)
                    case .failure(let err):
                        stillFailedCount += 1
                        updated.errorMessage = err.localizedDescription
                        try? database.upsertScanLog(updated)
                    }

                    scanProgress?.completed = completedCount
                    scanProgress?.newlyFound = newlyFoundCount
                    if Task.isCancelled {
                        group.cancelAll()
                        break
                    }
                    enqueueNext(into: &group)
                }
            }

            reloadScanLogsFromDisk()
            if selectedDestination == .failedLogs {
                syncSelectionWithFilteredList()
            }
            scanProgress = nil
            showToast("重试完成：成功 \(resolvedCount) 条（新收录 \(newlyFoundCount) 条），仍失败 \(stillFailedCount) 条")
        }
    }

    public func dismissFailedLog(_ entry: ScanLogEntry) {
        var updated = entry
        updated.outcome = .notDeal
        updated.errorMessage = nil
        updated.aiReason = "用户已人工核对，标记为非目标优惠"
        try? database.upsertScanLog(updated)
        reloadScanLogsFromDisk()
        if selectedLogID == entry.id {
            selectedLogID = failedScanLogs.first?.id
        }
        showToast("已移出失败列表")
    }

    public func togglePauseScan() {
        scanProgress?.isPaused.toggle()
    }

    public func cancelBatchScan() {
        batchScanTask?.cancel()
        batchScanTask = nil
        scanProgress = nil
    }

    // MARK: - Single Item & Snippet Rescan

    public func reanalyzeDeal(_ deal: DealItem, overrideMode: AIEngineMode? = nil, userHint: String? = nil) async {
        reanalyzingDealID = deal.id
        defer { reanalyzingDealID = nil }

        let previous = deal
        let otherDeals = deals.filter { $0.id != deal.id }
        let input = DealAnalysisInput(
            sender: deal.sender,
            text: deal.rawText,
            imageURLs: deal.imageFilePaths.map { URL(fileURLWithPath: $0) },
            receivedAt: deal.discoveredAt,
            sourceKind: deal.sourceKind,
            sourceMessageID: deal.sourceMessageID,
            userHint: userHint,
            feedbackExamples: UserFeedbackMemory.retrieveRelevantExamples(for: deal.rawText, from: otherDeals)
        )

        do {
            let result = try await aiAnalyzer.analyze(input: input, settings: settings, overrideMode: overrideMode)
            var updated = deal
            updated.offerKind = result.offerKind
            if result.offerKind == .campaign {
                var mergedCampaign = result.campaignDetails ?? CampaignDetails(rewardDescription: result.benefitSummary)
                // Preserve user's tracked progress history when re-analyzing.
                if let existing = deal.campaign {
                    mergedCampaign.currentValue = existing.currentValue
                    mergedCampaign.stage = existing.stage
                    mergedCampaign.progressHistory = existing.progressHistory
                    mergedCampaign.linkedRewardDealIDs = existing.linkedRewardDealIDs
                    mergedCampaign.completedCycles = existing.completedCycles
                }
                updated.campaign = mergedCampaign
            } else {
                updated.campaign = nil
            }
            if !result.issuerName.isEmpty { updated.issuerName = result.issuerName }
            updated.domain = result.domain
            if !result.title.isEmpty { updated.title = result.title }
            if !result.benefitSummary.isEmpty { updated.benefitSummary = result.benefitSummary }
            updated.conditions = result.conditions
            updated.startTime = result.startTime
            updated.expireTime = result.expireTime
            updated.rawTimeText = result.rawTimeText
            updated.actionEntries = result.actionEntries
            updated.confidence = result.confidence
            updated.needsReview = result.needsReview
            updated.aiReason = result.reason
            if !result.ocrText.isEmpty { updated.ocrText = result.ocrText }

            if let idx = deals.firstIndex(where: { $0.id == deal.id }) {
                deals[idx] = updated
                try? database.upsertDeal(updated)
                pendingUndoDeal = (deal.id, previous)
                showToast("已更新识别结果")
            }
        } catch {
            globalErrorBanner = "重新分析失败：\(error.localizedDescription)"
        }
    }

    public func scanSelectedSnippet(_ snippet: String, from parentDeal: DealItem) async {
        let trimmed = snippet.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        reanalyzingDealID = parentDeal.id
        defer { reanalyzingDealID = nil }

        let input = DealAnalysisInput(
            sender: parentDeal.sender,
            text: trimmed,
            receivedAt: parentDeal.discoveredAt,
            sourceKind: .snippetRescan
        )

        do {
            let result = try await aiAnalyzer.analyze(input: input, settings: settings)
            if result.isDeal {
                let newDeal = DealIngestionPipeline.buildDealItem(
                    from: result,
                    input: input,
                    persistedImagePaths: [],
                    parentDealID: parentDeal.id
                )
                deals.insert(newDeal, at: 0)
                try? database.upsertDeal(newDeal)
                notifications.scheduleExpiryReminder(for: newDeal, leadHours: settings.expiryReminderLeadTime.rawValue)
                selectedDealID = newDeal.id
                showToast("已从选中文本提取新\(newDeal.offerKind.displayName)")
            } else {
                showToast("选中文本未识别为目标优惠：\(result.reason)")
            }
        } catch {
            globalErrorBanner = "片段扫描失败：\(error.localizedDescription)"
        }
    }

    public func reanalyzeLogEntry(_ entry: ScanLogEntry, overrideMode: AIEngineMode? = nil, userHint: String? = nil) async {
        let input = DealAnalysisInput(
            sender: entry.sender,
            text: entry.rawText,
            imageURLs: entry.imageFilePaths.map { URL(fileURLWithPath: $0) },
            receivedAt: entry.effectiveMessageDate,
            sourceKind: entry.sourceKind,
            sourceMessageID: entry.sourceMessageID,
            userHint: userHint
        )
        do {
            let result = try await aiAnalyzer.analyze(input: input, settings: settings, overrideMode: overrideMode)
            var updatedEntry = entry
            updatedEntry.aiReason = result.reason
            updatedEntry.errorMessage = nil
            updatedEntry.providerName = result.providerName

            if result.isDeal {
                let ingested = DealIngestionPipeline.ingest(
                    result: result,
                    input: input,
                    persistedImagePaths: entry.imageFilePaths,
                    deals: &deals,
                    duplicateHandling: .autoMerge,
                    notifyUser: false
                )
                applyIngestionSideEffects(ingested, notifyUser: false)
                updatedEntry.aiReason = ingested.logReason
                updatedEntry.outcome = .archived
                updatedEntry.linkedDealID = ingested.linkedDealID
                if let targetID = ingested.linkedDealID,
                   let targetDeal = deals.first(where: { $0.id == targetID }) {
                    selectedDestination = targetDeal.offerKind == .campaign ? .activeCampaigns : .pendingRewards
                    selectedDealID = targetDeal.id
                    showToast("重新分析命中\(targetDeal.offerKind.displayName)，已收录")
                }
            } else {
                updatedEntry.outcome = .notDeal
                showToast("重新分析结果仍为非目标优惠")
            }

            if let idx = scanLogs.firstIndex(where: { $0.id == entry.id }) {
                scanLogs[idx] = updatedEntry
            }
            try? database.upsertScanLog(updatedEntry)
            reloadScanLogsFromDisk()
        } catch {
            globalErrorBanner = "重新分析失败：\(error.localizedDescription)"
        }
    }

    public func recoverLogEntryAsDeal(_ entry: ScanLogEntry) {
        let deal = DealItem(
            offerKind: .reward,
            issuerName: entry.sender.isEmpty ? "未注明机构" : entry.sender,
            domain: .bank,
            title: String(entry.snippet.prefix(40)),
            benefitSummary: "手动从扫描记录捞回，请补充关键信息",
            needsReview: true,
            aiReason: entry.aiReason.isEmpty ? "用户手动捞回" : entry.aiReason,
            status: .unused,
            isRead: false,
            sourceKind: entry.sourceKind,
            sender: entry.sender,
            sourceMessageID: entry.sourceMessageID,
            contentHash: entry.contentHash,
            rawText: entry.rawText,
            imageFilePaths: entry.imageFilePaths,
            discoveredAt: entry.effectiveMessageDate,
            userEdited: true
        )
        deals.insert(deal, at: 0)
        try? database.upsertDeal(deal)

        if let idx = scanLogs.firstIndex(where: { $0.id == entry.id }) {
            scanLogs[idx].outcome = .archived
            scanLogs[idx].linkedDealID = deal.id
            try? database.upsertScanLog(scanLogs[idx])
        } else {
            var updated = entry
            updated.outcome = .archived
            updated.errorMessage = nil
            updated.linkedDealID = deal.id
            try? database.upsertScanLog(updated)
        }
        reloadScanLogsFromDisk()

        selectedDestination = .pendingRewards
        selectedDealID = deal.id
        showToast("已捞回至「待领奖励」")
    }

    // MARK: - Quick Paste / Drag-and-Drop Import

    public func openQuickImportFromClipboard() {
        let pasteboard = NSPasteboard.general
        var pastedText = ""
        var imageURLs: [URL] = []

        if let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] {
            for url in urls {
                let ext = url.pathExtension.lowercased()
                if ["png", "jpg", "jpeg", "heic", "webp", "tiff", "gif"].contains(ext) {
                    imageURLs.append(url)
                }
            }
        }

        if imageURLs.isEmpty, let image = NSImage(pasteboard: pasteboard), let savedURL = persistTempImage(image) {
            imageURLs.append(savedURL)
        }

        if let str = pasteboard.string(forType: .string) {
            pastedText = str
        }

        quickImportInitialText = pastedText
        quickImportInitialImageURLs = imageURLs
        showQuickImportSheet = true
    }

    public func openQuickImportWithDroppedURLs(_ urls: [URL]) {
        var images: [URL] = []
        var texts: [String] = []

        for url in urls {
            let ext = url.pathExtension.lowercased()
            if ["png", "jpg", "jpeg", "heic", "webp", "tiff", "gif"].contains(ext) {
                images.append(url)
            } else if ["txt", "md"].contains(ext), let text = try? String(contentsOf: url, encoding: .utf8) {
                texts.append(text)
            }
        }

        quickImportInitialText = texts.joined(separator: "\n\n")
        quickImportInitialImageURLs = images
        showQuickImportSheet = true
    }

    public func runQuickImport(text: String, imageURLs: [URL], sourceNote: String) async -> QuickImportOutcome {
        let persistedPaths = persistAttachments(from: imageURLs)
        let persistedURLs = persistedPaths.map { URL(fileURLWithPath: $0) }
        let kind: SourceKind = persistedPaths.isEmpty ? .manualPaste : .manualImage
        let sender = sourceNote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "手动录入" : sourceNote.trimmingCharacters(in: .whitespacesAndNewlines)

        // When user pastes a bare URL (no screenshot and minimal copy), fetch page metadata (HTTP + headless WKWebView).
        var enrichedText = text
        if persistedPaths.isEmpty,
           URLMetadataService.isMostlyBareURL(text),
           let url = URLMetadataService.extractFirstURL(from: text) {
            let meta = await URLMetadataService.fetchMetadata(for: url)
            if meta.hasUsefulContent {
                enrichedText = "\(text)\n\n\(meta.combinedSummary)"
            } else if meta.isOpaqueAppRedirect {
                let placeholderDeal = DealItem(
                    issuerName: url.host ?? "未注明机构",
                    title: url.host ?? "活动链接",
                    actionEntries: [ActionEntry(kind: .link, label: "活动链接", value: url.absoluteString, verifiedInSource: true)],
                    sourceKind: .manualPaste,
                    sender: sender,
                    rawText: text
                )
                return .notDeal(
                    reason: "该链接为 App 加密唤起页，网页本身不含活动文案。请返回补充粘贴活动标题，或直接拖入微信/银行卡片截图（链接已保留）。",
                    candidate: placeholderDeal
                )
            }
        }

        let input = DealAnalysisInput(
            sender: sender,
            text: enrichedText,
            imageURLs: persistedURLs,
            receivedAt: Date(),
            sourceKind: kind,
            feedbackExamples: UserFeedbackMemory.retrieveRelevantExamples(for: enrichedText, from: deals)
        )

        do {
            let results = try await aiAnalyzer.analyzeMultiple(input: input, settings: settings)
            let validResults = results.filter(\.isDeal)

            if validResults.isEmpty {
                let first = results.first
                let fallbackCandidate = first.map {
                    DealIngestionPipeline.buildDealItem(from: $0, input: input, persistedImagePaths: persistedPaths)
                } ?? DealItem(issuerName: "未注明机构", title: String(text.prefix(32)), rawText: text, imageFilePaths: persistedPaths)
                let reason = first?.reason ?? ""
                recordLog(
                    for: input,
                    persistedPaths: persistedPaths,
                    outcome: .notDeal,
                    reason: reason,
                    errorMessage: nil,
                    providerName: first?.providerName ?? activeEngineLabel,
                    linkedDealID: nil
                )
                return .notDeal(reason: reason.isEmpty ? "不属于当前关注的银行、卡组织、支付平台或航司优惠活动" : reason, candidate: fallbackCandidate)
            }

            if validResults.count == 1, let result = validResults.first {
                let candidatePreview = DealIngestionPipeline.buildDealItem(from: result, input: input, persistedImagePaths: persistedPaths)
                if case .unique = DeduplicationService.findDuplicate(for: candidatePreview, in: deals) {
                    let grayZone = DeduplicationService.findGrayZoneCandidates(for: candidatePreview, in: deals)
                    for item in grayZone {
                        if await aiAnalyzer.judgeSameOffer(candidate: candidatePreview, existing: item.existing, settings: settings) {
                            return .duplicate(existing: item.existing, candidate: candidatePreview)
                        }
                    }
                }
                let ingested = DealIngestionPipeline.ingest(
                    result: result,
                    input: input,
                    persistedImagePaths: persistedPaths,
                    deals: &deals,
                    duplicateHandling: .reportDuplicate,
                    notifyUser: false
                )
                switch ingested.action {
                case .inserted(let savedDeal):
                    let completedTitle = applyIngestionSideEffects(ingested, notifyUser: false)
                    recordLog(for: input, persistedPaths: persistedPaths, outcome: .archived, reason: savedDeal.aiReason, errorMessage: nil, providerName: result.providerName, linkedDealID: savedDeal.id)
                    selectedDestination = savedDeal.offerKind == .campaign ? .activeCampaigns : .pendingRewards
                    selectedDealID = savedDeal.id
                    if let completedTitle {
                        showToast("已收录\(savedDeal.offerKind.displayName)，并自动完成活动「\(completedTitle)」")
                    } else {
                        showToast("已识别并收录\(savedDeal.offerKind.displayName)")
                    }
                    return .saved(savedDeal)
                case .duplicateFound(let existing, let candidate):
                    return .duplicate(existing: existing, candidate: candidate)
                case .updatedExact(let deal), .mergedSimilar(let deal):
                    return .saved(deal)
                }
            }

            // Multiple distinct offers split from one screenshot or pasted list: save each unique deal independently.
            var savedDeals: [DealItem] = []
            var duplicateCount = 0
            for (idx, result) in validResults.enumerated() {
                var segInput = input
                if segInput.text.isEmpty {
                    segInput.text = "\(result.issuerName)：\(result.title)\n\(result.benefitSummary)"
                }
                // Give each split card a distinct contentHash so two cards from the same image never collide on Level-1 hash.
                let segmentHash = DeduplicationService.contentHash(
                    text: "\(result.issuerName)#\(result.title)#\(idx)",
                    imagePaths: persistedPaths
                )
                let ingested = DealIngestionPipeline.ingest(
                    result: result,
                    input: segInput,
                    persistedImagePaths: persistedPaths,
                    deals: &deals,
                    duplicateHandling: .reportDuplicate,
                    notifyUser: false,
                    contentHashOverride: segmentHash
                )
                switch ingested.action {
                case .inserted(let savedDeal):
                    applyIngestionSideEffects(ingested, notifyUser: false)
                    recordLog(
                        for: segInput,
                        persistedPaths: persistedPaths,
                        outcome: .archived,
                        reason: result.reason,
                        errorMessage: nil,
                        providerName: result.providerName,
                        linkedDealID: savedDeal.id
                    )
                    savedDeals.append(savedDeal)
                case .duplicateFound, .updatedExact, .mergedSimilar:
                    duplicateCount += 1
                }
            }

            if let firstSaved = savedDeals.first {
                selectedDestination = firstSaved.offerKind == .campaign ? .activeCampaigns : .pendingRewards
                selectedDealID = firstSaved.id
                let dupSuffix = duplicateCount > 0 ? "（跳过 \(duplicateCount) 条重复）" : ""
                showToast("已拆分并收录 \(savedDeals.count) 条优惠\(dupSuffix)")
                return .savedMultiple(saved: savedDeals, skippedDuplicates: duplicateCount)
            } else {
                showToast("识别到 \(validResults.count) 条活动，均已存在未重复收录")
                return .savedMultiple(saved: [], skippedDuplicates: duplicateCount)
            }
        } catch {
            recordLog(for: input, persistedPaths: persistedPaths, outcome: .failed, reason: "", errorMessage: error.localizedDescription, providerName: activeEngineLabel, linkedDealID: nil)
            return .failed(error.localizedDescription)
        }
    }

    public func commitManualDeal(_ deal: DealItem, mergeInto existingID: UUID? = nil) {
        if let existingID, let idx = deals.firstIndex(where: { $0.id == existingID }) {
            let merged = DeduplicationService.merge(incoming: deal, into: deals[idx])
            deals[idx] = merged
            try? database.upsertDeal(merged)
            selectedDestination = merged.offerKind == .campaign ? .activeCampaigns : .pendingRewards
            selectedDealID = merged.id
            showToast("已合并到已有优惠")
        } else {
            deals.insert(deal, at: 0)
            try? database.upsertDeal(deal)
            selectedDestination = deal.offerKind == .campaign ? .activeCampaigns : .pendingRewards
            selectedDealID = deal.id
            showToast("已收录新\(deal.offerKind.displayName)")
        }
    }

    public func persistTempImage(_ image: NSImage) -> URL? {
        guard let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]) else {
            return nil
        }
        let url = database.attachmentsDirectoryURL.appendingPathComponent("paste-\(UUID().uuidString).png")
        do {
            try png.write(to: url)
            return url
        } catch {
            return nil
        }
    }

    // MARK: - Private Pipeline Helpers

    private enum MessageProcessOutcome {
        case foundDeal
        case analyzedNoDeal
        case skipped
    }

    private func shouldSkipMessage(_ message: IncomingMessage, rescanMode: RescanMode) -> Bool {
        let hash = DeduplicationService.contentHash(text: message.text, imagePaths: message.attachmentPaths)
        let alreadyInDeals = deals.first(where: { $0.sourceMessageID == message.sourceMessageID || $0.contentHash == hash })
        let existingLog = scanLogs.first(where: { $0.sourceMessageID == message.sourceMessageID || $0.contentHash == hash })

        switch rescanMode {
        case .unscannedAndFailed:
            if alreadyInDeals != nil { return true }
            if let log = existingLog, log.outcome != .failed { return true }
            return false
        case .includeNotDeals:
            return alreadyInDeals != nil
        case .full:
            return false
        }
    }

    private func applyAnalysisResult(
        _ outcome: Result<DealAnalysisResult, Error>,
        for message: IncomingMessage,
        notifyUser: Bool,
        fallbackProviderName: String,
        deferLogUIRefresh: Bool = false,
        suppressGlobalErrorBanner: Bool = false
    ) -> Bool {
        let input = DealAnalysisInput(
            sender: message.sender,
            text: message.text,
            imageURLs: message.attachmentPaths.map { URL(fileURLWithPath: $0) },
            receivedAt: message.date,
            sourceKind: .messages,
            sourceMessageID: message.sourceMessageID
        )

        switch outcome {
        case .success(let result):
            guard result.isDeal else {
                recordLog(for: input, persistedPaths: message.attachmentPaths, outcome: .notDeal, reason: result.reason, errorMessage: nil, providerName: result.providerName, linkedDealID: nil, updateMemoryList: !deferLogUIRefresh)
                return false
            }

            let ingested = DealIngestionPipeline.ingest(
                result: result,
                input: input,
                persistedImagePaths: message.attachmentPaths,
                deals: &deals,
                duplicateHandling: .autoMerge,
                notifyUser: notifyUser
            )
            applyIngestionSideEffects(ingested, notifyUser: notifyUser)
            recordLog(
                for: input,
                persistedPaths: message.attachmentPaths,
                outcome: .archived,
                reason: ingested.logReason,
                errorMessage: nil,
                providerName: result.providerName,
                linkedDealID: ingested.linkedDealID,
                updateMemoryList: !deferLogUIRefresh
            )
            if case .inserted = ingested.action {
                return true
            }
            return false
        case .failure(let error):
            recordLog(for: input, persistedPaths: message.attachmentPaths, outcome: .failed, reason: "", errorMessage: error.localizedDescription, providerName: fallbackProviderName, linkedDealID: nil, updateMemoryList: !deferLogUIRefresh)
            if settings.aiEngineMode == .cloudAPI && !suppressGlobalErrorBanner {
                globalErrorBanner = error.localizedDescription
            }
            return false
        }
    }

    private func processIncomingMessage(_ message: IncomingMessage, rescanMode: RescanMode, notifyUser: Bool) async -> MessageProcessOutcome {
        if shouldSkipMessage(message, rescanMode: rescanMode) {
            return .skipped
        }

        let input = DealAnalysisInput(
            sender: message.sender,
            text: message.text,
            imageURLs: message.attachmentPaths.map { URL(fileURLWithPath: $0) },
            receivedAt: message.date,
            sourceKind: .messages,
            sourceMessageID: message.sourceMessageID,
            feedbackExamples: UserFeedbackMemory.retrieveRelevantExamples(for: message.text, from: deals)
        )

        let result: Result<DealAnalysisResult, Error>
        do {
            let analyzed = try await aiAnalyzer.analyze(input: input, settings: settings)
            // Gray-zone cross-source deduplication refinement for live incoming messages.
            if analyzed.isDeal {
                let preview = DealIngestionPipeline.buildDealItem(from: analyzed, input: input, persistedImagePaths: message.attachmentPaths)
                if case .unique = DeduplicationService.findDuplicate(for: preview, in: deals) {
                    let grayZone = DeduplicationService.findGrayZoneCandidates(for: preview, in: deals)
                    for item in grayZone {
                        if await aiAnalyzer.judgeSameOffer(candidate: preview, existing: item.existing, settings: settings),
                           let idx = deals.firstIndex(where: { $0.id == item.existing.id }) {
                            var merged = DeduplicationService.merge(incoming: preview, into: deals[idx])
                            if merged.status == .unused && !merged.isDone && merged.isExpiredOrStale() {
                                merged.status = .expired
                            }
                            deals[idx] = merged
                            try? database.upsertDeal(merged)
                            recordLog(
                                for: input,
                                persistedPaths: message.attachmentPaths,
                                outcome: .archived,
                                reason: "灰区语义判重已合并到：\(item.existing.title)",
                                errorMessage: nil,
                                providerName: analyzed.providerName,
                                linkedDealID: item.existing.id
                            )
                            return .analyzedNoDeal
                        }
                    }
                }
            }
            result = .success(analyzed)
        } catch {
            result = .failure(error)
        }
        let found = applyAnalysisResult(result, for: message, notifyUser: notifyUser, fallbackProviderName: activeEngineLabel)
        return found ? .foundDeal : .analyzedNoDeal
    }

    private func recordLog(
        for input: DealAnalysisInput,
        persistedPaths: [String],
        outcome: ScanOutcome,
        reason: String,
        errorMessage: String?,
        providerName: String,
        linkedDealID: UUID?,
        updateMemoryList: Bool = true
    ) {
        let baseText = input.text.isEmpty ? "[图片] \(persistedPaths.count) 张" : input.text
        let snippet = baseText.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        let entry = ScanLogEntry(
            timestamp: Date(),
            messageDate: input.receivedAt,
            sourceKind: input.sourceKind,
            sender: input.sender,
            sourceMessageID: input.sourceMessageID,
            contentHash: DeduplicationService.contentHash(text: input.text, imagePaths: persistedPaths),
            snippet: String(snippet.prefix(120)),
            rawText: input.text,
            imageFilePaths: persistedPaths,
            outcome: outcome,
            aiReason: reason,
            errorMessage: errorMessage,
            providerName: providerName,
            linkedDealID: linkedDealID
        )
        try? database.upsertScanLog(entry)
        if outcome == .failed {
            failedScanLogsCount += 1
        }
        if updateMemoryList {
            scanLogs.insert(entry, at: 0)
            if scanLogs.count > 500 {
                scanLogs = Array(scanLogs.prefix(500))
            }
            if outcome == .failed {
                failedScanLogs.insert(entry, at: 0)
            }
        }
    }

    private func persistAttachments(from urls: [URL]) -> [String] {
        let dir = database.attachmentsDirectoryURL
        var saved: [String] = []
        for url in urls {
            if url.deletingLastPathComponent().standardizedFileURL == dir.standardizedFileURL {
                saved.append(url.path)
                continue
            }
            let ext = url.pathExtension.isEmpty ? "png" : url.pathExtension
            let dest = dir.appendingPathComponent("img-\(UUID().uuidString).\(ext)")
            if (try? FileManager.default.copyItem(at: url, to: dest)) != nil {
                saved.append(dest.path)
            }
        }
        return saved
    }

    public func openBlankQuickImport() {
        quickImportInitialText = ""
        quickImportInitialImageURLs = []
        showQuickImportSheet = true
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
