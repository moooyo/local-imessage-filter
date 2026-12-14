import DealRadarAppCore
import DealRadarCore
import DealRadarSync
import Foundation
import Observation
import UIKit

@Observable
@MainActor
public final class IOSDealStore {
    private static let regionFilterPrefix = "com.dealradar.ios.regionFilter"
    private static let sortOrderKey = "com.dealradar.ios.sortOrder"

    // MARK: - SQL-Pushed Reactive Projections (Zero Full [DealItem] In-Memory List)

    public var pendingRewardSummaries: [DealSummaryRow] = []
    public var activeCampaignSummaries: [DealSummaryRow] = []
    public var archivedSummaries: [DealSummaryRow] = []
    public var availableRegionCounts: [RegionCountProjection] = []
    public var bucketCounts: SidebarBucketCounts = .zero
    public var earningsSummary: CampaignEarningsSummary = .zero
    public var syncHealth: SyncHealthProjection = .empty

    public var mileageAccounts: [MileageAccount] { mileageStore.accounts }
    public var activeAirlineCampaigns: [DealSummaryRow] { mileageStore.activeAirlineCampaigns }
    public var directAPIEndpointCountByIssuer: [String: Int] { mileageStore.directAPIEndpointCountByIssuer }
    public var recentAPIMileageGainByAccountID: [UUID: Double] { mileageStore.recentAPIMileageGainByAccountID }
    public var recentAPISegmentGainByAccountID: [UUID: Double] { mileageStore.recentAPISegmentGainByAccountID }
    public var refreshingMileageAccountID: UUID? { mileageStore.refreshingAccountID }
    public var isBatchRefreshingMileage: Bool { mileageStore.isBatchRefreshing }

    public var inspectedDealID: UUID?
    public var inspectedDealDetail: DealDetailProjection?
    public var isLoadingInspectedDeal: Bool = false
    public var pendingDeepLinkURL: URL?

    public var rewardsSearchQuery: String = "" {
        didSet {
            if oldValue != rewardsSearchQuery {
                restartRewardsObservation(debounced: true)
            }
        }
    }
    public var campaignsSearchQuery: String = "" {
        didSet {
            if oldValue != campaignsSearchQuery {
                restartCampaignsObservation(debounced: true)
            }
        }
    }
    public var regionFilter: DealRegionFilter = RegionFilterStore.load(prefix: IOSDealStore.regionFilterPrefix) {
        didSet {
            if oldValue != regionFilter {
                RegionFilterStore.save(regionFilter, prefix: Self.regionFilterPrefix)
                restartRewardsObservation(debounced: false)
                restartCampaignsObservation(debounced: false)
            }
        }
    }
    public var sortOrder: DealSortOrder = SortOrderStore.load(key: IOSDealStore.sortOrderKey) {
        didSet {
            if oldValue != sortOrder {
                SortOrderStore.save(sortOrder, key: Self.sortOrderKey)
                restartRewardsObservation(debounced: false)
                restartCampaignsObservation(debounced: false)
            }
        }
    }
    public var sourceFilter: DealSourceFilter? {
        didSet {
            if oldValue != sourceFilter {
                restartRewardsObservation(debounced: false)
                restartCampaignsObservation(debounced: false)
            }
        }
    }

    public static let mileageAutoRefreshIntervalOptions: [Int] = [3, 6, 12, 24]

    public var syncStatus: SyncStatus { syncStore.webDAVStatus }
    public var webDAVSyncEnabled: Bool = false
    public var webDAVBaseURL: String = ""
    public var webDAVUsername: String = ""
    public var isImporting: Bool = false
    public var mileageAutoRefreshEnabled: Bool = true {
        didSet {
            if !isSyncingSettings, oldValue != mileageAutoRefreshEnabled {
                persistMileageAutoRefreshSettings()
            }
        }
    }
    public var mileageAutoRefreshIntervalHours: Int = 6 {
        didSet {
            if !isSyncingSettings, oldValue != mileageAutoRefreshIntervalHours {
                persistMileageAutoRefreshSettings()
            }
        }
    }
    public var toastMessage: String? { toastController.message }

    public let appServices: DealRadarAppServices
    public let mileageStore: MileageWorkspaceStore
    public let syncStore: AppSyncStore
    public let toastController: ToastController

