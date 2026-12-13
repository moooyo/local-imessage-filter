import DealRadarCore
import DealRadarSync
import Foundation
import Observation
import UIKit
import WidgetKit

@Observable
@MainActor
public final class IOSDealStore {
    public static let appGroupIdentifier = DealRadarAppGroup.identifier
    private static let offloadSettingKey = "com.dealradar.ios.offloadAnalysisToMac"
    private static let regionFilterPrefix = "com.dealradar.ios.regionFilter"

    // MARK: - SQL-Pushed Reactive Projections (Zero Full [DealItem] In-Memory List)

    public var pendingRewardSummaries: [DealSummaryRow] = []
    public var activeCampaignSummaries: [DealSummaryRow] = []
    public var activeAirlineCampaigns: [DealSummaryRow] = []
    public var archivedSummaries: [DealSummaryRow] = []
    public var availableRegionCounts: [RegionCountProjection] = []
    public var bucketCounts: SidebarBucketCounts = .zero
    public var earningsSummary: CampaignEarningsSummary = .zero
    public var syncHealth: SyncHealthProjection = .empty
    public var mileageAccounts: [MileageAccount] = []
    public var directAPIEndpointCountByIssuer: [String: Int] = [:]
    public var recentAPIMileageGainByAccountID: [UUID: Double] = [:]
    public var recentAPISegmentGainByAccountID: [UUID: Double] = [:]
    public var refreshingMileageAccountID: UUID?
    public var isBatchRefreshingMileage: Bool = false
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
    public var sourceFilter: DealSourceFilter? {
        didSet {
            if oldValue != sourceFilter {
                restartRewardsObservation(debounced: false)
                restartCampaignsObservation(debounced: false)
            }
        }
    }

    public static let mileageAutoRefreshIntervalOptions: [Int] = [3, 6, 12, 24]

    public var syncStatus: CloudKitSyncStatus = .idle
    public var isProcessingInbox: Bool = false
    public var isImporting: Bool = false
    public var pendingMacOffloadCount: Int { syncHealth.activeOutboxCount }
    public var offloadAnalysisToMac: Bool = false {
        didSet {
            UserDefaults.standard.set(offloadAnalysisToMac, forKey: Self.offloadSettingKey)
        }
    }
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
    public var toastMessage: String?

    public let repository: DealRepository
    public let aiPipeline: any OfferAIPipeline
    public let notifications: NotificationService
    public let syncCoordinator: CloudKitSyncCoordinator
    public let inboxQueue: SharedInboxQueue?

    private var isSyncingSettings: Bool = false
    private var settingsSaveTask: Task<Void, Never>?
    private var toastTask: Task<Void, Never>?
    private var notificationSubscriberTask: Task<Void, Never>?
    private var widgetSubscriberTask: Task<Void, Never>?
    private var rewardsObservationTask: Task<Void, Never>?
    private var campaignsObservationTask: Task<Void, Never>?
    private var airlineCampaignsObservationTask: Task<Void, Never>?
    private var archivedObservationTask: Task<Void, Never>?
    private var bucketObservationTask: Task<Void, Never>?
    private var regionCountsObservationTask: Task<Void, Never>?
    private var earningsObservationTask: Task<Void, Never>?
    private var syncHealthObservationTask: Task<Void, Never>?
    private var mileageObservationTask: Task<Void, Never>?
    private var hasLoadedAirlineCredentialCache = false
    private var lastObservedMileageIssuers: Set<String> = []
    private var inspectedDetailTask: Task<Void, Never>?
    private var startupTask: Task<Void, Never>?
    private var dayChangedObserver: NSObjectProtocol?

    public init(repository: DealRepository? = nil, aiPipeline: any OfferAIPipeline) {
        if let repository {
            self.repository = repository
        } else {
            do {
                // Private app container (`Library/Application Support/DealRadar/dealradar.sqlite`) —
                // NEVER inside `group.com.dealradar.shared`, eliminating iOS `0xdead10cc` terminations.
                let privateDBURL = try DatabaseContainer.defaultDatabaseURL()
                self.repository = try DealRepository(databaseURL: privateDBURL)
            } catch {
                fatalError("Failed to initialize iOS DealRadar GRDB repository: \(error)")
            }
        }
        self.aiPipeline = aiPipeline
        self.notifications = NotificationService()
        self.syncCoordinator = CloudKitSyncCoordinator(repository: self.repository)
        self.inboxQueue = try? SharedInboxQueue(appGroupIdentifier: Self.appGroupIdentifier)

        self.syncCoordinator.onStatusChanged = { [weak self] status in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.syncStatus = status
            }
        }

