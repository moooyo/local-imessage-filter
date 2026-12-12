import DealRadarCore
import DealRadarSync
import Foundation
import Observation
import UIKit
import WidgetKit

@Observable
@MainActor
public final class IOSDealStore {
    public static let appGroupIdentifier = "group.com.dealradar.shared"
    private static let offloadSettingKey = "com.dealradar.ios.offloadAnalysisToMac"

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
    private static let regionFilterModeKey = "com.dealradar.ios.regionFilter.mode"
    private static let regionFilterNameKey = "com.dealradar.ios.regionFilter.name"
    private static let regionFilterIncludeNationalKey = "com.dealradar.ios.regionFilter.includeNational"

    public var regionFilter: DealRegionFilter = IOSDealStore.loadPersistedRegionFilter() {
        didSet {
            if oldValue != regionFilter {
                Self.savePersistedRegionFilter(regionFilter)
                restartRewardsObservation(debounced: false)
                restartCampaignsObservation(debounced: false)
            }
        }
    }

    private static func loadPersistedRegionFilter() -> DealRegionFilter {
        let defaults = UserDefaults.standard
        switch defaults.string(forKey: regionFilterModeKey) {
        case "nationalOnly":
            return .nationalOnly
        case "region":
            if let name = defaults.string(forKey: regionFilterNameKey), !name.isEmpty {
                let includeNat = defaults.object(forKey: regionFilterIncludeNationalKey) as? Bool ?? true
                return .region(name: name, includeNational: includeNat)
            }
            return .all
        default:
            return .all
        }
    }