    public var repository: DealRepository { appServices.repository }
    public var aiPipeline: any OfferAIPipeline { appServices.aiPipeline }
    public var notifications: NotificationService { appServices.notifications }
    public var syncCoordinator: UnifiedSyncCoordinator { appServices.syncCoordinator }

    private var isSyncingSettings: Bool = false
    private var settingsSaveTask: Task<Void, Never>?
    private var notificationSubscriberTask: Task<Void, Never>?
    private var rewardsObservationTask: Task<Void, Never>?
    private var campaignsObservationTask: Task<Void, Never>?
    private var archivedObservationTask: Task<Void, Never>?
    private var bucketObservationTask: Task<Void, Never>?
    private var regionCountsObservationTask: Task<Void, Never>?
    private var earningsObservationTask: Task<Void, Never>?
    private var syncHealthObservationTask: Task<Void, Never>?
    private var inspectedDetailTask: Task<Void, Never>?
    private var startupTask: Task<Void, Never>?
    private var dayChangedObserver: NSObjectProtocol?

    public init(repository: DealRepository? = nil, aiPipeline: any OfferAIPipeline) {
        let resolvedRepo: DealRepository
        if let repository {
            resolvedRepo = repository
        } else {
            do {
                // Private app container (`Library/Application Support/DealRadar/dealradar.sqlite`).
                let privateDBURL = try DatabaseContainer.defaultDatabaseURL()
                resolvedRepo = try DealRepository(databaseURL: privateDBURL)
            } catch {
                fatalError("Failed to initialize iOS DealRadar GRDB repository: \(error)")
            }
        }
        let services = DealRadarAppServices(
            repository: resolvedRepo,
            aiPipeline: aiPipeline,
            notifications: NotificationService()
        )
        let toasts = ToastController()
        self.appServices = services
        self.toastController = toasts
        self.mileageStore = MileageWorkspaceStore(
            services: services,
            platformPrefix: "iPhone",
            onToast: { msg in toasts.show(msg) }
        )
        self.syncStore = AppSyncStore(
            coordinator: services.syncCoordinator,
            onToast: { msg, dur in toasts.show(msg, duration: dur) }
        )

        // Attach automatic post-commit subscriber so expiry notifications stay in sync.
        self.notificationSubscriberTask = DealRepositorySubscribers.startNotificationSubscriber(
            repository: self.repository,
            notifications: self.notifications
        )

        self.dayChangedObserver = NotificationCenter.default.addObserver(
            forName: .NSCalendarDayChanged,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                _ = try? await self.repository.rolloverRecurringCampaignsIfNeeded()
                self.startTimeSensitiveObservations()
            }
        }

        let initialSettings = self.repository.loadSettingsSync()
        self.applyLoadedSettings(initialSettings)

        notifications.requestAuthorizationIfPossible()

        startPersistentObservations()
        startTimeSensitiveObservations()