        // Attach automatic post-commit subscribers so expiry notifications & WidgetKit snapshots stay in sync.
        self.notificationSubscriberTask = DealRepositorySubscribers.startNotificationSubscriber(
            repository: self.repository,
            notifications: self.notifications
        )
        if let snapshotURL = WidgetSnapshotStore.snapshotURL(appGroupIdentifier: Self.appGroupIdentifier) {
            self.widgetSubscriberTask = DealRepositorySubscribers.startWidgetSnapshotSubscriber(
                repository: self.repository,
                snapshotURL: snapshotURL,
                onSnapshotWritten: {
                    WidgetCenter.shared.reloadAllTimelines()
                }
            )
        }

        self.dayChangedObserver = NotificationCenter.default.addObserver(
            forName: .NSCalendarDayChanged,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                _ = try? await self.repository.rolloverRecurringCampaignsIfNeeded()
                self.startTimeSensitiveObservations()
                await self.refreshWidgetSnapshot()
            }
        }

        // Restore persisted offload preference, or default to Mac offloading when on-device Apple AI is unavailable.
        if UserDefaults.standard.object(forKey: Self.offloadSettingKey) != nil {
            self.offloadAnalysisToMac = UserDefaults.standard.bool(forKey: Self.offloadSettingKey)
        } else {
            self.offloadAnalysisToMac = !aiPipeline.checkAppleAIAvailability().isAvailable
        }

        let initialSettings = self.repository.loadSettingsSync()
        self.applyLoadedSettings(initialSettings)

        notifications.requestAuthorizationIfPossible()

        startPersistentObservations()
        startTimeSensitiveObservations()

        self.startupTask = Task { [weak self] in
            guard let self else { return }
            _ = try? await self.repository.rolloverRecurringCampaignsIfNeeded()
            await self.refreshWidgetSnapshot()
            try? await self.syncCoordinator.start()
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
        isSyncingSettings = false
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

    private func refreshWidgetSnapshot() async {
        guard let snapshotURL = WidgetSnapshotStore.snapshotURL(appGroupIdentifier: Self.appGroupIdentifier),
              let deals = try? await repository.loadAllDeals() else {
            return
        }
        let mileage = (try? await repository.loadMileageAccounts()) ?? []
        let snapshot = WidgetSnapshotStore.buildSnapshot(from: deals, mileageAccounts: mileage)
        try? WidgetSnapshotStore.write(snapshot, to: snapshotURL)
        WidgetCenter.shared.reloadAllTimelines()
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

        airlineCampaignsObservationTask?.cancel()
        airlineCampaignsObservationTask = Task { [weak self, repository] in
            do {
                for try await rows in repository.observeActiveAirlineCampaigns() {
                    if Task.isCancelled { break }
                    self?.activeAirlineCampaigns = rows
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
            sortOrder: .expiringSoon,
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
            sortOrder: .newest,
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
                    self?.activeCampaignSummaries = rows.sorted { lhs, rhs in
                        if lhs.progressFraction != rhs.progressFraction {
                            return lhs.progressFraction > rhs.progressFraction
                        }
                        return lhs.discoveredAt > rhs.discoveredAt
                    }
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

    public var totalTrackedMiles: Double {
        mileageAccounts.reduce(0) { $0 + $1.currentBalance }
    }

    public var totalTrackedSegments: Double {
        mileageAccounts.reduce(0) { $0 + $1.qualifyingSegments }
    }

    public var totalMilesExpiringWithin90Days: Double {
        let now = Date()
        return mileageAccounts.reduce(0) { $0 + $1.expiringMiles(withinDays: 90, now: now) }
    }

    public var mileageExpiringSoonAccountCount: Int {
        let now = Date()
        return mileageAccounts.filter { $0.expiringMiles(withinDays: 90, now: now) > 0 }.count
    }

    public var linkedMileageAccountCount: Int {
        mileageAccounts.filter { directAPIEndpointCount(for: $0.issuerName) > 0 }.count
    }

    public func directAPIEndpointCount(for issuerName: String) -> Int {
        let canonical = IssuerRegistry.matchKnownIssuer(rawIssuer: issuerName)?.canonicalName ?? issuerName
        return directAPIEndpointCountByIssuer[canonical] ?? 0
    }

    private var mileageService: MileageOperationsService {
        MileageOperationsService(repository: repository, aiPipeline: aiPipeline)
    }

    private var mutationCoordinator: DealMutationCoordinator {
        DealMutationCoordinator(repository: repository)
    }

    public func refreshAirlineCredentialCache() {
        let accountsSnapshot = mileageAccounts
        let service = mileageService
        Task { [weak self] in
            let counts = await service.loadDirectAPIEndpointCounts(for: accountsSnapshot)
            self?.directAPIEndpointCountByIssuer = counts
        }
    }

    public func creditRecentAPIGainToCampaign(accountID: UUID, dealID: UUID) {
        guard let gain = recentAPIMileageGainByAccountID.removeValue(forKey: accountID), gain > 0 else { return }
        let issuer = mileageAccounts.first(where: { $0.id == accountID })?.issuerName ?? "航司"
        addCampaignProgressDelta(
            dealID,
            delta: gain,
            note: "\(issuer) 直连 API 同步新增里程"
        )
    }

    public func creditRecentAPISegmentsToCampaign(accountID: UUID, dealID: UUID) {
        guard let gain = recentAPISegmentGainByAccountID.removeValue(forKey: accountID), gain > 0 else { return }
        let issuer = mileageAccounts.first(where: { $0.id == accountID })?.issuerName ?? "航司"
        addCampaignProgressDelta(
            dealID,
            delta: gain,
            note: "\(issuer) 直连 API 同步新增航段"
        )
    }

    @discardableResult
    public func silentRefreshMileageAccount(_ accountID: UUID, showToastFeedback: Bool = true) async -> Bool {
        refreshingMileageAccountID = accountID
        defer {
            if refreshingMileageAccountID == accountID {
                refreshingMileageAccountID = nil
            }
        }
        let result = await mileageService.refreshAccountDirectly(accountID: accountID, platformPrefix: "iPhone")
        applyDirectRefreshSideEffects(result, showToastFeedback: showToastFeedback)
        refreshAirlineCredentialCache()
        if case .success = result.outcome { return true }
        return false
    }

    @discardableResult
    public func refreshAllLinkedMileageAccounts(
        onlyDue: Bool = false,
        showToastFeedback: Bool = true
    ) async -> MileageBatchRefreshSummary {
        guard !isBatchRefreshingMileage else {
            return MileageBatchRefreshSummary()
        }
        isBatchRefreshingMileage = true
        defer { isBatchRefreshingMileage = false }

        let settings = await repository.loadSettings()
        let summary = await mileageService.refreshAllLinkedAccounts(
            onlyDue: onlyDue,
            intervalHours: settings.clampedMileageAutoRefreshIntervalHours,
            platformPrefix: "iPhone",
            onAccountStarting: { [weak self] id in
                await MainActor.run { self?.refreshingMileageAccountID = id }
            },
            onAccountFinished: { [weak self] result in
                await MainActor.run {
                    if self?.refreshingMileageAccountID == result.accountID {
                        self?.refreshingMileageAccountID = nil
                    }
                    self?.applyDirectRefreshSideEffects(result, showToastFeedback: false)
                }
            }
        )
        if summary.attemptedCount > 0 {
            refreshAirlineCredentialCache()
        }
        if showToastFeedback {
            showToast(summary.toastSummary)
        }
        return summary
    }

    private func applyDirectRefreshSideEffects(_ result: MileageDirectRefreshResult, showToastFeedback: Bool) {
        if let gain = result.mileageGain {
            recentAPIMileageGainByAccountID[result.accountID] = gain
        }
        if let segGain = result.segmentGain {
            recentAPISegmentGainByAccountID[result.accountID] = segGain
        }
        if showToastFeedback {
            showToast(result.toastMessage)
        }
    }

    public func seedDomesticFourAirlines() {
        Task { [weak self, repository] in
            let created = (try? await repository.seedPresetMileageAccounts(AirlineMileageCatalog.featuredDomesticFour)) ?? []
            self?.showToast(created.isEmpty ? "三大航 + 吉祥航空已在列表中" : "已添加 \(created.count) 家航司里程账户")
        }
    }

    public func addMileageAccount(from preset: AirlineMileageProgramPreset) {
        Task { [weak self, repository] in
            _ = try? await repository.seedPresetMileageAccounts([preset])
            self?.showToast("已添加「\(preset.issuerName)」")
        }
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
        Task { [weak self, repository] in
            guard var account = await repository.loadMileageAccount(id: accountID) else { return }
            let cleanProgram = programName.trimmingCharacters(in: .whitespacesAndNewlines)
            let cleanUnit = unitLabel.trimmingCharacters(in: .whitespacesAndNewlines)
            account.programName = cleanProgram.isEmpty ? account.programName : cleanProgram
            account.unitLabel = cleanUnit.isEmpty ? "里程" : cleanUnit
            account.tierName = tierName.trimmingCharacters(in: .whitespacesAndNewlines)
            account.memberNumberMasked = memberNumberMasked.trimmingCharacters(in: .whitespacesAndNewlines)
            account.qualifyingSegments = max(0, qualifyingSegments.isFinite ? qualifyingSegments : 0)
            account.qualifyingMiles = max(0, qualifyingMiles.isFinite ? qualifyingMiles : 0)
            account.expiryPolicy = expiryPolicy
            account.expiryMonths = expiryPolicy == .never ? 0 : max(0, expiryMonths)
            account.notes = notes.trimmingCharacters(in: .whitespacesAndNewlines)
            do {
                let saved = try await repository.upsertMileageAccount(account)
                self?.showToast("已保存「\(saved.issuerName)」账户信息")
            } catch {
                self?.showToast("保存失败：\(error.localizedDescription)")
            }
        }
    }

    public func deleteMileageAccount(_ accountID: UUID) {
        Task { [weak self, repository] in
            try? await repository.softDeleteMileageAccount(id: accountID)
            self?.showToast("已移除航司账户")
        }
    }

    public func recordMileageCheckpoint(accountID: UUID, balance: Double, note: String = "") {
        Task { [weak self, repository] in
            if let updated = try? await repository.appendMileageCheckpoint(
                accountID: accountID,
                balance: balance,
                source: .manual,
                note: note,
                sourceLabel: "iPhone 校准"
            ) {
                self?.showToast("余额已更新：\(updated.formattedBalance())")
            }
        }
    }

    public func addMileageDelta(accountID: UUID, signedDelta: Double, note: String = "") {
        Task { [weak self, repository] in
            if let (updated, _) = try? await repository.appendMileageDelta(
                accountID: accountID,
                signedDelta: signedDelta,
                source: .manual,
                note: note,
                sourceLabel: "iPhone 记账"
            ) {
                self?.showToast("当前余额：\(updated.formattedBalance())")
            }
        }
    }

    public func saveMileageExpiryBatch(accountID: UUID, expireDate: Date, milesAmount: Double) {
        Task { [weak self, repository] in
            let batch = MileageExpiryBatch(accountID: accountID, expireDate: expireDate, milesAmount: milesAmount, source: .manual)
            try? await repository.upsertMileageExpiryBatch(batch)
            self?.showToast("已添加过期批次")
        }
    }

    public func setMileageBatchResolved(accountID: UUID, batchID: UUID, isResolved: Bool) {
        Task { [weak self, repository] in
            try? await repository.setMileageExpiryBatchResolved(batchID: batchID, accountID: accountID, isResolved: isResolved)
            self?.showToast(isResolved ? "已标为已处理" : "已恢复")
        }
    }

    public func deleteMileageBatch(accountID: UUID, batchID: UUID) {
        Task { [weak self, repository] in
            try? await repository.deleteMileageExpiryBatch(batchID: batchID, accountID: accountID)
            self?.showToast("已删除该批次")
        }
    }

    public func setMileageEventExcluded(accountID: UUID, eventID: UUID, isExcluded: Bool) {
        Task { [weak self, repository] in
            if let updated = try? await repository.setMileageEventExcluded(
                accountID: accountID,
                eventID: eventID,
                isExcluded: isExcluded
            ) {
                self?.showToast(
                    isExcluded
                        ? "已排除此条记录，当前余额：\(updated.formattedBalance())"
                        : "已恢复此条记录，当前余额：\(updated.formattedBalance())"
                )
            }
        }
    }

    public func updateMileageFromPhotoData(accountID: UUID, imageData: Data) async {
        guard let stored = try? await repository.attachments.ingestImageData(imageData) else {
            showToast("读取截图失败")
            return
        }
        let settings = await repository.loadSettings()
        let result = await mileageService.analyzeAndApplySnapshot(
            accountID: accountID,
            text: "",
            imageURLs: [stored.fileURL],
            settings: settings,
            sourceLabelPrefix: "iPhone "
        )
        showToast(result.toastMessage)
    }

    public func retryFailedOutboxTasks() async {
        await syncCoordinator.retryFailedOutboxTasks()
        showToast("已重新排队失败任务")
    }

    public func retryOutboxTask(id: UUID) async {
        await syncCoordinator.retryOutboxTask(id: id)
        showToast("已重新排队此任务")
    }

    public func cancelOutboxTask(id: UUID) {
        Task { [syncCoordinator] in
            await syncCoordinator.deleteRemoteInboxTask(id: id)
        }
        showToast("已取消该卸载任务")
    }

    public func runAttachmentGarbageCollection() {
        Task { [weak self, repository] in
            do {
                let report = try await repository.attachments.runGarbageCollection(graceInterval: 60)
                let cleaned = report.deletedFileCount + report.deletedOrphanFileCount
                if cleaned > 0 || report.deletedRowCount > 0 {
                    self?.showToast("已清理 \(cleaned) 个孤立附件")
                } else {
                    self?.showToast("附件缓存已很干净")
                }
            } catch {
                self?.showToast("清理失败：\(error.localizedDescription)")
            }
        }
    }

    public func onAppActive() async {
        await startupTask?.value
        await settingsSaveTask?.value
        refreshAirlineCredentialCache()
        _ = try? await repository.rolloverRecurringCampaignsIfNeeded()
        await processPendingInboxTasks()
        await syncCoordinator.syncNow()
        let settings = await repository.loadSettings()
        applyLoadedSettings(settings)
        if settings.mileageAutoRefreshEnabled {
            _ = await refreshAllLinkedMileageAccounts(onlyDue: true, showToastFeedback: false)
        }
    }

    /// Handles silent CloudKit APNs pushes in the background so redemptions and Mac-offloaded results sync immediately.
    public func handleRemoteNotification() async -> Bool {
        await startupTask?.value
        let beforeHLC = try? await repository.currentHLC()
        await syncCoordinator.syncNow()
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

    /// Parses a bank App progress screenshot from Photos on-device or offloads to Mac when enabled.
    public func updateCampaignProgressFromImageData(_ dealID: UUID, imageData: Data) async {
        guard let campaign = await repository.loadDeal(id: dealID) else { return }
        guard let stored = try? await repository.attachments.ingestImageData(imageData) else {
            showToast("保存截图失败")
            return
        }

        if offloadAnalysisToMac {
            let remoteTask = RemoteInboxTask(
                intent: .updateCampaignProgress,
                targetCampaignID: dealID,
                rawText: "",
                sourceNote: "iPhone 进度截图",
                imageFilePaths: [stored.fileURL.path],
                state: .pending
            )
            await syncCoordinator.enqueueRemoteInboxTask(remoteTask)
            showToast("进度截图已交给 Mac 识别，完成后自动回传")
            await syncCoordinator.syncNow()
            return
        }

        let settings = await repository.loadSettings()
        do {
            let parsed = try await aiPipeline.analyzeProgressUpdate(
                campaign: campaign,
                text: "",
                imageURLs: [stored.fileURL],
                settings: settings
            )
            let target = parsed.targetValue ?? campaign.campaign?.effectiveTarget ?? 0
            let value = parsed.currentValue ?? (parsed.isCompleted ? target : (campaign.campaign?.currentValue ?? 0))
            _ = try? await repository.appendProgressCheckpoint(
                dealID: dealID,
                authoritativeValue: value,
                asOf: Date(),
                origin: .screenshotCheckpoint,
                targetOverride: parsed.targetValue,
                note: parsed.summaryNote,
                sourceLabel: "iPhone 截图识别",
                forceCompleted: parsed.isCompleted
            )
            showToast("活动进度已同步")
        } catch {
            showToast("截图识别失败：\(error.localizedDescription)")
        }
    }

    // MARK: - Imports (Clipboard, Photos & Share Extension)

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
        await routeImport(text: text, imageURLs: imageURLs, sourceNote: "iPhone 剪贴板")
    }

    public func importFromPhotoData(_ imageData: Data) async {
        guard !isImporting else { return }
        isImporting = true
        defer { isImporting = false }

        guard let stored = try? await repository.attachments.ingestImageData(imageData) else {
            showToast("读取图片失败")
            return
        }
        await routeImport(text: "", imageURLs: [stored.fileURL], sourceNote: "iPhone 相册导入")
    }

    private func routeImport(text: String, imageURLs: [URL], sourceNote: String) async {
        if offloadAnalysisToMac {
            let remoteTask = RemoteInboxTask(
                intent: .importDeal,
                rawText: text,
                sourceNote: sourceNote,
                imageFilePaths: imageURLs.map(\.path),
                state: .pending
            )
            await syncCoordinator.enqueueRemoteInboxTask(remoteTask)
            showToast("已交由 Mac 后台识别，完成后自动回传")
            await syncCoordinator.syncNow()
            return
        }
        await ingestTextAndImages(text: text, imageURLs: imageURLs, sourceNote: sourceNote)
    }

    // MARK: - Share Extension Inbox Consumer

    public func processPendingInboxTasks() async {
        guard let inboxQueue, !isProcessingInbox else { return }
        guard let tasks = try? inboxQueue.pendingTasks(), !tasks.isEmpty else { return }
        isProcessingInbox = true
        defer { isProcessingInbox = false }

        let settings = await repository.loadSettings()
        for task in tasks {
            let stagedImages = inboxQueue.imageURLs(for: task)
            let persistedPaths = await persistToAttachments(stagedImages)
            let persistedURLs = persistedPaths.map { URL(fileURLWithPath: $0) }

            if offloadAnalysisToMac {
                let remoteTask = RemoteInboxTask(
                    id: task.id,
                    createdAt: task.createdAt,
                    intent: task.intent,
                    targetCampaignID: task.targetCampaignID,
                    rawText: task.text,
                    sourceNote: task.sourceNote,
                    imageFilePaths: persistedPaths,
                    state: .pending
                )
                await syncCoordinator.enqueueRemoteInboxTask(remoteTask)
                inboxQueue.markCompleted(task)
                showToast("已交由 Mac 后台识别，完成后自动回传")
                continue
            }

            var completedTask = false
            switch task.intent {
            case .importDeal:
                completedTask = await ingestTextAndImages(
                    text: task.text,
                    imageURLs: persistedURLs,
                    sourceNote: task.sourceNote,
                    receivedAt: task.createdAt,
                    sourceMessageID: "ios-share:\(task.id.uuidString)"
                )
            case .updateCampaignProgress:
                guard let targetID = task.targetCampaignID,
                      let campaign = await repository.loadDeal(id: targetID) else {
                    // Target campaign was deleted; retire the orphaned share task cleanly.
                    completedTask = true
                    break
                }
                do {
                    let parsed = try await aiPipeline.analyzeProgressUpdate(
                        campaign: campaign,
                        text: task.text,
                        imageURLs: persistedURLs,
                        settings: settings
                    )
                    let target = parsed.targetValue ?? campaign.campaign?.effectiveTarget ?? 0
                    let value = parsed.currentValue ?? (parsed.isCompleted ? target : (campaign.campaign?.currentValue ?? 0))
                    _ = try await repository.appendProgressCheckpoint(
                        dealID: targetID,
                        authoritativeValue: value,
                        asOf: Date(),
                        origin: .screenshotCheckpoint,
                        targetOverride: parsed.targetValue,
                        note: parsed.summaryNote,
                        sourceLabel: "分享截图更新",
                        forceCompleted: parsed.isCompleted
                    )
                    showToast("已通过分享截图更新活动进度")
                    completedTask = true
                } catch {
                    // Keep the task queued on AI/storage error so the user's progress screenshot is never silently lost.
                    showToast("进度截图识别失败，将在下次打开重试：\(error.localizedDescription)")
                    completedTask = false
                }
            }
            if completedTask {
                inboxQueue.markCompleted(task)
            }
        }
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
        let engine = IngestionEngine(repository: repository, aiPipeline: aiPipeline)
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

    private func persistToAttachments(_ urls: [URL]) async -> [String] {
        var paths: [String] = []
        for url in urls {
            if let data = try? Data(contentsOf: url),
               let stored = try? await repository.attachments.ingestImageData(data) {
                paths.append(stored.fileURL.path)
            }
        }
        return paths
    }

    public func showToast(_ message: String) {
        toastMessage = message
        toastTask?.cancel()
        toastTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            self?.toastMessage = nil
        }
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