    private static func savePersistedRegionFilter(_ filter: DealRegionFilter) {
        let defaults = UserDefaults.standard
        switch filter {
        case .all:
            defaults.set("all", forKey: regionFilterModeKey)
            defaults.removeObject(forKey: regionFilterNameKey)
        case .nationalOnly:
            defaults.set("nationalOnly", forKey: regionFilterModeKey)
            defaults.removeObject(forKey: regionFilterNameKey)
        case .region(let name, let includeNational):
            defaults.set("region", forKey: regionFilterModeKey)
            defaults.set(name, forKey: regionFilterNameKey)
            defaults.set(includeNational, forKey: regionFilterIncludeNationalKey)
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
    public let aiAnalyzer: AIAnalyzerService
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
    private var inspectedDetailTask: Task<Void, Never>?
    private var startupTask: Task<Void, Never>?
    private var dayChangedObserver: NSObjectProtocol?

    public init(repository: DealRepository? = nil) {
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
        self.aiAnalyzer = AIAnalyzerService()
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
            self.offloadAnalysisToMac = !aiAnalyzer.checkAppleAIAvailability().isAvailable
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
                    self?.mileageAccounts = accounts
                    self?.refreshAirlineCredentialCache()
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

    public func refreshAirlineCredentialCache() {
        var counts: [String: Int] = [:]
        var issuers = Set(AirlineMileageCatalog.presets.map(\.issuerName))
        for account in mileageAccounts {
            let canonical = IssuerRegistry.matchKnownIssuer(rawIssuer: account.issuerName)?.canonicalName ?? account.issuerName
            issuers.insert(canonical)
        }
        for issuer in issuers {
            if let cred = KeychainService.loadAirlineCredential(for: issuer) {
                let count = cred.effectiveDirectAPIEndpoints.count
                if count > 0 {
                    counts[issuer] = count
                }
            }
        }
        directAPIEndpointCountByIssuer = counts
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
        let outcome = await runDirectRefreshForMileageAccount(accountID, showToastFeedback: showToastFeedback)
        if case .success = outcome { return true }
        return false
    }

    private func runDirectRefreshForMileageAccount(
        _ accountID: UUID,
        showToastFeedback: Bool
    ) async -> AirlineDirectAPIRefreshOutcome {
        guard let account = await repository.loadMileageAccount(id: accountID) else {
            return .failed("未找到该航司账户")
        }
        refreshingMileageAccountID = accountID
        defer {
            if refreshingMileageAccountID == accountID {
                refreshingMileageAccountID = nil
            }
        }

        let previousVerified = account.verifiedBalance
        let previousSegments = account.qualifyingSegments
        let hadPriorVerification = (account.verifiedAsOf != nil)
        let outcome = await AirlineMileageAPIClient.refreshDirectly(for: account)
        refreshAirlineCredentialCache()
        switch outcome {
        case .success(let snapshot, let endpointCount, let elapsedMs):
            try? await repository.updateMileageSessionStatus(accountID: accountID, status: .active)
            if let newSeg = snapshot.qualifyingSegments,
               (hadPriorVerification || previousSegments > 0),
               newSeg - previousSegments > 0.05 {
                recentAPISegmentGainByAccountID[accountID] = newSeg - previousSegments
            }
            if let balance = snapshot.availableBalance {
                if let updated = try? await repository.appendMileageCheckpoint(
                    accountID: accountID,
                    balance: balance,
                    asOf: Date(),
                    source: .webview,
                    tierName: snapshot.tierName,
                    memberNumberMasked: snapshot.memberNumberMasked,
                    qualifyingSegments: snapshot.qualifyingSegments,
                    qualifyingMiles: snapshot.qualifyingMiles,
                    expiringBatches: snapshot.expiringBatches,
                    replaceBatchesFromSameSource: !snapshot.expiringBatches.isEmpty,
                    note: "iPhone 直连 API 刷新（\(endpointCount) 个接口 · \(elapsedMs)ms）",
                    sourceLabel: "直连 API 刷新"
                ) {
                    if hadPriorVerification, balance - previousVerified > 0.5 {
                        recentAPIMileageGainByAccountID[accountID] = balance - previousVerified
                    }
                    notifications.reconcileMileageExpiryReminders(for: updated)
                    if showToastFeedback {
                        let segText = snapshot.qualifyingSegments != nil ? " · \(updated.formattedSegments())" : ""
                        showToast("已刷新 \(updated.issuerName)：\(updated.formattedBalance())\(segText)")
                    }
                    return outcome
                }
            } else if snapshot.qualifyingSegments != nil || snapshot.qualifyingMiles != nil {
                if var updated = try? await repository.updateMileageQualification(
                    accountID: accountID,
                    qualifyingSegments: snapshot.qualifyingSegments,
                    qualifyingMiles: snapshot.qualifyingMiles,
                    tierName: snapshot.tierName,
                    memberNumberMasked: snapshot.memberNumberMasked,
                    source: .webview
                ) {
                    if !snapshot.expiringBatches.isEmpty,
                       let withBatches = try? await repository.upsertParsedMileageExpiryBatches(
                           snapshot.expiringBatches,
                           accountID: accountID,
                           source: .webview,
                           replaceBatchesFromSameSource: true
                       ) {
                        updated = withBatches
                    }
                    notifications.reconcileMileageExpiryReminders(for: updated)
                    if showToastFeedback {
                        showToast("已更新 \(updated.issuerName)：\(updated.formattedSegments())")
                    }
                    return outcome
                }
            } else if !snapshot.expiringBatches.isEmpty {
                if let updated = try? await repository.upsertParsedMileageExpiryBatches(
                    snapshot.expiringBatches,
                    accountID: accountID,
                    source: .webview,
                    replaceBatchesFromSameSource: true
                ) {
                    notifications.reconcileMileageExpiryReminders(for: updated)
                    if showToastFeedback {
                        showToast("已更新 \(updated.issuerName) \(snapshot.expiringBatches.count) 条到期批次")
                    }
                    return outcome
                }
            }
            return .failed("未能写入 \(account.issuerName) 刷新结果")

        case .tokenExpired(let reason):
            try? await repository.updateMileageSessionStatus(accountID: accountID, status: .expired)
            if showToastFeedback { showToast(reason) }
            return outcome

        case .needsWebLogin(let reason):
            if showToastFeedback { showToast(reason) }
            return outcome

        case .failed(let msg):
            if showToastFeedback { showToast(msg) }
            return outcome
        }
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

        refreshAirlineCredentialCache()
        let settings = await repository.loadSettings()
        let accounts = (try? await repository.loadMileageAccounts()) ?? mileageAccounts
        let intervalHours = settings.clampedMileageAutoRefreshIntervalHours
        let now = Date()

        var attempted = 0
        var succeeded = 0
        var expired = 0
        var failed = 0
        var skipped = 0

        for account in accounts {
            if Task.isCancelled { break }
            guard let cred = KeychainService.loadAirlineCredential(for: account.issuerName),
                  cred.hasDirectAPIEndpoints else {
                skipped += 1
                continue
            }
            if onlyDue && !AirlineMileageAPIClient.isDueForScheduledRefresh(credential: cred, intervalHours: intervalHours, now: now) {
                skipped += 1
                continue
            }
            attempted += 1
            let outcome = await runDirectRefreshForMileageAccount(account.id, showToastFeedback: false)
            switch outcome {
            case .success:
                succeeded += 1
            case .tokenExpired:
                expired += 1
            case .needsWebLogin:
                skipped += 1
            case .failed:
                failed += 1
            }
        }

        let summary = MileageBatchRefreshSummary(
            attemptedCount: attempted,
            succeededCount: succeeded,
            expiredCount: expired,
            failedCount: failed,
            skippedCount: skipped
        )
        if showToastFeedback {
            showToast(summary.toastSummary)
        }
        return summary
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
        Task { [weak self, repository, notifications] in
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
                notifications.reconcileMileageExpiryReminders(for: saved)
                await self?.refreshWidgetSnapshot()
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
        Task { [weak self, repository, notifications] in
            if let updated = try? await repository.appendMileageCheckpoint(
                accountID: accountID,
                balance: balance,
                source: .manual,
                note: note,
                sourceLabel: "iPhone 校准"
            ) {
                notifications.reconcileMileageExpiryReminders(for: updated)
                self?.showToast("余额已更新：\(updated.formattedBalance())")
            }
        }
    }

    public func addMileageDelta(accountID: UUID, signedDelta: Double, note: String = "") {
        Task { [weak self, repository, notifications] in
            if let (updated, _) = try? await repository.appendMileageDelta(
                accountID: accountID,
                signedDelta: signedDelta,
                source: .manual,
                note: note,
                sourceLabel: "iPhone 记账"
            ) {
                notifications.reconcileMileageExpiryReminders(for: updated)
                self?.showToast("当前余额：\(updated.formattedBalance())")
            }
        }
    }

    public func saveMileageExpiryBatch(accountID: UUID, expireDate: Date, milesAmount: Double) {
        Task { [weak self, repository, notifications] in
            let batch = MileageExpiryBatch(accountID: accountID, expireDate: expireDate, milesAmount: milesAmount, source: .manual)
            try? await repository.upsertMileageExpiryBatch(batch)
            if let updated = await repository.loadMileageAccount(id: accountID) {
                notifications.reconcileMileageExpiryReminders(for: updated)
            }
            self?.showToast("已添加过期批次")
        }
    }

    public func setMileageBatchResolved(accountID: UUID, batchID: UUID, isResolved: Bool) {
        Task { [weak self, repository, notifications] in
            try? await repository.setMileageExpiryBatchResolved(batchID: batchID, accountID: accountID, isResolved: isResolved)
            if let updated = await repository.loadMileageAccount(id: accountID) {
                notifications.reconcileMileageExpiryReminders(for: updated)
            }
            self?.showToast(isResolved ? "已标为已处理" : "已恢复")
        }
    }

    public func deleteMileageBatch(accountID: UUID, batchID: UUID) {
        Task { [weak self, repository, notifications] in
            try? await repository.deleteMileageExpiryBatch(batchID: batchID, accountID: accountID)
            if let updated = await repository.loadMileageAccount(id: accountID) {
                notifications.reconcileMileageExpiryReminders(for: updated)
            }
            self?.showToast("已删除该批次")
        }
    }

    public func setMileageEventExcluded(accountID: UUID, eventID: UUID, isExcluded: Bool) {
        Task { [weak self, repository, notifications] in
            if let updated = try? await repository.setMileageEventExcluded(
                accountID: accountID,
                eventID: eventID,
                isExcluded: isExcluded
            ) {
                notifications.reconcileMileageExpiryReminders(for: updated)
                self?.showToast(
                    isExcluded
                        ? "已排除此条记录，当前余额：\(updated.formattedBalance())"
                        : "已恢复此条记录，当前余额：\(updated.formattedBalance())"
                )
            }
        }
    }

    public func updateMileageFromPhotoData(accountID: UUID, imageData: Data) async {
        guard let account = await repository.loadMileageAccount(id: accountID),
              let stored = try? await repository.attachments.ingestImageData(imageData) else {
            showToast("读取截图失败")
            return
        }
        let settings = await repository.loadSettings()
        let snapshot = await aiAnalyzer.analyzeMileageSnapshot(
            account: account,
            text: "",
            imageURLs: [stored.fileURL],
            settings: settings
        )
        guard snapshot.hasUsefulData else {
            showToast("未能从截图中识别里程余额或到期批次")
            return
        }
        if let balance = snapshot.availableBalance {
            if let updated = try? await repository.appendMileageCheckpoint(
                accountID: accountID,
                balance: balance,
                source: .screenshot,
                tierName: snapshot.tierName,
                memberNumberMasked: snapshot.memberNumberMasked,
                qualifyingSegments: snapshot.qualifyingSegments,
                qualifyingMiles: snapshot.qualifyingMiles,
                expiringBatches: snapshot.expiringBatches,
                replaceBatchesFromSameSource: !snapshot.expiringBatches.isEmpty,
                note: snapshot.summaryNote,
                sourceLabel: "iPhone 截图识别"
            ) {
                notifications.reconcileMileageExpiryReminders(for: updated)
                let segText = snapshot.qualifyingSegments != nil ? " · \(updated.formattedSegments())" : ""
                showToast("已识别更新：\(updated.formattedBalance())\(segText)")
            }
        } else if let delta = snapshot.signedDelta {
            if var (updated, _) = try? await repository.appendMileageDelta(
                accountID: accountID,
                signedDelta: delta,
                source: .screenshot,
                note: snapshot.summaryNote,
                sourceLabel: "iPhone 截图识别变动"
            ) {
                if snapshot.qualifyingSegments != nil || snapshot.qualifyingMiles != nil,
                   let withQual = try? await repository.updateMileageQualification(
                       accountID: accountID,
                       qualifyingSegments: snapshot.qualifyingSegments,
                       qualifyingMiles: snapshot.qualifyingMiles,
                       tierName: snapshot.tierName,
                       memberNumberMasked: snapshot.memberNumberMasked,
                       source: .screenshot
                   ) {
                    updated = withQual
                }
                if !snapshot.expiringBatches.isEmpty,
                   let withBatches = try? await repository.upsertParsedMileageExpiryBatches(
                       snapshot.expiringBatches,
                       accountID: accountID,
                       source: .screenshot
                   ) {
                    updated = withBatches
                }
                notifications.reconcileMileageExpiryReminders(for: updated)
                let sign = delta >= 0 ? "+" : ""
                showToast("已识别变动：\(sign)\(updated.formattedBalance(delta))")
            }
        } else if snapshot.qualifyingSegments != nil || snapshot.qualifyingMiles != nil {
            if var updated = try? await repository.updateMileageQualification(
                accountID: accountID,
                qualifyingSegments: snapshot.qualifyingSegments,
                qualifyingMiles: snapshot.qualifyingMiles,
                tierName: snapshot.tierName,
                memberNumberMasked: snapshot.memberNumberMasked,
                source: .screenshot
            ) {
                if !snapshot.expiringBatches.isEmpty,
                   let withBatches = try? await repository.upsertParsedMileageExpiryBatches(
                       snapshot.expiringBatches,
                       accountID: accountID,
                       source: .screenshot,
                       replaceBatchesFromSameSource: true
                   ) {
                    updated = withBatches
                }
                notifications.reconcileMileageExpiryReminders(for: updated)
                showToast("已识别更新：\(updated.formattedSegments())")
            }
        } else if !snapshot.expiringBatches.isEmpty {
            if let updated = try? await repository.upsertParsedMileageExpiryBatches(
                snapshot.expiringBatches,
                accountID: accountID,
                source: .screenshot,
                replaceBatchesFromSameSource: true
            ) {
                notifications.reconcileMileageExpiryReminders(for: updated)
                showToast("已更新 \(snapshot.expiringBatches.count) 条到期批次")
            }
        }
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
        Task { [repository] in
            _ = try? await repository.transitionLifecycle(dealID: dealID, to: target)
        }
        showToast(kind == .campaign ? "活动已标为完成，双端提醒已取消" : "已标为已使用，双端提醒已取消")
    }

    public func markAsIgnored(_ dealID: UUID, offerKind overrideKind: OfferKind? = nil) {
        let kind = overrideKind ?? offerKind(for: dealID)
        let target: DealLifecycle = kind == .campaign ? .campaign(.ignored) : .reward(.ignored)
        Task { [repository] in
            _ = try? await repository.transitionLifecycle(dealID: dealID, to: target)
        }
        showToast("已忽略此优惠")
    }

    public func restoreAsUnused(_ dealID: UUID, offerKind overrideKind: OfferKind? = nil) {
        let kind = overrideKind ?? offerKind(for: dealID)
        let target: DealLifecycle = kind == .campaign ? .campaign(.inProgress) : .reward(.available)
        Task { [repository] in
            _ = try? await repository.transitionLifecycle(dealID: dealID, to: target, explicitRestore: true)
        }
        showToast("已恢复为待处理")
    }

    public func deleteDeal(_ dealID: UUID) {
        Task { [repository] in
            _ = try? await repository.softDeleteDeals(ids: [dealID])
        }
        showToast("已删除并同步")
    }

    public func updateCampaignLifecycle(_ dealID: UUID, lifecycle: CampaignLifecycle) {
        let wasDone = (inspectedDealDetail?.deal.id == dealID ? inspectedDealDetail?.deal.isDone : false) ?? false
        Task { [repository] in
            _ = try? await repository.transitionLifecycle(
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
        Task { [repository] in
            _ = try? await repository.appendProgressCheckpoint(
                dealID: dealID,
                authoritativeValue: currentValue,
                asOf: Date(),
                origin: origin,
                note: note,
                sourceLabel: sourceLabel
            )
        }
        showToast("活动进度已同步")
    }

    public func addCampaignProgressDelta(_ dealID: UUID, delta: Double, note: String = "") {
        Task { [repository] in
            _ = try? await repository.appendProgressDelta(
                dealID: dealID,
                signedDelta: delta,
                effectiveAt: Date(),
                origin: .manualDelta,
                note: note,
                sourceLabel: "iPhone 记一笔"
            )
        }
        showToast("活动进度已同步")
    }

    public func markCampaignTargetReached(_ dealID: UUID, target: Double) {
        Task { [repository] in
            _ = try? await repository.appendProgressCheckpoint(
                dealID: dealID,
                authoritativeValue: max(target, 1),
                asOf: Date(),
                origin: .manualCheckpoint,
                note: "手动标记已达标",
                sourceLabel: "iPhone 一键达标",
                forceCompleted: true
            )
        }
        showToast("已达标，进度已推进至「待发奖」")
    }

    public func setCampaignProgressEventExcluded(_ dealID: UUID, eventID: UUID, isExcluded: Bool) {
        Task { [repository] in
            _ = try? await repository.setProgressEventExcluded(
                dealID: dealID,
                eventID: eventID,
                isExcluded: isExcluded
            )
        }
        showToast(isExcluded ? "已排除此条记录并重算进度" : "已恢复计入此条记录")
    }

    public func replaceCampaignCheckpointCutoff(_ dealID: UUID, checkpointEventID: UUID, newAsOf: Date) {
        Task { [weak self, repository] in
            if let (_, derived, _) = try? await repository.replaceCheckpointCutoff(
                dealID: dealID,
                oldEventID: checkpointEventID,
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
        Task { [repository] in
            _ = try? await repository.advanceCampaignToNextPeriod(
                dealID: dealID,
                earnedValueCNY: earnedValueCNY,
                earnedSummary: earnedSummary,
                note: note
            )
        }
        showToast("已归档本期并开启下一期")
    }

    public func deleteCampaignCycleRecord(_ dealID: UUID, cycleID: UUID) {
        Task { [repository] in
            _ = try? await repository.deleteCampaignCycle(dealID: dealID, cycleID: cycleID)
        }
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
            let parsed = try await aiAnalyzer.analyzeProgressUpdate(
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

            switch task.intent {
            case .importDeal:
                await ingestTextAndImages(text: task.text, imageURLs: persistedURLs, sourceNote: task.sourceNote)
            case .updateCampaignProgress:
                if let targetID = task.targetCampaignID,
                   let campaign = await repository.loadDeal(id: targetID),
                   let parsed = try? await aiAnalyzer.analyzeProgressUpdate(
                       campaign: campaign,
                       text: task.text,
                       imageURLs: persistedURLs,
                       settings: settings
                   ) {
                    let target = parsed.targetValue ?? campaign.campaign?.effectiveTarget ?? 0
                    let value = parsed.currentValue ?? (parsed.isCompleted ? target : (campaign.campaign?.currentValue ?? 0))
                    _ = try? await repository.appendProgressCheckpoint(
                        dealID: targetID,
                        authoritativeValue: value,
                        asOf: Date(),
                        origin: .screenshotCheckpoint,
                        targetOverride: parsed.targetValue,
                        note: parsed.summaryNote,
                        sourceLabel: "分享截图更新",
                        forceCompleted: parsed.isCompleted
                    )
                }
            }
            inboxQueue.markCompleted(task)
        }
    }

    private func ingestTextAndImages(text: String, imageURLs: [URL], sourceNote: String) async {
        let settings = await repository.loadSettings()
        let kind: SourceKind = imageURLs.isEmpty ? .manualPaste : .manualImage
        let feedback = (try? await repository.retrieveFeedbackExamples(for: text)) ?? []
        let input = DealAnalysisInput(
            sender: sourceNote,
            text: text,
            imageURLs: imageURLs,
            receivedAt: Date(),
            sourceKind: kind,
            feedbackExamples: feedback
        )
        do {
            let results = try await aiAnalyzer.analyzeMultiple(input: input, settings: settings)
            let valid = results.filter(\.isDeal)
            guard !valid.isEmpty else {
                showToast("未识别为目标机构优惠")
                return
            }
            var activeDeals = (try? await repository.loadAllDeals()) ?? []
            var insertedCount = 0
            let persistedPaths = imageURLs.map(\.path)
            for (idx, res) in valid.enumerated() {
                var segInput = input
                if valid.count > 1 && segInput.text.isEmpty {
                    segInput.text = "\(res.issuerName)：\(res.title)\n\(res.benefitSummary)"
                }
                let segmentHash: String? = valid.count > 1
                    ? DeduplicationService.contentHash(
                        text: "\(res.issuerName)#\(res.title)#\(idx)",
                        imagePaths: persistedPaths
                    )
                    : nil
                let outcome = DealIngestionPipeline.ingest(
                    result: res,
                    input: segInput,
                    persistedImagePaths: persistedPaths,
                    deals: &activeDeals,
                    duplicateHandling: .autoMerge,
                    notifyUser: false,
                    contentHashOverride: segmentHash
                )
                if let deal = outcome.dealToPersist {
                    _ = try? await repository.upsertLocalDeal(deal, origin: .localIngestion)
                }
                if let completed = outcome.autoCompletedCampaign {
                    _ = try? await repository.upsertLocalDeal(
                        completed,
                        origin: .localIngestion,
                        preserveExistingLedger: false
                    )
                }
                if case .inserted = outcome.action {
                    insertedCount += 1
                }
            }
            showToast(insertedCount > 0 ? "已收录 \(insertedCount) 条优惠并同步" : "已合并到已有优惠")
        } catch {
            showToast("识别失败：\(error.localizedDescription)")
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