        self.startupTask = Task { [weak self] in
            guard let self else { return }
            _ = try? await self.repository.rolloverRecurringCampaignsIfNeeded()
            if self.webDAVSyncEnabled {
                self.startWebDAVSyncIfConfigured()
            }
        }
    }

    private static func normalizedAutoRefreshInterval(_ hours: Int) -> Int {
        if mileageAutoRefreshIntervalOptions.contains(hours) {
            return hours
        }
        return mileageAutoRefreshIntervalOptions.min(by: { abs($0 - hours) < abs($1 - hours) }) ?? 6
    }

    private func applyLoadedSettings(_ settings: AppSettings) {
        isSyncingSettings = true
        mileageAutoRefreshEnabled = settings.mileageAutoRefreshEnabled
        mileageAutoRefreshIntervalHours = Self.normalizedAutoRefreshInterval(
            settings.clampedMileageAutoRefreshIntervalHours
        )
        webDAVSyncEnabled = settings.webDAVSyncEnabled
        webDAVBaseURL = settings.webDAVBaseURL
        webDAVUsername = settings.webDAVUsername
        isSyncingSettings = false
    }

    public func currentWebDAVConfig(password: String? = nil, passphrase: String? = nil) -> WebDAVSyncConfig {
        syncStore.makeWebDAVConfig(
            baseURL: webDAVBaseURL,
            username: webDAVUsername,
            password: password,
            passphrase: passphrase
        )
    }

    public func saveWebDAVConfig(
        enabled: Bool,
        baseURL: String,
        username: String,
        password: String,
        passphrase: String
    ) {
        syncStore.saveWebDAVCredentials(password: password, passphrase: passphrase)
        let trimmedURL = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedUser = username.trimmingCharacters(in: .whitespacesAndNewlines)
        webDAVSyncEnabled = enabled
        webDAVBaseURL = trimmedURL
        webDAVUsername = trimmedUser

        let previousTask = settingsSaveTask
        settingsSaveTask = Task { [repository] in
            await previousTask?.value
            var settings = await repository.loadSettings()
            settings.webDAVSyncEnabled = enabled
            settings.webDAVBaseURL = trimmedURL
            settings.webDAVUsername = trimmedUser
            try? await repository.saveSettings(settings)
        }

        let cfg = currentWebDAVConfig(password: password, passphrase: passphrase)
        if enabled {
            syncStore.startWebDAVIfConfigured(config: cfg)
        } else {
            syncStore.stopWebDAV()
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
        return try await syncStore.testWebDAVConnection(config: cfg)
    }

    public func triggerWebDAVSyncNow() async {
        guard webDAVSyncEnabled else { return }
        await syncStore.triggerWebDAVSyncNow(config: currentWebDAVConfig())
    }

    private func startWebDAVSyncIfConfigured() {
        syncStore.startWebDAVIfConfigured(config: currentWebDAVConfig())
    }

    private func persistMileageAutoRefreshSettings() {
        let enabled = mileageAutoRefreshEnabled
        let interval = Self.normalizedAutoRefreshInterval(mileageAutoRefreshIntervalHours)
        let previousTask = settingsSaveTask
        settingsSaveTask = Task { [repository] in
            await previousTask?.value
            var settings = await repository.loadSettings()
            settings.mileageAutoRefreshEnabled = enabled
            settings.mileageAutoRefreshIntervalHours = interval
            try? await repository.saveSettings(settings)
        }
    }

    // MARK: - GRDB ValueObservation Streams

    private func startPersistentObservations() {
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

        mileageStore.startObserving()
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

        regionCountsObservationTask?.cancel()
        regionCountsObservationTask = Task { [weak self, repository] in
            do {
                for try await counts in repository.observeAvailableRegionCounts() {
                    if Task.isCancelled { break }
                    self?.availableRegionCounts = counts
                }
            } catch {}
        }

        archivedObservationTask?.cancel()
        archivedObservationTask = Task { [weak self, repository] in
            do {
                for try await rows in repository.observeArchivedDealSummaries() {
                    if Task.isCancelled { break }
                    self?.archivedSummaries = rows
                }
            } catch {}
        }

        restartRewardsObservation(debounced: false)
        restartCampaignsObservation(debounced: false)
    }

    private func restartRewardsObservation(debounced: Bool) {
        rewardsObservationTask?.cancel()
        let query = DealListQuery(
            destination: .pendingRewards,
            searchQuery: rewardsSearchQuery,
            sortOrder: sortOrder,
            sourceFilter: sourceFilter,
            regionFilter: regionFilter
        )
        rewardsObservationTask = Task { [weak self, repository] in
            if debounced {
                try? await Task.sleep(nanoseconds: 120_000_000)
                if Task.isCancelled { return }
            }
            do {
                for try await rows in repository.observeDealSummaries(query: query) {
                    if Task.isCancelled { break }
                    self?.pendingRewardSummaries = rows
                }
            } catch {}
        }
    }

    private func restartCampaignsObservation(debounced: Bool) {
        campaignsObservationTask?.cancel()
        let query = DealListQuery(
            destination: .activeCampaigns,
            searchQuery: campaignsSearchQuery,
            sortOrder: sortOrder,
            sourceFilter: sourceFilter,
            regionFilter: regionFilter
        )
        campaignsObservationTask = Task { [weak self, repository] in
            if debounced {
                try? await Task.sleep(nanoseconds: 120_000_000)
                if Task.isCancelled { return }
            }
            do {
                for try await rows in repository.observeDealSummaries(query: query) {
                    if Task.isCancelled { break }
                    self?.activeCampaignSummaries = rows
                }
            } catch {}
        }
    }

    /// Hydrates and observes ONLY the single currently inspected deal while `DealDetailSheet` is presented.
    public func beginInspectingDeal(id: UUID?) {
        inspectedDetailTask?.cancel()
        inspectedDealID = id
        guard let id else {
            isLoadingInspectedDeal = false
            inspectedDealDetail = nil
            return
        }
        if inspectedDealDetail?.deal.id != id {
            inspectedDealDetail = nil
        }
        isLoadingInspectedDeal = true
        inspectedDetailTask = Task { [weak self, repository] in
            do {
                for try await detail in repository.observeDealDetail(id: id) {
                    if Task.isCancelled { break }
                    self?.isLoadingInspectedDeal = false
                    self?.inspectedDealDetail = detail
                }
            } catch {
                self?.isLoadingInspectedDeal = false
            }
        }
    }

    public var totalRecordedEarningsCNY: Double {
        earningsSummary.totalRecordedEarningsCNY
    }

    public var totalDealsCount: Int {
        bucketCounts.allDeals + bucketCounts.expired
    }

    public var totalTrackedMiles: Double { mileageStore.totalTrackedMiles }
    public var totalTrackedSegments: Double { mileageStore.totalTrackedSegments }
    public var totalMilesExpiringWithin90Days: Double { mileageStore.totalMilesExpiringWithin90Days }
    public var mileageExpiringSoonAccountCount: Int { mileageStore.expiringSoonAccountCount }
    public var linkedMileageAccountCount: Int { mileageStore.linkedAccountCount }

    public func directAPIEndpointCount(for issuerName: String) -> Int {
        mileageStore.directAPIEndpointCount(for: issuerName)
    }

    private var mutationCoordinator: DealMutationCoordinator {
        appServices.mutationCoordinator
    }

    public func setEnrollmentCompleted(_ dealID: UUID, isCompleted: Bool) {
        let coordinator = mutationCoordinator
        Task { [weak self] in
            if await coordinator.setEnrollmentCompleted(dealID: dealID, isCompleted: isCompleted) != nil {
                self?.showToast(isCompleted ? "已勾选完成活动报名" : "已取消报名勾选")
            }
        }
    }

    public func refreshAirlineCredentialCache() {
        mileageStore.refreshCredentialCache()
    }

    public func creditRecentAPIGainToCampaign(accountID: UUID, dealID: UUID) {
        mileageStore.creditRecentAPIGainToCampaign(accountID: accountID, dealID: dealID)
    }

    public func creditRecentAPISegmentsToCampaign(accountID: UUID, dealID: UUID) {
        mileageStore.creditRecentAPISegmentsToCampaign(accountID: accountID, dealID: dealID)
    }

    @discardableResult
    public func silentRefreshMileageAccount(_ accountID: UUID, showToastFeedback: Bool = true) async -> Bool {
        await mileageStore.silentRefreshAccount(accountID, showToastFeedback: showToastFeedback)
    }

    @discardableResult
    public func refreshAllLinkedMileageAccounts(
        onlyDue: Bool = false,
        showToastFeedback: Bool = true
    ) async -> MileageBatchRefreshSummary {
        let settings = await repository.loadSettings()
        return await mileageStore.refreshAllLinkedAccounts(
            onlyDue: onlyDue,
            intervalHours: settings.clampedMileageAutoRefreshIntervalHours,
            showToastFeedback: showToastFeedback
        )
    }

    public func seedDomesticFourAirlines() {
        mileageStore.seedDomesticFourAirlines()
    }

    public func addMileageAccount(from preset: AirlineMileageProgramPreset) {
        mileageStore.addAccount(from: preset)
    }

    public func updateMileageAccount(
        accountID: UUID,
        programName: String,
        unitLabel: String,
        tierName: String,
        memberNumberMasked: String,
        qualifyingSegments: Double,
        qualifyingMiles: Double,
        expiryPolicy: MileageExpiryPolicy,
        expiryMonths: Int,
        notes: String
    ) {
        mileageStore.updateAccountFields(
            accountID: accountID,
            programName: programName,
            unitLabel: unitLabel,
            tierName: tierName,
            memberNumberMasked: memberNumberMasked,
            qualifyingSegments: qualifyingSegments,
            qualifyingMiles: qualifyingMiles,
            expiryPolicy: expiryPolicy,
            expiryMonths: expiryMonths,
            notes: notes
        )
    }

    public func deleteMileageAccount(_ accountID: UUID) {
        mileageStore.deleteAccount(accountID)
    }

    public func recordMileageCheckpoint(accountID: UUID, balance: Double, note: String = "") {
        mileageStore.recordCheckpoint(accountID: accountID, balance: balance, note: note)
    }

    public func addMileageDelta(accountID: UUID, signedDelta: Double, note: String = "") {
        mileageStore.addDelta(accountID: accountID, signedDelta: signedDelta, note: note)
    }

    public func saveMileageExpiryBatch(accountID: UUID, expireDate: Date, milesAmount: Double) {
        mileageStore.saveExpiryBatch(accountID: accountID, expireDate: expireDate, milesAmount: milesAmount)
    }

    public func setMileageBatchResolved(accountID: UUID, batchID: UUID, isResolved: Bool) {
        mileageStore.setBatchResolved(accountID: accountID, batchID: batchID, isResolved: isResolved)
    }

    public func deleteMileageBatch(accountID: UUID, batchID: UUID) {
        mileageStore.deleteBatch(accountID: accountID, batchID: batchID)
    }

    public func setMileageEventExcluded(accountID: UUID, eventID: UUID, isExcluded: Bool) {
        mileageStore.setEventExcluded(accountID: accountID, eventID: eventID, isExcluded: isExcluded)
    }

    public func updateMileageFromPhotoData(accountID: UUID, imageData: Data) async {
        await mileageStore.updateFromPhotoData(accountID: accountID, imageData: imageData)
    }

    public func runAttachmentGarbageCollection() {
        Task { [weak self, appServices] in
            let message = await appServices.runAttachmentGarbageCollection(graceInterval: 60)
            self?.showToast(message)
        }
    }

    public func onAppActive() async {
        await startupTask?.value
        await settingsSaveTask?.value
        refreshAirlineCredentialCache()
        _ = try? await repository.rolloverRecurringCampaignsIfNeeded()
        if webDAVSyncEnabled {
            await triggerWebDAVSyncNow()
        }
        let settings = await repository.loadSettings()
        applyLoadedSettings(settings)
        if settings.mileageAutoRefreshEnabled {
            _ = await refreshAllLinkedMileageAccounts(onlyDue: true, showToastFeedback: false)
        }
    }

    /// Handles silent CloudKit APNs pushes in the background so redemptions and new Mac deals sync immediately.
    public func handleRemoteNotification() async -> Bool {
        await startupTask?.value
        let beforeHLC = try? await repository.currentHLC()
        await syncCoordinator.syncAllActiveNow()
        let afterHLC = try? await repository.currentHLC()
        return beforeHLC != afterHLC
    }

    // MARK: - Mutations (Pure DealRepository Chokepoint -> Reactive ValueObservation + Subscribers)

    private func offerKind(for dealID: UUID) -> OfferKind {
        if inspectedDealDetail?.deal.id == dealID {
            return inspectedDealDetail?.deal.offerKind ?? .reward
        }
        if let row = pendingRewardSummaries.first(where: { $0.id == dealID })
            ?? activeCampaignSummaries.first(where: { $0.id == dealID })
            ?? archivedSummaries.first(where: { $0.id == dealID }) {
            return row.offerKind
        }
        return .reward
    }

    public func markAsUsed(_ dealID: UUID, offerKind overrideKind: OfferKind? = nil) {
        let kind = overrideKind ?? offerKind(for: dealID)
        let target: DealLifecycle = kind == .campaign ? .campaign(.completed) : .reward(.redeemed)
        let coordinator = mutationCoordinator
        Task { await coordinator.transitionLifecycle(dealID: dealID, to: target) }
        showToast(kind == .campaign ? "活动已标为完成，双端提醒已取消" : "已标为已使用，双端提醒已取消")
    }

    public func markAsIgnored(_ dealID: UUID, offerKind overrideKind: OfferKind? = nil) {
        let kind = overrideKind ?? offerKind(for: dealID)
        let target: DealLifecycle = kind == .campaign ? .campaign(.ignored) : .reward(.ignored)
        let coordinator = mutationCoordinator
        Task { await coordinator.transitionLifecycle(dealID: dealID, to: target) }
        showToast("已忽略此优惠")
    }

    public func restoreAsUnused(_ dealID: UUID, offerKind overrideKind: OfferKind? = nil) {
        let kind = overrideKind ?? offerKind(for: dealID)
        let target: DealLifecycle = kind == .campaign ? .campaign(.inProgress) : .reward(.available)
        let coordinator = mutationCoordinator
        Task { await coordinator.transitionLifecycle(dealID: dealID, to: target, explicitRestore: true) }
        showToast("已恢复为待处理")
    }

    public func deleteDeal(_ dealID: UUID) {
        let coordinator = mutationCoordinator
        Task { await coordinator.softDeleteDeals(ids: [dealID]) }
        showToast("已删除并同步")
    }

    public func updateCampaignLifecycle(_ dealID: UUID, lifecycle: CampaignLifecycle) {
        let wasDone = (inspectedDealDetail?.deal.id == dealID ? inspectedDealDetail?.deal.isDone : false) ?? false
        let coordinator = mutationCoordinator
        Task {
            await coordinator.transitionLifecycle(
                dealID: dealID,
                to: .campaign(lifecycle),
                explicitRestore: wasDone && lifecycle != .completed
            )
        }
        showToast("阶段已更新为「\(lifecycle.displayName)」")
    }

    public func updateCampaignProgress(
        _ dealID: UUID,
        currentValue: Double,
        note: String = "",
        sourceLabel: String = "iPhone 更新",
        origin: ProgressEventOrigin = .manualCheckpoint
    ) {
        let coordinator = mutationCoordinator
        Task {
            await coordinator.setCampaignProgressCheckpoint(
                dealID: dealID,
                currentValue: currentValue,
                note: note,
                sourceLabel: sourceLabel,
                origin: origin
            )
        }
        showToast("活动进度已同步")
    }

    public func addCampaignProgressDelta(_ dealID: UUID, delta: Double, note: String = "") {
        let coordinator = mutationCoordinator
        Task {
            await coordinator.addCampaignProgressDelta(
                dealID: dealID,
                delta: delta,
                note: note,
                sourceLabel: "iPhone 记一笔"
            )
        }
        showToast("活动进度已同步")
    }

    public func markCampaignTargetReached(_ dealID: UUID, target: Double) {
        let coordinator = mutationCoordinator
        Task {
            await coordinator.setCampaignProgressCheckpoint(
                dealID: dealID,
                currentValue: max(target, 1),
                note: "手动标记已达标",
                sourceLabel: "iPhone 一键达标",
                origin: .manualCheckpoint,
                forceCompleted: true
            )
        }
        showToast("已达标，进度已推进至「待发奖」")
    }

    public func setCampaignProgressEventExcluded(_ dealID: UUID, eventID: UUID, isExcluded: Bool) {
        let coordinator = mutationCoordinator
        Task { await coordinator.setProgressEventExcluded(dealID: dealID, eventID: eventID, isExcluded: isExcluded) }
        showToast(isExcluded ? "已排除此条记录并重算进度" : "已恢复计入此条记录")
    }

    public func replaceCampaignCheckpointCutoff(_ dealID: UUID, checkpointEventID: UUID, newAsOf: Date) {
        let coordinator = mutationCoordinator
        Task { [weak self] in
            if let derived = await coordinator.replaceCheckpointCutoff(
                dealID: dealID,
                checkpointEventID: checkpointEventID,
                newAsOf: newAsOf
            ) {
                self?.showToast(derived.reachedTarget ? "已调整对账截止时间，进度已达标" : "已调整对账截止时间并重算进度")
            }
        }
    }

    public func advanceCampaignToNextPeriod(
        _ dealID: UUID,
        earnedValueCNY: Double? = nil,
        earnedSummary: String = "",
        note: String = ""
    ) {
        let coordinator = mutationCoordinator
        Task {
            await coordinator.advanceCampaignToNextPeriod(
                dealID: dealID,
                earnedValueCNY: earnedValueCNY,
                earnedSummary: earnedSummary,
                note: note
            )
        }
        showToast("已归档本期并开启下一期")
    }

    public func deleteCampaignCycleRecord(_ dealID: UUID, cycleID: UUID) {
        let coordinator = mutationCoordinator
        Task { await coordinator.deleteCampaignCycle(dealID: dealID, cycleID: cycleID) }
        showToast("已删除该期归档记录")
    }

    /// Parses a bank App progress screenshot from Photos on-device.
    public func updateCampaignProgressFromImageData(_ dealID: UUID, imageData: Data) async {
        guard (await repository.loadDeal(id: dealID)) != nil else { return }
        guard let stored = try? await repository.attachments.ingestImageData(imageData) else {
            showToast("保存截图失败")
            return
        }

        let settings = await repository.loadSettings()
        do {
            _ = try await ingestionEngine.analyzeAndApplyProgressUpdate(
                dealID: dealID,
                text: "",
                imageURLs: [stored.fileURL],
                settings: settings,
                sourceLabel: "iPhone 截图识别",
                persistAttachments: false
            )
            showToast("活动进度已同步")
        } catch {
            showToast("截图识别失败：\(error.localizedDescription)")
        }
    }

    // MARK: - Imports (Clipboard & Photos)

    public func importFromClipboard() async {
        guard !isImporting else { return }
        isImporting = true
        defer { isImporting = false }

        let text = UIPasteboard.general.string ?? ""
        var imageURLs: [URL] = []
        if let image = UIPasteboard.general.image,
           let data = image.jpegData(compressionQuality: 0.9),
           let stored = try? await repository.attachments.ingestImageData(data) {
            imageURLs.append(stored.fileURL)
        }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !imageURLs.isEmpty else {
            showToast("剪贴板为空")
            return
        }
        await ingestTextAndImages(text: text, imageURLs: imageURLs, sourceNote: "iPhone 剪贴板")
    }

    public func importFromPhotoData(_ imageData: Data) async {
        guard !isImporting else { return }
        isImporting = true
        defer { isImporting = false }

        guard let stored = try? await repository.attachments.ingestImageData(imageData) else {
            showToast("读取图片失败")
            return
        }
        await ingestTextAndImages(text: "", imageURLs: [stored.fileURL], sourceNote: "iPhone 相册导入")
    }

    private var ingestionEngine: IngestionEngine {
        appServices.ingestionEngine
    }

    @discardableResult
    private func ingestTextAndImages(
        text: String,
        imageURLs: [URL],
        sourceNote: String,
        receivedAt: Date = Date(),
        sourceMessageID: String? = nil
    ) async -> Bool {
        let settings = await repository.loadSettings()
        let kind: SourceKind = imageURLs.isEmpty ? .manualPaste : .manualImage
        let engine = ingestionEngine
        let envelope = RawIngestEnvelope(
            sender: sourceNote,
            text: text,
            imageURLs: imageURLs,
            receivedAt: receivedAt,
            sourceKind: kind,
            sourceMessageID: sourceMessageID,
            sourceNote: sourceNote
        )
        do {
            let outcome = try await engine.ingest(envelope, settings: settings, options: .iosShare)
            if !outcome.insertedDeals.isEmpty {
                showToast("已收录 \(outcome.insertedDeals.count) 条优惠并同步")
            } else if !outcome.mergedDeals.isEmpty {
                showToast("已合并到已有优惠")
            } else {
                showToast(outcome.rejectedReason ?? "未识别为目标机构优惠")
            }
            return true
        } catch {
            showToast("识别失败：\(error.localizedDescription)")
            return false
        }
    }

    public func showToast(_ message: String) {
        toastController.show(message)
    }
}

enum IOSFormatters {
    private static let wholeFormatter: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.usesGroupingSeparator = true
        formatter.minimumFractionDigits = 0
        formatter.maximumFractionDigits = 0
        return formatter
    }()

    private static let fractionalFormatter: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.usesGroupingSeparator = true
        formatter.minimumFractionDigits = 0
        formatter.maximumFractionDigits = 2
        return formatter
    }()

    /// Formats CNY earnings with decimal grouping and up to 2 fraction digits when non-whole.
    static func formatCNY(_ value: Double) -> String {
        let isWhole = abs(value.truncatingRemainder(dividingBy: 1)) < 0.005
        let formatter = isWhole ? wholeFormatter : fractionalFormatter
        let numStr = formatter.string(from: NSNumber(value: value))
            ?? String(format: isWhole ? "%.0f" : "%.2f", value)
        return "¥\(numStr)"
    }
}
